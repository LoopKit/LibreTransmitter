//
//  LibreTransmitterTests.swift
//  LibreTransmitterTests
//
//  Created by Nathan Racklyeft on 5/8/16.
//  Copyright © 2016 Mark Wilson. All rights reserved.
//

import XCTest
import HealthKit
@testable import LibreTransmitter
import LoopKit
import UserNotifications

class LibreTransmitterTests: XCTestCase {

    // Readings are reported up to and including the wear limit minute, then cut off, as the
    // official reader does; an unknown limit (0) cuts off nothing.
    private func reading(_ minutesAgo: Double, now: Date) -> LibreGlucose {
        LibreGlucose(unsmoothedGlucose: 120, glucoseDouble: 120, timestamp: now.addingTimeInterval(-60 * minutesAgo))
    }

    func testGlucoseIsReportedInWholeMgdl() {
        let glucose = LibreGlucose(unsmoothedGlucose: 115.43, glucoseDouble: 115.43, timestamp: Date())
        XCTAssertEqual(glucose.quantity.doubleValue(for: .milligramsPerDeciliter), 115)
        let upper = LibreGlucose(unsmoothedGlucose: 115.5, glucoseDouble: 115.5, timestamp: Date())
        XCTAssertEqual(upper.quantity.doubleValue(for: .milligramsPerDeciliter), 116)
        XCTAssertEqual(glucose.glucoseDouble, 115.43, "trends keep the unrounded value")
    }

