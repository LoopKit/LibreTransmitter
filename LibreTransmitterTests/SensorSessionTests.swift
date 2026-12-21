//
//  SensorSessionTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import XCTest
@testable import LibreTransmitter
import LoopKit

/// Records what the manager tells Loop
nonisolated final class RecordingCGMManagerDelegate: CGMManagerDelegate {
    private let recorded = Locked<(events: [PersistedCgmEvent], statuses: [CGMManagerStatus])>(([], []))

    var events: [PersistedCgmEvent] { recorded.value.events }
    var statuses: [CGMManagerStatus] { recorded.value.statuses }

    func events(of type: CgmEventType) -> [PersistedCgmEvent] {
        events.filter { $0.type == type }
    }

    func cgmManager(_ manager: CGMManager, hasNew events: [PersistedCgmEvent]) async {
        recorded.mutate { $0.events += events }
    }

    func cgmManager(_ manager: CGMManager, didUpdate status: CGMManagerStatus) {
        recorded.mutate { $0.statuses.append(status) }
    }

    func issueAlert(_ alert: LoopKit.Alert) async {}
    func retractAlert(identifier: LoopKit.Alert.Identifier) async {}
    func doesIssuedAlertExist(identifier: LoopKit.Alert.Identifier) async throws -> Bool { false }
    func lookupAllUnretracted(managerIdentifier: String) async throws -> [PersistedAlert] { [] }
    func lookupAllUnacknowledgedUnretracted(managerIdentifier: String) async throws -> [PersistedAlert] { [] }
    func recordRetractedAlert(_ alert: LoopKit.Alert, at date: Date) async throws {}
    func deviceManager(_ manager: DeviceManager, logEventForDeviceIdentifier deviceIdentifier: String?, type: DeviceLogEntryType,
                       message: String, completion: ((Error?) -> Void)?) {}
    func deviceManagerControlDidBecomeReady(_ manager: DeviceManager) async {}
    func startDateToFilterNewData(for manager: CGMManager) async -> Date? { nil }
    func cgmManager(_ manager: CGMManager, hasNew readingResult: CGMReadingResult) async {}
    func cgmManagerWantsDeletion(_ manager: CGMManager) async {}
    func cgmManagerDidUpdateState(_ manager: CGMManager) async {}
    func credentialStoragePrefix(for manager: CGMManager) -> String { "test" }
}

/// Manager tests that pair a sensor through the standard user defaults, restored after each test
class SensorSessionTests: XCTestCase {

    private var savedDefaults: [String: Any] = [:]
    private let defaultsKeys = ["com.loopkit.libre2sensor", "com.loopkit.libre2sensor-currentSensorUid",
                                "com.loopkit.libre2uid", "com.loopkit.librebluetoothDeviceUUIDString"]

    let uidA = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
    let uidB = Data([0x12, 0x34, 0x56, 0x00, 0x00, 0xa0, 0x07, 0xe0])

    override func setUp() {
        super.setUp()
        for key in defaultsKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in defaultsKeys {
            UserDefaults.standard.set(savedDefaults[key], forKey: key)
        }
        super.tearDown()
    }

    /// A manager paired to a Libre 2 sensor for direct Bluetooth, with a recording delegate. Created
    /// before the pairing so it starts no Bluetooth connection.
    func pairedManager(state: LibreCGMManagerState = LibreCGMManagerState(), uid: Data? = nil)
        -> (LibreTransmitterManagerV3, RecordingCGMManagerDelegate) {
        UserDefaults.standard.preSelectedUid = nil
        let manager = LibreTransmitterManagerV3(rawState: state.rawValue)!
        let recorder = RecordingCGMManagerDelegate()
        manager.cgmManagerDelegate = recorder
        UserDefaults.standard.preSelectedUid = uid ?? uidA
        return (manager, recorder)
    }

