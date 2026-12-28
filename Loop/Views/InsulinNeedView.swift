//
//  InsulinNeedView.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  Sets insulin needs in percent: how much, how long, on. In Loop it is turned on at once; from
//  LoopFollow it is sent to Loop. The words are Norwegian as they stand, as on the Kompass page:
//  written for one family.
//

import SwiftUI

/// What the screen shows and does; each app gives it its own way of turning on and off.
@MainActor
final class InsulinNeedModel: ObservableObject {
    struct Host {
        /// Why nothing can be turned on from here now; nil when it can.
        var blocked: @MainActor () -> String? = { nil }
        /// Turning off can work where turning on does not (a Loop that has not been updated).
        var canTurnOff: @MainActor () -> Bool = { true }
        /// Asks for Face ID or the code. Only for more insulin than usual.
        var confirm: @MainActor (_ reason: String) async -> Bool
        var turnOn: @MainActor (InsulinNeed.Request) async throws -> Void
        var turnOff: @MainActor () async throws -> Void
        /// Said when it is done: nil when the screen shows it anyway.
        var doneNote: String?
        /// Said under the button: when it takes effect.
        var effectNote: String
    }

    @Published var current: InsulinNeed.Current?
    @Published private(set) var isWorking = false
    @Published private(set) var note: String?
    @Published var error: String?

    let host: Host

    init(host: Host) {
        self.host = host
    }

    /// True when it was turned on (or sent).
    func turnOn(_ request: InsulinNeed.Request) async -> Bool {
        guard !isWorking else { return false }
        error = nil
        note = nil
        do {
            _ = try InsulinNeed.checked(request)
        } catch {
            self.error = error.localizedDescription
            return false
        }
        if request.percent > 100, await !host.confirm("Bekreft \(InsulinNeed.effect(request.percent))") { return false }
        return await work { try await self.host.turnOn(request) }
    }

    func turnOff() async -> Bool {
        guard !isWorking else { return false }
        error = nil
        note = nil
        return await work { try await self.host.turnOff() }
    }

    /// What was said about the last try is old news when the screen is opened again.
    func forgetMessages() {
        guard !isWorking else { return }
        note = nil
        error = nil
    }

