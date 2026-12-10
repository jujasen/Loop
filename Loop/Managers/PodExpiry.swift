//
//  PodExpiry.swift
//  Loop
//
//  An Omnipod expires after 72 hours but keeps giving insulin for 8 more. In those hours the pod
//  itself beeps (every hour, every 15 minutes in the last one) until its alert is confirmed.
//  Julia, 10 December 2026: "når pumpen er utgått må det komme opp et banner i loop og loop follow
//  for å få poden til å slutte å pipe, så lenge den fortsatt kan brukes i grace perioden".
//
//  Loop does not link OmnipodKit (pumps are plugins), so the pod's times and its open alerts are
//  read from the pump manager's saved state, and the beeping is stopped the way the alert's own
//  "Ok" does it: by confirming the alert with the pump manager. LoopFollow asks for the same
//  through «Alert Settings» (`podQuiet`) and reads the outcome in the alert state document (`pod`).
//

import Foundation
import LoopKit
import os.log

/// An expired pod that still delivers.
struct PodExpiry: Equatable {
    /// 72 hours after the pod was started.
    var expiredAt: Date
    /// 80 hours: the pod stops giving insulin.
    var stopsAt: Date
    /// The pod's expiry alerts nobody has confirmed, by the pump manager's identifiers.
    var beepingAlerts: [String]

    var isBeeping: Bool { !beepingAlerts.isEmpty }
    /// From here the pod has a second alert, every 15 minutes.
    var lastHourAt: Date { stopsAt.addingTimeInterval(-Self.lastHour) }

    static let grace: TimeInterval = .hours(8)
    static let lastHour: TimeInterval = .hours(1)

    /// OmnipodKit's alerts for an expired pod, with the bit each has among the pod's alert slots:
    /// "Pod Expired" at 72 hours (slot 7) and "delivery stops in 1 hour" at 79 hours (slot 2).
    static let alerts: [(identifier: String, slotBit: UInt8)] = [
        ("podExpiring", 1 << 7),
        ("podExpireImminent", 1 << 2),
    ]

    /// Reads OmnipodKit's saved state (`OmniPumpManagerState.rawValue`). Nil for another pump, a pod
    /// that has not expired, one that has stopped (80 hours or a fault), and when there is no pod.
    static func read(pumpManagerState raw: [String: Any]?, now: Date) -> PodExpiry? {
        guard let raw, let pod = raw["podState"] as? [String: Any], pod["fault"] == nil,
              let expiresAt = pod["expiresAt"] as? Date else { return nil }
        let stopsAt = expiresAt.addingTimeInterval(grace)
        guard now >= expiresAt, now < stopsAt else { return nil }

        // With "Silence Pod" on, the pod's alerts make no sound: nothing to stop.
        var beeping: [String] = []
        if raw["silencePod"] as? Bool != true {
            let open = Set((raw["activeAlerts"] as? [[String: Any]] ?? []).compactMap { $0["identifier"] as? String })
            let slots = (pod["alerts"] as? UInt8) ?? (pod["alerts"] as? NSNumber)?.uint8Value ?? 0
            beeping = alerts.filter { open.contains($0.identifier) || slots & $0.slotBit != 0 }.map(\.identifier)
        }
        return PodExpiry(expiredAt: expiresAt, stopsAt: stopsAt, beepingAlerts: beeping)
    }
}

/// When the beeping was last stopped, and by whom.
struct PodQuiet: Codable, Equatable {
    var at: Date
    /// "Loop" on this phone, or the name LoopFollow sent.
    var by: String

    static let here = "Loop"

    /// Still about this pod: stopped after it expired and before it stops.
    func belongs(to pod: PodExpiry) -> Bool {
        at >= pod.expiredAt.addingTimeInterval(-.minutes(5)) && at < pod.stopsAt
    }
}

/// What the banner on Home says.
struct PodExpiryBanner: Equatable {
    enum State: Equatable {
        /// The pod beeps and can be told to stop.
        case beeping
        /// Loop is talking to the pod.
        case working
        /// The last try did not reach the pod.
        case failed
        /// The beeping is stopped; when and by whom, when Loop knows.
        case quiet(PodQuiet?)
    }

    var stopsAt: Date
    var lastHourAt: Date
    var isLastHour: Bool
    var state: State

    var showsButton: Bool { state == .beeping || state == .failed }

    static func make(pod: PodExpiry?, quiet: PodQuiet?, failedAt: Date?, isWorking: Bool, now: Date) -> PodExpiryBanner? {
        guard let pod, now >= pod.expiredAt, now < pod.stopsAt else { return nil }
        let state: State
        if isWorking {
            state = .working
        } else if pod.isBeeping {
            state = failedAt.map { $0 >= pod.expiredAt } == true ? .failed : .beeping
        } else {
            state = .quiet(quiet.flatMap { $0.belongs(to: pod) ? $0 : nil })
        }
        return PodExpiryBanner(stopsAt: pod.stopsAt, lastHourAt: pod.lastHourAt, isLastHour: now >= pod.lastHourAt, state: state)
    }
}