    func libre2Sensor(_ uid: Data, maxAge: Int = 20_160) -> Sensor {
        Sensor(uuid: uid, patchInfo: Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00]), maxAge: maxAge)
    }

    /// Waits for everything the manager has told its delegate so far
    func delivered(_ manager: LibreTransmitterManagerV3) async {
        await manager.delegate.notify { _ in }.value
    }

    func testFirstPacketOfAnExpiredSensorEndsItsSession() async throws {
        let (manager, recorder) = pairedManager()
        let now = Date()
        let sensor = libre2Sensor(uidA)

        manager.recordSensorPastWearLimit(sensor, age: 20_200, now: now)
        await delivered(manager)

        XCTAssertEqual(manager.sensorHUDStatus, .expired)
        XCTAssertTrue(manager.isInoperable)
        XCTAssertEqual(UserDefaults.standard.currentSensor, uidA.hexEncodedString())
        let state = manager.managerState.value
        XCTAssertEqual(try XCTUnwrap(state.activatedAt).timeIntervalSince(now), -.minutes(20_200), accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(state.expiresAt).timeIntervalSince(now), -.minutes(40), accuracy: 1)
        XCTAssertEqual(state.sensorSerial, LibreTransmitterManagerV3.serialNumber(of: sensor))
        XCTAssertEqual(recorder.events(of: .sensorStart).count, 1)
        let end = try XCTUnwrap(recorder.events(of: .sensorEnd).first)
        XCTAssertEqual(recorder.events(of: .sensorEnd).count, 1)
        XCTAssertEqual(end.deviceIdentifier, uidA.hexEncodedString())

        // Its next packets change nothing
        manager.recordSensorPastWearLimit(sensor, age: 20_205, now: now + .minutes(5))
        await delivered(manager)
        XCTAssertEqual(recorder.events(of: .sensorEnd).count, 1)
        XCTAssertEqual(recorder.events(of: .sensorStart).count, 1)
    }
    /// A sensor whose last reading came 30 minutes ago, in signal loss
    var sensorInSignalLoss: LibreCGMManagerState {
        let now = Date()
        return LibreCGMManagerState(activatedAt: now - .days(3), expiresAt: now + .days(11), sensorMaxMinutesWearTime: 20_160,
                                    latestReadingDate: now - .minutes(30))
    }

    func testNewSensorShowsNoSignalLossFromThePreviousSensorsLastReading() {
        let state = sensorInSignalLoss
        let (manager, _) = pairedManager(state: state)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()
        XCTAssertEqual(manager.sensorHUDStatus, .signalLoss)

        manager.verifySensorChange(for: uidB, activatedAt: Date() - .hours(2), maxWearMinutes: 20_160)
        XCTAssertNil(manager.managerState.value.latestReadingDate)
        XCTAssertNil(manager.sensorHUDStatus)
        XCTAssertEqual(manager.previousSensor?.endedAt, state.latestReadingDate, "the replaced sensor still ends at its last reading")
    }

    func testClearingTheSensorTimesForgetsTheLastReading() {
        let (manager, _) = pairedManager(state: sensorInSignalLoss)
        manager.clearSensorTimes()
        XCTAssertEqual(manager.managerState.value, LibreCGMManagerState())
        XCTAssertNil(manager.sensorHUDStatus)
    }

    var runningSensor: LibreCGMManagerState {
        let now = Date()
        return LibreCGMManagerState(activatedAt: now - .days(3), expiresAt: now + .days(11), sensorMaxMinutesWearTime: 20_160,
                                    latestReadingDate: now - .minutes(1))
    }

    func testSensorIssueIsNotRecordedAgainAfterARelaunch() async {
        let (manager, recorder) = pairedManager(state: runningSensor)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()
        manager.lastSensorState.value = .failure
        manager.updateSensorStatus()
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertEqual(recorder.events(of: .sensorIssue).count, 1)

        let (relaunched, afterRelaunch) = pairedManager(state: LibreCGMManagerState(rawValue: manager.rawState))
        relaunched.updateSensorStatus()
        relaunched.lastSensorState.value = .failure
        relaunched.updateSensorStatus()
        await delivered(relaunched)
        XCTAssertEqual(afterRelaunch.events(of: .sensorIssue).count, 0, "still the same failure")

        // Working again, then failing again, is a new issue
        relaunched.lastSensorState.value = .ready
        relaunched.updateSensorStatus()
        relaunched.lastSensorState.value = .failure
        relaunched.updateSensorStatus()
        await delivered(relaunched)
        XCTAssertEqual(afterRelaunch.events(of: .sensorIssue).count, 1)
    }

    func testANewSensorCanHaveTheSameIssue() async {
        let (manager, recorder) = pairedManager(state: runningSensor)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()
        manager.recordSensorNotDetected()
        manager.updateSensorStatus()
        manager.verifySensorChange(for: uidB, activatedAt: Date() - .hours(2), maxWearMinutes: 20_160)
        XCTAssertNil(manager.managerState.value.sensorIssueReportedFor)
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertEqual(recorder.events(of: .sensorIssue).map(\.deviceIdentifier), [uidA.hexEncodedString(), uidB.hexEncodedString()])
    }

    func testAnExpiredSensorIsReportedOnceAndANewOneAgain() async {
        let now = Date()
        let expired = LibreCGMManagerState(activatedAt: now - .days(14) - .hours(1), expiresAt: now - .hours(1),
                                           sensorMaxMinutesWearTime: 20_160, latestReadingDate: now - .hours(1))
        let (manager, recorder) = pairedManager(state: expired)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()

        manager.updateSensorStatus()
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertEqual(recorder.statuses.count, 1)
        XCTAssertEqual(recorder.statuses.first?.isInoperable, true)
        XCTAssertEqual(recorder.events(of: .sensorEnd).map(\.deviceIdentifier), [uidA.hexEncodedString()])

        manager.recordSensorPastWearLimit(libre2Sensor(uidB), age: 20_300, now: now)
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertEqual(recorder.events(of: .sensorEnd).map(\.deviceIdentifier), [uidA.hexEncodedString(), uidB.hexEncodedString()])
    }

    func testPairingTheSameEndedSensorAgainRecordsNoSecondEnd() async {
        let (manager, recorder) = pairedManager()
        manager.recordSensorPastWearLimit(libre2Sensor(uidA), age: 20_200, now: Date())
        await delivered(manager)
        XCTAssertEqual(recorder.events(of: .sensorEnd).count, 1)

        manager.resetManager()
        XCTAssertNil(manager.managerState.value.activatedAt, "pairing starts afresh")
        manager.recordSensorPastWearLimit(libre2Sensor(uidA), age: 20_210, now: Date())
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertEqual(manager.sensorHUDStatus, .expired)
        XCTAssertEqual(recorder.events(of: .sensorEnd).count, 1)
        XCTAssertEqual(recorder.events(of: .sensorStart).count, 1, "the same sensor")
    }


    func testEventsDatedInTheFutureAreDroppedAndThoseJustAheadDatedNow() {
        let now = Date()
        func start(_ offset: TimeInterval) -> PersistedCgmEvent {
            LibreTransmitterManagerV3.sensorStartEvent(sensorId: "a", activatedAt: now + offset, maxWearMinutes: 20_160)
        }
        let (kept, dropped) = LibreTransmitterManagerV3.eventsNotInTheFuture(
            [start(-.hours(1)), start(0), start(.seconds(90)), start(.minutes(2)), start(.minutes(3)), start(.days(2))], now: now)

        XCTAssertEqual(kept.map(\.date), [now - .hours(1), now, now, now])
        XCTAssertEqual(dropped.map(\.date), [now + .minutes(3), now + .days(2)])
        XCTAssertEqual(kept.last?.expectedLifetime, .minutes(20_160), "only the date changes")
    }

    func testASensorStartedInTheFutureRecordsNoStartEvent() async {
        let (manager, recorder) = pairedManager()

        manager.verifySensorChange(for: uidA, activatedAt: Date() + .hours(1), maxWearMinutes: 20_160)
        await delivered(manager)

        XCTAssertTrue(recorder.events(of: .sensorStart).isEmpty)
        XCTAssertEqual(UserDefaults.standard.currentSensor, uidA.hexEncodedString(), "the sensor is still switched")
    }
}
