//
//  InsightAnalysisTests.swift
//  LoopTests
//
//  The rebuilt insight (28 November 2026): kindergarten days, meals followed to the next meal,
//  bolus timing, settings suggestions from the patterns, and now against the times most like it.
//

import XCTest
import LoopKit
@testable import Loop

final class InsightAnalysisTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }()

    /// Monday 9 November 2026 plus `day` days, at `hour`:`minute` in Oslo.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: hour, minute: minute))!
        return calendar.date(byAdding: .day, value: day, to: monday)!
    }

    private func mgdl(_ mmol: Double) -> Double { mmol * 18.0182 }

    private func carbs(_ grams: Double, at date: Date) -> NightscoutTreatment {
        NightscoutTreatment(date: date, carbs: grams, insulin: nil, foodType: nil, isAutomatic: false)
    }

    private func bolus(_ units: Double, at date: Date) -> NightscoutTreatment {
        NightscoutTreatment(date: date, carbs: nil, insulin: units, foodType: nil, isAutomatic: false)
    }

    /// A kindergarten day like Walter's in November: breakfast fine, lunch still 14 at the snack.
    private func kindergartenDay(_ day: Int, lunchEnd: Double = 14, lunchLowest: Double? = nil) -> NightscoutHistory {
        var history = NightscoutHistory()
        for minute in stride(from: 0, to: 24 * 60, by: 5) {
            let mmol: Double
            switch minute {
            case 8 * 60 + 30 ..< 9 * 60 + 30: mmol = 6 + Double(minute - 510) / 60 * 3          // to 9
            case 9 * 60 + 30 ..< 11 * 60: mmol = 9 - Double(minute - 570) / 90 * 2              // to 7
            case 11 * 60 ..< 13 * 60: mmol = 7 + Double(minute - 660) / 120 * (lunchEnd - 7)    // up
            case 13 * 60 ..< 14 * 60: mmol = lunchLowest ?? lunchEnd
            case 14 * 60 ..< 16 * 60: mmol = lunchEnd - Double(minute - 840) / 120 * (lunchEnd - 7)
            default: mmol = minute < 8 * 60 + 30 ? 6 : 7
            }
            history.glucose.append(NightscoutGlucoseReading(date: date(day, 0).addingTimeInterval(.minutes(Double(minute))), mgdl: mgdl(mmol)))
        }
        history.treatments = [
            carbs(20, at: date(day, 8, 30)), bolus(2, at: date(day, 8, 30)),
            carbs(25, at: date(day, 11)), bolus(1.5, at: date(day, 11)),
            carbs(12, at: date(day, 14)), bolus(1, at: date(day, 14)),
        ]
        return history
    }

    private func weeks(_ days: [Int], lunchEnd: Double = 14) -> NightscoutHistory {
        var history = NightscoutHistory()
        for day in days {
            let one = kindergartenDay(day, lunchEnd: lunchEnd)
            history.glucose += one.glucose
            history.treatments += one.treatments
        }
        return history
    }

    // MARK: Days and meals

    func testAWeekdayWithMealsAtTheKindergartenTimesIsAKindergartenDay() {
        let history = weeks([0, 5])   // Monday and Saturday
        let episodes = InsightAnalysis.episodes(history: history, profile: InsightProfile(), from: date(0, 0), now: date(7, 0), calendar: calendar)
        XCTAssertEqual(episodes.filter { calendar.isDate($0.date, inSameDayAs: date(0, 0)) }.map(\.dayKind), [.kindergarten, .kindergarten, .kindergarten])
        XCTAssertEqual(episodes.filter { calendar.isDate($0.date, inSameDayAs: date(5, 0)) }.map(\.dayKind), [.home, .home, .home])
        XCTAssertEqual(episodes.first?.slotName, "Frokost")
    }

    func testAMealIsFollowedUntilTheNextMealStarts() throws {
        let history = weeks([0])
        let episodes = InsightAnalysis.episodes(history: history, profile: InsightProfile(), from: date(0, 0), now: date(1, 0), calendar: calendar)
        let lunch = try XCTUnwrap(episodes.first { $0.slotID == "kg-lunch" })
        XCTAssertTrue(lunch.endIsNextMeal)
        XCTAssertEqual(lunch.end, date(0, 14))
        XCTAssertEqual(try XCTUnwrap(lunch.endMmol), 14, accuracy: 0.2)
        XCTAssertTrue(lunch.endsHigh)
        XCTAssertNil(lunch.lateBolusMinutes, "the bolus came with the food")
        let snack = try XCTUnwrap(episodes.last)
        XCTAssertFalse(snack.endIsNextMeal, "no meal follows: three hours")
    }

    func testOnlyABolusWellAfterTheFoodIsLate() throws {
        var history = weeks([0])
        history.treatments.append(carbs(12, at: date(0, 18)))
        history.treatments.append(bolus(0.8, at: date(0, 18, 30)))
        // Food added as he eats, with its bolus: not late.
        history.treatments.append(carbs(15, at: date(0, 8, 0)))
        history.treatments.append(carbs(5, at: date(0, 8, 20)))
        history.treatments.append(bolus(1, at: date(0, 8, 20)))
        let episodes = InsightAnalysis.episodes(history: history, profile: InsightProfile(), from: date(0, 0), now: date(1, 0), calendar: calendar)
        XCTAssertEqual(episodes.compactMap(\.lateBolusMinutes), [30])
        let timing = InsightAnalysis.bolusTiming(episodes, treatments: history.treatments)
        XCTAssertEqual(timing.entries, 6)
        XCTAssertEqual(timing.withBolusAtEntry, 4)
    }

    func testSmallTopUpsJoinTheMeal() throws {
        var history = weeks([0])
        history.treatments.append(carbs(4, at: date(0, 8, 50)))
        let episodes = InsightAnalysis.episodes(history: history, profile: InsightProfile(), from: date(0, 0), now: date(1, 0), calendar: calendar)
        XCTAssertEqual(episodes.count, 3)
        XCTAssertEqual(episodes[0].carbsGrams, 24)
    }

    // MARK: Suggestions

    private func report(_ history: NightscoutHistory, now: Date, carbRatio: Double = 10, carbRatioSince: Date? = nil) -> InsightAnalysisReport {
        InsightAnalysis.report(history: history, profile: InsightProfile(), carbRatioAt: { _ in carbRatio }, basalAt: { _ in 0.1 }, carbRatioSince: carbRatioSince, now: now, calendar: calendar)
    }

    func testLunchThatEndsHighOnMostKindergartenDaysSuggestsAStrongerCarbRatio() throws {
        let history = weeks([0, 1, 2, 3, 4, 7, 8, 9])
        let result = report(history, now: date(10, 6))
        let lunch = try XCTUnwrap(result.slots.first { $0.slotID == "kg-lunch" })
        XCTAssertEqual(lunch.days, 8)
        XCTAssertEqual(lunch.endHighDays, 8)
        XCTAssertTrue(lunch.endsAtNextMeal)
        XCTAssertEqual(result.kindergartenDays, 8)

        let suggestion = try XCTUnwrap(result.recommendations.first)
        XCTAssertEqual(result.recommendations.count, 1)
        XCTAssertEqual(suggestion.setting, .carbRatio)
        XCTAssertEqual(suggestion.startHour, 11)
        XCTAssertEqual(suggestion.endHour, 12)
        XCTAssertEqual(suggestion.current, 10)
        XCTAssertEqual(suggestion.proposed, 8.5, "eight of eight days: 15 %")
        XCTAssertTrue(suggestion.givesMoreInsulin)
        XCTAssertEqual(suggestion.evidenceDays, 8)
        XCTAssertTrue(suggestion.reason.contains("Lunsj"))
    }

    func testNoSuggestionWhenLunchEndsInRange() {
        let history = weeks([0, 1, 2, 3, 4, 7, 8, 9], lunchEnd: 8)
        XCTAssertTrue(report(history, now: date(10, 6)).recommendations.isEmpty)
    }

    func testNoSuggestionOnTooFewDaysOrOnlyDaysBeforeAChange() {
        XCTAssertTrue(report(weeks([0, 1, 2, 3]), now: date(4, 20)).recommendations.isEmpty, "four days is too few")
        let history = weeks([0, 1, 2, 3, 4, 7, 8, 9])
        XCTAssertTrue(report(history, now: date(10, 6), carbRatioSince: date(7, 6)).recommendations.isEmpty, "only three days since the carb ratio changed")
    }

    func testLowsAfterLunchHoldTheSuggestionBack() {
        var history = NightscoutHistory()
        for (index, day) in [0, 1, 2, 3, 4, 7, 8, 9].enumerated() {
            let one = kindergartenDay(day, lunchEnd: 14, lunchLowest: index < 2 ? 3.5 : nil)
            history.glucose += one.glucose
            history.treatments += one.treatments
        }
        // Two days that dipped under 3.9 after lunch: no stronger ratio.
        XCTAssertTrue(report(history, now: date(10, 6)).recommendations.isEmpty)
    }

    // MARK: Now

    private func moment(_ minutesAgo: Double, mmol: Double, after2h: Double, lowest: Double = 7, correction: Double = 0, now: Date) -> InsightMoment {
        InsightMoment(date: now.addingTimeInterval(-.minutes(minutesAgo)), mmol: mmol, change15: 0.8, insulinOnBoard: 1, carbsOnBoard: 10, minuteOfDay: InsightAnalysis.minuteOfDay(now, calendar: calendar), correctionUnits: correction, carbsAfter: 0, after2h: after2h, lowest3h: lowest, highest3h: max(mmol, after2h))
    }

    private func loopNow(_ mmol: Double, change: Double = 0.8, lowestForecast: Double = 8) -> LoopNow {
        LoopNow(date: Date(), glucoseMmol: mmol, glucoseMinutesAgo: 2, change15MinMmol: change, lastHour: [], insulinOnBoardUnits: 1, carbsOnBoardGrams: 10, forecast: [], lowestForecastMmol: lowestForecast, loopRecommendedBolusUnits: 0.4, activeOverride: nil)
    }

    // MARK: Nights

    /// Readings every five minutes from midnight to 06:00 of `day`, from `start` to `end` in a line.
    private func night(_ day: Int, from start: Double, to end: Double) -> [NightscoutGlucoseReading] {
        (0..<72).map { NightscoutGlucoseReading(date: date(day, 0, $0 * 5), mgdl: mgdl(start + (end - start) * Double($0) / 71)) }
    }

    /// Walter in December 2026: after a high evening he comes into the night at 13–15 with
    /// correction insulin working, and falls to 5–6. The nights he comes into settled are flat.
    /// The fall is the evening's insulin, so the basal rate is not "too strong".
    func testANightHeComesIntoHighDoesNotCountAgainstTheBasalRate() throws {
        var glucose: [NightscoutGlucoseReading] = []
        var treatments: [NightscoutTreatment] = []
        for day in 1...6 {
            glucose += night(day, from: 15, to: 5.5)
            treatments.append(bolus(0.8, at: date(day - 1, 23, 15)))
        }
        for day in 7...11 {
            glucose += night(day, from: 7.5, to: 6.8)
        }
        let nights = try XCTUnwrap(InsightAnalysis.nights(glucose: glucose, treatments: treatments, now: date(11, 8), calendar: calendar))
        XCTAssertEqual(nights.nights, 5)
        XCTAssertEqual(nights.falling, 0)
        XCTAssertEqual(nights.carriedNights, 6)
        XCTAssertTrue(InsightAnalysis.recommendations(slots: [], nights: nights, carbRatioAt: { _ in 10 }, basalAt: { _ in 0.15 }).isEmpty)
    }

    /// Falling from a settled start, night after night, still says the basal rate is too strong.
    func testSettledNightsThatFallStillCount() throws {
        var glucose: [NightscoutGlucoseReading] = []
        for day in 1...8 {
            glucose += night(day, from: 8.5, to: 4.8)
        }
        let nights = try XCTUnwrap(InsightAnalysis.nights(glucose: glucose, treatments: [], now: date(8, 8), calendar: calendar))
        XCTAssertEqual(nights.nights, 8)
        XCTAssertEqual(nights.falling, 8)
        XCTAssertEqual(nights.carriedNights, 0)
    }

    func testHighWhenLikeThisItStayedHighSaysACorrectionHelps() throws {
        let now = date(10, 12, 30)
        var moments: [InsightMoment] = []
        for day in 1...6 {
            moments.append(moment(Double(24 * 60 * day), mmol: 13, after2h: 12.5, now: now))
        }
        for day in 7...8 {
            moments.append(moment(Double(24 * 60 * day), mmol: 13, after2h: 8, correction: 0.5, now: now))
        }
        let assessment = try XCTUnwrap(InsightAssessor.assess(now: loopNow(13), moments: moments, date: now, calendar: calendar))
        XCTAssertEqual(assessment.kind, InsightNowAssessment.Kind.correctionHelps)
        XCTAssertEqual(assessment.without?.count, 6)
        XCTAssertEqual(assessment.without?.over10, 6)
        XCTAssertEqual(assessment.with?.count, 2)
        XCTAssertEqual(assessment.with?.medianUnits, 0.5)
        XCTAssertEqual(InsightNowText.loop(assessment), String(format: NSLocalizedString("Loop recommends %@ U now.", comment: ""), InsightNowText.units(0.4)))
    }

    func testHighWhenLikeThisItCameDownSaysSo() throws {
        let now = date(10, 2)
        let moments: [InsightMoment] = (1...6).map { day in moment(Double(24 * 60 * day), mmol: 11, after2h: 7.5, now: now) }
        let assessment = try XCTUnwrap(InsightAssessor.assess(now: loopNow(11, change: 0.8), moments: moments, date: now, calendar: calendar))
        XCTAssertEqual(assessment.kind, .comesDown)
    }

    func testLowOrFallingNeverWeighsInsulin() throws {
        let now = date(10, 12)
        XCTAssertEqual(try XCTUnwrap(InsightAssessor.assess(now: loopNow(4.6), moments: [], date: now, calendar: calendar)).kind, .low)
        XCTAssertEqual(try XCTUnwrap(InsightAssessor.assess(now: loopNow(11, lowestForecast: 3.8), moments: [], date: now, calendar: calendar)).kind, .low)
        XCTAssertEqual(try XCTUnwrap(InsightAssessor.assess(now: loopNow(8), moments: [], date: now, calendar: calendar)).kind, .inRange)
        XCTAssertEqual(try XCTUnwrap(InsightAssessor.assess(now: loopNow(12), moments: [], date: now, calendar: calendar)).kind, .tooFew)
    }

    func testMomentsAreReadWithInsulinOnBoardAndWhatFollowed() throws {
        let history = weeks([0])
        let moments = InsightMoments.moments(history: history, calendar: calendar)
        let atLunch = try XCTUnwrap(moments.first { $0.date == date(0, 11, 30) })
        XCTAssertGreaterThan(atLunch.insulinOnBoard, 1.5, "most of the lunch bolus and some of breakfast")
        XCTAssertLessThan(atLunch.insulinOnBoard, 3.5)
        XCTAssertGreaterThan(atLunch.carbsOnBoard, 15)
        XCTAssertEqual(try XCTUnwrap(atLunch.after2h), 14, accuracy: 0.3)
    }

    func testAssessmentsAreCheckedAgainstWhatHappened() throws {
        let history = weeks([0])
        var assessment = InsightNowAssessment(date: date(0, 11, 30), situation: InsightSituation(mmol: 8, change15: 0.5, insulinOnBoard: 2, carbsOnBoard: 20, minuteOfDay: 690), kind: .comesDown)
        let outcome = try XCTUnwrap(InsightAssessor.outcome(of: assessment, history: history, now: date(0, 15)))
        XCTAssertEqual(outcome.verdict, .wrong, "it said it would come down, and it was 14 two hours on")
        assessment.kind = .correctionHelps
        XCTAssertEqual(try XCTUnwrap(InsightAssessor.outcome(of: assessment, history: history, now: date(0, 15))).verdict, .right)
        XCTAssertNil(InsightAssessor.outcome(of: assessment, history: history, now: date(0, 13)), "not before three hours")
    }

    func testTheLogKeepsWhatIsNewAndTwoWeeks() {
        let situation = InsightSituation(mmol: 12, change15: 0.5, insulinOnBoard: 1, carbsOnBoard: 0, minuteOfDay: 600)
        func make(_ minutes: Double, _ kind: InsightNowAssessment.Kind) -> InsightNowAssessment {
            InsightNowAssessment(date: date(10, 10).addingTimeInterval(.minutes(minutes)), situation: situation, kind: kind)
        }
        var log = InsightAssessor.logging(make(0, .correctionHelps), in: [], now: date(10, 10))
        log = InsightAssessor.logging(make(10, .correctionHelps), in: log, now: date(10, 10))
        log = InsightAssessor.logging(make(20, .comesDown), in: log, now: date(10, 10))
        log = InsightAssessor.logging(make(30, .inRange), in: log, now: date(10, 10))
        XCTAssertEqual(log.map(\.kind), [.correctionHelps, .comesDown])
        XCTAssertTrue(InsightAssessor.logging(make(0, .mixed), in: log, now: date(30, 10)).map(\.kind) == [.mixed], "older than two weeks goes")
    }

    // MARK: Profile and AI

    func testAProfileFromBeforeANewFieldStillReads() throws {
        let data = Data(#"{"kindergartenWeekdays":[2,3],"notes":[]}"#.utf8)
        let profile = try JSONDecoder().decode(InsightProfile.self, from: data)
        XCTAssertEqual(profile.kindergartenWeekdays, [2, 3])
        XCTAssertEqual(profile.kindergartenMeals.count, 3)
        XCTAssertTrue(profile.dismissed.isEmpty)
    }

    func testTheAnswerIsReadAndCutToThreePoints() throws {
        let answer = #"{"headline":"Lunsjen i barnehagen ender høyt","highlights":[{"title":"Lunsj","detail":"Over 10 ved mellommåltidet 6 av 10 dager.","tone":"problem"},{"title":"Natt","detail":"Rolig.","tone":"good"},{"title":"C","detail":"c","tone":"odd"},{"title":"D","detail":"d","tone":"watch"}],"learned":["På barnehagedager er han ofte over 10 kl. 14."]}"#
        let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])
        let result = try InsightWriter.parse(completion, deep: false, now: date(10, 12))
        XCTAssertEqual(result.text.headline, "Lunsjen i barnehagen ender høyt")
        XCTAssertEqual(result.text.highlights.map(\.tone), [.problem, .good, .watch])
        XCTAssertEqual(result.learned.count, 1)
    }

    func testTheAIIsToldTheFamilysNotesAndThePatterns() throws {
        let history = weeks([0, 1, 2, 3, 4, 7, 8, 9])
        let analysis = report(history, now: date(10, 6))
        let input = InsightWriter.input(analysis: analysis, profile: InsightProfile(), longTerm: nil, today: nil, recommendations: analysis.recommendations, assessment: nil, accuracy: nil, feedback: [], now: date(10, 6))
        let body = try GlucoseInsightWriter.requestBody(system: InsightWriter.prompt, input: input, reasoning: "medium", schema: InsightWriter.schema)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        let user = try XCTUnwrap(messages.last?["content"])
        XCTAssertTrue(user.contains("Bolusen gis når maten legges inn"))
        XCTAssertTrue(user.contains("\"end_high_days\":8"))
        XCTAssertTrue(user.contains("\"kindergarten_days\":[\"mandag\",\"tirsdag\",\"onsdag\",\"torsdag\",\"fredag\"]"))
        XCTAssertTrue(user.contains("\"late_bolus_meals\":[]"))
    }

    func testFeedbackFromLoopFollowIsRead() throws {
        let rate = try XCTUnwrap(GlucoseInsightFeedbackInbox.message(from: ["_id": "a1", "action": "now", "helpful": false, "comment": "  Han var i bursdag  ", "target": "abc"]))
        XCTAssertEqual(rate.action, .rateNow)
        XCTAssertEqual(rate.helpful, false)
        XCTAssertEqual(rate.comment, "Han var i bursdag")
        XCTAssertEqual(rate.target, "abc")
        XCTAssertEqual(GlucoseInsightFeedbackInbox.message(from: ["_id": "a2", "action": "note", "text": "Svømming på onsdager"])?.text, "Svømming på onsdager")
        XCTAssertNil(GlucoseInsightFeedbackInbox.message(from: ["_id": "a3", "action": "delete everything"]))
        XCTAssertNil(GlucoseInsightFeedbackInbox.message(from: ["action": "now"]), "no id")
    }
}
