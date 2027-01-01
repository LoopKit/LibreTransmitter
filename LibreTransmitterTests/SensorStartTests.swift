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

    // MARK: - Starting a Gen 2 sensor over NFC

    private let tagUID: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x07, 0xE0]

    /// Not started (0x01) is a sensor in its storage state, the only one the start command goes to.
    private func tag(state: UInt8, validCRCs: Bool = true) throws -> FakeGen2Tag {
        try FakeGen2Tag(uid: tagUID, state: state, validCRCs: validCRCs)
    }

    private func pair(_ tag: FakeGen2Tag, purpose: SensorScanPurpose) async throws {
        _ = try await Libre2Gen2Pairing.pair(uid: tagUID, patchInfo: Data([0x2B, 0x0A, 0x39, 0x08, 0x00, 0x00]), purpose: purpose,
                                             startingAllowed: true, keyStore: StartTestKeyStore()) { parameters in
            try tag.send(parameters)
        }
    }

    func testAStartOnlyPairingNeverTurnsOnStreaming() async throws {
        let sensor = try tag(state: 0x01)

        try await pair(sensor, purpose: .startOnly)

        XCTAssertFalse(sensor.commands.contains(Libre2Gen2.cmdEnableStreaming), "\(sensor.commands)")
        XCTAssertEqual(sensor.commands.filter { $0 == Libre2Gen2.cmdActivate }.count, 1)
        XCTAssertEqual(sensor.commands.last, Libre2Gen2.cmdActivate, "\(sensor.commands)")
    }

    func testConnectTurnsOnStreamingBeforeItStartsTheSensor() async throws {
        let sensor = try tag(state: 0x01)

        try await pair(sensor, purpose: .connect)

        let streaming = try XCTUnwrap(sensor.commands.firstIndex(of: Libre2Gen2.cmdEnableStreaming))
        let start = try XCTUnwrap(sensor.commands.firstIndex(of: Libre2Gen2.cmdActivate))
        XCTAssertLessThan(streaming, start, "\(sensor.commands)")
        XCTAssertEqual(sensor.commands.filter { $0 == Libre2Gen2.cmdEnableStreaming }.count, 1)
        XCTAssertEqual(sensor.commands.filter { $0 == Libre2Gen2.cmdActivate }.count, 1)
    }

    func testNothingThatChangesTheSensorIsSentWhenACheckFails() async throws {
        let brokenMemory = try tag(state: 0x01, validCRCs: false)
        let ended = try tag(state: 0x04)
        let cases: [(String, FakeGen2Tag, SensorScanPurpose, PairingError)] = [
            ("the memory fails its CRCs", brokenMemory, .connect, .decryptionError),
            ("the sensor has ended", ended, .startOnly, .sensorEnded),
        ]
        for (name, sensor, purpose, expected) in cases {
            do {
                try await pair(sensor, purpose: purpose)
                XCTFail("the scan should have stopped: \(name)")
            } catch {
                XCTAssertEqual(error as? PairingError, expected, name)
            }
            XCTAssertFalse(sensor.commands.contains(Libre2Gen2.cmdEnableStreaming), name)
            XCTAssertFalse(sensor.commands.contains(Libre2Gen2.cmdActivate), name)
        }
    }

    func testAStartWhoseReplyIsLostIsSentOnceAndReportedAsUncertain() async throws {
        let sensor = try tag(state: 0x01)
        sensor.dropReplyTo = Libre2Gen2.cmdActivate

        do {
            try await pair(sensor, purpose: .connect)
            XCTFail("a start whose reply is lost should end the scan")
        } catch {
            guard case PairingError.startUncertain = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(sensor.commands.filter { $0 == Libre2Gen2.cmdActivate }.count, 1,
                       "the start command is never sent again: \(sensor.commands)")
        XCTAssertEqual(defaults.startedSensor?.status, .startSent)
    }

    func testScanningASensorThisAppStartedConfirmsItInsteadOfReportingItAsRunning() async throws {
        let sensor = try tag(state: 0x01)
        sensor.dropReplyTo = Libre2Gen2.cmdActivate
        try? await pair(sensor, purpose: .startOnly)
        XCTAssertEqual(defaults.startedSensor?.status, .startSent)

        let running = try tag(state: 0x02)
        try await pair(running, purpose: .startOnly)

        XCTAssertEqual(defaults.startedSensor?.status, .started)
        XCTAssertFalse(running.commands.contains(Libre2Gen2.cmdActivate))
        XCTAssertFalse(running.commands.contains(Libre2Gen2.cmdEnableStreaming))
    }

    func testEveryAuthenticatedCommandGetsAFreshChallenge() async throws {
        let sensor = try tag(state: 0x01)

        try await pair(sensor, purpose: .connect)

        // 0x22 root slot, then a challenge before each of 0x1F, 0x1E and 0x1B, with the 43 memory
        // blocks read in three-block requests after 0x1F
        let expected: [UInt8] = [Libre2Gen2.cmdReadRootSlot]
            + [Libre2Gen2.cmdReadChallenge, Libre2Gen2.cmdAuthenticateFRAMRead]
            + Array(repeating: Libre2Gen2.cmdReadBlocks, count: 15)
            + [Libre2Gen2.cmdReadChallenge, Libre2Gen2.cmdEnableStreaming]
            + [Libre2Gen2.cmdReadChallenge, Libre2Gen2.cmdActivate]
        XCTAssertEqual(sensor.commands, expected)
    }

    // MARK: - Starting a first-generation sensor over NFC

    /// Runs a Gen 1 scan against memory in `state`; returns the opcodes sent that change the sensor.
    private func scanGen1(_ purpose: SensorScanPurpose, state: UInt8, validCRCs: Bool = true,
                          streamingReply: Data = Data([1, 2, 3, 4, 5, 6]), startFails: Bool = false,
                          onStart: () -> Void = {}) async -> (sent: [UInt8], result: Result<Libre2Gen1ScanResult, Error>) {
        var sent: [UInt8] = []
        do {
            // The cipher is an XOR stream, so decrypting plain memory encrypts it
            let memory = try Libre2.decryptFRAM(type: .libre2, id: [UInt8](uidA), info: gen1EU,
                                                data: FakeGen2Tag.memory(state: state, validCRCs: validCRCs))
            let result = try await Libre2Gen1Pairing.scan(
                uid: uidA, patchInfo: gen1EU, purpose: purpose, startingAllowed: true, now: { self.now },
                readBlocks: { first, count in
                    (first..<(first + count)).map { Data(memory[($0 * 8)..<($0 * 8 + 8)]) }
                },
                customCommand: { code, parameters in
                    XCTAssertEqual(code, 0xA1)
                    sent.append(parameters[parameters.startIndex])
                    if parameters.first == 0x1E { return streamingReply }
                    onStart()
                    if startFails { throw FakeGen2Tag.Dropped() }
                    return Data()
                })
            return (sent, .success(result))
        } catch {
            return (sent, .failure(error))
        }
    }

    func testGen1ConnectTurnsOnStreamingThenStartsOnce() async throws {
        let scan = await scanGen1(.connect, state: 0x01)
        let result = try scan.result.get()
        XCTAssertEqual(scan.sent, [0x1E, 0x1B])
        XCTAssertEqual(result.macAddress, "060504030201")
        XCTAssertEqual(result.startDate, now)
        XCTAssertEqual(defaults.startedSensor?.status, .started)
    }

    func testGen1ConnectDoesNotStartARunningSensor() async throws {
        let scan = await scanGen1(.connect, state: 0x03)
        XCTAssertNil(try scan.result.get().startDate)
        XCTAssertEqual(scan.sent, [0x1E])
        XCTAssertNil(defaults.startedSensor)
    }

    func testGen1StartOnlySendsOnlyTheStart() async throws {
        let scan = await scanGen1(.startOnly, state: 0x01)
        XCTAssertNil(try scan.result.get().macAddress)
        XCTAssertEqual(scan.sent, [0x1B])
    }

    func testGen1IsNotStartedWhenStreamingIsNotConfirmed() async {
        let scan = await scanGen1(.connect, state: 0x01, streamingReply: Data([0x01]))
        XCTAssertEqual(scan.sent, [0x1E])
        XCTAssertNil(defaults.startedSensor)
        guard case .failure(PairingError.streamingNotEnabled) = scan.result else { return XCTFail("\(scan.result)") }
    }

    func testGen1LostStartReplyIsSavedFirstAndNeverResent() async {
        var savedBeforeStart: StartedSensor.Status?
        let scan = await scanGen1(.connect, state: 0x01, startFails: true) {
            savedBeforeStart = self.defaults.startedSensor?.status
        }
        XCTAssertEqual(savedBeforeStart, .startSent)
        XCTAssertEqual(scan.sent, [0x1E, 0x1B])
        XCTAssertEqual(defaults.startedSensor?.status, .startSent)
        guard case .failure(PairingError.startUncertain) = scan.result else { return XCTFail("\(scan.result)") }
    }

    func testGen1RescanAfterALostReplyConfirmsTheStartAndSendsNothing() async throws {
        defaults.startedSensor = started(startDate: now)
        let scan = await scanGen1(.startOnly, state: 0x02)
        XCTAssertEqual(try scan.result.get().startedSensor?.status, .started)
        XCTAssertEqual(scan.sent, [])
        XCTAssertEqual(defaults.startedSensor?.startDate, now)
    }

    func testASensorStartedElsewhereIsRememberedAndNothingIsSent() async throws {
        let scan = await scanGen1(.startOnly, state: 0x03)
        let result = try scan.result.get()
        XCTAssertEqual(scan.sent, [])
        XCTAssertNil(result.macAddress)
        XCTAssertEqual(result.startedSensor?.startDate, now, "0 minutes old in this memory")
        XCTAssertEqual(defaults.startedSensor?.status, .started)
        XCTAssertEqual(defaults.startedSensor?.maxWearMinutes, 20_160)

        defaults.startedSensor = nil
        let running = try tag(state: 0x03)
        try await pair(running, purpose: .startOnly)
        XCTAssertEqual(defaults.startedSensor?.uid, Data(tagUID))
        XCTAssertFalse(running.commands.contains(Libre2Gen2.cmdActivate))
        XCTAssertFalse(running.commands.contains(Libre2Gen2.cmdEnableStreaming))
    }

    func testGen1SendsNothingThatChangesTheSensorWhenACheckFails() async {
        let brokenMemory = await scanGen1(.connect, state: 0x01, validCRCs: false)
        let ended = await scanGen1(.connect, state: 0x05)
        for scan in [brokenMemory, ended] {
            XCTAssertEqual(scan.sent, [])
            XCTAssertThrowsError(try scan.result.get())
        }
    }
}

