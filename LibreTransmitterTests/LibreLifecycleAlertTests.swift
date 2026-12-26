//
//  LibreLifecycleAlertTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import CoreBluetooth
import XCTest
@testable import LibreTransmitter
import LoopKit

final class LibreLifecycleAlertTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sensorA = "75ce860000a007e0"
    private let sensorB = "12345600000a07e0"

    private func runningSensor(expiresIn timeLeft: TimeInterval) -> LibreCGMManagerState {
        LibreCGMManagerState(activatedAt: now + timeLeft - .days(14), expiresAt: now + timeLeft, sensorMaxMinutesWearTime: 20_160,
                             latestReadingDate: now - .minutes(1))
    }

    // MARK: Schedule

    func testEveryAlertStillAheadIsScheduledFromTheExpiry() {
        let delays = LibreLifecycleAlertSchedule.delays(expiresAt: now + .days(3), now: now)
        XCTAssertEqual(delays, [.sensorExpiringSoon: .days(2), .sensorExpiringImminently: .days(3) - .hours(2),
                                .sensorExpired: .days(3)])
    }

    func testAlertsAlreadyPastAreLeftOut() {
        XCTAssertEqual(LibreLifecycleAlertSchedule.delays(expiresAt: now + .hours(5), now: now),
                       [.sensorExpiringImminently: .hours(3), .sensorExpired: .hours(5)])
        XCTAssertEqual(LibreLifecycleAlertSchedule.delays(expiresAt: now + .hours(1), now: now), [.sensorExpired: .hours(1)])
        XCTAssertEqual(LibreLifecycleAlertSchedule.delays(expiresAt: now, now: now), [:])
    }

    func testAlertsAreLoopAlertsOfThisManagerWithCalmLevels() {
        let alert = LibreLifecycleAlert.sensorExpiringImminently.alert(managerIdentifier: "LibreTransmitterManagerV3",
                                                                       trigger: .delayed(interval: 60))
        XCTAssertEqual(alert.identifier, Alert.Identifier(managerIdentifier: "LibreTransmitterManagerV3",
                                                          alertIdentifier: "sensorExpiringImminently"))
        XCTAssertEqual(alert.trigger, .delayed(interval: 60))
        XCTAssertEqual(alert.foregroundContent?.title, "Sensor Expires in 2 Hours")
        XCTAssertEqual(alert.backgroundContent, alert.foregroundContent)

        XCTAssertEqual(LibreLifecycleAlert.sensorExpiringSoon.interruptionLevel, .active)
        XCTAssertEqual(LibreLifecycleAlert.sensorExpiringImminently.interruptionLevel, .timeSensitive)
        XCTAssertEqual(LibreLifecycleAlert.sensorExpired.interruptionLevel, .timeSensitive)
        XCTAssertEqual(LibreLifecycleAlert.sensorFailed.interruptionLevel, .critical, "as in G7SensorKit")
        for alert in LibreLifecycleAlert.allCases {
            XCTAssertFalse(alert.title.isEmpty)
            XCTAssertFalse(alert.body.isEmpty)
        }
    }

    // MARK: Planning

    func testTheTimedAlertsAreScheduledOncePerExpiry() {
        var state = runningSensor(expiresIn: .days(3))
        let first = state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now)
        XCTAssertEqual(first.retract, LibreLifecycleAlert.sessionTimed)
        XCTAssertEqual(first.issue, LibreLifecycleAlertSchedule.delays(expiresAt: now + .days(3), now: now))

        XCTAssertEqual(state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now + .minutes(1)),
                       LifecycleAlertPlan())
        // After a relaunch
        var restored = LibreCGMManagerState(rawValue: state.rawValue)
        XCTAssertEqual(restored.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now + .hours(1)),
                       LifecycleAlertPlan())

        // A changed expiry moves them
        state.expiresAt = now + .days(2)
        let moved = state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now)
        XCTAssertEqual(moved.retract, LibreLifecycleAlert.sessionTimed)
        XCTAssertEqual(moved.issue[.sensorExpired], .days(2))
    }

    func testNothingIsScheduledWithoutAKnownWearLimitOrSensor() {
        var unknownLimit = runningSensor(expiresIn: .days(3))
        unknownLimit.sensorMaxMinutesWearTime = 0
        XCTAssertEqual(unknownLimit.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now),
                       LifecycleAlertPlan())
        var noSensor = runningSensor(expiresIn: .days(3))
        XCTAssertEqual(noSensor.planLifecycleAlerts(status: .failed, sensorId: nil, hasSensorReport: true, now: now),
                       LifecycleAlertPlan())
    }

    func testAFailedSensorIsAlertedOnceAndRetractedWhenItWorksAgain() {
        var state = runningSensor(expiresIn: .days(3))
        _ = state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: true, now: now)

        XCTAssertEqual(state.planLifecycleAlerts(status: .failed, sensorId: sensorA, hasSensorReport: true, now: now).issue,
                       [.sensorFailed: 0])
        XCTAssertEqual(state.planLifecycleAlerts(status: .failed, sensorId: sensorA, hasSensorReport: true, now: now),
                       LifecycleAlertPlan())
        // Known only from the saved state after a relaunch, it is not called recovered
        XCTAssertEqual(state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now),
                       LifecycleAlertPlan())
        XCTAssertEqual(state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: true, now: now).retract,
                       [.sensorFailed])
        XCTAssertNil(state.sensorFailedAlertIssuedFor)
    }

    func testASensorThatReportsItselfExpiredEarlyIsAlertedAtOnce() {
        var state = runningSensor(expiresIn: .days(3))
        _ = state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: true, now: now)
        XCTAssertEqual(state.planLifecycleAlerts(status: .expired, sensorId: sensorA, hasSensorReport: true, now: now).issue,
                       [.sensorExpired: 0])
        XCTAssertEqual(state.planLifecycleAlerts(status: .expired, sensorId: sensorA, hasSensorReport: true, now: now),
                       LifecycleAlertPlan())
    }

    func testASensorExpiredByDateGetsOnlyTheScheduledAlert() {
        var state = runningSensor(expiresIn: .days(3))
        _ = state.planLifecycleAlerts(status: nil, sensorId: sensorA, hasSensorReport: false, now: now)
        XCTAssertEqual(state.planLifecycleAlerts(status: .expired, sensorId: sensorA, hasSensorReport: false, now: now + .days(3)),
                       LifecycleAlertPlan())
    }

    func testPairingAgainKeepsTheEndAlertsButNotTheSchedule() {
        var state = runningSensor(expiresIn: .days(3))
        _ = state.planLifecycleAlerts(status: .failed, sensorId: sensorA, hasSensorReport: true, now: now)
        let reset = state.resetForPairing(currentSensor: sensorA, now: now)
        XCTAssertNil(reset.lifecycleAlertsScheduledFor)
        XCTAssertEqual(reset.sensorFailedAlertIssuedFor, sensorA)

        var forgotten = state
        forgotten.forgetLifecycleAlerts()
        XCTAssertNil(forgotten.lifecycleAlertsScheduledFor)
        XCTAssertNil(forgotten.sensorFailedAlertIssuedFor)
        var next = forgotten
        XCTAssertEqual(next.planLifecycleAlerts(status: .failed, sensorId: sensorB, hasSensorReport: true, now: now).issue[.sensorFailed], 0)
    }

    // MARK: Notifications they replace

    func testAnExpiredOrFailedSensorIsNotAlsoNotifiedAsInvalid() {
        for state in [SensorState.expired, .shutdown, .failure, .starting, .ready] {
            XCTAssertFalse(NotificationHelper.isInvalidSensorToNotify(isLikelyLibre1FRAM: true, state: state), "\(state)")
        }
        XCTAssertTrue(NotificationHelper.isInvalidSensorToNotify(isLikelyLibre1FRAM: true, state: .notYetStarted))
        XCTAssertTrue(NotificationHelper.isInvalidSensorToNotify(isLikelyLibre1FRAM: true, state: .unknown))
        XCTAssertTrue(NotificationHelper.isInvalidSensorToNotify(isLikelyLibre1FRAM: false, state: .ready))
    }
}

