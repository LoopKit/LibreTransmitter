//
//  SensorStartUITests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import CoreNFC
import Foundation
import LoopKit
import XCTest
import LibreTransmitter
@testable import LibreTransmitterUI

final class SensorStartUITests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let uidA = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
    private let uidB = Data([0x12, 0x34, 0x56, 0x00, 0x00, 0xa0, 0x07, 0xe0])
    private let gen1EU = Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00])
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let locale24h = Locale(identifier: "en_GB")

    private func startedSensor(
        uid: Data? = nil,
        startDate: Date? = nil,
        maxWearMinutes: Int = 20_160,
        status: StartedSensor.Status = .started
    ) -> StartedSensor {
        StartedSensor(
            uid: uid ?? uidB,
            patchInfo: gen1EU,
            serial: "M00009DHCR",
            maxWearMinutes: maxWearMinutes,
            startDate: startDate ?? now,
            status: status
        )
    }

    // MARK: - SensorChangeSession

    func testSessionNeverResumesWithoutAPause() {
        var pauses = 0
        var resumes = 0
        var finishes = 0

        do {
            let session = SensorChangeSession(
                pauseCurrentSensor: { pauses += 1 },
                resumeCurrentSensor: { resumes += 1 },
                finishChange: { finishes += 1 }
            )
            XCTAssertFalse(session.isPaused)
            session.resumeIfNeeded()
            session.resumeIfNeeded()
        }

        XCTAssertEqual(pauses, 0)
        XCTAssertEqual(resumes, 0, "must never resume without a pause")
        XCTAssertEqual(finishes, 0)
    }

    func testSessionResumesExactlyOnceWhenCancelledOrDisappearedAfterPause() {
        var pauses = 0
        var resumes = 0
        var finishes = 0

        do {
            let session = SensorChangeSession(
                pauseCurrentSensor: { pauses += 1 },
                resumeCurrentSensor: { resumes += 1 },
                finishChange: { finishes += 1 }
            )
            session.pause()
            XCTAssertTrue(session.isPaused)
            session.resumeIfNeeded()
            XCTAssertFalse(session.isPaused)
            session.resumeIfNeeded()
        }

        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(resumes, 1, "onDisappear plus deinit must resume exactly once")
        XCTAssertEqual(finishes, 0)
    }

    func testSessionResumesOnDeinitWhenSwipedAwayWhilePaused() {
        var pauses = 0
        var resumes = 0

        var session: SensorChangeSession? = SensorChangeSession(
            pauseCurrentSensor: { pauses += 1 },
            resumeCurrentSensor: { resumes += 1 },
            finishChange: {}
        )
        session?.pause()
        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(resumes, 0)

        session = nil
        XCTAssertEqual(resumes, 1, "deinit must resume when the screen is swiped away")
    }

    func testSessionNeverResumesAfterASavedSensor() {
        var pauses = 0
        var resumes = 0
        var finishes = 0

        do {
            let session = SensorChangeSession(
                pauseCurrentSensor: { pauses += 1 },
                resumeCurrentSensor: { resumes += 1 },
                finishChange: { finishes += 1 }
            )
            session.pause()
            session.completeWithSavedSensor()
            session.completeWithSavedSensor()
            session.resumeIfNeeded()
            session.pause()
            session.resumeIfNeeded()
        }

        XCTAssertEqual(pauses, 1)
        XCTAssertEqual(finishes, 1)
        XCTAssertEqual(resumes, 0, "must never resume after a new sensor was saved")
    }

    func testTryAgainAfterFailedScanKeepsSensorPausedWithoutResuming() {
        var pauses = 0
        var resumes = 0
        var finishes = 0

        do {
            let session = SensorChangeSession(
                pauseCurrentSensor: { pauses += 1 },
                resumeCurrentSensor: { resumes += 1 },
                finishChange: { finishes += 1 }
            )
            session.pause()
            // First scan fails; user taps Try Again
            session.pause()
            XCTAssertTrue(session.isPaused)
            XCTAssertEqual(pauses, 1, "already paused")
            XCTAssertEqual(resumes, 0)
        }

        // User leaves without saving
        XCTAssertEqual(resumes, 1)
        XCTAssertEqual(finishes, 0)
    }

    // MARK: - Settings rows

    func testTransmitterConnectionShowsOnlyChangeSensorWithTodaysFooter() {
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: false,
            allowsStartingSensors: true,
            startedSensor: startedSensor(uid: uidB, startDate: now - 10 * 60),
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertNil(model.nextSensorRow)
        XCTAssertFalse(model.offersStart)
        XCTAssertEqual(model.footer, "Pair a new sensor or another transmitter. You confirm before the current one is disconnected.")
    }

    func testReleaseBuildOnlyChangesSensors() {
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: false,
            startedSensor: startedSensor(uid: uidB, startDate: now - 10 * 60),
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertNil(model.nextSensorRow)
        XCTAssertFalse(model.offersStart)
        XCTAssertEqual(model.rowTitle, "Change Sensor")
    }

    func testDirectShowsOneRowThatStartsOrChanges() {
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: true,
            startedSensor: nil,
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertNil(model.nextSensorRow)
        XCTAssertTrue(model.offersStart)
        XCTAssertEqual(model.rowTitle, "Start or Change Sensor")
        XCTAssertEqual(model.footer, "You confirm before the current sensor is disconnected.")
    }

    func testStartedSensorMatchingPairedSensorIsNotShownAsNextSensor() {
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: true,
            startedSensor: startedSensor(uid: uidA, startDate: now - 10 * 60),
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertNil(model.nextSensorRow)
        XCTAssertTrue(model.offersStart)
    }

    func testExpiredStartedSensorIsNotShownAsNextSensor() {
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: true,
            startedSensor: startedSensor(uid: uidB, startDate: now - 15 * 86_400, maxWearMinutes: 20_160),
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertNil(model.nextSensorRow)
        XCTAssertTrue(model.offersStart)
    }

    func testWarmingNextSensorShowsReadyTimeAndOnlyConnects() {
        let start = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00:00 UTC
        let sensor = startedSensor(uid: uidB, startDate: start, status: .started)
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: true,
            startedSensor: sensor,
            currentSensorUID: uidA,
            now: start + 20 * 60,
            locale: locale24h,
            timeZone: utc
        )
        let expectedTime = SensorTimeFormatting.shortTime(sensor.readyDate, locale: locale24h, timeZone: utc)
        XCTAssertEqual(model.nextSensorRow, SettingsChangeSectionModel.NextSensorRow.warmingUp("Next sensor: ready at \(expectedTime)"))
        XCTAssertFalse(model.offersStart)
    }

    func testReadyNextSensorShowsReadyAndOnlyConnects() {
        let sensor = startedSensor(uid: uidB, startDate: now - 65 * 60, status: .started)
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: true,
            startedSensor: sensor,
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertEqual(model.nextSensorRow, SettingsChangeSectionModel.NextSensorRow.ready("Next sensor: ready"))
        XCTAssertFalse(model.offersStart)
    }

    func testUncertainNextSensorShowsWarningAndStillOffersStarting() {
        let sensor = startedSensor(uid: uidB, startDate: now - 60, status: .startSent)
        let model = SettingsChangeSectionModel.make(
            isLibre2Direct: true,
            allowsStartingSensors: true,
            startedSensor: sensor,
            currentSensorUID: uidA,
            now: now,
            locale: locale24h,
            timeZone: utc
        )
        XCTAssertEqual(
            model.nextSensorRow,
            SettingsChangeSectionModel.NextSensorRow.uncertain("Next sensor: could not confirm that it started. Scan it again.")
        )
        XCTAssertTrue(model.offersStart)
    }

    // MARK: - Result & problem mapping

    func testResultContentMatchesContractCopy() {
        let startedNow = SensorScanResultContent.make(for: .connectedNew(startDate: now), locale: locale24h, timeZone: utc)
        let readyTime = SensorTimeFormatting.shortTime(now.addingTimeInterval(StartedSensor.warmup), locale: locale24h, timeZone: utc)
        XCTAssertEqual(startedNow.title, "Sensor started and connected")
        XCTAssertEqual(startedNow.message, "Readings start at about \(readyTime). No need to scan again.")

        let running = SensorScanResultContent.make(for: .connectedRunning, locale: locale24h, timeZone: utc)
        XCTAssertEqual(running.title, "Sensor connected")
        XCTAssertEqual(running.message, "The first reading can take up to four minutes.")

        let next = startedSensor(uid: uidB, startDate: now, status: .started)
        let forLater = SensorScanResultContent.make(for: .startedForLater(next), now: now, locale: locale24h, timeZone: utc)
        XCTAssertEqual(SensorScanResultContent.make(for: .startedForLater(next), now: next.readyDate).title, "New sensor is ready")
        XCTAssertEqual(forLater.title, "New sensor started")
        XCTAssertEqual(forLater.message, "Ready at about \(readyTime). Then tap Start or Change Sensor to connect it.")
    }

    func testProblemContentMatchesContractCopy() {
        let uncertain = SensorScanProblemContent.make(for: PairingError.startUncertain)
        XCTAssertEqual(uncertain.title, "Not sure it started")
        XCTAssertEqual(uncertain.message, "Could not confirm that the sensor started. Wait two minutes from your first scan, then scan the same sensor again. It will not be started twice.")
        XCTAssertEqual(uncertain.primaryAction, .retry("Scan Again"))

        let current = SensorScanProblemContent.make(for: PairingError.currentSensorScanned)
        XCTAssertEqual(current.title, "This is your current sensor")
        XCTAssertEqual(current.message, "Scan the new one instead. To connect this one again, tap Cancel, open Start or Change Sensor and choose “Start now, connect now”.")
        XCTAssertEqual(current.primaryAction, .retry("Scan Again"))


        let ended = SensorScanProblemContent.make(for: PairingError.sensorEnded)
        XCTAssertEqual(ended.title, "This sensor has ended")
        XCTAssertEqual(ended.message, "It cannot be started again. Use a new sensor.")
        XCTAssertEqual(ended.primaryAction, .retry("Scan Again"))

        let notAllowed = SensorScanProblemContent.make(for: PairingError.startingNotAllowed)
        XCTAssertEqual(notAllowed.message, "This sensor hasn't been started. Start it with the Libre app or reader.")

        let patch = Data([0xDF, 0x00, 0x00, 0x01, 0x00, 0x00])
        let wrongType = SensorScanProblemContent.make(for: PairingError.wrongSensorType(patchInfo: patch))
        XCTAssertTrue(wrongType.message.contains("DF0000010000"), wrongType.message)

        for error in [PairingError.readInterrupted, .streamingNotEnabled, .noSensorData, .noTagInfo, .noPatchInfo, .decryptionError] {
            let generic = SensorScanProblemContent.make(for: error)
            XCTAssertEqual(generic.title, "Could not read the sensor", "\(error)")
            XCTAssertEqual(generic.message, "Hold the top of your phone still against the sensor and try again.", "\(error)")
            XCTAssertEqual(generic.primaryAction, .retry("Try Again"), "\(error)")
        }

        XCTAssertTrue(SensorScanProblemContent.isUserCancellation(NFCReaderError(.readerSessionInvalidationErrorUserCanceled)))
        XCTAssertFalse(SensorScanProblemContent.isUserCancellation(PairingError.readInterrupted))
    }

    // MARK: - After pairing: warm-up, single sensorStart event, no alerts during warm-up, clearing startedSensor

    func testPairedSensorStartShowsWarmupImmediatelyAndReportsStartEventOnce() async throws {
        let defaultsKeys = [
            "com.loopkit.libre2sensor",
            "com.loopkit.libre2sensor-currentSensorUid",
            "com.loopkit.libre2uid",
            "com.loopkit.librebluetoothDeviceUUIDString",
            "com.loopkit.libre2.startedSensor"
        ]
        var saved: [String: Any] = [:]
        for key in defaultsKeys {
            saved[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        defer {
            for key in defaultsKeys {
                UserDefaults.standard.set(saved[key], forKey: key)
            }
        }

        let manager = LibreTransmitterManagerV3()
        let recorder = RecordingCGMManagerDelegate()
        manager.cgmManagerDelegate = recorder

        let startDate = Date()
        UserDefaults.standard.set(uidB, forKey: "com.loopkit.libre2uid")
        let originalSensorInfo = manager.sensorInfoObservable

        manager.resetManager()
        XCTAssertTrue(manager.sensorInfoObservable === originalSensorInfo, "resetManager keeps observables in place for SettingsView")

        manager.recordPairedSensorStart(uuid: uidB, patchInfo: gen1EU, startDate: startDate, maxWearMinutes: 20_160)

        XCTAssertEqual(manager.sensorHUDStatus, .warmup)
        XCTAssertTrue(manager.cgmManagerStatus.inSensorWarmup)
        XCTAssertTrue(manager.cgmManagerStatus.hasValidSensorSession)
        XCTAssertEqual(manager.sensorLifecycleProgress?.phase, .warmup)
        XCTAssertEqual(manager.sensorInfoObservable.activatedAt, startDate)
        XCTAssertEqual(
            try XCTUnwrap(manager.sensorInfoObservable.expiresAt).timeIntervalSince(startDate),
            TimeInterval(20_160 * 60),
            accuracy: 1
        )

        manager.libreDeviceConnectionKeepsFailing(failures: 6)

        // First BLE packet arrives for the same sensor: sensorStart must NOT be reported a second time
        manager.verifySensorChange(for: uidB, activatedAt: startDate, maxWearMinutes: 20_160)

        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        await manager.delegate.notify { _ in }.value

        XCTAssertEqual(recorder.events(of: .sensorStart).count, 1)
        XCTAssertEqual(recorder.events(of: .sensorStart).first?.deviceIdentifier, uidB.hexEncodedString())
        // Held back until readings are due, not dropped: failures are only reported once
        let alert = try XCTUnwrap(recorder.issuedAlerts.first { $0.identifier.alertIdentifier == "connectionProblem" })
        guard case .delayed(let delay) = alert.trigger else { return XCTFail("\(alert.trigger)") }
        XCTAssertEqual(delay, 70 * 60, accuracy: 5)
    }

    func testTheNextSensorIsForgottenWhenItOrAnotherNewSensorIsPaired() {
        let suiteName = "SensorStartUITests.forgetStarted"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let next = startedSensor(uid: uidB)
        var cancelled = 0
        func pair(_ uid: Data, previous: Data?) {
            defaults.startedSensor = next
            SensorPairingStorage.forgetStartedSensor(afterPairing: uid, previousUID: previous, in: defaults) { cancelled += 1 }
        }

        pair(uidA, previous: uidA)
        XCTAssertEqual(defaults.startedSensor, next, "the current sensor scanned again")
        XCTAssertEqual(cancelled, 0)

        pair(uidB, previous: uidA)
        XCTAssertNil(defaults.startedSensor)
        pair(Data([9, 9, 9, 9, 9, 9, 9, 9]), previous: uidA)
        XCTAssertNil(defaults.startedSensor, "another sensor used in its place")
        XCTAssertEqual(cancelled, 2)
    }

    // MARK: - Outcomes that arrive late, and sensors still warming up

    func testAScanThatSucceedsAfterTheOldSensorWasResumedStillFinishesTheChange() {
        var calls: [String] = []
        let session = SensorChangeSession(pauseCurrentSensor: { calls.append("pause") },
                                          resumeCurrentSensor: { calls.append("resume") },
                                          finishChange: { calls.append("finish") })
        session.pause()
        session.resumeIfNeeded()
        session.completeWithSavedSensor()
        session.resumeIfNeeded()
        XCTAssertEqual(calls, ["pause", "resume", "finish"])
    }

    func testASensorStillWarmingUpShowsWhenItsReadingsBegin() {
        func info(state: UInt8, minutes: UInt8, startDate: Date? = nil) -> SensorPairingInfo {
            var fram = [UInt8](repeating: 0, count: 344)
            fram[4] = state
            fram[316] = minutes
            return SensorPairingInfo(uuid: uidB, patchInfo: gen1EU, fram: Data(fram), startDate: startDate)
        }
        XCTAssertEqual(info(state: 2, minutes: 10).warmupStartDate(now: now), now.addingTimeInterval(-600))
        XCTAssertNil(info(state: 3, minutes: 90).warmupStartDate(now: now))
        XCTAssertEqual(info(state: 1, minutes: 0, startDate: now).warmupStartDate(now: now), now)

        guard case .connectedWarmingUp = SensorScanResultKind.connected(info(state: 2, minutes: 10)) else {
            return XCTFail("a sensor in warm-up")
        }
        XCTAssertEqual(SensorScanResultKind.connected(info(state: 3, minutes: 90)), .connectedRunning)
        let content = SensorScanResultContent.make(for: .connectedWarmingUp(startDate: now), locale: locale24h, timeZone: utc)
        XCTAssertEqual(content.title, "Sensor connected")
        XCTAssertTrue(content.message.contains("09:00"), content.message)
    }

    // MARK: - Connect now or later

    func testConnectingLaterIsRecommendedOnlyWhileTheCurrentSensorWorks() {
        let working = SensorConnectAdvice(currentSensorWorks: true)
        XCTAssertEqual(working.recommended, .later)
        XCTAssertEqual(working.choices, [.later, .now])

        let endedOrNone = SensorConnectAdvice(currentSensorWorks: false)
        XCTAssertEqual(endedOrNone.recommended, .now)
        XCTAssertEqual(endedOrNone.choices, [.now, .later])

        XCTAssertFalse(endedOrNone.points(for: .now).contains("Disconnects your current sensor"))
        XCTAssertTrue(endedOrNone.points(for: .now, disconnectsRunningSensor: true).contains("Disconnects your current sensor"), "a silent sensor")

        XCTAssertEqual(SensorConnectChoice.now.purpose, .connect)
        XCTAssertEqual(SensorConnectChoice.later.purpose, .startOnly)
    }

    func testTheRecommendationFollowsWhetherThereAreReadingsToKeep() {
        func recommended(isPaired: Bool = true, over: Bool = false, status: SensorHUDStatus? = nil, minutesAgo: Double = 1) -> SensorConnectChoice {
            SensorConnectAdvice(isPaired: isPaired, sessionIsOver: over, status: status,
                                latestReading: now.addingTimeInterval(-60 * minutesAgo), now: now).recommended
        }
        XCTAssertEqual(recommended(), .later)
        XCTAssertEqual(recommended(status: .warmup), .later)
        XCTAssertEqual(recommended(status: .signalLoss, minutesAgo: 10), .later, "often just out of range")
        XCTAssertEqual(recommended(status: .signalLoss, minutesAgo: 30), .now)
        XCTAssertEqual(recommended(over: true, status: .expired), .now)
        XCTAssertEqual(recommended(isPaired: false), .now)
        XCTAssertEqual(SensorConnectAdvice(isPaired: true, sessionIsOver: false, status: nil, latestReading: nil, now: now).recommended, .now,
                       "a sensor that never gave a reading")
    }

    @MainActor func testTheCountdownStartsAtSixtyMinutesAndEndsAtZero() {
        let ready = now.addingTimeInterval(StartedSensor.warmup)
        XCTAssertEqual(WarmupRing(startDate: now, isConnected: false, now: now.addingTimeInterval(-40)).minutesLeft, 60, "the start of the minute")
        XCTAssertEqual(WarmupRing(startDate: now, isConnected: false, now: now.addingTimeInterval(59 * 60 + 30)).minutesLeft, 1)
        XCTAssertEqual(WarmupRing(startDate: now, isConnected: true, now: ready).minutesLeft, 0)
        XCTAssertEqual(WarmupRing(startDate: now, isConnected: true, now: ready.addingTimeInterval(600)).minutesLeft, 0)
    }

    func testASensorInWarmupIsConnectedButDoesNotLookLikeItGivesReadings() {
        let advice = SensorConnectAdvice(isPaired: true, sessionIsOver: false, status: .warmup, latestReading: nil, now: now)
        XCTAssertTrue(advice.currentSensorWorks)
        XCTAssertTrue(advice.currentSensorIsWarmingUp)
    }
}
