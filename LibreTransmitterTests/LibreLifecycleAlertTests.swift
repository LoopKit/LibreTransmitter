//
//  LibreLifecycleAlertTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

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
}
