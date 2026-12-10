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
    @State private var criticalStatus: CareAlertCritical.Status?
    @Environment(\.scenePhase) private var scenePhase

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

            if manager.isEnabled {
                Section {
                    if let mute = manager.mute, mute.isActive(at: Date()) {
                        Label(muteText(mute), systemImage: "bell.slash.fill")
                            .foregroundColor(.orange)
                        Button(String(localized: "Turn On Again", comment: "Care alerts: end the mute of this phone")) {
                            manager.endMute()
                        }
                    } else {
                        Menu {
                            Button(String(localized: "For 1 Hour", comment: "Care alerts: mute this phone for an hour")) { manager.setMute(until: Date().addingTimeInterval(.hours(1)), by: manager.loopPhone.person) }
                            Button(String(localized: "For 3 Hours", comment: "Care alerts: mute this phone for three hours")) { manager.setMute(until: Date().addingTimeInterval(.hours(3)), by: manager.loopPhone.person) }
                            Button(String(localized: "Until Turned On Again", comment: "Care alerts: mute this phone until someone turns it on")) { manager.setMute(until: nil, by: manager.loopPhone.person) }
                        } label: {
                            Label(String(localized: "Mute This Phone", comment: "Care alerts: menu that mutes this phone's alerts"), systemImage: "bell.slash")
                        }
                    }
                } footer: {
                    Text("Muted, this phone shows no alerts; every LoopFollow still gets them. It can also be muted and turned on from LoopFollow. A low still comes here when no LoopFollow can be reached with a sound.", comment: "Care alerts: footer under the mute of this phone")
                }
            }

            if !open.isEmpty {
                Section {
                    ForEach(open) { episode in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: CareAlertText.name(episode.kind) + (episode.kind.usesGlucose ? " " + CareAlertText.glucose(episode.latestGlucose, unit: unit) : ""))
                                Text(verbatim: ackText(episode))
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if !episode.isAcknowledged {
                                Button(String(localized: "Confirm", comment: "Care alerts: confirm an open alert from the list")) {
                                    manager.acknowledgeHere(episode.id)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                } header: {
                    Text("Open Now", comment: "Care alerts: header above the open alerts")
                }
            }

            Section {
                ForEach(CareAlertKind.allCases) { kind in
                    NavigationLink {
                        CareAlertKindView(kind: kind)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CareAlertText.name(kind))
                            Text(verbatim: summary(kind))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            } header: {
                Text("The Alerts", comment: "Care alerts: header above the list of kinds")
            } footer: {
                Text("Tap one to choose how this phone gets it by day and at night, and to change the rule everyone shares.", comment: "Care alerts: footer under the list of kinds")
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
                DatePicker(String(localized: "Night From", comment: "Care alerts: night start"), selection: minuteBinding(\.start), displayedComponents: .hourAndMinute)
                DatePicker(String(localized: "Night Until", comment: "Care alerts: night end"), selection: minuteBinding(\.end), displayedComponents: .hourAndMinute)
                if usesCritical, let criticalStatus {
                    CareAlertCriticalStatusRow(status: criticalStatus)
                }
            } header: {
                Text("This Phone", comment: "Care alerts: header above what this phone wants")
            } footer: {
                Text("The name is what LoopFollow shows when someone confirms here. The night decides when this phone uses each alert's night choice.", comment: "Care alerts: footer under this phone's name and night")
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

            Section {
                Button(String(localized: "Use the Recommended Rules", comment: "Care alerts: reset the shared rules")) {
                    manager.resetRules()
                }
            } footer: {
                Text("Puts the rules everyone shares back to the recommended limits and times. What each phone has chosen stays.", comment: "Care alerts: footer under the reset button")
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(Text("Alerts", comment: "Care alerts: title"))
        .task {
            criticalStatus = usesCritical ? await CareAlertCritical.requestAuthorization() : await CareAlertCritical.status()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { criticalStatus = await CareAlertCritical.status() } }
        }
    }

    private var open: [CareAlertEpisode] {
        manager.state.episodes.filter(\.isOpen)
    }

    private func muteText(_ mute: CareAlertMute) -> String {
        let who = mute.by.flatMap { $0.isEmpty ? nil : $0 }
        guard let until = mute.until else {
            return who.map { String(format: String(localized: "Muted on this phone by %@, until someone turns it on again.", comment: "Care alerts: this phone is muted with no end (1: who)"), $0) }
                ?? String(localized: "Muted on this phone until someone turns it on again.", comment: "Care alerts: this phone is muted with no end")
        }
        return who.map { String(format: String(localized: "Muted on this phone by %1$@ until %2$@.", comment: "Care alerts: this phone is muted (1: who)(2: time)"), $0, CareAlertText.clock(until)) }
            ?? String(format: String(localized: "Muted on this phone until %@.", comment: "Care alerts: this phone is muted (1: time)"), CareAlertText.clock(until))
    }

    private var usesCritical: Bool {
        CareAlertKind.allCases.contains { kind in
            let choice = manager.loopPhone.choice(kind)
            return choice.day == .critical || choice.night == .critical
        }
    }

    private func summary(_ kind: CareAlertKind) -> String {
        let rule = manager.rules[kind] ?? .standard(kind)
        let here = CareAlertText.choiceSummary(manager.loopPhone.choice(kind))
        guard rule.isOn else {
            return String(localized: "Off for everyone", comment: "Care alert summary: the shared rule is off")
        }
        return CareAlertRuleText.short(rule, unit: unit) + " · " + here
    }

    private func ackText(_ episode: CareAlertEpisode) -> String {
        if let by = episode.ackBy, let at = episode.ackAt {
            return String(format: String(localized: "Confirmed by %1$@ %2$@", comment: "Care alerts: who confirmed and when (1: who)(2: time)"), by, CareAlertText.clock(at))
        }
        return String(format: String(localized: "Not confirmed yet. Since %@.", comment: "Care alerts: open and not confirmed (1: time)"), CareAlertText.clock(episode.startedAt))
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
        var text = status?.lastPushAt.map { String(format: String(localized: "Last push %@", comment: "Care alerts: last push (1: time)"), CareAlertText.clock($0)) }
            ?? String(localized: "Ready, nothing sent yet", comment: "Care alerts: subscriber ready")
        let wantsCritical = CareAlertKind.allCases.contains { let c = subscriber.delivery.choice($0); return c.day == .critical || c.night == .critical }
        if wantsCritical {
            text += " · " + (subscriber.criticalReady
                ? String(localized: "critical alerts on", comment: "Care alerts: this LoopFollow gets critical alerts through silent mode")
                : String(localized: "critical alerts not on there yet", comment: "Care alerts: this LoopFollow can't get critical alerts through silent mode"))
        }
        return text
    }

    private func subscriberHasProblem(_ subscriber: CareAlertSubscriber) -> Bool {
        subscriber.address == nil || manager.statuses[subscriber.id]?.error != nil
    }
}

/// Short texts for a shared rule.
enum CareAlertRuleText {
    /// "< 3.0", "> 14.0 for 30 min", "2 mg/dL/min under 10.0", "after 20 min".
    static func short(_ rule: CareAlertRule, unit: HKUnit) -> String {
        switch rule.kind {
        case .urgentLow, .low:
            return "< " + CareAlertText.glucose(rule.threshold, unit: unit)
        case .high:
            let limit = "> " + CareAlertText.glucose(rule.threshold, unit: unit)
            return rule.delay > 0 ? limit + " " + String(format: String(localized: "for %d min", comment: "Care alert summary: high for at least (1: minutes)"), rule.delay) : limit
        case .fallingFast:
            let rate = CareAlertText.rate(rule.rate ?? 3, unit: unit)
            guard rule.threshold < CareAlertRule.anyLevel else { return rate }
            return rate + " " + String(format: String(localized: "under %@", comment: "Care alert summary: falling fast only under (1: glucose)"), CareAlertText.glucose(rule.threshold, unit: unit))
        case .notLooping:
            return String(format: String(localized: "after %d min", comment: "Care alert summary: delay (1: minutes)"), rule.delay)
        case .pumpFailure:
            return String(localized: "On", comment: "Care alert rule summary: on")
        }
    }
}

/// Whether «Critical» really gets through silent mode on this phone.
struct CareAlertCriticalStatusRow: View {
    let status: CareAlertCritical.Status
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch status {
        case .enabled:
            Label(String(localized: "Critical alerts are on", comment: "Care alerts: critical alerts allowed"), systemImage: "exclamationmark.triangle.fill")
                .foregroundColor(.green)
        case .disabled:
            VStack(alignment: .leading, spacing: 4) {
                Label(String(localized: "Critical alerts are off for Loop: Critical is an ordinary notification with the melody now.", comment: "Care alerts: critical alerts turned off in Settings"), systemImage: "exclamationmark.triangle")
                    .foregroundColor(.orange)
                Button(String(localized: "Open Settings", comment: "Care alerts: open the app's settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        case .notSupported:
            Label(String(localized: "Apple has not approved critical alerts for Loop yet. Until then Critical is an ordinary notification with the melody, which does not get through silent mode.", comment: "Care alerts: no critical alerts entitlement"), systemImage: "info.circle")
                .foregroundColor(.secondary)
        }
    }
}

/// One kind: how this phone gets it, and the rule everyone shares.
struct CareAlertKindView: View {
    let kind: CareAlertKind
    @ObservedObject private var manager = CareAlertManager.shared
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference
    @State private var criticalStatus: CareAlertCritical.Status?

    private var rule: CareAlertRule { manager.rules[kind] ?? .standard(kind) }
    private var unit: HKUnit { displayGlucosePreference.unit }
    private var choice: CareAlertChoice { manager.loopPhone.choice(kind) }

    var body: some View {
        List {
            levelSection(day: true)
            levelSection(day: false)
            if choice.day == .critical || choice.night == .critical, let criticalStatus {
                Section {
                    CareAlertCriticalStatusRow(status: criticalStatus)
                }
            }

            Section {
                if kind != .urgentLow {
                    Toggle(isOn: binding(\.isOn)) {
                        Text("On for Everyone", comment: "Care alert rule: on")
                    }
                }
                if rule.isOn || kind == .urgentLow {
                    if kind.hasRate {
                        Picker(String(localized: "Falling at Least", comment: "Care alert rule: falling fast rate"), selection: rateBinding) {
                            ForEach(Array(Set([2.0, 2.5, 3.0, rule.rate ?? 3])).sorted(), id: \.self) { rate in
                                Text(verbatim: CareAlertText.rate(rate, unit: unit)).tag(rate)
                            }
                        }
                        Picker(String(localized: "Only Under", comment: "Care alert rule: falling fast only under a level"), selection: binding(\.threshold)) {
                            ForEach(fallingLevels, id: \.self) { level in
                                if level >= CareAlertRule.anyLevel {
                                    Text("At Any Level", comment: "Care alert rule: falling fast at any glucose").tag(level)
                                } else {
                                    Text(verbatim: CareAlertText.glucose(level, unit: unit) + " " + unit.localizedShortUnitString).tag(level)
                                }
                            }
                        }
                    } else if kind.hasThreshold {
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
                }
            } header: {
                Text("Rule for Everyone", comment: "Care alerts: header above one shared rule")
            } footer: {
                Text(CareAlertText.explanation(kind) + " " + String(localized: "The rule is the same on every phone and can also be changed from LoopFollow.", comment: "Care alerts: footer under one shared rule"))
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(CareAlertText.name(kind))
        .task { criticalStatus = await CareAlertCritical.status() }
    }

    @ViewBuilder
    private func levelSection(day: Bool) -> some View {
        let night = manager.loopPhone.night
        Section {
            Picker(selection: Binding(
                get: { day ? choice.day : choice.night },
                set: { level in
                    var delivery = manager.loopPhone
                    var updated = choice
                    if day { updated.day = level } else { updated.night = level }
                    delivery.choices[kind] = updated
                    manager.update(delivery)
                    if level == .critical {
                        Task { criticalStatus = await CareAlertCritical.requestAuthorization() }
                    }
                }
            )) {
                ForEach(CareAlertLevel.allCases) { level in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CareAlertText.level(level))
                        Text(CareAlertText.levelDescription(level))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .tag(level)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            if day {
                Text("This Phone by Day", comment: "Care alerts: header above this phone's choice by day")
            } else {
                Text(String(format: String(localized: "This Phone at Night (%1$@–%2$@)", comment: "Care alerts: header above this phone's choice at night (1: from)(2: until)"), clock(night.start), clock(night.end)))
            }
        }
    }

    private func clock(_ minutes: Int) -> String {
        CareAlertText.clock(Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes * 60)))
    }

    private var fallingLevels: [Double] {
        let levels: [Double] = [144, 180, 216, CareAlertRule.anyLevel]
        return Array(Set(levels + [rule.threshold])).sorted()
    }

    private var rateBinding: Binding<Double> {
        Binding(get: { rule.rate ?? 3 }, set: { value in
            var rule = self.rule
            rule.rate = value
            manager.update(rule)
        })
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
