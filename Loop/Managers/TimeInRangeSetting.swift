//
//  TimeInRangeSetting.swift
//  Loop
//
//  The range time in range is counted in, set here in Loop and shared through Nightscout, so
//  every LoopFollow counts the same (Julia, 12 December 2026: "man skal kunne sette time in range
//  i loop også skal det gjelder for alle i loop follow også").
//
//  It is not Loop's correction range: that is the narrow target Loop doses toward. This is the
//  wider band the chart shades, the statistics count and the insight's "in range" uses.
//

import Foundation

extension Notification.Name {
    /// The time-in-range range has changed: the chart, the statistics and the insight count again.
    static let timeInRangeChanged = Notification.Name("com.loopkit.Loop.timeInRangeChanged")
}

enum TimeInRangeSetting {
    static let mgdlPerMmol = 18.0182

    struct Preset: Identifiable, Equatable {
        var id: String
        var name: String
        var detail: String
        var low: Double
        var high: Double
    }

    /// The international standard, and the tighter range many families with small children aim for.
    static var presets: [Preset] {
        [
            Preset(id: "standard", name: String(localized: "Standard", comment: "Time in range preset: the international standard range 3.9–10"), detail: String(localized: "The usual range for type 1 diabetes", comment: "Time in range preset: what the standard range is"), low: 3.9, high: 10.0),
            Preset(id: "tight", name: String(localized: "Tight", comment: "Time in range preset: the tight range 3.9–7.8"), detail: String(localized: "Closer to a child without diabetes", comment: "Time in range preset: what the tight range is"), low: 3.9, high: 7.8),
        ]
    }

    static let lowBounds: ClosedRange<Double> = 3.0...6.0
    static let highBounds: ClosedRange<Double> = 6.5...14.0
    /// The range is never narrower than this.
    static let minimumWidth = 1.5

    /// In mmol/L, rounded to one decimal.
    static var mmol: (low: Double, high: Double) {
        (round1(BGChartSettings.shared.inRangeLowMGDL / mgdlPerMmol), round1(BGChartSettings.shared.inRangeHighMGDL / mgdlPerMmol))
    }

    static var mgdl: (low: Double, high: Double) {
        (BGChartSettings.shared.inRangeLowMGDL, BGChartSettings.shared.inRangeHighMGDL)
    }

    /// The preset that matches the range in use, nil for an own range.
    static var currentPreset: Preset? {
        let now = mmol
        return presets.first { abs($0.low - now.low) < 0.05 && abs($0.high - now.high) < 0.05 }
    }

    /// Kept within sensible limits: low 3.0–6.0, high 6.5–14, at least 1.5 apart.
    static func clamped(low: Double, high: Double) -> (low: Double, high: Double) {
        let low = round1(min(max(low, lowBounds.lowerBound), lowBounds.upperBound))
        let high = round1(min(max(high, max(highBounds.lowerBound, low + minimumWidth)), highBounds.upperBound))
        return (low, high)
    }

    /// Saves the range, in mmol/L, and tells the screens and LoopFollow.
    @MainActor
    static func set(low: Double, high: Double) {
        let range = clamped(low: low, high: high)
        let settings = BGChartSettings.shared
        // The standard range is kept as the exact numbers it has always had, 70–180 mg/dL.
        let lowMGDL = abs(range.low - 3.9) < 0.05 ? 70 : range.low * mgdlPerMmol
        let highMGDL = abs(range.high - 10) < 0.05 ? 180 : range.high * mgdlPerMmol
        guard abs(settings.inRangeLowMGDL - lowMGDL) > 0.01 || abs(settings.inRangeHighMGDL - highMGDL) > 0.01 else { return }
        settings.inRangeLowMGDL = lowMGDL
        settings.inRangeHighMGDL = highMGDL
        NotificationCenter.default.post(name: .timeInRangeChanged, object: nil)
        CareAlertManager.shared.timeInRangeChanged()
    }

    /// As shared in Loop's state document in Nightscout: mg/dL, as LoopFollow keeps its lines.
    static var document: [String: Any] {
        ["low": mgdl.low, "high": mgdl.high]
    }

    static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    static func text(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    /// "3.9–10.0".
    static var rangeText: String {
        "\(text(mmol.low))–\(text(mmol.high))"
    }
}