    private func work(_ action: () async throws -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await action()
            note = host.doneNote
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

struct InsulinNeedView: View {
    @ObservedObject var model: InsulinNeedModel
    /// What the app adds on top (LoopFollow: what became of the command it sent).
    var top: AnyView?
    /// Opens the overrides saved in Loop.
    var openPresets: (() -> Void)?
    /// Called when it was turned on or off, where that closes the screen.
    var onChanged: (() -> Void)?

    @State private var percent = 100
    @State private var period = Period.hours
    @State private var end = Date().addingTimeInterval(2 * 3600)
    @State private var startsLater = false
    @State private var start = Date()
    /// The quick length chosen; nil after a time was picked by hand.
    @State private var hours: Int? = 2
    /// The one that ran when the choices were last filled in.
    @State private var filledFrom: InsulinNeed.Current?

    enum Period: Hashable {
        case untilOff, hours
    }

    private let tint = Color.purple

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let top { top }
                if let current = model.current, !current.isOver() {
                    currentCard(current)
                }
                percentCard
                periodCard
                if let blocked = model.host.blocked() {
                    line(blocked, symbol: "exclamationmark.triangle.fill", color: .orange)
                }
                if let error = model.error {
                    line(error, symbol: "exclamationmark.triangle.fill", color: .red)
                }
                if let note = model.note {
                    line(note, symbol: "checkmark.circle.fill", color: .green)
                }
                about
                if let openPresets {
                    Button(action: openPresets) {
                        card {
                            HStack {
                                Text("Lagrede overstyringer").font(.subheadline)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { turnOnButton }
        .onAppear {
            fillIn()
            moveEnd()
        }
        .onDisappear { model.forgetMessages() }
    }

    /// Starts from what runs now, so changing the percent keeps the period and the other way round.
    /// Only when the screen comes up: a choice never moves under the finger.
    private func fillIn() {
        let current = model.current.flatMap { $0.isInsulinNeed && !$0.isOver() ? $0 : nil }
        guard current != filledFrom else { return }
        filledFrom = current
        percent = current?.percent ?? 100
        startsLater = current.map { $0.start > Date() } ?? false
        start = startsLater ? current?.start ?? Date() : Date()
        period = current != nil && current?.end == nil ? .untilOff : .hours
        if let end = current?.end {
            self.end = end
            hours = nil
        } else {
            hours = 2
        }
    }

    // MARK: Now

    private func currentCard(_ current: InsulinNeed.Current) -> some View {
        card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.isActive() ? "På nå" : "Starter senere").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(current.isInsulinNeed ? InsulinNeed.text(current.percent) : "\(current.title) · \(InsulinNeed.text(current.percent))")
                        .font(.title2.weight(.semibold))
                    Text(current.when()).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { if await model.turnOff() { onChanged?() } }
                } label: {
                    Text("Skru av").font(.headline).padding(.horizontal, 6).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.isWorking || !model.host.canTurnOff())
            }
        }
    }

    // MARK: How much

    private var percentCard: some View {
        card {
            VStack(spacing: 12) {
                HStack {
                    stepButton("minus", change: -InsulinNeed.step)
                    Spacer()
                    VStack(spacing: 0) {
                        Text(InsulinNeed.text(percent))
                            .font(.system(size: 52, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(percent == 100 ? Color.primary : tint)
                            .contentTransition(.numericText())
                        Text(InsulinNeed.effect(percent)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer()
                    stepButton("plus", change: InsulinNeed.step)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(InsulinNeed.picks, id: \.self) { pick in
                        chip(InsulinNeed.text(pick), selected: percent == pick) { percent = pick }
                    }
                }
                if percent >= InsulinNeed.muchMore || percent <= InsulinNeed.muchLess {
                    Label(percent > 100 ? "Dette er mye mer insulin enn vanlig. Følg godt med på blodsukkeret." : "Dette er mye mindre insulin enn vanlig. Blodsukkeret kan stige raskt.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func stepButton(_ symbol: String, change: Int) -> some View {
        Button {
            withAnimation(.snappy) {
                percent = min(max(percent + change, InsulinNeed.range.lowerBound), InsulinNeed.range.upperBound)
            }
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .background(tint.opacity(0.14), in: Circle())
                .foregroundStyle(tint)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(change > 0 ? "Mer insulin" : "Mindre insulin")
    }

    // MARK: How long

    private var periodCard: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Hvor lenge", selection: $period) {
                    Text("I et tidsrom").tag(Period.hours)
                    Text("Til jeg skrur av").tag(Period.untilOff)
                }
                .pickerStyle(.segmented)
                if period == .hours {
                    HStack(spacing: 6) {
                        ForEach(InsulinNeed.hourPicks, id: \.self) { pick in
                            chip("\(pick) t", selected: hours == pick) {
                                hours = pick
                                end = (startsLater ? start : Date()).addingTimeInterval(Double(pick) * 3600)
                            }
                        }
                    }
                }
                Toggle(isOn: $startsLater.animation(.snappy)) {
                    Text("Start senere").font(.subheadline)
                }
                .onChange(of: startsLater) { moveEnd() }
                if startsLater {
                    DatePicker("Fra", selection: $start, displayedComponents: .hourAndMinute)
                        .font(.subheadline)
                        .onChange(of: start) { moveEnd() }
                }
                if period == .hours {
                    DatePicker("Til", selection: Binding(get: { end }, set: { end = $0; hours = nil }), displayedComponents: .hourAndMinute)
                        .font(.subheadline)
                }
                Text(summary).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Keeps the length chosen with a quick button when the start moves.
    private func moveEnd() {
        guard let hours else { return }
        end = (startsLater ? start : Date()).addingTimeInterval(Double(hours) * 3600)
    }

    private func request(now: Date = Date()) -> InsulinNeed.Request {
        let start = startsLater ? InsulinNeed.next(self.start, from: now) : nil
        guard period == .hours else { return .init(percent: percent, start: start, end: nil) }
        if let hours { return .init(percent: percent, start: start, end: (start ?? now).addingTimeInterval(Double(hours) * 3600)) }
        // From the minute after the start, so the same time is a day later, not no time at all.
        return .init(percent: percent, start: start, end: InsulinNeed.next(end, from: (start ?? now).addingTimeInterval(60)))
    }

    private var summary: String {
        let request = request()
        let current = InsulinNeed.Current(percent: percent, title: InsulinNeed.name, start: request.start ?? .distantPast, end: request.end)
        return "Gjelder \(request.start == nil ? "fra nå, " : "")\(current.when())."
    }

    // MARK: On

    private var turnOnButton: some View {
        VStack(spacing: 4) {
            Button {
                Task { if await model.turnOn(request()) { onChanged?() } }
            } label: {
                Group {
                    if model.isWorking {
                        ProgressView()
                    } else {
                        Text(turnOnTitle)
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
            .controlSize(.large)
            .disabled(percent == 100 || model.isWorking || model.host.blocked() != nil)
            Text(model.host.effectNote).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var turnOnTitle: String {
        if percent == 100 { return "Velg prosent" }
        let changes = model.current.map { $0.isInsulinNeed && !$0.isOver() } ?? false
        return "\(changes ? "Endre til" : "Skru på") \(InsulinNeed.text(percent))"
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 4) {
            if percent != 100 { Text(InsulinNeed.example(percent)) }
            Text("Gjelder alt Loop regner ut: basal, automatiske doser, korreksjoner og måltidsbolus. Insulin du skriver inn selv, endres ikke.")
            Text("Bare én overstyring kan være på. Skrur du på denne, slutter en annen. Høyvakten følger prosenten når den er over 100, og gir ingenting når den er under.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    // MARK: Pieces

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(selected ? AnyShapeStyle(tint) : AnyShapeStyle(Color(.tertiarySystemGroupedBackground)), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func line(_ text: String, symbol: String, color: Color) -> some View {
        Label {
            Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The screen with its title bar; `onDone` where it is shown as a sheet.
struct InsulinNeedScreen: View {
    @ObservedObject var model: InsulinNeedModel
    var top: AnyView?
    var openPresets: (() -> Void)?
    var onChanged: (() -> Void)?
    var onDone: (() -> Void)?

    var body: some View {
        NavigationView {
            InsulinNeedView(model: model, top: top, openPresets: openPresets, onChanged: onChanged)
                .navigationTitle(InsulinNeed.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if let onDone { Button("Ferdig", action: onDone) }
                    }
                }
        }
        .navigationViewStyle(.stack)
    }
}