final class Libre2LinkHealthTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testARunOfFailedConnectionsAlertsOnce() {
        var health = Libre2LinkHealth()
        let reached = (1...8).map { _ in health.didFailToConnect() }
        XCTAssertEqual(reached, [false, false, false, false, false, true, false, false])
        XCTAssertEqual(health.failuresWithoutPacket, 8)
    }

    func testAConnectionWithoutAPacketCountsAsFailed() {
        var health = Libre2LinkHealth()
        for _ in 1..<Libre2LinkHealth.failuresBeforeAlert {
            health.didConnect()
            XCTAssertFalse(health.didDisconnect())
        }
        health.didConnect()
        XCTAssertTrue(health.didDisconnect())
    }

    func testPacketsWakeLoopWhileTheyAreFresh() {
        XCTAssertEqual(Libre2LinkHealth.heartbeatFreshness, .minutes(3))
        XCTAssertLessThan(Libre2LinkHealth.heartbeatFreshness, Libre2LinkHealth.silenceThreshold)
        XCTAssertFalse(Libre2LinkHealth.isFresh(lastPacket: nil, now: now))
        XCTAssertTrue(Libre2LinkHealth.isFresh(lastPacket: now, now: now))
        XCTAssertTrue(Libre2LinkHealth.isFresh(lastPacket: now - .minutes(2.9), now: now))
        XCTAssertFalse(Libre2LinkHealth.isFresh(lastPacket: now - .minutes(3), now: now))
        XCTAssertTrue(Libre2LinkHealth.isFresh(lastPacket: now + .minutes(1), now: now))
        XCTAssertFalse(Libre2LinkHealth.isFresh(lastPacket: now + .hours(1), now: now), "the clock set back")
    }

    func testTheHeartbeatComesFromAFreshLibre2LinkOrATransmitter() {
        func provides(libre2: Bool = true, lastPacket: Date?) -> Bool {
            LibreTransmitterManagerV3.providesBLEHeartbeat(isLibre2Direct: libre2, lastPacket: lastPacket, now: now)
        }
        XCTAssertTrue(provides(lastPacket: now - .minutes(1)))
        XCTAssertFalse(provides(lastPacket: now - .minutes(4)))
        XCTAssertFalse(provides(lastPacket: nil), "not connected or no packet yet")
        XCTAssertTrue(provides(libre2: false, lastPacket: nil), "a transmitter, as always")
        XCTAssertTrue(provides(libre2: false, lastPacket: now - .hours(1)))
    }

    func testOnlyALibre2SensorConnectedDirectlyGetsTheWatchdog() {
        let savedUid = UserDefaults.standard.preSelectedUid
        defer { UserDefaults.standard.preSelectedUid = savedUid }
        UserDefaults.standard.preSelectedUid = nil
        let proxy = LibreTransmitterProxyManager(startsBluetooth: false)
        XCTAssertFalse(proxy.servesLibre2Direct)
        XCTAssertFalse(proxy.isSilentLinkWatchdogRunning)

        proxy.activePlugin = BubbleTransmitter(delegate: proxy, advertisementData: nil)
        XCTAssertFalse(proxy.servesLibre2Direct)
        XCTAssertFalse(proxy.isSilentLinkWatchdogRunning, "a transmitter works as it always has")
        proxy.activePlugin = MiaoMiaoTransmitter(delegate: proxy, advertisementData: nil)
        XCTAssertFalse(proxy.isSilentLinkWatchdogRunning)

        proxy.activePlugin = Libre2DirectTransmitter(delegate: proxy, advertisementData: nil)
        XCTAssertTrue(proxy.servesLibre2Direct)
        XCTAssertTrue(proxy.isSilentLinkWatchdogRunning)
        proxy.activePlugin = BubbleTransmitter(delegate: proxy, advertisementData: nil)
        XCTAssertFalse(proxy.isSilentLinkWatchdogRunning)

        // Before it has a device, a sensor paired over NFC waiting to be found
        proxy.activePlugin = nil
        UserDefaults.standard.preSelectedUid = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
        XCTAssertTrue(proxy.servesLibre2Direct)
    }

    func testConnectionsEndingAgainAndAgainBackOff() {
        XCTAssertEqual(Libre2ReconnectLoop.maxEnds, 6)
        XCTAssertEqual(Libre2ReconnectLoop.window, .minutes(10))
        XCTAssertEqual(Libre2ReconnectLoop.backoff, .minutes(2))
        var loop = Libre2ReconnectLoop()
        let waits = (0..<8).map { loop.connectionEnded(at: now + .minutes(Double($0))) }
        XCTAssertEqual(waits, [0, 0, 0, 0, 0, 0, .minutes(2), .minutes(2)], "more than 6 within 10 minutes")

        // Spread out, they are no loop
        var spread = Libre2ReconnectLoop()
        let spreadWaits = (0..<10).map { spread.connectionEnded(at: now + .minutes(2 * Double($0))) }
        XCTAssertEqual(spreadWaits, Array(repeating: 0, count: 10))
        XCTAssertEqual(spread.ends.count, 5)

        // Ends dated ahead of a clock set back are forgotten
        XCTAssertEqual(loop.connectionEnded(at: now - .hours(1)), 0)
        XCTAssertEqual(loop.ends, [now - .hours(1)])
    }

    func testDisconnectionsAreClassifiedByTheirError() {
        XCTAssertEqual(Libre2Disconnection(error: nil), .local)
        XCTAssertEqual(Libre2Disconnection(error: CBError(.peripheralDisconnected)), .routine)
        XCTAssertEqual(Libre2Disconnection(error: CBError(.connectionTimeout)), .routine)
        XCTAssertEqual(Libre2Disconnection(error: NSError(domain: CBErrorDomain, code: CBError.Code.peripheralDisconnected.rawValue)), .routine)
        XCTAssertEqual(Libre2Disconnection(error: CBError(.encryptionTimedOut)), .failure)
        XCTAssertEqual(Libre2Disconnection(error: CBError(.connectionFailed)), .failure)
        XCTAssertEqual(Libre2Disconnection(error: CBATTError(.insufficientAuthentication)), .failure)
        XCTAssertEqual(Libre2Disconnection(error: NSError(domain: NSPOSIXErrorDomain, code: 7)), .failure)
    }

    func testARoutineDisconnectionIsNoFailedConnection() {
        var health = Libre2LinkHealth()
        for _ in 1...Libre2LinkHealth.failuresBeforeAlert {
            health.didConnect()
            XCTAssertFalse(health.didDisconnect(.routine))
        }
        XCTAssertEqual(health.failuresWithoutPacket, 0)
        health.didConnect()
        XCTAssertFalse(health.didDisconnect(.failure))
        XCTAssertEqual(health.failuresWithoutPacket, 1)
        // Failed connection attempts still count
        XCTAssertFalse(health.didFailToConnect())
        XCTAssertEqual(health.failuresWithoutPacket, 2)
    }

    func testAPacketEndsTheRunAndADropAfterOneIsNoFailure() {
        var health = Libre2LinkHealth()
        _ = health.didFailToConnect()
        _ = health.didFailToConnect()
        health.didConnect()
        health.didReceivePacket(at: now)
        XCTAssertEqual(health.failuresWithoutPacket, 0)
        XCTAssertFalse(health.didDisconnect(), "out of range after readings")
        XCTAssertEqual(health.failuresWithoutPacket, 0)
        XCTAssertNil(health.lastPacket)
    }

    // MARK: Silent-link watchdog

    func testTheWatchdogThresholdsLeaveRoomForNormalReadings() {
        // Longer than the one-minute packet spacing several times over, and than LibreLoop's 150 seconds
        XCTAssertEqual(Libre2LinkHealth.silenceThreshold, .minutes(5))
        XCTAssertGreaterThan(Libre2LinkHealth.silenceThreshold, Features.minimumDirectUpdateInterval(oneMinuteReadingsEnabled: false))
        XCTAssertLessThan(Libre2LinkHealth.silenceThreshold, LibreTransmitterManagerV3.signalLossInterval)
        XCTAssertLessThanOrEqual(Libre2LinkHealth.checkInterval, .minutes(1))
        XCTAssertGreaterThanOrEqual(Libre2LinkHealth.firstRestartSpacing, .minutes(15))
    }

    func testTheWatchdogActsOnASilentConnection() {
        var health = Libre2LinkHealth()
        health.didConnect()
        XCTAssertFalse(health.shouldRestart(now: now + .hours(1)), "not before the watchdog has seen the connection")
        health.sawConnection(at: now)
        health.didReceivePacket(at: now)
        XCTAssertFalse(health.shouldRestart(now: now + .minutes(4)))
        XCTAssertTrue(health.shouldRestart(now: now + .minutes(5)))
        health.didReceivePacket(at: now + .minutes(5))
        XCTAssertFalse(health.shouldRestart(now: now + .minutes(6)))
    }

    func testTheWatchdogActsOnAConnectionThatNeverGivesItsFirstPacket() {
        XCTAssertEqual(Libre2LinkHealth.firstPacketTimeout, .minutes(3))
        var health = Libre2LinkHealth()
        health.didConnect()
        health.sawConnection(at: now)
        health.sawConnection(at: now + .minutes(1))
        XCTAssertFalse(health.shouldRestart(now: now + .minutes(2.9)), "time for the Gen 2 handshake")
        XCTAssertTrue(health.shouldRestart(now: now + .minutes(3)))
        health.didRestart(at: now + .minutes(3))
        XCTAssertFalse(health.didDisconnect())
        XCTAssertEqual(health.failuresWithoutPacket, 1, "counts towards the connection problem alert")

        // The next connection is dropped too, after the spacing between watchdog reconnects
        health.didConnect()
        health.sawConnection(at: now + .minutes(4))
        XCTAssertFalse(health.shouldRestart(now: now + .minutes(10)))
        XCTAssertTrue(health.shouldRestart(now: now + .minutes(18)))

        // A first packet in time
        var working = Libre2LinkHealth()
        working.didConnect()
        working.sawConnection(at: now)
        working.didReceivePacket(at: now + .minutes(1))
        XCTAssertFalse(working.shouldRestart(now: now + .minutes(4)))
    }

    func testWatchdogReconnectsBackOff() {
        var health = Libre2LinkHealth()
        var time = now
        var restarts: [TimeInterval] = []
        // A sensor that sends one packet after each reconnect, then goes silent again
        for _ in 0..<5 {
            health.didConnect()
            health.didReceivePacket(at: time)
            time += .minutes(1)
            while !health.shouldRestart(now: time) {
                time += Libre2LinkHealth.checkInterval
            }
            restarts.append(time.timeIntervalSince(now))
            health.didRestart(at: time)
            _ = health.didDisconnect()
            XCTAssertEqual(health.failuresWithoutPacket, 1, "the drop counts as a failed connection")
        }
        let gaps = zip(restarts.dropFirst(), restarts).map { $0 - $1 }
        XCTAssertEqual(gaps, [.minutes(15), .minutes(30), .hours(1), .hours(1)])
    }

    func testTheBackOffStartsOverAfterAQuietSpell() {
        var health = Libre2LinkHealth()
        health.didReceivePacket(at: now)
        health.didRestart(at: now + .minutes(5))
        health.didReceivePacket(at: now + .minutes(6))
        health.didRestart(at: now + .minutes(25))
        XCTAssertEqual(health.restartSpacing, .minutes(30))

        let later = now + .hours(5)
        health.didReceivePacket(at: later)
        XCTAssertTrue(health.shouldRestart(now: later + .minutes(5)))
        health.didRestart(at: later + .minutes(5))
        XCTAssertEqual(health.restartsInRun, 1)
        XCTAssertEqual(health.restartSpacing, .minutes(15))
    }
}

