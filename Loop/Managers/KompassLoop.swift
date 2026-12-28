//
//  KompassLoop.swift
//  Loop
//
//  Kompass in Loop: where it finds Nightscout and the AI key, how a proposal is turned on (here,
//  at once), and how the high watch asks the same doctor as the page, so the two never disagree.
//

import CryptoKit
import Foundation
import LoopKit
import SwiftUI
import UIKit
import os.log

@MainActor
enum KompassLoop {
    private static let log = OSLog(category: "Kompass")

    static let store = KompassStore(host: KompassHost(
        app: "Loop",
        apiKey: { AIChat.shared?.apiKey },
        nightscout: KompassNightscout(request: request),
        range: {
            let range = TimeInRangeSetting.mmol
            return range.low...max(range.high, range.low + 1)
        },
        activate: { proposal in
            try await GlucoseInsightManager.shared.activateFromKompass(proposal)
        },
        activateNote: "Endres i Loop med en gang. Kan angres under Innstillinger → Endringshistorikk.",
        memoryChanged: { share($0) }
    ))

    /// A request to the family's Nightscout, signed the way Loop's other uploads are.
    private nonisolated static func request(_ path: String, _ query: [URLQueryItem]) -> URLRequest? {
        guard let credentials = try? KeychainManager().getNightscoutCredentials(), !credentials.apiSecret.isEmpty,
              var components = URLComponents(url: credentials.siteURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { return nil }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(Insecure.SHA1.hash(data: Data(credentials.apiSecret.utf8)).map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "api-secret")
        return request
    }

    // MARK: What the family has told it

    /// The rest of Loop (the dose advice, the settings sets) reads what the family has said about
    /// him from the insight profile: kept the same as what Kompass holds.
    private static func share(_ memory: KompassMemory) {
        guard memory.migrated else { return }
        let manager = GlucoseInsightManager.shared
        var profile = manager.profile
        let notes = memory.facts.map { fact in
            profile.notes.first { $0.text == fact.text } ?? InsightProfile.Note(text: fact.text, source: .family, date: fact.date)
        }
        guard notes != profile.notes || profile.kindergartenWeekdays != memory.kindergartenWeekdays else { return }
        profile.notes = notes
        profile.kindergartenWeekdays = memory.kindergartenWeekdays
        manager.updateProfile(profile)
    }

    private static var memorySyncedAt: Date?

    /// The other phone may have added something: read it now and then.
    static func syncMemoryIfDue(now: Date = Date()) {
        guard now.timeIntervalSince(memorySyncedAt ?? .distantPast) >= 30 * 60 else { return }
        memorySyncedAt = now
        Task { await store.refreshMemory() }
    }

    // MARK: The high watch

    private static var watchTask: Task<Void, Never>?
    /// The latest try that gave no assessment: the high watch then goes by its own rules.
    private(set) static var failedAt: Date?

    /// What the high watch goes by: the correction in the assessment on the page, while fresh.
    static func highWatchAdvice(now: Date = Date()) -> EveningWatch.AIAdvice? {
        store.loadFromDisk()
        guard let document = store.document, now.timeIntervalSince(document.createdAt) <= EveningWatch.Rule.aiFresh else { return nil }
        return EveningWatch.AIAdvice(id: document.id, date: document.createdAt, units: document.now.correctionUnits, reason: document.now.advice.isEmpty ? document.now.headline : document.now.advice)
    }

    /// The high watch would correct and has no fresh assessment: Kompass makes one for it, the
    /// same way as when someone asks for one on the page. True while an answer is on its way.
    static func assessForHighWatch(now: Date = Date()) -> Bool {
        guard AIChat.shared != nil else {
            failedAt = now
            return false
        }
        guard watchTask == nil else { return true }
        let background = UIApplication.shared.beginBackgroundTask(withName: "Kompass")
        watchTask = Task {
            await store.assess()
            if highWatchAdvice() == nil {
                failedAt = Date()
                log.error("Kompass gave the high watch no assessment")
            }
            watchTask = nil
            UIApplication.shared.endBackgroundTask(background)
            // The watch looks at once, not at the next loop.
            await EveningWatchManager.shared.check()
        }
        return true
    }

    // MARK: The page

    /// The settings sets were chosen on the old insight page: still reachable from here.
    private struct More: View {
        @ObservedObject private var daySets = DayProfileManager.shared

        var body: some View {
            NavigationLink {
                List { DayProfilesSection(manager: daySets) }
                    .navigationTitle("Innstillingssett")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack {
                    Text("Innstillingssett (barnehage og hjemme)").font(.subheadline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    static func screen(onDone: @escaping () -> Void) -> some View {
        KompassScreen(store: store, more: AnyView(More()), onDone: onDone)
    }
}
