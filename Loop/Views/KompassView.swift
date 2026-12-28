//
//  KompassView.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  The Kompass page: now, the patterns, the settings as a whole, the chat and what the AI knows
//  about him. Pictures first and few words; every explanation is one tap away (Julia,
//  18 December 2026: "minimalistisk, visuelt fremfor tekst, men med mulighet for å få
//  forklaringer på ting om man trenger det").
//
//  The words are Norwegian as they stand: the page is written for one family.
//

import SwiftUI

// MARK: - Colors and words

enum KompassLook {
    static func color(_ level: KompassDocument.Now.Level) -> Color {
        switch level {
        case .calm: return .green
        case .watch: return .yellow
        case .act: return .orange
        case .low: return .red
        }
    }

    static func word(_ level: KompassDocument.Now.Level) -> String {
        switch level {
        case .calm: return "Rolig"
        case .watch: return "Følg med"
        case .act: return "Gjør noe"
        case .low: return "Lavt"
        }
    }

    static func color(_ state: KompassDocument.Settings.State) -> Color {
        switch state {
        case .stable: return .green
        case .weak: return .orange
        case .strong: return .red
        case .unsure: return Color(.systemGray3)
        }
    }

    static func word(_ state: KompassDocument.Settings.State) -> String {
        switch state {
        case .stable: return "stabil"
        case .weak: return "for svak"
        case .strong: return "for sterk"
        case .unsure: return "usikker"
        }
    }

    static func color(_ tone: KompassDocument.Pattern.Tone) -> Color {
        switch tone {
        case .high: return .orange
        case .low: return .red
        case .swing: return .purple
        case .good: return .green
        }
    }

    static func symbol(reason kind: String) -> String {
        switch kind {
        case "meal": return "fork.knife"
        case "insulin": return "drop.fill"
        case "pattern": return "repeat"
        case "settings": return "slider.horizontal.3"
        case "body": return "figure.child"
        case "device": return "sensor.tag.radiowaves.forward"
        default: return "circle.dotted"
        }
    }

    static func lane(_ key: String) -> String {
        switch key {
        case "basal": return "Basal"
        case "carb_ratio": return "Karbofaktor"
        case "sensitivity": return "Følsomhet"
        case "target": return "Mål"
        case "high_watch": return "Høyvakt"
        default: return key
        }
    }

    static func kroner(_ dollars: Double?) -> String? {
        guard let dollars, dollars > 0 else { return nil }
        // Roughly; the point is the size of it.
        return String(format: "%.2f kr", dollars * 10.5).replacingOccurrences(of: ".", with: ",")
    }

    static func clock(_ date: Date) -> String {
        Kompass.clock(date, .current)
    }
}

