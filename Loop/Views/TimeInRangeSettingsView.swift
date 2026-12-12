//
//  TimeInRangeSettingsView.swift
//  Loop
//
//  Where the range time in range is counted in is chosen: a standard or a tight range, or an own.
//  It is shared with every LoopFollow.
//

import SwiftUI

struct TimeInRangeSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var low: Double
    @State private var high: Double

    init() {
        let now = TimeInRangeSetting.mmol
        _low = State(initialValue: now.low)
        _high = State(initialValue: now.high)
    }

    private var selectedPreset: TimeInRangeSetting.Preset? {
        TimeInRangeSetting.presets.first { abs($0.low - low) < 0.05 && abs($0.high - high) < 0.05 }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    RangeBar(low: low, high: high)
                        .padding(.vertical, 6)
                } footer: {
                    Text("Time in range on the status screen, the chart's green band and the insight are all counted in this range. It is not the correction range Loop doses toward.", comment: "Time in range settings: what the range is used for")
                }

                Section {
                    ForEach(TimeInRangeSetting.presets) { preset in
                        Button {
                            set(preset.low, preset.high)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "\(preset.name) · \(TimeInRangeSetting.text(preset.low))–\(TimeInRangeSetting.text(preset.high))")
                                        .foregroundColor(.primary)
                                    Text(preset.detail)
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if selectedPreset == preset {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                    }
                }

                Section {
                    Stepper(value: Binding(get: { low }, set: { set($0, high) }), in: TimeInRangeSetting.lowBounds, step: 0.1) {
                        row(String(localized: "Bottom of the range", comment: "Time in range settings: the bottom of the range"), low)
                    }
                    Stepper(value: Binding(get: { high }, set: { set(low, $0) }), in: TimeInRangeSetting.highBounds, step: 0.1) {
                        row(String(localized: "Top of the range", comment: "Time in range settings: the top of the range"), high)
                    }
                } header: {
                    Text("Own Range", comment: "Time in range settings: header over the steppers for an own range")
                } footer: {
                    Text("Shared through Nightscout: every LoopFollow counts time in range the same way, unless someone turns that off there.", comment: "Time in range settings: the range is shared with LoopFollow")
                }
            }
            .insetGroupedListStyle()
            .navigationBarTitle(Text("Time in Range", comment: "Title of the time in range settings"), displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { dismiss() }) {
                        Text("Done", comment: "Button that closes a settings screen")
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ value: Double) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(verbatim: "\(TimeInRangeSetting.text(value)) mmol/L")
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }

    private func set(_ newLow: Double, _ newHigh: Double) {
        let range = TimeInRangeSetting.clamped(low: newLow, high: newHigh)
        low = range.low
        high = range.high
        TimeInRangeSetting.set(low: range.low, high: range.high)
    }
}

/// The range drawn on a scale from 2 to 16 mmol/L: red below, green in it, yellow above.
private struct RangeBar: View {
    let low: Double
    let high: Double

    private static let scale: ClosedRange<Double> = 2...16

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = { (value: Double) -> CGFloat in
                    CGFloat((value - Self.scale.lowerBound) / (Self.scale.upperBound - Self.scale.lowerBound)) * width
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.yellow.opacity(0.35))
                    Rectangle().fill(Color.red.opacity(0.45)).frame(width: x(low))
                    Rectangle().fill(Color.green.opacity(0.55)).frame(width: x(high) - x(low)).offset(x: x(low))
                }
                .clipShape(Capsule())
            }
            .frame(height: 18)
            Text(verbatim: "\(TimeInRangeSetting.text(low))–\(TimeInRangeSetting.text(high)) mmol/L")
                .font(.title3.weight(.semibold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}
