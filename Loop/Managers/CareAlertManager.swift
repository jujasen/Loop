//
//  CareAlertManager.swift
//  Loop
//
//  Runs the care alerts after every loop and every reading: reads confirmations and rule changes
//  from LoopFollow, decides, posts on this phone, pushes to every LoopFollow that asked for it, and
//  shares the state in Nightscout. Off until switched on in the Watch screen.
//

import Foundation
import HealthKit
import LoopKit
import UserNotifications
import os.log

@MainActor
final class CareAlertManager: ObservableObject {
    static let shared = CareAlertManager()

    nonisolated static let notificationPrefix = "careAlert."
    nonisolated static let episodeUserInfoKey = "CareAlertEpisodeID"
    nonisolated static let stateUserInfoKey = "CareAlertState"

    @Published private(set) var isEnabled: Bool
    @Published private(set) var rules: [CareAlertKind: CareAlertRule]
    @Published private(set) var loopPhone: CareAlertDelivery
    /// This phone's own alerts are off for a while; LoopFollow still gets them.
    @Published private(set) var mute: CareAlertMute?
    @Published private(set) var state: CareAlertState
    @Published private(set) var subscribers: [CareAlertSubscriber] = []
    @Published private(set) var statuses: [String: CareAlertSubscriberStatus]
    @Published private(set) var lastSharedAt: Date?
    @Published private(set) var lastError: String?

    private let log = OSLog(category: "CareAlertManager")
    private let defaults: UserDefaults
    private let pusher = CareAlertPusher()
    private var input: ((Date) async -> CareAlerts.Input?)?
    private var glucoseUnit: () -> HKUnit = { .millimolesPerLiter }
    private var observers: [NSObjectProtocol] = []
    private var isChecking = false
    private var lastInboxAt: Date?
    private var lastSubscribersAt: Date?
    private var lastUploaded: [String: Any]?
    private var latestReadings: [CareAlerts.Reading] = []

