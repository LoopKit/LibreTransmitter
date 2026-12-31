//
//  SensorStartTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation
import XCTest
@testable import LibreTransmitter

/// Deciding whether a scan may start a sensor, and the Gen 2 NFC exchange that starts one.
/// The pairing tests run a whole pairing against a fake sensor, as Libre2Gen2Tests does for the
/// stream: the fake reproduces the challenge and the replies, computed with the same keys, so the
/// commands the app sends can be read off it.
final class SensorStartTests: XCTestCase {

    private let defaults = UserDefaults.standard
    private var savedDefaults: [String: Any] = [:]
    /// The pairing reads the sensor in use and a start that was sent from the defaults
    private let defaultsKeys = ["com.loopkit.libre2.startedSensor", "com.loopkit.libre2sensor-currentSensorUid",
                                "com.loopkit.libre2uid"]

    override func setUp() {
        super.setUp()
        for key in defaultsKeys {
            savedDefaults[key] = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in defaultsKeys {
            defaults.set(savedDefaults[key], forKey: key)
        }
        super.tearDown()
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let uidA = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
    private let uidB = Data([0x12, 0x34, 0x56, 0x00, 0x00, 0xa0, 0x07, 0xe0])
    /// A first-generation EU Libre 2
    private let gen1EU = Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00])

    private func decide(_ purpose: SensorScanPurpose = .connect,
                        uid: Data? = nil,
                        patchInfo: Data? = nil,
                        memoryIsValid: Bool = true,
                        state: SensorState = .notYetStarted,
                        currentUID: Data? = nil,
                        startedSensor: StartedSensor? = nil,
                        startingAllowed: Bool = true,
                        now: Date? = nil) -> SensorScanDecision {
        SensorScanPlan.decide(purpose: purpose, uid: uid ?? uidA, patchInfo: patchInfo ?? gen1EU,
                              memoryIsValid: memoryIsValid, state: state, currentUID: currentUID,
                              startedSensor: startedSensor, startingAllowed: startingAllowed, now: now ?? self.now)
    }

    private func started(_ uid: Data? = nil, status: StartedSensor.Status = .startSent,
                         startDate: Date? = nil) -> StartedSensor {
        StartedSensor(uid: uid ?? uidA, patchInfo: gen1EU, serial: "M00009DHCR", maxWearMinutes: 20_160,
                      startDate: startDate ?? now, status: status)
    }

    // MARK: - What a scan is allowed to do

    func testAUidOrPatchInfoOfTheWrongLengthIsUnreadable() {
        for length in [0, 5, 7] {
            let patchInfo = Data(repeating: 0x30, count: length)
            XCTAssertEqual(decide(patchInfo: patchInfo), .stop(.unreadable), "patch info of \(length) bytes")
            XCTAssertEqual(decide(.startOnly, patchInfo: patchInfo), .stop(.unreadable), "patch info of \(length) bytes")
        }
        for length in [6, 8] {
            let patchInfo = length == 6 ? gen1EU : gen1EU + Data([0x00, 0x00])
            XCTAssertEqual(decide(patchInfo: patchInfo), .startAndPair, "patch info of \(length) bytes")
        }
        for count in [0, 7, 9] {
            let uid = Data(repeating: 0x01, count: count)
            XCTAssertEqual(decide(uid: uid), .stop(.unreadable), "uid of \(count) bytes")
            XCTAssertEqual(decide(.startOnly, uid: uid), .stop(.unreadable), "uid of \(count) bytes")
        }
    }

