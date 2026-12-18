//
//  GlucoseInsightManager.swift
//  Loop
//
//  Keeps the glucose insight up to date through the day, so the AI dose advice can read it
//  instead of working through weeks of history while someone waits at the bolus screen.
//
//  After a loop, at most every half hour: what is new in Nightscout is read and the numbers are
//  worked out again — no AI — and the result is put back in Nightscout for LoopFollow. With AI dose advice turned on, the model also writes what the numbers
//  mean: the deep model once a night about the weeks behind, and the fast model through the day
//  when a meal is over or after a low. Each has a daily ceiling, so a fault can't run up the bill.
//

import Foundation
import HealthKit
import LoopCore
import LoopKit
import UIKit
import os.log

@MainActor
final class GlucoseInsightManager: ObservableObject {
    static let shared = GlucoseInsightManager()

    @Published private(set) var status: GlucoseInsightStatus
    @Published private(set) var isUpdating = false
    /// How the last upload for LoopFollow went; nil until one has been tried since launch.
    @Published private(set) var sharing: GlucoseInsightSharing?
    /// Suggestions turned on from the insight, newest last.
    @Published private(set) var activations: [GlucoseInsightActivation]
    /// What the family has said about him; used from the next look.
    @Published private(set) var profile: InsightProfile
    /// The assessments of now, two weeks of them, with what followed.
    @Published private(set) var assessments: [InsightNowAssessment]
    /// Every reading in the history with what followed it, for comparing now with.
    private var moments: [InsightMoment] = []
    private var buildingMoments = false
    private var lastAssessmentShared: Date?

    private let log = OSLog(category: "GlucoseInsightManager")
    private let store: NightscoutHistoryStore
    private let defaults: UserDefaults
    private let fileURL: URL
    private var settings: () -> LoopSettings? = { nil }
    private var applyChange: ((RemoteTherapySettingsChange) async throws -> Void)?
    private var observer: NSObjectProtocol?
    private var lastDataAttempt: Date?
    private let uploader = GlucoseInsightUploader()
    private let refreshRequests = GlucoseInsightRefreshRequests()
    private let feedbackInbox = GlucoseInsightFeedbackInbox()
    private var lastRequestCheck: Date?
    /// How the last suggestion turned on or undone from LoopFollow went.
    private var remoteActivation: GlucoseInsightRemoteActivation?
    static let remoteActivationMaximumAge: TimeInterval = .hours(1)
    /// The work started last, so a pull to refresh can wait for it.
    private var running: Task<Void, Never>?
    /// The board's changes that are not schedules, by id, from the last build.
    private var boardActions: [String: InsightBoardAction] = [:]
    private var lastBoardBuild: Date?
    private var buildingBoard = false
    /// How each change on the board is going in this app, by id.
    @Published private(set) var boardProgress: [String: InsightBoardChangeProgress] = [:]
    /// How each change the AI chat proposed is going, by id.
    @Published private(set) var chatProgress: [String: InsightBoardChangeProgress] = [:]
    /// The conversation with the AI in the insight (Julia, 6 December 2026).
    private(set) lazy var chat = InsightChatModel(storageKey: "com.loopkit.Loop.insightChat", check: { [weak self] proposal in
        await self?.checkedProposal(proposal)
    }) { system, turns in
        try await Self.askChat(system: system, turns: turns)
    }