    // Libre 2 BLE backfill: nothing while readings arrive on time; after a gap, readings from the
    // packet at least 4.5 minutes apart and from both ends of the gap, newest first.
    func testBLEBackfillOnlyAfterAGap() {
        let now = Date(timeIntervalSince1970: 1_792_000_000)
        // a packet's trend (0, 2, 4, 6, 7, 12, 15 min) and history (e.g. 9, 24, 39 min) readings
        let candidates = [0, 2, 4, 6, 7, 12, 15].map { reading(Double($0), now: now) } + [9, 24, 39].map { reading(Double($0), now: now) }
        typealias M = LibreTransmitterManagerV3
        // on time: last reported 5 minutes ago -> nothing
        XCTAssertTrue(M.bleBackfill(candidates, lastReported: now.addingTimeInterval(-5 * 60), newest: now).isEmpty)
        // no last reported reading -> nothing
        XCTAssertTrue(M.bleBackfill(candidates, lastReported: nil, newest: now).isEmpty)
        // a 30 minute gap: 6, 12 and 24 minutes old (0-4 are too close to the newest, 7 and 9 to 6,
        // 15 to 12; 39 is before the gap)
        let gap30 = M.bleBackfill(candidates, lastReported: now.addingTimeInterval(-30 * 60), newest: now)
        XCTAssertEqual(gap30.map { now.timeIntervalSince($0.startDate) / 60 }, [6, 12, 24])
        // a 50 minute gap reaches the oldest history reading too
        let gap50 = M.bleBackfill(candidates, lastReported: now.addingTimeInterval(-50 * 60), newest: now)
        XCTAssertEqual(gap50.map { now.timeIntervalSince($0.startDate) / 60 }, [6, 12, 24, 39])
        // spacing holds between all picked readings and both ends
        for pair in zip(gap50, gap50.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.0.startDate.timeIntervalSince(pair.1.startDate), M.bleBackfillSpacing)
        }
    }

    func testBLEHistoryDatingAmbiguity() {
        typealias M = LibreTransmitterManagerV3
        XCTAssertFalse(M.historyIsUnambiguous(age: 302))
        XCTAssertFalse(M.historyIsUnambiguous(age: 16_937))
        for age in [300, 301, 303, 310, 316, 16_940] { XCTAssertTrue(M.historyIsUnambiguous(age: age), "\(age)") }
    }

    func testWearLimitCutoff() {
        XCTAssertFalse(LibreTransmitterManagerV3.isPastWearLimit(age: 20_758, maxAge: 20_759))
        XCTAssertFalse(LibreTransmitterManagerV3.isPastWearLimit(age: 20_759, maxAge: 20_759))
        XCTAssertTrue(LibreTransmitterManagerV3.isPastWearLimit(age: 20_760, maxAge: 20_759))
        XCTAssertFalse(LibreTransmitterManagerV3.isPastWearLimit(age: 30_000, maxAge: 0))
    }

    func testSensorStartEventUsesTheSensorsWearTime() {
        let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        typealias M = LibreTransmitterManagerV3
        let fifteenDays = M.sensorStartEvent(sensorId: "abc", activatedAt: activatedAt, maxWearMinutes: 21_600)
        XCTAssertEqual(fifteenDays.expectedLifetime, .days(15))
        XCTAssertEqual(fifteenDays.date, activatedAt)
        XCTAssertEqual(fifteenDays.type, .sensorStart)
        XCTAssertEqual(fifteenDays.deviceIdentifier, "abc")
        XCTAssertEqual(fifteenDays.warmupPeriod, .hours(1))
        XCTAssertEqual(M.sensorStartEvent(sensorId: "abc", activatedAt: activatedAt, maxWearMinutes: 20_160).expectedLifetime, .days(14))
        // Unknown wear time: 14.5 days
        XCTAssertEqual(M.sensorStartEvent(sensorId: "abc", activatedAt: activatedAt, maxWearMinutes: 0).expectedLifetime, .hours(348))
        XCTAssertEqual(M.sensorStartEvent(sensorId: "abc", activatedAt: activatedAt, maxWearMinutes: nil).expectedLifetime, .hours(348))
    }

    private func hudStatus(minutesSinceStart: Double?, minutesLeft: Double?, maxWearMinutes: Int = 20_160,
                           minutesSinceReading: Double?, state: SensorState? = nil, notDetected: Bool = false,
                           isPaired: Bool = true) -> SensorHUDStatus? {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return LibreTransmitterManagerV3.sensorHUDStatus(
            now: now,
            isPaired: isPaired,
            sensorState: state,
            sensorNotDetected: notDetected,
            activatedAt: minutesSinceStart.map { now.addingTimeInterval(-60 * $0) },
            expiresAt: minutesLeft.map { now.addingTimeInterval(60 * $0) },
            maxWearMinutes: maxWearMinutes,
            lastReadingDate: minutesSinceReading.map { now.addingTimeInterval(-60 * $0) })
    }

    func testHUDStatusWhileReadingsArrive() {
        XCTAssertNil(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 1))
        XCTAssertNil(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 6))
        XCTAssertNil(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 1, state: .ready))
        XCTAssertNil(hudStatus(minutesSinceStart: nil, minutesLeft: nil, minutesSinceReading: nil), "nothing known yet")
    }

    func testHUDStatusSignalLossAfterSixMinutesWithoutReading() {
        XCTAssertEqual(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 6.1), .signalLoss)
        XCTAssertEqual(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 600), .signalLoss)
        XCTAssertEqual(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 10, state: .ready), .signalLoss)
        // Sensor details not known yet (after a relaunch): stale data is still signal loss
        XCTAssertEqual(hudStatus(minutesSinceStart: nil, minutesLeft: nil, minutesSinceReading: 30), .signalLoss)
        XCTAssertNil(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 30, isPaired: false))
    }

    func testHUDStatusNoSignalLossBeforeTheFirstReading() {
        XCTAssertNil(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: nil))
        XCTAssertNil(hudStatus(minutesSinceStart: nil, minutesLeft: nil, minutesSinceReading: nil, state: .ready))
    }

    func testHUDStatusWarmupFromTheSensorsState() {
        XCTAssertEqual(hudStatus(minutesSinceStart: 30, minutesLeft: 20_130, minutesSinceReading: nil, state: .starting), .warmup)
        XCTAssertEqual(hudStatus(minutesSinceStart: 0, minutesLeft: 20_160, minutesSinceReading: nil, state: .notYetStarted), .notStarted)
        // The sensor's state wins over the one-hour window either way
        XCTAssertEqual(hudStatus(minutesSinceStart: 75, minutesLeft: 20_085, minutesSinceReading: 45, state: .starting), .warmup)
        XCTAssertNil(hudStatus(minutesSinceStart: 50, minutesLeft: 20_110, minutesSinceReading: 1, state: .ready))
        XCTAssertEqual(hudStatus(minutesSinceStart: 50, minutesLeft: 20_110, minutesSinceReading: 45, state: .ready), .signalLoss)
    }

    func testHUDStatusWarmupForTheFirstHourWhenTheStateIsUnknown() {
        XCTAssertEqual(hudStatus(minutesSinceStart: 0, minutesLeft: 20_160, minutesSinceReading: nil), .warmup)
        XCTAssertEqual(hudStatus(minutesSinceStart: 59.9, minutesLeft: 20_100, minutesSinceReading: nil), .warmup)
        XCTAssertEqual(hudStatus(minutesSinceStart: 59.9, minutesLeft: 20_100, minutesSinceReading: nil, state: .unknown), .warmup)
        XCTAssertNil(hudStatus(minutesSinceStart: 60, minutesLeft: 20_100, minutesSinceReading: 1))
        // A warming sensor gives no readings: not signal loss, even with the previous sensor's old reading
        XCTAssertEqual(hudStatus(minutesSinceStart: 30, minutesLeft: 20_130, minutesSinceReading: 45), .warmup)
        XCTAssertEqual(hudStatus(minutesSinceStart: 61, minutesLeft: 20_099, minutesSinceReading: 45), .signalLoss)
    }

    func testHUDStatusExpiredAtTheWearLimit() {
        XCTAssertNil(hudStatus(minutesSinceStart: 20_159, minutesLeft: 1, minutesSinceReading: 1))
        XCTAssertEqual(hudStatus(minutesSinceStart: 20_160, minutesLeft: 0, minutesSinceReading: 1), .expired)
        // Expired comes before signal loss: an expired sensor stops sending readings
        XCTAssertEqual(hudStatus(minutesSinceStart: 20_400, minutesLeft: -240, minutesSinceReading: 240), .expired)
        // An unknown wear limit (0) never expires the sensor by date
        XCTAssertNil(hudStatus(minutesSinceStart: 20_400, minutesLeft: -20_400, maxWearMinutes: 0, minutesSinceReading: 1))
        XCTAssertNil(hudStatus(minutesSinceStart: 20_400, minutesLeft: 10, minutesSinceReading: 1, isPaired: false))
    }

    func testHUDStatusExpiredFromTheSensorsState() {
        XCTAssertEqual(hudStatus(minutesSinceStart: 20_100, minutesLeft: 60, minutesSinceReading: 20, state: .expired), .expired)
        XCTAssertEqual(hudStatus(minutesSinceStart: nil, minutesLeft: nil, maxWearMinutes: 0, minutesSinceReading: nil,
                                 state: .shutdown), .expired)
    }

    func testHUDStatusFailedAndNotDetected() {
        XCTAssertEqual(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 20, state: .failure), .failed)
        XCTAssertEqual(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 20, notDetected: true), .notDetected)
        XCTAssertNil(hudStatus(minutesSinceStart: 3_000, minutesLeft: 17_160, minutesSinceReading: 20, state: .failure, isPaired: false))
    }

    func testHUDStatusPrecedence() {
        // failed > expired > not detected > warmup > signal loss
        XCTAssertEqual(hudStatus(minutesSinceStart: 20_400, minutesLeft: -240, minutesSinceReading: 240,
                                 state: .failure, notDetected: true), .failed)
        XCTAssertEqual(hudStatus(minutesSinceStart: 20_400, minutesLeft: -240, minutesSinceReading: 240, notDetected: true), .expired)
        XCTAssertEqual(hudStatus(minutesSinceStart: 30, minutesLeft: 20_130, minutesSinceReading: 45, notDetected: true), .notDetected)
        XCTAssertEqual(hudStatus(minutesSinceStart: 30, minutesLeft: 20_130, minutesSinceReading: 45, state: .starting), .warmup)
    }

    func testManagerStateIsRestoredFromRawState() {
        let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let state = LibreCGMManagerState(activatedAt: activatedAt, expiresAt: activatedAt + .days(14),
                                         sensorMaxMinutesWearTime: 20_160, latestReadingDate: activatedAt + .days(2))
        XCTAssertEqual(LibreCGMManagerState(rawValue: state.rawValue), state)
        XCTAssertEqual(LibreCGMManagerState(rawValue: [:]), LibreCGMManagerState())

        let manager = LibreTransmitterManagerV3(rawState: state.rawValue)
        XCTAssertEqual(manager.map { LibreCGMManagerState(rawValue: $0.rawState) }, state)
        XCTAssertEqual(LibreCGMManagerState(rawValue: LibreTransmitterManagerV3().rawState), LibreCGMManagerState(),
                       "a newly set up manager starts without sensor details")
    }

    func testSensorTimesChangeOnlyBeyondMinuteRounding() {
        let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let state = LibreCGMManagerState(activatedAt: activatedAt, expiresAt: activatedAt + .days(14), sensorMaxMinutesWearTime: 20_160)
        var sameSensor = state
        sameSensor.activatedAt = activatedAt + 59
        sameSensor.expiresAt = activatedAt + .days(14) - 61
        sameSensor.latestReadingDate = activatedAt + .days(1)
        XCTAssertFalse(sameSensor.hasDifferentSensorTimes(than: state))

        var newSensor = state
        newSensor.activatedAt = activatedAt + .days(1)
        XCTAssertTrue(newSensor.hasDifferentSensorTimes(than: state))
        var newWearLimit = state
        newWearLimit.sensorMaxMinutesWearTime = 21_600
        XCTAssertTrue(newWearLimit.hasDifferentSensorTimes(than: state))
        XCTAssertTrue(LibreCGMManagerState().hasDifferentSensorTimes(than: state))
    }

    // After a relaunch, before the first Bluetooth reading, the HUD status comes from the persisted state
    private func hudStatusAfterRelaunch(_ saved: LibreCGMManagerState, now: Date) -> SensorHUDStatus? {
        let restored = LibreCGMManagerState(rawValue: saved.rawValue)
        return LibreTransmitterManagerV3.sensorHUDStatus(
            now: now, isPaired: true, sensorState: nil, sensorNotDetected: false,
            activatedAt: restored.activatedAt, expiresAt: restored.expiresAt,
            maxWearMinutes: restored.sensorMaxMinutesWearTime, lastReadingDate: restored.latestReadingDate)
    }

    func testHUDStatusAfterRelaunchPastExpiryIsExpiredNotSignalLoss() {
        let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let expiresAt = activatedAt + .days(14)
        let saved = LibreCGMManagerState(activatedAt: activatedAt, expiresAt: expiresAt, sensorMaxMinutesWearTime: 20_160,
                                         latestReadingDate: expiresAt - .minutes(3))
        XCTAssertEqual(hudStatusAfterRelaunch(saved, now: expiresAt + .hours(2)), .expired)
        XCTAssertEqual(hudStatusAfterRelaunch(saved, now: expiresAt), .expired)
        XCTAssertNil(hudStatusAfterRelaunch(saved, now: expiresAt - .minutes(1)))
    }

    func testHUDStatusAfterRelaunch() {
        let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let warming = LibreCGMManagerState(activatedAt: activatedAt, expiresAt: activatedAt + .days(14), sensorMaxMinutesWearTime: 20_160)
        XCTAssertEqual(hudStatusAfterRelaunch(warming, now: activatedAt + .minutes(20)), .warmup)
        // No reading since pairing: no signal loss
        XCTAssertNil(hudStatusAfterRelaunch(warming, now: activatedAt + .hours(5)))

        var running = warming
        running.latestReadingDate = activatedAt + .days(3)
        XCTAssertNil(hudStatusAfterRelaunch(running, now: activatedAt + .days(3) + .minutes(4)))
        XCTAssertEqual(hudStatusAfterRelaunch(running, now: activatedAt + .days(3) + .minutes(30)), .signalLoss)
    }

    func testTheExpiryIsKeptFromAPacketAtTheWearLimitMinute() throws {
        let defaults = UserDefaults.standard
        let (savedSensor, savedUid, savedDevice) = (defaults.preSelectedSensor, defaults.preSelectedUid, defaults.preSelectedDevice)
        defer {
            defaults.preSelectedSensor = savedSensor
            defaults.preSelectedUid = savedUid
            defaults.preSelectedDevice = savedDevice
        }
        let uid = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
        defaults.preSelectedUid = nil
        defaults.preSelectedDevice = nil
        let manager = LibreTransmitterManagerV3(rawState: LibreCGMManagerState().rawValue)!
        defaults.preSelectedUid = uid
        defaults.preSelectedSensor = Sensor(uuid: uid, patchInfo: Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00]), maxAge: 20_160)

        let before = Date()
        manager.setObservables(sensorData: nil, bleData: (age: 20_160, trend: [], history: [], crcVerified: true), metaData: nil)
        let applied = expectation(description: "observables set on the main queue")
        DispatchQueue.main.async { applied.fulfill() }
        wait(for: [applied], timeout: 5)

        let expiresAt = try XCTUnwrap(manager.managerState.value.expiresAt)
        XCTAssertTrue(expiresAt >= before - 1 && expiresAt <= Date() + 1, "\(expiresAt)")
        XCTAssertEqual(manager.sensorHUDStatus, .expired)
    }

    private let runningSensor = LibreCGMManagerState(
        activatedAt: Date(timeIntervalSince1970: 1_800_000_000),
        expiresAt: Date(timeIntervalSince1970: 1_800_000_000) + .days(14),
        sensorMaxMinutesWearTime: 20_160,
        latestReadingDate: Date(timeIntervalSince1970: 1_800_000_000) + .days(3))

    private func cgmStatus(_ sensorStatus: SensorHUDStatus?, state: LibreCGMManagerState? = nil,
                           isPaired: Bool = true, device: HKDevice? = nil) -> CGMManagerStatus {
        LibreTransmitterManagerV3.cgmManagerStatus(isPaired: isPaired, sensorStatus: sensorStatus,
                                                   state: state ?? runningSensor, device: device)
    }

    func testCGMStatusOfARunningSensor() {
        let device = HKDevice(name: "LibreTransmitter", manufacturer: "Bubble", model: nil, hardwareVersion: nil,
                              firmwareVersion: nil, softwareVersion: nil, localIdentifier: nil, udiDeviceIdentifier: nil)
        let status = cgmStatus(nil, device: device)
        XCTAssertTrue(status.hasValidSensorSession)
        XCTAssertFalse(status.inSensorWarmup)
        XCTAssertFalse(status.isInoperable)
        XCTAssertEqual(status.lastCommunicationDate, runningSensor.latestReadingDate)
        XCTAssertEqual(status.device, device)

        // Signal loss keeps the session: readings can come back without the user
        let signalLoss = cgmStatus(.signalLoss)
        XCTAssertTrue(signalLoss.hasValidSensorSession)
        XCTAssertFalse(signalLoss.isInoperable)
    }

    func testCGMStatusDuringWarmup() {
        var warming = runningSensor
        warming.latestReadingDate = nil
        let status = cgmStatus(.warmup, state: warming)
        XCTAssertTrue(status.hasValidSensorSession)
        XCTAssertTrue(status.inSensorWarmup)
        XCTAssertFalse(status.isInoperable)
        XCTAssertNil(status.lastCommunicationDate)
    }

    func testCGMStatusOfAnExpiredOrFailedSensor() {
        for sensorStatus in [SensorHUDStatus.expired, .failed] {
            let status = cgmStatus(sensorStatus)
            XCTAssertFalse(status.hasValidSensorSession, "\(sensorStatus)")
            XCTAssertTrue(status.isInoperable, "\(sensorStatus)")
            XCTAssertFalse(status.inSensorWarmup, "\(sensorStatus)")
            XCTAssertEqual(status.lastCommunicationDate, runningSensor.latestReadingDate)
        }
    }

    func testCGMStatusOfASensorNotStartedOrNotDetected() {
        for sensorStatus in [SensorHUDStatus.notStarted, .notDetected] {
            let status = cgmStatus(sensorStatus)
            XCTAssertFalse(status.hasValidSensorSession, "\(sensorStatus)")
            XCTAssertFalse(status.isInoperable, "\(sensorStatus)")
            XCTAssertFalse(status.inSensorWarmup, "\(sensorStatus)")
        }
    }

    func testCGMStatusWithoutASensor() {
        // Not paired
        for sensorStatus in [nil, SensorHUDStatus.warmup, .expired, .failed] {
            let status = cgmStatus(sensorStatus, isPaired: false)
            XCTAssertFalse(status.hasValidSensorSession)
            XCTAssertFalse(status.inSensorWarmup)
            XCTAssertFalse(status.isInoperable)
        }
        // Paired, but no sensor data yet
        let status = cgmStatus(nil, state: LibreCGMManagerState())
        XCTAssertFalse(status.hasValidSensorSession)
        XCTAssertFalse(status.isInoperable)
        XCTAssertNil(status.lastCommunicationDate)
    }

    // After a relaunch, before Bluetooth connects, the status comes from the persisted state
    private func cgmStatusAfterRelaunch(_ saved: LibreCGMManagerState, now: Date) -> CGMManagerStatus {
        let restored = LibreCGMManagerState(rawValue: saved.rawValue)
        return cgmStatus(hudStatusAfterRelaunch(saved, now: now), state: restored)
    }

    func testCGMStatusAfterRelaunch() throws {
        let activatedAt = try XCTUnwrap(runningSensor.activatedAt)
        let running = cgmStatusAfterRelaunch(runningSensor, now: activatedAt + .days(3) + .minutes(2))
        XCTAssertTrue(running.hasValidSensorSession)
        XCTAssertFalse(running.isInoperable)
        XCTAssertEqual(running.lastCommunicationDate, runningSensor.latestReadingDate)
        XCTAssertTrue(cgmStatusAfterRelaunch(runningSensor, now: activatedAt + .days(3) + .minutes(30)).hasValidSensorSession,
                      "signal loss")

        var warming = runningSensor
        warming.latestReadingDate = nil
        let warmup = cgmStatusAfterRelaunch(warming, now: activatedAt + .minutes(20))
        XCTAssertTrue(warmup.hasValidSensorSession)
        XCTAssertTrue(warmup.inSensorWarmup)

        let expired = cgmStatusAfterRelaunch(runningSensor, now: activatedAt + .days(14) + .hours(2))
        XCTAssertFalse(expired.hasValidSensorSession)
        XCTAssertTrue(expired.isInoperable)
    }

    func testCGMStatusIsEqualForTheSameSensorAndDevice() {
        // The manager notifies Loop only when the status differs, so equal inputs must give equal statuses
        func device() -> HKDevice {
            HKDevice(name: "LibreTransmitter", manufacturer: "Bubble", model: nil, hardwareVersion: "1",
                     firmwareVersion: "2", softwareVersion: nil, localIdentifier: "id", udiDeviceIdentifier: nil)
        }
        XCTAssertEqual(cgmStatus(nil, device: device()), cgmStatus(nil, device: device()))
        var newReading = runningSensor
        newReading.latestReadingDate = runningSensor.latestReadingDate.map { $0 + .minutes(5) }
        XCTAssertNotEqual(cgmStatus(nil, device: device()), cgmStatus(nil, state: newReading, device: device()))
    }

    func testCriticalBadgeForFailedExpiredAndNotDetected() {
        XCTAssertTrue(SensorHUDStatus.failed.hasCriticalBadge)
        XCTAssertTrue(SensorHUDStatus.expired.hasCriticalBadge)
        XCTAssertTrue(SensorHUDStatus.notDetected.hasCriticalBadge)
        XCTAssertFalse(SensorHUDStatus.notStarted.hasCriticalBadge)
        XCTAssertFalse(SensorHUDStatus.warmup.hasCriticalBadge)
        XCTAssertFalse(SensorHUDStatus.signalLoss.hasCriticalBadge)
        let noStatus: SensorHUDStatus? = nil
        XCTAssertNotEqual(noStatus?.hasCriticalBadge, true)
    }

    func testExpiringSoonBadgeInTheLastTwoHours() {
        XCTAssertEqual(SensorHUDBadge.badge(for: nil, timeLeft: .minutes(119)), .expiringSoon)
        XCTAssertEqual(SensorHUDBadge.badge(for: nil, timeLeft: .minutes(1)), .expiringSoon)
        XCTAssertEqual(SensorHUDBadge.badge(for: .signalLoss, timeLeft: .minutes(30)), .expiringSoon)
        XCTAssertNil(SensorHUDBadge.badge(for: nil, timeLeft: .hours(2)))
        XCTAssertNil(SensorHUDBadge.badge(for: nil, timeLeft: .days(3)))
        XCTAssertNil(SensorHUDBadge.badge(for: nil, timeLeft: 0), "expired")
        XCTAssertNil(SensorHUDBadge.badge(for: nil, timeLeft: nil), "end date unknown")
        XCTAssertEqual(SensorHUDBadge.expiringSoon.state, .warning, "unlike a failed or expired sensor")
        XCTAssertEqual(SensorHUDBadge.critical.state, .critical)
    }

    func testCriticalBadgeTakesPrecedenceOverExpiringSoon() {
        for status in [SensorHUDStatus.failed, .expired, .notDetected] {
            XCTAssertEqual(SensorHUDBadge.badge(for: status, timeLeft: .minutes(30)), .critical)
            XCTAssertEqual(SensorHUDBadge.badge(for: status, timeLeft: nil), .critical)
        }
        XCTAssertNil(SensorHUDBadge.badge(for: .warmup, timeLeft: nil))
    }

    private func sensorIssueEvent(_ status: SensorHUDStatus?, sensorId: String? = "abc", reportedFor: String? = nil,
                                  reportedCode: String? = nil) -> PersistedCgmEvent? {
        LibreTransmitterManagerV3.sensorIssueEvent(status: status, sensorId: sensorId, reportedFor: reportedFor,
                                                   reportedCode: reportedCode, date: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testSensorIssueEventOnEnteringFailedOrNotDetected() throws {
        let failed = try XCTUnwrap(sensorIssueEvent(.failed))
        XCTAssertEqual(failed.type, .sensorIssue)
        XCTAssertEqual(failed.deviceIdentifier, "abc")
        XCTAssertEqual(failed.date, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(failed.error?.code, "sensorFailed")
        XCTAssertEqual(failed.error?.isFatal, true)

        let notDetected = try XCTUnwrap(sensorIssueEvent(.notDetected))
        XCTAssertEqual(notDetected.error?.code, "sensorNotDetected")
        XCTAssertEqual(notDetected.error?.isFatal, false)
        // From one issue to the other
        XCTAssertEqual(sensorIssueEvent(.notDetected, reportedFor: "abc", reportedCode: "sensorFailed")?.error?.code, "sensorNotDetected")
        XCTAssertEqual(sensorIssueEvent(.failed, reportedFor: "abc", reportedCode: "sensorNotDetected")?.error?.code, "sensorFailed")
        // The same issue reported for another sensor
        XCTAssertNotNil(sensorIssueEvent(.failed, reportedFor: "def", reportedCode: "sensorFailed"))
    }

    func testNoSensorIssueEventWhileInTheStateOrForOtherStates() {
        // Still in the state, also after a relaunch: the issue recorded is saved
        XCTAssertNil(sensorIssueEvent(.failed, reportedFor: "abc", reportedCode: "sensorFailed"))
        XCTAssertNil(sensorIssueEvent(.notDetected, reportedFor: "abc", reportedCode: "sensorNotDetected"))
        for status: SensorHUDStatus? in [nil, .expired, .notStarted, .warmup, .signalLoss] {
            XCTAssertNil(sensorIssueEvent(status))
        }
        XCTAssertNil(sensorIssueEvent(.failed, sensorId: nil), "no sensor known")
    }

    func testSensorIssueClearsOnlyOnceTheTransmitterReportsTheSensorWorking() {
        typealias M = LibreTransmitterManagerV3
        XCTAssertTrue(M.sensorIssueHasCleared(status: nil, hasSensorReport: true))
        XCTAssertTrue(M.sensorIssueHasCleared(status: .signalLoss, hasSensorReport: true))
        XCTAssertFalse(M.sensorIssueHasCleared(status: .failed, hasSensorReport: true))
        XCTAssertFalse(M.sensorIssueHasCleared(status: .notDetected, hasSensorReport: true))
        // After a relaunch, before the transmitter reports, the status comes from saved dates only
        XCTAssertFalse(M.sensorIssueHasCleared(status: nil, hasSensorReport: false))
    }

    private func lifecycleProgress(_ status: SensorHUDStatus?, minutesSinceStart: Double?, minutesLeft: Double? = nil,
                                   maxWearMinutes: Int = 20_160) -> SensorLifecycleProgress? {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let activatedAt = minutesSinceStart.map { now - .minutes($0) }
        let expiresAt = minutesLeft.map { now + .minutes($0) }
            ?? activatedAt.map { $0 + .minutes(Double(maxWearMinutes)) }
        return SensorLifecycleProgress.hud(now: now, status: status, activatedAt: activatedAt, expiresAt: expiresAt,
                                           maxWearMinutes: maxWearMinutes)
    }

    func testWarmupProgress() throws {
        let start = try XCTUnwrap(lifecycleProgress(.warmup, minutesSinceStart: 0))
        XCTAssertEqual(start.phase, .warmup)
        XCTAssertEqual(start.percentComplete, 0)
        XCTAssertEqual(start.timeRemaining, .hours(1))
        XCTAssertEqual(start.progressState, .normalCGM)

        let half = try XCTUnwrap(lifecycleProgress(.warmup, minutesSinceStart: 15))
        XCTAssertEqual(half.percentComplete, 0.25, accuracy: 1e-9)
        XCTAssertEqual(half.timeRemaining, .minutes(45), accuracy: 1e-6)

        // The sensor still reports starting after the hour
        let late = try XCTUnwrap(lifecycleProgress(.warmup, minutesSinceStart: 75))
        XCTAssertEqual(late.percentComplete, 1)
        XCTAssertEqual(late.timeRemaining, 0)

        XCTAssertNil(lifecycleProgress(.warmup, minutesSinceStart: nil), "start unknown")
        XCTAssertNil(SensorLifecycleProgress.warmup(now: Date(), status: .signalLoss, activatedAt: Date()))
        XCTAssertEqual(SensorLifecycleProgress.warmup(now: Date(), status: .warmup, activatedAt: Date())?.phase, .warmup)
    }

    func testNoLifecycleProgressDuringMostOfTheSensorsLife() {
        XCTAssertNil(lifecycleProgress(nil, minutesSinceStart: 60))
        XCTAssertNil(lifecycleProgress(nil, minutesSinceStart: 3_000))
        XCTAssertNil(lifecycleProgress(.signalLoss, minutesSinceStart: 3_000))
        XCTAssertNil(lifecycleProgress(nil, minutesSinceStart: 17_000, minutesLeft: 48 * 60), "48 hours left")
        XCTAssertNil(lifecycleProgress(nil, minutesSinceStart: 20_000, minutesLeft: 60, maxWearMinutes: 0), "wear limit unknown")
        XCTAssertNil(lifecycleProgress(nil, minutesSinceStart: nil, minutesLeft: 60))
    }

    func testEndOfLifeProgressInTheLastTwoDays() throws {
        let twoDays = try XCTUnwrap(lifecycleProgress(nil, minutesSinceStart: 20_160 - 47 * 60))
        XCTAssertEqual(twoDays.phase, .endOfLife)
        XCTAssertEqual(twoDays.progressState, .normalCGM)
        XCTAssertEqual(twoDays.timeRemaining, .hours(47), accuracy: 1e-6)
        XCTAssertEqual(twoDays.percentComplete, Double(20_160 - 47 * 60) / 20_160, accuracy: 1e-9)

        let lastDay = try XCTUnwrap(lifecycleProgress(nil, minutesSinceStart: 20_160 - 23 * 60))
        XCTAssertEqual(lastDay.progressState, .warning)
        XCTAssertEqual(lifecycleProgress(.signalLoss, minutesSinceStart: 20_150)?.progressState, .warning)
    }

    func testExpiredProgressIsFullAndCritical() {
        let expired = SensorLifecycleProgress(phase: .endOfLife, percentComplete: 1, timeRemaining: 0, progressState: .critical)
        XCTAssertEqual(lifecycleProgress(.expired, minutesSinceStart: 20_200), expired)
        XCTAssertEqual(lifecycleProgress(.expired, minutesSinceStart: nil), expired, "expired by the sensor's own state")
        XCTAssertEqual(lifecycleProgress(nil, minutesSinceStart: 20_160), expired)
    }

    private func sensorEndEvent(_ status: SensorHUDStatus?, sensorId: String? = "abc", endReportedFor: String? = nil,
                                minutesPastExpiry: Double? = 30, maxWearMinutes: Int = 20_160) -> PersistedCgmEvent? {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return LibreTransmitterManagerV3.sensorEndEvent(
            status: status, sensorId: sensorId, endReportedFor: endReportedFor,
            expiresAt: minutesPastExpiry.map { now - .minutes($0) }, maxWearMinutes: maxWearMinutes, now: now)
    }

    func testSensorEndEventWhenTheSensorExpires() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let event = try XCTUnwrap(sensorEndEvent(.expired))
        XCTAssertEqual(event.type, .sensorEnd)
        XCTAssertEqual(event.deviceIdentifier, "abc")
        XCTAssertEqual(event.date, now - .minutes(30), "dated at the sensor's expiry")
        XCTAssertNil(event.failureMessage)

        // Expiry not known, or the sensor says it expired before its end date: now
        XCTAssertEqual(sensorEndEvent(.expired, minutesPastExpiry: nil)?.date, now)
        XCTAssertEqual(sensorEndEvent(.expired, minutesPastExpiry: -60)?.date, now)
        XCTAssertEqual(sensorEndEvent(.expired, maxWearMinutes: 0)?.date, now)
    }

    func testSensorEndEventWhenTheSensorFails() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let event = try XCTUnwrap(sensorEndEvent(.failed, minutesPastExpiry: -600))
        XCTAssertEqual(event.type, .sensorEnd)
        XCTAssertEqual(event.date, now)
        XCTAssertNotNil(event.failureMessage)
        // Even past its expiry date, a failure ends the session now
        XCTAssertEqual(sensorEndEvent(.failed)?.date, now)
    }

    func testNoSensorEndEventWhileTheSessionRuns() {
        for status: SensorHUDStatus? in [nil, .notDetected, .notStarted, .warmup, .signalLoss] {
            XCTAssertNil(sensorEndEvent(status), "\(String(describing: status))")
        }
        XCTAssertNil(sensorEndEvent(.expired, sensorId: nil), "no sensor known")
    }

    func testSensorEndEventIsRecordedOncePerSensor() {
        XCTAssertNil(sensorEndEvent(.expired, endReportedFor: "abc"))
        XCTAssertNil(sensorEndEvent(.failed, endReportedFor: "abc"), "an expired sensor that then fails")
        // A new sensor that has ended
        XCTAssertNotNil(sensorEndEvent(.expired, sensorId: "def", endReportedFor: "abc"))
    }

    func testSensorEndEventIsNotRecordedAgainAfterARelaunch() {
        var state = runningSensor
        state.sensorEndReportedFor = "abc"
        let restored = LibreCGMManagerState(rawValue: state.rawValue)
        XCTAssertEqual(restored.sensorEndReportedFor, "abc")
        XCTAssertNil(sensorEndEvent(.expired, endReportedFor: restored.sensorEndReportedFor))
        XCTAssertNil(LibreCGMManagerState(rawValue: runningSensor.rawValue).sensorEndReportedFor)
    }

    // The status follows the clock, but the end is recorded once however the clock moves
    func testClockSteppedPastTheExpiryAndBack() throws {
        let expiresAt = try XCTUnwrap(runningSensor.expiresAt)
        func status(at now: Date) -> SensorHUDStatus? {
            LibreTransmitterManagerV3.sensorHUDStatus(
                now: now, isPaired: true, sensorState: nil, sensorNotDetected: false, activatedAt: runningSensor.activatedAt,
                expiresAt: expiresAt, maxWearMinutes: 20_160, lastReadingDate: now - .minutes(1))
        }
        func endEvent(at now: Date, reportedFor: String?) -> PersistedCgmEvent? {
            LibreTransmitterManagerV3.sensorEndEvent(status: status(at: now), sensorId: "abc", endReportedFor: reportedFor,
                                                     expiresAt: expiresAt, maxWearMinutes: 20_160, now: now)
        }

        let ahead = expiresAt + .hours(3)
        XCTAssertEqual(status(at: ahead), .expired)
        XCTAssertEqual(endEvent(at: ahead, reportedFor: nil)?.date, expiresAt, "dated at the expiry, not the clock")
        XCTAssertTrue(cgmStatus(status(at: ahead)).isInoperable)

        // Back before the expiry: running again, and the end stays recorded
        let back = expiresAt - .hours(1)
        XCTAssertNil(status(at: back))
        XCTAssertFalse(cgmStatus(status(at: back)).isInoperable)
        XCTAssertNil(endEvent(at: back, reportedFor: "abc"))
        XCTAssertNil(endEvent(at: expiresAt + .minutes(1), reportedFor: "abc"), "not recorded a second time")
        XCTAssertEqual(SensorLifecycleProgress.hud(now: back, status: status(at: back), activatedAt: runningSensor.activatedAt,
                                                   expiresAt: expiresAt, maxWearMinutes: 20_160)?.timeRemaining, .hours(1))
    }

    func testManagerStateDecodesWhatItCanOfIncompleteRawState() throws {
        let activatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let previous = LibreSensorRecord(serial: "3MH0001", activatedAt: activatedAt - .days(14), endedAt: activatedAt,
                                         endReason: .expired)
        let full = LibreCGMManagerState(
            activatedAt: activatedAt, expiresAt: activatedAt + .days(14), sensorMaxMinutesWearTime: 20_160,
            latestReadingDate: activatedAt + .days(1), sensorEndReportedFor: "abc", sensorEndReason: .failed,
            sensorSerial: "3MH0002", previousSensor: previous, unpairedSensor: previous,
            sensorIssueReportedFor: "abc", sensorIssueCode: "sensorFailed", lifecycleAlertsScheduledFor: "abc|1800000000",
            sensorFailedAlertIssuedFor: "abc", sensorExpiredAlertIssuedFor: "abc", connectionProblemAlertIssued: true)
        XCTAssertEqual(LibreCGMManagerState(rawValue: full.rawValue), full)

        func decoded(_ change: (inout CGMManager.RawStateValue) -> Void) -> LibreCGMManagerState {
            var raw = full.rawValue
            change(&raw)
            return LibreCGMManagerState(rawValue: raw)
        }
        func decodedChangingPreviousSensor(_ change: @escaping (inout [String: Any]) -> Void) -> LibreCGMManagerState {
            decoded { raw in
                var previous = raw["previousSensor"] as? [String: Any] ?? [:]
                change(&previous)
                raw["previousSensor"] = previous
            }
        }

        var expected = full
        expected.sensorMaxMinutesWearTime = 0
        XCTAssertEqual(decoded { $0["sensorMaxMinutesWearTime"] = nil }, expected, "no wear limit")

        expected = full
        expected.previousSensor = nil
        XCTAssertEqual(decodedChangingPreviousSensor { $0["endedAt"] = nil }, expected, "a previous sensor without its end is dropped alone")

        expected = full
        expected.previousSensor?.serial = nil
        XCTAssertEqual(decodedChangingPreviousSensor { $0["serial"] = nil }, expected, "a previous sensor without a serial")

        expected = full
        expected.previousSensor = nil
        XCTAssertEqual(decodedChangingPreviousSensor { $0["endReason"] = "lost" }, expected, "an end reason this version does not know")

        expected = full
        expected.sensorEndReason = nil
        XCTAssertEqual(decoded { $0["sensorEndReason"] = "lost" }, expected)

        for key in full.rawValue.keys {
            let state = decoded { $0[key] = nil }
            XCTAssertEqual(state.rawValue.count, full.rawValue.count - (key == "sensorMaxMinutesWearTime" ? 0 : 1), key)
        }
    }

    func testSensorChangeForgetsTheReportedSensorEnd() throws {
        let previousSensor = UserDefaults.standard.currentSensor
        defer { UserDefaults.standard.currentSensor = previousSensor }
        UserDefaults.standard.currentSensor = "abc"
        var state = runningSensor
        state.sensorEndReportedFor = "abc"
        let manager = try XCTUnwrap(LibreTransmitterManagerV3(rawState: state.rawValue))

        manager.verifySensorChange(for: Data([0x01, 0x02]), activatedAt: Date())
        XCTAssertNil(manager.managerState.value.sensorEndReportedFor)
        XCTAssertEqual(UserDefaults.standard.currentSensor, "0102")
    }

    func testSensorChangeKeepsThePreviousSensor() throws {
        let previousSensor = UserDefaults.standard.currentSensor
        defer { UserDefaults.standard.currentSensor = previousSensor }
        UserDefaults.standard.currentSensor = "abc"
        var state = runningSensor
        state.sensorSerial = "3MH0001"
        let manager = try XCTUnwrap(LibreTransmitterManagerV3(rawState: state.rawValue))

        manager.verifySensorChange(for: Data([0x01, 0x02]), activatedAt: Date())
        let record = try XCTUnwrap(manager.previousSensor)
        XCTAssertEqual(record, LibreSensorRecord(serial: "3MH0001", activatedAt: runningSensor.activatedAt,
                                                 endedAt: try XCTUnwrap(runningSensor.latestReadingDate), endReason: .replaced))
        XCTAssertNil(manager.managerState.value.sensorSerial, "the new sensor's serial is not known yet")

        // A relaunch keeps it, and a reading from the same sensor leaves it
        let relaunched = try XCTUnwrap(LibreTransmitterManagerV3(rawState: manager.rawState))
        XCTAssertEqual(relaunched.previousSensor, record)
        relaunched.verifySensorChange(for: Data([0x01, 0x02]), activatedAt: Date())
        XCTAssertEqual(relaunched.previousSensor, record)
    }

    func testFirstSensorHasNoPreviousSensor() throws {
        let previousSensor = UserDefaults.standard.currentSensor
        defer { UserDefaults.standard.currentSensor = previousSensor }
        UserDefaults.standard.currentSensor = nil
        let manager = try XCTUnwrap(LibreTransmitterManagerV3(rawState: runningSensor.rawValue))
        manager.verifySensorChange(for: Data([0x01, 0x02]), activatedAt: Date())
        XCTAssertNil(manager.previousSensor)
    }

    func testPreviousSensorEndReason() throws {
        let expiresAt = try XCTUnwrap(runningSensor.expiresAt)
        let now = expiresAt + .hours(5)
        var state = runningSensor
        state.sensorEndReportedFor = "abc"
        state.sensorEndReason = .expired
        XCTAssertEqual(state.currentSensorRecord(sensorId: "abc", now: now)?.endReason, .expired)
        XCTAssertEqual(state.currentSensorRecord(sensorId: "abc", now: now)?.endedAt, expiresAt, "ended at its expiry")

        state.sensorEndReason = .failed
        XCTAssertEqual(state.currentSensorRecord(sensorId: "abc", now: now)?.endReason, .failed)
        XCTAssertEqual(state.currentSensorRecord(sensorId: "abc", now: now)?.endedAt, runningSensor.latestReadingDate,
                       "ended at its last reading")

        XCTAssertEqual(state.currentSensorRecord(sensorId: "def", now: now)?.endReason, .replaced, "another sensor's end")
        XCTAssertNil(LibreCGMManagerState().currentSensorRecord(sensorId: "abc", now: now), "nothing known")
    }

    // Pairing clears the sensor's dates first, so the sensor is set aside until a different one follows
    func testPairingADifferentSensorKeepsThePreviousSensor() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000) + .days(4)
        var state = runningSensor
        state.sensorSerial = "3MH0001"
        let reset = LibreCGMManagerState(rawValue: state.resetForPairing(currentSensor: "abc", now: now).rawValue)
        XCTAssertNil(reset.activatedAt)
        XCTAssertNil(reset.previousSensor)

        var changed = reset
        changed.archiveSensor("abc", now: now)
        XCTAssertEqual(changed.previousSensor?.serial, "3MH0001")
        XCTAssertEqual(changed.previousSensor?.activatedAt, runningSensor.activatedAt)
        XCTAssertEqual(changed.previousSensor?.endReason, .replaced)
        XCTAssertNil(changed.unpairedSensor)

        // Pairing again before a reading keeps what was set aside
        XCTAssertEqual(reset.resetForPairing(currentSensor: "abc", now: now).unpairedSensor, reset.unpairedSensor)
    }

    func testDebugDescriptionLeavesOutSensorIdentifiers() throws {
        let uid = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
        let serial = try XCTUnwrap(SensorSerialNumber(withUID: uid, sensorFamily: .libre2)?.serialNumber)
        let previousSensor = UserDefaults.standard.currentSensor
        defer { UserDefaults.standard.currentSensor = previousSensor }
        UserDefaults.standard.currentSensor = uid.hexEncodedString()

        let description = LibreTransmitterManagerV3().debugDescription
        XCTAssertFalse(description.contains("Testdata"))
        XCTAssertFalse(description.contains(uid.hexEncodedString()))
        XCTAssertFalse(description.contains(serial))
        XCTAssertTrue(description.contains("Current sensor: set"))
    }

    // As G7SensorKit: late past 10 whole minutes, wrong past 20
    func testReadingAgeLevel() {
        XCTAssertEqual(ReadingAgeLevel(age: 0), .normal)
        XCTAssertEqual(ReadingAgeLevel(age: .minutes(10) + 59), .normal)
        XCTAssertEqual(ReadingAgeLevel(age: .minutes(11)), .warning)
        XCTAssertEqual(ReadingAgeLevel(age: .minutes(20) + 59), .warning)
        XCTAssertEqual(ReadingAgeLevel(age: .minutes(21)), .critical)
        XCTAssertEqual(ReadingAgeLevel(age: .hours(3)), .critical)
    }

    func testOutOfRangeReadingsShowLowAndHigh() {
        XCTAssertEqual(GlucoseInfo.outOfRangeText(for: .belowRange), "LOW")
        XCTAssertEqual(GlucoseInfo.outOfRangeText(for: .aboveRange), "HIGH")
        XCTAssertNil(GlucoseInfo.outOfRangeText(for: nil))
        let low = LibreGlucose.rangeCondition(for: 39.4)
        XCTAssertEqual(GlucoseInfo.outOfRangeText(for: low), "LOW")
        XCTAssertNil(GlucoseInfo.outOfRangeText(for: LibreGlucose.rangeCondition(for: 39.5)), "shown as 40")
    }

    func testNewSensorNotificationWaitsAsLongAsTheWarmup() {
        XCTAssertEqual(GlucoseAlgorithm.warmupInterval, .hours(1))
        XCTAssertEqual(NotificationHelper.sensorChangeBody, "Please wait up to an hour before glucose readings are available.")
    }

    func testNotificationPermissionProblems() {
        func problem(authorized: Bool = true, alerts: UNNotificationSetting = .enabled, critical: UNNotificationSetting = .notSupported,
                     timeSensitive: UNNotificationSetting = .enabled) -> NotificationPermissionStatus.Problem? {
            NotificationPermissionStatus(authorized: authorized, alerts: alerts, criticalAlerts: critical, timeSensitive: timeSensitive).problem
        }
        XCTAssertNil(problem())
        XCTAssertEqual(problem(authorized: false), .notificationsOff)
        XCTAssertEqual(problem(alerts: .disabled), .notificationsOff)
        XCTAssertEqual(problem(timeSensitive: .disabled), .timeSensitiveOff)
        XCTAssertNil(problem(critical: .enabled, timeSensitive: .disabled), "critical alerts get through a Focus")
        XCTAssertNil(problem(timeSensitive: .notSupported), "nothing the user can turn on")
    }

    override class func setUp() {
        super.setUp()
        LibreTransmitterManagerV3.communicationLogStore = nil
    }

    override func setUp() {
        super.setUp()
        // A selection left by an interrupted run would make managers start Bluetooth, which tests cannot
        UserDefaults.standard.preSelectedDevice = nil
        UserDefaults.standard.preSelectedUid = nil
        SelectionState.shared.selectedUID = nil
    }

    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
        super.tearDown()
    }

    func testDirectUpdateIntervals() {
        XCTAssertEqual(Features.minimumDirectUpdateInterval(oneMinuteReadingsEnabled: true), 48)
        XCTAssertEqual(Features.minimumDirectUpdateInterval(oneMinuteReadingsEnabled: false), 270)
    }

    func testGlucoseSmoothingDefaultsToTemperatureWhenNothingWasStored() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)

        XCTAssertEqual(defaults.glucoseSmoothingMode, .temperature)
        XCTAssertFalse(defaults.glucoseSmoothingEnabled)
        XCTAssertTrue(defaults.temperatureSmoothingEnabled)
    }

    func testGlucoseSmoothingKeepsAChosenModeOverTheOldSetting() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)

        defaults.set(false, forKey: "com.loopkit.libreGlucoseSmoothingEnabled")
        defaults.glucoseSmoothingMode = .glucose
        XCTAssertEqual(defaults.glucoseSmoothingMode, .glucose)

        defaults.set(true, forKey: "com.loopkit.libreGlucoseSmoothingEnabled")
        defaults.glucoseSmoothingMode = .off
        XCTAssertEqual(defaults.glucoseSmoothingMode, .off)

        defaults.glucoseSmoothingMode = .temperature
        XCTAssertEqual(defaults.glucoseSmoothingMode, .temperature)
    }

    func testGlucoseSmoothingModes() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)

        defaults.glucoseSmoothingMode = .temperature
        XCTAssertFalse(defaults.glucoseSmoothingEnabled)
        XCTAssertTrue(defaults.temperatureSmoothingEnabled)

        defaults.glucoseSmoothingMode = .glucose
        XCTAssertTrue(defaults.glucoseSmoothingEnabled)
        XCTAssertFalse(defaults.temperatureSmoothingEnabled)

        defaults.glucoseSmoothingMode = .off
        XCTAssertFalse(defaults.glucoseSmoothingEnabled)
        XCTAssertFalse(defaults.temperatureSmoothingEnabled)
    }

    func testGlucoseSmoothingTurnedOffBeforeTheModeIsOff() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)

        defaults.set(false, forKey: "com.loopkit.libreGlucoseSmoothingEnabled")
        XCTAssertEqual(defaults.glucoseSmoothingMode, .off)
    }

    func testGlucoseSmoothingTurnedOnBeforeTheModeStaysGlucose() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)

        defaults.set(true, forKey: "com.loopkit.libreGlucoseSmoothingEnabled")
        XCTAssertEqual(defaults.glucoseSmoothingMode, .glucose)
    }

    func testGlucoseSmoothingIgnoresAnUnknownStoredMode() {
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)

        defaults.set("median", forKey: "com.loopkit.libreGlucoseSmoothingMode")
        XCTAssertEqual(defaults.glucoseSmoothingMode, .temperature)
        defaults.set(false, forKey: "com.loopkit.libreGlucoseSmoothingEnabled")
        XCTAssertEqual(defaults.glucoseSmoothingMode, .off)
    }

    func testTrendUsesSmoothedGlucoseValues() {
        let current = glucose(minutes: 0, unsmoothed: 200, smoothed: 110)
        let previous = glucose(minutes: -5, unsmoothed: 100, smoothed: 100)

        XCTAssertEqual(LibreGlucose.calculateSlopeByMinute(current: current, last: previous), 2)
        XCTAssertEqual(current.GetGlucoseTrend(last: previous), .up)
    }

    func testVeryFastRiseProducesTripleUpTrend() {
        let current = glucose(minutes: 0, smoothed: 120)
        let previous = glucose(minutes: -5, smoothed: 100)

        XCTAssertEqual(current.GetGlucoseTrend(last: previous), .upUpUp)
    }

    func testRecentTrendUsesFiveMinuteComparisonInsteadOfOneMinuteNoise() {
        let glucoses = [
            glucose(minutes: 0, smoothed: 100),
            glucose(minutes: -1, smoothed: 110),
            glucose(minutes: -5, smoothed: 100),
            glucose(minutes: -15, smoothed: 70)
        ]

        let result = LibreGlucose.calculateRecentTrend(in: glucoses)

        XCTAssertEqual(result?.rate, 0)
        XCTAssertEqual(result?.trend, .flat)
    }

    func testRecentTrendAllowsNearestPointWithinCadenceTolerance() {
        let glucoses = [
            glucose(minutes: 0, smoothed: 112),
            glucose(minutes: -4.5, smoothed: 103),
            glucose(minutes: -6, smoothed: 70)
        ]

        let result = LibreGlucose.calculateRecentTrend(in: glucoses)

        XCTAssertEqual(result?.rate, 2)
        XCTAssertEqual(result?.trend, .up)
    }

    func testRecentTrendRequiresAtLeastFourMinuteComparison() {
        let glucoses = [
            glucose(minutes: 0, smoothed: 105),
            glucose(minutes: -1, smoothed: 100)
        ]

        XCTAssertNil(LibreGlucose.calculateRecentTrend(in: glucoses))
    }

    func testBLERecordsAreStampedWithTheirAge() {
        // A decrypted packet: ten 4-byte records with a nonzero raw value, then the age.
        var packet = [UInt8](repeating: 0, count: 44)
        for i in 0 ..< 10 {
            packet[i * 4] = 100
        }
        packet[40] = 100

        let response = Libre2.parseBLEData(Data(packet))

        // Trend records are 0, 2, 4, 6, 7, 12 and 15 minutes old; history records 15 minutes apart.
        for measurements in [response.trend, response.history] {
            let newest = measurements.max { $0.idValue < $1.idValue }!
            for m in measurements {
                let minutes = newest.date.timeIntervalSince(m.date) / 60
                XCTAssertEqual(minutes, Double(newest.idValue - m.idValue), accuracy: 0.01)
            }
        }
        XCTAssertEqual(response.trend.map(\.idValue), [85, 88, 93, 94, 96, 98, 100])
    }

    func testSmoothingOfOneMinuteReadingsIsUnchanged() {
        let glucoses = (0 ..< 16).map { glucose(minutes: -Double($0), smoothed: 100 + Double($0 * $0 % 7)) }

        let smoothed = CalculateSmoothedData(origtrends: glucoses).map(\.glucoseDouble)

        XCTAssertEqual(smoothed, CalculateSmothedData5Points(origtrends: glucoses).map(\.glucoseDouble))
    }

    func testSmoothingOfLibre2BLEReadingsCoversFiveMinutes() {
        // Glucose rising 1 mg/dL a minute, at the ages a Libre 2 BLE packet holds.
        let glucoses = [0, 2, 4, 6, 7, 12, 15].map { glucose(minutes: -Double($0), smoothed: 150 - Double($0)) }

        let smoothed = CalculateSmoothedData(origtrends: glucoses).map(\.glucoseDouble)

        // The newest is the mean of the readings 0, 2 and 4 minutes old, not of 0…7.
        XCTAssertEqual(smoothed[0], 148, accuracy: 0.001)
        XCTAssertEqual(smoothed[3], (144 + 143) / 2, accuracy: 0.001)
        XCTAssertEqual(smoothed[6], 135, accuracy: 0.001)
    }

    private func glucose(minutes: TimeInterval, unsmoothed: Double? = nil, smoothed: Double) -> LibreGlucose {
        LibreGlucose(
            unsmoothedGlucose: unsmoothed ?? smoothed,
            glucoseDouble: smoothed,
            timestamp: Date(timeIntervalSince1970: 1_000_000).addingTimeInterval(minutes * 60)
        )
    }

    func testLibre2EUWithFirstByte84IsLibre2() {
        // Reported by a user with an EU sensor whose serial starts with 303
        XCTAssertEqual(SensorType(patchInfo: Data([0x84, 0x0E, 0x30, 0x01, 0xA0, 0x2A])), .libre2)
    }

    /// No Libre 2 (family 3) or Libre Sense (family 7) patch info reads as an unknown sensor, whatever its
    /// first byte, security version or region.
    func testNoLibre2OrSenseSensorIsUnknown() {
        for first in 0...255 {
            for security in 0...15 {
                for region in [0, 1, 2, 3, 4, 8, 16, 255] {
                    for family in [3, 7] {
                        let info = Data([UInt8(first), 0x0A, UInt8(family << 4 | security), UInt8(region), 0x00, 0x00])
                        XCTAssertNotEqual(SensorType(patchInfo: info), .unknown, "\(info.hexEncodedString())")
                    }
                }
            }
        }
    }

    func testOnlyReadingsForLoopStartTheUpdateInterval() {
        let sample = NewGlucoseSample(date: Date(), quantity: LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: 100),
                                      condition: nil, trend: nil, trendRate: nil, isDisplayOnly: false, wasUserEntered: false,
                                      syncIdentifier: "test", device: nil, isBackfill: false)
        // Before the first delivery only readings for Loop start the interval
        XCTAssertTrue(LibreTransmitterManagerV3.startsUpdateInterval(after: .newData([sample]), hasDeliveredReading: false))
        XCTAssertFalse(LibreTransmitterManagerV3.startsUpdateInterval(after: .newData([]), hasDeliveredReading: false))
        XCTAssertFalse(LibreTransmitterManagerV3.startsUpdateInterval(after: .noData, hasDeliveredReading: false))
        XCTAssertFalse(LibreTransmitterManagerV3.startsUpdateInterval(after: .error(LibreError.noValidSensorData), hasDeliveredReading: false))
        // After it, every update does, as before
        XCTAssertTrue(LibreTransmitterManagerV3.startsUpdateInterval(after: .noData, hasDeliveredReading: true))
        XCTAssertTrue(LibreTransmitterManagerV3.startsUpdateInterval(after: .error(LibreError.noValidSensorData), hasDeliveredReading: true))
    }

    func testDirectUpdateIntervalWithAndWithoutOneMinuteReadings() {
        let last = Date(timeIntervalSince1970: 1_800_000_000)
        func due(_ seconds: TimeInterval, oneMinute: Bool) -> Bool {
            LibreTransmitterManagerV3.directUpdateIsDue(lastUpdate: last, now: last.addingTimeInterval(seconds),
                                                        minimumInterval: Features.minimumDirectUpdateInterval(oneMinuteReadingsEnabled: oneMinute))
        }
        XCTAssertTrue(LibreTransmitterManagerV3.directUpdateIsDue(lastUpdate: nil, now: last, minimumInterval: 270), "first update")
        // Every 5 minutes: packets 1 to 4 minutes later wait, the one at 5 minutes goes through
        XCTAssertFalse(due(60, oneMinute: false))
        XCTAssertFalse(due(240, oneMinute: false))
        XCTAssertFalse(due(270, oneMinute: false))
        XCTAssertTrue(due(300, oneMinute: false))
        // One minute readings: every packet goes through
        XCTAssertFalse(due(30, oneMinute: true))
        XCTAssertTrue(due(60, oneMinute: true))
    }

    func testMacAddressIsShownWithColons() {
        XCTAssertEqual("aabbccddeeff".formattedMacAddress, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual("0123456789AB".formattedMacAddress, "01:23:45:67:89:AB")
        XCTAssertEqual("AA:BB:CC:DD:EE:FF".formattedMacAddress, "AA:BB:CC:DD:EE:FF", "already formatted")
        XCTAssertEqual("AABBCCDDEE".formattedMacAddress, "AABBCCDDEE", "wrong length is left alone")
        XCTAssertEqual("AABBCCDDEEGG".formattedMacAddress, "AABBCCDDEEGG", "not hex is left alone")
        XCTAssertEqual("".formattedMacAddress, "")
    }

    func testSensorRegionIsReadFromPatchInfo() {
        XCTAssertEqual(SensorRegion(patchInfo: Data([0x7F, 0x0E, 0x30, 0x01, 0x00, 0x00])), .european)
        XCTAssertEqual(SensorRegion(patchInfo: Data([0x2B, 0x0A, 0x39, 0x02, 0x00, 0x00])), .usa)
        XCTAssertEqual(SensorRegion(patchInfo: Data([0x2C, 0x0A, 0x3A, 0x04, 0x00, 0x00, 0x00, 0x00])), .australianCanadian)
        XCTAssertEqual(SensorRegion(patchInfo: Data([0x2B, 0x0A, 0x39, 0x08, 0x00, 0x00])), .easternRestOfWorld)
        XCTAssertNil(SensorRegion(patchInfo: Data([0x2B, 0x0A, 0x39, 0x03, 0x00, 0x00])), "not a known region")
        XCTAssertNil(SensorRegion(patchInfo: Data([0x2B, 0x0A, 0x39])), "too short")
        XCTAssertNil(SensorRegion(patchInfo: Data(repeating: 0x01, count: 24)), "Libre 3 lays patch info out differently")
    }

    func testUnlistedFirstByteWithLibre2EUPatchInfoIsLibre2() {
        XCTAssertEqual(SensorType(patchInfo: Data([0x55, 0x0E, 0x30, 0x01, 0x00, 0x00])), .libre2)
        // Generation 2 (security version 9 or more) or another family stays unknown
        XCTAssertEqual(SensorType(patchInfo: Data([0x55, 0x0E, 0x39, 0x01, 0x00, 0x00])), .libre2Gen2)
        // Gen2 Libre 2, first byte 2B: US and CA are named, any other region is a Gen 2
        XCTAssertEqual(SensorType(patchInfo: Data([0x2B, 0x0A, 0x39, 0x02, 0x00, 0x00])), .libre2US)
        XCTAssertEqual(SensorType(patchInfo: Data([0x2B, 0x0A, 0x39, 0x04, 0x00, 0x00])), .libre2CA)
        XCTAssertEqual(SensorType(patchInfo: Data([0x2B, 0x0A, 0x39, 0x08, 0x00, 0x00])), .libre2Gen2)
        XCTAssertEqual(SensorType(patchInfo: Data([0x55, 0x0E, 0x70, 0x01, 0x00, 0x00])), .libreSense)
        XCTAssertEqual(SensorType(patchInfo: Data([0x55, 0x0E, 0x50, 0x01, 0x00, 0x00])), .unknown)
    }

    func testFirstGenerationLibre2IsLibre2InAnyRegion() {
        // Read from byte 2 alone: region and first byte don't matter
        for region: UInt8 in [0x01, 0x02, 0x04, 0x08, 0x10] {
            for version: UInt8 in 0...8 {
                XCTAssertEqual(SensorType(patchInfo: Data([0x55, 0x0E, 0x30 | version, region, 0x00, 0x00])), .libre2)
            }
        }
        XCTAssertEqual(SensorType(patchInfo: Data([0x76, 0x0E, 0x30, 0x02, 0x00, 0x00])), .libre2)
        XCTAssertEqual(SensorType(patchInfo: Data([0x2C, 0x0A, 0x34, 0x02, 0x00, 0x00])), .libre2)
        // Generation 2 and other families keep their labels
        XCTAssertEqual(SensorType(patchInfo: Data([0x2C, 0x0A, 0x3A, 0x02, 0x00, 0x00])), .libre2US)
        XCTAssertEqual(SensorType(patchInfo: Data([0x76, 0x0E, 0x39, 0x04, 0x00, 0x00])), .libre2CA)
        XCTAssertEqual(SensorType(patchInfo: Data([0x2B, 0x0A, 0x3A, 0x08, 0x00, 0x00])), .libre2Gen2)
        XCTAssertEqual(SensorType(patchInfo: Data([0x76, 0x0E, 0x70, 0x01, 0x00, 0x00])), .libreSense)
        XCTAssertEqual(SensorType(patchInfo: Data([0xDF, 0x00, 0x00, 0x01, 0x00, 0x00])), .libre1)
        XCTAssertEqual(SensorType(patchInfo: Data([0xE5, 0x00, 0x03, 0x02, 0x00, 0x00])), .libreUS14day)
        XCTAssertEqual(SensorType(patchInfo: Data([0x70, 0x00, 0x10, 0x00, 0x00, 0x00])), .libreProH)
    }

    func testPairingDecryptionChecksTheFRAMCRCs() throws {
        let uid = Libre2.Example2.sensorId
        let info = Data(Libre2.Example2.sensorInfo)
        let fram = Libre2.Example2.buffer
        let decrypted = try Libre2.decryptCheckedFRAM(id: uid, info: info, data: fram)
        XCTAssertEqual(SensorData(bytes: decrypted)?.hasValidCRCs, true)

        // Patch info bytes 4 and 5 key the decryption: other ones give FRAM that fails its CRCs
        var otherInfo = info
        otherInfo[4] ^= 0x01
        XCTAssertThrowsError(try Libre2.decryptCheckedFRAM(id: uid, info: otherInfo, data: fram))
        var damaged = fram
        damaged[30] ^= 0xFF
        XCTAssertThrowsError(try Libre2.decryptCheckedFRAM(id: uid, info: info, data: damaged))
    }

    func testEightBytePatchInfoIsRead() {
        XCTAssertEqual(SensorType(patchInfo: Data([0x55, 0x0E, 0x30, 0x01, 0x00, 0x00, 0x00, 0x00])), .libre2)
        XCTAssertEqual(SensorType(patchInfo: Data([0x84, 0x0E, 0x30, 0x01, 0x00, 0x00, 0x00, 0x00])), .libre2)
    }

    func testGeneration2WithAListedFirstByteIsUnknown() {
        // An Australian sensor: first byte 7F like EU ones, but security version A (generation 2)
        XCTAssertEqual(SensorType(patchInfo: Data([0x7F, 0x0E, 0x3A, 0x04, 0x00, 0x00])), .libre2CA)
        XCTAssertEqual(SensorType(patchInfo: Data([0x7F, 0x0E, 0x31, 0x01, 0x00, 0x00])), .libre2)
        XCTAssertEqual(SensorType(patchInfo: Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00])), .libre2)
        XCTAssertEqual(SensorType(patchInfo: Data([0xC5, 0x09, 0x30, 0x01, 0x00, 0x00])), .libre2)
        XCTAssertEqual(SensorType(patchInfo: Data([0xC6, 0x09, 0x31, 0x01, 0x00, 0x00])), .libre2)
    }

    func testWrongSensorTypeShowsThePatchInfo() {
        // A first byte that isn't a known Libre 2 one, as a new sensor batch can report.
        let patchInfo = Data([0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC])
        XCTAssertEqual(SensorType(patchInfo: patchInfo), .unknown)

        let error = PairingError.wrongSensorType(patchInfo: patchInfo)
        XCTAssertEqual(error.localizedDescription, "Wrong sensor type detected (patch info: 123456789ABC)")
    }

    func testSensorProgressWithTheStartAfterTheEndDoesNotCrash() {
        let now = Date()
        let info = SensorInfo()
        info.sensorMinutesLeft = 600
        info.sensorMaxMinutesWearTime = 20_160
        info.activatedAt = now + .hours(2)
        info.expiresAt = now + .hours(1)
        XCTAssertEqual(info.calculateProgress(now: now), 0)
        XCTAssertEqual(info.calculateProgress(now: now + .hours(3)), 1)

        info.activatedAt = now + .hours(1)
        XCTAssertEqual(info.calculateProgress(now: now), 0, "the same start and end")

        info.activatedAt = now - .days(7)
        info.expiresAt = now + .days(7)
        XCTAssertEqual(info.calculateProgress(now: now), 0.5, accuracy: 0.001)
    }

    // MARK: Recent readings

    private func recent(_ id: String, minutesAgo: Double, now: Date) -> RecentReading {
        RecentReading(id: id, date: now - .minutes(minutesAgo), quantity: LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: 100),
                      source: .live)
    }

    func testRecentReadingsAreNewestFirstWithinTheWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var readings = RecentReadings.merged([], adding: [recent("a", minutesAgo: 10, now: now), recent("b", minutesAgo: 5, now: now)], now: now)
        XCTAssertEqual(readings.map(\.id), ["b", "a"])

        var again = recent("a", minutesAgo: 10, now: now)
        again.source = .backfill
        readings = RecentReadings.merged(readings, adding: [again, recent("c", minutesAgo: 0, now: now)], now: now)
        XCTAssertEqual(readings.map(\.id), ["c", "b", "a"], "a reading given again replaces the earlier one")
        XCTAssertEqual(readings.last?.source, .backfill)

        readings = RecentReadings.merged(readings, adding: [recent("d", minutesAgo: 0, now: now + .hours(3))], now: now + .hours(3))
        XCTAssertEqual(readings.map(\.id), ["d", "c"], "older than 3 hours")
    }

    func testRecentReadingsAreCapped() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let many = (0..<250).map { recent("\($0)", minutesAgo: Double($0) * 0.5, now: now) }
        let readings = RecentReadings.merged([], adding: many, now: now)
        XCTAssertEqual(readings.count, RecentReadings.capacity)
        XCTAssertEqual(readings.first?.id, "0")
        XCTAssertEqual(readings.last?.id, "199")
    }

    func testRecentReadingsComeFromTheSamplesGivenToLoop() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let smoothed = LibreGlucose(unsmoothedGlucose: 101, glucoseDouble: 100, timestamp: now)
        let unchanged = LibreGlucose(unsmoothedGlucose: 90, glucoseDouble: 90, timestamp: now - .minutes(15))
        func sample(_ glucose: LibreGlucose, backfill: Bool, syncId: String? = nil) -> NewGlucoseSample {
            NewGlucoseSample(date: glucose.startDate, quantity: glucose.quantity, condition: .belowRange, trend: backfill ? nil : .up,
                             trendRate: nil, isDisplayOnly: false, wasUserEntered: false, syncIdentifier: syncId ?? glucose.syncId,
                             device: nil, isBackfill: backfill)
        }
        let samples = [sample(unchanged, backfill: true), sample(smoothed, backfill: false), sample(unchanged, backfill: true, syncId: "unknown")]
        let readings = RecentReadings.readings(from: samples, glucose: [smoothed, unchanged], sensorStart: now - .days(2))

        XCTAssertEqual(readings.map(\.source), [.backfill, .live, .backfill])
        XCTAssertEqual(readings.map(\.smoothed), [false, true, nil])
        XCTAssertEqual(readings[1].trend, .up)
        XCTAssertEqual(readings[1].condition, .belowRange)
        XCTAssertEqual(readings[1].sensorAge, .days(2))
        XCTAssertNil(RecentReadings.readings(from: samples, glucose: [], sensorStart: nil)[0].sensorAge)
    }
}