final class Libre2DirectProblemNotificationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeDefaults(_ name: String = #function) -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testAProblemIsNotifiedOnceItHasLasted() {
        var state = Libre2DirectProblemState()
        XCTAssertFalse(state.seen(at: now, persistence: .minutes(10), repeatInterval: .hours(6)))
        XCTAssertFalse(state.seen(at: now + .minutes(9), persistence: .minutes(10), repeatInterval: .hours(6)))
        XCTAssertTrue(state.seen(at: now + .minutes(10), persistence: .minutes(10), repeatInterval: .hours(6)))
        XCTAssertFalse(state.seen(at: now + .minutes(15), persistence: .minutes(10), repeatInterval: .hours(6)))
        XCTAssertFalse(state.seen(at: now + .hours(6), persistence: .minutes(10), repeatInterval: .hours(6)))
        XCTAssertTrue(state.seen(at: now + .minutes(10) + .hours(6), persistence: .minutes(10), repeatInterval: .hours(6)))
    }

    func testAProblemWithoutPersistenceIsNotifiedAtOnce() {
        var state = Libre2DirectProblemState()
        XCTAssertTrue(state.seen(at: now, persistence: 0, repeatInterval: .hours(6)))
    }

    func testAProblemThatEndsAndComesBackIsNotNotifiedSoonerThanTheRepeatInterval() {
        var state = Libre2DirectProblemState()
        XCTAssertTrue(state.seen(at: now, persistence: 0, repeatInterval: .hours(6)))
        XCTAssertTrue(state.isOver())
        XCTAssertNil(state.since)
        XCTAssertFalse(state.seen(at: now + .hours(1), persistence: 0, repeatInterval: .hours(6)))
        XCTAssertTrue(state.seen(at: now + .hours(6), persistence: 0, repeatInterval: .hours(6)))
    }

    func testOnlyANotifiedOccurrenceIsRemovedWhenItEnds() {
        var state = Libre2DirectProblemState()
        XCTAssertFalse(state.isOver())
        XCTAssertFalse(state.seen(at: now, persistence: .minutes(10), repeatInterval: .hours(6)))
        XCTAssertFalse(state.isOver())

        XCTAssertTrue(state.seen(at: now, persistence: 0, repeatInterval: .hours(6)))
        XCTAssertTrue(state.isOver())
        // Notified before this occurrence began, and not again during it
        XCTAssertFalse(state.seen(at: now + .hours(1), persistence: 0, repeatInterval: .hours(6)))
        XCTAssertFalse(state.isOver())
    }

    func testTheStateIsKeptAcrossCallsAndTheSettingTurnsItOff() {
        let defaults = makeDefaults()
        XCTAssertFalse(NotificationHelper.shouldNotify(.sensorNeedsScan, seenAt: now, defaults: defaults))
        XCTAssertTrue(NotificationHelper.shouldNotify(.sensorNeedsScan, seenAt: now + .minutes(10), defaults: defaults))
        XCTAssertFalse(NotificationHelper.shouldNotify(.sensorNeedsScan, seenAt: now + .minutes(20), defaults: defaults))
        XCTAssertTrue(NotificationHelper.shouldRemoveNotification(.sensorNeedsScan, defaults: defaults))
        XCTAssertFalse(NotificationHelper.shouldRemoveNotification(.sensorNeedsScan, defaults: defaults))

        XCTAssertTrue(NotificationHelper.shouldNotify(.gen2KeysUnavailable, seenAt: now, defaults: defaults))
        defaults.set(false, forKey: Libre2DirectProblem.gen2KeysUnavailable.settingsKey)
        XCTAssertFalse(NotificationHelper.shouldNotify(.gen2KeysUnavailable, seenAt: now + .days(1), defaults: defaults))
    }

    func testEachProblemHasItsOwnSetting() {
        let keys = Set(Libre2DirectProblem.allCases.map(\.settingsKey))
        XCTAssertEqual(keys.count, Libre2DirectProblem.allCases.count)
    }

    func testTheConnectionComesFromTheTransmitterType() {
        XCTAssertEqual(NotificationConnection(transmitterType: "libre2"), .libre2Direct)
        XCTAssertEqual(NotificationConnection(transmitterType: "miaomiao"), .transmitter)
        XCTAssertEqual(NotificationConnection(transmitterType: "bubble"), .transmitter)
        XCTAssertNil(NotificationConnection(transmitterType: "Unknown"))
        XCTAssertNil(NotificationConnection(transmitterType: ""))
    }
}