// MARK: - A Gen 2 sensor at the other end of the NFC exchange

/// Arbitrary, non-secret key rows, as in Libre2Gen2Tests: the two halves must only agree with
/// themselves.
private struct StartTestKeyStore: Libre2Gen2KeyStore {
    static let rows: [Int: (auth: [UInt8], session: [UInt8])] = [
        1: (auth: Array(repeating: 0x11, count: 16), session: Array(repeating: 0x22, count: 16)),
        2: (auth: Array(repeating: 0x33, count: 16), session: Array(repeating: 0x44, count: 16)),
    ]

    func credential(forIndex index: Int) -> Libre2Gen2Credential? {
        guard let row = Self.rows[index] else { return nil }
        return Libre2Gen2Credential(index: index, authKey: row.auth, sessionGeneratorKey: row.session)
    }
}

/// Answers the commands `Libre2Gen2Pairing.pair` sends the way the sensor does: every reply is
/// computed from the challenge the app last read and the keys both sides derive. Everything it
/// received is kept, so a test can tell what the app sent and in which order.
private final class FakeGen2Tag {
    /// A dropped NFC exchange: the command arrived, the reply did not
    struct Dropped: Error {}

    /// The command whose reply is lost
    var dropReplyTo: UInt8?

    /// The first byte of every command received, in order
    private(set) var commands: [UInt8] = []