    static let inboxInterval: TimeInterval = 60
    static let subscribersInterval: TimeInterval = .minutes(10)
    static let uploadInterval: TimeInterval = .minutes(15)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.careAlertsEnabled
        rules = defaults.careAlertRules
        loopPhone = defaults.careAlertLoopPhone
        mute = defaults.careAlertMute
        state = defaults.careAlertState
        statuses = defaults.careAlertStatuses
    }

    func start(input: @escaping (Date) async -> CareAlerts.Input?, glucoseUnit: @escaping () -> HKUnit) {
        self.input = input
        self.glucoseUnit = glucoseUnit
        guard observers.isEmpty else { return }
        for name in [Notification.Name.LoopCompleted, GlucoseStore.glucoseSamplesDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.check() }
            })
        }
        Task { await check() }
    }

    // MARK: - Settings

    func setEnabled(_ enabled: Bool) {
        guard applyEnabled(enabled) else { return }
        Task { await check(force: true) }
    }

    private func applyEnabled(_ enabled: Bool) -> Bool {
        guard enabled != isEnabled else { return false }
        isEnabled = enabled
        defaults.careAlertsEnabled = enabled
        defaults.careAlertsHandlePumpFailure = enabled && (rules[.pumpFailure]?.isOn ?? true)
        if !enabled {
            // Nothing stays open behind a switch that is off.
            var state = self.state
            let now = Date()
            for index in state.episodes.indices where state.episodes[index].isOpen {
                state.episodes[index].endedAt = now
            }
            save(state)
            removeAllLocal()
        }
        lastUploaded = nil
        return true
    }

    /// Mutes this phone's own alerts until `until` (nil: until turned on again), or turns them on.
    func setMute(until: Date?, by person: String? = nil, now: Date = Date()) {
        applyMute(CareAlertMute(since: now, until: until, by: person))
        Task { await check(force: true) }
    }

    func endMute() {
        guard mute != nil else { return }
        applyMute(nil)
        Task { await check(force: true) }
    }

    private func applyMute(_ mute: CareAlertMute?) {
        self.mute = mute
        defaults.careAlertMute = mute
        if mute != nil { removeAllLocal() }
    }

    var isMuted: Bool { mute?.isActive(at: Date()) ?? false }

    /// This phone's level for a kind now: its own choice, or nothing while it is muted (a low that
    /// no LoopFollow gets with a sound still comes through).
    private func levelHere(_ kind: CareAlertKind, at now: Date) -> CareAlertLevel {
        CareAlertMute.loopPhoneLevel(
            kind, chosen: loopPhone.level(kind, at: now), mute: mute,
            followers: subscribers.filter { $0.address != nil }.map { $0.delivery.level(kind, at: now) }, at: now
        )
    }

    func update(_ rule: CareAlertRule) {
        var rules = self.rules
        rules[rule.kind] = rule.clamped()
        apply(rules)
    }

    func resetRules() {
        apply(CareAlertRule.standardRules)
    }

    private func apply(_ rules: [CareAlertKind: CareAlertRule]) {
        guard rules != self.rules else { return }
        self.rules = rules
        defaults.careAlertRules = rules
        defaults.careAlertsHandlePumpFailure = isEnabled && (rules[.pumpFailure]?.isOn ?? true)
        Task { await check(force: true) }
    }

    func update(_ delivery: CareAlertDelivery) {
        guard delivery != loopPhone else { return }
        loopPhone = delivery
        defaults.careAlertLoopPhone = delivery
        Task { await check(force: true) }
    }

    func refreshSubscribers() {
        lastSubscribersAt = nil
        Task { await check(force: true) }
    }

    // MARK: - Checking

    func check(force: Bool = false, now: Date = Date()) async {
        guard !isChecking, let input else { return }
        isChecking = true
        defer { isChecking = false }

        if force || lastInboxAt.map({ now.timeIntervalSince($0) >= Self.inboxInterval }) ?? true {
            lastInboxAt = now
            for change in await CareAlertNightscout.takeSettings(now: now) {
                take(change, now: now)
            }
            if isEnabled {
                await takeAcks(now: now)
            }
        } else if isEnabled, state.episodes.contains(where: { $0.isOpen && !$0.isAcknowledged }) {
            // Something is waiting for a confirmation: look before deciding, so a repeat is never
            // sent for what someone has already confirmed in LoopFollow.
            await takeAcks(now: now)
        }

        if let mute, !mute.isActive(at: now) {
            applyMute(nil)
        }

        if force || lastSubscribersAt.map({ now.timeIntervalSince($0) >= Self.subscribersInterval }) ?? true {
            do {
                subscribers = try await CareAlertNightscout.fetchSubscribers()
                lastSubscribersAt = now
                for subscriber in subscribers {
                    var status = statuses[subscriber.id] ?? CareAlertSubscriberStatus(id: subscriber.id, person: subscriber.delivery.person)
                    status.person = subscriber.delivery.person
                    status.error = subscriber.address == nil ? "decrypt" : (status.error == "decrypt" ? nil : status.error)
                    statuses[subscriber.id] = status
                }
                statuses = statuses.filter { id, _ in subscribers.contains { $0.id == id } }
                defaults.careAlertStatuses = statuses
            } catch {
                log.error("Reading the LoopFollow subscriptions failed: %{public}@", String(describing: error))
            }
        }

        if isEnabled, let values = await input(now) {
            latestReadings = values.readings
            let (state, events) = CareAlerts.tick(self.state, input: values, rules: rules, now: now)
            save(state)
            for event in events {
                await deliver(event, now: now)
            }
        }

        await share(now: now, force: force)
    }

    /// One change from LoopFollow: the shared rules, the switch for everyone, how this phone wants
    /// each kind, and this phone's mute. Each part only when the message has it.
    private func take(_ change: CareAlertNightscout.SettingsChange, now: Date) {
        log.default("Care alert settings changed from LoopFollow by %{public}@", change.by ?? "?")
        var rules = self.rules
        for rule in change.rules { rules[rule.kind] = rule.clamped() }
        if rules != self.rules {
            self.rules = rules
            defaults.careAlertRules = rules
            defaults.careAlertsHandlePumpFailure = isEnabled && (rules[.pumpFailure]?.isOn ?? true)
        }
        if let enabled = change.enabled {
            _ = applyEnabled(enabled)
        }
        var delivery = loopPhone
        if let night = change.night { delivery.night = night }
        for (kind, choice) in change.choices { delivery.choices[kind] = choice }
        if delivery != loopPhone {
            loopPhone = delivery
            defaults.careAlertLoopPhone = delivery
        }
        switch change.mute {
        case let .on(until)?: applyMute(CareAlertMute(since: now, until: until, by: change.by))
        case .off?: applyMute(nil)
        case nil: break
        }
        if change.podQuiet {
            // Talking to the pod can take a minute; the alerts are not kept waiting for it.
            let person = change.by ?? "LoopFollow"
            Task { await PodExpiryManager.shared.stopBeeping(by: person) }
        }
        lastUploaded = nil
    }

    /// A try at stopping the pod's beeping has ended: LoopFollow reads the outcome in the state.
    /// The time-in-range range changed: LoopFollow gets it at once.
    func timeInRangeChanged() {
        Task { await share(now: Date(), force: false) }
    }

    func podChanged() {
        Task { await share(now: Date(), force: false) }
    }

    // MARK: - Confirming

    private func takeAcks(now: Date) async {
        for ack in await CareAlertNightscout.takeAcks(now: now) {
            acknowledge(ack.alertID, by: ack.by, now: now)
        }
    }

    /// A tap on this phone's notification, which opened Loop, or «Confirm» in the alert screen.
    func acknowledgeHere(_ episodeID: String) {
        acknowledge(episodeID, by: loopPhone.person, now: Date())
        Task { await share(now: Date(), force: true) }
    }

    private func acknowledge(_ episodeID: String, by person: String, now: Date) {
        let (state, events) = CareAlerts.acknowledge(self.state, id: episodeID, by: person, glucose: latestReadings.last?.mgdl, rules: rules, now: now)
        guard !events.isEmpty else { return }
        log.default("Care alert %{public}@ confirmed by %{public}@", episodeID, person)
        save(state)
        Task {
            for event in events { await deliver(event, now: now) }
            await share(now: now, force: true)
        }
    }

    // MARK: - Delivering

    private func deliver(_ event: CareAlertEvent, now: Date) async {
        let unit = glucoseUnit()
        switch event {
        case let .fire(episode, reason):
            let rule = (rules[episode.kind] ?? .standard(episode.kind)).clamped()
            let arrow = episode.kind.usesGlucose ? CareAlertText.arrow(latestReadings) : ""
            let title = CareAlertText.title(episode, reason: reason, unit: unit, arrow: arrow)
            let body = CareAlertText.body(episode, reason: reason, rule: rule, unit: unit)
            log.default("Care alert %{public}@ (%{public}@): %{public}@", episode.id, reason.rawValue, title)
            let here = levelHere(episode.kind, at: now)
            if here != .off {
                postLocal(episode, state: "firing", title: title, body: body, level: here)
            }
            await push(to: { $0.delivery.level(episode.kind, at: now) != .off }) { subscriber in
                CareAlertPusher.Message(kind: episode.kind, episodeID: episode.id, state: "firing", title: title, body: body,
                                        level: subscriber.delivery.level(episode.kind, at: now), by: nil)
            }

        case let .acknowledged(episode):
            let title = CareAlertText.acknowledgedTitle(episode)
            let body = CareAlertText.acknowledgedBody(episode, unit: unit)
            if episode.ackBy == loopPhone.person {
                // Confirmed here: say so, in place of the alert, also as a banner while Loop is open.
                postLocal(episode, state: "acknowledged", title: CareAlertText.confirmedHereTitle(episode, unit: unit),
                          body: CareAlertText.confirmedHereBody(episode, notified: subscribers.filter { $0.delivery.receives(episode.kind) }.map(\.delivery.person)), level: nil, visible: true)
            } else if loopPhone.receives(episode.kind), !(mute?.isActive(at: now) ?? false) {
                postLocal(episode, state: "acknowledged", title: title, body: body, level: nil)
            }
            await push(to: { $0.delivery.receives(episode.kind) && $0.delivery.person != episode.ackBy }) { _ in
                CareAlertPusher.Message(kind: episode.kind, episodeID: episode.id, state: "acknowledged", title: title, body: body, level: nil, by: episode.ackBy)
            }

        case let .ended(episode):
            guard episode.pushes > 0 else { return }
            if episode.isAcknowledged {
                removeLocal(episode.kind)
                return
            }
            let title = CareAlertText.endedTitle(episode)
            let body = CareAlertText.endedBody(episode, unit: unit)
            if loopPhone.receives(episode.kind), !(mute?.isActive(at: now) ?? false) {
                postLocal(episode, state: "ended", title: title, body: body, level: nil)
            }
            await push(to: { $0.delivery.receives(episode.kind) }) { _ in
                CareAlertPusher.Message(kind: episode.kind, episodeID: episode.id, state: "ended", title: title, body: body, level: nil, by: nil)
            }
        }
    }

    private func push(to wants: (CareAlertSubscriber) -> Bool, message: (CareAlertSubscriber) -> CareAlertPusher.Message) async {
        for subscriber in subscribers where wants(subscriber) {
            guard let address = subscriber.address else { continue }
            var status = statuses[subscriber.id] ?? CareAlertSubscriberStatus(id: subscriber.id, person: subscriber.delivery.person)
            do {
                let code = try await pusher.send(message(subscriber), to: address)
                status.lastStatus = code
                status.error = code == 200 ? nil : "apns \(code)"
                if code == 200 { status.lastPushAt = Date() }
            } catch {
                status.error = error.localizedDescription
                log.error("Push to %{public}@ failed: %{public}@", subscriber.delivery.person, String(describing: error))
            }
            statuses[subscriber.id] = status
        }
        defaults.careAlertStatuses = statuses
    }

    /// `level` nil: a quiet update (seen by someone, over) that only replaces the last one.
    /// `visible`: a quiet update that still shows as a banner (a confirmation made on this phone).
    private func postLocal(_ episode: CareAlertEpisode, state: String, title: String, body: String, level: CareAlertLevel?, visible: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.interruptionLevel = level == nil ? (visible ? .active : .passive) : (level == .critical ? .critical : .timeSensitive)
        content.sound = level.flatMap { CareAlertCritical.sound(episode.kind, level: $0) }
        content.threadIdentifier = "careAlert"
        content.userInfo = [Self.episodeUserInfoKey: episode.id, Self.stateUserInfoKey: state]
        // The same identifier for each kind: a new push replaces the last instead of piling up.
        let identifier = Self.notificationPrefix + episode.kind.rawValue
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    private func removeLocal(_ kind: CareAlertKind) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationPrefix + kind.rawValue])
    }

    private func removeAllLocal() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: CareAlertKind.allCases.map { Self.notificationPrefix + $0.rawValue })
    }

    // MARK: - Sharing

    private func share(now: Date, force: Bool) async {
        let statusList = subscribers.compactMap { statuses[$0.id] }
        guard let document = try? CareAlertNightscout.stateDocument(enabled: isEnabled, rules: rules, loopPhone: loopPhone, mute: mute, pod: PodExpiryManager.shared.document(now: now), timeInRange: TimeInRangeSetting.document, state: state, subscribers: statusList, now: now) else { return }
        var comparable = document
        comparable["updatedAt"] = nil
        let changed = lastUploaded.map { !NSDictionary(dictionary: $0).isEqual(to: comparable) } ?? true
        let due = lastSharedAt.map { now.timeIntervalSince($0) >= Self.uploadInterval } ?? true
        guard force || changed || due else { return }
        do {
            try await CareAlertNightscout.putState(document)
            lastUploaded = comparable
            lastSharedAt = now
            lastError = nil
        } catch {
            lastError = Self.describe(error)
            log.error("Sharing the care alert state failed: %{public}@", String(describing: error))
        }
    }

    static func describe(_ error: Error) -> String {
        switch error as? CareAlertNightscout.NightscoutError {
        case .noNightscout:
            return String(localized: "Nightscout is not set up.", comment: "Glucose insight sharing error: no Nightscout credentials")
        case let .http(status):
            return String(format: NSLocalizedString("Nightscout answered %d.", comment: "Glucose insight sharing error: Nightscout refused the upload (1: HTTP status)"), status)
        case nil:
            return error.localizedDescription
        }
    }

    private func save(_ state: CareAlertState) {
        self.state = state
        defaults.careAlertState = state
    }
}