    init(store: NightscoutHistoryStore = .shared, defaults: UserDefaults = .standard, fileURL: URL? = nil) {
        self.store = store
        self.defaults = defaults
        self.fileURL = fileURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlucoseInsight", isDirectory: true)
            .appendingPathComponent("Status.json")
        try? FileManager.default.createDirectory(at: self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        status = (try? Data(contentsOf: self.fileURL)).flatMap { try? JSONDecoder().decode(GlucoseInsightStatus.self, from: $0) } ?? GlucoseInsightStatus()
        activations = defaults.glucoseInsightActivations
        profile = defaults.insightProfile
        assessments = defaults.insightAssessments
        remoteActivation = defaults.glucoseInsightRemoteActivation
        uploader.onResult = { [weak self] in self?.sharing = $0 }
    }

    /// Starts following the loop. `settings` gives the therapy settings the model is told about, and
    /// `apply` saves a change to them through Loop's guardrails and pump sync.
    func start(settings: @escaping () -> LoopSettings?, apply: ((RemoteTherapySettingsChange) async throws -> Void)? = nil) {
        self.settings = settings
        self.applyChange = apply
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .LoopCompleted, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateIfDue()
                self?.shareIfSettingsChanged()
                await self?.updateAssessment()
                await self?.checkRefreshRequest()
                // Also when the assessment had nothing to go by: an answer handed in is fetched.
                await self?.checkReviewJob()
            }
        }
    }

    /// The Nightscout history on the phone, without reading Nightscout again.
    func storedHistory() async -> NightscoutHistory {
        await store.history()
    }

    /// Since 18 December 2026 the AI is asked from one place, Kompass, and only when someone
    /// opens that page. The texts, assessments and reviews this manager used to ask for on a
    /// schedule are off; what it counts from Nightscout is still used by the dose advice.
    static let scheduledAI = false

    private var aiEnabled: Bool {
        Self.scheduledAI && defaults.aiDoseAdviceSettings.isEnabled && AIChat.shared != nil
    }

    // MARK: Updating

    /// Does what is due. With `force` (the insight tab is open), reads Nightscout now, and has
    /// today's text written again when it is over ten minutes old — within the daily ceiling.
    /// `manual` (pulled down, or asked for from LoopFollow) asks for a fresh look: today's text
    /// after two minutes, and the weeks' text again when it was written before the trend was
    /// asked for or a setting it suggested has been changed since.
    func updateIfDue(force: Bool = false, manual: Bool = false) {
        guard !isUpdating else { return }
        let now = Date()
        var due = GlucoseInsightSchedule.dueWork(status: status, attempts: defaults.glucoseInsightAttempts, aiEnabled: aiEnabled, lastDataAttempt: lastDataAttempt, now: now)
        if force || manual, now.timeIntervalSince(status.dataUpdatedAt ?? .distantPast) >= (manual ? .minutes(1) : .minutes(5)) {
            due.data = true
        }
        let attempts = defaults.glucoseInsightAttempts.on(now)
        // Opening the tab reads Nightscout; only pulling down (or LoopFollow asking) has the AI write again.
        let forceToday = manual && aiEnabled
            && now.timeIntervalSince(status.ai?.createdAt ?? .distantPast) >= .minutes(2)
            && attempts.fast < GlucoseInsightSchedule.maximumFastCallsPerDay
            && GlucoseInsightSchedule.todayHours.contains(Calendar.current.component(.hour, from: now))
        if manual, aiEnabled, status.longTerm != nil,
           attempts.deep < GlucoseInsightSchedule.maximumDeepCallsPerDay,
           now.timeIntervalSince(status.longTermText?.createdAt ?? .distantPast) >= .minutes(30),
           longTermTextIsOutdated {
            due.longTermText = true
        }
        guard due.data || due.longTermText || due.todayText || forceToday else { return }

        isUpdating = true
        let background = UIApplication.shared.beginBackgroundTask(withName: "GlucoseInsight")
        running = Task {
            await self.run(due, forceToday: forceToday, manual: manual, now: now)
            self.isUpdating = false
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    /// For pull to refresh: a fresh look, and back when it is done.
    func refresh() async {
        updateIfDue(force: true, manual: true)
        await running?.value
        assessIfDue(manual: true)
    }

    /// The weeks' text was written before it was asked about the trend, or suggests a setting that
    /// has been changed since.
    private var longTermTextIsOutdated: Bool {
        status.ai == nil || status.longTermText == nil
    }

    /// The suggestions worked out from the patterns, as the settings are now: shown that way here
    /// and shared that way with LoopFollow.
    func suggestionsNow() -> [GlucoseInsightSuggestion] {
        suggestionsNow(status)
    }

    private func suggestionsNow(_ status: GlucoseInsightStatus) -> [GlucoseInsightSuggestion] {
        (status.analysis?.recommendations ?? status.longTermText?.suggestions ?? []).map { suggestion in
            var suggestion = suggestion
            suggestion.state = state(of: suggestion)
            return suggestion
        }
    }

    /// How the setting stands against the suggestion now, read from the schedule in the middle
    /// of the suggestion's hours.
    private func state(of suggestion: GlucoseInsightSuggestion) -> GlucoseInsightSuggestion.State? {
        guard let items = scheduleItems(for: suggestion.setting, set: suggestion.dayKind)?.sorted(by: { $0.startTime < $1.startTime }), let first = items.first else { return nil }
        let middle = TimeInterval((suggestion.startHour + suggestion.endHour) * 1800)
        let now = items.last { $0.startTime <= middle }?.value ?? first.value
        let step: Double
        switch suggestion.setting {
        case .carbRatio: step = 0.25
        case .insulinSensitivity: step = 0.05
        case .basalRate: step = 0.025
        }
        if abs(now - suggestion.current) <= step { return .open }
        if abs(now - suggestion.proposed) <= step { return .done }
        return .changed
    }

    /// Shares again when a setting a suggestion is about has been changed, so LoopFollow stops
    /// showing a suggestion that has been carried out.
    private func shareIfSettingsChanged() {
        guard !isUpdating, !suggestionsNow().isEmpty else { return }
        uploader.upload(statusToShare(status), aiEnabled: aiEnabled || AIChat.shared != nil, usage: defaults.aiUsage(on: Date()))
    }

    private func statusToShare(_ status: GlucoseInsightStatus) -> GlucoseInsightStatus {
        var shared = status
        let suggestions = suggestionsNow(status).map { suggestion in
            var suggestion = suggestion
            suggestion.id = suggestion.remoteID
            suggestion.activatedAt = activation(for: suggestion)?.date
            return suggestion
        }
        shared.longTermText?.suggestions = suggestions
        shared.analysis?.recommendations = suggestions
        shared.profile = profile
        shared.dayProfiles = DayProfileManager.shared.shared()
        shared.remoteActivation = remoteActivation
        shared.board = board(status.board)
        return shared
    }

    /// Shares the sets with LoopFollow when they change (a new set in use, a choice, a change in a set).
    func shareDayProfiles() {
        uploader.upload(statusToShare(status), aiEnabled: aiEnabled || AIChat.shared != nil, usage: defaults.aiUsage(on: Date()))
    }

    /// LoopFollow asks for a fresh look by putting an «Insight Refresh» treatment in Nightscout.
    private func checkRefreshRequest() async {
        let now = Date()
        guard now.timeIntervalSince(lastRequestCheck ?? .distantPast) >= .minutes(2) else { return }
        lastRequestCheck = now
        KompassLoop.syncMemoryIfDue(now: now)
        for message in await feedbackInbox.pending(now: now) {
            log.default("Insight feedback from LoopFollow: %{public}@", message.action.rawValue)
            apply(message)
        }
        guard let request = await refreshRequests.pending(now: now) else { return }
        log.default("LoopFollow asked for a fresh insight (%{public}@)", request)
        updateIfDue(force: true, manual: true)
        // Even if nothing was due: LoopFollow waits for a newer upload.
        if !isUpdating {
            uploader.upload(statusToShare(status), aiEnabled: aiEnabled || AIChat.shared != nil, usage: defaults.aiUsage(on: now), force: true)
        }
    }

    private func run(_ due: GlucoseInsightSchedule.DueWork, forceToday: Bool, manual: Bool, now: Date) async {
        var status = self.status
        if due.data {
            lastDataAttempt = now
            do {
                let days = defaults.aiDoseAdviceSettings.historyDays
                let history = try await store.refresh(days: days, now: now)
                status.longTerm = GlucoseInsight.longTerm(history: history, advice: defaults.aiDoseAdviceRecords, days: days, now: now)
                status.today = GlucoseInsight.today(history: history, now: now)
                status.dataUpdatedAt = now
                status.lastError = nil
                await analyze(history, into: &status, now: now)
                await buildBoard(history: history, into: &status, now: now)
            } catch {
                log.error("Reading Nightscout failed: %{public}@", String(describing: error))
                status.lastError = error.localizedDescription
            }
            publish(status)
        }

        // The numbers may just have arrived, so what is due is looked at again.
        let aiDue = GlucoseInsightSchedule.dueWork(status: status, attempts: defaults.glucoseInsightAttempts, aiEnabled: aiEnabled, lastDataAttempt: lastDataAttempt, now: now)
        guard let chat = AIChat.shared, aiEnabled, let analysis = status.analysis else { return }
        let deep = aiDue.longTermText || due.longTermText
        guard deep || aiDue.todayText || forceToday else { return }

        defaults.glucoseInsightAttempts.record(deep ? .deep : .fast, at: now)
        do {
            let input = InsightWriter.input(
                analysis: analysis,
                profile: profile,
                longTerm: status.longTerm,
                today: status.today,
                recommendations: suggestionsNow(status),
                assessment: status.assessment,
                accuracy: status.accuracy,
                feedback: defaults.insightFeedback,
                daySetInUse: DayProfileManager.shared.isEnabled ? DayProfileManager.shared.state.active : nil,
                board: board(status.board),
                now: now
            )
            let result = try await InsightWriter(chat: chat).write(input, deep: deep, now: now)
            status.ai = result.text
            // The older fields, for LoopFollow until it shows the new insight, and the dose advice.
            let points = result.text.highlights.map { $0.title.isEmpty ? $0.detail : "\($0.title): \($0.detail)" }
            let old = GlucoseInsightText(summary: result.text.headline, points: points, doseHints: Self.slotHints(analysis), createdAt: now, now: status.assessment.map(InsightNowText.title), suggestions: suggestionsNow(status), trend: "", fixes: points)
            status.todayText = old
            if deep || status.longTermText == nil {
                status.longTermText = old
            }
            learn(result.learned)
            status.profile = profile
            status.lastError = nil
        } catch {
            log.error("Insight text failed: %{public}@", String(describing: error))
            status.lastError = error.localizedDescription
        }
        publish(status)
    }

    /// The slots as short lines, for the dose advice.
    static func slotHints(_ analysis: InsightAnalysisReport) -> [String] {
        analysis.slots.filter { $0.days >= InsightAnalysis.minimumSlotDays }.prefix(8).map { slot in
            let kind = slot.dayKind == .kindergarten ? "barnehagedag" : "hjemmedag"
            let ratio = slot.medianGramsPerUnit.map { " Gitt median \(InsightAnalysis.text($0)) g/E" + (slot.settingGramsPerUnit.map { " mot innstilt \(InsightAnalysis.text($0))." } ?? ".") } ?? ""
            return "\(slot.slotName) (\(kind), \(slot.timeLabel)): over 10 \(slot.endsAtNextMeal ? "ved neste måltid" : "etter 3 t") \(slot.endHighDays) av \(slot.days) dager, lavt \(slot.lowDays).\(ratio)"
        }
    }

    // MARK: The numbers in code

    private func analyze(_ history: NightscoutHistory, into status: inout GlucoseInsightStatus, now: Date) async {
        let settings = settings()
        let startOfDay = Calendar.current.startOfDay(for: now)
        let carbRatioAt: (Int) -> Double? = { minute in settings?.carbRatioSchedule?.value(at: startOfDay.addingTimeInterval(TimeInterval(minute * 60))) }
        let basalAt: (Int) -> Double? = { minute in settings?.basalRateSchedule?.value(at: startOfDay.addingTimeInterval(TimeInterval(minute * 60))) }
        let seen = noteSettingsChanges(now: now)
        let profile = self.profile
        var daySets: InsightAnalysis.DaySets?
        if DayProfileManager.shared.isEnabled {
            let sets: [InsightDayKind: DayProfileSettings] = [
                .kindergarten: DayProfileManager.shared.settings(for: .kindergarten),
                .home: DayProfileManager.shared.settings(for: .home),
            ].compactMapValues { $0 }
            daySets = InsightAnalysis.DaySets(
                carbRatioAt: { kind, minute in sets[kind].flatMap { DayProfileSettings.value(at: TimeInterval(minute * 60), in: $0.carbRatio) } },
                carbRatioSince: [.kindergarten: seen.kindergartenCarbRatioSince, .home: seen.homeCarbRatioSince].compactMapValues { $0 }
            )
        }
        let analysis = await Task.detached(priority: .utility) { [daySets] in
            (InsightAnalysis.report(history: history, profile: profile, carbRatioAt: carbRatioAt, basalAt: basalAt, carbRatioSince: seen.carbRatioSince, basalSince: seen.basalSince, daySets: daySets, now: now),
             InsightMoments.moments(history: history))
        }.value
        status.analysis = analysis.0
        moments = analysis.1

        // What followed the assessments whose three hours are over.
        assessments = assessments.map { assessment in
            guard assessment.outcome == nil else { return assessment }
            var checked = assessment
            checked.outcome = InsightAssessor.outcome(of: assessment, history: history, now: now)
            return checked
        }
        defaults.insightAssessments = assessments
        status.accuracy = InsightAssessor.accuracy(assessments, now: now)
        status.profile = profile
        status.longTermText?.suggestions = analysis.0.recommendations
    }

    /// When the carb ratio and basal schedules were last seen to change.
    private func noteSettingsChanges(now: Date) -> InsightSettingsSeen {
        var seen = defaults.insightSettingsSeen
        let carbRatio = scheduleItems(for: .carbRatio)?.map(GlucoseInsightActivation.Item.init) ?? []
        var basal = scheduleItems(for: .basalRate)?.map(GlucoseInsightActivation.Item.init) ?? []
        let days = DayProfileManager.shared
        if days.isEnabled {
            // Loop's settings change with the set every day: each set is followed on its own, and
            // the basal rate only for the evening and night, which the nights are read from.
            for kind in [InsightDayKind.kindergarten, .home] {
                guard let items = days.settings(for: kind)?.carbRatio else { continue }
                let known = kind == .kindergarten ? seen.kindergartenCarbRatio : seen.homeCarbRatio
                if items != known {
                    if !known.isEmpty {
                        if kind == .kindergarten { seen.kindergartenCarbRatioSince = now } else { seen.homeCarbRatioSince = now }
                    }
                    if kind == .kindergarten { seen.kindergartenCarbRatio = items } else { seen.homeCarbRatio = items }
                }
            }
            basal = DayProfileSettings.merged(day: [GlucoseInsightActivation.Item(start: 0, value: 0)], rest: basal)
            if !basal.isEmpty, basal != seen.basal {
                if !seen.basal.isEmpty { seen.basalSince = now }
                seen.basal = basal
            }
            defaults.insightSettingsSeen = seen
            return seen
        }
        if !carbRatio.isEmpty, carbRatio != seen.carbRatio {
            if !seen.carbRatio.isEmpty { seen.carbRatioSince = now }
            seen.carbRatio = carbRatio
        }
        if !basal.isEmpty, basal != seen.basal {
            if !seen.basal.isEmpty { seen.basalSince = now }
            seen.basal = basal
        }
        defaults.insightSettingsSeen = seen
        return seen
    }

    /// Compares now with the moments most like it, after each loop. Shared when it says
    /// something new, or every half hour.
    private func updateAssessment() async {
        if moments.isEmpty {
            guard !buildingMoments else { return }
            buildingMoments = true
            let history = await store.history()
            moments = await Task.detached(priority: .utility) { InsightMoments.moments(history: history) }.value
            buildingMoments = false
        }
        let now = Date()
        guard !moments.isEmpty, let loop = await LoopNow.current(), let assessment = InsightAssessor.assess(now: loop, moments: moments, date: now) else { return }
        let logged = InsightAssessor.logging(assessment, in: assessments, now: now)
        if logged != assessments {
            assessments = logged
            defaults.insightAssessments = logged
        }
        var status = self.status
        let isNew = status.assessment?.kind != assessment.kind
        status.assessment = assessment
        status.todayText?.now = InsightNowText.title(assessment)
        if !buildingBoard, now.timeIntervalSince(lastBoardBuild ?? .distantPast) >= .minutes(5) {
            let history = await store.history()
            let hadSpan = status.board?.now?.span != nil
            await buildBoard(history: history, into: &status, now: now)
            publish(status)
            // A long high (or repeated lows) has just begun to stand out: the AI looks at it now,
            // instead of at the next two-hourly text.
            _ = hadSpan
            assessIfDue()
            await checkReviewJob()
            reviewIfDue()
            return
        }
        if isNew || now.timeIntervalSince(lastAssessmentShared ?? .distantPast) >= .minutes(30) {
            lastAssessmentShared = now
            publish(status)
        } else {
            self.status = status
        }
    }

    // MARK: The board

    /// Works the board out again from the history, the settings now and Loop now.
    private func buildBoard(history: NightscoutHistory, into status: inout GlucoseInsightStatus, now: Date) async {
        guard !buildingBoard else { return }
        buildingBoard = true
        defer { buildingBoard = false }
        if moments.isEmpty {
            moments = await Task.detached(priority: .utility) { InsightMoments.moments(history: history) }.value
        }
        let days = DayProfileManager.shared
        var daySets: [InsightDayKind: TherapySnapshot]?
        if days.isEnabled {
            daySets = [InsightDayKind.kindergarten, .home].reduce(into: [:]) { sets, kind in
                if let set = days.settings(for: kind) { sets[kind] = TherapySnapshot(set) }
            }
        }
        let input = InsightBoardInput(
            history: history,
            now: now,
            loop: await LoopNow.current(),
            therapy: settings().map { TherapySnapshot($0) } ?? TherapySnapshot(),
            daySets: daySets,
            profile: profile,
            settingsHistory: SettingsHistoryManager.shared.entries,
            highWatch: EveningWatchManager.shared.settings,
            highWatchState: EveningWatchManager.shared.state,
            moments: moments,
            feedback: defaults.insightFeedback,
            rangeMmol: {
                let range = TimeInRangeSetting.mmol
                return range.low...max(range.low + 0.1, range.high)
            }()
        )
        lastBoardInput = input
        let result = await Task.detached(priority: .utility) { InsightBoardBuilder.build(input) }.value
        status.board = result.board
        status.analysis?.recommendations = result.suggestions
        status.longTermText?.suggestions = result.suggestions
        boardActions = result.actions
        lastBoardBuild = now
    }

    /// The board as shown now: each change with how the setting is now.
    var board: InsightBoard? { board(status.board) }

    private func board(_ board: InsightBoard?) -> InsightBoard? {
        guard var board else { return nil }
        let suggestions = suggestionsNow()
        board.settings = board.settings.map { check in
            guard var change = check.change else { return check }
            var check = check
            if let suggestion = suggestions.first(where: { $0.remoteID == change.id }) {
                let activation = activation(for: suggestion)
                change.state = suggestion.state.map { $0 == .open ? .open : $0 == .done ? .done : .changed } ?? .changed
                change.activatedAt = activation?.date
                change.canUndo = activation != nil
            } else if let action = boardActions[change.id] {
                change.state = boardActionState(action)
                let activation = boardActivations.last { $0.id == change.id }
                change.activatedAt = activation?.date
                change.canUndo = change.state == .done && activation != nil
            }
            change.decision = activeDecision(for: change)
            check.change = change
            return check
        }
        // The AI's one assessment, with what the family has said about its proposals, and the
        // high watch as it is now, so LoopFollow shows and changes the same.
        // The review, with what the family has said about its proposals.
        var review = latestReview.flatMap { $0.isFresh(at: Date()) ? $0 : nil }
        if let fresh = review {
            let decisions = boardDecisions
            review?.findings = fresh.findings.map { finding in
                var finding = finding
                if let topic = finding.proposal?.topic {
                    finding.proposal?.decision = decisions[topic].flatMap { $0.isActive(at: Date()) ? $0 : nil }
                }
                return finding
            }
        }
        board.review = review
        board.reviewingSince = reviewUnderWaySince
        board.reviewStatus = reviewStatus()
        if var ai = latestAssessment {
            // The changes ready to turn on are the review's: one place they come from.
            ai.proposals = review?.proposals ?? []
            board.ai = ai
        }
        board.highWatch = Self.highWatchSummary()
        board.assessingSince = assessingSince
        return board
    }

    static func highWatchSummary() -> InsightBoard.HighWatch {
        let watch = EveningWatchManager.shared
        let open = watch.state.open
        return InsightBoard.HighWatch(
            mode: watch.settings.mode.rawValue,
            allDay: watch.settings.allDay,
            followsAI: watch.settings.followsAI,
            start: watch.settings.start,
            end: watch.settings.end,
            openUnits: open?.units,
            openFromAI: open.map { $0.basis == "ai" },
            askedAIAt: open == nil ? EveningWatch.askedAI(watch.state, now: Date()) : nil,
            latest: watch.state.decisions.last.map(EveningWatchText.decision),
            latestAt: watch.state.decisions.last?.date
        )
    }

    /// Changes the high watch from the insight in either app, and from LoopFollow's own screen for
    /// the watch: "mode:suggest", "highFrom:11.5", comma-separated (`EveningWatchSettings.applying`).
    func changeWatch(_ text: String) {
        let change = EveningWatchManager.shared.settings.applying(text)
        if change.resetLearned {
            EveningWatchManager.shared.forgetLearnedDose()
        }
        EveningWatchManager.shared.update(change.settings)
        shareDayProfiles()
    }

    // MARK: The AI's one assessment

    private static let assessmentKey = "com.loopkit.Loop.insightAIAssessment"
    private static let assessmentCountKey = "com.loopkit.Loop.insightAIAssessmentCount"
    static let maximumAssessmentsPerDay = 48

    /// The latest assessment by the AI, kept across launches.
    private(set) var latestAssessment: InsightBoard.AIAssessment? {
        get { defaults.data(forKey: Self.assessmentKey).flatMap { try? InsightBoard.decoder().decode(InsightBoard.AIAssessment.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? InsightBoard.encoder().encode($0) }, forKey: Self.assessmentKey) }
    }

    /// What the board was last built from: the journal for the AI is written from the same.
    private var lastBoardInput: InsightBoardInput?

    private var assessing = false
    /// When the AI was asked for the assessment it is working on, for both apps to show.
    @Published private(set) var assessingSince: Date?
    private var lastAssessmentAttempt: Date?
    /// The latest try that gave no assessment: the high watch then stops waiting for one.
    var assessmentFailedAt: Date? { KompassLoop.failedAt }

    /// Whether an assessment can be asked for at all.
    var canAssess: Bool { AIChat.shared != nil }

    /// The high watch would correct and has no fresh assessment: it asks for one now. False
    /// when none is on its way, so the watch does not wait for an answer that is not coming.
    /// Since 18 December 2026 it asks Kompass, so the watch and the page speak with one voice.
    func assessForHighWatch(now: Date = Date()) -> Bool {
        KompassLoop.assessForHighWatch(now: now)
    }

    /// What the high watch goes by: the correction in the fresh Kompass assessment.
    var highWatchAdvice: EveningWatch.AIAdvice? {
        KompassLoop.highWatchAdvice()
    }

    /// Asks for a fresh assessment when something has happened or it is getting old: every half
    /// hour by day, every 90 minutes at night, and at once (after ten minutes) for new food or a
    /// dose, a low on its way, or a pull to refresh. At most 48 a day.
    func assessIfDue(manual: Bool = false, forWatch: Bool = false, now: Date = Date()) {
        guard Self.scheduledAI else { return }
        guard let chat = AIChat.shared, !assessing, let board = board(status.board), board.now != nil else { return }
        let last = latestAssessment
        let age = now.timeIntervalSince(last?.createdAt ?? .distantPast)
        let sinceAttempt = now.timeIntervalSince(lastAssessmentAttempt ?? .distantPast)
        guard sinceAttempt >= (manual || forWatch ? .minutes(3) : .minutes(8)) else { return }
        let hour = Calendar.current.component(.hour, from: now)
        let night = hour < 6 || hour >= 22
        var due = age >= (night ? .minutes(90) : .minutes(30))
        if manual || forWatch { due = true }
        if age >= .minutes(10), let lastDate = last?.createdAt {
            // Glucose has moved far from where it was assessed: what the assessment says to do
            // is about another situation. (10 December 2026: "don't correct now" at 12.2 was
            // still shown at 15.8.)
            if let then = last?.glucoseMmol, let mmol = board.now?.mmol, abs(mmol - then) >= InsightBoard.AIAssessment.movedBy { due = true }
            // Food or a dose by hand since: the markers on now are the last three hours of both.
            let newTreatment = board.now.map { now in now.markers.contains { now.date.addingTimeInterval(TimeInterval($0.minutes * 60)) > lastDate } } ?? false
            let lowSoon = (board.now?.mmol ?? 10) < 4.5
            let spanNew = board.now?.span != nil && (last?.status ?? .good) == .good
            if newTreatment || lowSoon || spanNew { due = true }
        }
        guard due else { return }
        let day = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        var count = defaults.dictionary(forKey: Self.assessmentCountKey) as? [String: Int] ?? [:]
        let key = String(Int(day))
        guard (count[key] ?? 0) < Self.maximumAssessmentsPerDay else { return }
        count = [key: (count[key] ?? 0) + 1]
        defaults.set(count, forKey: Self.assessmentCountKey)

        assessing = true
        assessingSince = now
        lastAssessmentAttempt = now
        // Both apps say a new assessment is on its way.
        publish(status)
        guard let input = lastBoardInput else {
            assessing = false
            assessingSince = nil
            return
        }
        let review = board.review
        Task {
            defer { self.assessing = false }
            do {
                let journal = await Task.detached(priority: .utility) { InsightJournal.now(input, board: board, review: review, highWatch: board.highWatch) }.value
                var assessment = try await InsightAIAssessor(chat: chat).assess(journal: journal, now: now)
                assessment.glucoseMmol = board.now?.mmol
                self.assessingSince = nil
                latestAssessment = assessment
                log.default("Insight assessment: %{public}@, correction %{public}@ U, %d steps ahead", assessment.status.rawValue, String(assessment.correctionUnits), assessment.ahead?.count ?? 0)
                publish(self.status)
                // The high watch looks at once, not at the next loop.
                Task { await EveningWatchManager.shared.check() }
            } catch {
                log.error("Insight assessment failed: %{public}@", String(describing: error))
                self.assessingSince = nil
                publish(self.status)
                // A high watch waiting for this one goes on by its own rules.
                Task { await EveningWatchManager.shared.check() }
            }
        }
    }

    // MARK: The settings review

    private static let reviewKey = "com.loopkit.Loop.insightReview"
    private static let reviewCountKey = "com.loopkit.Loop.insightReviewCount"
    private static let reviewJobKey = "com.loopkit.Loop.insightReviewJob"
    private static let reviewProblemKey = "com.loopkit.Loop.insightReviewProblem"
    /// Tries a day that Loop starts by itself, the failed ones included: four reviews and a few
    /// tries again.
    static let maximumReviewAttemptsPerDay = 10
    /// Reviews a day asked for by hand, from either app.
    static let maximumManualReviewsPerDay = 6
    /// A review handed in is given up after this long without an answer.
    static let reviewJobPatience: TimeInterval = .minutes(90)
    /// An answer this old is not used.
    static let reviewJobStale: TimeInterval = .hours(6)

    /// The latest review of the settings, kept across launches.
    private(set) var latestReview: InsightBoard.Review? {
        get { defaults.data(forKey: Self.reviewKey).flatMap { try? InsightBoard.decoder().decode(InsightBoard.Review.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? InsightBoard.encoder().encode($0) }, forKey: Self.reviewKey) }
    }

    /// A review handed in to the AI, waiting to be fetched; kept across launches.
    struct ReviewJob: Codable, Equatable {
        var batch: AIChat.Batch
        var startedAt: Date
        var manual: Bool
    }

    private var reviewJob: ReviewJob? {
        get { defaults.data(forKey: Self.reviewJobKey).flatMap { try? JSONDecoder().decode(ReviewJob.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.reviewJobKey) }
    }

    /// Why the latest try gave no review: it failed, or the day's reviews are used up. Shared, so
    /// neither app waits for an answer that is not coming.
    private var reviewProblem: InsightBoard.ReviewStatus? {
        get { defaults.data(forKey: Self.reviewProblemKey).flatMap { try? InsightBoard.decoder().decode(InsightBoard.ReviewStatus.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? InsightBoard.encoder().encode($0) }, forKey: Self.reviewProblemKey) }
    }

    private static let reviewHandInFailedKey = "com.loopkit.Loop.insightReviewHandInFailed"
    /// When a review handed in last came back as failed: for half a day after, Loop asks and
    /// waits first instead, as before, so one way failing does not stop the reviews.
    private var reviewHandInFailedAt: Date? {
        get { defaults.object(forKey: Self.reviewHandInFailedKey) as? Date }
        set { defaults.set(newValue, forKey: Self.reviewHandInFailedKey) }
    }

    private var reviewing = false
    @Published private(set) var reviewingSince: Date?
    private var lastReviewAttempt: Date?
    private var lastReviewJobCheck: Date?
    private var checkingReviewJob = false

    /// When Loop started on the review under way: asking now, or handed in and not answered yet.
    private var reviewUnderWaySince: Date? { reviewingSince ?? reviewJob?.startedAt }

    /// What both apps show about the review besides the review itself.
    private func reviewStatus(now: Date = Date()) -> InsightBoard.ReviewStatus? {
        if let since = reviewUnderWaySince {
            return InsightBoard.ReviewStatus(state: InsightBoard.ReviewStatus.working, date: since, detail: nil)
        }
        guard let problem = reviewProblem, problem.date > (latestReview?.createdAt ?? .distantPast), now.timeIntervalSince(problem.date) < .hours(24) else { return nil }
        return problem
    }

    private func reviewEnded(_ state: String, detail: String?) {
        log.error("Insight review %{public}@: %{public}@", state, detail ?? "")
        reviewProblem = InsightBoard.ReviewStatus(state: state, date: Date(), detail: detail.map { String($0.prefix(160)) })
        publish(status)
    }

    /// A little time to finish after Loop leaves the screen or a loop is done: enough to hand a
    /// question in or fetch an answer. Ended when iOS says the time is up, as it requires.
    private static func backgroundTime(_ name: String) -> () -> Void {
        var identifier = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
        identifier = UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: end)
        return end
    }

    /// Takes one of the day's tries; false when they are used up.
    private func takeReviewTry(manual: Bool, now: Date) -> Bool {
        let day = String(Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970))
        let key = day + (manual ? "-manual" : "-auto")
        var counts = ((defaults.dictionary(forKey: Self.reviewCountKey) as? [String: Int]) ?? [:]).filter { $0.key.hasPrefix(day + "-") }
        guard (counts[key] ?? 0) < (manual ? Self.maximumManualReviewsPerDay : Self.maximumReviewAttemptsPerDay) else { return false }
        counts[key] = (counts[key] ?? 0) + 1
        defaults.set(counts, forKey: Self.reviewCountKey)
        return true
    }

    /// Goes through the settings from the journal a few times a day (`GlucoseInsightSchedule.reviewTimes`),
    /// or now when asked for (`manual`, from either app). A request by hand always gets an answer
    /// both apps can show: the review, that one is under way, or why there is none.
    ///
    /// With Loop open in front, it asks and waits. In the background iOS puts Loop to sleep long
    /// before a thorough answer is back (the reviews of 10 December 2026 all failed that way, and
    /// LoopFollow waited for ever): there the question is handed in, and the answer fetched on a
    /// later loop (`checkReviewJob`).
    func reviewIfDue(manual: Bool = false, now: Date = Date()) {
        guard Self.scheduledAI else { return }
        // One under way is the answer to a new request too.
        if reviewUnderWaySince != nil {
            if manual { publish(status) }
            return
        }
        guard let chat = AIChat.shared else { return }
        guard let board = board(status.board), let input = lastBoardInput else {
            if manual { reviewEnded(InsightBoard.ReviewStatus.failed, detail: InsightBoardBuilder.text("Loop has not read the history yet. Try again in a few minutes.", "Insight review: nothing to go through yet")) }
            return
        }
        guard manual || GlucoseInsightSchedule.reviewIsDue(latest: latestReview?.createdAt, now: now) else { return }
        guard manual || now.timeIntervalSince(lastReviewAttempt ?? .distantPast) >= .minutes(30) else { return }
        guard takeReviewTry(manual: manual, now: now) else {
            if manual { reviewEnded(InsightBoard.ReviewStatus.limit, detail: nil) }
            return
        }

        reviewing = true
        reviewingSince = now
        lastReviewAttempt = now
        publish(status)
        let previous = latestReview
        let inFront = UIApplication.shared.applicationState == .active
        let waitsFirst = inFront || (reviewHandInFailedAt.map { now.timeIntervalSince($0) < .hours(12) } ?? false)
        let endBackground = Self.backgroundTime("InsightReview")
        Task {
            defer { endBackground() }
            let journal = await Task.detached(priority: .utility) { InsightJournal.review(input, board: board, previous: previous) }.value
            let reviewer = InsightReviewer(chat: chat)
            var problem: String?
            for waits in (waitsFirst ? [true, false] : [false, true]) {
                do {
                    if waits {
                        let answer = try await reviewer.review(journal: journal, now: now)
                        await self.finishReview(answer)
                    } else {
                        let batch = try await reviewer.submit(journal: journal, id: "review\(Int(now.timeIntervalSince1970))")
                        self.reviewJob = ReviewJob(batch: batch, startedAt: now, manual: manual)
                        self.log.default("Insight review handed in: %{public}@", batch.id)
                    }
                    problem = nil
                    break
                } catch {
                    problem = error.localizedDescription
                    self.log.error("Insight review (%{public}@) failed: %{public}@", waits ? "waiting" : "handed in", String(describing: error))
                    // In the background a request that waits is lost anyway; it is only worth trying
                    // when handing in was refused, not when there is no network.
                    if !waits, !waitsFirst, case AIChat.ChatError.network = error { break }
                }
            }
            self.reviewing = false
            self.reviewingSince = nil
            if let problem {
                self.reviewEnded(InsightBoard.ReviewStatus.failed, detail: problem)
            } else {
                self.publish(self.status)
            }
        }
    }

    /// Fetches the answer to a review handed in, when it has come. Asked at most once a minute.
    func checkReviewJob(now: Date = Date()) async {
        // The pictures are drawn from the history: after a launch, wait until the board is built.
        guard let job = reviewJob, !checkingReviewJob, lastBoardInput != nil, let chat = AIChat.shared else { return }
        guard now.timeIntervalSince(lastReviewJobCheck ?? .distantPast) >= 60 else { return }
        // Left for hours (the phone was off, or Loop not running): its answer is about a day that
        // has moved on. Dropped without a word, so a new review is made from how things are now.
        if now.timeIntervalSince(job.startedAt) > Self.reviewJobStale {
            reviewJob = nil
            await chat.cancelBatch(job.batch)
            publish(status)
            return
        }
        checkingReviewJob = true
        lastReviewJobCheck = now
        let endBackground = Self.backgroundTime("InsightReviewFetch")
        defer {
            checkingReviewJob = false
            endBackground()
        }
        let tooOld = now.timeIntervalSince(job.startedAt) > Self.reviewJobPatience
        do {
            switch try await chat.checkBatch(job.batch) {
            case .working:
                guard tooOld else { return }
                await chat.cancelBatch(job.batch)
                reviewJob = nil
                reviewEnded(InsightBoard.ReviewStatus.failed, detail: InsightBoardBuilder.text("The AI did not answer within an hour and a half.", "Insight review: the answer never came"))
            case .done(let data):
                reviewJob = nil
                do {
                    await finishReview(try InsightReviewer.parse(data, model: job.batch.model))
                    publish(status)
                } catch {
                    reviewHandInFailedAt = now
                    reviewEnded(InsightBoard.ReviewStatus.failed, detail: InsightBoardBuilder.text("The AI's answer could not be read.", "Insight review: unreadable answer"))
                }
            case .failed(let message):
                reviewJob = nil
                reviewHandInFailedAt = now
                reviewEnded(InsightBoard.ReviewStatus.failed, detail: message)
            }
        } catch {
            // No network now: the next loop asks again, until it has waited long enough.
            log.error("Fetching the insight review failed: %{public}@", String(describing: error))
            if tooOld {
                reviewJob = nil
                reviewEnded(InsightBoard.ReviewStatus.failed, detail: error.localizedDescription)
            }
        }
    }

    /// Checks the proposals against the settings as they are, draws the pictures and keeps the review.
    private func finishReview(_ answer: InsightReviewer.Answer) async {
        guard let input = lastBoardInput else { return }
        let now = Date()
        let book = await Task.detached(priority: .utility) { InsightJournal.Book(input) }.value
        var findings: [InsightBoard.Finding] = []
        for draft in answer.findings {
            var finding = draft.finding
            finding.picture = InsightJournal.picture(draft.evidence, book: book)
            // Only what Loop can carry out as the settings are now, moved onto the value in use
            // when the AI read it wrong; the finding stays either way.
            if let proposal = finding.proposal {
                if let checked = await checkedProposal(proposal) {
                    finding.proposal = checked
                } else {
                    log.default("Review proposal dropped, not possible as the settings are: %{public}@", proposal.id)
                    finding.proposal = nil
                    finding.expect = nil
                    finding.watchFor = nil
                }
            }
            findings.append(finding)
        }
        let review = InsightBoard.Review(
            id: "review\(Int(now.timeIntervalSince1970))",
            createdAt: now,
            model: answer.model,
            summary: answer.summary,
            findings: findings,
            rejected: answer.rejected.map { InsightBoard.Rejected(rule: $0.rule, why: $0.why, picture: InsightJournal.picture($0.evidence, book: book)) },
            settings: answer.settings.isEmpty ? nil : answer.settings
        )
        latestReview = review
        reviewProblem = nil
        log.default("Insight review: %d findings, %d proposals, %d rules rejected", findings.count, review.proposals.count, review.rejected.count)
    }

    // MARK: The AI chat

    var chatAvailable: Bool { AIChat.shared != nil }

    nonisolated static func askChat(system: String, turns: [(role: String, content: String)]) async throws -> String {
        guard let ai = AIChat.shared else { throw GlucoseInsightActivationError.unavailable }
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        messages += turns.map { ["role": $0.role, "content": $0.content] }
        let body: [String: Any] = [
            "reasoning_effort": "medium",
            "messages": messages,
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "insight_chat", "strict": true, "schema": InsightChat.schema] as [String: Any],
            ] as [String: Any],
        ]
        let data = try await ai.send(body, timeout: 150, tier: .fast)
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message
            }
            var choices: [Choice]
        }
        guard let content = (try? JSONDecoder().decode(Completion.self, from: data))?.choices.first?.message.content else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        return content
    }

    /// The proposal as Loop can carry it out now: for every day when Loop has one set, and moved
    /// onto the value in use when the AI read the setting wrong. Nil when it can't be carried out.
    /// (12 December 2026: the review's proposals were dropped without a word when `from` was off
    /// by a little, so the screen showed patterns and nothing to do.)
    func checkedProposal(_ written: InsightChatProposal) async -> InsightChatProposal? {
        let proposal = written.forSets(split: DayProfileManager.shared.isEnabled)
        if (try? await applyProposal(proposal, dryRun: true)) != nil { return proposal }
        guard let repaired = repairedProposal(proposal), (try? await applyProposal(repaired, dryRun: true)) != nil else { return nil }
        log.default("Proposal %{public}@ moved onto the value in use: %{public}@", proposal.id, repaired.id)
        return repaired
    }

    /// The AI's change moved onto the value in use: the same direction and share, within one step.
    private func repairedProposal(_ proposal: InsightChatProposal) -> InsightChatProposal? {
        var repaired = proposal
        func shifted(_ current: Double, limit: Double, round: Double) -> Double? {
            let wanted = proposal.from > 0 ? current * proposal.to / proposal.from : current + proposal.to - proposal.from
            let delta = max(-limit, min(limit, wanted - current))
            let value = InsightBoardBuilder.roundTo(current + delta, round)
            return abs(value - current) < round / 2 ? nil : value
        }
        switch proposal.setting {
        case .carbRatio, .insulinSensitivity, .basalRate:
            let setting: GlucoseInsightSuggestion.Setting = proposal.setting == .carbRatio ? .carbRatio : proposal.setting == .insulinSensitivity ? .insulinSensitivity : .basalRate
            let kinds: [InsightDayKind?]
            if DayProfileManager.shared.isEnabled {
                switch proposal.set {
                case "kindergarten": kinds = [.kindergarten]
                case "home": kinds = [.home]
                default: kinds = [.kindergarten, .home]
                }
            } else {
                kinds = [nil]
            }
            let middle = TimeInterval((proposal.startHour + proposal.endHour) * 1800)
            let currents = kinds.compactMap { kind -> Double? in
                guard let items = scheduleItems(for: setting, set: kind)?.sorted(by: { $0.startTime < $1.startTime }), let first = items.first else { return nil }
                return items.last { $0.startTime <= middle }?.value ?? first.value
            }
            // Both sets must have the same value for one proposal to move from it.
            guard currents.count == kinds.count, let current = currents.first, currents.allSatisfy({ abs($0 - current) < 0.001 }), current > 0 else { return nil }
            let limit = setting == .basalRate ? max(0.1, current * 0.2) : current * 0.2
            let round = setting == .basalRate ? 0.05 : setting == .carbRatio ? 0.5 : 0.1
            guard let to = shifted(current, limit: limit, round: round) else { return nil }
            repaired.from = current
            repaired.to = to
        case .correctionRange:
            let mgdl = InsightBoardBuilder.mgdlPerMmol
            guard let ranges = settings().map({ TherapySnapshot($0) })?.correctionRange, !ranges.isEmpty else { return nil }
            let bottom = InsightBoardBuilder.roundTo((ranges.map(\.min).min() ?? 0) / mgdl, 0.1)
            let top = InsightBoardBuilder.roundTo((ranges.map(\.max).max() ?? 0) / mgdl, 0.1)
            let lowShift = max(-0.5, min(0.5, proposal.to - proposal.from))
            let highShift = proposal.fromHigh > 0 && proposal.toHigh > 0 ? max(-0.5, min(0.5, proposal.toHigh - proposal.fromHigh)) : lowShift
            repaired.from = bottom
            repaired.to = InsightBoardBuilder.roundTo(bottom + lowShift, 0.1)
            repaired.fromHigh = top
            repaired.toHigh = InsightBoardBuilder.roundTo(top + highShift, 0.1)
        case .suspendThreshold:
            guard let limit = settings().map({ TherapySnapshot($0) })?.suspendThreshold else { return nil }
            let current = InsightBoardBuilder.roundTo(limit / InsightBoardBuilder.mgdlPerMmol, 0.1)
            repaired.from = current
            repaired.to = max(3.9, min(6, InsightBoardBuilder.roundTo(current + max(-0.5, min(0.5, proposal.to - proposal.from)), 0.1)))
        case .highWatchHigh, .highWatchRising, .highWatchDose, .highWatchMaximumIOB, .highWatchMaximumPerEvening:
            let watch = EveningWatchManager.shared
            let current: Double
            let limit: Double
            let round: Double
            switch proposal.setting {
            case .highWatchHigh: (current, limit, round) = (watch.settings.highFrom, 1.0, 0.1)
            case .highWatchRising: (current, limit, round) = (watch.settings.risingFrom, 1.0, 0.1)
            case .highWatchDose: (current, limit, round) = (watch.state.learnedUnits ?? watch.settings.startUnits, 0.2, 0.05)
            case .highWatchMaximumIOB: (current, limit, round) = (watch.settings.maximumIOB, 0.5, 0.05)
            default: (current, limit, round) = (watch.settings.maximumPerEvening, 0.5, 0.05)
            }
            let delta = max(-limit, min(limit, proposal.to - proposal.from))
            let to = InsightBoardBuilder.roundTo(current + delta, round)
            guard abs(to - current) >= round / 2 else { return nil }
            repaired.from = current
            repaired.to = to
        case .highWatchAllDay:
            let current: Double = EveningWatchManager.shared.settings.allDay ? 1 : 0
            guard (proposal.to >= 0.5 ? 1 : 0) != current else { return nil }
            repaired.from = current
        }
        return repaired == proposal ? nil : repaired
    }

    /// Turns on a change Kompass proposed, and returns when Loop has done it. The change is first
    /// moved onto the value in use when the AI read the setting a little off.
    func activateFromKompass(_ proposal: InsightChatProposal) async throws {
        let checked = await checkedProposal(proposal) ?? proposal
        try await applyProposal(checked)
        shareDayProfiles()
    }

    /// Turns on a change the chat proposed, here in Loop.
    func activateChatProposal(_ proposal: InsightChatProposal) {
        chatProgress[proposal.id] = .working
        Task {
            do {
                try await applyProposal(proposal)
                chatProgress[proposal.id] = .done
            } catch {
                chatProgress[proposal.id] = .failed(error.localizedDescription)
            }
            shareDayProfiles()
        }
    }

    /// Keeps a fact the chat heard, as if the family had written it.
    func rememberFromChat(_ text: String) {
        guard !profile.notes.contains(where: { $0.text == text }) else { return }
        var profile = self.profile
        profile.notes.append(InsightProfile.Note(text: text, source: .family, date: Date()))
        updateProfile(profile)
    }

    /// A proposal turned on from LoopFollow's chat.
    private func proposalFromLoopFollow(_ message: GlucoseInsightFeedbackInbox.Message) async {
        let target = message.target ?? ""
        func finish(_ ok: Bool, _ text: String?) {
            remoteActivation = GlucoseInsightRemoteActivation(target: target, action: "proposal", ok: ok, message: text, date: Date())
            defaults.glucoseInsightRemoteActivation = remoteActivation
            shareDayProfiles()
        }
        if let sent = message.date, Date().timeIntervalSince(sent) > Self.remoteActivationMaximumAge {
            finish(false, String(localized: "Sent too long ago, so nothing was changed. Try again.", comment: "Glucose insight: a suggestion turned on from LoopFollow arrived over an hour late"))
            return
        }
        guard let data = message.text?.data(using: .utf8), let proposal = try? JSONDecoder().decode(InsightChatProposal.self, from: data) else {
            finish(false, String(localized: "Loop couldn't read the change, so nothing was changed.", comment: "Glucose insight: a change from LoopFollow's AI chat could not be read"))
            return
        }
        do {
            try await applyProposal(await checkedProposal(proposal) ?? proposal)
            log.default("Chat proposal from LoopFollow turned on: %{public}@", proposal.id)
            finish(true, nil)
        } catch {
            log.error("Chat proposal from LoopFollow failed: %{public}@", String(describing: error))
            finish(false, error.localizedDescription)
        }
    }

    /// Checks a proposal against the setting now and the limits of one step, then saves it the
    /// same way as the board's own changes (so it shows in the settings history and can be undone).
    private func applyProposal(_ proposal: InsightChatProposal, dryRun: Bool = false) async throws {
        let mgdl = InsightBoardBuilder.mgdlPerMmol
        func withinStep(_ limit: Double, relative: Double? = nil) throws {
            let delta = abs(proposal.to - proposal.from)
            let allowed = max(limit, relative.map { abs(proposal.from) * $0 } ?? 0)
            guard delta <= allowed + 0.0001 else { throw InsightChatProposalError.tooBig }
        }
        switch proposal.setting {
        case .carbRatio, .insulinSensitivity, .basalRate:
            let setting: GlucoseInsightSuggestion.Setting = proposal.setting == .carbRatio ? .carbRatio : proposal.setting == .insulinSensitivity ? .insulinSensitivity : .basalRate
            guard proposal.startHour >= 0, proposal.endHour <= 24, proposal.startHour < proposal.endHour, proposal.to > 0 else { throw InsightChatProposalError.unreadable }
            try withinStep(setting == .basalRate ? 0.1 : 0, relative: 0.25)
            var sets: [InsightDayKind?]
            switch proposal.set {
            case "kindergarten": sets = [.kindergarten]
            case "home": sets = [.home]
            default:
                // Both sets, where they differ: the daytime of each.
                let overlapsDay = DayProfileManager.shared.isEnabled && proposal.startHour * 3600 < Int(DayProfileSettings.dayEnd) && proposal.endHour * 3600 > Int(DayProfileSettings.dayStart)
                sets = overlapsDay ? [.kindergarten, .home] : [nil]
            }
            if !DayProfileManager.shared.isEnabled { sets = [nil] }
            for set in sets {
                let suggestion = GlucoseInsightSuggestion(
                    setting: setting,
                    daypart: String(format: "%02d–%02d", proposal.startHour, proposal.endHour),
                    startHour: proposal.startHour,
                    endHour: proposal.endHour,
                    current: proposal.from,
                    proposed: proposal.to,
                    reason: proposal.why,
                    evidenceDays: 0,
                    dayKind: set
                )
                switch state(of: suggestion) {
                case .open?: if !dryRun { try await activate(suggestion) }
                case .done?: continue
                case .changed?: throw InsightChatProposalError.notCurrent
                case nil: throw GlucoseInsightActivationError.noSchedule
                }
            }
        case .correctionRange:
            guard let ranges = settings().map({ TherapySnapshot($0) })?.correctionRange, !ranges.isEmpty else { throw GlucoseInsightActivationError.noSchedule }
            let bottom = (ranges.map(\.min).min() ?? 0) / mgdl
            let top = (ranges.map(\.max).max() ?? 0) / mgdl
            guard abs(bottom - proposal.from) <= 0.15, proposal.fromHigh == 0 || abs(top - proposal.fromHigh) <= 0.15 else { throw InsightChatProposalError.notCurrent }
            let lowShift = proposal.to - proposal.from
            let highShift = proposal.toHigh > 0 && proposal.fromHigh > 0 ? proposal.toHigh - proposal.fromHigh : lowShift
            guard abs(lowShift) <= 0.6, abs(highShift) <= 0.6 else { throw InsightChatProposalError.tooBig }
            let proposed = ranges.map { item in
                TherapySnapshot.RangeItem(
                    start: item.start,
                    min: InsightBoardBuilder.roundTo(item.min / mgdl + lowShift, 0.1) * mgdl,
                    max: InsightBoardBuilder.roundTo(max(item.min / mgdl + lowShift + 0.1, item.max / mgdl + highShift), 0.1) * mgdl
                )
            }
            guard proposed.allSatisfy({ $0.min >= 4.4 * mgdl && $0.max <= 10 * mgdl }) else { throw InsightChatProposalError.tooBig }
            if dryRun { return }
            try await applyCorrectionRange(proposed)
        case .suspendThreshold:
            guard let limit = settings().map({ TherapySnapshot($0) })?.suspendThreshold else { throw GlucoseInsightActivationError.noSchedule }
            guard abs(limit / mgdl - proposal.from) <= 0.15 else { throw InsightChatProposalError.notCurrent }
            try withinStep(0.6)
            guard (3.9 ... 6).contains(proposal.to) else { throw InsightChatProposalError.tooBig }
            if dryRun { return }
            try await applySuspendThreshold(proposal.to * mgdl)
        case .highWatchHigh, .highWatchRising, .highWatchDose, .highWatchMaximumIOB, .highWatchMaximumPerEvening, .highWatchAllDay:
            let settings = EveningWatchManager.shared.settings
            var proposed = settings
            let current: Double
            switch proposal.setting {
            case .highWatchHigh:
                current = settings.highFrom
                try withinStep(1.0)
                proposed.highFrom = proposal.to
            case .highWatchRising:
                current = settings.risingFrom
                try withinStep(1.0)
                proposed.risingFrom = proposal.to
            case .highWatchDose:
                current = EveningWatchManager.shared.state.learnedUnits ?? settings.startUnits
                try withinStep(0.2)
                proposed.startUnits = proposal.to
            case .highWatchMaximumIOB:
                current = settings.maximumIOB
                try withinStep(0.5)
                proposed.maximumIOB = proposal.to
            case .highWatchMaximumPerEvening:
                current = settings.maximumPerEvening
                try withinStep(0.5)
                proposed.maximumPerEvening = proposal.to
            default:
                current = settings.allDay ? 1 : 0
                proposed.allDay = proposal.to >= 0.5
            }
            guard abs(current - proposal.from) <= 0.051 else { throw InsightChatProposalError.notCurrent }
            guard proposed.clamped != settings else { throw GlucoseInsightActivationError.nothingToChange }
            if dryRun { return }
            EveningWatchManager.shared.update(proposed)
            if proposal.setting == .highWatchDose { EveningWatchManager.shared.forgetLearnedDose() }
        }
        if !dryRun { log.default("Turned on chat proposal: %{public}@", proposal.id) }
    }

    // MARK: Held back and rejected

    private static let boardDecisionsKey = "com.loopkit.Loop.insightBoardDecisions"

    /// What the family has said about changes instead of turning them on, by topic.
    private var boardDecisions: [String: InsightBoard.Decision] {
        get { defaults.data(forKey: Self.boardDecisionsKey).flatMap { try? JSONDecoder().decode([String: InsightBoard.Decision].self, from: $0) } ?? [:] }
        set {
            let kept = newValue.filter { $0.value.isActive(at: Date()) }
            defaults.set(try? JSONEncoder().encode(kept), forKey: Self.boardDecisionsKey)
        }
    }

    private func activeDecision(for change: InsightBoard.Change) -> InsightBoard.Decision? {
        boardDecisions[change.topic].flatMap { $0.isActive(at: Date()) ? $0 : nil }
    }

    /// Holds a change back, marks it as not useful or wrong, or (nil) puts it back. Not useful
    /// and wrong also go to the AI, with the reason, so it does not argue for the same again.
    func decide(_ change: InsightBoard.Change, _ decision: InsightBoard.Decision?) {
        var decisions = boardDecisions
        decisions[change.topic] = decision
        boardDecisions = decisions
        if let decision, decision.kind != .held {
            let title = status.board?.settings.first { $0.change?.topic == change.topic }?.title ?? ""
            defaults.insightFeedback.append(InsightFeedbackNote(
                date: Date(),
                about: decision.kind == .wrong ? "forslag: feil vurdering" : "forslag: ikke nyttig",
                shown: "\(title) \(change.label): \(change.reason)",
                helpful: false,
                comment: decision.comment
            ))
        }
        log.default("Insight change %{public}@: %{public}@", change.topic, decision?.kind.rawValue ?? "shown again")
        publish(status)
    }

    private func boardActionState(_ action: InsightBoardAction) -> InsightBoard.Change.State {
        switch action {
        case let .suspendThreshold(from, to):
            guard let now = settings().map({ TherapySnapshot($0) })?.suspendThreshold else { return .changed }
            if abs(now - to) < 1 { return .done }
            if abs(now - from) < 1 { return .open }
            return .changed
        case let .highWatch(from, to, forgetLearned):
            let now = EveningWatchManager.shared.settings
            if forgetLearned {
                if now.startUnits == to.startUnits, EveningWatchManager.shared.state.learnedUnits == nil { return .done }
                if now.startUnits == from.startUnits { return .open }
                return .changed
            }
            if now == to.clamped { return .done }
            if now == from { return .open }
            return .changed
        case let .correctionRange(from, to):
            guard let now = settings().map({ TherapySnapshot($0) })?.correctionRange else { return .changed }
            func same(_ a: [TherapySnapshot.RangeItem], _ b: [TherapySnapshot.RangeItem]) -> Bool {
                guard a.count == b.count else { return false }
                let left = a.sorted { $0.start < $1.start }
                let right = b.sorted { $0.start < $1.start }
                for index in left.indices {
                    let x = left[index]
                    let y = right[index]
                    if x.start != y.start { return false }
                    if abs(x.min - y.min) >= 1 { return false }
                    if abs(x.max - y.max) >= 1 { return false }
                }
                return true
            }
            if same(now, to) { return .done }
            if same(now, from) { return .open }
            return .changed
        }
    }

    /// Turns a change on from the board in Loop.
    func activateBoardChange(_ change: InsightBoard.Change) {
        boardProgress[change.id] = .working
        Task {
            do {
                if let suggestion = suggestionsNow().first(where: { $0.remoteID == change.id }) {
                    try await activate(suggestion)
                } else {
                    try await applyBoardAction(change.id)
                }
                boardProgress[change.id] = nil
            } catch {
                boardProgress[change.id] = .failed(error.localizedDescription)
            }
            shareDayProfiles()
        }
    }

    func undoBoardChange(_ change: InsightBoard.Change) {
        boardProgress[change.id] = .working
        Task {
            do {
                if let suggestion = suggestionsNow().first(where: { $0.remoteID == change.id }) {
                    guard let activation = activation(for: suggestion) else { throw GlucoseInsightActivationError.changedSince }
                    try await undo(activation)
                } else {
                    try await undoBoardAction(change.id)
                }
                boardProgress[change.id] = nil
            } catch {
                boardProgress[change.id] = .failed(error.localizedDescription)
            }
            shareDayProfiles()
        }
    }

    private struct BoardActivation: Codable, Equatable {
        var id: String
        var date: Date
        var action: InsightBoardAction
    }

    private static let boardActivationsKey = "com.loopkit.Loop.insightBoardActivations"

    private var boardActivations: [BoardActivation] {
        get { defaults.data(forKey: Self.boardActivationsKey).flatMap { try? JSONDecoder().decode([BoardActivation].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(Array(newValue.suffix(20))), forKey: Self.boardActivationsKey) }
    }

    private func applyBoardAction(_ id: String) async throws {
        guard let action = boardActions[id] else { throw GlucoseInsightActivationError.nothingToChange }
        guard boardActionState(action) == .open else {
            throw boardActionState(action) == .done ? GlucoseInsightActivationError.nothingToChange : GlucoseInsightActivationError.changedSince
        }
        switch action {
        case let .suspendThreshold(_, to):
            try await applySuspendThreshold(to)
        case let .highWatch(_, to, forgetLearned):
            EveningWatchManager.shared.update(to)
            if forgetLearned { EveningWatchManager.shared.forgetLearnedDose() }
        case let .correctionRange(_, to):
            try await applyCorrectionRange(to)
        }
        boardActivations = boardActivations + [BoardActivation(id: id, date: Date(), action: action)]
        log.default("Turned on insight board change: %{public}@", id)
    }

    private func undoBoardAction(_ id: String) async throws {
        guard let activation = boardActivations.last(where: { $0.id == id }), boardActionState(activation.action) == .done else {
            throw GlucoseInsightActivationError.changedSince
        }
        switch activation.action {
        case let .suspendThreshold(from, _):
            try await applySuspendThreshold(from)
        case let .highWatch(from, _, _):
            EveningWatchManager.shared.update(from)
        case let .correctionRange(from, _):
            try await applyCorrectionRange(from)
        }
        boardActivations = boardActivations.filter { $0 != activation }
        log.default("Undid insight board change: %{public}@", id)
    }

    private func applyCorrectionRange(_ items: [TherapySnapshot.RangeItem]) async throws {
        guard let applyChange else { throw GlucoseInsightActivationError.unavailable }
        var snapshot = TherapySnapshot()
        snapshot.correctionRange = items
        SettingsHistoryManager.shared.expect(.insight)
        try await applyChange(try snapshot.change(for: [.correctionRange], daySet: nil).change)
    }

    private func applySuspendThreshold(_ mgdl: Double) async throws {
        guard let applyChange else { throw GlucoseInsightActivationError.unavailable }
        var snapshot = TherapySnapshot()
        snapshot.suspendThreshold = mgdl
        SettingsHistoryManager.shared.expect(.insight)
        try await applyChange(try snapshot.change(for: [.suspendThreshold], daySet: nil).change)
    }

    // MARK: What the family says

    func updateProfile(_ profile: InsightProfile) {
        self.profile = profile
        defaults.insightProfile = profile
        // The patterns depend on the kindergarten days and times: worked out again from what is on the phone.
        Task {
            let history = await store.history()
            var status = self.status
            await analyze(history, into: &status, now: Date())
            publish(status)
        }
    }

    func acceptLearned(_ note: InsightProfile.Note) {
        var profile = self.profile
        profile.proposed.removeAll { $0.id == note.id }
        profile.notes.append(InsightProfile.Note(text: note.text, source: .learned, date: Date()))
        updateProfile(profile)
    }

    func dismissLearned(_ note: InsightProfile.Note) {
        var profile = self.profile
        profile.proposed.removeAll { $0.id == note.id }
        profile.dismissed = Array((profile.dismissed + [note.text]).suffix(30))
        updateProfile(profile)
    }

    private func learn(_ texts: [String]) {
        let known = Set((profile.notes.map(\.text) + profile.proposed.map(\.text) + profile.dismissed).map { $0.lowercased() })
        let fresh = texts.filter { !known.contains($0.lowercased()) }
        guard !fresh.isEmpty else { return }
        var profile = self.profile
        profile.proposed = Array((profile.proposed + fresh.map { InsightProfile.Note(text: $0, source: .learned, date: Date()) }).suffix(5))
        self.profile = profile
        defaults.insightProfile = profile
    }

    /// What was said in LoopFollow.
    private func apply(_ message: GlucoseInsightFeedbackInbox.Message) {
        switch message.action {
        case .rateNow:
            rateNow(helpful: message.helpful ?? false, comment: message.comment, assessmentID: message.target)
        case .rateText:
            rateText(helpful: message.helpful ?? false, comment: message.comment)
        case .accept:
            if let note = profile.proposed.first(where: { $0.id == message.target }) { acceptLearned(note) }
        case .dismiss:
            if let note = profile.proposed.first(where: { $0.id == message.target }) { dismissLearned(note) }
        case .activate, .undo:
            Task { await self.activateFromLoopFollow(message) }
        case .decide:
            guard let target = message.target else { return }
            let topic = InsightBoard.Change.topic(of: target)
            let change = board?.changes.first { $0.topic == topic }
                ?? InsightBoard.Change(id: target, label: target, reason: "", state: .open, activatedAt: nil, canUndo: false)
            switch message.text {
            case "held":
                decide(change, InsightBoard.Decision(kind: .held, date: message.date ?? Date(), until: message.until, comment: nil))
            case "notUseful":
                decide(change, InsightBoard.Decision(kind: .notUseful, date: message.date ?? Date(), until: nil, comment: message.comment))
            case "wrong":
                decide(change, InsightBoard.Decision(kind: .wrong, date: message.date ?? Date(), until: nil, comment: message.comment))
            default:
                decide(change, nil)
            }
        case .proposal:
            Task { await self.proposalFromLoopFollow(message) }
        case .review:
            log.default("LoopFollow asked for a new review of the settings")
            reviewIfDue(manual: true)
        case .watch:
            guard let text = message.text else { return }
            log.default("High watch changed from LoopFollow: %{public}@", text)
            changeWatch(text)
        case .day:
            Task {
                switch message.text {
                case "kindergarten": await DayProfileManager.shared.choose(.kindergarten)
                case "home": await DayProfileManager.shared.choose(.home)
                case "auto": await DayProfileManager.shared.choose(nil)
                case "on": if !DayProfileManager.shared.isEnabled { await DayProfileManager.shared.enable() }
                case "off": DayProfileManager.shared.disable()
                default: break
                }
                self.shareDayProfiles()
            }
        case .note:
            guard let text = message.text, !profile.notes.contains(where: { $0.text == text }) else { return }
            var profile = self.profile
            profile.notes.append(InsightProfile.Note(text: text, source: .family, date: Date()))
            updateProfile(profile)
        }
    }

    /// A suggestion turned on or undone from LoopFollow. Only one Loop still shows, with the setting
    /// as the suggestion was made from (or as it left it, for undo), and only shortly after it was sent.
    private func activateFromLoopFollow(_ message: GlucoseInsightFeedbackInbox.Message) async {
        guard let target = message.target else { return }
        let action = message.action.rawValue
        func finish(_ ok: Bool, _ text: String?) {
            remoteActivation = GlucoseInsightRemoteActivation(target: target, action: action, ok: ok, message: text, date: Date())
            defaults.glucoseInsightRemoteActivation = remoteActivation
            shareDayProfiles()
        }
        if let sent = message.date, Date().timeIntervalSince(sent) > Self.remoteActivationMaximumAge {
            log.default("Insight %{public}@ from LoopFollow is too old: %{public}@", action, target)
            finish(false, String(localized: "Sent too long ago, so nothing was changed. Try again.", comment: "Glucose insight: a suggestion turned on from LoopFollow arrived over an hour late"))
            return
        }
        if suggestionsNow().first(where: { $0.remoteID == target }) == nil, boardActions[target] != nil {
            do {
                if message.action == .undo {
                    try await undoBoardAction(target)
                } else {
                    try await applyBoardAction(target)
                }
                finish(true, nil)
            } catch {
                log.error("Insight %{public}@ from LoopFollow failed: %{public}@", action, String(describing: error))
                finish(false, error.localizedDescription)
            }
            return
        }
        guard let suggestion = suggestionsNow().first(where: { $0.remoteID == target }) else {
            log.default("Insight %{public}@ from LoopFollow: no such suggestion %{public}@", action, target)
            finish(false, String(localized: "Loop no longer has this suggestion, so nothing was changed.", comment: "Glucose insight: a suggestion turned on from LoopFollow is no longer among Loop's suggestions"))
            return
        }
        do {
            if message.action == .undo {
                guard let activation = activation(for: suggestion) else { throw GlucoseInsightActivationError.changedSince }
                try await undo(activation)
            } else {
                guard suggestion.state == .open else {
                    throw suggestion.state == .done ? GlucoseInsightActivationError.nothingToChange : GlucoseInsightActivationError.changedSince
                }
                try await activate(suggestion)
            }
            log.default("Insight %{public}@ from LoopFollow: %{public}@", action, target)
            finish(true, nil)
        } catch {
            log.error("Insight %{public}@ from LoopFollow failed: %{public}@", action, String(describing: error))
            finish(false, error.localizedDescription)
        }
    }

    /// The family's word on the assessment of now, or on an earlier one by its id (from LoopFollow).
    func rateNow(helpful: Bool, comment: String?, assessmentID: String? = nil) {
        // One that was logged; otherwise the one shown now, which LoopFollow may have seen by an older id.
        if let assessmentID, status.assessment?.id != assessmentID, let index = assessments.firstIndex(where: { $0.id == assessmentID }) {
            let feedback = InsightNowAssessment.Feedback(helpful: helpful, comment: comment?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, date: Date())
            assessments[index].feedback = feedback
            defaults.insightAssessments = assessments
            let rated = assessments[index]
            defaults.insightFeedback.append(InsightFeedbackNote(date: Date(), about: "nå", shown: [InsightNowText.title(rated), InsightNowText.detail(rated)].compactMap { $0 }.joined(separator: " "), helpful: helpful, comment: feedback.comment))
            var status = self.status
            status.accuracy = InsightAssessor.accuracy(assessments, now: Date())
            publish(status)
            return
        }
        guard var current = status.assessment else { return }
        let feedback = InsightNowAssessment.Feedback(helpful: helpful, comment: comment?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, date: Date())
        if let index = assessments.lastIndex(where: { $0.kind == current.kind && $0.date <= current.date && current.date.timeIntervalSince($0.date) < .hours(1) }) {
            assessments[index].feedback = feedback
        } else {
            current.feedback = feedback
            assessments.append(current)
        }
        defaults.insightAssessments = assessments
        defaults.insightFeedback.append(InsightFeedbackNote(date: Date(), about: "nå", shown: [InsightNowText.title(current), InsightNowText.detail(current)].compactMap { $0 }.joined(separator: " "), helpful: helpful, comment: feedback.comment))
        var status = self.status
        status.assessment?.feedback = feedback
        status.accuracy = InsightAssessor.accuracy(assessments, now: Date())
        publish(status)
    }

    /// The family's word on the AI's headline and points.
    func rateText(helpful: Bool, comment: String?) {
        guard let text = status.ai else { return }
        let feedback = InsightNowAssessment.Feedback(helpful: helpful, comment: comment?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, date: Date())
        defaults.insightFeedback.append(InsightFeedbackNote(date: Date(), about: "innsikt", shown: ([text.headline] + text.highlights.map { "\($0.title): \($0.detail)" }).joined(separator: " | "), helpful: helpful, comment: feedback.comment))
        var status = self.status
        status.ai?.feedback = feedback
        status.accuracy = InsightAssessor.accuracy(assessments, now: Date())
        publish(status)
    }

    private func publish(_ status: GlucoseInsightStatus) {
        self.status = status
        if let data = try? JSONEncoder().encode(status) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        // LoopFollow reads it from Nightscout, with the suggestions checked against the settings now.
        uploader.upload(statusToShare(status), aiEnabled: aiEnabled || AIChat.shared != nil, usage: defaults.aiUsage(on: Date()))
    }

#if DEBUG
    /// For looking at the insight tab with made-up numbers.
    func setStatusForPreview(_ status: GlucoseInsightStatus) {
        self.status = status
    }
#endif

    // MARK: For the dose advice

    /// What the AI dose advice is told about the child: the texts, the numbers for this part of
    /// the day and today, and the meals most like this one.
    func doseContext(carbs: Double?, foodType: String?, at date: Date) -> AIDoseStatusContext? {
        guard status.longTerm != nil || status.today != nil else { return nil }
        let longTerm = status.longTerm
        let daypart = GlucoseInsight.daypartName(date, calendar: .current)
        return AIDoseStatusContext(
            dataAgeMinutes: status.dataUpdatedAt.map { Int(date.timeIntervalSince($0) / 60) },
            longTermSummary: status.ai?.headline ?? status.longTermText?.summary,
            longTermPoints: status.ai.map { $0.highlights.map { "\($0.title): \($0.detail)" } } ?? status.longTermText?.points ?? [],
            longTermDoseHints: status.analysis.map(Self.slotHints) ?? status.longTermText?.doseHints ?? [],
            familyNotes: profile.notes.map(\.text),
            nowAssessment: status.assessment.flatMap { Calendar.current.isDate($0.date, inSameDayAs: date) && date.timeIntervalSince($0.date) < .minutes(30) ? [InsightNowText.title($0), InsightNowText.detail($0), InsightNowText.withCorrection($0)].compactMap { $0 }.joined(separator: " ") : nil },
            todaySummary: status.todayText.flatMap { Calendar.current.isDate($0.createdAt, inSameDayAs: date) ? $0.summary : nil },
            todayDoseHints: status.todayText.flatMap { Calendar.current.isDate($0.createdAt, inSameDayAs: date) ? $0.doseHints : nil } ?? [],
            daypartNow: longTerm?.dayparts.first { $0.name == daypart },
            today: status.today.flatMap { Calendar.current.isDate($0.computedAt, inSameDayAs: date) ? $0 : nil },
            similarMeals: carbs.map { GlucoseInsight.similarMeals(to: $0, foodType: foodType, at: date, in: longTerm?.meals ?? []) } ?? [],
            earlierAdvice: Array((longTerm?.advice ?? []).suffix(10))
        )
    }
}

