//
//  CareAlertTests.swift
//  LoopTests
//
//  When the care alerts push, repeat, stay quiet and end; and what goes to and comes from LoopFollow.
//

import CryptoKit
import XCTest
@testable import Loop

final class CareAlertTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_795_000_000)
    private let rules = CareAlertRule.standardRules

    private func minutes(_ m: Double) -> Date { start.addingTimeInterval(m * 60) }

    /// Readings every five minutes up to `at`, the last one `mgdl`, earlier ones `before`.
    private func input(at: Date, mgdl: Double, before: Double? = nil, lastLoop: Date? = nil) -> CareAlerts.Input {
        let readings = (0..<24).reversed().map { i -> CareAlerts.Reading in
            let date = at.addingTimeInterval(-Double(i) * 300)
            return CareAlerts.Reading(date: date, mgdl: i == 0 ? mgdl : (before ?? mgdl))
        }
        return CareAlerts.Input(readings: readings, lastLoop: lastLoop ?? at, pumpFailure: nil, pumpChecked: true)
    }

    private func fired(_ events: [CareAlertEvent]) -> [(CareAlertKind, CareAlertEvent.Reason)] {
        events.compactMap { if case let .fire(episode, reason) = $0 { return (episode.kind, reason) } else { return nil } }
    }

    // MARK: - Low

    func testLowStartsRepeatsUntilConfirmedThenQuiet() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 65, before: 80), rules: rules, now: minutes(0))
        XCTAssertEqual(fired(events).map(\.0), [.low])
        XCTAssertEqual(fired(events).map(\.1), [.start])

        (state, events) = CareAlerts.tick(state, input: input(at: minutes(10), mgdl: 64), rules: rules, now: minutes(10))
        XCTAssertTrue(fired(events).isEmpty, "not yet 15 minutes")
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(15), mgdl: 64), rules: rules, now: minutes(15))
        XCTAssertEqual(fired(events).map(\.1), [.repeat])

        let id = state.open(.low)!.id
        (state, events) = CareAlerts.acknowledge(state, id: id, by: "Julia", glucose: 64, rules: rules, now: minutes(16))
        XCTAssertEqual(state.open(.low)?.ackBy, "Julia")
        guard case .acknowledged = events.first else { return XCTFail("expected an acknowledgement") }

        // Quiet for 30 minutes while it stays about the same.
        for m in stride(from: 20.0, through: 45, by: 5) {
            (state, events) = CareAlerts.tick(state, input: input(at: minutes(m), mgdl: 62), rules: rules, now: minutes(m))
            XCTAssertTrue(fired(events).isEmpty, "quiet at \(m)")
        }
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(46), mgdl: 63), rules: rules, now: minutes(46))
        XCTAssertEqual(fired(events).map(\.1), [.reminder])
        XCTAssertNil(state.open(.low)?.ackBy, "a reminder waits for a new confirmation")
    }

    func testWorseBreaksTheQuiet() {
        var state = CareAlertState()
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 66), rules: rules, now: minutes(0))
        (state, _) = CareAlerts.acknowledge(state, id: state.open(.low)!.id, by: "Julia", glucose: 66, rules: rules, now: minutes(1))
        var events: [CareAlertEvent]
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(5), mgdl: 60), rules: rules, now: minutes(5))
        XCTAssertTrue(fired(events).isEmpty, "6 mg/dL lower is not worse")
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(10), mgdl: 57), rules: rules, now: minutes(10))
        XCTAssertEqual(fired(events).map(\.1), [.worse])
    }

    func testEndsOnlyWithMargin() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 66), rules: rules, now: minutes(0))
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(5), mgdl: 74), rules: rules, now: minutes(5))
        XCTAssertNotNil(state.open(.low), "74 is above 70 but inside the margin")
        XCTAssertTrue(events.isEmpty)
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(15), mgdl: 74), rules: rules, now: minutes(15))
        XCTAssertTrue(fired(events).isEmpty, "no repeat while above the limit")
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(20), mgdl: 80), rules: rules, now: minutes(20))
        XCTAssertNil(state.open(.low))
        guard case .ended = events.first else { return XCTFail("expected the end") }
        // And a new dip starts a new episode.
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(25), mgdl: 68), rules: rules, now: minutes(25))
        XCTAssertEqual(fired(events).map(\.1), [.start])
    }

    // MARK: - Urgent low

    func testUrgentLowKeepsTheLowQuietAndConfirmsIt() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 50, before: 90), rules: rules, now: minutes(0))
        XCTAssertEqual(fired(events).map(\.0), [.urgentLow])
        XCTAssertNotNil(state.open(.low), "the low is open but has not pushed")
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(5), mgdl: 50), rules: rules, now: minutes(5))
        XCTAssertEqual(fired(events).map(\.0), [.urgentLow], "urgent low repeats every five minutes")

        (state, events) = CareAlerts.acknowledge(state, id: state.open(.urgentLow)!.id, by: "Julia", glucose: 50, rules: rules, now: minutes(6))
        XCTAssertEqual(events.count, 2, "urgent low and low confirmed together")
        XCTAssertEqual(state.open(.low)?.ackBy, "Julia")
    }

    func testUrgentLowCannotBeSilencedForLong() {
        let rule = CareAlertRule(kind: .urgentLow, isOn: false, threshold: 30, delay: 20, repeat: 0, quiet: 120).clamped()
        XCTAssertTrue(rule.isOn)
        XCTAssertEqual(rule.threshold, 40)
        XCTAssertEqual(rule.delay, 0)
        XCTAssertEqual(rule.repeat, 5)
        XCTAssertEqual(rule.quiet, 15)
    }

    // MARK: - High

    func testHighNeedsTheWholeDelay() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        // Over 14 for only 20 minutes.
        var readings = (0..<12).map { CareAlerts.Reading(date: minutes(Double($0) * 5 - 55), mgdl: $0 < 8 ? 200 : 270) }
        (state, events) = CareAlerts.tick(state, input: .init(readings: readings, lastLoop: minutes(0)), rules: rules, now: minutes(0))
        XCTAssertTrue(fired(events).isEmpty)
        readings += (1...2).map { CareAlerts.Reading(date: minutes(Double($0) * 5), mgdl: 275) }
        (state, events) = CareAlerts.tick(state, input: .init(readings: readings, lastLoop: minutes(10)), rules: rules, now: minutes(10))
        XCTAssertTrue(fired(events).isEmpty, "over for 25 minutes")
        readings.append(CareAlerts.Reading(date: minutes(15), mgdl: 280))
        (state, events) = CareAlerts.tick(state, input: .init(readings: readings, lastLoop: minutes(15)), rules: rules, now: minutes(15))
        XCTAssertEqual(fired(events).map(\.0), [.high])
    }

    func testOldReadingsStartNothing() {
        let stale = CareAlerts.Input(readings: [CareAlerts.Reading(date: minutes(-20), mgdl: 50)], lastLoop: minutes(0))
        let (state, events) = CareAlerts.tick(CareAlertState(), input: stale, rules: rules, now: minutes(0))
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(state.episodes.isEmpty)
    }

    // MARK: - Loop and pump

    func testNotLoopingAfterTwentyMinutesAndEndsWithALoop() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 120, lastLoop: minutes(-15)), rules: rules, now: minutes(0))
        XCTAssertTrue(fired(events).isEmpty)
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(5), mgdl: 120, lastLoop: minutes(-15)), rules: rules, now: minutes(5))
        XCTAssertEqual(fired(events).map(\.0), [.notLooping])
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(10), mgdl: 120, lastLoop: minutes(9)), rules: rules, now: minutes(10))
        XCTAssertNil(state.open(.notLooping))
    }

    func testPumpFailureFollowsTheCheck() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        var raised = input(at: minutes(0), mgdl: 300)
        raised.pumpFailure = "Glucose 16,7 and not falling."
        (state, events) = CareAlerts.tick(state, input: raised, rules: rules, now: minutes(0))
        XCTAssertTrue(fired(events).contains { $0.0 == .pumpFailure })
        XCTAssertEqual(state.open(.pumpFailure)?.detail, "Glucose 16,7 and not falling.")
        var unknown = input(at: minutes(5), mgdl: 300)
        unknown.pumpChecked = false
        (state, events) = CareAlerts.tick(state, input: unknown, rules: rules, now: minutes(5))
        XCTAssertNotNil(state.open(.pumpFailure), "no recent check: neither starts nor ends")
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(10), mgdl: 280), rules: rules, now: minutes(10))
        XCTAssertNil(state.open(.pumpFailure))
    }

    func testSwitchingARuleOffEndsItsEpisode() {
        var state = CareAlertState()
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 65), rules: rules, now: minutes(0))
        var off = rules
        off[.low]?.isOn = false
        let events: [CareAlertEvent]
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(5), mgdl: 65), rules: off, now: minutes(5))
        XCTAssertNil(state.open(.low))
        guard case .ended = events.first else { return XCTFail("expected the end") }
    }

    // MARK: - Delivery

    func testNightRunsOverMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        let night = CareAlertNight.standard
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: hour, minute: minute))!
        }
        XCTAssertTrue(night.contains(at(23), calendar: calendar))
        XCTAssertTrue(night.contains(at(6, 59), calendar: calendar))
        XCTAssertFalse(night.contains(at(7), calendar: calendar))
        XCTAssertFalse(night.contains(at(21, 59), calendar: calendar))
        var delivery = CareAlertDelivery.loopPhoneStandard
        XCTAssertEqual(delivery.level(.low, at: at(23), calendar: calendar), .silent)
        XCTAssertEqual(delivery.level(.low, at: at(12), calendar: calendar), .critical)
        delivery.choices[.low] = CareAlertChoice(.sound)
        XCTAssertEqual(delivery.level(.low, at: at(23), calendar: calendar), .sound)
    }

    // MARK: - Levels

    func testOldChoicesBecomeLevelsAndLowsBecomeAlarms() throws {
        XCTAssertEqual(CareAlertChoice(receive: false, sound: .always, kind: .low), CareAlertChoice(.off))
        XCTAssertEqual(CareAlertChoice(receive: true, sound: .always, kind: .high), CareAlertChoice(.sound))
        XCTAssertEqual(CareAlertChoice(receive: true, sound: .day, kind: .high), CareAlertChoice(day: .sound, night: .silent))
        XCTAssertEqual(CareAlertChoice(receive: true, sound: .never, kind: .low), CareAlertChoice(.silent))
        XCTAssertEqual(CareAlertChoice(receive: true, sound: .always, kind: .urgentLow), CareAlertChoice(.critical))
        XCTAssertEqual(CareAlertChoice(receive: true, sound: .day, kind: .low), CareAlertChoice(day: .critical, night: .silent))

        // What Loop saved for this phone before levels.
        let old = #"{"person":"Loop-telefonen","night":{"start":1260,"end":420},"delivery":{"low":{"receive":true,"sound":"always"},"notLooping":{"receive":false,"sound":"day"},"high":{"receive":false,"sound":"day"}}}"#
        var delivery = try JSONDecoder().decode(CareAlertDelivery.self, from: Data(old.utf8))
        delivery.isLoopPhone = true
        XCTAssertEqual(delivery.choice(.low), CareAlertChoice(.critical))
        XCTAssertEqual(delivery.choice(.notLooping), CareAlertChoice(.off))
        XCTAssertEqual(delivery.choice(.fallingFast), CareAlertChoice.loopPhoneStandard(.fallingFast), "a kind it never chose gets this phone's default")

        // Written back with both forms, and read back the same.
        let data = try JSONEncoder().encode(delivery)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let low = try XCTUnwrap((raw["delivery"] as? [String: Any])?["low"] as? [String: Any])
        XCTAssertEqual(low["day"] as? String, "critical")
        XCTAssertEqual(low["receive"] as? Bool, true)
        XCTAssertEqual(low["sound"] as? String, "always")
        var again = try JSONDecoder().decode(CareAlertDelivery.self, from: data)
        again.isLoopPhone = true
        XCTAssertEqual(again, delivery)
    }

    func testConfirmedHereSaysWhoWasTold() {
        var state = CareAlertState()
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 65), rules: rules, now: minutes(0))
        (state, _) = CareAlerts.acknowledge(state, id: state.open(.low)!.id, by: "Loop-telefonen", glucose: 65, rules: rules, now: minutes(1))
        let episode = state.open(.low)!
        XCTAssertTrue(CareAlertText.confirmedHereTitle(episode, unit: .milligramsPerDeciliter).contains("65"))
        let body = CareAlertText.confirmedHereBody(episode, notified: ["Julia"])
        XCTAssertTrue(body.contains("Julia"), body)
        XCTAssertTrue(body.contains(CareAlertText.clock(episode.quietUntil!)), body)
    }

    func testAlarmIsReadAsCritical() throws {
        let choice = try JSONDecoder().decode(CareAlertChoice.self, from: Data(#"{"day":"alarm","night":"sound"}"#.utf8))
        XCTAssertEqual(choice, CareAlertChoice(day: .critical, night: .sound))
        XCTAssertEqual(CareAlertChoice.decode(["day": "alarm", "night": "off"], kind: .low), CareAlertChoice(day: .critical, night: .off))
    }

    func testLegacySoundForAnOlderLoop() {
        XCTAssertEqual(CareAlertChoice(day: .critical, night: .sound).legacySound, .always)
        XCTAssertEqual(CareAlertChoice(day: .sound, night: .silent).legacySound, .day)
        XCTAssertEqual(CareAlertChoice(day: .silent, night: .critical).legacySound, .never)
        XCTAssertFalse(CareAlertChoice(.off).receive)
    }

    // MARK: - Falling fast

    /// Readings every five minutes ending at `at`, falling `perFive` mg/dL each step to `mgdl`.
    private func falling(at: Date, mgdl: Double, perFive: Double) -> CareAlerts.Input {
        let readings = (0..<12).reversed().map { i in CareAlerts.Reading(date: at.addingTimeInterval(-Double(i) * 300), mgdl: mgdl + Double(i) * perFive) }
        return CareAlerts.Input(readings: readings, lastLoop: at, pumpFailure: nil, pumpChecked: true)
    }

    func testFallingFastOnceAndQuietWhileLow() {
        var state = CareAlertState()
        var events: [CareAlertEvent]
        // 15 mg/dL every five minutes = 3 a minute, at 8 mmol/L.
        (state, events) = CareAlerts.tick(state, input: falling(at: minutes(0), mgdl: 144, perFive: 15), rules: rules, now: minutes(0))
        XCTAssertEqual(fired(events).map(\.0), [.fallingFast])
        (state, events) = CareAlerts.tick(state, input: falling(at: minutes(5), mgdl: 129, perFive: 15), rules: rules, now: minutes(5))
        XCTAssertTrue(fired(events).isEmpty, "once per fall")
        // Slows down: over.
        (state, events) = CareAlerts.tick(state, input: falling(at: minutes(10), mgdl: 125, perFive: 2), rules: rules, now: minutes(10))
        XCTAssertNil(state.open(.fallingFast))

        // Too slow, or too high up, does nothing.
        var quiet = CareAlertState()
        (quiet, events) = CareAlerts.tick(quiet, input: falling(at: minutes(0), mgdl: 144, perFive: 8), rules: rules, now: minutes(0))
        XCTAssertTrue(fired(events).isEmpty)
        (quiet, events) = CareAlerts.tick(quiet, input: falling(at: minutes(0), mgdl: 230, perFive: 15), rules: rules, now: minutes(0))
        XCTAssertTrue(fired(events).isEmpty, "only under 10 mmol/L by default")

        // While a low is open it stays quiet.
        var low = CareAlertState()
        (low, events) = CareAlerts.tick(low, input: falling(at: minutes(0), mgdl: 66, perFive: 15), rules: rules, now: minutes(0))
        XCTAssertEqual(fired(events).map(\.0), [.low])
    }

    func testFallingFastRuleLimits() {
        let rule = CareAlertRule(kind: .fallingFast, isOn: true, threshold: 50, delay: 20, repeat: 2, quiet: 1, rate: 9).clamped()
        XCTAssertEqual(rule.threshold, 100)
        XCTAssertEqual(rule.rate, 4)
        XCTAssertEqual(rule.delay, 0)
        XCTAssertEqual(rule.repeat, 5)
        XCTAssertNil(CareAlertRule.standard(.high).clamped().rate)
        // A rule list with a kind this Loop doesn't know keeps the rest.
        let data = Data(#"[{"kind":"somethingNew","isOn":true,"threshold":1,"delay":0,"repeat":0,"quiet":5},{"kind":"fallingFast","isOn":true,"threshold":180,"delay":0,"repeat":0,"quiet":60,"rate":2}]"#.utf8)
        XCTAssertEqual(CareAlertRule.decodeList(data).map(\.kind), [.fallingFast])
    }

    func testReminderSaysWhoConfirmed() {
        var state = CareAlertState()
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 66), rules: rules, now: minutes(0))
        (state, _) = CareAlerts.acknowledge(state, id: state.open(.low)!.id, by: "Julia", glucose: 66, rules: rules, now: minutes(1))
        var events: [CareAlertEvent]
        (state, events) = CareAlerts.tick(state, input: input(at: minutes(10), mgdl: 56), rules: rules, now: minutes(10))
        guard case let .fire(episode, .worse) = events.first else { return XCTFail("expected worse") }
        XCTAssertEqual(episode.lastAckBy, "Julia")
        let body = CareAlertText.body(episode, reason: .worse, rule: .standard(.low), unit: .milligramsPerDeciliter)
        XCTAssertTrue(body.contains("Julia"), body)
    }

    // MARK: - LoopFollow

    func testKeyMatchesLoopFollow() {
        // The same vector is in LoopFollow's tests.
        let key = CareAlertCrypto.key(secret: "JBSWY3DPEHPK3PXP")
        let hex = key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "39663f0628aa9e17e51192a8cbdab605840acc05336edabd6f2434ccb4fb9f17")
    }

    func testOpensWhatLoopFollowSealed() throws {
        // Sealed by LoopFollow's test with nonce 00…0b.
        let combined = try XCTUnwrap(Data(base64Encoded: "AAECAwQFBgcICQoLxugaMX4wpIvb7L9QFmA9W1ZgDysYhF1kNP9eYO7kTVcsPM3eMYs="))
        let opened = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: CareAlertCrypto.key(secret: "JBSWY3DPEHPK3PXP"))
        XCTAssertEqual(String(decoding: opened, as: UTF8.self), #"{"device_token":"abc"}"#)
    }

    func testSubscriptionIsReadAndDecrypted() throws {
        let address = CareAlertPushAddress(productionEnvironment: true, deviceToken: "abc", bundleId: "com.example.LoopFollow", teamId: "TEAM", keyId: "KEY", apnsKey: "pem")
        let sealed = try CareAlertCrypto.seal(address, secret: "JBSWY3DPEHPK3PXP")
        let document: [String: Any] = [
            "_id": "a1e75b000000000000000001",
            "type": "loopAlertSubscription",
            "version": 1,
            "person": "Julia",
            "night": ["start": 1320, "end": 420],
            "delivery": ["high": ["receive": true, "sound": "day"], "low": ["receive": false, "sound": "always"]],
            "push": sealed,
        ]
        let subscriber = try XCTUnwrap(CareAlertNightscout.subscriber(from: document, secret: "JBSWY3DPEHPK3PXP"))
        XCTAssertEqual(subscriber.delivery.person, "Julia")
        XCTAssertEqual(subscriber.address, address)
        XCTAssertFalse(subscriber.delivery.choice(.low).receive)
        XCTAssertEqual(subscriber.delivery.choice(.high), CareAlertChoice(day: .sound, night: .silent))
        XCTAssertEqual(subscriber.delivery.choice(.urgentLow), CareAlertChoice(.critical), "a kind it does not mention gets a parent's default")

        // Version 2 says day and night.
        var v2 = document
        v2["delivery"] = ["fallingFast": ["day": "sound", "night": "off", "receive": true, "sound": "day"], "mystery": ["day": "alarm", "night": "alarm"]]
        let newer = try XCTUnwrap(CareAlertNightscout.subscriber(from: v2, secret: nil))
        XCTAssertEqual(newer.delivery.choice(.fallingFast), CareAlertChoice(day: .sound, night: .off))

        let wrongSecret = try XCTUnwrap(CareAlertNightscout.subscriber(from: document, secret: "OTHER"))
        XCTAssertNil(wrongSecret.address)
        XCTAssertNil(CareAlertNightscout.subscriber(from: ["_id": "x", "type": "food"], secret: nil))
    }

    func testAckAndSettingsTreatments() {
        let ack = CareAlertNightscout.ack(from: ["_id": "t1", "eventType": "Alert Ack", "alertID": "low-1795000000", "kind": "low", "by": "Julia"])
        XCTAssertEqual(ack, CareAlertNightscout.Ack(treatmentID: "t1", alertID: "low-1795000000", by: "Julia"))
        let change = CareAlertNightscout.settings(from: [
            "_id": "t2", "eventType": "Alert Settings", "created_at": "2026-12-01T13:00:00.000Z", "by": "Julia",
            "rules": [["kind": "high", "isOn": true, "threshold": 270, "delay": 45, "repeat": 30, "quiet": 180]],
        ])
        XCTAssertEqual(change?.rules.first?.threshold, 270)
        XCTAssertEqual(change?.rules.first?.delay, 45)
    }

    /// What LoopFollow can change besides the rules: the switch for everyone, how the Loop phone
    /// itself wants each kind, and the Loop phone's mute.
    func testSettingsForTheLoopPhoneFromLoopFollow() throws {
        let now = minutes(0)
        let change = try XCTUnwrap(CareAlertNightscout.settings(from: [
            "_id": "t3", "eventType": "Alert Settings", "created_at": CareAlertNightscout.dateString(now), "by": "Julia",
            "enabled": true,
            "loopPhone": ["night": ["start": 1260, "end": 390], "delivery": ["high": ["day": "off", "night": "off"], "low": ["day": "sound", "night": "silent"], "mystery": ["day": "sound", "night": "sound"]]],
            "loopPhoneMute": ["on": true, "until": CareAlertNightscout.dateString(minutes(180))],
        ], now: now))
        XCTAssertTrue(change.rules.isEmpty)
        XCTAssertEqual(change.enabled, true)
        XCTAssertEqual(change.night, CareAlertNight(start: 1260, end: 390))
        XCTAssertEqual(change.choices, [.high: CareAlertChoice(.off), .low: CareAlertChoice(day: .sound, night: .silent)])
        XCTAssertEqual(change.mute, .on(until: CareAlertNightscout.date(CareAlertNightscout.dateString(minutes(180)))))

        func mute(_ value: [String: Any]) -> CareAlertNightscout.SettingsChange.Mute? {
            CareAlertNightscout.settings(from: ["_id": "t4", "created_at": CareAlertNightscout.dateString(now), "loopPhoneMute": value], now: now)?.mute
        }
        XCTAssertEqual(mute(["on": true]), .on(until: nil))
        XCTAssertEqual(mute(["on": false]), .off)
        // An end that has passed or can't be read mutes nothing, never for ever.
        XCTAssertNil(mute(["on": true, "until": CareAlertNightscout.dateString(minutes(-5))]))
        XCTAssertNil(mute(["on": true, "until": "kl. fem"]))
        // Nothing to change, or rules that are no list: no change, and no crash.
        XCTAssertNil(CareAlertNightscout.settings(from: ["_id": "t5", "eventType": "Alert Settings", "by": "Julia"], now: now))
        XCTAssertNil(CareAlertNightscout.settings(from: ["_id": "t6", "rules": "alle"], now: now))
        XCTAssertNil(CareAlertNightscout.settings(from: ["_id": "t7", "loopPhone": ["night": ["start": 2000, "end": 30]]], now: now))
    }

    func testAMutedLoopPhoneGetsNothingButALowNobodyElseHears() {
        let now = minutes(0)
        let muted = CareAlertMute(since: minutes(-10), until: minutes(60), by: "Julia")
        func level(_ kind: CareAlertKind, _ chosen: CareAlertLevel, mute: CareAlertMute?, followers: [CareAlertLevel], at date: Date? = nil) -> CareAlertLevel {
            CareAlertMute.loopPhoneLevel(kind, chosen: chosen, mute: mute, followers: followers, at: date ?? now)
        }
        XCTAssertEqual(level(.high, .sound, mute: nil, followers: [.sound]), .sound)
        XCTAssertEqual(level(.high, .sound, mute: muted, followers: [.sound]), .off)
        XCTAssertEqual(level(.low, .critical, mute: muted, followers: [.critical]), .off)
        // A high may be missed by everyone; a low may not.
        XCTAssertEqual(level(.high, .sound, mute: muted, followers: []), .off)
        XCTAssertEqual(level(.low, .critical, mute: muted, followers: []), .critical)
        XCTAssertEqual(level(.urgentLow, .critical, mute: muted, followers: [.silent, .off]), .critical)
        // Over when its time has come; without an end it lasts until turned on.
        XCTAssertEqual(level(.high, .sound, mute: muted, followers: [.sound], at: minutes(61)), .sound)
        XCTAssertTrue(CareAlertMute(since: now, until: nil, by: nil).isActive(at: minutes(60 * 24 * 30)))
    }

    func testStateDocumentSaysWhatCanBeChangedFromLoopFollowAndTheMute() throws {
        let muted = CareAlertMute(since: minutes(0), until: minutes(60), by: "Julia")
        var document = try CareAlertNightscout.stateDocument(enabled: true, rules: rules, loopPhone: .loopPhoneStandard, mute: muted, state: CareAlertState(), subscribers: [], now: minutes(2))
        XCTAssertEqual(document["remote"] as? [String], ["rules", "enabled", "loopPhone", "mute", "pod"])
        let mute = try XCTUnwrap(document["loopPhoneMute"] as? [String: Any])
        XCTAssertEqual(mute["until"] as? String, CareAlertNightscout.dateString(minutes(60)))
        XCTAssertEqual(mute["by"] as? String, "Julia")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: document))
        // Not muted, or the mute is over: null.
        document = try CareAlertNightscout.stateDocument(enabled: true, rules: rules, loopPhone: .loopPhoneStandard, mute: muted, state: CareAlertState(), subscribers: [], now: minutes(61))
        XCTAssertTrue(document["loopPhoneMute"] is NSNull)
        document = try CareAlertNightscout.stateDocument(enabled: true, rules: rules, loopPhone: .loopPhoneStandard, state: CareAlertState(), subscribers: [], now: minutes(2))
        XCTAssertTrue(document["loopPhoneMute"] is NSNull)
    }

    func testStateDocument() throws {
        var state = CareAlertState()
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 65), rules: rules, now: minutes(0))
        (state, _) = CareAlerts.acknowledge(state, id: state.open(.low)!.id, by: "Julia", glucose: 65, rules: rules, now: minutes(1))
        let document = try CareAlertNightscout.stateDocument(enabled: true, rules: rules, loopPhone: .loopPhoneStandard, state: state, subscribers: [], now: minutes(2))
        XCTAssertEqual(document["_id"] as? String, "6c6f6f70616c657274733031")
        XCTAssertEqual(document["enabled"] as? Bool, true)
        XCTAssertEqual((document["rules"] as? [[String: Any]])?.count, 6)
        XCTAssertEqual((document["rules"] as? [[String: Any]])?.first { $0["kind"] as? String == "fallingFast" }?["rate"] as? Double, 3)
        let episode = try XCTUnwrap((document["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(episode["kind"] as? String, "low")
        XCTAssertEqual(episode["ackBy"] as? String, "Julia")
        XCTAssertTrue(episode["endedAt"] is NSNull)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: document))
        let loopPhone = try XCTUnwrap(document["loopPhone"] as? [String: Any])
        XCTAssertNotNil((loopPhone["delivery"] as? [String: Any])?["low"])
    }

    func testPushPayload() {
        let silent = CareAlertPusher.payload(.init(kind: .low, episodeID: "low-1", state: "firing", title: "Lavt: 3,6", body: "Under 3,9.", level: .silent, by: nil))
        let aps = silent["aps"] as? [String: Any]
        XCTAssertNil(aps?["sound"])
        XCTAssertEqual(aps?["interruption-level"] as? String, "time-sensitive")
        XCTAssertEqual(aps?["content-available"] as? Int, 1)
        XCTAssertEqual((silent["loopAlert"] as? [String: Any])?["state"] as? String, "firing")
        XCTAssertEqual((silent["loopAlert"] as? [String: Any])?["level"] as? String, "silent")

        let critical = CareAlertPusher.payload(.init(kind: .urgentLow, episodeID: "u-1", state: "firing", title: "Kritisk lavt: 2,8", body: "Gi raske karbo nå.", level: .critical, by: nil))
        let criticalAps = critical["aps"] as? [String: Any]
        XCTAssertEqual(criticalAps?["interruption-level"] as? String, "critical")
        let sound = criticalAps?["sound"] as? [String: Any]
        XCTAssertEqual(sound?["critical"] as? Int, 1)
        XCTAssertEqual(sound?["name"] as? String, "loop-urgent-low.caf")
        XCTAssertEqual((critical["loopAlert"] as? [String: Any])?["level"] as? String, "critical")
        let loud = CareAlertPusher.payload(.init(kind: .low, episodeID: "l-1", state: "firing", title: "Lavt", body: "", level: .sound, by: nil))
        XCTAssertEqual((loud["aps"] as? [String: Any])?["sound"] as? String, "loop-low.caf")

        let seen = CareAlertPusher.payload(.init(kind: .low, episodeID: "low-1", state: "acknowledged", title: "✓", body: "", level: nil, by: "Julia"))
        XCTAssertEqual((seen["aps"] as? [String: Any])?["interruption-level"] as? String, "passive")
        XCTAssertNil((seen["loopAlert"] as? [String: Any])?["level"])
    }

    func testEverySoundFileIsInTheApp() {
        for kind in CareAlertKind.allCases {
            let name = (kind.soundFile as NSString).deletingPathExtension
            XCTAssertNotNil(Bundle(for: CareAlertManager.self).url(forResource: name, withExtension: "caf") ?? Bundle.main.url(forResource: name, withExtension: "caf"), kind.soundFile)
        }
    }

    func testJWTIsSignedWithAP8Key() throws {
        let key = P256.Signing.PrivateKey()
        let jwt = try CareAlertPusher.makeJWT(keyID: "KEY", teamID: "TEAM", key: key.pemRepresentation, now: start)
        let parts = jwt.split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        func decode(_ part: Substring) -> Data {
            var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while text.count % 4 != 0 { text += "=" }
            return Data(base64Encoded: text)!
        }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2]))
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)))
        // A key pasted without its header lines, as LoopFollow may keep it.
        let bare = key.pemRepresentation.split(separator: "\n").filter { !$0.contains("-----") }.joined()
        XCTAssertNoThrow(try CareAlertPusher.makeJWT(keyID: "KEY", teamID: "TEAM", key: bare, now: start))
    }
}
