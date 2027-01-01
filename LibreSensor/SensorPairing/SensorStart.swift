//
//  SensorStart.swift
//  LibreTransmitter
//

import Foundation
import LoopKit

/// What a scan is for
public enum SensorScanPurpose: String, Codable, Equatable, Sendable {
    /// Pair with the sensor; start it first if it is new
    case connect
    /// Only start a new sensor, while another one stays paired
    case startOnly
}

/// Why a scan stopped without changing the sensor
public enum SensorScanProblem: Equatable, Sendable {
    case currentSensor      // the sensor in use (only for .startOnly)
    case ended              // expired, shutdown or failure
    case unsupported        // not a Libre 2
    case unreadable         // bad length, bad CRC or unknown state
    case startUncertain     // still not started, too soon after a start whose reply was lost
    case startingNotAllowed // new sensor, but this build may not start sensors
}

public enum SensorScanDecision: Equatable, Sendable {
    case pair            // 0x1E only
    case startAndPair    // 0x1E, then 0x1B
    case start           // 0x1B only
    case confirm         // nothing: it runs already, and is remembered as the next sensor
    case stop(SensorScanProblem)
}

/// The sensor that was started, or may have been. Holds nothing that could connect to it.
public struct StartedSensor: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case startSent, started }
    public var uid: Data
    public var patchInfo: Data
    public var serial: String?
    public var maxWearMinutes: Int
    public var startDate: Date       // when the start command was sent
    public var status: Status

    public init(uid: Data, patchInfo: Data, serial: String?, maxWearMinutes: Int, startDate: Date, status: Status) {
        self.uid = uid
        self.patchInfo = patchInfo
        self.serial = serial
        self.maxWearMinutes = maxWearMinutes
        self.startDate = startDate
        self.status = status
    }

    public static let warmup: TimeInterval = 60 * 60

    public var readyDate: Date {
        startDate.addingTimeInterval(Self.warmup)
    }

    public func isReady(now: Date) -> Bool {
        now >= readyDate
    }

    public func isOver(now: Date) -> Bool {
        maxWearMinutes > 0 && now >= startDate.addingTimeInterval(TimeInterval(maxWearMinutes) * 60)
    }
}

public enum SensorScanPlan {
    /// How long after a start with a lost reply a sensor that still says "not started" is left alone
    public static let uncertainStartWait: TimeInterval = 2 * 60

    public static func decide(purpose: SensorScanPurpose, uid: Data, patchInfo: Data, memoryIsValid: Bool,
                              state: SensorState, currentUID: Data?, startedSensor: StartedSensor?,
                              startingAllowed: Bool, now: Date) -> SensorScanDecision {
        let patchInfo = Data(patchInfo)
        guard uid.count == 8, patchInfo.count == 6 || patchInfo.count == 8 else {
            return .stop(.unreadable)
        }

        let family = patchInfo[2] >> 4
        let sensorType = SensorType(patchInfo: patchInfo)
        let generation = (try? Libre2Gen2.securityGeneration(patchInfo: [UInt8](patchInfo))) ?? 0
        // Use the same rule as pairing does for each generation: Gen 1 requires .libre2 (SensorType
        // already maps every family-3 version < 9 to .libre2, and FRAM CRCs reject any batch using a
        // different key); Gen 2 accepts any family-3 Gen 2 type (.libre2US, .libre2CA, .libre2Gen2).
        let isSupportedLibre2: Bool
        switch generation {
        case 1:
            isSupportedLibre2 = family == 3 && sensorType == .libre2
        case 2:
            isSupportedLibre2 = family == 3 && (sensorType == .libre2US || sensorType == .libre2CA || sensorType == .libre2Gen2)
        default:
            isSupportedLibre2 = false
        }
        guard isSupportedLibre2 else {
            return .stop(.unsupported)
        }

        guard memoryIsValid else {
            return .stop(.unreadable)
        }

        switch state {
        case .expired, .shutdown, .failure:
            return .stop(.ended)
        case .unknown:
            return .stop(.unreadable)
        case .notYetStarted, .starting, .ready:
            break
        }

        if purpose == .startOnly, uid == currentUID {
            return .stop(.currentSensor)
        }

        if state == .starting || state == .ready {
            return purpose == .connect ? .pair : .confirm
        }

        guard startingAllowed else {
            return .stop(.startingNotAllowed)
        }

        if let startedSensor,
           startedSensor.uid == uid,
           startedSensor.status == .startSent,
           now.timeIntervalSince(startedSensor.startDate) < uncertainStartWait {
            return .stop(.startUncertain)
        }

        return purpose == .connect ? .startAndPair : .start
    }

    public static func currentSensorUID(in defaults: UserDefaults) -> Data? {
        defaults.preSelectedUid
            ?? defaults.preSelectedSensor?.uuid
            ?? defaults.currentSensor.flatMap(Data.init(hexString:))
    }

    static func serialNumber(uid: Data, patchInfo: Data) -> String? {
        let patchInfo = Data(patchInfo)
        guard patchInfo.count >= 3, let family = SensorFamily(rawValue: Int(patchInfo[2] >> 4)) else {
            return nil
        }
        return SensorSerialNumber(withUID: uid, sensorFamily: family)?.serialNumber
    }

    /// The sensor to connect later, found running: the one this app started, or one started elsewhere, saved here
    static func rememberRunningSensor(uid: Data, patchInfo: Data, sensorData: SensorData, now: Date,
                                      in defaults: UserDefaults) -> StartedSensor {
        if let saved = defaults.startedSensor, saved.uid == uid {
            return saved
        }
        let running = StartedSensor(uid: uid, patchInfo: patchInfo, serial: serialNumber(uid: uid, patchInfo: patchInfo),
                                    maxWearMinutes: sensorData.maxMinutesWearTime,
                                    startDate: now.addingTimeInterval(-60 * TimeInterval(sensorData.minutesSinceStart)),
                                    status: .started)
        defaults.startedSensor = running
        return running
    }

    /// A later scan that finds a `.startSent` sensor `.starting` or `.ready` confirms it started.
    static func confirmStartedSensorIfNeeded(uid: Data, in defaults: UserDefaults,
                                             log: ((String, DeviceLogEntryType) -> Void)? = nil) {
        guard var saved = defaults.startedSensor,
              saved.uid == uid,
              saved.status == .startSent else {
            return
        }
        saved.status = .started
        defaults.startedSensor = saved
        log?("confirmed sensor \(uid.hexEncodedString()) is started", .connection)
    }

    static func pairingError(for problem: SensorScanProblem, patchInfo: Data,
                             framCount: Int, memoryIsValid: Bool) -> PairingError {
        switch problem {
        case .currentSensor:
            return .currentSensorScanned
        case .ended:
            return .sensorEnded
        case .unsupported:
            return .wrongSensorType(patchInfo: patchInfo)
        case .unreadable:
            return framCount == 344 && !memoryIsValid ? .decryptionError : .noSensorData
        case .startUncertain:
            return .startUncertain
        case .startingNotAllowed:
            return .startingNotAllowed
        }
    }
}