/// When the numbers are read and the texts written. Kept apart from the manager so it can be
/// worked out anywhere.
enum GlucoseInsightSchedule {

    /// Nightscout is read again after this long.
    static let dataInterval: TimeInterval = .minutes(30)
    /// The AI's points are written again this often through the day; "now" is worked out in code
    /// after every loop instead.
    static let todayTextInterval: TimeInterval = .hours(2)
    /// The night's look at the weeks behind is written after this hour.
    static let nightlyHour = 4
    /// The fast model writes about today between these hours.
    static let todayHours = 7..<22
    /// The most calls a day for the insight; the dose advice is not counted here.
    static let maximumDeepCallsPerDay = 2
    /// Through the day the fast model writes, every two hours and when asked for.
    static let maximumFastCallsPerDay = 12
    /// After a failed call, the next try waits this long.
    static let retryInterval: TimeInterval = .minutes(30)
    /// When the settings are gone through, in minutes after midnight: when the night is over and
    /// counted, before lunch, in the afternoon and in the evening. A pattern that shows through
    /// the day is seen the same day (Julia, 10 December 2026: "bør kjøre flere ganger per dag, og
    /// analysere mønstre utover dagen").
    static let reviewTimes = [6 * 60, 10 * 60 + 30, 15 * 60, 19 * 60 + 30]