    func testASensorThatIsNotAFamilyThreeLibre2IsUnsupported() {
        // The family is the high nibble of byte 2, and only family 3 is a Libre 2: Libre 1, the
        // US 14 day sensor and Libre Sense are read as one of those whatever the first byte says.
        let versions: [UInt8] = [0, 3, 9, 15]
        for family in UInt8(0)...UInt8(15) where family != 3 {
            for version in versions {
                let patchInfo = Data([0x9D, 0x08, family << 4 | version, 0x01, 0x00, 0x00])
                XCTAssertEqual(decide(patchInfo: patchInfo), .stop(.unsupported), patchInfo.hexEncodedString())
            }
        }
        XCTAssertEqual(decide(patchInfo: Data([0xDF, 0x00, 0x00, 0x01, 0x00, 0x00])), .stop(.unsupported), "Libre 1")
        XCTAssertEqual(decide(patchInfo: Data([0xE5, 0x00, 0x03, 0x02, 0x00, 0x00])), .stop(.unsupported), "US 14 day")
        XCTAssertEqual(decide(patchInfo: Data([0x76, 0x0E, 0x70, 0x01, 0x00, 0x00])), .stop(.unsupported), "Libre Sense")
        XCTAssertEqual(decide(patchInfo: Data([0x76, 0x0E, 0x74, 0x01, 0x00, 0x00])), .stop(.unsupported), "Libre Sense, Gen 2")
    }

