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
        XCTAssertFalse(delivery.makesSound(.low, at: at(23), calendar: calendar))
        XCTAssertTrue(delivery.makesSound(.low, at: at(12), calendar: calendar))
        delivery.choices[.low] = CareAlertChoice(receive: true, sound: .always)
        XCTAssertTrue(delivery.makesSound(.low, at: at(23), calendar: calendar))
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
        XCTAssertEqual(subscriber.delivery.choice(.high).sound, .day)
        XCTAssertTrue(subscriber.delivery.choice(.urgentLow).receive, "a kind it does not mention is received")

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

    func testStateDocument() throws {
        var state = CareAlertState()
        (state, _) = CareAlerts.tick(state, input: input(at: minutes(0), mgdl: 65), rules: rules, now: minutes(0))
        (state, _) = CareAlerts.acknowledge(state, id: state.open(.low)!.id, by: "Julia", glucose: 65, rules: rules, now: minutes(1))
        let document = try CareAlertNightscout.stateDocument(enabled: true, rules: rules, loopPhone: .loopPhoneStandard, state: state, subscribers: [], now: minutes(2))
        XCTAssertEqual(document["_id"] as? String, "6c6f6f70616c657274733031")
        XCTAssertEqual(document["enabled"] as? Bool, true)
        XCTAssertEqual((document["rules"] as? [[String: Any]])?.count, 5)
        let episode = try XCTUnwrap((document["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(episode["kind"] as? String, "low")
        XCTAssertEqual(episode["ackBy"] as? String, "Julia")
        XCTAssertTrue(episode["endedAt"] is NSNull)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: document))
        let loopPhone = try XCTUnwrap(document["loopPhone"] as? [String: Any])
        XCTAssertNotNil((loopPhone["delivery"] as? [String: Any])?["low"])
    }

    func testPushPayload() {
        let payload = CareAlertPusher.payload(.init(kind: .low, episodeID: "low-1", state: "firing", title: "Lavt: 3,6", body: "Under 3,9.", sound: false, passive: false, by: nil))
        let aps = payload["aps"] as? [String: Any]
        XCTAssertNil(aps?["sound"])
        XCTAssertEqual(aps?["interruption-level"] as? String, "time-sensitive")
        XCTAssertEqual((payload["loopAlert"] as? [String: Any])?["state"] as? String, "firing")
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