    /// The latest of the review times that has come.
    static func latestReviewTime(before now: Date, calendar: Calendar = .current) -> Date? {
        let midnight = calendar.startOfDay(for: now)
        func times(_ day: Date) -> [Date] {
            reviewTimes.compactMap { calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: day) }
        }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: midnight) ?? midnight
        return (times(yesterday) + times(midnight)).filter { $0 <= now }.max()
    }

    /// Whether a new review of the settings is due: none yet, or the latest is from before the
    /// review time that has last come.
    static func reviewIsDue(latest: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let latest else { return true }
        guard let due = latestReviewTime(before: now, calendar: calendar) else { return false }
        return latest < due
    }

    struct DueWork: Equatable {
        var data = false
        var longTermText = false
        var todayText = false
    }

    /// What is due at `now`. `aiEnabled` is false while AI dose advice is off or the app has no key.
    static func dueWork(status: GlucoseInsightStatus, attempts: GlucoseInsightAttempts, aiEnabled: Bool, lastDataAttempt: Date?, now: Date, calendar: Calendar = .current) -> DueWork {
        var due = DueWork()
        let dataAge = status.dataUpdatedAt.map { now.timeIntervalSince($0) } ?? .infinity
        let lastTry = lastDataAttempt.map { now.timeIntervalSince($0) } ?? .infinity
        due.data = dataAge >= dataInterval && lastTry >= .minutes(10)

        guard aiEnabled else { return due }
        let attempts = attempts.on(now, calendar: calendar)

        // The long-term text: once after the night hour each day.
        var nightly = calendar.date(bySettingHour: nightlyHour, minute: 0, second: 0, of: now) ?? now
        if nightly > now {
            nightly = calendar.date(byAdding: .day, value: -1, to: nightly) ?? nightly
        }
        if status.longTerm != nil,
           (status.longTermText?.createdAt ?? .distantPast) < nightly,
           attempts.deep < maximumDeepCallsPerDay,
           now.timeIntervalSince(attempts.lastDeep ?? .distantPast) >= retryInterval {
            due.longTermText = true
        }

        // Today's text: first thing in the morning, then every half hour so "now" stays current.
        if status.today != nil,
           todayHours.contains(calendar.component(.hour, from: now)),
           attempts.fast < maximumFastCallsPerDay,
           now.timeIntervalSince(attempts.lastFast ?? .distantPast) >= retryInterval {
            let written = status.todayText?.createdAt ?? .distantPast
            if written < calendar.startOfDay(for: now) {
                due.todayText = true
            } else if now.timeIntervalSince(written) >= todayTextInterval {
                due.todayText = true
            }
        }
        return due
    }
}

