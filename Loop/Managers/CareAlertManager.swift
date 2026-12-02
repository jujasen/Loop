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
        guard enabled != isEnabled else { return }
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
        Task { await check(force: true) }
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
            if let change = await CareAlertNightscout.takeSettings(now: now) {
                var rules = self.rules
                for rule in change.rules { rules[rule.kind] = rule.clamped() }
                if rules != self.rules {
                    log.default("Care alert rules changed from LoopFollow by %{public}@", change.by ?? "?")
                    self.rules = rules
                    defaults.careAlertRules = rules
                    defaults.careAlertsHandlePumpFailure = isEnabled && (rules[.pumpFailure]?.isOn ?? true)
                }
            }
            if isEnabled {
                await takeAcks(now: now)
            }
        } else if isEnabled, state.episodes.contains(where: { $0.isOpen && !$0.isAcknowledged }) {
            // Something is waiting for a confirmation: look before deciding, so a repeat is never
            // sent for what someone has already confirmed in LoopFollow.
            await takeAcks(now: now)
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
            let here = loopPhone.level(episode.kind, at: now)
            if here != .off {
                // The alarm first: if it rings, it plays the melody and the notification is quiet.
                let rings = here == .alarm ? await CareAlertAlarm.ring(episode.kind, episodeID: episode.id, title: title) : false
                postLocal(episode, state: "firing", title: title, body: body, level: here, alarmRings: rings)
            }
            await push(to: { $0.delivery.level(episode.kind, at: now) != .off }) { subscriber in
                CareAlertPusher.Message(kind: episode.kind, episodeID: episode.id, state: "firing", title: title, body: body,
                                        level: subscriber.delivery.level(episode.kind, at: now), by: nil, alarmPlaysSound: subscriber.alarmReady)
            }

        case let .acknowledged(episode):
            CareAlertAlarm.stop(episode.kind)
            let title = CareAlertText.acknowledgedTitle(episode)
            let body = CareAlertText.acknowledgedBody(episode, unit: unit)
            if episode.ackBy == loopPhone.person {
                removeLocal(episode.kind)
            } else if loopPhone.receives(episode.kind) {
                postLocal(episode, state: "acknowledged", title: title, body: body, level: nil)
            }
            await push(to: { $0.delivery.receives(episode.kind) && $0.delivery.person != episode.ackBy }) { _ in
                CareAlertPusher.Message(kind: episode.kind, episodeID: episode.id, state: "acknowledged", title: title, body: body, level: nil, by: episode.ackBy)
            }

        case let .ended(episode):
            CareAlertAlarm.stop(episode.kind)
            guard episode.pushes > 0 else { return }
            if episode.isAcknowledged {
                removeLocal(episode.kind)
                return
            }
            let title = CareAlertText.endedTitle(episode)
            let body = CareAlertText.endedBody(episode, unit: unit)
            if loopPhone.receives(episode.kind) {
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
    private func postLocal(_ episode: CareAlertEpisode, state: String, title: String, body: String, level: CareAlertLevel?, alarmRings: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.interruptionLevel = level == nil ? .passive : .timeSensitive
        // On «Alarm» the alarm plays the melody when it can ring; otherwise the notification does.
        let melody = level == .sound || (level == .alarm && !alarmRings)
        content.sound = melody ? UNNotificationSound(named: UNNotificationSoundName(episode.kind.soundFile)) : nil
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
        CareAlertKind.allCases.forEach(CareAlertAlarm.stop)
    }

    // MARK: - Sharing

    private func share(now: Date, force: Bool) async {
        let statusList = subscribers.compactMap { statuses[$0.id] }
        guard let document = try? CareAlertNightscout.stateDocument(enabled: isEnabled, rules: rules, loopPhone: loopPhone, state: state, subscribers: statusList, now: now) else { return }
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

    var careAlertState: CareAlertState {
        get { data(forKey: CareAlertKey.state.rawValue).flatMap { try? JSONDecoder().decode(CareAlertState.self, from: $0) } ?? CareAlertState() }
        set { set(try? JSONEncoder().encode(newValue), forKey: CareAlertKey.state.rawValue) }
    }

    var careAlertStatuses: [String: CareAlertSubscriberStatus] {
        get { data(forKey: CareAlertKey.statuses.rawValue).flatMap { try? JSONDecoder().decode([String: CareAlertSubscriberStatus].self, from: $0) } ?? [:] }
        set { set(try? JSONEncoder().encode(newValue), forKey: CareAlertKey.statuses.rawValue) }
    }
}
