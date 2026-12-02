//
//  SettingsHistoryTests.swift
//  LoopTests
//
//  What a change keeps, how an earlier point is worked out, and what going back sends.
//

import HealthKit
import LoopCore
import LoopKit
import XCTest
@testable import Loop

final class SettingsHistoryTests: XCTestCase {
    private func snapshot(carb: Double, basal: Double, maxBolus: Double = 2) -> TherapySnapshot {
        var s = TherapySnapshot()
        s.carbRatio = [.init(start: 0, value: 20), .init(start: 6 * 3600, value: carb)]
        s.insulinSensitivity = [.init(start: 0, value: 270)]
        s.basalRate = [.init(start: 0, value: basal)]
        s.maximumBolus = maxBolus
        s.suspendThreshold = 70
        return s
    }

    private func entry(_ id: String, minutes: Double, before: TherapySnapshot, after: TherapySnapshot, daySet: InsightDayKind? = nil) -> SettingsHistoryEntry {
        let changed = after.changedKeys(from: before)
        return SettingsHistoryEntry(id: id, date: Date(timeIntervalSince1970: 1_796_000_000 + minutes * 60), source: .loop, by: nil, daySet: daySet,
                                    changed: changed, before: before.only(changed), after: after.only(changed), revertOf: nil, revertable: true)
    }

    func testChangedKeysAndRounding() {
        let a = snapshot(carb: 18, basal: 0.35)
        var b = a
        b.carbRatio?[1].value = 16
        b.maximumBolus = 1.5
        XCTAssertEqual(b.changedKeys(from: a), [.carbRatio, .maximumBolus])
        XCTAssertEqual(TherapySnapshot.round(5.550000000001), 5.55)
    }

    func testFromLoopSettings() {
        var settings = LoopSettings()
        settings.carbRatioSchedule = CarbRatioSchedule(unit: .gram(), dailyItems: [RepeatingScheduleValue(startTime: 0, value: 18)])
        settings.insulinSensitivitySchedule = InsulinSensitivitySchedule(unit: .millimolesPerLiter, dailyItems: [RepeatingScheduleValue(startTime: 0, value: 15)])
        settings.maximumBolus = 2
        settings.dosingEnabled = true
        let snapshot = TherapySnapshot(settings)
        XCTAssertEqual(snapshot.carbRatio, [.init(start: 0, value: 18)])
        XCTAssertEqual(snapshot.insulinSensitivity?.first?.value ?? 0, 270.23, accuracy: 0.05, "mg/dL per unit")
        XCTAssertEqual(snapshot.closedLoop, true)
        XCTAssertEqual(snapshot.dosingStrategy, "tempBasalOnly")
    }

    func testStateAfterAnEarlierChange() {
        let s0 = snapshot(carb: 18, basal: 0.35)
        var s1 = s0; s1.carbRatio?[1].value = 16                  // 10:00 carb ratio
        var s2 = s1; s2.basalRate = [.init(start: 0, value: 0.3)]  // 11:00 basal
        var s3 = s2; s3.carbRatio?[1].value = 15                  // 12:00 carb ratio again
        let entries = [entry("c", minutes: 120, before: s2, after: s3), entry("b", minutes: 60, before: s1, after: s2), entry("a", minutes: 0, before: s0, after: s1)]
        // A change to a day set not in use doesn't touch the settings in use.
        let other = entry("set", minutes: 90, before: snapshot(carb: 30, basal: 0.2), after: snapshot(carb: 25, basal: 0.2), daySet: .home)

        XCTAssertEqual(SettingsHistory.state(after: entries[2], current: s3, entries: entries + [other]), s1)
        XCTAssertEqual(SettingsHistory.state(after: entries[1], current: s3, entries: entries + [other]), s2)
        XCTAssertEqual(SettingsHistory.state(after: entries[0], current: s3, entries: entries), s3)
    }

    func testGoingBackSendsOnlyWhatDiffers() throws {
        let now = snapshot(carb: 15, basal: 0.3, maxBolus: 1.5)
        let then = snapshot(carb: 16, basal: 0.35, maxBolus: 1.5)
        let keys = then.changedKeys(from: now)
        XCTAssertEqual(keys, [.carbRatio, .basalRate])
        let (change, skipped) = try then.change(for: keys, daySet: nil)
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(change.carbRatioItems?.map(\.value), [20, 16])
        XCTAssertEqual(change.basalRateItems?.map(\.value), [0.35])
        XCTAssertNil(change.maximumBolus)
        XCTAssertNil(change.daySet)

        // For a day set only the schedules go; a range without a value then can't be sent.
        var withRange = then
        withRange.preMealRange = nil
        let (setChange, setSkipped) = try withRange.change(for: [.carbRatio, .preMealRange, .maximumBolus], daySet: .kindergarten)
        XCTAssertEqual(setChange.daySet, "kindergarten")
        XCTAssertNotNil(setChange.carbRatioItems)
        XCTAssertNil(setChange.maximumBolus)
        XCTAssertEqual(setSkipped, [.preMealRange, .maximumBolus])
    }

    func testDocumentRoundTrip() throws {
        let e = entry("a", minutes: 0, before: snapshot(carb: 18, basal: 0.35), after: snapshot(carb: 16, basal: 0.35))
        let data = try JSONEncoder().encode([e])
        let back = try JSONDecoder().decode([SettingsHistoryEntry].self, from: data)
        XCTAssertEqual(back, [e])
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]]).first
        XCTAssertEqual(raw?["changed"] as? [String], ["carbRatio"])
        XCTAssertNil((raw?["before"] as? [String: Any])?["basalRate"], "only what changed")
    }

    func testChangeLines() {
        var before = TherapySnapshot(); before.carbRatio = [.init(start: 0, value: 20), .init(start: 6 * 3600, value: 18), .init(start: 12 * 3600, value: 15)]
        var after = TherapySnapshot(); after.carbRatio = [.init(start: 0, value: 20), .init(start: 6 * 3600, value: 16), .init(start: 9 * 3600, value: 17)]
        let lines = SettingsHistoryText.lines(for: .carbRatio, before: before, after: after, unit: .millimolesPerLiter)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("06:00: 18 → 16"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("+ 09:00: 17"), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("− 12:00"), lines[2])

        var b = TherapySnapshot(); b.suspendThreshold = 70
        var a = TherapySnapshot(); a.suspendThreshold = 72
        XCTAssertEqual(SettingsHistoryText.lines(for: .suspendThreshold, before: b, after: a, unit: .millimolesPerLiter).first?.contains("mmol/L"), true)
    }

    func testTrimKeepsNewestAndRecent() {
        let base = snapshot(carb: 18, basal: 0.35)
        var changed = base; changed.maximumBolus = 3
        let now = Date(timeIntervalSince1970: 1_796_000_000 + 70 * 60)
        var list = (0..<70).map { entry("e\($0)", minutes: Double($0), before: base, after: changed) }
        list.append(SettingsHistoryEntry(id: "old", date: now.addingTimeInterval(-.days(100)), source: .loop, by: nil, daySet: nil, changed: [.maximumBolus], before: base, after: changed, revertOf: nil, revertable: true))
        let kept = SettingsHistory.trimmed(list, now: now)
        XCTAssertEqual(kept.count, 60)
        XCTAssertEqual(kept.first?.id, "e69")
        XCTAssertFalse(kept.contains { $0.id == "old" })
    }
}
