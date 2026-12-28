//
//  EveningWatchTests.swift
//  LoopTests
//
//  When the high watch (the evening watch) suggests or gives a dose, how large, and what stops it.
//

import Combine
import XCTest
@testable import Loop

final class EveningWatchTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }()

    /// 30 October 2026 at this hour and minute in Oslo (the next day before 06:00).
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        let day = DateComponents(calendar: calendar, year: 2026, month: 10, day: hour < 6 ? 31 : 30, hour: hour, minute: minute)
        return calendar.date(from: day)!
    }

    private func settings(_ mode: EveningWatchSettings.Mode = .automatic) -> EveningWatchSettings {
        var settings = EveningWatchSettings()
        settings.mode = mode
        return settings
    }

    /// Readings every 5 minutes up to `now`, the last one equal to the last value given.
    private func readings(_ values: [Double], until now: Date) -> [EveningWatch.Reading] {
        values.enumerated().map { index, mmol in
            EveningWatch.Reading(date: now.addingTimeInterval(-Double(values.count - 1 - index) * 300), mmol: mmol)
        }
    }

    private func input(_ glucose: [EveningWatch.Reading], boluses: [EveningWatch.Dose] = [], carbs: [EveningWatch.Carbs] = [], iob: Double? = 0.3, forecast: Double? = 6.5, canDose: Bool = true, reducedInsulin: Bool = false, insulinNeeds: Double = 1) -> EveningWatch.Input {
        EveningWatch.Input(glucose: glucose, manualBoluses: boluses, carbs: carbs, iob: iob, lowestForecast: forecast, maximumBolus: 2, canDose: canDose, reducedInsulin: reducedInsulin, insulinNeeds: insulinNeeds)
    }

    /// Flat at 7 for a while, then up to the last values.
    private let rising: [Double] = [7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8.2, 8.4, 8.6, 8.8, 9.0, 9.3]
    private let rising11: [Double] = [9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9.9, 10.1, 10.4, 10.6, 10.9, 11.2]
    private let high: [Double] = [9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 12.4, 12.5, 12.6, 12.5, 12.4, 12.5, 12.6, 12.5]

    private func decide(_ values: [Double], at now: Date, state: EveningWatchState = EveningWatchState(), settings: EveningWatchSettings? = nil, boluses: [EveningWatch.Dose] = [], carbs: [EveningWatch.Carbs] = [], iob: Double? = 0.3, forecast: Double? = 6.5, canDose: Bool = true, reducedInsulin: Bool = false, insulinNeeds: Double = 1) -> (decision: EveningWatchDecision, action: EveningWatchAction?) {
        EveningWatch.decide(state, input: input(readings(values, until: now), boluses: boluses, carbs: carbs, iob: iob, forecast: forecast, canDose: canDose, reducedInsulin: reducedInsulin, insulinNeeds: insulinNeeds), settings: settings ?? self.settings(), now: now, calendar: calendar)
    }

    // MARK: - A dose answers the suggestion

    private func openSuggestion(at date: Date) -> EveningWatchAction {
        EveningWatchAction(kind: .suggestion, trigger: .rising, date: date, glucose: 11.2, units: 0.45, scale: 0.8, state: .open)
    }

    func testADoseFromThePhoneOrFromLoopFollowAnswersTheOpenSuggestion() {
        let suggestion = openSuggestion(at: at(21))
        for source in [ManualDose.Source.phone, .remote] {
            let dose = ManualDose(date: at(21, 3), units: 0.45, source: source, delivered: true)
            XCTAssertEqual(EveningWatch.dose(answering: suggestion, in: [dose]), dose, "\(source)")
        }
    }

    func testADoseBeforeTheSuggestionOrNotTakenByThePumpDoesNotAnswerIt() {
        let suggestion = openSuggestion(at: at(21))
        let earlier = ManualDose(date: at(20, 40), units: 0.45, source: .phone, delivered: true)
        let beingSent = ManualDose(date: at(21, 3), units: 0.45, source: .phone, delivered: false)
        let byTheWatch = ManualDose(date: at(21, 3), units: 0.45, source: .eveningWatch, delivered: true)
        XCTAssertNil(EveningWatch.dose(answering: suggestion, in: [earlier, beingSent, byTheWatch]))
    }

    func testOnlyAnOpenSuggestionIsAnswered() {
        var suggestion = openSuggestion(at: at(21))
        suggestion.state = .declined
        let dose = ManualDose(date: at(21, 3), units: 0.45, source: .phone, delivered: true)
        XCTAssertNil(EveningWatch.dose(answering: suggestion, in: [dose]))
    }

    // MARK: - Window

    func testWindowRunsPastMidnightAndLateStartsAt23() {
        let settings = settings()
        XCTAssertFalse(EveningWatch.isInWindow(at(18, 59), settings: settings, calendar: calendar))
        XCTAssertTrue(EveningWatch.isInWindow(at(19, 0), settings: settings, calendar: calendar))
        XCTAssertTrue(EveningWatch.isInWindow(at(0, 59), settings: settings, calendar: calendar))
        XCTAssertFalse(EveningWatch.isInWindow(at(1, 0), settings: settings, calendar: calendar))
        XCTAssertFalse(EveningWatch.isLate(at(22, 59), settings: settings, calendar: calendar))
        XCTAssertTrue(EveningWatch.isLate(at(23, 0), settings: settings, calendar: calendar))
        XCTAssertTrue(EveningWatch.isLate(at(0, 30), settings: settings, calendar: calendar))
        XCTAssertEqual(EveningWatch.windowStart(before: at(0, 30), settings: settings, calendar: calendar), at(19, 0))
    }

    // MARK: - Around the clock

    private func aroundTheClock(_ mode: EveningWatchSettings.Mode = .automatic) -> EveningWatchSettings {
        var settings = settings(mode)
        settings.allDay = true
        return settings
    }

    func testAroundTheClockAlwaysWatchesButOnlyGivesItselfInTheEvening() {
        let settings = aroundTheClock()
        for hour in [3, 8, 13, 18, 21] {
            XCTAssertTrue(EveningWatch.isInWindow(at(hour), settings: settings, calendar: calendar), "\(hour)")
        }
        XCTAssertFalse(EveningWatch.givesItself(at(13), settings: settings, calendar: calendar))
        XCTAssertFalse(EveningWatch.givesItself(at(3), settings: settings, calendar: calendar))
        XCTAssertTrue(EveningWatch.givesItself(at(21), settings: settings, calendar: calendar))
        XCTAssertFalse(EveningWatch.givesItself(at(21), settings: aroundTheClock(.suggest), calendar: calendar))
        XCTAssertTrue(EveningWatch.givesItself(at(21), settings: self.settings(), calendar: calendar))
    }

    func testByDayItSuggestsThoughAutomaticIsOn() {
        let byDay = decide(rising11, at: at(13), settings: aroundTheClock())
        XCTAssertEqual(byDay.decision.kind, .suggested)
        XCTAssertEqual(byDay.action?.kind, .suggestion)
        XCTAssertEqual(byDay.action?.state, .open)
        // A suggestion does not need the pump.
        XCTAssertEqual(decide(rising11, at: at(13), settings: aroundTheClock(), canDose: false).decision.kind, .suggested)

        let inTheEvening = decide(rising11, at: at(21), settings: aroundTheClock())
        XCTAssertEqual(inTheEvening.decision.kind, .dosed)
        XCTAssertEqual(inTheEvening.action?.kind, .automatic)
    }

    func testWithoutAroundTheClockNothingHappensByDay() {
        let now = at(13)
        let result = EveningWatch.tick(EveningWatchState(), input: input(readings(rising11, until: now)), settings: settings(.suggest), now: now, calendar: calendar)
        XCTAssertEqual(result.effect, .none)
        XCTAssertTrue(result.state.actions.isEmpty)

        let aroundTheClock = EveningWatch.tick(EveningWatchState(), input: input(readings(rising11, until: now)), settings: aroundTheClock(.suggest), now: now, calendar: calendar)
        guard case .suggest = aroundTheClock.effect else { return XCTFail("no suggestion") }
    }

    func testAroundTheClockTheMostPerEveningIsTheMostInSixHours() {
        var state = EveningWatchState()
        state.actions = [action(at: at(7, 0), units: 0.25, state: .given), action(at: at(8, 15), units: 0.25, state: .given), action(at: at(9, 30), units: 0.25, state: .given), action(at: at(10, 45), units: 0.25, state: .given)]
        XCTAssertEqual(decide(high, at: at(12, 30), state: state, settings: aroundTheClock(.suggest)).decision.kind, .enoughTonight)
        // The one at 07:00 is more than six hours back.
        XCTAssertEqual(decide(high, at: at(13, 5), state: state, settings: aroundTheClock(.suggest)).decision.kind, .suggested)

        // The afternoon's doses count in the evening too; with a window only the evening's do.
        state.actions = [action(at: at(15, 0), units: 0.25, state: .given), action(at: at(16, 0), units: 0.25, state: .given), action(at: at(17, 0), units: 0.25, state: .given), action(at: at(18, 0), units: 0.25, state: .given)]
        XCTAssertEqual(decide(high, at: at(19, 30), state: state, settings: aroundTheClock()).decision.kind, .enoughTonight)
        XCTAssertEqual(decide(high, at: at(19, 30), state: state, settings: settings()).decision.kind, .dosed)

        var units = aroundTheClock(.suggest)
        units.maximumPerEvening = 0.5
        state.actions = [action(at: at(9, 0), units: 0.25, state: .given), action(at: at(11, 0), units: 0.25, state: .given)]
        XCTAssertEqual(decide(high, at: at(13), state: state, settings: units).decision.kind, .enoughTonight)
        XCTAssertEqual(decide(high, at: at(15, 5), state: state, settings: units).action?.units, 0.25)
    }

    func testASuggestionWaitsByDayAndLapsesWhenTheEveningGivesItself() {
        var state = EveningWatchState()
        state.actions = [action(at: at(13, 0), units: 0.25, state: .open, kind: .suggestion)]
        var now = at(13, 10)
        var result = EveningWatch.tick(state, input: input(readings(rising11, until: now)), settings: aroundTheClock(), now: now, calendar: calendar)
        XCTAssertEqual(result.effect, .none)
        XCTAssertEqual(result.state.open?.id, state.actions[0].id)

        state.actions = [action(at: at(18, 50), units: 0.25, state: .open, kind: .suggestion)]
        now = at(19, 5)
        result = EveningWatch.tick(state, input: input(readings(rising11, until: now)), settings: aroundTheClock(), now: now, calendar: calendar)
        XCTAssertEqual(result.state.actions.first?.state, .lapsed)
        // Not twice in a quarter of an hour: it waits the time between two.
        XCTAssertEqual(result.effect, .none)
    }

    func testAroundTheClockTheCardOnlyShowsWhileThereIsSomethingToShow() {
        var state = EveningWatchState()
        XCTAssertNil(EveningWatchCardContent(settings: aroundTheClock(.suggest), state: state, now: at(13), calendar: calendar))

        var given = action(at: at(11, 0), units: 0.25, state: .given, kind: .suggestion)
        given.closedAt = at(11, 5)
        state.actions = [given]
        let byDay = EveningWatchCardContent(settings: aroundTheClock(.suggest), state: state, now: at(13), calendar: calendar)
        XCTAssertEqual(byDay?.allDay, true)
        XCTAssertEqual(byDay?.tonight.count, 1)
        XCTAssertEqual(byDay?.windowEnd, at(17, 0))
        XCTAssertNil(EveningWatchCardContent(settings: aroundTheClock(.suggest), state: state, now: at(17, 1), calendar: calendar))

        // In the evening it is the evening's line, with the time automatic stops.
        let evening = EveningWatchCardContent(settings: aroundTheClock(), state: EveningWatchState(), now: at(21), calendar: calendar)
        XCTAssertEqual(evening?.allDay, false)
        XCTAssertEqual(evening?.givesItself, true)
        XCTAssertEqual(evening?.windowEnd, at(1, 0))

        state.actions = [action(at: at(13, 0), units: 0.25, state: .open, kind: .suggestion)]
        XCTAssertEqual(EveningWatchCardContent(settings: aroundTheClock(), state: state, now: at(13, 10), calendar: calendar)?.isSuggestion, true)
    }

    /// Julia, 9 December 2026: in the evening in automatic mode the banner is always there, with
    /// what has been given. Until then a dose only showed for an hour.
    func testHomeShowsTheBannerAllEveningWhileItDosesByItself() throws {
        // Before any dose: the banner says it is watching.
        let quiet = try XCTUnwrap(EveningWatchCardContent(settings: aroundTheClock(), state: EveningWatchState(), now: at(21), calendar: calendar))
        XCTAssertTrue(quiet.showsOnHome(at: at(21)))
        XCTAssertEqual(quiet.givenUnits, 0)

        // Two doses, the last one two hours ago: still there, with the sum.
        var state = EveningWatchState()
        state.actions = [
            action(at: at(20, 16), units: 0.15, state: .given, kind: .automatic),
            action(at: at(21, 0), units: 0.25, state: .given, kind: .automatic),
        ]
        let later = try XCTUnwrap(EveningWatchCardContent(settings: aroundTheClock(), state: state, now: at(23), calendar: calendar))
        XCTAssertTrue(later.showsOnHome(at: at(23)))
        XCTAssertEqual(later.givenUnits, 0.4, accuracy: 0.001)

        // Only suggesting, by day: a given dose shows for an hour, as before.
        var given = action(at: at(11, 0), units: 0.25, state: .given, kind: .suggestion)
        given.closedAt = at(11, 5)
        state.actions = [given]
        let byDay = try XCTUnwrap(EveningWatchCardContent(settings: aroundTheClock(.suggest), state: state, now: at(11, 30), calendar: calendar))
        XCTAssertTrue(byDay.showsOnHome(at: at(11, 30)))
        XCTAssertFalse(byDay.showsOnHome(at: at(12, 30)))
    }

    func testAroundTheClockTheLogStartsAtSix() {
        XCTAssertEqual(EveningWatch.logStart(before: at(13), settings: aroundTheClock(), calendar: calendar), at(6, 0))
        XCTAssertEqual(EveningWatch.logStart(before: at(3), settings: aroundTheClock(), calendar: calendar), at(6, 0))
        XCTAssertEqual(EveningWatch.logStart(before: at(0, 30), settings: settings(), calendar: calendar), at(19, 0))
    }

    // MARK: - Dose

    func testRisingJustOverTheLimitGivesASmallerDose() {
        let result = decide(rising, at: at(21, 30))
        XCTAssertEqual(result.decision.kind, .dosed)
        XCTAssertEqual(result.action?.trigger, .rising)
        // 0.5 × 0.65 under 10 = 0.325, rounded down to the pod's 0.05.
        XCTAssertEqual(result.action?.units, 0.3)
        XCTAssertEqual(result.action?.state, .delivering)
    }

    func testSuggestModeSuggestsInstead() {
        let result = decide(rising, at: at(21, 30), settings: settings(.suggest))
        XCTAssertEqual(result.decision.kind, .suggested)
        XCTAssertEqual(result.action?.kind, .suggestion)
        XCTAssertEqual(result.action?.state, .open)
    }

    func testHighAndFlatGivesTheWholeDose() {
        let result = decide(high, at: at(21, 30))
        XCTAssertEqual(result.action?.trigger, .high)
        XCTAssertEqual(result.action?.units, 0.5)
    }

    /// Julia gave her corrections by hand when glucose stayed high and came down only slowly.
    func testHighAndSlowlyFallingIsStillHigh() {
        let falling = [Double](repeating: 9, count: 16) + [13.2, 13.1, 13.0, 12.9, 12.8, 12.7, 12.6, 12.5]
        XCTAssertEqual(decide(falling, at: at(21, 30)).action?.trigger, .high)
        let faster = [Double](repeating: 9, count: 16) + [13.6, 13.5, 13.4, 13.3, 13.1, 12.9, 12.7, 12.5]
        XCTAssertEqual(decide(faster, at: at(21, 30)).decision.kind, .falling)
    }

    func testLateLimitsAreHigherAndTheDoseSmaller() {
        XCTAssertEqual(decide(rising, at: at(23, 30)).decision.kind, .belowLimit)
        let late = decide(rising11, at: at(23, 30))
        // 0.5 × 0.8 under 12 × 0.6 late = 0.24, rounded down to the pod's 0.05.
        XCTAssertEqual(late.action?.units, 0.2)
    }

    func testFlatJustOverTheRisingLimitIsNotEnough() {
        let flat = [Double](repeating: 9.4, count: 24)
        XCTAssertEqual(decide(flat, at: at(21, 30)).decision.kind, .notRising)
    }

    func testLearnedDoseIsUsedAndCapped() {
        var state = EveningWatchState()
        state.learnedUnits = 0.8
        XCTAssertEqual(decide(high, at: at(21, 30), state: state).action?.units, 0.8)

        var settings = settings()
        settings.maximumPerEvening = 1.0
        state.actions = [action(at: at(20, 40), units: 0.7, state: .given)]
        XCTAssertEqual(decide(high, at: at(22, 30), state: state, settings: settings).action?.units, 0.3)
    }

    // MARK: - What stops it

    func testNothingAfterARecentLow() {
        var values = rising
        values[13] = 5.8
        XCTAssertEqual(decide(values, at: at(21, 30)).decision.kind, .recentLow)
        // More than an hour ago no longer counts.
        values[13] = 7
        values[10] = 5.8
        XCTAssertEqual(decide(values, at: at(21, 30)).decision.kind, .dosed)
    }

    func testNothingAfterOrBeforeAMeal() {
        XCTAssertEqual(decide(rising, at: at(21, 30), carbs: [.init(date: at(20, 30), grams: 20)]).decision.kind, .recentCarbs)
        XCTAssertEqual(decide(rising, at: at(21, 30), carbs: [.init(date: at(22, 15), grams: 10)]).decision.kind, .recentCarbs)
        // The evening milk waits only 30 minutes, but a meal before it still counts.
        XCTAssertEqual(decide(rising, at: at(21, 30), carbs: [.init(date: at(21, 5), grams: 14)]).decision.kind, .recentCarbs)
        XCTAssertEqual(decide(rising, at: at(21, 30), carbs: [.init(date: at(21, 0), grams: 14)]).decision.kind, .dosed)
        let meal = decide(rising, at: at(21, 30), carbs: [.init(date: at(20, 15), grams: 25), .init(date: at(20, 40), grams: 7)]).decision
        XCTAssertEqual(meal.kind, .recentCarbs)
        XCTAssertEqual(meal.until, at(21, 45))
        XCTAssertEqual(decide(rising, at: at(21, 30), carbs: [.init(date: at(21, 0), grams: 2)]).decision.kind, .dosed)
    }

    func testNothingRightAfterADoseByHand() {
        XCTAssertEqual(decide(rising, at: at(21, 30), boluses: [.init(date: at(21, 5), units: 0.35)]).decision.kind, .recentBolus)
        XCTAssertEqual(decide(rising, at: at(21, 30), boluses: [.init(date: at(21, 0), units: 0.35)]).decision.kind, .dosed)
    }

    /// 8 November: milk with its bolus at 19:36, glucose from 6.9 to 12.5 by 20:23, when Julia gave
    /// 0.5 U by hand. A fast rise from 10 waits only 20 minutes after the milk and its bolus.
    func testAFastRiseAfterTheMilkWaitsOnly20Minutes() {
        let fast = [Double](repeating: 6.8, count: 18) + [7.2, 7.8, 8.6, 9.3, 9.9, 10.4]
        let now = at(20, 10)
        let milk: [EveningWatch.Carbs] = [.init(date: at(19, 45), grams: 7)]
        let bolus: [EveningWatch.Dose] = [.init(date: at(19, 45), units: 0.35)]
        let result = decide(fast, at: now, boluses: bolus, carbs: milk)
        XCTAssertEqual(result.decision.kind, .dosed)
        XCTAssertEqual(result.action?.trigger, .rising)
        XCTAssertEqual(result.action?.units, 0.4)
        XCTAssertEqual(decide(fast, at: now, carbs: [.init(date: at(19, 55), grams: 7)]).decision.kind, .recentCarbs)
        XCTAssertEqual(decide(fast, at: now, boluses: [.init(date: at(19, 55), units: 0.35)]).decision.kind, .recentBolus)
        // A meal still waits 90 minutes.
        XCTAssertEqual(decide(fast, at: now, carbs: [.init(date: at(19, 45), grams: 30)]).decision.kind, .recentCarbs)
        // Under 10 a rise this fast is only rising, and waits the usual 30 minutes.
        let under10 = Array(fast.dropLast(2)) + [9.5, 9.9]
        XCTAssertEqual(decide(under10, at: now, carbs: milk).decision.kind, .recentCarbs)
    }

    func testInsulinOnBoardForecastOverrideAndPump() {
        XCTAssertEqual(decide(rising, at: at(21, 30), iob: 1.6).decision.kind, .highIOB)
        XCTAssertEqual(decide(rising, at: at(21, 30), iob: 1.5).decision.kind, .dosed)
        XCTAssertEqual(decide(rising, at: at(21, 30), iob: nil).decision.kind, .noInsulinOnBoard)
        XCTAssertEqual(decide(rising, at: at(21, 30), forecast: 3.8).decision.kind, .forecastLow)
        XCTAssertEqual(decide(rising, at: at(21, 30), reducedInsulin: true).decision.kind, .reducedInsulin)
        XCTAssertEqual(decide(rising, at: at(21, 30), canDose: false).decision.kind, .cannotDose)
        XCTAssertEqual(decide(rising, at: at(21, 30), settings: settings(.suggest), canDose: false).decision.kind, .suggested)
    }

    /// Insulin needs set to 130 % raise the dose as much, within the limits, and the raise is kept
    /// in the scale so the learned dose does not take it for its own.
    func testRaisedInsulinNeedsRaiseTheDose() throws {
        let usual = try XCTUnwrap(decide(rising11, at: at(21, 30)).action)
        let raised = try XCTUnwrap(decide(rising11, at: at(21, 30), insulinNeeds: 1.3).action)
        XCTAssertEqual(usual.units, 0.4, accuracy: 1e-9)
        XCTAssertEqual(raised.units, 0.5, accuracy: 1e-9)
        XCTAssertEqual(raised.scale, usual.scale * 1.3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(decide(high, at: at(21, 30), insulinNeeds: 2).action).units, EveningWatch.Rule.maximumUnits, accuracy: 1e-9)
    }

    func testSensorJumpAndMissingReadings() {
        var jump = rising
        jump[jump.count - 1] = 11
        XCTAssertEqual(decide(jump, at: at(21, 30)).decision.kind, .jump)
        let now = at(21, 30)
        let gap = readings(rising, until: now).filter { $0.date != now.addingTimeInterval(-15 * 60) }
        XCTAssertEqual(EveningWatch.decide(EveningWatchState(), input: input(gap), settings: settings(), now: now, calendar: calendar).decision.kind, .missingReadings)
    }

    func testWaitsBetweenAndStopsForTheNight() {
        var state = EveningWatchState()
        state.actions = [action(at: at(21, 0), units: 0.25, state: .given)]
        XCTAssertEqual(decide(rising, at: at(21, 30), state: state).decision.kind, .recentAction)
        XCTAssertEqual(decide(rising, at: at(21, 45), state: state).decision.kind, .dosed)

        state.actions = [action(at: at(20, 35), units: 0.25, state: .given), action(at: at(21, 50), units: 0.25, state: .given), action(at: at(23, 5), units: 0.25, state: .declined), action(at: at(23, 40), units: 0.2, state: .given)]
        XCTAssertEqual(decide(high, at: at(0, 30), state: state).decision.kind, .enoughTonight)
    }

    // MARK: - Ticks

    func testSuggestionStaysUntilAnsweredAndLapsesWhenGlucoseComesDown() {
        var state = EveningWatchState()
        let settings = settings(.suggest)
        var now = at(21, 30)
        var glucose = readings(rising, until: now)
        var result = EveningWatch.tick(state, input: input(glucose), settings: settings, now: now, calendar: calendar)
        guard case .suggest(let suggestion) = result.effect else { return XCTFail("no suggestion") }
        state = result.state

        // An hour on, still waiting: it does not lapse by time.
        for _ in 0 ..< 12 {
            now = now.addingTimeInterval(300)
            glucose.append(.init(date: now, mmol: 9.4))
            result = EveningWatch.tick(state, input: input(glucose), settings: settings, now: now, calendar: calendar)
            state = result.state
            XCTAssertEqual(result.effect, .none)
        }
        XCTAssertEqual(state.open?.id, suggestion.id)

        for mmol in [8.6, 8.2, 7.9] {
            now = now.addingTimeInterval(300)
            glucose.append(.init(date: now, mmol: mmol))
            state = EveningWatch.tick(state, input: input(glucose), settings: settings, now: now, calendar: calendar).state
        }
        XCTAssertNil(state.open)
        XCTAssertEqual(state.actions.last?.state, .lapsed)
    }

    /// The bug from 2 November: what was given in the evening stayed on the home screen in the
    /// morning, as nothing changed in the state when the window closed.
    @MainActor
    func testTheCardGoesWhenTheWindowClosesThoughNothingChanged() {
        let defaults = UserDefaults(suiteName: "EveningWatchCardTests")!
        defaults.removePersistentDomain(forName: "EveningWatchCardTests")
        defer { defaults.removePersistentDomain(forName: "EveningWatchCardTests") }
        let local = Calendar.current
        let evening = local.date(bySettingHour: 22, minute: 0, second: 0, of: Date())!
        let morning = local.date(byAdding: .hour, value: 9, to: evening)!

        var state = EveningWatchState()
        var given = action(at: evening, units: 0.25, state: .given, kind: .suggestion)
        given.closedAt = evening
        state.actions = [given]
        defaults.eveningWatchSettings = settings(.suggest)
        defaults.eveningWatchState = state
        XCTAssertNotNil(EveningWatchCardContent(settings: settings(.suggest), state: state, now: evening, calendar: local))
        XCTAssertNil(EveningWatchCardContent(settings: settings(.suggest), state: state, now: morning, calendar: local))

        let manager = EveningWatchManager(defaults: defaults)
        var changes = 0
        let observer = manager.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        manager.refreshCard(now: evening)
        changes = 0
        manager.refreshCard(now: evening.addingTimeInterval(600))
        XCTAssertEqual(changes, 0, "nothing new to show")
        manager.refreshCard(now: morning)
        XCTAssertEqual(changes, 1, "the home screen is told the card is gone")
    }

    func testABolusAfterTheSuggestionGivesIt() {
        var state = EveningWatchState()
        state.actions = [action(at: at(21, 30), units: 0.25, state: .open, kind: .suggestion)]
        let now = at(21, 40)
        let result = EveningWatch.tick(state, input: input(readings(rising + [9.4, 9.5], until: now), boluses: [.init(date: at(21, 36), units: 0.3)]), settings: settings(.suggest), now: now, calendar: calendar)
        XCTAssertEqual(result.state.actions.first?.state, .given)
        XCTAssertEqual(result.state.actions.first?.givenUnits, 0.3)
    }

    func testALowAfterAnAutomaticDoseStopsAutomaticOnce() {
        var state = EveningWatchState()
        var given = action(at: at(22, 0), units: 0.25, state: .given)
        given.closedAt = at(22, 0)
        state.actions = [given]
        let now = at(0, 30)
        var glucose = readings([Double](repeating: 6, count: 30), until: now)
        glucose[glucose.count - 3].mmol = 3.8
        let result = EveningWatch.tick(state, input: input(glucose), settings: settings(), now: now, calendar: calendar)
        XCTAssertEqual(result.effect, .stop)
        XCTAssertEqual(result.state.stop?.lowest, 3.8)
        XCTAssertEqual(result.state.stop?.actionID, given.id)

        // Turned on again: the same low does not stop it again.
        let again = EveningWatch.tick(result.state, input: input(glucose), settings: settings(), now: now.addingTimeInterval(300), calendar: calendar)
        XCTAssertNotEqual(again.effect, .stop)
    }

    func testLearnsFromWhatFollowed() {
        XCTAssertEqual(EveningWatch.learnedUnits(before: 0.5, given: 0.25, scale: 0.5, lowest: 4.5, after2h: 6), 0.4, accuracy: 1e-9)
        XCTAssertEqual(EveningWatch.learnedUnits(before: 0.5, given: 0.25, scale: 0.5, lowest: 3.5, after2h: 5), 0.3, accuracy: 1e-9)
        XCTAssertEqual(EveningWatch.learnedUnits(before: 0.5, given: 0.5, scale: 1, lowest: 8, after2h: 13), 0.55, accuracy: 1e-9)
        XCTAssertEqual(EveningWatch.learnedUnits(before: 0.5, given: 0.5, scale: 1, lowest: 7, after2h: 9), 0.5, accuracy: 1e-9)
        XCTAssertEqual(EveningWatch.learnedUnits(before: 0.78, given: 0.5, scale: 1, lowest: 8, after2h: 13), 0.8, accuracy: 1e-9)
    }

    func testSettingsFromAnOlderBuildAndOutOfRange() throws {
        let decoded = try JSONDecoder().decode(EveningWatchSettings.self, from: Data(#"{"mode":"suggest","risingFrom":2}"#.utf8))
        XCTAssertEqual(decoded.mode, .suggest)
        XCTAssertEqual(decoded.highFrom, 11)
        XCTAssertEqual(decoded.clamped.risingFrom, 8)
        XCTAssertFalse(decoded.allDay, "a build before around the clock keeps its evening window")
        let stored = try JSONDecoder().decode(EveningWatchSettings.self, from: JSONEncoder().encode(aroundTheClock(.suggest)))
        XCTAssertTrue(stored.allDay)
    }

    // MARK: - 30 October

    /// The evening Julia gave 0.5 U at 20:08, 0.35 U at 22:25 and 0.35 U at 00:02 by hand. With
    /// those left out, automatic mode gives its first dose around 20:00 and keeps within its limits.
    func testReplayOf30October() {
        let start = at(18, 0)
        func date(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes) * 60) }
        let corrections = [129, 266, 363]
        let byHand = Oct30.manualBoluses.filter { !corrections.contains($0.0) }.map { EveningWatch.Dose(date: date($0.0), units: $0.1) }
        let carbs = Oct30.carbs.map { EveningWatch.Carbs(date: date($0.0), grams: $0.1) }

        var state = EveningWatchState()
        var given: [EveningWatch.Dose] = []
        for minute in stride(from: 0, through: 8 * 60, by: 5) {
            let now = date(minute)
            let glucose = Oct30.glucose.filter { $0.0 <= minute }.map { EveningWatch.Reading(date: date($0.0), mmol: $0.1) }
            let loop = Oct30.loop.last { $0.0 <= minute }
            let input = EveningWatch.Input(
                glucose: glucose,
                manualBoluses: (byHand + given).filter { $0.date <= now }.sorted { $0.date < $1.date },
                carbs: carbs,
                iob: loop?.1,
                lowestForecast: loop?.2,
                maximumBolus: 2,
                canDose: true,
                reducedInsulin: false
            )
            let result = EveningWatch.tick(state, input: input, settings: settings(), now: now, calendar: calendar)
            state = result.state
            if case .dose(let action) = result.effect, let index = state.actions.firstIndex(where: { $0.id == action.id }) {
                state.actions[index].state = .given
                state.actions[index].givenUnits = action.units
                state.actions[index].closedAt = now
                given.append(.init(date: now, units: action.units))
            }
        }

        let doses = state.actions.filter { $0.state == .given }
        print("30 October:", doses.map { "\(EveningWatchText.time($0.date)) \($0.glucose) \($0.trigger.rawValue) \($0.units) U" })
        XCTAssertFalse(doses.isEmpty)
        XCTAssertTrue(doses.allSatisfy { EveningWatch.isInWindow($0.date, settings: settings(), calendar: calendar) })
        XCTAssertTrue(doses.allSatisfy { $0.units <= 0.5 })
        XCTAssertLessThanOrEqual(doses.reduce(0) { $0 + $1.units }, settings().maximumPerEvening + 1e-9)
        let first = doses[0].date
        // Before Julia's own first correction at 20:08: the milk at 19:08 waits only 45 minutes.
        XCTAssertGreaterThanOrEqual(first, at(19, 50))
        XCTAssertLessThan(first, at(20, 8))
        XCTAssertNil(state.stop)
    }

    /// What LoopFollow sends to change the watch: only the keys that change, clamped as from the
    /// settings screen, and what can't be read is skipped.
    func testSettingsChangedFromLoopFollow() {
        var settings = EveningWatchSettings()
        settings.mode = .suggest
        let change = settings.applying("mode:automatic, allDay:on,followsAI:off,start:1080,end:120,lateFrom:1350,risingFrom:9.5,highFrom:12,startUnits:0.35,maximumIOB:1.2,maximumPerEvening:1,dosesPerEvening:3,minutesBetween:60")
        XCTAssertFalse(change.resetLearned)
        XCTAssertEqual(change.settings.mode, .automatic)
        XCTAssertTrue(change.settings.allDay)
        XCTAssertFalse(change.settings.followsAI)
        XCTAssertEqual(change.settings.start, 1080)
        XCTAssertEqual(change.settings.end, 120)
        XCTAssertEqual(change.settings.lateFrom, 1350)
        XCTAssertEqual(change.settings.risingFrom, 9.5)
        XCTAssertEqual(change.settings.highFrom, 12)
        XCTAssertEqual(change.settings.startUnits, 0.35)
        XCTAssertEqual(change.settings.maximumIOB, 1.2)
        XCTAssertEqual(change.settings.maximumPerEvening, 1)
        XCTAssertEqual(change.settings.dosesPerEvening, 3)
        XCTAssertEqual(change.settings.minutesBetween, 60)

        // Out of range is clamped; nonsense, an unknown key and a number that is none change nothing.
        let wild = settings.applying("startUnits:5,maximumIOB:nan,highFrom:abc,minutesBetween:5,mode:turbo,volume:11,resetLearned:on")
        XCTAssertTrue(wild.resetLearned)
        XCTAssertEqual(wild.settings.startUnits, EveningWatchSettings.startUnitsRange.upperBound)
        XCTAssertEqual(wild.settings.maximumIOB, settings.maximumIOB)
        XCTAssertEqual(wild.settings.highFrom, settings.highFrom)
        XCTAssertEqual(wild.settings.minutesBetween, EveningWatchSettings.minutesBetweenRange.lowerBound)
        XCTAssertEqual(wild.settings.mode, .suggest)
        XCTAssertEqual(settings.applying("").settings, settings.clamped)
    }

    // MARK: - Helpers

    private func action(at date: Date, units: Double, state: EveningWatchAction.State, kind: EveningWatchAction.Kind = .automatic) -> EveningWatchAction {
        var action = EveningWatchAction(kind: kind, trigger: .rising, date: date, glucose: 10, units: units, scale: 0.7, state: state)
        if state == .given {
            action.givenUnits = units
            action.closedAt = date
        }
        return action
    }

    // MARK: - Explanation

    func testTheSuggestionSaysWhyAndWhyItIsSafe() throws {
        let action = try XCTUnwrap(decide(rising11, at: at(21, 30), carbs: [.init(date: at(18, 40), grams: 20)]).action)
        XCTAssertEqual(action.lowestForecast, 6.5)
        XCTAssertEqual(action.lowestLastHour, 9)
        XCTAssertEqual(action.lastFoodOrBolus, at(18, 40))
        let lines = EveningWatchText.reason(action).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, "why, then why safe")
        XCTAssertTrue(lines[0].contains(EveningWatchText.time(at(18, 40))))
        XCTAssertTrue(lines[1].contains(EveningWatchText.glucose(6.5)))
        XCTAssertTrue(lines[1].contains(EveningWatchText.units(0.3)))
    }

    func testAnOlderActionStillHasAnExplanation() {
        let old = EveningWatchAction(kind: .suggestion, trigger: .high, date: at(21), glucose: 12.4, change15: 0, change30: 0, iob: 0.4, units: 0.5, scale: 1, state: .open)
        XCTAssertFalse(EveningWatchText.reason(old).isEmpty)
    }

    // MARK: - Following the AI (6 December 2026)

    private func decideWithAI(_ values: [Double], at now: Date, units: Double, age: TimeInterval = 300, settings: EveningWatchSettings? = nil, state: EveningWatchState = EveningWatchState(), carbs: [EveningWatch.Carbs] = [], iob: Double? = 0.3) -> (decision: EveningWatchDecision, action: EveningWatchAction?) {
        var input = input(readings(values, until: now), carbs: carbs, iob: iob)
        input.ai = EveningWatch.AIAdvice(id: "ai1", date: now.addingTimeInterval(-age), units: units, reason: "Gi 0,4 E korreksjon nå")
        return EveningWatch.decide(state, input: input, settings: settings ?? self.settings(.suggest), now: now, calendar: calendar)
    }

    /// 10.5–11 for an hour and flat: under its high limit of 11 for half an hour, so its own rules wait.
    private let flatHigh: [Double] = [10.6, 10.7, 10.6, 10.8, 10.7, 10.6, 10.7, 10.8, 10.7, 10.6, 10.7, 10.8, 10.7, 10.6, 10.7, 10.6, 10.7, 10.8, 10.7, 10.6, 10.7, 10.8, 10.7, 10.7]

    func testTheAIsCorrectionIsWhatItSuggests() throws {
        XCTAssertNil(decide(flatHigh, at: at(20, 30), settings: settings(.suggest)).action)
        let result = decideWithAI(flatHigh, at: at(20, 30), units: 0.4)
        let action = try XCTUnwrap(result.action)
        XCTAssertEqual(action.units, 0.4, accuracy: 0.001)
        XCTAssertEqual(action.basis, "ai")
        XCTAssertEqual(action.kind, .suggestion)
        XCTAssertTrue(action.id.hasPrefix("ai1-"))
    }

    func testInAutomaticTheAIsCorrectionIsGivenWithinItsLimits() throws {
        let action = try XCTUnwrap(decideWithAI(flatHigh, at: at(20, 30), units: 2, settings: settings(.automatic)).action)
        XCTAssertEqual(action.kind, .automatic)
        XCTAssertEqual(action.givenFrom, "watch")
        XCTAssertLessThanOrEqual(action.units, EveningWatch.Rule.maximumUnits)
        // Its cap on insulin on board still holds.
        XCTAssertEqual(decideWithAI(flatHigh, at: at(20, 30), units: 0.4, iob: 2).decision.kind, .highIOB)
    }

    func testTheAISayingWaitMeansNothingEvenWhenItsRulesWouldSuggest() {
        XCTAssertNotNil(decide(high, at: at(20, 30), settings: settings(.suggest)).action)
        XCTAssertEqual(decideWithAI(high, at: at(20, 30), units: 0).decision.kind, .aiSaysWait)
    }

    func testAnOldAssessmentOrFollowingOffUsesItsOwnRules() {
        XCTAssertNil(decideWithAI(flatHigh, at: at(20, 30), units: 0.4, age: 45 * 60).action)
        var off = settings(.suggest)
        off.followsAI = false
        XCTAssertNil(decideWithAI(flatHigh, at: at(20, 30), units: 0.4, settings: off).action)
    }

    func testOneAssessmentGivesOneActionAndNeverUnderItsFloor() throws {
        let first = try XCTUnwrap(decideWithAI(flatHigh, at: at(20, 30), units: 0.4).action)
        var state = EveningWatchState()
        var given = first
        given.state = .declined
        state.actions = [given]
        XCTAssertNil(decideWithAI(flatHigh, at: at(21, 30), units: 0.4, state: state).action)
        let low = [Double](repeating: 8.0, count: 24)
        XCTAssertEqual(decideWithAI(low, at: at(20, 30), units: 0.4).decision.kind, .belowLimit)
    }

    func testAMealHoldsTheAIsCorrectionBackOnlyHalfAnHour() {
        let meal = [EveningWatch.Carbs(date: at(20, 10), grams: 30)]
        XCTAssertEqual(decideWithAI(flatHigh, at: at(20, 30), units: 0.4, carbs: meal).decision.kind, .recentCarbs)
        XCTAssertNotNil(decideWithAI(flatHigh, at: at(20, 45), units: 0.4, carbs: meal).action)
    }


    // MARK: - One voice with the AI (10 December 2026)

    /// One look at `time`, where the AI can be asked.
    private func look(_ values: [Double], at time: Date, state: EveningWatchState = EveningWatchState(), advice: EveningWatch.AIAdvice? = nil, failedAt: Date? = nil, canAnswer: Bool = true, settings: EveningWatchSettings? = nil) -> (state: EveningWatchState, effect: EveningWatch.Effect) {
        var input = input(readings(values, until: time))
        input.ai = advice
        input.aiCanAnswer = canAnswer
        input.aiFailedAt = failedAt
        return EveningWatch.tick(state, input: input, settings: settings ?? self.settings(.suggest), now: time, calendar: calendar)
    }

    private func suggestion(_ effect: EveningWatch.Effect) -> EveningWatchAction? {
        if case let .suggest(action) = effect { return action }
        return nil
    }

    /// The insight said "don't correct now" while the watch, whose assessment had grown too old,
    /// suggested a correction by its own rules. It asks the AI first now.
    func testWithoutAFreshAssessmentItAsksTheAIBeforeItSuggests() throws {
        let first = look(high, at: at(20, 30))
        XCTAssertEqual(first.effect, .askAI)
        XCTAssertEqual(first.state.aiAskedAt, at(20, 30))
        XCTAssertEqual(first.state.decisions.last?.kind, .askingAI)
        XCTAssertNil(first.state.open)

        // Still waiting at the next reading: it asks once, not every time.
        let second = look(high, at: at(20, 35), state: first.state)
        XCTAssertEqual(second.effect, .none)
        XCTAssertNil(second.state.open)

        // No answer within its patience: its own rules, and it says the AI was silent.
        let third = look(high, at: at(20, 40), state: second.state)
        let action = try XCTUnwrap(suggestion(third.effect))
        XCTAssertEqual(action.aiSilent, true)
        XCTAssertNil(action.basis)
        XCTAssertNil(third.state.aiAskedAt)
        XCTAssertEqual(EveningWatchText.basis(action), NSLocalizedString("The AI did not answer: the high watch's own limits", comment: ""))
    }

    func testAnAskThatFailsGoesStraightToItsOwnRules() throws {
        let asked = look(high, at: at(20, 30))
        let action = try XCTUnwrap(suggestion(look(high, at: at(20, 31), state: asked.state, failedAt: at(20, 30).addingTimeInterval(40)).effect))
        XCTAssertEqual(action.aiSilent, true)
        // A failure from before it asked is not an answer to this ask.
        XCTAssertEqual(look(high, at: at(20, 31), state: asked.state, failedAt: at(20, 10)).effect, .none)
    }

    func testTheAnswerToItsAskDecides() throws {
        let asked = look(high, at: at(20, 30))
        let wait = EveningWatch.AIAdvice(id: "ai2", date: at(20, 31), units: 0, reason: "Ikke korriger nå")
        let waited = look(high, at: at(20, 32), state: asked.state, advice: wait)
        XCTAssertEqual(waited.effect, .none)
        XCTAssertEqual(waited.state.decisions.last?.kind, .aiSaysWait)
        XCTAssertNil(waited.state.aiAskedAt)

        let give = EveningWatch.AIAdvice(id: "ai3", date: at(20, 31), units: 0.4, reason: "Gi 0,4 E")
        let action = try XCTUnwrap(suggestion(look(high, at: at(20, 32), state: asked.state, advice: give).effect))
        XCTAssertEqual(action.basis, "ai")
        XCTAssertEqual(action.units, 0.4, accuracy: 0.001)
        XCTAssertNil(action.aiSilent)
    }

    func testWhenTheAICannotBeAskedOrIsNotFollowedItDoesNotWait() {
        XCTAssertNotNil(suggestion(look(high, at: at(20, 30), canAnswer: false).effect))
        var off = settings(.suggest)
        off.followsAI = false
        let action = suggestion(look(high, at: at(20, 30), settings: off).effect)
        XCTAssertNotNil(action)
        XCTAssertNil(action?.aiSilent)
    }

    func testItAsksOnlyWhenItWouldCorrect() {
        // Under its limits, or held back by insulin on board: no ask, so no assessment is spent.
        let calm = look([Double](repeating: 7.5, count: 24), at: at(20, 30))
        XCTAssertEqual(calm.effect, .none)
        XCTAssertNil(calm.state.aiAskedAt)
    }

    func testAnAssessmentMadeSinceTakesThePlaceOfItsOwnSuggestion() throws {
        // Its own suggestion, made while the AI was silent.
        let own = look(high, at: at(20, 30), canAnswer: false)
        XCTAssertNotNil(own.state.open)

        // The AI now says wait: the suggestion goes, and nothing new comes.
        let wait = EveningWatch.AIAdvice(id: "ai2", date: at(20, 34), units: 0, reason: "Ikke korriger nå")
        let waited = look(high, at: at(20, 35), state: own.state, advice: wait)
        XCTAssertNil(waited.state.open)
        XCTAssertEqual(waited.state.actions.first?.state, .lapsed)
        XCTAssertEqual(waited.state.actions.first?.replacedByAI, true)
        XCTAssertEqual(waited.state.decisions.last?.kind, .aiSaysWait)

        // The AI says correct: its suggestion comes in place of the watch's, without the wait
        // between two actions.
        let give = EveningWatch.AIAdvice(id: "ai3", date: at(20, 34), units: 0.4, reason: "Gi 0,4 E")
        let given = look(high, at: at(20, 35), state: own.state, advice: give)
        let action = try XCTUnwrap(suggestion(given.effect))
        XCTAssertEqual(action.basis, "ai")
        XCTAssertEqual(given.state.actions.filter { $0.state == .open }.count, 1)
    }

    func testASuggestionFromAnEarlierAssessmentGoesWhenTheAINowSaysWait() throws {
        let first = EveningWatch.AIAdvice(id: "ai1", date: at(20, 29), units: 0.4, reason: "Gi 0,4 E")
        let opened = look(high, at: at(20, 30), advice: first)
        XCTAssertNotNil(opened.state.open)
        // Its own assessment, seen again, leaves it open.
        XCTAssertNotNil(look(high, at: at(20, 35), state: opened.state, advice: first).state.open)
        // A newer one that still says correct leaves it too.
        let again = EveningWatch.AIAdvice(id: "ai2", date: at(20, 50), units: 0.5, reason: "Gi 0,5 E")
        XCTAssertNotNil(look(high, at: at(20, 55), state: opened.state, advice: again).state.open)
        // A newer one that says wait takes it away.
        let wait = EveningWatch.AIAdvice(id: "ai3", date: at(20, 50), units: 0, reason: "Ikke korriger nå")
        XCTAssertNil(look(high, at: at(20, 55), state: opened.state, advice: wait).state.open)
    }

    func testTheScreenAndTheWatchFollowAnAssessmentEquallyLong() {
        XCTAssertEqual(EveningWatch.Rule.aiFresh, InsightBoard.AIAssessment.freshFor)
        XCTAssertEqual(EveningWatch.Rule.aiPatience, InsightBoard.HighWatch.aiPatience)
    }
}

