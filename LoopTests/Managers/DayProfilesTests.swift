//
//  DayProfilesTests.swift
//  LoopTests
//
//  A set of settings for kindergarten days and one for home days (29 November 2026): the
//  evening and night shared, the set for the coming day changed at 17:00, and the insight's
//  suggestions made for each set.
//

import XCTest
import HealthKit
import LoopCore
import LoopKit
@testable import Loop

final class DayProfilesTests: XCTestCase {
    private typealias Item = DayProfileSettings.Item

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }()

    /// Monday 9 November 2026 plus `day` days, at `hour`:`minute`.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, calendar: Calendar? = nil) -> Date {
        let calendar = calendar ?? self.calendar
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: hour, minute: minute))!
        return calendar.date(byAdding: .day, value: day, to: monday)!
    }

    private func h(_ hour: Double) -> TimeInterval { hour * 3600 }

    private func set(carbRatio: [Item], basal: [Item] = [Item(start: 0, value: 0.1)]) -> DayProfileSettings {
        DayProfileSettings(carbRatio: carbRatio, insulinSensitivity: [Item(start: 0, value: 270)], insulinSensitivityUnit: "mg/dL", basalRate: basal)
    }

    // MARK: Shared evening and night

    func testTheDaytimeIsKeptAndTheRestShared() {
        let day = [Item(start: 0, value: 12), Item(start: h(10), value: 8)]
        let rest = [Item(start: 0, value: 14), Item(start: h(12), value: 10), Item(start: h(19), value: 16)]
        XCTAssertEqual(DayProfileSettings.merged(day: day, rest: rest), [
            Item(start: 0, value: 14),
            Item(start: h(6), value: 12),
            Item(start: h(10), value: 8),
            Item(start: h(17), value: 10),
            Item(start: h(19), value: 16),
        ])
    }

    func testAnEveningChangeReachesTheOtherSet() {
        let kindergarten = set(carbRatio: [Item(start: 0, value: 10), Item(start: h(11), value: 8), Item(start: h(14), value: 10)])
        let liveHome = set(carbRatio: [Item(start: 0, value: 10), Item(start: h(19), value: 12)])
        let updated = kindergarten.keepingDay(sharedFrom: liveHome)
        XCTAssertEqual(updated.carbRatio, [Item(start: 0, value: 10), Item(start: h(11), value: 8), Item(start: h(14), value: 10), Item(start: h(19), value: 12)])
        XCTAssertTrue(updated.dayDiffers(from: liveHome))
        XCTAssertFalse(liveHome.dayDiffers(from: liveHome))
    }

    func testOnlyTheSchedulesThatDifferAreSent() throws {
        let home = set(carbRatio: [Item(start: 0, value: 10)])
        let kindergarten = set(carbRatio: [Item(start: 0, value: 10), Item(start: h(11), value: 8), Item(start: h(14), value: 10)])
        XCTAssertNil(try home.change(from: home))
        let change = try XCTUnwrap(try kindergarten.change(from: home))
        XCTAssertNotNil(change.carbRatioItems)
        XCTAssertNil(change.basalRateItems, "the same basal rates: nothing sent to the pod")
        XCTAssertNil(change.insulinSensitivityItems)
    }

    // MARK: The set for the day

    func testTheSetFollowsTheWeekdayAndChangesAt17() {
        let weekdays = [2, 3, 4, 5, 6]
        XCTAssertEqual(DayProfilePlan.planned(for: date(0, 9), weekdays: weekdays, calendar: calendar), .kindergarten, "Monday morning")
        XCTAssertEqual(DayProfilePlan.planned(for: date(4, 16, 59), weekdays: weekdays, calendar: calendar), .kindergarten, "Friday afternoon")
        XCTAssertEqual(DayProfilePlan.planned(for: date(4, 17), weekdays: weekdays, calendar: calendar), .home, "Friday 17:00 is for Saturday")
        XCTAssertEqual(DayProfilePlan.planned(for: date(6, 17), weekdays: weekdays, calendar: calendar), .kindergarten, "Sunday 17:00 is for Monday")
        XCTAssertTrue(DayProfilePlan.isTomorrow(date(6, 17), calendar: calendar))
        XCTAssertFalse(DayProfilePlan.isTomorrow(date(6, 3), calendar: calendar))
    }

    func testAChoiceHoldsForItsDayOnly() {
        var state = DayProfilesState()
        state.chosenDay = DayProfilePlan.dayKey(for: date(1, 8), calendar: calendar)   // Tuesday: ill at home
        state.chosenKind = .home
        let weekdays = [2, 3, 4, 5, 6]
        XCTAssertEqual(DayProfilePlan.wanted(for: date(0, 18), state: state, weekdays: weekdays, calendar: calendar), .home, "chosen on Monday evening for Tuesday")
        XCTAssertEqual(DayProfilePlan.wanted(for: date(1, 12), state: state, weekdays: weekdays, calendar: calendar), .home)
        XCTAssertEqual(DayProfilePlan.wanted(for: date(1, 17), state: state, weekdays: weekdays, calendar: calendar), .kindergarten, "Wednesday follows the weekday")
    }

    // MARK: Changing set

    @MainActor
    func testLoopChangesSetAndKeepsEachSetsDaytime() async throws {
        let local = Calendar.current
        var live = LoopSettings(
            insulinSensitivitySchedule: InsulinSensitivitySchedule(unit: .milligramsPerDeciliter, dailyItems: [RepeatingScheduleValue(startTime: 0, value: 270)]),
            basalRateSchedule: BasalRateSchedule(dailyItems: [RepeatingScheduleValue(startTime: 0, value: 0.1)]),
            carbRatioSchedule: CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 10)])
        )
        var sent: [RemoteTherapySettingsChange] = []
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let manager = DayProfileManager(defaults: defaults)
        manager.start(settings: { live }, apply: { change in
            sent.append(change)
            if let items = change.carbRatioItems { live.carbRatioSchedule = CarbRatioSchedule(unit: .gram(), dailyItems: items) }
            if let items = change.basalRateItems { live.basalRateSchedule = BasalRateSchedule(dailyItems: items) }
        }, weekdays: { [2, 3, 4, 5, 6] })

        // Monday: on, kindergarten in use; lunch made stronger in it.
        await manager.enable(now: date(0, 9, calendar: local))
        XCTAssertEqual(manager.state.active, .kindergarten)
        live.carbRatioSchedule = CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 10), RepeatingScheduleValue(startTime: h(11), value: 8), RepeatingScheduleValue(startTime: h(14), value: 10)])
        await manager.tick(now: date(0, 12, calendar: local))
        XCTAssertTrue(sent.isEmpty, "a weekday: no change of set")

        // Friday 17:00: home for Saturday; the evening changed meanwhile goes to both.
        live.carbRatioSchedule = CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 10), RepeatingScheduleValue(startTime: h(11), value: 8), RepeatingScheduleValue(startTime: h(14), value: 10), RepeatingScheduleValue(startTime: h(19), value: 12)])
        await manager.tick(now: date(4, 17, 5, calendar: local))
        XCTAssertEqual(manager.state.active, .home)
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(sent.first?.basalRateItems)
        XCTAssertEqual(live.carbRatioSchedule?.items.map(Item.init), [Item(start: 0, value: 10), Item(start: h(19), value: 12)])
        XCTAssertEqual(manager.state.kindergarten?.carbRatio, [Item(start: 0, value: 10), Item(start: h(11), value: 8), Item(start: h(14), value: 10), Item(start: h(19), value: 12)])

        // Sunday 17:00: back to kindergarten with its own lunch.
        await manager.tick(now: date(6, 17, 5, calendar: local))
        XCTAssertEqual(manager.state.active, .kindergarten)
        XCTAssertEqual(live.carbRatioSchedule?.value(at: local.startOfDay(for: Date()).addingTimeInterval(h(11.5))), 8)

        // Monday ill: home chosen for the day.
        await manager.choose(.home, now: date(7, 7, calendar: local))
        XCTAssertEqual(manager.state.active, .home)
        XCTAssertEqual(manager.shared(now: date(7, 7, calendar: local)).chosen, .home)
    }

    @MainActor
    func testAFailedChangeIsTriedAgainLater() async {
        let local = Calendar.current
        var live = LoopSettings(
            insulinSensitivitySchedule: InsulinSensitivitySchedule(unit: .milligramsPerDeciliter, dailyItems: [RepeatingScheduleValue(startTime: 0, value: 270)]),
            basalRateSchedule: BasalRateSchedule(dailyItems: [RepeatingScheduleValue(startTime: 0, value: 0.1)]),
            carbRatioSchedule: CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 10)])
        )
        var fails = true
        let manager = DayProfileManager(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        manager.start(settings: { live }, apply: { change in
            if fails { throw GlucoseInsightActivationError.unavailable }
            if let items = change.basalRateItems { live.basalRateSchedule = BasalRateSchedule(dailyItems: items) }
        }, weekdays: { [2, 3, 4, 5, 6] })
        await manager.enable(now: date(0, 9, calendar: local))
        live.basalRateSchedule = BasalRateSchedule(dailyItems: [RepeatingScheduleValue(startTime: 0, value: 0.1), RepeatingScheduleValue(startTime: h(8), value: 0.15), RepeatingScheduleValue(startTime: h(16), value: 0.1)])
        await manager.tick(now: date(4, 17, 5, calendar: local))
        XCTAssertEqual(manager.state.active, .kindergarten)
        XCTAssertNotNil(manager.state.lastError)
        fails = false
        await manager.tick(now: date(4, 17, 10, calendar: local))
        XCTAssertEqual(manager.state.active, .kindergarten, "not before ten minutes")
        await manager.tick(now: date(4, 17, 16, calendar: local))
        XCTAssertEqual(manager.state.active, .home)
        XCTAssertNil(manager.state.lastError)
        XCTAssertEqual(live.basalRateSchedule?.items.count, 1)
    }

    // MARK: Suggestions for each set

    private func mgdl(_ mmol: Double) -> Double { mmol * 18.0182 }

    /// A day with meals at 08:30, 11 and 14; lunch ends at `lunchEnd`, or dips to `lunchLowest`.
    private func day(_ day: Int, lunchEnd: Double, lunchLowest: Double? = nil) -> NightscoutHistory {
        var history = NightscoutHistory()
        for minute in stride(from: 0, to: 24 * 60, by: 5) {
            let mmol: Double
            switch minute {
            case 11 * 60 ..< 13 * 60: mmol = 7 + Double(minute - 660) / 120 * (lunchEnd - 7)
            case 13 * 60 ..< 14 * 60: mmol = lunchLowest ?? lunchEnd
            case 14 * 60 ..< 16 * 60: mmol = lunchEnd - Double(minute - 840) / 120 * (lunchEnd - 7)
            default: mmol = 7
            }
            history.glucose.append(NightscoutGlucoseReading(date: date(day, 0).addingTimeInterval(.minutes(Double(minute))), mgdl: mgdl(mmol)))
        }
        history.treatments = [
            NightscoutTreatment(date: date(day, 8, 30), carbs: 20, insulin: nil, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(day, 8, 30), carbs: nil, insulin: 2, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(day, 11), carbs: 25, insulin: nil, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(day, 11), carbs: nil, insulin: 1.5, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(day, 14), carbs: 12, insulin: nil, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(day, 14), carbs: nil, insulin: 1, foodType: nil, isAutomatic: false),
        ]
        return history
    }

    /// Kindergarten lunches end high; home lunches at the same hours go low.
    private func mixedWeeks() -> NightscoutHistory {
        var history = NightscoutHistory()
        for index in [0, 1, 2, 3, 4, 7, 8, 9] {
            let one = day(index, lunchEnd: 14)
            history.glucose += one.glucose
            history.treatments += one.treatments
        }
        for index in [5, 6, 12] {
            let one = day(index, lunchEnd: 7, lunchLowest: 3.4)
            history.glucose += one.glucose
            history.treatments += one.treatments
        }
        return history
    }

    func testWithOneScheduleTheHomeLowsHoldTheKindergartenSuggestionBack() {
        let report = InsightAnalysis.report(history: mixedWeeks(), profile: InsightProfile(), carbRatioAt: { _ in 10 }, basalAt: { _ in 0.1 }, now: date(13, 6), calendar: calendar)
        XCTAssertFalse(report.recommendations.contains { $0.setting == .carbRatio && $0.startHour == 11 })
    }

    func testWithTwoSetsTheKindergartenSetGetsItsOwnSuggestion() throws {
        let daySets = InsightAnalysis.DaySets(carbRatioAt: { kind, _ in kind == .kindergarten ? 10 : 12 }, carbRatioSince: [:])
        let report = InsightAnalysis.report(history: mixedWeeks(), profile: InsightProfile(), carbRatioAt: { _ in 12 }, basalAt: { _ in 0.1 }, daySets: daySets, now: date(13, 6), calendar: calendar)
        let lunch = try XCTUnwrap(report.recommendations.first { $0.setting == .carbRatio && $0.startHour == 11 })
        XCTAssertEqual(lunch.dayKind, .kindergarten)
        XCTAssertEqual(lunch.current, 10, "from the kindergarten set")
        XCTAssertLessThan(lunch.proposed, 10)
        XCTAssertEqual(report.slots.first { $0.slotID == "kg-lunch" }?.settingGramsPerUnit, 10)
    }

    func testAChangeToOneSetOnlyRestartsItsOwnDays() {
        let daySets = InsightAnalysis.DaySets(carbRatioAt: { _, _ in 10 }, carbRatioSince: [.home: date(12, 0)])
        let report = InsightAnalysis.report(history: mixedWeeks(), profile: InsightProfile(), carbRatioAt: { _ in 10 }, basalAt: { _ in 0.1 }, daySets: daySets, now: date(13, 6), calendar: calendar)
        XCTAssertTrue(report.recommendations.contains { $0.dayKind == .kindergarten && $0.startHour == 11 })
    }

    func testMealsFrom17AreHomeMealsEveryDay() {
        var history = day(0, lunchEnd: 8)
        history.treatments.append(NightscoutTreatment(date: date(0, 17, 30), carbs: 20, insulin: nil, foodType: nil, isAutomatic: false))
        let episodes = InsightAnalysis.episodes(history: history, profile: InsightProfile(), from: date(0, 0), now: date(1, 6), calendar: calendar)
        XCTAssertEqual(episodes.map(\.dayKind), [.kindergarten, .kindergarten, .kindergarten, .home])
        XCTAssertEqual(episodes.last?.slotName, "Middag")
    }

    func testLoopFollowCanChooseTheSet() throws {
        let message = try XCTUnwrap(GlucoseInsightFeedbackInbox.message(from: ["_id": "a", "action": "day", "text": "home"]))
        XCTAssertEqual(message.action, .day)
        XCTAssertEqual(message.text, "home")
    }

    // MARK: Changing a set from LoopFollow (1 December 2026)

    @MainActor
    func testLoopFollowChangesTheSetNotInUseWithoutTouchingLoop() async throws {
        let local = Calendar.current
        var live = LoopSettings(
            insulinSensitivitySchedule: InsulinSensitivitySchedule(unit: .milligramsPerDeciliter, dailyItems: [RepeatingScheduleValue(startTime: 0, value: 270)]),
            basalRateSchedule: BasalRateSchedule(dailyItems: [RepeatingScheduleValue(startTime: 0, value: 0.1)]),
            carbRatioSchedule: CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 10), RepeatingScheduleValue(startTime: h(19), value: 12)])
        )
        var sent: [RemoteTherapySettingsChange] = []
        let manager = DayProfileManager(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        manager.start(settings: { live }, apply: { sent.append($0) }, weekdays: { [2, 3, 4, 5, 6] })
        await manager.enable(now: date(0, 9, calendar: local))
        XCTAssertEqual(manager.state.active, .kindergarten)
        XCTAssertNil(try manager.remoteTarget(.kindergarten), "the set in use is Loop's settings")
        let home = try XCTUnwrap(try manager.remoteTarget(.home))

        // Home lunch weaker, as LoopFollow sends it: the whole day, the evening as it is.
        var changed = home
        changed.carbRatio = [Item(start: 0, value: 10), Item(start: h(11), value: 11), Item(start: h(14), value: 10), Item(start: h(19), value: 12)]
        try manager.storeRemote(changed, for: .home)
        XCTAssertEqual(manager.state.home?.carbRatio, changed.carbRatio)
        XCTAssertEqual(live.carbRatioSchedule?.items.count, 2, "Loop's settings are left alone")
        XCTAssertTrue(sent.isEmpty, "nothing sent to the pump")

        // A change to the shared evening is refused, and the set stays as it was.
        var evening = changed
        evening.carbRatio = [Item(start: 0, value: 10), Item(start: h(19), value: 14)]
        XCTAssertThrowsError(try manager.storeRemote(evening, for: .home)) { error in
            XCTAssertEqual(error as? DayProfileRemoteError, .sharedDiffers(.carbRatio))
        }
        XCTAssertEqual(manager.state.home?.carbRatio, changed.carbRatio)
        XCTAssertTrue(manager.shared(now: date(0, 9, calendar: local)).remoteEdit)

        manager.disable()
        XCTAssertThrowsError(try manager.remoteTarget(.home)) { XCTAssertEqual($0 as? DayProfileRemoteError, .setsOff) }
    }

    func testTheSharedEveningAllowsAUnitConvertedAndBack() {
        let a = DayProfileSettings(carbRatio: [Item(start: 0, value: 10)], insulinSensitivity: [Item(start: 0, value: 252)], insulinSensitivityUnit: "mg/dL", basalRate: [Item(start: 0, value: 0.1)])
        var b = a
        b.insulinSensitivity = [Item(start: 0, value: 252.3)]
        XCTAssertNil(b.sharedDiffers(from: a))
        b.insulinSensitivity = [Item(start: 0, value: 252), Item(start: h(8), value: 300), Item(start: h(16), value: 252)]
        XCTAssertNil(b.sharedDiffers(from: a), "only the daytime differs")
        b.basalRate = [Item(start: 0, value: 0.15)]
        XCTAssertEqual(b.sharedDiffers(from: a), .basalRate)
    }

    func testASetBecomesLoopsSettingsToCheckAChangeAgainst() {
        let live = LoopSettings(
            insulinSensitivitySchedule: InsulinSensitivitySchedule(unit: .milligramsPerDeciliter, dailyItems: [RepeatingScheduleValue(startTime: 0, value: 270)]),
            basalRateSchedule: BasalRateSchedule(dailyItems: [RepeatingScheduleValue(startTime: 0, value: 0.1)]),
            carbRatioSchedule: CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 10)])
        )
        let home = set(carbRatio: [Item(start: 0, value: 10), Item(start: h(11), value: 12)], basal: [Item(start: 0, value: 0.15)])
        let settings = ServicesManager.settings(live, with: home)
        XCTAssertEqual(DayProfileSettings(settings), home)
    }

    func testLoopFollowCanTurnOnASuggestion() throws {
        let message = try XCTUnwrap(GlucoseInsightFeedbackInbox.message(from: ["_id": "a", "action": "activate", "target": "carb_ratio|home|11-12|10.000>9.000", "created_at": "2026-12-01T08:30:00.000Z"]))
        XCTAssertEqual(message.action, .activate)
        XCTAssertEqual(message.target, "carb_ratio|home|11-12|10.000>9.000")
        XCTAssertEqual(message.date, ISO8601DateFormatter().date(from: "2026-12-01T08:30:00Z"))
        XCTAssertEqual(GlucoseInsightFeedbackInbox.message(from: ["_id": "b", "action": "undo"])?.action, .undo)

        let suggestion = GlucoseInsightSuggestion(setting: .carbRatio, daypart: "Lunsj", startHour: 11, endHour: 12, current: 10, proposed: 9, reason: "", evidenceDays: 5, dayKind: .home)
        XCTAssertEqual(suggestion.remoteID, "carb_ratio|home|11-12|10.000>9.000")
        var both = suggestion
        both.dayKind = nil
        XCTAssertEqual(both.remoteID, "carb_ratio|both|11-12|10.000>9.000")
    }

    func testAnOlderSuggestionStillReads() throws {
        let json = #"{"setting":"carb_ratio","daypart":"Lunsj","startHour":11,"endHour":12,"current":10,"proposed":9,"reason":"","evidenceDays":5}"#
        let suggestion = try JSONDecoder().decode(GlucoseInsightSuggestion.self, from: Data(json.utf8))
        XCTAssertNil(suggestion.dayKind)
    }
}