    private let slot: Int
    private let credential: Libre2Gen2Credential
    private let kauth: [UInt8]
    private var memory: [UInt8]

    private var challenge: [UInt8] = []
    private var counter: UInt32 = 0
    private var salt: [UInt8] = []
    private var streamPrefix: [UInt8] = []
    private var epoch: [UInt8] = []
    private var dataKey: [UInt8]?
    private var challengesRead: UInt32 = 0

    init(uid: [UInt8], slot: Int = 1, state: UInt8, validCRCs: Bool = true) throws {
        guard let credential = StartTestKeyStore().credential(forIndex: slot) else {
            throw Libre2Gen2.Libre2Gen2Error("no key row for slot \(slot)")
        }
        self.slot = slot
        self.credential = credential
        self.kauth = try credential.kauth(uid: uid)
        self.memory = Self.memory(state: state, validCRCs: validCRCs)
    }

    func send(_ parameters: Data) throws -> Data {
        let bytes = [UInt8](parameters)
        guard let opcode = bytes.first else {
            throw Libre2Gen2.Libre2Gen2Error("an empty command")
        }
        commands.append(opcode)
        if opcode == dropReplyTo { throw Dropped() }

        switch opcode {
        case Libre2Gen2.cmdReadRootSlot:
            return Data([0x00, 0x00, UInt8(slot & 0xFF), UInt8(slot >> 8)])

        case Libre2Gen2.cmdReadChallenge:
            challengesRead += 1
            challenge = Self.makeChallenge(number: challengesRead)
            counter = challengesRead
            salt = Array(challenge[14..<17])
            streamPrefix = Array(challenge[17..<21])
            epoch = Array(challenge[21..<23])
            return Data(challenge)

        case Libre2Gen2.cmdAuthenticateFRAMRead:
            let host = try hostRandom(bytes)
            let context = [UInt8](repeating: 0x5A, count: 16)
            dataKey = try credential.sessionKey(context: context)
            // The one reply that echoes the host's random bytes first and no sensor bytes
            return try reply(to: host + context)

        case Libre2Gen2.cmdReadBlocks:
            guard let dataKey else {
                throw Libre2Gen2.Libre2Gen2Error("memory read before the session was opened")
            }
            let first = Int(bytes[1])
            let count = Int(bytes[2]) + 1
            var encrypted = [UInt8]()
            for block in first..<(first + count) {
                var iv = [UInt8](repeating: 0, count: 8)
                iv[1] = UInt8(block & 0xFF)
                iv.replaceSubrange(2..<6, with: streamPrefix[0..<4])
                iv[5] &= 0x7F
                iv.replaceSubrange(6..<8, with: epoch[0..<2])
                encrypted += try Libre2Gen2.speckCTR(key: dataKey, iv: iv,
                                                     data: Array(memory[(block * 8)..<(block * 8 + 8)]))
            }
            // A block read is answered with the header and the blocks alone, no CRC
            return Data([UInt8](repeating: 0x00, count: Libre2Gen2.nfcReplyHeaderLength) + encrypted)

        case Libre2Gen2.cmdEnableStreaming:
            let host = try hostRandom(bytes)
            let bleAddress: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66]
            return try reply(to: host, payload: bleAddress + [0x77, 0x88, 0x99])

        case Libre2Gen2.cmdActivate:
            let host = try hostRandom(bytes)
            return try reply(to: host, payload: [UInt8](repeating: 0x00, count: Libre2Gen2.activationPayloadCount))

        default:
            throw Libre2Gen2.Libre2Gen2Error("unexpected command 0x\(String(opcode, radix: 16))")
        }
    }

    /// 344 bytes of memory: the state the sensor reports, and the CRCs of a healthy sensor unless
    /// the test wants them broken.
    static func memory(state: UInt8, validCRCs: Bool, maxWearMinutes: Int = 20_160) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 344)
        bytes[4] = state
        bytes[326] = UInt8(maxWearMinutes & 0xFF)
        bytes[327] = UInt8((maxWearMinutes >> 8) & 0xFF)
        guard validCRCs else { return bytes }
        return Crc.bytesWithCorrectCRC(Array(bytes[0..<24]))
            + Crc.bytesWithCorrectCRC(Array(bytes[24..<320]))
            + Crc.bytesWithCorrectCRC(Array(bytes[320..<344]))
    }

    /// A 25-byte challenge with a valid CRC, one counter per read
    private static func makeChallenge(number: UInt32) -> [UInt8] {
        var challenge: [UInt8] = [0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6]
        challenge += littleEndian(number)
        challenge += [0x00, 0x00, 0x00]                     // reserved
        challenge += [0xB0, 0xB1, 0xB2]                     // salt
        challenge += [0xC0, 0xC1, 0xC2, 0xC3]               // streamPrefix
        challenge += [0xD0, 0xD1]                           // epoch
        let crc = Libre2Gen2.crc16(challenge)
        return challenge + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    /// Open (command ‖ 15 encrypted bytes) with the challenge's nonce and return the 7 random
    /// bytes the app put in front, after checking the rest answers the challenge.
    private func hostRandom(_ parameters: [UInt8]) throws -> [UInt8] {
        guard parameters.count == 16, challenge.count == Libre2Gen2.nfcChallengeLength else {
            throw Libre2Gen2.Libre2Gen2Error("command of \(parameters.count) bytes, or no challenge")
        }
        let nonce = Libre2Gen2.nfcAuthNonce(salt: salt, counter: counter)
        let plaintext = try Libre2Gen2.speckCTR(key: kauth, iv: nonce, data: Array(parameters[1...]))
        guard plaintext[7] == ~parameters[0], Array(plaintext[8..<15]) == Array(challenge[0..<7]) else {
            throw Libre2Gen2.Libre2Gen2Error("the app did not answer our challenge")
        }
        return Array(plaintext[0..<7])
    }

    /// The reply to an authenticated command: the sensor's random bytes, the payload, the host's
    /// random bytes, encrypted under the challenge raised by one.
    private func reply(to host: [UInt8], payload: [UInt8]) throws -> Data {
        framed(try Libre2Gen2.speckCTR(key: kauth, iv: replyNonce, data: Array(challenge[0..<7]) + payload + host))
    }

    /// The same, with the plaintext given whole
    private func reply(to plaintext: [UInt8]) throws -> Data {
        framed(try Libre2Gen2.speckCTR(key: kauth, iv: replyNonce, data: plaintext))
    }

    private var replyNonce: [UInt8] {
        Libre2Gen2.nfcAuthNonce(salt: salt, counter: counter &+ 1)
    }

    /// The 8 bytes of header the app skips, the ciphertext, and its CRC
    private func framed(_ encrypted: [UInt8]) -> Data {
        let crc = Libre2Gen2.crc16(encrypted)
        return Data([UInt8](repeating: 0x00, count: Libre2Gen2.nfcReplyHeaderLength) + encrypted
                    + [UInt8(crc & 0xFF), UInt8(crc >> 8)])
    }
}

private func littleEndian(_ value: UInt32) -> [UInt8] {
    [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
}
