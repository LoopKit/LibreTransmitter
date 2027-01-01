//
//  SensorChangeSession.swift
//  LibreTransmitterUI
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation
import LibreTransmitter
import LoopKit

/// Coordinates an undoable disconnect while changing a Libre 2 sensor.
/// Resumes the previous sensor at most once if it was paused and no new sensor was saved.
public final class SensorChangeSession {
    private enum State {
        case idle
        case paused
        case finished
        case resumed
    }

    private var state: State = .idle
    private let pauseCurrentSensor: () -> Void
    private let resumeCurrentSensor: () -> Void
    private let finishChange: () -> Void

    public init(
        pauseCurrentSensor: @escaping () -> Void,
        resumeCurrentSensor: @escaping () -> Void,
        finishChange: @escaping () -> Void
    ) {
        self.pauseCurrentSensor = pauseCurrentSensor
        self.resumeCurrentSensor = resumeCurrentSensor
        self.finishChange = finishChange
    }

    public var isPaused: Bool {
        state == .paused
    }

    /// Disconnects the current sensor before scanning. Calling again while already paused keeps it paused.
    public func pause() {
        switch state {
        case .idle, .resumed:
            state = .paused
            pauseCurrentSensor()
        case .paused, .finished:
            break
        }
    }

    /// Finalizes the change after the new sensor has been saved, preventing any later resume.
    public func completeWithSavedSensor() {
        guard state != .finished else { return }
        state = .finished
        finishChange()
    }

    /// Reconnects the previous sensor if it was paused and no new sensor was saved.
    public func resumeIfNeeded() {
        guard state == .paused else { return }
        state = .resumed
        resumeCurrentSensor()
    }

    deinit {
        resumeIfNeeded()
    }
}

enum SensorTimeFormatting {
    static func shortTime(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

enum SensorPairingStorage {
    /// Forgets the sensor that was started for later once another sensor takes over: it, or one used in its
    /// place. Pairing the current sensor again keeps it.
    static func forgetStartedSensor(
        afterPairing pairedUID: Data,
        previousUID: Data?,
        in userDefaults: UserDefaults = .standard,
        cancelReminder: () -> Void = { NotificationHelper.cancelStartedSensorReadyReminder() }
    ) {
        guard let started = userDefaults.startedSensor, started.uid == pairedUID || pairedUID != previousUID else {
            return
        }
        userDefaults.startedSensor = nil
        cancelReminder()
    }

    /// Persists calibration and pairing credentials for a Libre 2 direct sensor.
    /// Returns false if calibration could not be stored in the keychain.
    @discardableResult
    static func savePairedSensor(
        _ info: SensorPairingInfo,
        userDefaults: UserDefaults = .standard,
        saveCalibration: (SensorData.CalibrationInfo) throws -> Void = { try KeychainManager.standard.setLibreNativeCalibrationData($0) },
        notifyCalibration: (NotificationHelper.CalibrationMessage) -> Void = { NotificationHelper.sendCalibrationNotification($0) },
        cancelReminder: () -> Void = { NotificationHelper.cancelStartedSensorReadyReminder() }
    ) -> Bool {
        if let calibrationData = info.calibrationData {
            do {
                try saveCalibration(calibrationData)
            } catch {
                notifyCalibration(.invalidCalibrationData)
                return false
            }
            notifyCalibration(.success)
            userDefaults.calibrationMapping = CalibrationToSensorMapping(
                uuid: info.uuid,
                reverseFooterCRC: calibrationData.isValidForFooterWithReverseCRCs
            )
        }

        let previousUID = SensorScanPlan.currentSensorUID(in: userDefaults)
        let maxAge = info.sensorData?.maxMinutesWearTime ?? 0
        let sensor = Sensor(
            uuid: info.uuid,
            patchInfo: info.patchInfo,
            maxAge: maxAge,
            sensorName: info.sensorName,
            macAddress: info.macAddress,
            keyIndex: info.keyIndex,
            streamingAuthData: info.streamingAuthData
        )
        userDefaults.preSelectedSensor = sensor
        userDefaults.preSelectedUid = info.uuid
        userDefaults.preSelectedDevice = nil

        SelectionState.shared.selectedUID = nil
        SelectionState.shared.selectedStringIdentifier = nil

        forgetStartedSensor(afterPairing: info.uuid, previousUID: previousUID, in: userDefaults, cancelReminder: cancelReminder)
        return true
    }
}