/// A card on the page.
private struct KompassCard<Content: View>: View {
    var title: String
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                trailing
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A sheet with a title and words to read.
private struct KompassExplanation: View {
    var title: String
    var parts: [(heading: String?, text: String)]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        VStack(alignment: .leading, spacing: 4) {
                            if let heading = part.heading {
                                Text(heading).font(.subheadline.weight(.semibold))
                            }
                            Text(part.text).font(.body).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - The page

/// The page with its title bar; `onDone` where it is shown as a sheet.
struct KompassScreen: View {
    @ObservedObject var store: KompassStore
    /// Rows the app adds at the bottom (in Loop: the settings sets).
    var more: AnyView? = nil
    var onDone: (() -> Void)? = nil

    var body: some View {
        NavigationView {
            KompassView(store: store, more: more)
                .navigationTitle(Kompass.name)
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

struct KompassView: View {
    @ObservedObject var store: KompassStore
    var more: AnyView? = nil
    @Environment(\.scenePhase) private var scenePhase

    @State private var explaining: Explaining?
    @State private var showingChat = false
    @State private var showingAbout = false

    enum Explaining: Identifiable {
        case now
        case pattern(KompassDocument.Pattern)
        case lane(KompassDocument.Settings.Lane)
        case interplay
        case package(KompassDocument.Settings.Package)

        var id: String {
            switch self {
            case .now: return "now"
            case .pattern(let pattern): return "pattern-" + pattern.id
            case .lane(let lane): return "lane-" + lane.key
            case .interplay: return "interplay"
            case .package(let package): return "package-" + package.id
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let document = store.document {
                    KompassNowCard(store: store, document: document) { explaining = .now }
                    KompassPatternsCard(store: store, document: document) { explaining = .pattern($0) }
                    KompassSettingsCard(store: store, document: document, explain: { explaining = $0 })
                } else {
                    firstTime
                }
                askCard
                aboutCard
                if let more { more }
                footer
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .refreshable { await store.open() }
        .task {
            await store.open()
            // While the page stays open the number and the chart follow the sensor. The AI is
            // asked only with the buttons.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                await store.refreshReadings()
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await store.open() } }
        }
        .sheet(item: $explaining) { what in
            switch what {
            case .now:
                if let now = store.document?.now {
                    KompassExplanation(title: "Akkurat nå", parts:
                        [(nil, now.explanation), ("Videre", now.aheadText), ("Lurt nå", now.advice)]
                            + now.why.map { ($0.label, $0.detail) })
                }
            case .pattern(let pattern):
                KompassPatternSheet(store: store, pattern: pattern)
            case .lane(let lane):
                KompassLaneSheet(store: store, lane: lane)
            case .interplay:
                if let settings = store.document?.settings {
                    KompassExplanation(title: "Innstillingene samlet", parts:
                        [(nil, settings.verdict), ("Hvordan de spiller sammen", settings.interplay)]
                            + settings.others.map { ("\($0.name) · \(KompassLook.word($0.state))", $0.note) })
                }
            case .package(let package):
                KompassExplanation(title: package.title, parts:
                    [(nil, package.explanation), ("Endringene", package.changes.map { "• " + $0.labelWithoutSet }.joined(separator: "\n"))])
            }
        }
        .sheet(isPresented: $showingChat) { KompassChatView(store: store) }
        .sheet(isPresented: $showingAbout) { KompassAboutView(store: store) }
    }

    private var firstTime: some View {
        KompassCard(title: "Nå") {
            switch store.phase {
            case .offline(let message):
                Label(message, systemImage: "exclamationmark.triangle").font(.subheadline)
                Button("Prøv igjen") { Task { await store.open() } }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle").font(.subheadline)
                Button("Prøv igjen") { Task { await store.assess(force: true) } }
            case .idle:
                Text("Ingen vurdering ennå. En vurdering tar ofte 1–2 minutter og koster et par kroner, så den lages bare når du ber om den.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Lag vurdering") { Task { await store.assess(force: true) } }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
            case .loading, .thinking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(store.phase == .thinking ? "Ser på Walter for første gang. Det tar ofte 1–2 minutter, og du kan gå fra siden imens." : "Henter fra Nightscout …")
                        .font(.subheadline)
                }
            }
        }
    }

    private var askCard: some View {
        Button { showingChat = true } label: {
            KompassCard(title: "Spør") {
                HStack {
                    Text(store.chat.last.map { $0.text } ?? "Spør om Walter …")
                        .lineLimit(1)
                        .foregroundStyle(store.chat.isEmpty ? .secondary : .primary)
                    Spacer()
                    Image(systemName: "arrow.up.circle.fill").font(.title3).foregroundStyle(.tint)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
            }
        }
        .buttonStyle(.plain)
    }

    private var aboutCard: some View {
        Button { showingAbout = true } label: {
            KompassCard(title: "Om Walter") {
                HStack {
                    Text(store.memory.facts.isEmpty ? "Fortell AI-en det den bør vite" : "\(store.memory.facts.count) ting AI-en vet · brukes i alt")
                        .font(.subheadline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var footer: some View {
        if let document = store.document {
            let cost = KompassLook.kroner(document.cost).map { " · \($0)" } ?? ""
            Text("Én samlet vurdering fra \(document.by) kl. \(KompassLook.clock(document.createdAt))\(cost). Ny lages bare når du trykker «Ny vurdering», eller når høyvakten trenger en. AI-en ser ikke Loops prognose; vurderingen er dens egen.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }
}

// MARK: - 1 · Now

private struct KompassNowCard: View {
    @ObservedObject var store: KompassStore
    var document: KompassDocument
    var explain: () -> Void

    private var latest: KompassReading? { store.history.latest }

    private var arrow: String {
        guard let latest, let before = store.history.mmol(at: latest.date.addingTimeInterval(-900), within: 240) else { return "arrow.right" }
        let change = latest.mmol - before
        if change > 1.5 { return "arrow.up" }
        if change > 0.5 { return "arrow.up.right" }
        if change < -1.5 { return "arrow.down" }
        if change < -0.5 { return "arrow.down.right" }
        return "arrow.right"
    }

    private var status: AnyView {
        switch store.phase {
        case .thinking:
            return AnyView(HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Ser på det nå …").font(.caption).foregroundStyle(.secondary) })
        case .loading:
            return AnyView(ProgressView().controlSize(.small))
        default:
            return AnyView(Text(KompassLook.word(document.now.level))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(KompassLook.color(document.now.level).opacity(0.22), in: Capsule()))
        }
    }

    /// Whether what is shown is the current assessment.
    private var current: Bool {
        store.phase == .idle && !store.outdated()
    }

    var body: some View {
        KompassCard(title: "Nå", trailing: status) {
            KompassFreshness(store: store, document: document)
            Button(action: explain) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(Kompass.n(latest?.mmol ?? document.glucoseMmol)).font(.system(size: 40, weight: .semibold, design: .rounded))
                        Image(systemName: arrow).font(.title3.weight(.semibold))
                        Spacer()
                        if let latest {
                            Text("kl. \(KompassLook.clock(latest.date))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    KompassNowChart(readings: Array(store.history.readings(document.readingAt.addingTimeInterval(-3 * 3600), Date().addingTimeInterval(60))), document: document, range: store.host.range())
                        .frame(height: 110)
                    Text(document.now.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if !document.now.aheadText.isEmpty {
                        Label(document.now.aheadText, systemImage: "arrow.forward.circle").font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    KompassChips(reasons: document.now.why)
                    if !document.now.advice.isEmpty {
                        Label(document.now.advice, systemImage: "hand.point.right").font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .buttonStyle(.plain)
            .opacity(current ? 1 : 0.55)
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text("Helhet").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(document.summary).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("Vurdert kl. \(KompassLook.clock(document.createdAt)) ved \(Kompass.n(document.glucoseMmol))").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Forklar", action: explain).font(.caption.weight(.semibold))
            }
        }
    }
}

/// On top of «Nå»: whether this is the newest assessment, how old it is, and whether a new
/// one is on its way, so an old one is never taken for the newest (Julia, 19 December 2026).
private struct KompassFreshness: View {
    @ObservedObject var store: KompassStore
    var document: KompassDocument

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(now: context.date)
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let made = "kl. \(KompassLook.clock(document.createdAt)), \(document.age(now: now)) siden"
        switch store.phase {
        case .thinking:
            let seconds = Int(now.timeIntervalSince(store.thinkingSince ?? now))
            strip(color: .blue) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Lager ny vurdering · \(seconds / 60):\(String(format: "%02d", seconds % 60))").font(.subheadline.weight(.semibold))
                        Text("Tar ofte 1–2 min, og du kan gå fra siden imens. Under står den forrige, fra \(made).").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case .loading:
            strip(color: .blue) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Henter nye målinger … Under står vurderingen fra \(made).").font(.caption)
                }
            }
        case .offline(let message):
            strip(color: .orange) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Fikk ikke hentet nye målinger", systemImage: "wifi.exclamationmark").font(.subheadline.weight(.semibold))
                    Text("\(message) Under står vurderingen fra \(made).").font(.caption).foregroundStyle(.secondary)
                    Button("Prøv igjen") { Task { await store.open() } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        case .failed(let message):
            strip(color: .orange) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Fikk ikke laget ny vurdering", systemImage: "exclamationmark.triangle.fill").font(.subheadline.weight(.semibold))
                    Text("\(message) Under står den forrige, fra \(made).").font(.caption).foregroundStyle(.secondary)
                    Button("Prøv igjen") { Task { await store.assess(force: true) } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        case .idle where store.outdated(now: now):
            strip(color: .orange) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Gammel vurdering, fra \(made)").font(.subheadline.weight(.semibold))
                        Text((store.actionSinceAssessment ? "Mat eller insulin er lagt inn siden." : "Nye målinger har kommet siden.") + " En ny tar ofte 1–2 min og koster et par kroner.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Ny vurdering") { Task { await store.assess() } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        default:
            EmptyView()
        }
    }

    private func strip(color: Color, @ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct KompassChips: View {
    var reasons: [KompassDocument.Now.Reason]

    var body: some View {
        // Wraps to as many lines as it needs.
        FlowLayout(spacing: 6) {
            ForEach(reasons) { reason in
                Label(reason.label, systemImage: KompassLook.symbol(reason: reason.kind))
                    .font(.caption)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
            }
        }
    }
}

/// Lays its children out in rows, wrapping where they don't fit.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// The last three hours as they were, and the hours ahead as the AI itself expects them.
private struct KompassNowChart: View {
    var readings: [KompassReading]
    var document: KompassDocument
    var range: ClosedRange<Double>

    var body: some View {
        Canvas { context, size in
            let start = document.readingAt.addingTimeInterval(-3 * 3600)
            let ahead = Double(document.now.ahead.map(\.minutes).max() ?? 180) * 60
            let span: TimeInterval = 3 * 3600 + max(3 * 3600, ahead)
            let values = readings.map(\.mmol) + document.now.ahead.flatMap { [$0.low, $0.high] } + [range.upperBound + 1, 3]
            let top = min(24, (values.max() ?? 14) + 1)
            let bottom = max(1.5, min(3, (values.min() ?? 3) - 0.5))
            let chartHeight = size.height - 14
            func x(_ date: Date) -> CGFloat { CGFloat(date.timeIntervalSince(start) / span) * size.width }
            func y(_ mmol: Double) -> CGFloat { CGFloat(1 - (mmol - bottom) / (top - bottom)) * chartHeight }

            // The range the family aims for.
            context.fill(Path(CGRect(x: 0, y: y(range.upperBound), width: size.width, height: y(range.lowerBound) - y(range.upperBound))), with: .color(.green.opacity(0.12)))

            // What the AI expects: a band that widens with how unsure it is.
            let nowX = x(document.readingAt)
            if !document.now.ahead.isEmpty {
                var band = Path()
                band.move(to: CGPoint(x: nowX, y: y(document.glucoseMmol)))
                for step in document.now.ahead { band.addLine(to: CGPoint(x: x(document.readingAt.addingTimeInterval(Double(step.minutes) * 60)), y: y(step.high))) }
                for step in document.now.ahead.reversed() { band.addLine(to: CGPoint(x: x(document.readingAt.addingTimeInterval(Double(step.minutes) * 60)), y: y(step.low))) }
                band.closeSubpath()
                context.fill(band, with: .color(.purple.opacity(0.22)))
                var middle = Path()
                middle.move(to: CGPoint(x: nowX, y: y(document.glucoseMmol)))
                for step in document.now.ahead { middle.addLine(to: CGPoint(x: x(document.readingAt.addingTimeInterval(Double(step.minutes) * 60)), y: y((step.low + step.high) / 2))) }
                context.stroke(middle, with: .color(.purple), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
            }

            // What happened.
            var line = Path()
            var previous: Date?
            for reading in readings where reading.date >= start {
                let point = CGPoint(x: x(reading.date), y: y(reading.mmol))
                if let previous, reading.date.timeIntervalSince(previous) < 16 * 60 {
                    line.addLine(to: point)
                } else {
                    line.move(to: point)
                }
                previous = reading.date
            }
            context.stroke(line, with: .color(.primary), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

            var nowLine = Path()
            nowLine.move(to: CGPoint(x: nowX, y: 0))
            nowLine.addLine(to: CGPoint(x: nowX, y: chartHeight))
            context.stroke(nowLine, with: .color(.secondary.opacity(0.5)), lineWidth: 0.7)

            for (text, at, anchor) in [("−3 t", CGFloat(0), UnitPoint.bottomLeading), ("nå", nowX, UnitPoint.bottom), ("+\(Int(((span - 3 * 3600) / 3600).rounded())) t", size.width, UnitPoint.bottomTrailing)] {
                context.draw(Text(text).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: at, y: size.height), anchor: anchor)
            }
            for value in [range.lowerBound, range.upperBound] {
                context.draw(Text(Kompass.n(value, value == value.rounded() ? 0 : 1)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: size.width, y: y(value)), anchor: .trailing)
            }
        }
        .accessibilityLabel("Blodsukker de siste tre timene og hva AI-en venter de neste tre")
    }
}

// MARK: - 2 · Patterns

/// The real readings of the days the AI points at, drawn over each other.
struct KompassPatternPicture: View {
    var pattern: KompassDocument.Pattern
    var history: KompassHistory
    var range: ClosedRange<Double>
    var detailed = false
    var calendar: Calendar = .current

    private var hours: Double {
        let length = pattern.toHour - pattern.fromHour
        return length > 0 ? length : length + 24
    }

    /// Each day's readings as (hours into the window, mmol).
    private var days: [[(Double, Double)]] {
        pattern.dates.compactMap { key -> [(Double, Double)]? in
            guard let day = Kompass.date(dayKey: key, calendar) else { return nil }
            // A window over midnight starts the evening before the date it is named for.
            let start = pattern.toHour > pattern.fromHour ? day.addingTimeInterval(pattern.fromHour * 3600) : day.addingTimeInterval((pattern.fromHour - 24) * 3600)
            let points = history.readings(start, start.addingTimeInterval(hours * 3600)).map { ($0.date.timeIntervalSince(start) / 3600, $0.mmol) }
            return points.count >= 3 ? points : nil
        }
    }

    var body: some View {
        Canvas { context, size in
            let days = self.days
            let all = days.flatMap { $0.map(\.1) }
            let top = max(range.upperBound + 2, (all.max() ?? 12) + 0.5)
            let bottom = min(3, (all.min() ?? 3) - 0.3)
            let chartHeight = detailed ? size.height - 14 : size.height
            func x(_ hour: Double) -> CGFloat { CGFloat(hour / hours) * size.width }
            func y(_ mmol: Double) -> CGFloat { CGFloat(1 - (mmol - bottom) / (top - bottom)) * chartHeight }
            context.fill(Path(CGRect(x: 0, y: y(range.upperBound), width: size.width, height: y(range.lowerBound) - y(range.upperBound))), with: .color(.green.opacity(detailed ? 0.12 : 0.1)))
            for (index, day) in days.enumerated() {
                var line = Path()
                var previous: Double?
                for (hour, mmol) in day {
                    let point = CGPoint(x: x(hour), y: y(mmol))
                    if let previous, hour - previous < 0.3 {
                        line.addLine(to: point)
                    } else {
                        line.move(to: point)
                    }
                    previous = hour
                }
                context.stroke(line, with: .color(KompassLook.color(pattern.tone).opacity(index == 0 ? 1 : 0.55)), style: StrokeStyle(lineWidth: detailed ? 1.8 : 1.4, lineCap: .round, lineJoin: .round))
            }
            if detailed {
                let step = hours > 8 ? 3.0 : hours > 4 ? 2.0 : 1.0
                var hour = 0.0
                while hour <= hours + 0.01 {
                    let clock = Int((pattern.fromHour + hour).truncatingRemainder(dividingBy: 24))
                    context.draw(Text(String(format: "%02d", clock)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: x(hour), y: size.height), anchor: hour == 0 ? .bottomLeading : hour >= hours - 0.01 ? .bottomTrailing : .bottom)
                    hour += step
                }
                for value in [range.lowerBound, range.upperBound] {
                    context.draw(Text(Kompass.n(value, value == value.rounded() ? 0 : 1)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: size.width, y: y(value)), anchor: .trailing)
                }
            }
        }
    }
}

private struct KompassPatternsCard: View {
    @ObservedObject var store: KompassStore
    var document: KompassDocument
    var open: (KompassDocument.Pattern) -> Void

    /// "6 av 14 kvelder", with a word when it is new or on its way out.
    static func tag(_ pattern: KompassDocument.Pattern) -> String {
        switch pattern.state {
        case "new": return "\(pattern.count) · nytt"
        case "fading": return "\(pattern.count) · avtar"
        default: return pattern.count
        }
    }

    var body: some View {
        KompassCard(title: "Mønstre") {
            if document.patterns.isEmpty {
                Text("Ingen tydelige mønstre akkurat nå.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(document.patterns.enumerated()), id: \.element.id) { index, pattern in
                if index > 0 { Divider() }
                Button { open(pattern) } label: {
                    HStack(spacing: 12) {
                        KompassPatternPicture(pattern: pattern, history: store.history, range: store.host.range())
                            .frame(width: 72, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pattern.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            Text(Self.tag(pattern)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One pattern close up: the picture, why, and the family's say.
struct KompassPatternSheet: View {
    @ObservedObject var store: KompassStore
    var pattern: KompassDocument.Pattern
    @Environment(\.dismiss) private var dismiss

    enum Saying {
        case remove
        case reconsider
    }

    @State private var saying: Saying?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(pattern.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text("\(pattern.when) · \(KompassPatternsCard.tag(pattern)) · \(pattern.horizon == "days" ? "siste dager" : "over uker")").font(.caption).foregroundStyle(.secondary)
                    KompassPatternPicture(pattern: pattern, history: store.history, range: store.host.range(), detailed: true)
                        .frame(height: 170)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Hvorfor").font(.subheadline.weight(.semibold))
                        Text(pattern.cause).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(pattern.explanation).fixedSize(horizontal: false, vertical: true)
                    if !pattern.settings.isEmpty || !pattern.foods.isEmpty {
                        FlowLayout(spacing: 6) {
                            ForEach(pattern.settings, id: \.self) { key in
                                Label(KompassLook.lane(key), systemImage: "slider.horizontal.3").font(.caption).padding(.horizontal, 9).padding(.vertical, 5).background(Color(.secondarySystemBackground), in: Capsule())
                            }
                            ForEach(pattern.foods, id: \.self) { food in
                                Text(food).font(.caption).padding(.horizontal, 9).padding(.vertical, 5).background(Color(.secondarySystemBackground), in: Capsule())
                            }
                        }
                    }
                    Divider()
                    if let saying {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(saying == .remove ? "Hvorfor er dette ikke relevant?" : "Hva bør AI-en vite om dette?").font(.subheadline.weight(.semibold))
                            Text(saying == .remove ? "Mønsteret blir borte med en gang. AI-en husker det og tar det ikke med i neste vurdering." : "AI-en lager en ny vurdering med det du skriver. Det tar ofte 1–2 minutter og koster et par kroner.").font(.caption).foregroundStyle(.secondary)
                            TextField(saying == .remove ? "For eksempel: han var syk de dagene" : "For eksempel: de kveldene fikk han grøt før leggetid", text: $text, axis: .vertical)
                                .lineLimit(2...5)
                                .textFieldStyle(.roundedBorder)
                                .focused($focused)
                            HStack {
                                Button("Avbryt") { self.saying = nil; text = "" }
                                Spacer()
                                Button(saying == .remove ? "Fjern mønsteret" : "Revurder") {
                                    let words = text
                                    let what = saying
                                    dismiss()
                                    Task {
                                        if what == .remove {
                                            await store.remove(pattern, reason: words)
                                        } else {
                                            await store.reconsider(pattern, info: words)
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            Button { saying = .reconsider; focused = true } label: { Label("Revurder", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity) }
                            Button(role: .destructive) { saying = .remove; focused = true } label: { Label("Fjern", systemImage: "xmark").frame(maxWidth: .infinity) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Mønster")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 3 · The settings as a whole

private struct KompassLaneStrip: View {
    var lane: KompassDocument.Settings.Lane
    var height: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 1) {
                ForEach(lane.segments, id: \.self) { segment in
                    Rectangle()
                        .fill(KompassLook.color(segment.state).opacity(segment.state == .stable ? 0.55 : 0.9))
                        .frame(width: max(0, geometry.size.width * CGFloat(segment.toHour - segment.fromHour) / 24 - 1))
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct KompassSettingsCard: View {
    @ObservedObject var store: KompassStore
    var document: KompassDocument
    var explain: (KompassView.Explaining) -> Void

    @State private var confirming: KompassDocument.Settings.Package?

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach([KompassDocument.Settings.State.stable, .weak, .strong, .unsure], id: \.self) { state in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(KompassLook.color(state).opacity(state == .stable ? 0.55 : 0.9)).frame(width: 10, height: 10)
                    Text(KompassLook.word(state)).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        KompassCard(title: "Innstillingene samlet") {
            HStack(spacing: 8) {
                Color.clear.frame(width: 84, height: 1)
                HStack {
                    ForEach(["00", "06", "12", "18", "24"], id: \.self) { hour in
                        Text(hour).font(.caption2).foregroundStyle(.secondary)
                        if hour != "24" { Spacer() }
                    }
                }
            }
            ForEach(document.settings.lanes) { lane in
                Button { explain(.lane(lane)) } label: {
                    HStack(spacing: 8) {
                        Text(KompassLook.lane(lane.key)).font(.caption).frame(width: 84, alignment: .leading)
                        KompassLaneStrip(lane: lane)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            legend
            Button { explain(.interplay) } label: {
                HStack(alignment: .top) {
                    Text(document.settings.verdict).font(.subheadline).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "info.circle").foregroundStyle(.tint)
                }
            }
            .buttonStyle(.plain)
            ForEach(document.settings.packages) { package in
                packageView(package)
            }
        }
        // An alert, not a confirmation dialog: on iOS 26 the dialog is a popover that taps fall through.
        .alert(confirming?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { package in
            Button("Aktiver \(package.changes.count == 1 ? "endringen" : "\(package.changes.count) endringer")") {
                Task { await store.activate(package.changes) }
            }
            Button("Avbryt", role: .cancel) {}
        } message: { package in
            Text(package.changes.map(\.labelWithoutSet).joined(separator: "\n") + "\n\n" + store.host.activateNote)
        }
    }

    private func packageView(_ package: KompassDocument.Settings.Package) -> some View {
        let states = package.changes.map { store.progress(of: $0) }
        let working = states.contains(.working)
        let done = states.allSatisfy { $0 == .done }
        let failure = states.compactMap { state -> String? in
            if case .failed(let message) = state { return message }
            return nil
        }.first
        return VStack(alignment: .leading, spacing: 6) {
            Text(package.title).font(.subheadline.weight(.semibold))
            Text(package.why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(package.changes) { change in
                HStack(spacing: 6) {
                    switch store.progress(of: change) {
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    case .working: ProgressView().controlSize(.mini)
                    case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    case .idle: Image(systemName: "circle").foregroundStyle(.tertiary)
                    }
                    Text(change.labelWithoutSet).font(.caption)
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button("Se hvorfor") { explain(.package(package)) }
                if done {
                    Label("Aktivert", systemImage: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.green)
                } else {
                    Button(working ? "Aktiverer …" : failure == nil ? "Aktiver" : "Prøv igjen") { confirming = package }
                        .buttonStyle(.borderedProminent)
                        .disabled(working)
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// One setting through the day: what it is set to, and how the AI finds each stretch.
struct KompassLaneSheet: View {
    @ObservedObject var store: KompassStore
    var lane: KompassDocument.Settings.Lane
    @Environment(\.dismiss) private var dismiss

    private var values: [String] {
        let settings = store.history.settings
        func list(_ items: [KompassSettings.Item], _ digits: Int, _ unit: String) -> [String] {
            items.map { "Fra \(Kompass.clock(seconds: $0.start)): \(Kompass.n($0.value, digits)) \(unit)" }
        }
        switch lane.key {
        case "basal": return list(settings.basal, 2, "E/t")
        case "carb_ratio": return list(settings.carbRatio, 0, "g per E")
        case "sensitivity": return list(settings.sensitivity, 1, "mmol/L per E")
        case "target": return settings.targetLow.map { "Fra \(Kompass.clock(seconds: $0.start)): \(Kompass.n($0.value))–\(Kompass.n(KompassSettings.value(at: $0.start, in: settings.targetHigh)))" }
        case "high_watch":
            let watch = settings.highWatch
            let mode = settings.highWatchMode == "automatic" ? "Gir selv" : settings.highWatchMode == "suggest" ? "Foreslår" : "Av"
            return [mode, "Griper inn over \(Kompass.n(watch["highFromMmol"]))", "Startdose \(Kompass.n(watch["startUnits"], 2)) E"]
        default: return []
        }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    KompassLaneStrip(lane: lane, height: 18)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                }
                Section("Slik vurderer AI-en det") {
                    ForEach(lane.segments, id: \.self) { segment in
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 3).fill(KompassLook.color(segment.state)).frame(width: 6).padding(.vertical, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(format: "%02d–%02d · %@", segment.fromHour, segment.toHour, KompassLook.word(segment.state))).font(.subheadline.weight(.semibold))
                                if !segment.note.isEmpty { Text(segment.note).font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                Section("Satt til nå") {
                    ForEach(values, id: \.self) { Text($0).font(.subheadline) }
                }
            }
            .navigationTitle(KompassLook.lane(lane.key))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 4 · Ask

struct KompassChatView: View {
    @ObservedObject var store: KompassStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var confirming: InsightChatProposal?
    @FocusState private var focused: Bool

    private let starters = ["Hvorfor er han der han er nå?", "Hva er det viktigste å endre?", "Hvordan har kveldene vært i det siste?"]

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if store.chat.isEmpty {
                                Text("Samme AI som har laget vurderingen på siden. Spør om nå, om historikken eller om innstillingene.").font(.subheadline).foregroundStyle(.secondary)
                                ForEach(starters, id: \.self) { starter in
                                    Button(starter) { send(starter) }.buttonStyle(.bordered).font(.subheadline)
                                }
                            }
                            ForEach(store.chat) { message in
                                bubble(message).id(message.id)
                            }
                            if store.chatBusy {
                                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Tenker …").font(.subheadline).foregroundStyle(.secondary) }.id("busy")
                            }
                            if let error = store.chatError {
                                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: store.chat.count) {
                        withAnimation { proxy.scrollTo(store.chat.last?.id, anchor: .bottom) }
                    }
                }
                Divider()
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Spør om Walter …", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focused)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                    Button { send(text) } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.chatBusy)
                }
                .padding(10)
            }
            .navigationTitle("Spør")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !store.chat.isEmpty { Button("Tøm") { store.clearChat() } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } }
            }
            .alert("Aktiver endringen?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { proposal in
                Button("Aktiver") { Task { await store.activate([proposal]) } }
                Button("Avbryt", role: .cancel) {}
            } message: { proposal in
                Text(proposal.labelWithoutSet + "\n\n" + store.host.activateNote)
            }
        }
        .navigationViewStyle(.stack)
    }

    private func send(_ words: String) {
        text = ""
        Task { await store.ask(words) }
    }

    @ViewBuilder
    private func bubble(_ message: InsightChatMessage) -> some View {
        let mine = message.role == .user
        VStack(alignment: .leading, spacing: 8) {
            Text(message.text).fixedSize(horizontal: false, vertical: true)
            ForEach(message.proposals) { proposal in
                VStack(alignment: .leading, spacing: 4) {
                    Text(proposal.labelWithoutSet).font(.subheadline.weight(.semibold))
                    Text(proposal.explanation ?? proposal.why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    switch store.progress(of: proposal) {
                    case .done: Label("Aktivert", systemImage: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.green)
                    case .working: HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Aktiverer …").font(.caption) }
                    case .failed(let reason):
                        Text(reason).font(.caption).foregroundStyle(.orange)
                        Button("Prøv igjen") { confirming = proposal }.font(.caption.weight(.semibold))
                    case .idle: Button("Aktiver") { confirming = proposal }.font(.caption.weight(.semibold)).buttonStyle(.bordered).controlSize(.small)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(message.remember, id: \.self) { fact in
                if !store.memory.facts.contains(where: { $0.text == fact }) {
                    Button { Task { await store.addFact(fact) } } label: {
                        Label("Husk: \(fact)", systemImage: "plus.circle").font(.caption).multilineTextAlignment(.leading)
                    }
                }
            }
        }
        .padding(10)
        .background(mine ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 36)
    }
}

// MARK: - 5 · About him

struct KompassAboutView: View {
    @ObservedObject var store: KompassStore
    @Environment(\.dismiss) private var dismiss
    @State private var new = ""
    @State private var editing: KompassMemory.Fact?
    @State private var edited = ""
    @FocusState private var focused: Bool
    @FocusState private var editingFocused: Bool

    private let weekdays = [(2, "Man"), (3, "Tir"), (4, "Ons"), (5, "Tor"), (6, "Fre"), (7, "Lør"), (1, "Søn")]

    var body: some View {
        NavigationView {
            List {
                Section {
                    ForEach(store.memory.facts) { fact in
                        if editing?.id == fact.id {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Tekst", text: $edited, axis: .vertical).lineLimit(1...6).font(.subheadline).focused($editingFocused)
                                // The buttons are in the row itself: a keyboard toolbar does not show on iOS 26.
                                HStack {
                                    Button("Avbryt") { editing = nil }
                                    Spacer()
                                    Button("Lagre") {
                                        let id = fact.id
                                        let words = edited
                                        editing = nil
                                        Task { await store.changeFact(id, to: words) }
                                    }
                                    .disabled(edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.borderless)
                            }
                        } else {
                            Button {
                                edited = fact.text
                                editing = fact
                                editingFocused = true
                            } label: {
                                Text(fact.text).font(.subheadline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onDelete { offsets in
                        let facts = offsets.map { store.memory.facts[$0] }
                        Task { for fact in facts { await store.changeFact(fact.id, to: "") } }
                    }
                    HStack(alignment: .bottom) {
                        TextField("Noe AI-en bør vite …", text: $new, axis: .vertical).lineLimit(1...4).focused($focused)
                        if focused || !new.isEmpty {
                            Button("Legg til") {
                                let words = new
                                new = ""
                                focused = false
                                Task { await store.addFact(words) }
                            }
                            .buttonStyle(.borderless)
                            .disabled(new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } header: {
                    Text("Det AI-en vet om Walter")
                } footer: {
                    Text("Brukes som grunnlag i alle vurderinger, og veier tyngre enn det AI-en leser ut av tallene. Trykk for å endre, dra for å slette.")
                }
                Section {
                    HStack {
                        ForEach(weekdays, id: \.0) { day in
                            let on = store.memory.kindergartenWeekdays.contains(day.0)
                            Button(day.1) {
                                var days = store.memory.kindergartenWeekdays
                                if on { days.removeAll { $0 == day.0 } } else { days.append(day.0) }
                                Task { await store.setKindergarten(days) }
                            }
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(on ? Color.accentColor.opacity(0.25) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Barnehagedager")
                }
                let removed = store.memory.patternNotes.filter { $0.kind == .removed }
                if !removed.isEmpty {
                    Section {
                        ForEach(removed) { note in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(note.patternTitle).font(.subheadline.weight(.semibold))
                                Text("«\(note.text)»").font(.caption).foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Ta tilbake") { Task { await store.restore(note) } } }
                        }
                    } header: {
                        Text("Mønstre dere har fjernet")
                    } footer: {
                        Text("AI-en tar ikke disse med. Dra til venstre for å ta ett tilbake.")
                    }
                }
                if let error = store.memoryError {
                    Section { Label(error, systemImage: "exclamationmark.triangle").font(.caption) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Om Walter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}
