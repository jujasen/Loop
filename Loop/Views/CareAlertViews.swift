//
//  CareAlertViews.swift
//  Loop
//
//  The care alerts' settings, from the Watch screen: the switch, what this phone wants, the
//  shared rules, which LoopFollows Loop reaches, and what is open now.
//

import HealthKit
import LoopKit
import LoopKitUI
import SwiftUI

struct CareAlertSettingsList: View {
    @ObservedObject private var manager = CareAlertManager.shared
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference

    private var unit: HKUnit { displayGlucosePreference.unit }

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(get: { manager.isEnabled }, set: { manager.setEnabled($0) })) {
                    Text("Alerts", comment: "Care alerts: the switch")
                }
            } footer: {
                Text("Loop decides for everyone: this phone and every LoopFollow that has turned on «Alerts from Loop». An alert repeats until someone taps it and comes into the app, then stays quiet for a while unless it gets worse.", comment: "Care alerts: footer under the switch")
            }

            if !open.isEmpty {
                Section {
                    ForEach(open) { episode in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: CareAlertText.name(episode.kind) + (episode.kind.usesGlucose ? " " + CareAlertText.glucose(episode.latestGlucose, unit: unit) : ""))
                            Text(verbatim: ackText(episode))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("Open Now", comment: "Care alerts: header above the open alerts")
                }
            }

            Section {
                ForEach(CareAlertKind.allCases) { kind in
                    NavigationLink {
                        CareAlertRuleView(kind: kind)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CareAlertText.name(kind))
                            Text(verbatim: ruleSummary(manager.rules[kind] ?? .standard(kind)))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Button(String(localized: "Use the Recommended Rules", comment: "Care alerts: reset the shared rules")) {
                    manager.resetRules()
                }
            } header: {
                Text("Rules for Everyone", comment: "Care alerts: header above the shared rules")
            } footer: {
                Text("Can also be changed from LoopFollow.", comment: "Care alerts: footer under the shared rules")
            }

            Section {
                TextField(String(localized: "Name", comment: "Care alerts: this phone's name"), text: Binding(
                    get: { manager.loopPhone.person },
                    set: { name in
                        var delivery = manager.loopPhone
                        delivery.person = name
                        manager.update(delivery)
                    }
                ))
                ForEach(CareAlertKind.allCases) { kind in
                    choiceRow(kind)
                }
                nightRows
            } header: {
                Text("This Phone", comment: "Care alerts: header above what this phone wants")
            } footer: {
                Text("The name is what LoopFollow shows when someone confirms here. By day only: silent in the night, when the phone is by the child.", comment: "Care alerts: footer under this phone's choices")
            }

            Section {
                if manager.subscribers.isEmpty {
                    Text("No LoopFollow has asked for alerts yet. In LoopFollow: Alarms → Alerts from Loop.", comment: "Care alerts: no subscribers")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(manager.subscribers) { subscriber in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: subscriber.delivery.person)
                            Text(verbatim: subscriberStatus(subscriber))
                                .font(.footnote)
                                .foregroundColor(subscriberHasProblem(subscriber) ? .orange : .secondary)
                        }
                    }
                }
                Button(String(localized: "Look Again", comment: "Care alerts: fetch the subscriptions again")) {
                    manager.refreshSubscribers()
                }
            } header: {
                Text("LoopFollow", comment: "Care alerts: header above the LoopFollows Loop reaches")
            } footer: {
                if let error = manager.lastError {
                    Text(String(format: String(localized: "Sharing with Nightscout failed: %@", comment: "Care alerts: the state could not be shared (1: error)"), error))
                } else if let shared = manager.lastSharedAt {
                    Text(String(format: String(localized: "Shared with Nightscout %@.", comment: "Care alerts: when the state was last shared (1: time)"), CareAlertText.clock(shared)))
                }
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(Text("Alerts", comment: "Care alerts: title"))
    }

    private var open: [CareAlertEpisode] {
        manager.state.episodes.filter(\.isOpen)
    }

    private func ackText(_ episode: CareAlertEpisode) -> String {
        if let by = episode.ackBy, let at = episode.ackAt {
            return String(format: String(localized: "Confirmed by %1$@ %2$@", comment: "Care alerts: who confirmed and when (1: who)(2: time)"), by, CareAlertText.clock(at))
        }
        return String(format: String(localized: "Not confirmed yet. Since %@.", comment: "Care alerts: open and not confirmed (1: time)"), CareAlertText.clock(episode.startedAt))
    }

    private func ruleSummary(_ rule: CareAlertRule) -> String {
        guard rule.isOn else { return String(localized: "Off", comment: "Care alert rule off") }
        var parts: [String] = []
        if rule.kind.hasThreshold {
            parts.append((rule.kind == .high ? "> " : "< ") + CareAlertText.glucose(rule.threshold, unit: unit))
        }
        if rule.kind.hasDelay, rule.delay > 0 {
            parts.append(String(format: String(localized: "after %d min", comment: "Care alert summary: delay (1: minutes)"), rule.delay))
        }
        parts.append(rule.repeat > 0
            ? String(format: String(localized: "repeats every %d min", comment: "Care alert summary: repeat (1: minutes)"), rule.repeat)
            : String(localized: "once", comment: "Care alert summary: no repeat"))
        parts.append(String(format: String(localized: "quiet %d min after confirming", comment: "Care alert summary: quiet (1: minutes)"), rule.quiet))
        return parts.joined(separator: " · ")
    }

    private func choiceRow(_ kind: CareAlertKind) -> some View {
        let choice = manager.loopPhone.choice(kind)
        return Picker(CareAlertText.name(kind), selection: Binding<CareAlertSound?>(
            get: { choice.receive ? choice.sound : nil },
            set: { sound in
                var delivery = manager.loopPhone
                delivery.choices[kind] = CareAlertChoice(receive: sound != nil, sound: sound ?? choice.sound)
                manager.update(delivery)
            }
        )) {
            Text("Not Here", comment: "Care alerts: this phone does not get this kind").tag(CareAlertSound?.none)
            ForEach(CareAlertSound.allCases) { sound in
                Text(CareAlertText.sound(sound)).tag(CareAlertSound?.some(sound))
            }
        }
    }

    @ViewBuilder
    private var nightRows: some View {
        DatePicker(String(localized: "Night From", comment: "Care alerts: night start"), selection: minuteBinding(\.start), displayedComponents: .hourAndMinute)
        DatePicker(String(localized: "Night Until", comment: "Care alerts: night end"), selection: minuteBinding(\.end), displayedComponents: .hourAndMinute)
    }

    private func minuteBinding(_ keyPath: WritableKeyPath<CareAlertNight, Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(manager.loopPhone.night[keyPath: keyPath] * 60)) },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                var delivery = manager.loopPhone
                delivery.night[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                manager.update(delivery)
            }
        )
    }

    private func subscriberStatus(_ subscriber: CareAlertSubscriber) -> String {
        let status = manager.statuses[subscriber.id]
        if subscriber.address == nil {
            return String(localized: "Can't read its push address: scan Loop's QR code for remote commands again in LoopFollow.", comment: "Care alerts: a subscription Loop can't decrypt")
        }
        if let error = status?.error {
            return String(format: String(localized: "Last push failed: %@", comment: "Care alerts: push error (1: error)"), error)
        }
        if let last = status?.lastPushAt {
            return String(format: String(localized: "Last push %@", comment: "Care alerts: last push (1: time)"), CareAlertText.clock(last))
        }
        return String(localized: "Ready, nothing sent yet", comment: "Care alerts: subscriber ready")
    }

    private func subscriberHasProblem(_ subscriber: CareAlertSubscriber) -> Bool {
        subscriber.address == nil || manager.statuses[subscriber.id]?.error != nil
    }
}

