//
//  PodExpiryTests.swift
//  LoopTests
//
//  An expired pod that still delivers: what Loop reads from the pump manager's saved state, what
//  the banner on Home says, and what LoopFollow gets.
//

import XCTest
@testable import Loop

final class PodExpiryTests: XCTestCase {
    private let expiresAt = Date(timeIntervalSince1970: 1_795_000_040)

    private func hours(_ hours: Double) -> Date { expiresAt.addingTimeInterval(hours * 3600) }

    /// OmnipodKit's saved state as far as it is read: the pod's times, its alert slots, and the
    /// alerts Loop was told about and the pod has not had confirmed.
    private func state(slots: UInt8 = 0, open: [String] = [], silenced: Bool = false, fault: Bool = false, expiresAt: Date? = nil) -> [String: Any] {
        var pod: [String: Any] = ["alerts": slots, "expiresAt": expiresAt ?? self.expiresAt, "activatedAt": (expiresAt ?? self.expiresAt).addingTimeInterval(-72 * 3600)]
        if fault { pod["fault"] = ["faultEventCode": 28] }
        return ["podState": pod, "activeAlerts": open.map { ["identifier": $0, "slot": 7] }, "silencePod": silenced]
    }

    // MARK: - Reading the pod

    func testOnlyAPodBetween72And80HoursCounts() throws {
        XCTAssertNil(PodExpiry.read(pumpManagerState: state(), now: hours(-0.1)))
        let pod = try XCTUnwrap(PodExpiry.read(pumpManagerState: state(), now: hours(0)))
        XCTAssertEqual(pod.expiredAt, expiresAt)
        XCTAssertEqual(pod.stopsAt, hours(8))
        XCTAssertEqual(pod.lastHourAt, hours(7))
        XCTAssertFalse(pod.isBeeping)
        XCTAssertNotNil(PodExpiry.read(pumpManagerState: state(), now: hours(7.99)))
        XCTAssertNil(PodExpiry.read(pumpManagerState: state(), now: hours(8)))
        // Another pump, no pod, or a pod that has stopped with a fault.
        XCTAssertNil(PodExpiry.read(pumpManagerState: nil, now: hours(1)))
        XCTAssertNil(PodExpiry.read(pumpManagerState: ["pumpModel": "723"], now: hours(1)))
        XCTAssertNil(PodExpiry.read(pumpManagerState: state(fault: true), now: hours(1)))
    }

    func testThePodBeepsWhileAnExpiryAlertIsOpen() throws {
        // Told by the pod's alert slots (7: expired, 2: stops in an hour), or by the alert Loop holds.
        XCTAssertEqual(PodExpiry.read(pumpManagerState: state(slots: 1 << 7), now: hours(1))?.beepingAlerts, ["podExpiring"])
        XCTAssertEqual(PodExpiry.read(pumpManagerState: state(slots: 1 << 2), now: hours(7.2))?.beepingAlerts, ["podExpireImminent"])
        XCTAssertEqual(PodExpiry.read(pumpManagerState: state(open: ["podExpiring"]), now: hours(1))?.beepingAlerts, ["podExpiring"])
        XCTAssertEqual(PodExpiry.read(pumpManagerState: state(slots: 1 << 7 | 1 << 2, open: ["podExpireImminent"]), now: hours(7.2))?.beepingAlerts, ["podExpiring", "podExpireImminent"])
        // As the dictionary comes back from a property list.
        var saved = state()
        saved["podState"] = ["alerts": NSNumber(value: 128), "expiresAt": expiresAt]
        XCTAssertEqual(PodExpiry.read(pumpManagerState: saved, now: hours(1))?.isBeeping, true)
        // Other pod alerts (low reservoir is slot 4) are not this banner's.
        XCTAssertEqual(PodExpiry.read(pumpManagerState: state(slots: 1 << 4, open: ["lowReservoir"]), now: hours(1))?.isBeeping, false)
        // "Silence Pod" is on: the alerts make no sound.
        XCTAssertEqual(PodExpiry.read(pumpManagerState: state(slots: 1 << 7, open: ["podExpiring"], silenced: true), now: hours(1))?.isBeeping, false)
    }

    // MARK: - The banner

    private func pod(beeping: [String] = []) -> PodExpiry {
        PodExpiry(expiredAt: expiresAt, stopsAt: hours(8), beepingAlerts: beeping)
    }