// MARK: - Storage

extension UserDefaults {
    private enum CareAlertKey: String {
        case enabled = "com.loopkit.Loop.careAlertsEnabled"
        case pumpFailure = "com.loopkit.Loop.careAlertsHandlePumpFailure"
        case rules = "com.loopkit.Loop.careAlertRules"
        case loopPhone = "com.loopkit.Loop.careAlertLoopPhone"
        case mute = "com.loopkit.Loop.careAlertMute"
        case state = "com.loopkit.Loop.careAlertState"
        case statuses = "com.loopkit.Loop.careAlertStatuses"
    }

    var careAlertsEnabled: Bool {
        get { bool(forKey: CareAlertKey.enabled.rawValue) }
        set { set(newValue, forKey: CareAlertKey.enabled.rawValue) }
    }

    /// Read by the pump delivery check, off the main actor: whether the care alerts take its alert.
    var careAlertsHandlePumpFailure: Bool {
        get { bool(forKey: CareAlertKey.pumpFailure.rawValue) }
        set { set(newValue, forKey: CareAlertKey.pumpFailure.rawValue) }
    }

    var careAlertRules: [CareAlertKind: CareAlertRule] {
        get {
            let saved = data(forKey: CareAlertKey.rules.rawValue).map(CareAlertRule.decodeList) ?? []
            var rules = CareAlertRule.standardRules
            for rule in saved { rules[rule.kind] = rule.clamped() }
            return rules
        }
        set { set(try? JSONEncoder().encode(CareAlertKind.allCases.compactMap { newValue[$0] }), forKey: CareAlertKey.rules.rawValue) }
    }