enum PodExpiryText {
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func title(_ banner: PodExpiryBanner) -> String {
        if banner.isLastHour {
            return String(format: NSLocalizedString("The Pod Stops at %@", comment: "Pod expiry banner title in the last hour (1: time)"), time(banner.stopsAt))
        }
        switch banner.state {
        case .beeping, .working, .failed:
            return NSLocalizedString("The Pod Has Expired and Is Beeping", comment: "Pod expiry banner title while the pod beeps")
        case .quiet:
            return NSLocalizedString("The Pod Has Expired", comment: "Pod expiry banner title when the pod is not beeping")
        }
    }

    /// How long the pod still works, and what to do.
    static func detail(_ banner: PodExpiryBanner) -> String {
        if banner.isLastHour {
            return NSLocalizedString("Change the Pod now. After that it gives no insulin.", comment: "Pod expiry banner in the last hour: what to do")
        }
        return String(format: NSLocalizedString("It keeps giving insulin until %@. Change the Pod before then.", comment: "Pod expiry banner: how long the pod still works (1: time)"), time(banner.stopsAt))
    }

    /// About the beeping; nil when there is nothing to say.
    static func beeping(_ banner: PodExpiryBanner) -> String? {
        switch banner.state {
        case .beeping:
            return banner.isLastHour
                ? NSLocalizedString("It beeps every 15 minutes until someone stops it.", comment: "Pod expiry banner: the pod's beeping in the last hour")
                : NSLocalizedString("It beeps every hour until someone stops it.", comment: "Pod expiry banner: the pod's beeping")
        case .working:
            return NSLocalizedString("Stopping the beeping… Keep the phone near the Pod.", comment: "Pod expiry banner while Loop talks to the pod")
        case .failed:
            return NSLocalizedString("Could not reach the Pod. Hold the phone close to it and try again.", comment: "Pod expiry banner when the pod could not be reached")
        case let .quiet(quiet):
            var sentences: [String] = []
            if let quiet {
                if quiet.by == PodQuiet.here {
                    sentences.append(String(format: NSLocalizedString("The beeping was stopped at %@.", comment: "Pod expiry banner: the beeping was stopped on this phone (1: time)"), time(quiet.at)))
                } else {
                    sentences.append(String(format: NSLocalizedString("The beeping was stopped at %1$@ by %2$@.", comment: "Pod expiry banner: the beeping was stopped from LoopFollow (1: time)(2: who)"), time(quiet.at), quiet.by))
                }
            }
            if banner.isLastHour {
                sentences.append(String(format: NSLocalizedString("At %@ the Pod stops and sounds until it is changed.", comment: "Pod expiry banner in the last hour, no beeping now (1: time)"), time(banner.stopsAt)))
            } else if quiet != nil {
                sentences.append(String(format: NSLocalizedString("It starts again at %@, the last hour before the Pod stops.", comment: "Pod expiry banner: when the pod beeps again (1: time)"), time(banner.lastHourAt)))
            }
            return sentences.isEmpty ? nil : sentences.joined(separator: " ")
        }
    }

    static var stop: String {
        NSLocalizedString("Stop the Beeping", comment: "Pod expiry banner: button that confirms the pod's alert so it stops beeping")
    }
}

/// Follows the pod through its last 8 hours and stops its beeping when asked, here or from LoopFollow.
@MainActor
final class PodExpiryManager: ObservableObject {
    static let shared = PodExpiryManager()

    @Published private(set) var pod: PodExpiry?
    @Published private(set) var quiet: PodQuiet?
    @Published private(set) var failedAt: Date?
    @Published private(set) var isWorking = false

    private let log = OSLog(category: "PodExpiryManager")
    private let defaults: UserDefaults
    private var pump: (() -> PumpManager?)?
    private var confirmed: ((String) -> Void)?
    private var changed: (() -> Void)?
    private var lastState: [String: Any]?
    private var observer: NSObjectProtocol?

