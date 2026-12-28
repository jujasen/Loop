//
//  KompassStore.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  What the Kompass page holds on to and when it asks for something new. Opening the page only
//  reads Nightscout and shows the latest assessment; the AI is asked when someone presses a
//  button for it (Julia, 28 December 2026: "for treg og for dyr. trenger ikke å bli trigget hver
//  gang man går inn der"). The assessment and the family's words live in Nightscout, so both
//  phones show the same.
//

import Foundation
import SwiftUI
import UIKit

/// What each app gives Kompass.
struct KompassHost {
    /// "Loop" or "LoopFollow".
    var app: String
    var apiKey: @MainActor () -> String?
    var nightscout: KompassNightscout
    /// The range time in range is counted in, mmol/L.
    var range: @MainActor () -> ClosedRange<Double>
    /// Turns a change on in Loop and returns when Loop has done it; throws with Loop's reason.
    var activate: (InsightChatProposal) async throws -> Void
    /// Said under a proposal: where the change is made.
    var activateNote: String
    /// Told when what the family has said about him changes, here or on the other phone.
    var memoryChanged: @MainActor (KompassMemory) -> Void = { _ in }
}

enum KompassProgress: Equatable {
    case idle
    case working
    case done
    case failed(String)
}

@MainActor
final class KompassStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// Reading Nightscout.
        case loading
        /// Waiting for the AI.
        case thinking
        /// Nightscout could not be read when the page was opened.
        case offline(String)
        /// The assessment someone asked for did not come.
        case failed(String)
    }

    @Published private(set) var document: KompassDocument?
    @Published private(set) var memory = KompassMemory()
    @Published private(set) var history = KompassHistory()
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var chat: [InsightChatMessage] = []
    @Published private(set) var chatBusy = false
    @Published var chatError: String?
    @Published private(set) var progress: [String: KompassProgress] = [:]
    @Published var memoryError: String?

    /// When the AI was asked, while it works.
    @Published private(set) var thinkingSince: Date?

    let host: KompassHost
    private var running = false
    private var loadedFromDisk = false
    /// The question to the AI on its way. Owned here, not by the page, so leaving the page or
    /// switching tab does not throw the answer away (Julia, 19 December 2026: it failed and had
    /// to be asked again and again).
    private var assessing: Task<Void, Never>?

    init(host: KompassHost) {
        self.host = host
    }

    // MARK: On the phone

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("Kompass", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func read<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: Self.folder.appendingPathComponent(name)) else { return nil }
        return try? KompassDocument.decoder().decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? KompassDocument.encoder().encode(value) else { return }
        try? data.write(to: Self.folder.appendingPathComponent(name), options: .atomic)
    }

    /// What was on the phone at the last look; cheap to call again.
    func loadFromDisk() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        history = read("history.json", as: KompassHistory.self) ?? history
        document = read("document.json", as: KompassDocument.self)
        memory = read("memory.json", as: KompassMemory.self) ?? memory
        chat = read("chat.json", as: [InsightChatMessage].self) ?? []
    }

    // MARK: Opening the page

    /// Called every time the page comes on screen, and when it is pulled down. Shows what is at
    /// hand at once and reads what is new: readings, food, insulin, and an assessment made on the
    /// other phone. Never asks the AI, so it is quick and costs nothing.
    func open(now: Date = Date()) async {
        guard await readNightscout(now: now, failure: Phase.offline) else { return }
        phase = .idle
    }

    /// Asks the AI for a new assessment: only when someone presses a button for it, or the high
    /// watch needs one. `force` also when the one at hand still stands, for when the family has
    /// just told it something that changes the picture. While one is on its way, this waits for
    /// it instead of asking again.
    func assess(force: Bool = false, now: Date = Date()) async {
        guard await readNightscout(now: now, failure: Phase.failed) else { return }
        if !force, let document, document.stands(latestReading: history.latest?.date, latestAction: history.latestAction, now: now) {
            phase = .idle
            return
        }
        guard let reading = history.latest, now.timeIntervalSince(reading.date) < 6 * 3600 else {
            phase = .failed("Ingen blodsukkermålinger i Nightscout de siste timene.")
            return
        }
        let journal = KompassJournal(history: history, memory: memory, previous: document, now: now, range: host.range())
        let work = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.assess(journal: journal, reading: reading)
        }
        assessing = work
        await work.value
    }

    /// Reads what is new. False when it could not, or when an assessment was on its way: then that
    /// one has been waited for, and there is nothing more to do.
    private func readNightscout(now: Date, failure: (String) -> Phase) async -> Bool {
        loadFromDisk()
        if let assessing {
            await assessing.value
            return false
        }
        guard !running else { return false }
        running = true
        phase = .loading
        do {
            history = try await host.nightscout.refreshed(history, now: now)
            write(history, "history.json")
            await readMemory()
            if let stored = try? await host.nightscout.document(type: KompassDocument.type).flatMap(KompassDocument.init(json:)),
               stored.createdAt > (document?.createdAt ?? .distantPast) {
                document = withoutRemoved(stored)
                write(stored, "document.json")
            }
        } catch {
            running = false
            phase = failure(error.localizedDescription)
            return false
        }
        running = false
        return true
    }

    private func assess(journal: KompassJournal, reading: KompassReading) async {
        phase = .thinking
        thinkingSince = Date()
        // A little more time if the phone is put away meanwhile.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Kompass")
        defer {
            thinkingSince = nil
            assessing = nil
            UIApplication.shared.endBackgroundTask(background)
        }
        do {
            let new = try await KompassBrain.assess(journal: journal, reading: reading, apiKey: host.apiKey(), by: host.app)
            document = new
            write(new, "document.json")
            phase = .idle
            try? await host.nightscout.put(new.json(), id: KompassDocument.id)
        } catch {
            phase = .failed(KompassBrain.plainMessage(error))
        }
    }

    /// While the page stays open: the newest readings for the number and the chart, and food
    /// and insulin of the last hours. The AI is not asked; that happens when «Ny vurdering» is
    /// pressed.
    func refreshReadings(now: Date = Date()) async {
        guard !running, phase != .thinking else { return }
        if let fresh = try? await host.nightscout.refreshed(history, now: now, readingsOnly: true), fresh != history {
            history = fresh
        }
    }

    /// The assessment at hand no longer fits: a newer reading, or food or insulin since.
    func outdated(now: Date = Date()) -> Bool {
        guard let document else { return false }
        return !document.stands(latestReading: history.latest?.date, latestAction: history.latestAction, now: now)
    }

    /// Food or insulin entered after the assessment was asked for.
    var actionSinceAssessment: Bool {
        guard let document, let latest = history.latestAction else { return false }
        return latest > document.asked
    }

    /// What the family has told it, read again from Nightscout (the other phone may have written).
    func refreshMemory() async {
        loadFromDisk()
        await readMemory()
    }

    private func withoutRemoved(_ document: KompassDocument) -> KompassDocument {
        var document = document
        document.patterns.removeAll { memory.removed($0.id) }
        return document
    }

    // MARK: What the family has told it

    /// The memory in Nightscout; the first time, the notes from the old insight are brought over.
    private func readMemory() async {
        guard let found = try? await host.nightscout.document(type: KompassMemory.type) else {
            // Nightscout could not be asked, or has none yet.
            if !memory.migrated { await migrate() }
            return
        }
        if let stored = KompassMemory(json: found), stored.updatedAt >= memory.updatedAt, stored != memory {
            memory = stored
            write(memory, "memory.json")
            host.memoryChanged(stored)
        }
        if !memory.migrated { await migrate() }
    }

    private func migrate() async {
        guard let old = try? await host.nightscout.document(type: "loopInsight") else { return }
        let found = KompassMemory.factsFromOldInsight(old)
        var memory = self.memory
        for fact in found.facts where !memory.facts.contains(where: { $0.text == fact.text }) {
            memory.facts.append(fact)
        }
        if let weekdays = found.weekdays { memory.kindergartenWeekdays = weekdays }
        memory.migrated = true
        await save(memory)
    }

    private func save(_ new: KompassMemory) async {
        var new = new
        new.updatedAt = Date()
        memory = new
        write(new, "memory.json")
        host.memoryChanged(new)
        do {
            try await host.nightscout.put(new.json(), id: KompassMemory.id)
            memoryError = nil
        } catch {
            memoryError = "Kunne ikke lagre i Nightscout: \(error.localizedDescription)"
        }
    }

    func addFact(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !memory.facts.contains(where: { $0.text == text }) else { return }
        var memory = self.memory
        memory.facts.append(.init(text: text, date: Date()))
        await save(memory)
    }

    func changeFact(_ id: String, to text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var memory = self.memory
        guard let index = memory.facts.firstIndex(where: { $0.id == id }) else { return }
        if text.isEmpty {
            memory.facts.remove(at: index)
        } else {
            memory.facts[index].text = text
            memory.facts[index].date = Date()
        }
        await save(memory)
    }

    func setKindergarten(_ weekdays: [Int]) async {
        var memory = self.memory
        memory.kindergartenWeekdays = weekdays.sorted()
        await save(memory)
    }

    /// Takes a pattern away for good, with the family's reason. The AI hears of it the next time
    /// someone asks for an assessment.
    func remove(_ pattern: KompassDocument.Pattern, reason: String) async {
        await note(pattern, kind: .removed, text: reason)
    }

    /// Has a pattern looked at again with what the family adds: here the button asks the AI.
    func reconsider(_ pattern: KompassDocument.Pattern, info: String) async {
        await note(pattern, kind: .info, text: info)
        await assess(force: true)
    }

    private func note(_ pattern: KompassDocument.Pattern, kind: KompassMemory.PatternNote.Kind, text: String) async {
        var memory = self.memory
        memory.patternNotes.append(.init(
            patternID: pattern.id, patternTitle: pattern.title, patternCause: pattern.cause, kind: kind,
            text: text.trimmingCharacters(in: .whitespacesAndNewlines), date: Date(), by: host.app
        ))
        await save(memory)
        if kind == .removed, let document {
            self.document = withoutRemoved(document)
        }
    }

    func restore(_ note: KompassMemory.PatternNote) async {
        var memory = self.memory
        memory.patternNotes.removeAll { $0.id == note.id }
        await save(memory)
    }

    // MARK: Turning a proposal on

    func progress(of change: InsightChatProposal) -> KompassProgress {
        progress[change.id] ?? .idle
    }

    func activate(_ changes: [InsightChatProposal]) async {
        for change in changes where progress(of: change) != .done {
            progress[change.id] = .working
            do {
                try await host.activate(change)
                progress[change.id] = .done
            } catch {
                progress[change.id] = .failed(error.localizedDescription)
                return
            }
        }
        // The settings have changed: read them again, so the next assessment knows.
        if let fresh = try? await host.nightscout.refreshed(history) {
            history = fresh
            write(fresh, "history.json")
        }
    }

    // MARK: The chat

    func ask(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !chatBusy else { return }
        loadFromDisk()
        chat.append(InsightChatMessage(role: .user, text: text, date: Date()))
        chatBusy = true
        chatError = nil
        defer {
            chatBusy = false
            write(Array(chat.suffix(60)), "chat.json")
        }
        let now = Date()
        let journal = KompassJournal(history: history, memory: memory, previous: nil, now: now, range: host.range())
        do {
            let answer = try await KompassBrain.chat(
                system: KompassBrain.chatSystem(journal: journal.text(), document: document),
                turns: InsightChat.turns(chat), apiKey: host.apiKey()
            )
            guard let message = InsightChat.message(fromJSON: answer.text, now: Date(), splitByDayKind: false) else { throw KompassBrain.Failure.unreadable }
            chat.append(message)
        } catch {
            chatError = error.localizedDescription
        }
    }

    func clearChat() {
        chat = []
        write(chat, "chat.json")
    }
}
