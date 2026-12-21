//
//  SettingsTextTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import XCTest
import LoopKit
import LibreTransmitter
@testable import LibreTransmitterUI

class SettingsTextTests: XCTestCase {

    private let german = Locale(identifier: "de_DE")

    private func mgdl(_ value: Double) -> LoopQuantity {
        LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: value)
    }

    // QuantityFormatter keeps the value and unit on one line with word joiners and no-break spaces
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2060}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    func testReadingInMillimolesWithAGermanLocale() {
        XCTAssertEqual(plain(LastReadingText.glucose(mgdl(100), condition: nil, trend: nil, unit: .millimolesPerLiter, locale: german)),
                       "5,6 mmol/L")
        XCTAssertEqual(plain(LastReadingText.glucose(mgdl(100), condition: nil, trend: .up, unit: .millimolesPerLiter, locale: german)),
                       "5,6 mmol/L " + GlucoseTrend.up.symbol)
        XCTAssertEqual(plain(LastReadingText.spokenGlucose(mgdl(100), condition: nil, trend: .up, unit: .millimolesPerLiter, locale: german)),
                       "5,6 mmol/L, " + GlucoseTrend.up.localizedDescription)
        let milligrams = plain(LastReadingText.glucose(mgdl(100), condition: nil, trend: nil, unit: .milligramsPerDeciliter, locale: german))
        XCTAssertEqual(milligrams.lowercased(), "100 mg/dl")
    }

    func testOutOfRangeReadingsShowLowAndHighInAnyUnitAndLocale() {
        for unit in [LoopUnit.millimolesPerLiter, .milligramsPerDeciliter] {
            XCTAssertEqual(LastReadingText.glucose(mgdl(40), condition: .belowRange, trend: nil, unit: unit, locale: german), "LOW")
            XCTAssertEqual(LastReadingText.glucose(mgdl(500), condition: .aboveRange, trend: .upUp, unit: unit, locale: german),
                           "HIGH " + GlucoseTrend.upUp.symbol)
            XCTAssertEqual(LastReadingText.spokenGlucose(mgdl(40), condition: .belowRange, trend: nil, unit: unit, locale: german), "LOW")
        }
    }

    func testRateOfChangeInMillimolesWithAGermanLocale() {
        let rate = LoopQuantity(unit: .milligramsPerDeciliterPerMinute, doubleValue: 3.6)
        let text = plain(LastReadingText.rate(rate, unit: .millimolesPerLiter, locale: german))
        XCTAssertTrue(text.hasPrefix("0,2 "), text)
        XCTAssertTrue(text.contains("mmol/L"), text)
        XCTAssertFalse(text.contains("."), text)

        let english = plain(LastReadingText.rate(rate, unit: .millimolesPerLiter, locale: Locale(identifier: "en_US")))
        XCTAssertTrue(english.hasPrefix("0.2 "), english)
        let milligrams = plain(LastReadingText.rate(rate, unit: .milligramsPerDeciliter, locale: german))
        XCTAssertTrue(milligrams.hasPrefix("3,6 "), milligrams)
        XCTAssertTrue(milligrams.lowercased().contains("mg/dl"), milligrams)
    }

    func testTheSensorCardStateFollowsTheHUDStatus() {
        let expected: [(SensorHUDStatus?, String, SensorStateText.Severity)] = [
            (.expired, "Expired", .critical), (.failed, "Failed", .critical), (.notDetected, "Not Detected", .critical),
            (.notStarted, "Not Started", .warning), (.warmup, "Warming Up", .normal), (.signalLoss, "Signal Loss", .warning),
            (nil, "Operational", .normal)
        ]
        for (status, text, severity) in expected {
            let state = SensorStateText.state(status: status, hasSensorData: true)
            XCTAssertEqual(state.text, text)
            XCTAssertEqual(state.severity, severity, text)
        }
        XCTAssertEqual(SensorStateText.state(status: nil, hasSensorData: false).text, "–")
        XCTAssertEqual(SensorStateText.state(status: .expired, hasSensorData: false).text, "Expired", "known from the saved dates")
    }

    func testAfterARelaunchSettingsWaitsForTheNextReadingNotTheFirst() {
        XCTAssertEqual(LastReadingText.placeholder(sessionIsOver: false, hasEarlierReading: true), "Waiting for the next reading…")
        XCTAssertEqual(LastReadingText.placeholder(sessionIsOver: false, hasEarlierReading: false), "Waiting for first reading…")
        XCTAssertEqual(LastReadingText.placeholder(sessionIsOver: true, hasEarlierReading: true), "No readings — replace the sensor.")
    }

    func testASensorThatHasNotStartedIsWarnedAbout() {
        let warning = SettingsView.connectionWarning(isPaired: true, sessionIsOver: false, status: .notStarted, connectionState: "Notifying")
        XCTAssertEqual(warning?.title, "Sensor Not Started")
        XCTAssertEqual(warning?.message, "This sensor hasn't been started. Start it with the Libre app or reader.")
        XCTAssertNil(SettingsView.connectionWarning(isPaired: false, sessionIsOver: false, status: .notStarted, connectionState: "Notifying"))
        XCTAssertNil(SettingsView.connectionWarning(isPaired: true, sessionIsOver: false, status: nil, connectionState: "Notifying"))
        XCTAssertEqual(SettingsView.connectionWarning(isPaired: true, sessionIsOver: false, status: nil, connectionState: "powerOff")?.title,
                       "Bluetooth Is Off")
    }

    func testBluetoothOffOrNotAllowedIsWarnedAboutBeforeTheSignalLossItCauses() {
        let off = SettingsView.connectionWarning(isPaired: true, sessionIsOver: false, status: .signalLoss,
                                                 connectionState: BluetoothmanagerState.powerOff.rawValue)
        XCTAssertEqual(off, SettingsView.ConnectionWarning(title: "Bluetooth Is Off",
                                                           message: "Turn on Bluetooth in Control Center or Settings to get glucose readings."))

        let notAllowed = SettingsView.connectionWarning(isPaired: true, sessionIsOver: false, status: .signalLoss,
                                                        connectionState: BluetoothmanagerState.unauthorized.rawValue)
        XCTAssertEqual(notAllowed?.title, "Bluetooth Not Allowed")
        XCTAssertEqual(notAllowed?.message, "This app is not allowed to use Bluetooth, so it cannot get glucose readings. Allow Bluetooth for this app in Settings.")
        XCTAssertEqual(notAllowed?.opensAppSettings, true)

        XCTAssertEqual(SettingsView.connectionWarning(isPaired: true, sessionIsOver: false, status: .signalLoss,
                                                      connectionState: BluetoothmanagerState.Notifying.rawValue)?.title, "Signal Loss")
        XCTAssertNil(SettingsView.connectionWarning(isPaired: true, sessionIsOver: true, status: nil,
                                                    connectionState: BluetoothmanagerState.unauthorized.rawValue))
    }

    func testRecentReadingTexts() {
        XCTAssertEqual(RecentReadingText.source(.live), "Live")
        XCTAssertEqual(RecentReadingText.source(.backfill), "Backfill")
        XCTAssertEqual(RecentReadingText.smoothed(true), "Yes")
        XCTAssertEqual(RecentReadingText.smoothed(false), "No")
        XCTAssertEqual(RecentReadingText.sensorAge(.days(2) + .hours(3) + .minutes(4)), "2d 3h")
        XCTAssertEqual(RecentReadingText.sensorAge(.minutes(42)), "42m")
    }

    func testThePairingScreenWarnsAboutBluetoothFromLoopsState() {
        func warning(_ state: BluetoothState, _ authorization: BluetoothAuthorization = .authorized) -> SettingsView.ConnectionWarning? {
            SettingsView.setupBluetoothWarning(state: state, authorization: authorization)
        }
        XCTAssertEqual(warning(.poweredOff), SettingsView.bluetoothWarning(.powerOff))
        XCTAssertEqual(warning(.poweredOff)?.title, "Bluetooth Is Off")
        XCTAssertEqual(warning(.unauthorized), SettingsView.bluetoothWarning(.unauthorized))
        XCTAssertEqual(warning(.unknown, .denied)?.opensAppSettings, true)
        XCTAssertEqual(warning(.poweredOff, .restricted)?.title, "Bluetooth Not Allowed")
        XCTAssertNil(warning(.poweredOn))
        XCTAssertNil(warning(.unknown, .notDetermined))
        XCTAssertNil(warning(.resetting))
    }

    func testTheNotificationSectionForTheConnectionInUseComesFirst() {
        XCTAssertEqual(NotificationSettingsSection.order(for: .libre2Direct), [.libre2Direct, .general, .transmitter])
        XCTAssertEqual(NotificationSettingsSection.order(for: .transmitter), [.transmitter, .general, .libre2Direct])
        XCTAssertEqual(NotificationSettingsSection.order(for: nil), [.general, .transmitter, .libre2Direct])
    }

    func testOnlyTheOtherConnectionsNotificationSectionIsMarkedUnused() {
        XCTAssertTrue(NotificationSettingsSection.transmitter.isUnused(with: .libre2Direct))
        XCTAssertTrue(NotificationSettingsSection.libre2Direct.isUnused(with: .transmitter))
        for section in [NotificationSettingsSection.general, .transmitter, .libre2Direct] {
            XCTAssertFalse(section.isUnused(with: nil))
        }
        XCTAssertFalse(NotificationSettingsSection.general.isUnused(with: .transmitter))
        XCTAssertFalse(NotificationSettingsSection.libre2Direct.isUnused(with: .libre2Direct))
    }
}