/// What the dose advice is told from the insight.
struct AIDoseStatusContext: Encodable {
    var dataAgeMinutes: Int?
    var longTermSummary: String?
    var longTermPoints: [String]
    var longTermDoseHints: [String]
    /// What the family has said about him, to be taken as given.
    var familyNotes: [String] = []
    /// The insight's assessment of now from the moments most like it.
    var nowAssessment: String?
    var todaySummary: String?
    var todayDoseHints: [String]
    var daypartNow: GlucoseInsightDaypart?
    var today: GlucoseInsightToday?
    var similarMeals: [GlucoseInsightMeal]
    var earlierAdvice: [GlucoseInsightAdvice]
}

/// The therapy settings at the middle of each part of the day.
struct GlucoseInsightTherapy: Encodable, Equatable {
    var daypart: String
    var carbRatioGramsPerUnit: Double?
    var insulinSensitivityMmolPerUnit: Double?
    var basalRateUnitsPerHour: Double?
    var targetMmol: [Double]?

    static func dayparts(_ settings: LoopSettings?, on date: Date, calendar: Calendar = .current) -> [GlucoseInsightTherapy] {
        guard let settings else { return [] }
        let startOfDay = calendar.startOfDay(for: date)
        return GlucoseInsight.dayparts.map { part in
            let middle = startOfDay.addingTimeInterval(.hours(Double(part.hours.lowerBound + part.hours.upperBound) / 2))
            let target = settings.glucoseTargetRangeSchedule?.quantityRange(at: middle)
            return GlucoseInsightTherapy(
                daypart: part.name,
                carbRatioGramsPerUnit: settings.carbRatioSchedule?.value(at: middle),
                insulinSensitivityMmolPerUnit: settings.insulinSensitivitySchedule.map { GlucoseInsight.round1($0.quantity(at: middle).doubleValue(for: .millimolesPerLiter)) },
                basalRateUnitsPerHour: settings.basalRateSchedule.map { ($0.value(at: middle) * 100).rounded() / 100 },
                targetMmol: target.map { [GlucoseInsight.round1($0.lowerBound.doubleValue(for: .millimolesPerLiter)), GlucoseInsight.round1($0.upperBound.doubleValue(for: .millimolesPerLiter))] }
            )
        }
    }
}

