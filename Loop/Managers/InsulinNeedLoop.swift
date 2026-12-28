//
//  InsulinNeedLoop.swift
//  Loop
//
//  Insulin needs in percent (see `InsulinNeed`) in Loop: made into an override, turned on here or
//  from LoopFollow, and told to the screen and the button at the bottom.
//

import Foundation
import LoopCore
import LoopKit
import LoopKitUI

extension InsulinNeed {
    /// The override a request runs as: a preset of its own, so Loop, Nightscout and LoopFollow all
    /// show it by name. The correction range is left as scheduled.
    static func override(for request: Request, trigger: TemporaryScheduleOverride.EnactTrigger, now: Date = Date()) throws -> TemporaryScheduleOverride {
        let (percent, start, end) = try checked(request, now: now)
        let settings = TemporaryScheduleOverrideSettings(targetRange: nil, insulinNeedsScaleFactor: Double(percent) / 100)
        let duration: TemporaryScheduleOverride.Duration = end.map { .finite($0.timeIntervalSince(start)) } ?? .indefinite
        let preset = TemporaryScheduleOverridePreset(symbol: symbol, name: overrideName(percent), settings: settings, duration: duration)
        return TemporaryScheduleOverride(context: .preset(preset), settings: settings, startDate: start, duration: duration, enactTrigger: trigger, syncIdentifier: UUID())
    }

    static func isInsulinNeed(_ override: TemporaryScheduleOverride) -> Bool {
        if case .preset(let preset) = override.context { return preset.symbol == symbol }
        return false
    }

    /// The override that runs or waits to start; nil when there is none.
    static func current(_ override: TemporaryScheduleOverride?, now: Date = Date()) -> Current? {
        guard let override, !override.hasFinished(relativeTo: now) else { return nil }
        let title: String
        switch override.context {
        case .preset(let preset): title = preset.symbol == symbol ? name : preset.name
        case .custom: title = "Egen overstyring"
        case .legacyWorkout: title = "Trening"
        case .preMeal: title = "Før måltid"
        }
        let percent = Int(((override.settings.insulinNeedsScaleFactor ?? 1) * 100).rounded())
        return Current(percent: percent, title: title, start: override.startDate, end: override.duration.isInfinite ? nil : override.scheduledEndDate)
    }
}

@MainActor
extension InsulinNeedModel {
    /// The screen in Loop: turned on and off at once.
    static func forLoop(_ loopManager: LoopDataManager) -> InsulinNeedModel {
        let model = InsulinNeedModel(host: Host(
            confirm: { reason in
                await withCheckedContinuation { continuation in
                    LocalAuthentication.deviceOwnerCheck(reason) { result in
                        if case .success = result { continuation.resume(returning: true) } else { continuation.resume(returning: false) }
                    }
                }
            },
            turnOn: { request in
                let override = try InsulinNeed.override(for: request, trigger: .local)
                await loopManager.enactOverride(override)
            },
            turnOff: { try await loopManager.cancelCurrentOverride() },
            doneNote: nil,
            effectNote: "Loop regner med det fra neste runde, innen 5 minutter."
        ))
        model.current = InsulinNeed.current(loopManager.settings.scheduleOverride)
        return model
    }
}
