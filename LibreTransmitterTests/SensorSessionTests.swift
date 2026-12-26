//
//  SensorSessionTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import OSLog
import UIKit
import XCTest
@testable import LibreTransmitter
import LoopKit

/// Records what the manager tells Loop
nonisolated final class RecordingCGMManagerDelegate: CGMManagerDelegate {
    private let recorded = Locked<(events: [PersistedCgmEvent], statuses: [CGMManagerStatus])>(([], []))
    private let deviceLog = Locked<[(type: DeviceLogEntryType, message: String, identifier: String?)]>([])
    private let alerts = Locked<(issued: [LoopKit.Alert], retracted: [LoopKit.Alert.Identifier], deletionRequested: Bool)>(([], [], false))

    var events: [PersistedCgmEvent] { recorded.value.events }
    var statuses: [CGMManagerStatus] { recorded.value.statuses }
    var deviceLogEntries: [(type: DeviceLogEntryType, message: String, identifier: String?)] { deviceLog.value }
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
                       message: String, completion: ((Error?) -> Void)?) {
        deviceLog.mutate { $0.append((type, message, deviceIdentifier)) }
    }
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

    override class func setUp() {
        super.setUp()
        LibreTransmitterManagerV3.communicationLogStore = nil
    }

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
        // Status updates run on the main queue before they reach the delegate
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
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

    func testCommunicationLogIdentifiersCoverEveryFormTheLogPrints() throws {
        let (manager, _) = pairedManager()
        let defaults = UserDefaults.standard
        let serial = try XCTUnwrap(SensorSerialNumber(withUID: uidA, sensorFamily: .libre2)?.serialNumber)
        let device = "6F1B2C3D-4E5F-4061-8293-A4B5C6D7E8F9"
        defaults.currentSensor = uidA.hexEncodedString()
        defaults.preSelectedSensor = Sensor(uuid: uidA, patchInfo: Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00]), maxAge: 20_160,
                                            macAddress: "A0:B1:C2:D3:E4:F5")
        defaults.preSelectedDevice = device
        manager.transmitterInfoObservable.transmitterMacAddress = "11:22:33:44:55:66"
        manager.sensorInfoObservable.sensorSerial = serial

        let identifiers = manager.communicationLogIdentifiers
        let redaction = LogRedaction(identifiers: identifiers)
        let forms = [uidA.hexEncodedString(), uidA.hexEncodedString().uppercased(), uidA.hex, uidA.toDebugString(), serial,
                     "A0:B1:C2:D3:E4:F5", "a0b1c2d3e4f5", "11:22:33:44:55:66", "112233445566", device]
        for form in forms {
            XCTAssertTrue(identifiers.contains { $0.caseInsensitiveCompare(form) == .orderedSame }, form)
            let redacted = redaction.redact("value: \(form), next")
            XCTAssertFalse(redacted.localizedCaseInsensitiveContains(form), redacted)
            XCTAssertTrue(redacted.hasPrefix("value: ••••") && redacted.hasSuffix(", next"), redacted)
        }
    }

    func testLogKeepsAReplacedSensorsIdentifiersHidden() {
        let (manager, _) = pairedManager()
        let defaults = UserDefaults.standard
        defaults.currentSensor = uidA.hexEncodedString()
        defaults.preSelectedSensor = Sensor(uuid: uidA, patchInfo: Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00]), maxAge: 20_160,
                                            macAddress: "A0:B1:C2:D3:E4:F5")
        defaults.preSelectedDevice = "MiaoMiaoA1"
        manager.logDeviceCommunication("received value: \(uidA.toDebugString())", type: .receive)
        manager.logDeviceCommunication("connected to MiaoMiaoA1 at a0b1c2d3e4f5", type: .connection)

        // Sensor B replaces it, so the log is shown with B's identifiers
        defaults.preSelectedUid = uidB
        defaults.preSelectedSensor = libre2Sensor(uidB)
        defaults.preSelectedDevice = nil
        manager.verifySensorChange(for: uidB, activatedAt: Date())

        let messages = manager.communicationLog.entries.map(\.message)
        XCTAssertEqual(messages.count, 3, "the two lines and the sensor change")
        let identifiersOfA = LibreTransmitterManagerV3.communicationLogIdentifiers(([uidA], ["MiaoMiaoA1", "A0:B1:C2:D3:E4:F5"]))
        for identifier in identifiersOfA where identifier.count >= 6 {
            for message in messages {
                XCTAssertFalse(message.localizedCaseInsensitiveContains(identifier), "\(identifier) in \(message)")
            }
        }
        XCTAssertTrue(messages.contains("connected to ••••A1 at ••••f5"))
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

    func testLoopsDeviceLogGetsTheRedactedMessage() {
        let (manager, recorder) = pairedManager()
        UserDefaults.standard.currentSensor = uidA.hexEncodedString()
        manager.logDeviceCommunication("NFC pairing: sensor \(uidA.hexEncodedString()) paired, MAC A0:B1:C2:D3:E4:F5", type: .connection)

        let logged = recorder.deviceLogEntries.map(\.message)
        XCTAssertEqual(logged, manager.communicationLog.entries.map(\.message))
        XCTAssertEqual(logged.count, 1)
        XCTAssertFalse(logged[0].localizedCaseInsensitiveContains(uidA.hexEncodedString()), logged[0])
        XCTAssertFalse(logged[0].contains("A0:B1:C2:D3:E4:F5"), logged[0])
        XCTAssertEqual(recorder.deviceLogEntries.map(\.identifier), ["••••e0"], "the sensor, masked as in the log")
    }

    func testTheTransmittersMACAddressIsHiddenWhenLoggedFromAnyQueue() {
        let (manager, _) = pairedManager()
        let metadata = LibreTransmitterMetadata(hardware: "1.0", firmware: "2.0", battery: 80, name: "MiaoMiao",
                                                macAddress: "11:22:33:44:55:66", patchInfo: nil, uid: nil)
        manager.setObservables(sensorData: nil, bleData: nil, metaData: metadata)

        DispatchQueue.concurrentPerform(iterations: 20) { index in
            // Without colons only the known address is hidden, nothing shaped like one
            manager.logDeviceCommunication("transmitter 112233445566 sent packet \(index)", type: .receive)
        }
        let messages = manager.communicationLog.entries.map(\.message)
        XCTAssertEqual(messages.count, 20)
        XCTAssertFalse(messages.contains { $0.contains("11:22:33:44:55:66") || $0.contains("112233445566") })
    }

    /// The proxy delivers on its delegate queue
    private func waitUntil(_ condition: @escaping () -> Bool) {
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)], timeout: 5)
    }

    private func logEntry(_ message: String, in manager: LibreTransmitterManagerV3) -> DeviceCommunicationLogEntry? {
        waitUntil { manager.communicationLog.entries.contains { $0.message == message } }
        return manager.communicationLog.entries.first { $0.message == message }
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

    func testAProxyStateChangeReachesTheCommunicationLogAndLoopsDeviceLog() {
        let (manager, recorder) = pairedManager()
        let proxy = LibreTransmitterProxyManager(startsBluetooth: false)
        // Assigning the delegate reports the current state the way every state change does
        proxy.delegate = manager
        XCTAssertEqual(logEntry("Sensor/Transmitter Device change state to: Unassigned", in: manager)?.type, .connection)

        proxy.libreDeviceStateChanged(.Connected)
        let message = "Sensor/Transmitter Device change state to: Connected"
        XCTAssertEqual(logEntry(message, in: manager)?.type, .connection)
        waitUntil { recorder.deviceLogEntries.contains { $0.type == .connection && $0.message == message } }
    }

    func testAPluginLogLineReachesTheCommunicationLogThroughTheProxy() {
        let (manager, recorder) = pairedManager()
        let proxy = LibreTransmitterProxyManager(startsBluetooth: false)
        proxy.delegate = manager

        Logger(forType: Self.self).deviceLog("gen2: session open, enabling notifications on F002", type: .connection, to: proxy)
        Logger(forType: Self.self).deviceLog("libre2: could not decrypt a packet", type: .error, to: proxy)

        XCTAssertEqual(logEntry("gen2: session open, enabling notifications on F002", in: manager)?.type, .connection)
        XCTAssertEqual(logEntry("libre2: could not decrypt a packet", in: manager)?.type, .error)
        waitUntil { recorder.deviceLogEntries.contains { $0.type == .error && $0.message == "libre2: could not decrypt a packet" } }
    }

    func testOnlyARestoredGen2ConnectionIsMadeAgain() {
        func lost(renewsPlugin: Bool = true, isLibre2Direct: Bool = true, isConnected: Bool = true, generation: Int? = 2) -> Bool {
            LibreTransmitterProxyManager.lostGen2Session(renewsPlugin: renewsPlugin, isLibre2Direct: isLibre2Direct,
                                                         isConnected: isConnected, securityGeneration: generation)
        }
        XCTAssertTrue(lost())
        XCTAssertFalse(lost(renewsPlugin: false), "this run's own session")
        XCTAssertFalse(lost(isLibre2Direct: false), "a transmitter, even with a Gen 2 sensor paired before")
        XCTAssertFalse(lost(isConnected: false), "still connecting: no session yet")
        XCTAssertFalse(lost(generation: 1))
        XCTAssertFalse(lost(generation: nil))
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

    func testLoopExpectsAReadingEveryMinuteOnlyFromALibre2SensorWithOneMinuteReadings() {
        typealias Manager = LibreTransmitterManagerV3
        XCTAssertEqual(Manager.expectedGlucoseSampleInterval(isLibre2Direct: true, oneMinuteReadingsEnabled: true), .minutes(1))
        XCTAssertEqual(Manager.expectedGlucoseSampleInterval(isLibre2Direct: true, oneMinuteReadingsEnabled: false), .minutes(5))
        XCTAssertEqual(Manager.expectedGlucoseSampleInterval(isLibre2Direct: false, oneMinuteReadingsEnabled: true), .minutes(5))
        XCTAssertEqual(Manager.expectedGlucoseSampleInterval(isLibre2Direct: false, oneMinuteReadingsEnabled: false), .minutes(5))

        let proxy = LibreTransmitterProxyManager(startsBluetooth: false)
        XCTAssertFalse(proxy.isLibre2Direct)
        proxy.activePlugin = Libre2DirectTransmitter(delegate: proxy, advertisementData: nil)
        XCTAssertTrue(proxy.isLibre2Direct)
        proxy.activePlugin = BubbleTransmitter(delegate: proxy, advertisementData: nil)
        XCTAssertFalse(proxy.isLibre2Direct)
    }

    func testTheStatusNoteNamesWhatNeedsTheUserMostPressingFirst() {
        func note(_ status: SensorHUDStatus?, _ state: BluetoothmanagerState? = .Notifying, searching: Bool = false,
                  paired: Bool = true) -> String? {
            LibreTransmitterManagerV3.shortStatusNote(isPaired: paired, status: status, deviceState: state, isSearching: searching)
        }
        XCTAssertNil(note(nil))
        XCTAssertNil(note(.failed, paired: false))
        XCTAssertNil(note(nil, .powerOff, paired: false))
        XCTAssertEqual(note(.failed, .powerOff), "Sensor failed. Replace it.")
        XCTAssertEqual(note(.expired, .unauthorized), "Sensor expired. Replace it.")
        XCTAssertEqual(note(.signalLoss, .powerOff), "Bluetooth is off. Turn it on to get readings.")
        XCTAssertEqual(note(.notStarted, .unauthorized), "Bluetooth is not allowed. Allow it in Settings.")
        XCTAssertEqual(note(.notDetected, searching: true), "Sensor not found. Check the transmitter sits over it.")
        XCTAssertEqual(note(.notStarted), "Sensor not started. Start it with the Libre app or reader.")
        XCTAssertEqual(note(.warmup, .Scanning, searching: true), "Looking for your sensor. Keep your phone near it.")
        XCTAssertEqual(note(.warmup), "Sensor warming up. Readings start within an hour.")
        XCTAssertEqual(note(.signalLoss, .Disconnected), "No recent readings. Keep your phone near your sensor.")
    }

    func testOnlyAFailedOrExpiredSensorHasAnInoperableDescription() {
        XCTAssertEqual(LibreTransmitterManagerV3.inoperableDescription(status: .failed),
                       "The sensor has failed. Replace it to get readings again.")
        XCTAssertEqual(LibreTransmitterManagerV3.inoperableDescription(status: .expired),
                       "The sensor has expired. Replace it to get readings again.")
        for status in [nil, SensorHUDStatus.notDetected, .notStarted, .warmup, .signalLoss] {
            XCTAssertNil(LibreTransmitterManagerV3.inoperableDescription(status: status))
        }
    }

    func testTurningBluetoothOffAndOnIsReportedWithTheStatusNote() {
        let (manager, recorder) = pairedManager()
        manager.updateSensorStatus()
        waitUntil { !recorder.statuses.isEmpty }
        let reported = recorder.statuses.count

        manager.libreDeviceStateChanged(.powerOff)
        waitUntil { recorder.statuses.count == reported + 1 }
        XCTAssertEqual(manager.shortStatusNote, "Bluetooth is off. Turn it on to get readings.")

        manager.libreDeviceStateChanged(.Disconnected)
        waitUntil { recorder.statuses.count == reported + 2 }
        XCTAssertNil(manager.shortStatusNote)
    }

    func testGoingToTheBackgroundIsLoggedOncePerChange() {
        let (manager, recorder) = pairedManager()
        let lifecycleEntries = { recorder.deviceLogEntries.filter { $0.message.hasPrefix("The app went to the background") } }
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(lifecycleEntries().count, 1)
        XCTAssertEqual(lifecycleEntries().first?.type, .connection)

        manager.appLifecycleChanged(.willEnterForeground)
        manager.appLifecycleChanged(.didEnterBackground)
        XCTAssertEqual(lifecycleEntries().count, 2)
    }

    func testATransmitterLogsNoAppLifecycleEvents() {
        let (manager, recorder) = pairedManager()
        UserDefaults.standard.preSelectedUid = nil
        manager.appLifecycleChanged(.didEnterBackground)
        manager.appLifecycleChanged(.willEnterForeground)
        XCTAssertTrue(recorder.deviceLogEntries.isEmpty, "\(recorder.deviceLogEntries)")
        XCTAssertTrue(manager.communicationLog.entries.isEmpty)
    }
}