/// Calls made today, for the daily ceilings.
struct GlucoseInsightAttempts: Codable, Equatable {
    var day = ""
    var deep = 0
    var fast = 0
    var lastDeep: Date?
    var lastFast: Date?

    /// The counts for `date`'s day: zero on a new day.
    func on(_ date: Date, calendar: Calendar = .current) -> GlucoseInsightAttempts {
        let key = AIDailyUsage.dayKey(date, calendar: calendar)
        return day == key ? self : GlucoseInsightAttempts(day: key, lastDeep: lastDeep, lastFast: lastFast)
    }

    mutating func record(_ tier: AIChat.Tier, at date: Date, calendar: Calendar = .current) {
        self = on(date, calendar: calendar)
        switch tier {
        case .deep:
            deep += 1
            lastDeep = date
        case .fast, .quick, .analysis:
            fast += 1
            lastFast = date
        }
    }
}

// MARK: - Turning suggestions on

enum InsightChatProposalError: LocalizedError {
    case unreadable
    case notCurrent
    case tooBig

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return String(localized: "Loop couldn't read the change, so nothing was changed.", comment: "Glucose insight: a change from LoopFollow's AI chat could not be read")
        case .notCurrent:
            return String(localized: "The setting isn't what the AI thought it was, so nothing was changed. Ask again.", comment: "Glucose insight: a change from the AI chat started from another value than the setting has")
        case .tooBig:
            return String(localized: "The change is bigger than one safe step, so nothing was changed. Ask for a smaller step.", comment: "Glucose insight: a change from the AI chat went beyond one step")
        }
    }
}

