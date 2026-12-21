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
    private let alerts = Locked<(issued: [LoopKit.Alert], retracted: [LoopKit.Alert.Identifier], deletionRequested: Bool)>(([], [], false))

    var events: [PersistedCgmEvent] { recorded.value.events }
    var statuses: [CGMManagerStatus] { recorded.value.statuses }
    var issuedAlerts: [LoopKit.Alert] { alerts.value.issued }
    var retractedAlerts: [LoopKit.Alert.Identifier] { alerts.value.retracted }
    var deletionRequested: Bool { alerts.value.deletionRequested }

    func forgetAlerts() {
        alerts.mutate { $0.issued = []; $0.retracted = [] }
    }

    func events(of type: CgmEventType) -> [PersistedCgmEvent] {
        events.filter { $0.type == type }
    }

    func cgmManager(_ manager: CGMManager, hasNew events: [PersistedCgmEvent]) async {
        recorded.mutate { $0.events += events }
    }

    func cgmManager(_ manager: CGMManager, didUpdate status: CGMManagerStatus) {
        recorded.mutate { $0.statuses.append(status) }
    }

    func issueAlert(_ alert: LoopKit.Alert) async {
        alerts.mutate { $0.issued.append(alert) }
    }
    func retractAlert(identifier: LoopKit.Alert.Identifier) async {
        alerts.mutate { $0.retracted.append(identifier) }
    }
    func doesIssuedAlertExist(identifier: LoopKit.Alert.Identifier) async throws -> Bool { false }
    func lookupAllUnretracted(managerIdentifier: String) async throws -> [PersistedAlert] { [] }
    func lookupAllUnacknowledgedUnretracted(managerIdentifier: String) async throws -> [PersistedAlert] { [] }
    func recordRetractedAlert(_ alert: LoopKit.Alert, at date: Date) async throws {}
    func deviceManager(_ manager: DeviceManager, logEventForDeviceIdentifier deviceIdentifier: String?, type: DeviceLogEntryType,
                       message: String, completion: ((Error?) -> Void)?) {}
    func deviceManagerControlDidBecomeReady(_ manager: DeviceManager) async {}
    func startDateToFilterNewData(for manager: CGMManager) async -> Date? { nil }
    func cgmManager(_ manager: CGMManager, hasNew readingResult: CGMReadingResult) async {}
    func cgmManagerWantsDeletion(_ manager: CGMManager) async {
        alerts.mutate { $0.deletionRequested = true }
    }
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

    func testDeletingAndAddingTheCGMAgainRecordsTheSensorStartAgain() async {
        let (manager, recorder) = pairedManager()
        manager.verifySensorChange(for: uidA, activatedAt: Date() - .hours(2), maxWearMinutes: 20_160)
        await delivered(manager)
        XCTAssertEqual(recorder.events(of: .sensorStart).count, 1)

        await manager.delete()
        XCTAssertNil(UserDefaults.standard.currentSensor)
        let (added, afterAdding) = pairedManager()
        added.verifySensorChange(for: uidA, activatedAt: Date() - .hours(2), maxWearMinutes: 20_160)
        await delivered(added)
        XCTAssertEqual(afterAdding.events(of: .sensorStart).map(\.deviceIdentifier), [uidA.hexEncodedString()])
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

    func testTheExpiryAlertsAreScheduledOnceAcrossARelaunch() async {
        let (manager, recorder) = pairedManager(state: runningSensor)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()
        manager.updateSensorStatus()
        manager.updateSensorStatus()
        await delivered(manager)

        let issued = recorder.issuedAlerts
        XCTAssertEqual(Set(issued.map(\.identifier.alertIdentifier)),
                       ["sensorExpiringSoon", "sensorExpiringImminently", "sensorExpired"])
        XCTAssertTrue(issued.allSatisfy { $0.identifier.managerIdentifier == manager.pluginIdentifier })
        XCTAssertTrue(issued.allSatisfy { if case .delayed = $0.trigger { return true } else { return false } })

        let (relaunched, afterRelaunch) = pairedManager(state: LibreCGMManagerState(rawValue: manager.rawState))
        relaunched.updateSensorStatus()
        await delivered(relaunched)
        XCTAssertEqual(afterRelaunch.issuedAlerts, [])
    }

    func testANewSensorRetractsTheAlertsOfTheOldOne() async {
        let (manager, recorder) = pairedManager(state: runningSensor)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()
        manager.lastSensorState.value = .failure
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertTrue(recorder.issuedAlerts.contains { $0.identifier.alertIdentifier == "sensorFailed" && $0.interruptionLevel == .critical })
        recorder.forgetAlerts()

        manager.verifySensorChange(for: uidB, activatedAt: Date() - .hours(2), maxWearMinutes: 20_160)
        await delivered(manager)
        XCTAssertEqual(Set(recorder.retractedAlerts.map(\.alertIdentifier)), Set(LibreLifecycleAlert.allCases.map(\.rawValue)))
        XCTAssertNil(manager.managerState.value.sensorFailedAlertIssuedFor)
        XCTAssertNil(manager.managerState.value.lifecycleAlertsScheduledFor)
    }

    func testAConnectionProblemIsAlertedOnceUntilTheSensorSendsAgain() async {
        let (manager, recorder) = pairedManager(state: runningSensor)
        manager.libreDeviceConnectionKeepsFailing(failures: 6)
        manager.libreDeviceConnectionKeepsFailing(failures: 7)
        await delivered(manager)
        let issued = recorder.issuedAlerts.filter { $0.identifier.alertIdentifier == "connectionProblem" }
        XCTAssertEqual(issued.count, 1)
        XCTAssertEqual(issued.first?.interruptionLevel, .timeSensitive)

        let (relaunched, afterRelaunch) = pairedManager(state: LibreCGMManagerState(rawValue: manager.rawState))
        relaunched.libreDeviceConnectionKeepsFailing(failures: 8)
        await delivered(relaunched)
        XCTAssertEqual(afterRelaunch.issuedAlerts, [])

        relaunched.connectionProblemIsOver()
        relaunched.connectionProblemIsOver()
        await delivered(relaunched)
        XCTAssertEqual(afterRelaunch.retractedAlerts.map(\.alertIdentifier), ["connectionProblem"])
        XCTAssertFalse(relaunched.managerState.value.connectionProblemAlertIssued)
    }

    func testAnExpiredOrFailedSensorHasNoConnectionProblem() async {
        let now = Date()
        var expired = LibreCGMManagerState(activatedAt: now - .days(14) - .hours(1), expiresAt: now - .hours(1),
                                           sensorMaxMinutesWearTime: 20_160, latestReadingDate: now - .hours(1))
        expired.connectionProblemAlertIssued = true
        let (manager, recorder) = pairedManager(state: expired)
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()

        // Issued while it still worked, retracted once it has expired
        manager.updateSensorStatus()
        await delivered(manager)
        XCTAssertEqual(manager.sensorHUDStatus, .expired)
        XCTAssertTrue(recorder.retractedAlerts.contains { $0.alertIdentifier == "connectionProblem" })
        XCTAssertFalse(manager.managerState.value.connectionProblemAlertIssued)

        manager.libreDeviceConnectionKeepsFailing(failures: 6)
        await delivered(manager)
        XCTAssertFalse(recorder.issuedAlerts.contains { $0.identifier.alertIdentifier == "connectionProblem" })

        let (failed, failedRecorder) = pairedManager(state: runningSensor)
        failed.lastSensorState.value = .failure
        failed.libreDeviceConnectionKeepsFailing(failures: 6)
        await delivered(failed)
        XCTAssertFalse(failedRecorder.issuedAlerts.contains { $0.identifier.alertIdentifier == "connectionProblem" })
        XCTAssertFalse(failed.managerState.value.connectionProblemAlertIssued)
    }

    func testTheConnectionProblemIsRetractedOnlyForAnEndedSensor() {
        for status in [nil, SensorHUDStatus.warmup, .signalLoss, .notDetected, .notStarted, .expired, .failed] {
            var state = runningSensor
            state.connectionProblemAlertIssued = true
            let plan = state.planLifecycleAlerts(status: status, sensorId: "a", hasSensorReport: true, now: Date())
            let ended = status == .expired || status == .failed
            XCTAssertEqual(plan.retract.contains(.connectionProblem), ended, "\(String(describing: status))")
            XCTAssertEqual(state.connectionProblemAlertIssued, !ended)
        }
    }

    func testDeletingRetractsEveryAlertFirst() async {
        let (manager, recorder) = pairedManager(state: runningSensor)
        await manager.delete()
        XCTAssertEqual(Set(recorder.retractedAlerts.map(\.alertIdentifier)), Set(LibreLifecycleAlert.allCases.map(\.rawValue)))
        XCTAssertTrue(recorder.deletionRequested)
    }

    /// The proxy delivers on its delegate queue
    private func waitUntil(_ condition: @escaping () -> Bool) {
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)], timeout: 5)
    }

    func testScanningIsReportedAsSearchingForASensor() {
        let (manager, recorder) = pairedManager()
        XCTAssertFalse(manager.isSearchingForSensor)
        manager.updateSensorStatus()
        waitUntil { !recorder.statuses.isEmpty }
        let reported = recorder.statuses.count

        manager.libreDeviceStateChanged(.Scanning)
        XCTAssertTrue(manager.isSearchingForSensor)
        waitUntil { recorder.statuses.count == reported + 1 }

        manager.libreDeviceStateChanged(.Scanning)
        manager.libreDeviceStateChanged(.Connecting)
        XCTAssertFalse(manager.isSearchingForSensor)
        waitUntil { recorder.statuses.count == reported + 2 }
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