    func testEveryListedPatchInfoDecidesTheSameWayForBothPurposes() {
        let supported: [(String, Data)] = [
            ("Gen 1 EU", Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00])),
            ("Gen 1 EU, another first byte", Data([0xC5, 0x08, 0x30, 0x01, 0x00, 0x00])),
            // For a first-generation sensor the region and the first byte carry no meaning: byte 2
            // alone says Libre 2 (see SensorType), which is the rule pairing uses for this generation.
            ("Gen 1 US", Data([0x76, 0x0E, 0x30, 0x02, 0x00, 0x00])),
            ("Gen 2", Data([0x2B, 0x0A, 0x39, 0x08, 0x00, 0x00])),
            ("Gen 2 US", Data([0x2B, 0x0A, 0x39, 0x02, 0x00, 0x00])),
            ("Libre 2 Plus Gen 2", Data([0x2C, 0x0A, 0x3A, 0x02, 0x00, 0x00])),
            ("Gen 1 EU, 8 byte patch info", Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00, 0x00, 0x00])),
        ]
        for (name, patchInfo) in supported {
            XCTAssertEqual(decide(patchInfo: patchInfo), .startAndPair, name)
            XCTAssertEqual(decide(.startOnly, patchInfo: patchInfo), .start, name)
        }

        let unsupported: [(String, Data)] = [
            ("Libre 1", Data([0xDF, 0x00, 0x00, 0x01, 0x00, 0x00])),
            ("Libre Sense", Data([0x76, 0x0E, 0x70, 0x01, 0x00, 0x00])),
            ("Libre Sense, Gen 2", Data([0x76, 0x0E, 0x74, 0x01, 0x00, 0x00])),
            ("US 14 day", Data([0xE5, 0x00, 0x03, 0x02, 0x00, 0x00])),
        ]
        for (name, patchInfo) in unsupported {
            XCTAssertEqual(decide(patchInfo: patchInfo), .stop(.unsupported), name)
            XCTAssertEqual(decide(.startOnly, patchInfo: patchInfo), .stop(.unsupported), name)
        }
    }

    func testEverySensorStateDecidesForBothPurposes() {
        let expected: [(SensorState, connect: SensorScanDecision, startOnly: SensorScanDecision)] = [
            (.notYetStarted, .startAndPair, .start),
            (.starting, .pair, .confirm),
            (.ready, .pair, .confirm),
            (.expired, .stop(.ended), .stop(.ended)),
            (.shutdown, .stop(.ended), .stop(.ended)),
            (.failure, .stop(.ended), .stop(.ended)),
            (.unknown, .stop(.unreadable), .stop(.unreadable)),
        ]
        for row in expected {
            XCTAssertEqual(decide(.connect, state: row.0), row.connect, "connect, \(row.0)")
            XCTAssertEqual(decide(.startOnly, state: row.0), row.startOnly, "startOnly, \(row.0)")
        }
    }

    /// Every case here sets more than one reason to stop; the one `decide` checks first must win.
    func testTheChecksRunInTheOrderTheContractListsThem() {
        let libre1 = Data([0xDF, 0x00, 0x00, 0x01, 0x00, 0x00])
        let justSent = started(startDate: now)

        // 1. Lengths, before the type, the memory and the state
        XCTAssertEqual(decide(uid: Data([0x01, 0x02]), patchInfo: libre1, memoryIsValid: false, state: .expired),
                       .stop(.unreadable))
        XCTAssertEqual(decide(uid: uidA, patchInfo: Data([0x9D, 0x08, 0x30]), memoryIsValid: false, state: .expired),
                       .stop(.unreadable))
        // 2. The type, before the memory and the state
        XCTAssertEqual(decide(patchInfo: libre1, memoryIsValid: false, state: .expired), .stop(.unsupported))
        // 3. The memory, before the state
        XCTAssertEqual(decide(memoryIsValid: false), .stop(.unreadable))
        XCTAssertEqual(decide(memoryIsValid: false, state: .expired), .stop(.unreadable))
        // 4. The state, before the sensor in use
        XCTAssertEqual(decide(.startOnly, state: .expired, currentUID: uidA), .stop(.ended))
        // 5. The sensor in use, before its state and before starting is refused
        XCTAssertEqual(decide(.startOnly, state: .ready, currentUID: uidA), .stop(.currentSensor))
        // Only a scan that starts for later is stopped by the sensor in use
        XCTAssertEqual(decide(.connect, state: .ready, currentUID: uidA), .pair)
        XCTAssertEqual(decide(.startOnly, state: .notYetStarted, currentUID: uidA, startingAllowed: false),
                       .stop(.currentSensor))
        XCTAssertEqual(decide(.startOnly, state: .ready, currentUID: uidB, startingAllowed: false),
                       .confirm)
        // 6. A running sensor, before the start that is still uncertain
        XCTAssertEqual(decide(.startOnly, state: .ready, startedSensor: started(uidB, startDate: now)), .confirm)
        XCTAssertEqual(decide(.startOnly, state: .starting, startedSensor: started(startDate: now)), .confirm)
        XCTAssertEqual(decide(.startOnly, state: .ready, startedSensor: started(status: .started, startDate: now)), .confirm)
        XCTAssertEqual(decide(.connect, state: .starting, startedSensor: started(startDate: now)), .pair)
        // 7. Refusing to start, before the uncertain start
        XCTAssertEqual(decide(.connect, startedSensor: justSent, startingAllowed: false), .stop(.startingNotAllowed))
        // Starting is only refused for a sensor that is not started yet
        XCTAssertEqual(decide(.connect, state: .starting, startingAllowed: false), .pair)
    }

    func testAStartWhoseReplyWasLostIsLeftAloneUntilTheUncertainStartWaitIsOver() {
        let sent = started(startDate: now)
        let uncertain = now.addingTimeInterval(SensorScanPlan.uncertainStartWait - 1)
        let over = now.addingTimeInterval(SensorScanPlan.uncertainStartWait)

        XCTAssertEqual(decide(startedSensor: sent, now: now), .stop(.startUncertain), "just started")
        XCTAssertEqual(decide(startedSensor: sent, now: uncertain), .stop(.startUncertain))
        XCTAssertEqual(decide(.startOnly, startedSensor: sent, now: uncertain), .stop(.startUncertain))
        // From the wait on, the sensor can be read and started again
        XCTAssertEqual(decide(startedSensor: sent, now: over), .startAndPair)
        XCTAssertEqual(decide(startedSensor: sent, now: over.addingTimeInterval(1)), .startAndPair)
        XCTAssertEqual(decide(.startOnly, startedSensor: sent, now: over), .start)
        // A start date in the future is as uncertain as one just sent
        XCTAssertEqual(decide(startedSensor: started(startDate: now.addingTimeInterval(.hours(1))), now: now),
                       .stop(.startUncertain))
    }

    func testOnlyAStartThatWasSentAndNotConfirmedIsUncertain() {
        // A reply that arrived: the start is known to have happened
        XCTAssertEqual(decide(startedSensor: started(status: .started, startDate: now), now: now), .startAndPair)
        // A start of another sensor says nothing about this one
        XCTAssertEqual(decide(startedSensor: started(uidB, startDate: now), now: now), .startAndPair)
    }

    // MARK: - The sensor that was started

    func testASensorIsReadyAtTheEndOfWarmupToTheSecond() {
        let sensor = started(startDate: now)
        XCTAssertEqual(StartedSensor.warmup, .hours(1))
        XCTAssertEqual(sensor.readyDate, now.addingTimeInterval(StartedSensor.warmup))
        XCTAssertFalse(sensor.isReady(now: sensor.readyDate.addingTimeInterval(-1)))
        XCTAssertTrue(sensor.isReady(now: sensor.readyDate))
        XCTAssertTrue(sensor.isReady(now: sensor.readyDate.addingTimeInterval(1)))
    }

    func testASensorIsOverAtTheEndOfItsWearToTheSecond() {
        let sensor = started(startDate: now)
        XCTAssertEqual(sensor.maxWearMinutes, 20_160)
        XCTAssertFalse(sensor.isOver(now: now.addingTimeInterval(.minutes(20_160) - 1)))
        XCTAssertTrue(sensor.isOver(now: now.addingTimeInterval(.minutes(20_160))))
        XCTAssertTrue(sensor.isOver(now: now.addingTimeInterval(.minutes(20_160) + 1)))
        // A sensor with no known wear time never runs out by date
        let noWearLimit = StartedSensor(uid: uidA, patchInfo: gen1EU, serial: nil, maxWearMinutes: 0,
                                        startDate: now, status: .started)
        XCTAssertFalse(noWearLimit.isOver(now: now.addingTimeInterval(.minutes(20_160))))
        XCTAssertFalse(noWearLimit.isOver(now: now.addingTimeInterval(.days(365))))
    }

    func testAStartedSensorSurvivesACodingRoundTrip() throws {
        let serials: [String?] = ["M00009DHCR", nil]
        for status in [StartedSensor.Status.startSent, .started] {
            for serial in serials {
                let sensor = StartedSensor(uid: uidA, patchInfo: gen1EU, serial: serial, maxWearMinutes: 20_160,
                                           startDate: now, status: status)
                let encoded = try JSONEncoder().encode(sensor)
                XCTAssertEqual(try JSONDecoder().decode(StartedSensor.self, from: encoded), sensor)
            }
        }
    }

    func testAScanPurposeSurvivesACodingRoundTrip() throws {
        for purpose in [SensorScanPurpose.connect, .startOnly] {
            XCTAssertEqual(SensorScanPurpose(rawValue: purpose.rawValue), purpose)
            let encoded = try JSONEncoder().encode(purpose)
            XCTAssertEqual(try JSONDecoder().decode(SensorScanPurpose.self, from: encoded), purpose)
        }
        XCTAssertEqual(SensorScanPurpose.connect.rawValue, "connect")
        XCTAssertEqual(SensorScanPurpose.startOnly.rawValue, "startOnly")
    }

    func testAStartedSensorIsStoredAndReadFromTheDefaults() {
        let saved = defaults.startedSensor
        defer { defaults.startedSensor = saved }

        XCTAssertNil(defaults.startedSensor, "nothing stored yet")
        let sensor = started(status: .started)
        defaults.startedSensor = sensor
        XCTAssertEqual(defaults.startedSensor, sensor)

        defaults.startedSensor = nil
        XCTAssertNil(defaults.startedSensor)
    }

    func testStoredDataThatCannotBeDecodedReadsAsNothing() {
        let saved = defaults.startedSensor
        defer { defaults.startedSensor = saved }

        defaults.set(Data("no sensor here".utf8), forKey: "com.loopkit.libre2.startedSensor")
        XCTAssertNil(defaults.startedSensor)

        defaults.set(Data("{\"uid\": 1}".utf8), forKey: "com.loopkit.libre2.startedSensor")
        XCTAssertNil(defaults.startedSensor, "JSON that is not a sensor")

        // The unreadable value is what is stored, and a good one replaces it
        XCTAssertNotNil(defaults.object(forKey: "com.loopkit.libre2.startedSensor"))
        let sensor = started()
        defaults.startedSensor = sensor
        XCTAssertEqual(defaults.startedSensor, sensor)
    }
}