enum GlucoseInsightActivationError: LocalizedError {
    case unavailable
    case noSchedule
    case nothingToChange
    case changedSince

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "Loop isn't ready to change settings yet. Try again in a moment.", comment: "Glucose insight: a suggestion can't be turned on before Loop has started")
        case .noSchedule:
            return String(localized: "This setting has no schedule in Loop yet.", comment: "Glucose insight: the setting a suggestion changes isn't set up")
        case .nothingToChange:
            return String(localized: "The setting already has this value.", comment: "Glucose insight: a suggestion that would change nothing")
        case .changedSince:
            return String(localized: "The setting has been changed since, so it is left as it is.", comment: "Glucose insight: undo refused because the schedule was edited after the suggestion was turned on")
        }
    }
}

extension GlucoseInsightManager {
    /// The setting's schedule now, in the suggestion's unit (g/U, mmol/L/U or U/h).
    func scheduleItems(for setting: GlucoseInsightSuggestion.Setting, set: InsightDayKind? = nil) -> [RepeatingScheduleValue<Double>]? {
        let days = DayProfileManager.shared
        if days.isEnabled, let set, set != days.state.active {
            return days.settings(for: set)?.items(for: setting).map(\.scheduleValue)
        }
        guard let settings = settings() else { return nil }
        switch setting {
        case .carbRatio:
            return settings.carbRatioSchedule?.items
        case .insulinSensitivity:
            guard let schedule = settings.insulinSensitivitySchedule else { return nil }
            return schedule.items.map {
                // Not rounded: a stretch the suggestion leaves alone must go back to mg/dL just as it was.
                RepeatingScheduleValue(startTime: $0.startTime, value: HKQuantity(unit: schedule.unit, doubleValue: $0.value).doubleValue(for: .millimolesPerLiter))
            }
        case .basalRate:
            return settings.basalRateSchedule?.items
        }
    }

    /// What turning the suggestion on would change, or nil when it would change nothing.
    func preview(_ suggestion: GlucoseInsightSuggestion) -> [GlucoseInsightScheduleChange]? {
        scheduleItems(for: suggestion.setting, set: suggestion.dayKind).flatMap { GlucoseInsight.applying(suggestion, to: $0)?.changes }
    }

    /// The last time this suggestion was turned on, while that is still how the setting is.
    func activation(for suggestion: GlucoseInsightSuggestion) -> GlucoseInsightActivation? {
        guard let activation = activations.last(where: { $0.matches(suggestion) }),
              let items = scheduleItems(for: suggestion.setting, set: suggestion.dayKind),
              items.map(GlucoseInsightActivation.Item.init) == activation.newItems
        else { return nil }
        return activation
    }

    func activate(_ suggestion: GlucoseInsightSuggestion) async throws {
        guard let items = scheduleItems(for: suggestion.setting, set: suggestion.dayKind) else { throw GlucoseInsightActivationError.noSchedule }
        guard let result = GlucoseInsight.applying(suggestion, to: items) else { throw GlucoseInsightActivationError.nothingToChange }

        try await save(result.items, for: suggestion.setting, set: suggestion.dayKind)
        log.default("Turned on insight suggestion: %{public}@", String(describing: suggestion))
        // As saved, if Loop has it already (the pump may round a basal rate), otherwise as sent.
        let previous = items.map(GlucoseInsightActivation.Item.init)
        let saved = scheduleItems(for: suggestion.setting, set: suggestion.dayKind)?.map(GlucoseInsightActivation.Item.init)
        let activation = GlucoseInsightActivation(
            suggestion: suggestion,
            date: Date(),
            previousItems: previous,
            newItems: saved.flatMap { $0 == previous ? nil : $0 } ?? result.items.map(GlucoseInsightActivation.Item.init)
        )
        activations = Array((activations + [activation]).suffix(20))
        defaults.glucoseInsightActivations = activations
    }

    /// Puts the schedule back as it was, if no one has changed it since.
    func undo(_ activation: GlucoseInsightActivation) async throws {
        guard let items = scheduleItems(for: activation.suggestion.setting, set: activation.suggestion.dayKind),
              items.map(GlucoseInsightActivation.Item.init) == activation.newItems
        else { throw GlucoseInsightActivationError.changedSince }

        try await save(activation.previousItems.map(\.scheduleValue), for: activation.suggestion.setting, set: activation.suggestion.dayKind)
        log.default("Undid insight suggestion: %{public}@", String(describing: activation.suggestion))
        activations.removeAll { $0 == activation }
        defaults.glucoseInsightActivations = activations
    }

    /// Saves a schedule: in Loop's settings, or in the set not in use now. A change to the
    /// evening or night goes to both sets, since they share it.
    private func save(_ items: [RepeatingScheduleValue<Double>], for setting: GlucoseInsightSuggestion.Setting, set: InsightDayKind?) async throws {
        let days = DayProfileManager.shared
        if days.isEnabled, let set, set != days.state.active {
            guard let stored = days.settings(for: set) else { throw GlucoseInsightActivationError.noSchedule }
            SettingsHistoryManager.shared.expect(.insight)
            days.store(stored.replacing(setting, with: items.map(GlucoseInsightActivation.Item.init)), for: set)
            return
        }
        guard let applyChange else { throw GlucoseInsightActivationError.unavailable }
        try await applyChange(try Self.change(for: setting, items: items))
        days.syncShared()
    }

    nonisolated static func change(for setting: GlucoseInsightSuggestion.Setting, items: [RepeatingScheduleValue<Double>]) throws -> RemoteTherapySettingsChange {
        switch setting {
        case .carbRatio:
            return try RemoteTherapySettingsChange(carbRatioItems: items)
        case .insulinSensitivity:
            return try RemoteTherapySettingsChange(insulinSensitivityItems: items, insulinSensitivityUnit: .millimolesPerLiter)
        case .basalRate:
            return try RemoteTherapySettingsChange(basalRateItems: items)
        }
    }
}

extension UserDefaults {
    private static let glucoseInsightRemoteActivationKey = "com.loopkit.Loop.glucoseInsightRemoteActivation"

    var glucoseInsightRemoteActivation: GlucoseInsightRemoteActivation? {
        get { data(forKey: Self.glucoseInsightRemoteActivationKey).flatMap { try? JSONDecoder().decode(GlucoseInsightRemoteActivation.self, from: $0) } }
        set { set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.glucoseInsightRemoteActivationKey) }
    }
}

extension UserDefaults {
    private static let glucoseInsightActivationsKey = "com.loopkit.Loop.glucoseInsightActivations"

    var glucoseInsightActivations: [GlucoseInsightActivation] {
        get {
            guard let data = data(forKey: Self.glucoseInsightActivationsKey) else { return [] }
            return (try? JSONDecoder().decode([GlucoseInsightActivation].self, from: data)) ?? []
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.glucoseInsightActivationsKey) }
    }
}

extension UserDefaults {
    private static let glucoseInsightAttemptsKey = "com.loopkit.Loop.glucoseInsightAttempts"

    var glucoseInsightAttempts: GlucoseInsightAttempts {
        get {
            guard let data = data(forKey: Self.glucoseInsightAttemptsKey) else { return GlucoseInsightAttempts() }
            return (try? JSONDecoder().decode(GlucoseInsightAttempts.self, from: data)) ?? GlucoseInsightAttempts()
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.glucoseInsightAttemptsKey) }
    }
}

// MARK: - Writing the texts

/// Asks the model what the numbers mean, in as few words as will do.
struct GlucoseInsightWriter {
    let chat: AIChat

    func longTerm(_ longTerm: GlucoseInsightLongTerm, today: GlucoseInsightToday?, therapy: [GlucoseInsightTherapy], childProfile: String, now: Date) async throws -> GlucoseInsightText {
        struct Input: Encodable {
            var localTime: String
            var childProfile: String
            var therapy: [GlucoseInsightTherapy]
            var longTerm: GlucoseInsightLongTerm
            var today: GlucoseInsightToday?
        }
        let input = Input(localTime: Self.localTime(now), childProfile: childProfile, therapy: therapy, longTerm: longTerm, today: today)
        let body = try Self.requestBody(system: Self.longTermPrompt, input: input, reasoning: "high", schema: Self.longTermSchema)
        var text = try Self.parseLongTerm(try await chat.send(body, timeout: 300, tier: .deep), now: now)
        text.suggestions = GlucoseInsight.validSuggestions(text.suggestions ?? [], patterns: longTerm.patterns ?? [], therapy: therapy)
        return text
    }

