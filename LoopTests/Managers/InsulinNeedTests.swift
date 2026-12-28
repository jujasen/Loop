//
//  InsulinNeedTests.swift
//  LoopTests
//
//  Insulin needs in percent: what may be asked for, how long it runs, and that everything Loop
//  doses by follows it.
//

import HealthKit
import LoopCore
import LoopKit
import XCTest
@testable import Loop

final class InsulinNeedTests: XCTestCase {

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 28) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func override(_ percent: Int, from start: Date? = nil, to end: Date? = nil, now: Date) throws -> TemporaryScheduleOverride {
        try InsulinNeed.override(for: .init(percent: percent, start: start, end: end), trigger: .local, now: now)
    }

    // MARK: What it becomes

    func testUntilTurnedOff() throws {
        let now = at(12)
        let made = try override(130, now: now)
        XCTAssertEqual(made.settings.insulinNeedsScaleFactor, 1.3)
        XCTAssertNil(made.settings.targetRange)
        XCTAssertTrue(made.duration.isInfinite)
        XCTAssertTrue(made.isActive(at: now.addingTimeInterval(.hours(200))))
        XCTAssertEqual(InsulinNeed.current(made, now: now), .init(percent: 130, title: "Insulinbehov", start: now, end: nil))
        XCTAssertTrue(InsulinNeed.isInsulinNeed(made))
    }

    func testPeriodAheadStartsAndStops() throws {
        let now = at(12)
        let made = try override(80, from: at(14), to: at(17, 30), now: now)
        XCTAssertFalse(made.isActive(at: at(13, 59)))
        XCTAssertTrue(made.isActive(at: at(14)))
        XCTAssertTrue(made.isActive(at: at(17, 29)))
        XCTAssertFalse(made.isActive(at: at(17, 31)))
        XCTAssertEqual(InsulinNeed.current(made, now: now)?.when(now: now, calendar: calendar), "fra kl. 14:00 til kl. 17:30")
        XCTAssertNil(InsulinNeed.current(made, now: at(18)))
    }

    /// A command from LoopFollow that took three minutes: it still ends when it was meant to.
    func testLateCommandKeepsItsEnd() throws {
        let made = try override(120, from: at(12), to: at(14), now: at(12, 3))
        XCTAssertEqual(made.startDate, at(12, 3))
        XCTAssertEqual(made.scheduledEndDate, at(14))
    }

    /// Basal goes up as much as the percent; sensitivity and carb ratio go down as much, so a
    /// correction and a meal bolus go up too.
    func testEverythingLoopDosesByFollows() throws {
        let now = Date()
        let history = TemporaryScheduleOverrideHistory()
        history.recordOverride(try override(130, now: now), at: now)
        let soon = now.addingTimeInterval(.minutes(5))

        let basal = BasalRateSchedule(dailyItems: [RepeatingScheduleValue(startTime: 0, value: 0.1)])!
        XCTAssertEqual(history.resolvingRecentBasalSchedule(basal, relativeTo: soon).value(at: soon), 0.13, accuracy: 0.0001)
        let sensitivity = InsulinSensitivitySchedule(unit: .millimolesPerLiter, dailyItems: [RepeatingScheduleValue(startTime: 0, value: 13)])!
        XCTAssertEqual(history.resolvingRecentInsulinSensitivitySchedule(sensitivity, relativeTo: soon).value(at: soon), 10, accuracy: 0.0001)
        let ratio = CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 26)])!
        XCTAssertEqual(history.resolvingRecentCarbRatioSchedule(ratio, relativeTo: soon).value(at: soon), 20, accuracy: 0.0001)
    }

    // MARK: What is refused

    func testRefused() {
        let now = at(12)
        func problem(_ percent: Int, _ start: Date? = nil, _ end: Date? = nil) -> InsulinNeed.Problem? {
            do {
                _ = try InsulinNeed.checked(.init(percent: percent, start: start, end: end), now: now)
                return nil
            } catch {
                return error as? InsulinNeed.Problem
            }
        }
        XCTAssertEqual(problem(0), .percentOutOfRange)
        XCTAssertEqual(problem(5), .percentOutOfRange)
        XCTAssertEqual(problem(205), .percentOutOfRange)
        XCTAssertEqual(problem(1300), .percentOutOfRange)
        XCTAssertEqual(problem(100), .usual)
        XCTAssertEqual(problem(130, nil, at(11)), .tooShort, "a period that is over")
        XCTAssertEqual(problem(130, at(14), at(13)), .tooShort)
        XCTAssertEqual(problem(130, nil, at(13, 0, day: 29)), .tooLong)
        XCTAssertEqual(problem(130, at(13, 0, day: 29)), .tooFarAhead)
        XCTAssertNil(problem(10))
        XCTAssertNil(problem(200))
        XCTAssertNil(problem(130, nil, at(12, 0, day: 29)))
    }

    // MARK: Words and times

    func testNextTimeOnTheClock() {
        XCTAssertEqual(InsulinNeed.next(at(14), from: at(12), calendar: calendar), at(14))
        XCTAssertEqual(InsulinNeed.next(at(2), from: at(12), calendar: calendar), at(2, 0, day: 29))
        // This very minute is now, not tomorrow.
        XCTAssertEqual(InsulinNeed.next(at(12), from: at(12).addingTimeInterval(40), calendar: calendar), at(12))
    }

    func testWords() {
        let now = at(12)
        XCTAssertEqual(InsulinNeed.Current(percent: 130, title: InsulinNeed.name, start: now, end: at(2, 0, day: 29)).when(now: now, calendar: calendar), "til kl. 02:00 i morgen")
        XCTAssertEqual(InsulinNeed.Current(percent: 130, title: InsulinNeed.name, start: now, end: nil).when(now: now, calendar: calendar), "til du skrur det av")
        XCTAssertEqual(InsulinNeed.effect(130), "30 % mer insulin enn vanlig")
        XCTAssertEqual(InsulinNeed.effect(80), "20 % mindre insulin enn vanlig")
        XCTAssertEqual(InsulinNeed.example(130), "Der Loop ellers ville gitt 1 E, gir den 1,3 E.")
        XCTAssertEqual(InsulinNeed.example(200), "Der Loop ellers ville gitt 1 E, gir den 2 E.")
    }

    /// Another override that changes insulin needs is told by its own name.
    func testOtherOverrideIsNotTakenForThis() {
        let boost = FatProteinBoostPlanner.override(strength: 1.3, duration: .hours(3), start: at(12))
        XCTAssertFalse(InsulinNeed.isInsulinNeed(boost))
        XCTAssertEqual(InsulinNeed.current(boost, now: at(13))?.percent, 130)
        XCTAssertEqual(InsulinNeed.current(boost, now: at(13))?.isInsulinNeed, false)
    }
}