    var careAlertLoopPhone: CareAlertDelivery {
        get {
            // Loop's own «Loop not running» notifications already cover this phone, so it is off here by default.
            guard var saved = data(forKey: CareAlertKey.loopPhone.rawValue).flatMap({ try? JSONDecoder().decode(CareAlertDelivery.self, from: $0) }) else {
                return .loopPhoneStandard
            }
            saved.isLoopPhone = true
            return saved
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: CareAlertKey.loopPhone.rawValue) }
    }

    var careAlertMute: CareAlertMute? {
        get { data(forKey: CareAlertKey.mute.rawValue).flatMap { try? JSONDecoder().decode(CareAlertMute.self, from: $0) } }
        set {
            if let newValue {
                set(try? JSONEncoder().encode(newValue), forKey: CareAlertKey.mute.rawValue)
            } else {
                removeObject(forKey: CareAlertKey.mute.rawValue)
            }
        }
    }

    var careAlertState: CareAlertState {
        get { data(forKey: CareAlertKey.state.rawValue).flatMap { try? JSONDecoder().decode(CareAlertState.self, from: $0) } ?? CareAlertState() }
        set { set(try? JSONEncoder().encode(newValue), forKey: CareAlertKey.state.rawValue) }
    }

    var careAlertStatuses: [String: CareAlertSubscriberStatus] {
        get { data(forKey: CareAlertKey.statuses.rawValue).flatMap { try? JSONDecoder().decode([String: CareAlertSubscriberStatus].self, from: $0) } ?? [:] }
        set { set(try? JSONEncoder().encode(newValue), forKey: CareAlertKey.statuses.rawValue) }
    }
}
