//
//  CareAlertCritical.swift
//  Loop
//
//  «Critical» is an ordinary notification sent as a critical alert, like Dexcom's: the melody at
//  full volume, also when the phone is on silent or in a Focus. iOS only lets an app do that once
//  Apple has granted it the critical alerts entitlement; until then iOS says «not supported» and a
//  critical alert arrives as an ordinary notification with the melody.
//

import Foundation
import UserNotifications

enum CareAlertCritical {
    enum Status: Equatable {
        /// Granted by Apple and allowed on this phone.
        case enabled
        /// Granted, but turned off in the phone's notification settings.
        case disabled
        /// The app has no critical alerts entitlement (yet).
        case notSupported
    }

    static func status() async -> Status {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.criticalAlertSetting {
        case .enabled: return .enabled
        case .disabled: return .disabled
        default: return .notSupported
        }
    }

    /// Asks for critical alerts along with the usual; iOS ignores it without the entitlement.
    @discardableResult
    static func requestAuthorization() async -> Status {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge, .criticalAlert])
        return await status()
    }

    /// The melody, as a critical sound when the level is critical.
    static func sound(_ kind: CareAlertKind, level: CareAlertLevel) -> UNNotificationSound? {
        let name = UNNotificationSoundName(kind.soundFile)
        switch level {
        case .critical: return .criticalSoundNamed(name, withAudioVolume: 1.0)
        case .sound: return UNNotificationSound(named: name)
        case .silent, .off: return nil
        }
    }
}