/// One shared rule.
struct CareAlertRuleView: View {
    let kind: CareAlertKind
    @ObservedObject private var manager = CareAlertManager.shared
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference

    private var rule: CareAlertRule { manager.rules[kind] ?? .standard(kind) }
    private var unit: HKUnit { displayGlucosePreference.unit }

    var body: some View {
        List {
            Section {
                if kind != .urgentLow {
                    Toggle(isOn: binding(\.isOn)) {
                        Text("On", comment: "Care alert rule: on")
                    }
                }
                if kind.hasThreshold {
                    Stepper(value: thresholdBinding, in: thresholdRange, step: thresholdStep) {
                        HStack {
                            Text(kind == .high ? String(localized: "Over", comment: "Care alert rule: high limit") : String(localized: "Under", comment: "Care alert rule: low limit"))
                            Spacer()
                            Text(verbatim: CareAlertText.glucose(rule.threshold, unit: unit) + " " + unit.localizedShortUnitString)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if kind.hasDelay {
                    minutePicker(String(localized: "For at Least", comment: "Care alert rule: delay"), keyPath: \.delay, choices: kind == .notLooping ? [10, 15, 20, 30, 45, 60] : [0, 10, 15, 20, 30, 45, 60, 90, 120])
                }
                minutePicker(String(localized: "Repeat If Not Confirmed", comment: "Care alert rule: repeat"), keyPath: \.repeat, choices: kind == .urgentLow ? [5, 10, 15] : [0, 5, 10, 15, 20, 30, 60])
                minutePicker(String(localized: "Quiet After Confirming", comment: "Care alert rule: quiet"), keyPath: \.quiet, choices: kind == .urgentLow ? [5, 10, 15] : [15, 30, 45, 60, 90, 120, 180, 240])
            } footer: {
                Text(CareAlertText.explanation(kind))
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(CareAlertText.name(kind))
    }

    private func binding<T>(_ keyPath: WritableKeyPath<CareAlertRule, T>) -> Binding<T> {
        Binding(get: { rule[keyPath: keyPath] }, set: { value in
            var rule = self.rule
            rule[keyPath: keyPath] = value
            manager.update(rule)
        })
    }

    private func minutePicker(_ title: String, keyPath: WritableKeyPath<CareAlertRule, Int>, choices: [Int]) -> some View {
        Picker(title, selection: binding(keyPath)) {
            ForEach(Array(Set(choices + [rule[keyPath: keyPath]])).sorted(), id: \.self) { minutes in
                if minutes == 0 {
                    Text(keyPath == \CareAlertRule.repeat ? String(localized: "Never", comment: "Care alert rule: no repeat") : String(localized: "At Once", comment: "Care alert rule: no delay")).tag(0)
                } else {
                    Text(String(format: String(localized: "%d min", comment: "Care alert rule: minutes (1: minutes)"), minutes)).tag(minutes)
                }
            }
        }
    }

    private var isMmol: Bool { unit == .millimolesPerLiter }
    private var thresholdStep: Double { isMmol ? (kind == .high ? 0.5 : 0.1) : (kind == .high ? 10 : 1) }
    private var thresholdRange: ClosedRange<Double> {
        let mgdl: ClosedRange<Double> = kind == .urgentLow ? 40...70 : kind == .low ? 60...100 : 160...400
        return isMmol ? (mgdl.lowerBound / 18.0182).rounded(toPlaces: 1)...(mgdl.upperBound / 18.0182).rounded(toPlaces: 1) : mgdl
    }

    private var thresholdBinding: Binding<Double> {
        Binding(
            get: { isMmol ? (rule.threshold / 18.0182).rounded(toPlaces: 1) : rule.threshold.rounded() },
            set: { value in
                var rule = self.rule
                rule.threshold = isMmol ? value * 18.0182 : value
                manager.update(rule)
            }
        )
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