private enum Oct30 {
    // 30 October 2026 from 18:00 (Europe/Oslo): minutes after 18:00 and mmol/L, from Nightscout.
    static let glucose: [(Int, Double)] = [(4, 7.3), (9, 7.2), (14, 7.8), (19, 8.7), (24, 9.5), (29, 10.5), (34, 11.4), (39, 11.8), (44, 11.8), (49, 11.6), (54, 11.0), (59, 10.4), (64, 9.4), (69, 8.1), (74, 7.2), (79, 6.7), (84, 6.7), (89, 7.3), (94, 7.9), (99, 8.4), (104, 8.8), (109, 8.8), (114, 8.7), (119, 9.3), (124, 10.2), (129, 10.8), (134, 10.9), (139, 10.6), (144, 10.0), (149, 9.4), (154, 8.9), (159, 8.5), (164, 8.3), (169, 8.0), (174, 7.7), (179, 7.4), (184, 7.5), (189, 7.6), (194, 7.5), (199, 7.5), (204, 7.8), (209, 7.9), (214, 8.1), (219, 8.1), (224, 8.1), (229, 8.1), (234, 8.0), (239, 8.0), (244, 8.1), (249, 8.2), (254, 8.5), (259, 8.9), (264, 9.1), (269, 9.3), (274, 9.4), (279, 9.5), (284, 9.5), (289, 9.1), (294, 8.8), (299, 8.5), (304, 8.4), (309, 8.6), (314, 8.7), (319, 8.8), (324, 8.8), (329, 8.9), (334, 8.9), (339, 9.0), (344, 9.2), (349, 9.4), (354, 9.6), (359, 9.8), (364, 10.0), (369, 10.0), (374, 10.0), (379, 10.1), (384, 10.2), (389, 10.3), (394, 10.2), (399, 10.3), (404, 10.2), (409, 10.0), (414, 10.0), (419, 9.9), (424, 9.8), (429, 9.7), (434, 9.6), (439, 9.6), (444, 9.6), (449, 9.7), (454, 9.8), (459, 10.0), (464, 10.0), (469, 9.9), (474, 9.5), (479, 9.4), (484, 9.5), (489, 9.8), (494, 10.0), (499, 10.0), (504, 10.0), (509, 10.0), (514, 9.9), (519, 9.9), (524, 9.9), (529, 9.9), (534, 10.1), (539, 10.2), (544, 10.0), (549, 9.7), (554, 9.5), (559, 9.3), (564, 9.3), (569, 9.3), (574, 9.4), (579, 9.5), (584, 9.5), (589, 9.3), (594, 9.3), (599, 9.2)]
    /// Boluses by hand (minutes, units): the dinner bolus and Julia's corrections at 20:08, 22:25 and 00:02.
    static let manualBoluses: [(Int, Double)] = [(363, 0.35), (266, 0.35), (129, 0.5), (32, 0.24999999999999997), (21, 1.0)]
    static let carbs: [(Int, Double)] = [(68, 7.0), (19, 22.0)]
    /// Loop's insulin on board and lowest forecast (minutes, units, mmol/L).
    static let loop: [(Int, Double, Double)] = [(5, 0.5, 7.2), (9, 0.5, 7.0), (14, 0.47, 7.7), (19, 0.46, 7.8), (21, 0.46, 4.2), (24, 1.43, 4.8), (29, 1.43, 5.5), (32, 1.4, 4.3), (34, 1.62, 5.7), (39, 1.62, 5.4), (44, 1.59, 4.8), (49, 1.55, 4.6), (54, 1.5, 4.3), (59, 1.43, 3.7), (64, 1.37, 2.8), (68, 1.3, 4.1), (68, 1.3, 4.2), (69, 1.3, 2.5), (74, 1.25, 2.4), (79, 1.17, 3.2), (84, 1.12, 4.5), (89, 1.15, 6.0), (94, 1.24, 6.8), (99, 1.29, 7.0), (104, 1.33, 6.6), (109, 1.33, 6.3), (114, 1.28, 6.0), (119, 1.22, 6.6), (124, 1.22, 7.9), (129, 1.59, 4.9), (134, 1.59, 4.1), (140, 1.51, 3.1), (144, 1.44, 2.5), (149, 1.4, 2.7), (154, 1.28, 2.7), (159, 1.19, 2.9), (164, 1.11, 3.2), (169, 1.07, 3.8), (174, 0.94, 3.7), (180, 0.86, 3.8), (184, 0.78, 4.2), (189, 0.75, 5.1), (194, 0.63, 5.0), (199, 0.56, 4.9), (204, 0.49, 5.2), (209, 0.47, 5.7), (214, 0.39, 5.8), (219, 0.34, 5.6), (224, 0.29, 5.4), (229, 0.23, 5.9), (234, 0.18, 5.5), (239, 0.15, 5.5), (244, 0.13, 6.3), (249, 0.14, 6.7), (254, 0.17, 7.4), (259, 0.26, 7.7), (264, 0.29, 7.8), (269, 0.57, 6.2), (274, 0.61, 6.5), (279, 0.58, 6.2), (284, 0.56, 6.2), (289, 0.53, 6.1), (294, 0.45, 5.4), (299, 0.41, 5.2), (304, 0.36, 5.5), (309, 0.37, 6.0), (314, 0.34, 6.4), (319, 0.32, 6.7), (324, 0.33, 6.8), (329, 0.33, 7.2), (335, 0.35, 7.1), (339, 0.38, 7.1), (344, 0.41, 6.9), (349, 0.45, 7.0), (354, 0.48, 7.1), (359, 0.52, 7.2), (364, 0.81, 5.1), (369, 0.81, 5.1), (374, 0.78, 5.1), (379, 0.75, 5.3), (385, 0.74, 6.2), (390, 0.7, 6.1), (394, 0.66, 6.0), (400, 0.59, 6.3), (404, 0.59, 6.4), (409, 0.56, 6.4), (414, 0.54, 6.7), (419, 0.51, 6.7), (424, 0.48, 6.5), (429, 0.45, 6.6), (434, 0.42, 6.8), (439, 0.4, 7.1), (445, 0.4, 7.0), (449, 0.43, 6.9), (454, 0.45, 7.1), (459, 0.48, 7.3), (464, 0.51, 7.0), (469, 0.51, 6.6), (474, 0.49, 6.1), (479, 0.46, 6.0), (485, 0.44, 6.6), (489, 0.45, 7.1), (495, 0.47, 7.4), (499, 0.47, 7.2), (504, 0.45, 7.2), (510, 0.46, 7.2), (514, 0.46, 7.1), (519, 0.44, 7.2), (524, 0.45, 6.9), (530, 0.45, 7.1), (534, 0.46, 7.3), (539, 0.49, 7.1), (544, 0.49, 6.7), (549, 0.47, 6.2), (554, 0.45, 6.0), (559, 0.43, 5.8), (564, 0.41, 6.2), (569, 0.39, 6.7), (574, 0.37, 6.9), (579, 0.38, 7.0), (584, 0.41, 6.8), (589, 0.41, 6.6), (594, 0.39, 6.7), (599, 0.37, 6.9)]
}