    func today(_ today: GlucoseInsightToday, now loop: LoopNow?, longTerm: GlucoseInsightLongTerm?, longTermText: GlucoseInsightText?, therapy: [GlucoseInsightTherapy], childProfile: String, now: Date, tier: AIChat.Tier = .quick) async throws -> GlucoseInsightText {
        struct Input: Encodable {
            var localTime: String
            var childProfile: String
            var therapy: [GlucoseInsightTherapy]
            var now: LoopNow?
            var weekSummary: String?
            var weekTrend: String?
            var weekFixes: [String]
            var longTermDoseHints: [String]
            var dayparts: [GlucoseInsightDaypart]
            var recentDays: [GlucoseInsightDay]
            var weeks: [GlucoseInsightWeek]
            var today: GlucoseInsightToday
        }
        let input = Input(
            localTime: Self.localTime(now),
            childProfile: childProfile,
            therapy: therapy,
            now: loop,
            weekSummary: longTermText?.summary,
            weekTrend: longTermText?.trend,
            weekFixes: longTermText?.fixes ?? [],
            longTermDoseHints: longTermText?.doseHints ?? [],
            dayparts: longTerm?.dayparts ?? [],
            recentDays: longTerm?.recentDays ?? [],
            weeks: longTerm?.weeks ?? [],
            today: today
        )
        let body = try Self.requestBody(system: Self.todayPrompt, input: input, reasoning: tier == .quick ? "low" : "medium", schema: Self.todaySchema)
        return try Self.parseToday(try await chat.send(body, timeout: 120, tier: tier), now: now)
    }

    static func localTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.dateFormat = "EEEE d. MMMM yyyy HH:mm"
        return formatter.string(from: date)
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.dateFormat = "EEE d. MMM HH:mm"
        encoder.dateEncodingStrategy = .formatted(formatter)
        return encoder
    }

    static func requestBody<T: Encodable>(system: String, input: T, reasoning: String, schema: [String: Any]) throws -> [String: Any] {
        let json = String(data: try encoder().encode(input), encoding: .utf8) ?? "{}"
        return [
            "reasoning_effort": reasoning,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": json],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": "glucose_insight",
                    "strict": true,
                    "schema": schema,
                ] as [String: Any],
            ] as [String: Any],
        ]
    }

    private static func content(of data: Data) throws -> Data {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message
            }
            var choices: [Choice]
        }
        guard let content = (try? JSONDecoder().decode(Completion.self, from: data))?.choices.first?.message.content?.data(using: .utf8) else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        return content
    }

    static func parseToday(_ data: Data, now: Date) throws -> GlucoseInsightText {
        struct Answer: Decodable {
            var now: String
            var action: String
            var today: String
            var causes: [String]?
            var fixes: [String]?
            var dose_hints: [String]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: try content(of: data)) else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        let action = answer.action.trimmingCharacters(in: .whitespacesAndNewlines)
        return GlucoseInsightText(
            summary: answer.today,
            points: [],
            doseHints: answer.dose_hints,
            createdAt: now,
            now: answer.now,
            action: action.isEmpty ? nil : action,
            causes: cleaned(answer.causes),
            fixes: cleaned(answer.fixes)
        )
    }

    static func parseLongTerm(_ data: Data, now: Date) throws -> GlucoseInsightText {
        struct Answer: Decodable {
            struct Suggestion: Decodable {
                var setting: GlucoseInsightSuggestion.Setting
                var daypart: String
                var current: Double
                var proposed: Double
                var reason: String
            }
            var week: String
            var trend: String?
            var points: [String]
            var fixes: [String]?
            var dose_hints: [String]
            var suggestions: [Suggestion]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: try content(of: data)) else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        return GlucoseInsightText(
            summary: answer.week,
            points: answer.points,
            doseHints: answer.dose_hints,
            createdAt: now,
            suggestions: answer.suggestions.map {
                GlucoseInsightSuggestion(setting: $0.setting, daypart: $0.daypart, startHour: 0, endHour: 0, current: $0.current, proposed: $0.proposed, reason: $0.reason, evidenceDays: 0)
            },
            trend: answer.trend.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "",
            fixes: cleaned(answer.fixes)
        )
    }

    /// Without empty lines; nil when nothing is left.
    private static func cleaned(_ lines: [String]?) -> [String]? {
        let kept = (lines ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept
    }

    private static let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]

    static let todaySchema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["now", "action", "today", "causes", "fixes", "dose_hints"],
        "properties": [
            "now": ["type": "string"],
            "action": ["type": "string"],
            "today": ["type": "string"],
            "causes": strings,
            "fixes": strings,
            "dose_hints": strings,
        ] as [String: Any],
    ]

    static let longTermSchema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["week", "trend", "points", "fixes", "dose_hints", "suggestions"],
        "properties": [
            "week": ["type": "string"],
            "trend": ["type": "string"],
            "points": strings,
            "fixes": strings,
            "dose_hints": strings,
            "suggestions": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["setting", "daypart", "current", "proposed", "reason"],
                    "properties": [
                        "setting": ["type": "string", "enum": GlucoseInsightSuggestion.Setting.allCases.map(\.rawValue)] as [String: Any],
                        "daypart": ["type": "string", "enum": GlucoseInsight.dayparts.map(\.name)] as [String: Any],
                        "current": ["type": "number"],
                        "proposed": ["type": "number"],
                        "reason": ["type": "string"],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ] as [String: Any],
    ]

    static let commonRules = """
        Tallene er regnet ut i appen og er riktige; ikke regn dem om, og ikke finn på tall som ikke står der. Blodsukker er i mmol/L, målområdet 3,9–10. Målet er mer tid i målområdet (time in range) uten flere følinger.
        - loop_forecast_error: faktisk minus Loops prognose (median). Positivt betyr at Loop spår for lavt der og trenger mer insulin enn den tror; negativt at den spår for høyt.
        - Måltider med flags (extra_carbs, correction, treated_low, started_low) er forstyrret og teller ikke i mønstrene. bolus_minutes_after_start: minutter fra maten til bolusen (negativt = bolus før maten, mangler = ingen bolus).
        - recent_days er de siste 14 hele dagene, weeks de siste fire ukene (nyeste sist). Se alltid dagens tall mot dem, så du ikke trekker slutninger av én dag.
        - therapy er innstillingene slik de er nå. De kan være endret nylig, så dager før endringen sier mindre om dem.
        - Et lite barn er svært følsomt for insulin; føling er farligere enn et forbigående høyt blodsukker.
        - Skriv på norsk, kort og rett på sak, som en erfaren diabetessykepleier som sender en melding til en travel forelder. Ingen innledning, ingen forbehold, ingen generelle diabetesråd. Bruk tall når de sier noe.
        - Et forslag skal være konkret: hva, når og hvor mye (for eksempel «Gi middagsbolus 15 min før maten – i dag kom den 20 min etter, og toppen ble 14,2.»). Aldri «følg med», «vurder å se på» eller «snakk med diabetesteamet».
        """

    static let longTermPrompt = """
        Du ser på blodsukkeret til et lite barn med type 1-diabetes som bruker Loop (automatisk insulin, Omnipod DASH). Omsorgspersonen leser det du skriver på telefonen, og en annen modell bruker dose_hints når den foreslår bolus.

        Du får de siste ukene ferdig regnet ut: per del av døgnet, de siste 14 dagene dag for dag (recent_days), de fire siste ukene (weeks), terapiinnstillingene per del av døgnet (therapy) og patterns: hvor mange dager de siste to ukene hver del av døgnet gikk likt (høyt etter måltid, lavt etter måltid, lave, høye dager, stigende/fallende netter).

        \(commonRules)

        Svar med:
        - week: hvordan uka har vært, i én eller to korte setninger (maks 30 ord). Det viktigste først.
        - trend: én setning (maks 25 ord) om retningen over dager, uker og måneden: time in range og snitt siste uke mot ukene før, og hva som har endret seg.
        - points: 0–3 korte funn (maks 15 ord hver) som er verdt å vite, med tid på døgnet.
        - fixes: 2–4 konkrete tiltak som gir mest mer tid i målområdet, det som gir mest først. Hvert tiltak: hva, når på døgnet og hvor mye, og hvorfor (tallet det bygger på). Maks 25 ord hver. Tiltak kan være tidspunkt for bolus, mat som går høyt, korrigering, overstyring eller en innstilling (da samme endring som i suggestions).
        - dose_hints: 0–4 korte hint for bolus per del av døgnet eller mattype.
        - suggestions: endringer i terapiinnstillingene, bare når patterns viser samme mønster minst 3 dager. setting er carb_ratio (g/E; lavere tall gir mer insulin), insulin_sensitivity (mmol/L per E; lavere tall gir mer insulin) eller basal_rate (E/t). current er dagens verdi fra therapy for den delen av døgnet, proposed den nye (maks 20 % endring, helst 10 %). reason: én setning med mønsteret og antall dager. Foreslå heller færre enn flere, og aldri mer insulin der det har vært føling. Tom liste når ingenting holder.
        """

    static let todayPrompt = """
        Du skriver en kort status om blodsukkeret til et lite barn med type 1-diabetes som bruker Loop (automatisk insulin, Omnipod DASH). Omsorgspersonen ser den på telefonen flere ganger om dagen.

        Du får situasjonen akkurat nå fra Loop (now: blodsukker, endring siste 15 min, insulin og karbo om bord, Loops prognose og hva Loop ville anbefalt i bolus), dagens tall, de siste 14 dagene (recent_days), de fire siste ukene (weeks), mønstrene per del av døgnet og ukas oppsummering og tiltak.

        \(commonRules)
        - forecast_deviation_mmol i today: dagens prognosefeil minus den vanlige. Over +1 betyr at barnet trenger mer insulin enn vanlig i dag; under −1 mindre.
        - today.dayparts: hver del av døgnet i dag mot de samme timene uka før. today.so_far mot today.usual_so_far: karbo, bolus og automatisk insulin hittil i dag mot vanlig til samme klokkeslett. hours_since_site_change: alder på poden (over 48 t virker insulinet ofte dårligere).

        Svar med:
        - now: situasjonen akkurat nå i én setning (maks 20 ord), for eksempel «7,8 og flatt, 0,6 E om bord – Loop ser stabilt ut de neste to timene.»
        - action: én kort setning om hva omsorgspersonen bør gjøre nå, bare når noe faktisk bør gjøres (for eksempel «Gi 10 g raske karbo – Loop spår 3,6 om 40 min.» eller «Vurder korrigering – 13 og stigende 2 t etter middag, Loop anbefaler 0,4 E.»). Tom tekst når alt er greit. Aldri insulin når blodsukkeret er under 5 eller faller.
        - today: dagen så langt i én setning (maks 25 ord), og hvordan den er mot de siste dagene og ukene.
        - causes: når dagen går dårligere enn vanlig (lavere time in range, mer over 10 eller flere følinger): 1–3 grunner, den viktigste først, hver med tallet som viser det (måltid som gikk høyt, sen eller manglende bolus, mer karbo enn vanlig, mindre insulin enn vanlig, Loop som spår for lavt i dag, gammel pod). Skriv «trolig» når tallene ikke viser det sikkert. Tom liste når dagen er som vanlig.
        - fixes: 0–3 konkrete tiltak for resten av dagen og i morgen som gir mer tid i målområdet, hver med hva, når og hvor mye (maks 25 ord). Bygg på causes og ukas tiltak. Aldri mer insulin når det har vært føling i dag eller blodsukkeret er under 5. Tom liste når dagen er som vanlig og ingenting er å hente.
        - dose_hints: 0–2 hint for resten av dagen. Tom liste når dagen er som vanlig.
        """
}

/// When the carb ratio and basal schedules were last seen to change, so suggestions only count
/// the days after.
struct InsightSettingsSeen: Codable, Equatable {
    var carbRatio: [GlucoseInsightActivation.Item] = []
    var carbRatioSince: Date?
    /// With a set for each kind of day.
    var kindergartenCarbRatio: [GlucoseInsightActivation.Item] = []
    var kindergartenCarbRatioSince: Date?
    var homeCarbRatio: [GlucoseInsightActivation.Item] = []
    var homeCarbRatioSince: Date?
    var basal: [GlucoseInsightActivation.Item] = []
    var basalSince: Date?
}

extension UserDefaults {
    private static let insightSettingsSeenKey = "com.loopkit.Loop.insightSettingsSeen"

    var insightSettingsSeen: InsightSettingsSeen {
        get {
            guard let data = data(forKey: Self.insightSettingsSeenKey) else { return InsightSettingsSeen() }
            return (try? JSONDecoder().decode(InsightSettingsSeen.self, from: data)) ?? InsightSettingsSeen()
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.insightSettingsSeenKey) }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