    func testTheBannerIsThereWhileThePodStillWorks() {
        XCTAssertNil(PodExpiryBanner.make(pod: nil, quiet: nil, failedAt: nil, isWorking: false, now: hours(1)))
        XCTAssertNil(PodExpiryBanner.make(pod: pod(), quiet: nil, failedAt: nil, isWorking: false, now: hours(-1)))
        XCTAssertNil(PodExpiryBanner.make(pod: pod(), quiet: nil, failedAt: nil, isWorking: false, now: hours(8)))
        let banner = PodExpiryBanner.make(pod: pod(), quiet: nil, failedAt: nil, isWorking: false, now: hours(1))
        XCTAssertEqual(banner, PodExpiryBanner(stopsAt: hours(8), lastHourAt: hours(7), isLastHour: false, state: .quiet(nil)))
        XCTAssertEqual(banner?.showsButton, false)
    }

    func testTheButtonIsThereWhileThePodBeeps() {
        let beeping = PodExpiryBanner.make(pod: pod(beeping: ["podExpiring"]), quiet: nil, failedAt: nil, isWorking: false, now: hours(1))
        XCTAssertEqual(beeping?.state, .beeping)
        XCTAssertEqual(beeping?.showsButton, true)
        // While Loop talks to the pod there is nothing to press.
        let working = PodExpiryBanner.make(pod: pod(beeping: ["podExpiring"]), quiet: nil, failedAt: nil, isWorking: true, now: hours(1))
        XCTAssertEqual(working?.state, .working)
        XCTAssertEqual(working?.showsButton, false)
        // The pod was not reached: say so, and the button is back.
        let failed = PodExpiryBanner.make(pod: pod(beeping: ["podExpiring"]), quiet: nil, failedAt: hours(1), isWorking: false, now: hours(1.1))
        XCTAssertEqual(failed?.state, .failed)
        XCTAssertEqual(failed?.showsButton, true)
        // A failure with an earlier pod says nothing about this one.
        let earlier = PodExpiryBanner.make(pod: pod(beeping: ["podExpiring"]), quiet: nil, failedAt: hours(-70), isWorking: false, now: hours(1))
        XCTAssertEqual(earlier?.state, .beeping)
    }

    func testStoppedSaysWhenAndByWhomAndTheLastHourBeepsAgain() {
        let quiet = PodQuiet(at: hours(1), by: "Julia")
        let stopped = PodExpiryBanner.make(pod: pod(), quiet: quiet, failedAt: nil, isWorking: false, now: hours(2))
        XCTAssertEqual(stopped?.state, .quiet(quiet))
        XCTAssertEqual(stopped?.isLastHour, false)
        // What was stopped on an earlier pod is not shown for this one.
        let earlier = PodExpiryBanner.make(pod: pod(), quiet: PodQuiet(at: hours(-71), by: "Julia"), failedAt: nil, isWorking: false, now: hours(2))
        XCTAssertEqual(earlier?.state, .quiet(nil))
        // The last hour has an alert of its own: the button is back although it was stopped before.
        let lastHour = PodExpiryBanner.make(pod: pod(beeping: ["podExpireImminent"]), quiet: quiet, failedAt: nil, isWorking: false, now: hours(7.1))
        XCTAssertEqual(lastHour?.state, .beeping)
        XCTAssertEqual(lastHour?.isLastHour, true)
        XCTAssertEqual(lastHour?.showsButton, true)
    }

    func testEveryStateHasItsWords() throws {
        func banner(_ state: PodExpiryBanner.State, lastHour: Bool = false) -> PodExpiryBanner {
            PodExpiryBanner(stopsAt: hours(8), lastHourAt: hours(7), isLastHour: lastHour, state: state)
        }
        let stops = PodExpiryText.time(hours(8))
        XCTAssertTrue(PodExpiryText.detail(banner(.beeping)).contains(stops))
        XCTAssertTrue(PodExpiryText.title(banner(.beeping, lastHour: true)).contains(stops))
        XCTAssertNotEqual(PodExpiryText.title(banner(.beeping)), PodExpiryText.title(banner(.quiet(nil))))
        XCTAssertNotEqual(PodExpiryText.beeping(banner(.beeping)), PodExpiryText.beeping(banner(.beeping, lastHour: true)))
        XCTAssertNotNil(PodExpiryText.beeping(banner(.working)))
        XCTAssertNotNil(PodExpiryText.beeping(banner(.failed)))
        // Nothing is claimed about the beeping when Loop does not know it was stopped.
        XCTAssertNil(PodExpiryText.beeping(banner(.quiet(nil))))
        let byJulia = try XCTUnwrap(PodExpiryText.beeping(banner(.quiet(PodQuiet(at: hours(1), by: "Julia")))))
        XCTAssertTrue(byJulia.contains("Julia"))
        XCTAssertTrue(byJulia.contains(PodExpiryText.time(hours(1))))
        XCTAssertTrue(byJulia.contains(PodExpiryText.time(hours(7))))
        let here = try XCTUnwrap(PodExpiryText.beeping(banner(.quiet(PodQuiet(at: hours(1), by: PodQuiet.here)))))
        XCTAssertFalse(here.contains(PodQuiet.here))
        // In the last hour: when the pod stops for good.
        XCTAssertTrue(try XCTUnwrap(PodExpiryText.beeping(banner(.quiet(nil), lastHour: true))).contains(stops))
    }

