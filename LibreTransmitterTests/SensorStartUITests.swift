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
}