    static let quietKey = "com.loopkit.Loop.podExpiryQuiet"
    /// A pod that does not answer is given up on after this long.
    static let patience: TimeInterval = 90

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        quiet = defaults.data(forKey: Self.quietKey).flatMap { try? JSONDecoder().decode(PodQuiet.self, from: $0) }
    }

    /// - pump: the pump manager now.
    /// - confirmed: an alert was confirmed with the pod; takes it off the screen and the notifications.
    /// - changed: the outcome of a try is known, for sharing with LoopFollow.
    func start(pump: @escaping () -> PumpManager?, confirmed: @escaping (String) -> Void, changed: @escaping () -> Void) {
        self.pump = pump
        self.confirmed = confirmed
        self.changed = changed
        if observer == nil {
            // Expiry comes with the clock, not with a change in the pump's state.
            observer = NotificationCenter.default.addObserver(forName: .LoopCompleted, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        update(state: pump()?.rawState)
    }

    /// The pump manager saved a new state.
    func update(state: [String: Any]?, now: Date = Date()) {
        #if targetEnvironment(simulator)
        lastState = Self.preview(now: now) ?? state
        #else
        lastState = state
        #endif
        refresh(now: now)
    }

    #if targetEnvironment(simulator)
    /// For looking at the banner in the simulator, where there is no pod: launch with
    /// POD_EXPIRY_PREVIEW=beeping, quiet or lastHour.
    private static func preview(now: Date) -> [String: Any]? {
        guard let kind = ProcessInfo.processInfo.environment["POD_EXPIRY_PREVIEW"] else { return nil }
        let start = Calendar.current.startOfDay(for: now)
        let hoursLeft: Double = kind == "lastHour" ? 0.6 : 5
        let stopsAt = start.addingTimeInterval((now.timeIntervalSince(start) / 600).rounded(.up) * 600 + hoursLeft * 3600)
        let slots: UInt8 = kind == "quiet" ? 0 : (kind == "lastHour" ? 1 << 2 : 1 << 7)
        return ["podState": ["alerts": slots, "expiresAt": stopsAt.addingTimeInterval(-PodExpiry.grace)] as [String: Any]]
    }
    #endif

    func refresh(now: Date = Date()) {
        let pod = PodExpiry.read(pumpManagerState: lastState, now: now)
        if let before = self.pod, let pod, before.isBeeping, !pod.isBeeping, !isWorking {
            // Confirmed some other way, as with "Ok" on the alert itself.
            remember(PodQuiet(at: now, by: PodQuiet.here))
        }
        // What is kept from an earlier pod never counts for this one: see `belongs(to:)`. A try
        // that failed is forgotten once the pod is quiet (OmnipodKit tries again by itself).
        if pod?.isBeeping != true, failedAt != nil, !isWorking { failedAt = nil }
        if pod != self.pod { self.pod = pod }
    }

    func banner(now: Date = Date()) -> PodExpiryBanner? {
        PodExpiryBanner.make(pod: pod, quiet: quiet, failedAt: failedAt, isWorking: isWorking, now: now)
    }

    /// Confirms the pod's expiry alerts so it stops beeping. Nothing happens when it does not beep.
    func stopBeeping(by person: String = PodQuiet.here, now: Date = Date()) async {
        refresh(now: now)
        guard let pump = pump?(), let pod, pod.isBeeping, !isWorking else { return }
        isWorking = true
        log.default("Stopping the pod's beeping, asked by %{public}@", person)
        var reached = true
        for identifier in pod.beepingAlerts {
            if let error = await Self.acknowledge(identifier, with: pump) {
                log.error("Confirming %{public}@ failed: %{public}@", identifier, String(describing: error))
                reached = false
            } else {
                confirmed?(identifier)
            }
        }
        let done = Date()
        update(state: pump.rawState, now: done)
        if reached, self.pod?.isBeeping != true {
            failedAt = nil
            remember(PodQuiet(at: done, by: person))
        } else {
            failedAt = done
        }
        isWorking = false
        changed?()
    }

    private func remember(_ quiet: PodQuiet?) {
        guard quiet != self.quiet else { return }
        self.quiet = quiet
        defaults.set(quiet.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.quietKey)
    }

    private struct NoAnswer: LocalizedError {
        var errorDescription: String? { "The pod did not answer" }
    }

    /// Lets the first answer through: the pump manager's, or the wait running out.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func take() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }

    /// The pump manager's answer: nil when the alert is confirmed (or was not open).
    private static func acknowledge(_ identifier: String, with pump: PumpManager) async -> Error? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            let once = Once()
            pump.acknowledgeAlert(alertIdentifier: identifier) { error in
                if once.take() { continuation.resume(returning: error) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) {
                if once.take() { continuation.resume(returning: NoAnswer()) }
            }
        }
    }

    // MARK: - For LoopFollow

    /// The `pod` part of the alert state document; nil when there is no expired pod that still works.
    /// Times are whole minutes, so the pod's own small clock corrections do not count as a change.
    func document(now: Date) -> [String: Any]? {
        guard let pod, now >= pod.expiredAt, now < pod.stopsAt else { return nil }
        return Self.document(pod: pod, quiet: quiet, failedAt: failedAt)
    }

    nonisolated static func document(pod: PodExpiry, quiet: PodQuiet?, failedAt: Date?) -> [String: Any] {
        func minute(_ date: Date) -> String {
            CareAlertNightscout.dateString(Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60))
        }
        let quiet = quiet.flatMap { $0.belongs(to: pod) ? $0 : nil }
        let failedAt = failedAt.flatMap { $0 >= pod.expiredAt ? $0 : nil }
        return [
            "expiredAt": minute(pod.expiredAt),
            "stopsAt": minute(pod.stopsAt),
            "beeping": pod.isBeeping,
            "quietAt": quiet.map { CareAlertNightscout.dateString($0.at) } ?? NSNull(),
            "quietBy": quiet?.by ?? NSNull(),
            "failedAt": failedAt.map(CareAlertNightscout.dateString) ?? NSNull(),
        ]
    }
}