    // MARK: - LoopFollow

    func testWhatLoopFollowGetsAboutThePod() throws {
        let beeping = PodExpiryManager.document(pod: pod(beeping: ["podExpiring"]), quiet: nil, failedAt: hours(0.5))
        // Whole minutes: the pod's own small clock corrections are not a change to upload.
        XCTAssertEqual(beeping["expiredAt"] as? String, CareAlertNightscout.dateString(expiresAt.addingTimeInterval(-20)))
        XCTAssertEqual(beeping["stopsAt"] as? String, CareAlertNightscout.dateString(hours(8).addingTimeInterval(-20)))
        XCTAssertEqual(beeping["beeping"] as? Bool, true)
        XCTAssertTrue(beeping["quietAt"] is NSNull)
        XCTAssertTrue(beeping["quietBy"] is NSNull)
        XCTAssertEqual(beeping["failedAt"] as? String, CareAlertNightscout.dateString(hours(0.5)))
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: beeping))

        let stopped = PodExpiryManager.document(pod: pod(), quiet: PodQuiet(at: hours(1), by: "Julia"), failedAt: nil)
        XCTAssertEqual(stopped["beeping"] as? Bool, false)
        XCTAssertEqual(stopped["quietAt"] as? String, CareAlertNightscout.dateString(hours(1)))
        XCTAssertEqual(stopped["quietBy"] as? String, "Julia")
        XCTAssertTrue(stopped["failedAt"] is NSNull)
        // Nothing from an earlier pod.
        let earlier = PodExpiryManager.document(pod: pod(), quiet: PodQuiet(at: hours(-71), by: "Julia"), failedAt: hours(-70))
        XCTAssertTrue(earlier["quietAt"] is NSNull)
        XCTAssertTrue(earlier["failedAt"] is NSNull)
    }

    func testTheStateDocumentCarriesThePodAndSaysLoopTakesTheRequest() throws {
        let rules = CareAlertRule.standardRules
        var document = try CareAlertNightscout.stateDocument(enabled: false, rules: rules, loopPhone: .loopPhoneStandard, state: CareAlertState(), subscribers: [], now: hours(1))
        XCTAssertTrue(document["pod"] is NSNull)
        XCTAssertEqual((document["remote"] as? [String])?.contains("pod"), true)
        let pod = PodExpiryManager.document(pod: pod(beeping: ["podExpiring"]), quiet: nil, failedAt: nil)
        document = try CareAlertNightscout.stateDocument(enabled: false, rules: rules, loopPhone: .loopPhoneStandard, pod: pod, state: CareAlertState(), subscribers: [], now: hours(1))
        XCTAssertEqual((document["pod"] as? [String: Any])?["beeping"] as? Bool, true)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: document))
    }

    func testLoopFollowAsksLoopToStopTheBeeping() throws {
        let change = try XCTUnwrap(CareAlertNightscout.settings(from: [
            "_id": "t9", "eventType": "Alert Settings", "created_at": CareAlertNightscout.dateString(hours(1)), "by": "Julia", "podQuiet": true,
        ], now: hours(1)))
        XCTAssertTrue(change.podQuiet)
        XCTAssertEqual(change.by, "Julia")
        XCTAssertTrue(change.rules.isEmpty)
        XCTAssertNil(change.mute)
        // Anything but true asks for nothing.
        XCTAssertNil(CareAlertNightscout.settings(from: ["_id": "t10", "eventType": "Alert Settings", "podQuiet": false], now: hours(1)))
        XCTAssertNil(CareAlertNightscout.settings(from: ["_id": "t11", "eventType": "Alert Settings", "podQuiet": "yes"], now: hours(1)))
    }
}
