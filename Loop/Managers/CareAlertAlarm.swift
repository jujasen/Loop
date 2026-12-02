//
//  CareAlertAlarm.swift
//  Loop
//
//  An alert on «Alarm» rings like the Clock app's alarms: the kind's melody until someone stops
//  it, also when the phone is on silent or in a Focus (AlarmKit, iOS 26). «Stop» only silences it;
//  «Open» opens Loop and confirms, like a tap on the notification. One alarm per kind, so a repeat
//  replaces the last one, and a confirmation (here or in LoopFollow) or the end stops it.
//

import ActivityKit
import AlarmKit
import AppIntents
import Foundation
import SwiftUI
import os.log

enum CareAlertAlarm {
    enum Status: Equatable {
        case authorized
        case notDetermined
        case denied
        /// Older than iOS 26.
        case unavailable
    }

    private static let log = OSLog(category: "CareAlertAlarm")

    static var status: Status {
        guard #available(iOS 26.0, *) else { return .unavailable }
        switch AlarmManager.shared.authorizationState {
        case .authorized: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    /// Asks once; only works while Loop is in front.
    @discardableResult
    static func requestAuthorization() async -> Status {
        guard #available(iOS 26.0, *) else { return .unavailable }
        if AlarmManager.shared.authorizationState == .notDetermined {
            _ = try? await AlarmManager.shared.requestAuthorization()
        }
        return status
    }

    /// The same id for a kind every time.
    static func id(_ kind: CareAlertKind) -> UUID {
        let index = CareAlertKind.allCases.firstIndex(of: kind) ?? 0
        return UUID(uuidString: String(format: "CA4E0A1A-0000-4000-8000-%012d", index + 1))!
    }

    /// Whether the alarm is set; when not, the notification must play the melody.
    @discardableResult
    static func ring(_ kind: CareAlertKind, episodeID: String, title: String) async -> Bool {
        guard #available(iOS 26.0, *), status == .authorized else { return false }
        let id = id(kind)
        try? AlarmManager.shared.cancel(id: id)
        let open = AlarmButton(
            text: LocalizedStringResource(String.LocalizationValue(String(localized: "Open", comment: "Care alert alarm: button that opens Loop and confirms"))),
            textColor: .white,
            systemImageName: "checkmark.circle"
        )
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(String.LocalizationValue(title)), secondaryButton: open, secondaryButtonBehavior: .custom)
        } else {
            let stop = AlarmButton(
                text: LocalizedStringResource(String.LocalizationValue(String(localized: "Stop", comment: "Care alert alarm: button that silences the alarm"))),
                textColor: .white,
                systemImageName: "stop.circle"
            )
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(String.LocalizationValue(title)), stopButton: stop, secondaryButton: open, secondaryButtonBehavior: .custom)
        }
        let attributes = AlarmAttributes<CareAlertAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: CareAlertAlarmMetadata(kind: kind.rawValue, episodeID: episodeID),
            tintColor: kind.isLow || kind == .fallingFast ? .red : .orange
        )
        let configuration = AlarmManager.AlarmConfiguration<CareAlertAlarmMetadata>.alarm(
            schedule: .fixed(Date().addingTimeInterval(1)),
            attributes: attributes,
            secondaryIntent: ConfirmCareAlertIntent(episodeID: episodeID),
            sound: .named(kind.soundFile)
        )
        do {
            _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
            log.default("Alarm for %{public}@", kind.rawValue)
            return true
        } catch {
            log.error("Could not ring the alarm for %{public}@: %{public}@", kind.rawValue, String(describing: error))
            return false
        }
    }

    static func stop(_ kind: CareAlertKind) {
        guard #available(iOS 26.0, *) else { return }
        let id = id(kind)
        guard (try? AlarmManager.shared.alarms)?.contains(where: { $0.id == id }) == true else { return }
        try? AlarmManager.shared.stop(id: id)
        try? AlarmManager.shared.cancel(id: id)
    }
}

@available(iOS 26.0, *)
struct CareAlertAlarmMetadata: AlarmMetadata {
    var kind: String
    var episodeID: String
}

/// «Open» on the alarm: Loop opens and the alert is confirmed, like a tap on its notification.
struct ConfirmCareAlertIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Confirm Alert"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @Parameter(title: "Alert")
    var episodeID: String

    init() {}

    init(episodeID: String) {
        self.episodeID = episodeID
    }

    func perform() async throws -> some IntentResult {
        await MainActor.run { CareAlertManager.shared.acknowledgeHere(episodeID) }
        return .result()
    }
}
