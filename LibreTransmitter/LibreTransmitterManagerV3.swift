//
//  LibreTransmitterManager.swift
//  Created by LoopKit Authors on 25/02/2019.
//  Copyright © 2019 LoopKit Authors. All rights reserved.
//

import Foundation
import HealthKit
import LoopKit
import LoopKitUI
import UIKit
import UserNotifications
import Combine

import CoreBluetooth
import os.log

/// A sensor state shown in Loop's HUD
public enum SensorHUDStatus: Equatable {
    case failed
    case expired
    case notDetected
    case notStarted
    case warmup
    case signalLoss

    /// Whether Loop's HUD shows a critical badge on the CGM for this status
    public var hasCriticalBadge: Bool {
        self == .failed || self == .expired || self == .notDetected
    }
}

/// A badge Loop's HUD shows on the CGM
public enum SensorHUDBadge: Equatable {
    /// A failed, expired or not detected sensor
    case critical
    /// A sensor with less than `expiringSoonInterval` left
    case expiringSoon

    static let expiringSoonInterval = TimeInterval(hours: 2)

    /// A sensor ending soon still works, so it is a warning, unlike a sensor that needs replacing now
    public var state: DeviceStatusElementState {
        switch self {
        case .critical:
            return .critical
        case .expiringSoon:
            return .warning
        }
    }

    /// The badge for HUD status `status`, with `timeLeft` until the sensor expires (nil when unknown)
    static func badge(for status: SensorHUDStatus?, timeLeft: TimeInterval?) -> SensorHUDBadge? {
        if status?.hasCriticalBadge == true {
            return .critical
        }
        if let timeLeft, timeLeft > 0, timeLeft < expiringSoonInterval {
            return .expiringSoon
        }
        return nil
    }
}

/// How far the sensor is through its warmup, or near the end of its life, for Loop's HUD and settings
public struct SensorLifecycleProgress: Equatable {
    public enum Phase: Equatable {
        case warmup
        case endOfLife
    }

    public var phase: Phase
    /// From 0 to 1
    public var percentComplete: Double
    /// Until warmup completes or the sensor expires, 0 once past
    public var timeRemaining: TimeInterval
    public var progressState: DeviceLifecycleProgressState

    /// The HUD shows the end of the sensor's life only within this time of its expiry, as G7SensorKit does
    static let endOfLifeInterval = TimeInterval(hours: 48)
    static let endOfLifeWarningInterval = TimeInterval(hours: 24)

    /// The warmup progress of a sensor with HUD status `status` activated at `activatedAt`, nil when not
    /// in warmup. A sensor that still reports starting after the hour stays at 100%.
    public static func warmup(now: Date, status: SensorHUDStatus?, activatedAt: Date?) -> SensorLifecycleProgress? {
        guard status == .warmup, let activatedAt else {
            return nil
        }
        let elapsed = max(now.timeIntervalSince(activatedAt), 0)
        let warmup = GlucoseAlgorithm.warmupInterval
        return SensorLifecycleProgress(phase: .warmup, percentComplete: min(elapsed / warmup, 1),
                                       timeRemaining: max(warmup - elapsed, 0), progressState: .normalCGM)
    }

    /// The progress Loop's HUD shows: the warmup, then the share of the sensor's life used within
    /// `endOfLifeInterval` of its expiry (a warning in the last `endOfLifeWarningInterval`), and a full
    /// critical bar once expired. The end date needs a known wear limit (`maxWearMinutes` above 0).
    public static func hud(now: Date, status: SensorHUDStatus?, activatedAt: Date?, expiresAt: Date?,
                           maxWearMinutes: Int) -> SensorLifecycleProgress? {
        if status == .expired {
            return SensorLifecycleProgress(phase: .endOfLife, percentComplete: 1, timeRemaining: 0, progressState: .critical)
        }
        if let warmup = warmup(now: now, status: status, activatedAt: activatedAt) {
            return warmup
        }
        guard maxWearMinutes > 0, let activatedAt, let expiresAt, expiresAt > activatedAt else {
            return nil
        }
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining < endOfLifeInterval else {
            return nil
        }
        if remaining <= 0 {
            return SensorLifecycleProgress(phase: .endOfLife, percentComplete: 1, timeRemaining: 0, progressState: .critical)
        }
        let used = now.timeIntervalSince(activatedAt) / expiresAt.timeIntervalSince(activatedAt)
        return SensorLifecycleProgress(phase: .endOfLife, percentComplete: min(max(used, 0), 1), timeRemaining: remaining,
                                       progressState: remaining < endOfLifeWarningInterval ? .warning : .normalCGM)
    }
}

/// A sensor that is no longer the current one, kept in the manager state as G7SensorKit keeps its
/// previous sensor, so its serial and dates can still be looked up (for a replacement claim, say)
public struct LibreSensorRecord: RawRepresentable, Equatable {
    public typealias RawValue = [String: Any]

    public enum EndReason: String {
        case expired
        case failed
        /// Replaced while it still ran
        case replaced
    }

    public var serial: String?
    public var activatedAt: Date?
    /// At its expiry when it expired by date, otherwise at its last reading
    public var endedAt: Date
    public var endReason: EndReason

    public init(serial: String?, activatedAt: Date?, endedAt: Date, endReason: EndReason) {
        self.serial = serial
        self.activatedAt = activatedAt
        self.endedAt = endedAt
        self.endReason = endReason
    }

    public init?(rawValue: RawValue) {
        guard let endedAt = rawValue["endedAt"] as? Date,
              let endReason = (rawValue["endReason"] as? String).flatMap(EndReason.init(rawValue:)) else {
            return nil
        }
        self.endedAt = endedAt
        self.endReason = endReason
        serial = rawValue["serial"] as? String
        activatedAt = rawValue["activatedAt"] as? Date
    }

    public var rawValue: RawValue {
        var rawValue: RawValue = ["endedAt": endedAt, "endReason": endReason.rawValue]
        rawValue["serial"] = serial
        rawValue["activatedAt"] = activatedAt
        return rawValue
    }
}

/// The sensor details Loop persists for the manager (its `rawState`), so the HUD status is known
/// after a relaunch before the first reading. Loop drops them when the CGM manager is deleted.
struct LibreCGMManagerState: RawRepresentable, Equatable {
    typealias RawValue = CGMManager.RawStateValue

    var activatedAt: Date?
    var expiresAt: Date?
    var sensorMaxMinutesWearTime: Int = 0
    /// The newest reading's date, nil until the first reading after pairing
    var latestReadingDate: Date?
    /// The sensor (UID in hex) whose sensor end event was recorded, so it is recorded once
    var sensorEndReportedFor: String?
    /// How that sensor ended, expired or failed
    var sensorEndReason: LibreSensorRecord.EndReason?
    /// The current sensor's serial number, nil until its first reading
    var sensorSerial: String?
    /// The sensor before the current one
    var previousSensor: LibreSensorRecord?
    /// The current sensor as it was when pairing started, which clears its dates: archived as the
    /// previous sensor if a different sensor is paired
    var unpairedSensor: LibreSensorRecord?
    /// The sensor (UID in hex) whose sensor issue event was recorded last, so a relaunch does not record it again
    var sensorIssueReportedFor: String?
    /// That event's error code
    var sensorIssueCode: String?
    /// What the alerts timed from the sensor's expiry were scheduled for, see `LibreLifecycleAlertSchedule.key`
    var lifecycleAlertsScheduledFor: String?
    /// The sensor (UID in hex) the sensor failed alert was issued for
    var sensorFailedAlertIssuedFor: String?
    /// The sensor (UID in hex) that reported itself expired before its known end, and was alerted about then
    var sensorExpiredAlertIssuedFor: String?
    /// Whether the connection problem alert is up, until the next packet from the sensor
    var connectionProblemAlertIssued = false

    init(activatedAt: Date? = nil, expiresAt: Date? = nil, sensorMaxMinutesWearTime: Int = 0, latestReadingDate: Date? = nil,
         sensorEndReportedFor: String? = nil, sensorEndReason: LibreSensorRecord.EndReason? = nil, sensorSerial: String? = nil,
         previousSensor: LibreSensorRecord? = nil, unpairedSensor: LibreSensorRecord? = nil,
         sensorIssueReportedFor: String? = nil, sensorIssueCode: String? = nil, lifecycleAlertsScheduledFor: String? = nil,
         sensorFailedAlertIssuedFor: String? = nil, sensorExpiredAlertIssuedFor: String? = nil,
         connectionProblemAlertIssued: Bool = false) {
        self.activatedAt = activatedAt
        self.expiresAt = expiresAt
        self.sensorMaxMinutesWearTime = sensorMaxMinutesWearTime
        self.latestReadingDate = latestReadingDate
        self.sensorEndReportedFor = sensorEndReportedFor
        self.sensorEndReason = sensorEndReason
        self.sensorSerial = sensorSerial
        self.previousSensor = previousSensor
        self.unpairedSensor = unpairedSensor
        self.sensorIssueReportedFor = sensorIssueReportedFor
        self.sensorIssueCode = sensorIssueCode
        self.lifecycleAlertsScheduledFor = lifecycleAlertsScheduledFor
        self.sensorFailedAlertIssuedFor = sensorFailedAlertIssuedFor
        self.sensorExpiredAlertIssuedFor = sensorExpiredAlertIssuedFor
        self.connectionProblemAlertIssued = connectionProblemAlertIssued
    }

    init(rawValue: RawValue) {
        activatedAt = rawValue["activatedAt"] as? Date
        expiresAt = rawValue["expiresAt"] as? Date
        sensorMaxMinutesWearTime = rawValue["sensorMaxMinutesWearTime"] as? Int ?? 0
        latestReadingDate = rawValue["latestReadingDate"] as? Date
        sensorEndReportedFor = rawValue["sensorEndReportedFor"] as? String
        sensorEndReason = (rawValue["sensorEndReason"] as? String).flatMap(LibreSensorRecord.EndReason.init(rawValue:))
        sensorSerial = rawValue["sensorSerial"] as? String
        previousSensor = (rawValue["previousSensor"] as? LibreSensorRecord.RawValue).flatMap(LibreSensorRecord.init(rawValue:))
        unpairedSensor = (rawValue["unpairedSensor"] as? LibreSensorRecord.RawValue).flatMap(LibreSensorRecord.init(rawValue:))
        sensorIssueReportedFor = rawValue["sensorIssueReportedFor"] as? String
        sensorIssueCode = rawValue["sensorIssueCode"] as? String
        lifecycleAlertsScheduledFor = rawValue["lifecycleAlertsScheduledFor"] as? String
        sensorFailedAlertIssuedFor = rawValue["sensorFailedAlertIssuedFor"] as? String
        sensorExpiredAlertIssuedFor = rawValue["sensorExpiredAlertIssuedFor"] as? String
        connectionProblemAlertIssued = rawValue["connectionProblemAlertIssued"] as? Bool ?? false
    }

    var rawValue: RawValue {
        var rawValue: RawValue = ["sensorMaxMinutesWearTime": sensorMaxMinutesWearTime]
        rawValue["activatedAt"] = activatedAt
        rawValue["expiresAt"] = expiresAt
        rawValue["latestReadingDate"] = latestReadingDate
        rawValue["sensorEndReportedFor"] = sensorEndReportedFor
        rawValue["sensorEndReason"] = sensorEndReason?.rawValue
        rawValue["sensorSerial"] = sensorSerial
        rawValue["previousSensor"] = previousSensor?.rawValue
        rawValue["unpairedSensor"] = unpairedSensor?.rawValue
        rawValue["sensorIssueReportedFor"] = sensorIssueReportedFor
        rawValue["sensorIssueCode"] = sensorIssueCode
        rawValue["lifecycleAlertsScheduledFor"] = lifecycleAlertsScheduledFor
        rawValue["sensorFailedAlertIssuedFor"] = sensorFailedAlertIssuedFor
        rawValue["sensorExpiredAlertIssuedFor"] = sensorExpiredAlertIssuedFor
        if connectionProblemAlertIssued {
            rawValue["connectionProblemAlertIssued"] = true
        }
        return rawValue
    }

    /// The record of the current sensor `sensorId` (its UID in hex) as it is let go `now`: expired or
    /// failed when its end was recorded, otherwise replaced. Nil when nothing is known about it.
    func currentSensorRecord(sensorId: String, now: Date) -> LibreSensorRecord? {
        guard activatedAt != nil || sensorSerial != nil else {
            return nil
        }
        let endReason = sensorEndReportedFor == sensorId ? sensorEndReason ?? .expired : .replaced
        var endedAt = latestReadingDate ?? now
        if endReason == .expired, sensorMaxMinutesWearTime > 0, let expiresAt, expiresAt <= now {
            endedAt = expiresAt
        }
        return LibreSensorRecord(serial: sensorSerial, activatedAt: activatedAt, endedAt: endedAt, endReason: endReason)
    }

    /// Keeps the sensor `previousId` that a different sensor replaces as the previous sensor, or the
    /// one set aside when pairing started, and forgets its serial
    mutating func archiveSensor(_ previousId: String, now: Date) {
        if let record = currentSensorRecord(sensorId: previousId, now: now) ?? unpairedSensor {
            previousSensor = record
        }
        unpairedSensor = nil
        sensorSerial = nil
    }

    /// The state once pairing starts (`resetManager`) with the sensor `currentSensor` (UID in hex): the
    /// current sensor's details are cleared but set aside, see `unpairedSensor`. Its recorded end, and the
    /// alerts about its end, are kept so re-pairing the same ended sensor does not report its end again.
    /// The timed and connection problem alerts are retracted then, so they are forgotten.
    func resetForPairing(currentSensor: String?, now: Date) -> LibreCGMManagerState {
        LibreCGMManagerState(sensorEndReportedFor: sensorEndReportedFor, sensorEndReason: sensorEndReason,
                             previousSensor: previousSensor,
                             unpairedSensor: currentSensor.flatMap { currentSensorRecord(sensorId: $0, now: now) } ?? unpairedSensor,
                             sensorIssueReportedFor: sensorIssueReportedFor, sensorIssueCode: sensorIssueCode,
                             sensorFailedAlertIssuedFor: sensorFailedAlertIssuedFor,
                             sensorExpiredAlertIssuedFor: sensorExpiredAlertIssuedFor)
    }

    /// The lifecycle alerts to retract and to issue, with their delay (0 for now), for the sensor
    /// `sensorId` (UID in hex) with HUD status `status`, recording what was planned so nothing is
    /// issued twice, after a relaunch too. `hasSensorReport` is whether the status comes from what the
    /// transmitter reported since launch, needed to call a failed sensor recovered.
    mutating func planLifecycleAlerts(status: SensorHUDStatus?, sensorId: String?, hasSensorReport: Bool,
                                      now: Date) -> LifecycleAlertPlan {
        var plan = LifecycleAlertPlan()
        // An expired or failed sensor will not connect again, and its own alert tells the user what to do
        if Self.hasEnded(status), connectionProblemAlertIssued {
            plan.retract.append(.connectionProblem)
            connectionProblemAlertIssued = false
        }
        guard let sensorId else {
            return plan
        }
        let knownExpiry = sensorMaxMinutesWearTime > 0 ? expiresAt : nil
        if let knownExpiry {
            let key = LibreLifecycleAlertSchedule.key(sensorId: sensorId, expiresAt: knownExpiry)
            if lifecycleAlertsScheduledFor != key {
                plan.retract += LibreLifecycleAlert.sessionTimed
                plan.issue = LibreLifecycleAlertSchedule.delays(expiresAt: knownExpiry, now: now)
                lifecycleAlertsScheduledFor = key
            }
        }
        // Only transmitters report a failed sensor. Its scheduled expiry alerts are left in place.
        if status == .failed {
            if sensorFailedAlertIssuedFor != sensorId {
                plan.issue[.sensorFailed] = 0
                sensorFailedAlertIssuedFor = sensorId
            }
        } else if sensorFailedAlertIssuedFor == sensorId, hasSensorReport {
            plan.retract.append(.sensorFailed)
            sensorFailedAlertIssuedFor = nil
        }
        // A sensor that reports itself expired before its known end gets no timed alert at the end
        if status == .expired, sensorExpiredAlertIssuedFor != sensorId {
            if knownExpiry.map({ $0 > now }) ?? true {
                plan.issue[.sensorExpired] = 0
            }
            sensorExpiredAlertIssuedFor = sensorId
        }
        return plan
    }

    static func hasEnded(_ status: SensorHUDStatus?) -> Bool {
        status == .expired || status == .failed
    }

    /// Whether to issue the connection problem alert now, recording it: once until the next packet, and
    /// not for a sensor that has expired or failed, which no reconnect brings back
    mutating func shouldIssueConnectionProblemAlert(status: SensorHUDStatus?) -> Bool {
        guard !Self.hasEnded(status), !connectionProblemAlertIssued else {
            return false
        }
        connectionProblemAlertIssued = true
        return true
    }

    /// Forgets the alerts of the sensor being replaced
    mutating func forgetLifecycleAlerts() {
        lifecycleAlertsScheduledFor = nil
        sensorFailedAlertIssuedFor = nil
        sensorExpiredAlertIssuedFor = nil
        connectionProblemAlertIssued = false
    }

    /// Whether the wear limit differs, or a sensor date by more than 2 minutes: computed from whole
    /// minutes of sensor age, the dates move up to a minute between readings of the same sensor.
    func hasDifferentSensorTimes(than other: LibreCGMManagerState) -> Bool {
        func differ(_ lhs: Date?, _ rhs: Date?) -> Bool {
            guard let lhs, let rhs else {
                return (lhs == nil) != (rhs == nil)
            }
            return abs(lhs.timeIntervalSince(rhs)) > .minutes(2)
        }
        return differ(activatedAt, other.activatedAt) || differ(expiresAt, other.expiresAt)
            || sensorMaxMinutesWearTime != other.sensorMaxMinutesWearTime
    }
}

/// What `planLifecycleAlerts` asks for: retractions first, then the alerts to issue with their delay, 0 for now
struct LifecycleAlertPlan: Equatable {
    var retract: [LibreLifecycleAlert] = []
    var issue: [LibreLifecycleAlert: TimeInterval] = [:]
}

open class LibreTransmitterManagerV3: CGMManager, LibreTransmitterDelegate {
    public var inSignalLoss: Bool {
        sensorHUDStatus == .signalLoss
    }

    private let statusObservers = WeakSynchronizedSet<CGMManagerStatusObserver>()
    /// The HUD status observers were last told about
    private let reportedSensorStatus = Locked<SensorHUDStatus?>(nil)
    /// The CGM manager status observers were last told about
    private let reportedCGMStatus = Locked<CGMManagerStatus?>(nil)
    /// The `isSearchingForSensor` observers were last told about
    private let reportedSearching = Locked(false)
    /// The `shortStatusNote` observers were last told about
    private let reportedNote = Locked<String?>(nil)
    /// Whether Bluetooth is scanning, from the latest connection state
    let isScanning = Locked(false)
    /// The latest connection state, nil while there is no connection manager
    let deviceState = Locked<BluetoothmanagerState?>(nil)

    /// Bluetooth scans only when there is no known sensor or transmitter to connect to, so while it
    /// scans it looks for one it has not connected to yet
    public var isSearchingForSensor: Bool {
        isScanning.value
    }
    /// Signal loss starts without a reading, so the status is checked every minute too
    private var sensorStatusTimer: AnyCancellable?
    /// The state byte of the newest sensor data with valid CRCs from a transmitter; nil for Libre 2 direct
    let lastSensorState = Locked<SensorState?>(nil)
    /// Whether the transmitter last reported that it found no sensor
    let sensorNotDetected = Locked(false)
    let managerState = Locked(LibreCGMManagerState())

    public var isInoperable: Bool {
        cgmManagerStatus.isInoperable
    }

    public typealias GlucoseArrayWithPrediction = (trends: [LibreGlucose], historical: [LibreGlucose], prediction: [LibreGlucose])

    /// The readings given to Loop lately, for settings
    public let recentReadings = RecentReadings()

    func recordDelivered(_ result: CGMReadingResult, glucose: [LibreGlucose]) {
        guard case .newData(let samples) = result else {
            return
        }
        recentReadings.add(RecentReadings.readings(from: samples, glucose: glucose, sensorStart: managerState.value.activatedAt))
    }

    public lazy var logger = Logger(forType: Self.self)

    public let isOnboarded = true   // No distinction between created and onboarded

    public var hasValidSensorSession: Bool {
        cgmManagerStatus.hasValidSensorSession
    }

    public var cgmManagerStatus: CGMManagerStatus {
        cgmManagerStatus(for: sensorHUDStatus)
    }

    public var glucoseDisplay: GlucoseDisplayable?

    public func getSoundBaseURL() -> URL? {
        nil
    }

    public func getSounds() -> [Alert.Sound] {
        []
    }

    /// Where the communication log is kept across launches. One for all managers, so writes to the file
    /// stay in order; tests set nil to keep the log in memory.
    static var communicationLogStore = DeviceCommunicationLogStore.standard

    /// The recent device communication, for the communication log in settings
    public let communicationLog = DeviceCommunicationLog(capacity: 500, store: LibreTransmitterManagerV3.communicationLogStore)

    func logDeviceCommunication(_ message: String, type: DeviceLogEntryType = .send) {
        // Redacted as it is kept, with the identifiers known now, so a later sensor change cannot reveal them.
        // Loop's device log gets the same text: it goes into the issue reports users share.
        let redacted = communicationLog.append(message, type: type, identifiers: Self.communicationLogIdentifiers(storedIdentifiers))
        let sensor = UserDefaults.standard.currentSensor.map { LogRedaction.masked(Substring($0)) }
        self.cgmManagerDelegate?.deviceManager(self, logEventForDeviceIdentifier: sensor, type: type, message: redacted, completion: nil)
    }

    /// The sensor and transmitter identifiers the communication log hides, in the forms the log can show
    /// them: sensor UIDs in hex and in decimal bytes, serial numbers, MAC addresses and the Bluetooth device.
    /// Read on the main queue.
    public var communicationLogIdentifiers: [String] {
        var identifiers = storedIdentifiers
        identifiers.others += [sensorInfoObservable.sensorSerial, transmitterInfoObservable.transmitterMacAddress]
        return Self.communicationLogIdentifiers(identifiers)
    }

    /// The sensor UIDs and other identifiers known outside the settings observables, safe to read on any queue
    private var storedIdentifiers: (uids: [Data], others: [String]) {
        let defaults = UserDefaults.standard
        var uids = [defaults.preSelectedSensor?.uuid, defaults.preSelectedUid].compactMap { $0 }
        if let currentSensor = defaults.currentSensor, let uid = Data(hexString: currentSensor) {
            uids.append(uid)
        }
        let others = [managerState.value.sensorSerial, defaults.preSelectedSensor?.macAddress, transmitterMacAddress.value,
                      defaults.preSelectedDevice].compactMap { $0 }
        return (uids, others)
    }

    /// The transmitter's MAC address from its last metadata, for the log to hide. Not read from `proxy`,
    /// which is replaced on the main queue while messages are logged on any queue.
    let transmitterMacAddress = Locked<String?>(nil)

    /// `identifiers` with each sensor UID in every form the log prints it, and MAC addresses with and without
    /// colons. Bytes printed as hex may hold a UID, its first 6 bytes (the last 2 are Abbott's) or a MAC
    /// address, in either byte order.
    static func communicationLogIdentifiers(_ identifiers: (uids: [Data], others: [String])) -> [String] {
        func byteForms(_ bytes: Data) -> [String] {
            [bytes, Data(bytes.reversed())].flatMap { [$0.hexEncodedString(), $0.hex] }
        }
        var result = identifiers.others
        for uid in identifiers.uids {
            result += byteForms(uid) + byteForms(Data(uid.prefix(6))) + [uid.toDebugString()]
            for family in [SensorFamily.libre, .librePro, .libre2, .libreSense] {
                SensorSerialNumber(withUID: uid, sensorFamily: family).map { result.append($0.serialNumber) }
            }
        }
        let macAddresses = identifiers.others.compactMap { identifier -> Data? in
            let digits = identifier.filter { $0 != ":" && $0 != "-" && $0 != " " }
            return digits.count == 12 ? Data(hexString: digits) : nil
        }
        result += macAddresses.flatMap { byteForms($0) + byteForms($0).map(\.formattedMacAddress) }
        result += result.map(\.formattedMacAddress)
        result += result.filter { $0.contains(":") }.map { $0.replacingOccurrences(of: ":", with: "") }
        return result
    }

    public func libreManagerDidRestoreState(found peripherals: [CBPeripheral], connected to: CBPeripheral?) {
        let devicename = to?.name  ?? "no device"
        let id = to?.identifier.uuidString ?? "null"
        
        logger.debug("Bluetooth State restored (Loop restarted?). Found \(peripherals.count) peripherals, and connected to \(devicename) with identifier \(id)")
    }

    public var batteryLevel: Double? {
        let batt = self.proxy?.metadata?.battery
        logger.debug("LibreTransmitterManager was asked to return battery: \(batt.debugDescription)")
        // convert from 8% -> 0.8
        if let battery = proxy?.metadata?.battery {
            return Double(battery) / 100
        }

        return nil
    }

    public var cgmManagerDelegate: CGMManagerDelegate? {
        get {
            return delegate.delegate
        }
        set {
            delegate.delegate = newValue
            refreshDelegateStartDate()
            // A reading that came before Loop attached must not delay the first one it can get
            lastDirectUpdate = nil
        }
    }

    /// The delegate's filter date, for readings processed before `latestBackfill` is set (after a relaunch).
    /// Readings are processed synchronously, so the delegate is asked ahead of time.
    private let delegateStartDate = Locked<Date?>(nil)

    private func refreshDelegateStartDate() {
        Task {
            let startDate = await delegate.call { await $0?.startDateToFilterNewData(for: self) }
            delegateStartDate.value = startDate
        }
    }

    public let delegate = WeakSynchronizedDelegate<CGMManagerDelegate>()

    public var managedDataInterval: TimeInterval?

    /// The sensor start event recorded for a new sensor. Its expected lifetime is the sensor's own
    /// wear limit in minutes (`maxWearMinutes`) when known (above 0), otherwise 14.5 days.
    static func sensorStartEvent(sensorId: String, activatedAt: Date, maxWearMinutes: Int?) -> PersistedCgmEvent {
        let expectedLifetime: TimeInterval
        if let maxWearMinutes, maxWearMinutes > 0 {
            expectedLifetime = .minutes(Double(maxWearMinutes))
        } else {
            expectedLifetime = .hours(24 * 14 + 12)
        }
        return PersistedCgmEvent(
            date: activatedAt,
            type: .sensorStart,
            deviceIdentifier: sensorId,
            expectedLifetime: expectedLifetime,
            warmupPeriod: .hours(1)
        )
    }

    public func verifySensorChange(for sensor: Data, activatedAt: Date, maxWearMinutes: Int? = nil) {

        let sensorId = sensor.hexEncodedString()
        let currentSensor = UserDefaults.standard.currentSensor
        
        logger.debug("\(#function) for potential new sensor identified by uid: \(sensorId), currentsensor: \(String(describing: currentSensor))")
        
        guard currentSensor == nil || currentSensor != sensorId else {
            logger.debug("\(#function) no sensorchange detected")
            return
        }
        
        logDeviceCommunication("New sensor \(sensorId) discovered, activated at \(activatedAt)", type: .connection)
        
        logger.debug("\(#function) sensorchange detected")
        if let currentSensor {
            updateManagerState { $0.archiveSensor(currentSensor, now: Date()) }
        }
        clearSensorTimes()

        reportCgmEvents([Self.sensorStartEvent(sensorId: sensorId, activatedAt: activatedAt, maxWearMinutes: maxWearMinutes)])

        retractLifecycleAlerts(LibreLifecycleAlert.allCases)
        UserDefaults.standard.currentSensor = sensorId
        // After the sensor is switched, so the previous sensor's end is never recorded twice
        updateManagerState { state in
            state.forgetLifecycleAlerts()
            state.sensorEndReportedFor = nil
            state.sensorEndReason = nil
            state.sensorIssueReportedFor = nil
            state.sensorIssueCode = nil
        }
    }

    /// Issue report text. Leaves out sensor bytes, calibration and sensor/transmitter identifiers.
    public var debugDescription: String {
        let state = managerState.value
        let minutesLeft = state.expiresAt.map { Int($0.timeIntervalSinceNow / 60) }
        let defaults = UserDefaults.standard

        return [
            "## LibreTransmitterManager",
            "lastConnected: \(String(describing: lastConnected))",
            "Connection state: \(String(describing: self.proxy?.connectionStateString))",
            "Sensor state: \(String(describing: proxy?.sensorData?.state.description))",
            "Current sensor: \(defaults.currentSensor == nil ? "nil" : "set")",
            "Calibration data: \(calibrationData == nil ? "nil" : "set")",
            "Minutes left: \(String(describing: minutesLeft))",
            "Last reading: \(String(describing: state.latestReadingDate))",
            "HUD status: \(String(describing: sensorHUDStatus))",
            "transmitterbattery: \(String(describing: proxy?.metadata?.batteryString))",
            "providesBLEHeartbeat: \(providesBLEHeartbeat)",
            "shouldSyncToRemoteService: \(shouldSyncToRemoteService)",
            "backfillFromHistory: \(defaults.mmBackfillFromHistory)",
            "glucoseSmoothingMode: \(defaults.glucoseSmoothingMode)",
            "Metainfo::\n\(AppMetaData.allProperties)",
            ""
        ].joined(separator: "\n")
    }

    public func fetchNewDataIfNeeded(_ completion: @escaping (CGMReadingResult) -> Void) {
        logger.debug("fetchNewDataIfNeeded called but we don't continue")

        completion(.noData)
    }

    public var lastConnected: Date?

    internal var latestPrediction: LibreGlucose?

    public var latestBackfill: LibreGlucose? {
        willSet(newValue) {
            guard let newValue else {
                return
            }

            var trend: GlucoseTrend?
            let oldValue = latestBackfill

            logger.debug("latestBackfill set, newvalue is \(newValue.glucose)")

            if let oldValue {
                // the idea here is to use the diff between the old and the new glucose to calculate slope and direction, rather than using trend from the glucose value.
                // this is because the old and new glucose values represent earlier readouts, while the trend buffer contains somewhat more jumpy (noisy) values.
                let timediff = LibreGlucose.timeDifference(oldGlucose: oldValue, newGlucose: newValue)
                logger.debug("timediff is \(timediff)")
                let oldIsRecentEnough = timediff <= TimeInterval.minutes(15)

                trend = oldIsRecentEnough ? newValue.GetGlucoseTrend(last: oldValue) : nil

                self.glucoseDisplay = ConcreteGlucoseDisplayable(glucoseRangeCategory: ConcreteGlucoseDisplayable.rangeCategory(for: newValue.condition),
                                                                 isStateValid: newValue.isStateValid, trendType: trend, isLocal: true, trendRate: nil)
            } else {
                // could consider setting this to ConcreteSensorDisplayable with trendtype GlucoseTrend.flat, but that would be kinda lying
                self.glucoseDisplay = nil
            }
        }
        didSet {
            if let latestBackfill {
                updateManagerState { $0.latestReadingDate = latestBackfill.startDate }
            }
        }
    }

    public let pluginIdentifier: String = "LibreTransmitterManagerV3"

    public required convenience init?(rawState: CGMManager.RawStateValue) {

        self.init()
        managerState.value = LibreCGMManagerState(rawValue: rawState)
        logger.debug("LibreTransmitterManager  has run init from rawstate")

    }

    public var rawState: CGMManager.RawStateValue {
        managerState.value.rawValue
    }

    open var localizedTitle: String { "FreeStyle Libre 1 / 2 / 2+" }

    public let appURL: URL? = nil // URL(string: "spikeapp://")

    /// Whether the connection is a Libre 2 sensor's own: as the proxy sees it, or before there is one, a
    /// sensor paired or being paired over NFC. Transmitters work and are logged as they always were.
    var servesLibre2Direct: Bool {
        proxy?.servesLibre2Direct ?? (UserDefaults.standard.preSelectedUid != nil || SelectionState.shared.selectedUID != nil)
    }

    public var providesBLEHeartbeat: Bool {
        Self.providesBLEHeartbeat(isLibre2Direct: servesLibre2Direct, lastPacket: proxy?.lastPacket, now: Date())
    }

    /// Whether the sensor or transmitter wakes Loop, so Loop does not have the pump do it: a Libre 2 sensor
    /// connected directly only while its packets come (see `Libre2LinkHealth.heartbeatFreshness`), so not
    /// before its first. Otherwise always, as it always was for transmitters.
    static func providesBLEHeartbeat(isLibre2Direct: Bool, lastPacket: Date?, now: Date) -> Bool {
        !isLibre2Direct || Libre2LinkHealth.isFresh(lastPacket: lastPacket, now: now)
    }

    private let reportedHeartbeat = Locked<Bool?>(nil)

    /// Loop reads `providesBLEHeartbeat` only when it gets a reading result or becomes active, so a change
    /// is told with an empty result
    func reportHeartbeatChangeIfNeeded() {
        let provides = providesBLEHeartbeat
        var changed = false
        reportedHeartbeat.mutate { reported in
            changed = reported != nil && reported != provides
            reported = provides
        }
        guard changed else {
            return
        }
        logDeviceCommunication(provides ? "Packets arrive, Loop needs no heartbeat from the pump"
                                        : "No recent packets, Loop may use the pump's heartbeat",
                               type: .connection)
        delegate.notify { delegate in
            await delegate?.cgmManager(self, hasNew: .noData)
        }
    }

    public let providesOwnGlucoseAlerts = false

    /// Loop times the pump's heartbeat from it when the CGM gives none
    public var expectedGlucoseSampleInterval: TimeInterval {
        Self.expectedGlucoseSampleInterval(isLibre2Direct: proxy?.isLibre2Direct == true,
                                           oneMinuteReadingsEnabled: Features.allowOneMinuteReadings)
    }

    /// A Libre 2 sensor connected directly gives Loop a reading every minute with one-minute readings on;
    /// otherwise readings come every 5 minutes, transmitters' too
    static func expectedGlucoseSampleInterval(isLibre2Direct: Bool, oneMinuteReadingsEnabled: Bool) -> TimeInterval {
        isLibre2Direct && oneMinuteReadingsEnabled ? .minutes(1) : .minutes(5)
    }

    public var shouldSyncToRemoteService: Bool {
        UserDefaults.standard.mmSyncToNs
    }

    public required init() {
        lastConnected = nil

        logger.debug("LibreTransmitterManager will be created now")

        if isDeviceSelected {
            establishProxy()
        }

        sensorStatusTimer = Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateSensorStatus()
            }
        observeAppLifecycle()
    }

    private var lifecycleObservers: [NSObjectProtocol] = []
    private let lifecycleTransitions = Locked(AppLifecycleTransitions())

    /// For the communication log: Bluetooth dropouts often start in the background or when the phone locks
    private func observeAppLifecycle() {
        let events: [(Notification.Name, AppLifecycleTransitions.Event)] = [
            (UIApplication.didEnterBackgroundNotification, .didEnterBackground),
            (UIApplication.willEnterForegroundNotification, .willEnterForeground),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, .protectedDataWillBecomeUnavailable),
            (UIApplication.protectedDataDidBecomeAvailableNotification, .protectedDataDidBecomeAvailable)
        ]
        lifecycleObservers = events.map { name, event in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.appLifecycleChanged(event)
            }
        }
    }

    func appLifecycleChanged(_ event: AppLifecycleTransitions.Event, now: Date = Date()) {
        var changed = false
        lifecycleTransitions.mutate { changed = $0.record(event) }
        // Only for a Libre 2 sensor connected directly, whose connection the log follows
        guard changed, servesLibre2Direct else {
            return
        }
        logDeviceCommunication(AppLifecycleTransitions.message(for: event, lastReading: managerState.value.latestReadingDate, now: now),
                               type: .connection)
    }

    public var isDeviceSelected: Bool {
        return UserDefaults.standard.preSelectedDevice != nil || UserDefaults.standard.preSelectedUid != nil || SelectionState.shared.selectedUID != nil
    }
    
    /// Whether this manager is set up for a Libre 2 sensor connected directly to the phone.
    /// `preSelectedDevice` holds the sensor's Bluetooth UUID once discovered, so plugin and saved sensor state are checked too.
    public var isLibre2DirectConnection: Bool {
        if let proxy, proxy.hasActivePlugin {
            return proxy.isLibre2Direct
        }
        if let connection = NotificationConnection(transmitterType: transmitterInfoObservable.transmitterType) {
            return connection == .libre2Direct
        }
        let defaults = UserDefaults.standard
        if defaults.preSelectedUid != nil || SelectionState.shared.selectedUID != nil {
            return true
        }
        guard let device = defaults.preSelectedDevice else {
            return defaults.preSelectedSensor != nil
        }
        if let direct = defaults.libre2DirectDevice {
            return direct == device
        }
        // Not recorded yet: the first launch after an update, with the sensor not found
        return defaults.preSelectedSensor.map { $0.uuid.hexEncodedString() == defaults.currentSensor } ?? false
    }

    /// The UID of the currently paired Libre 2 sensor, if any.
    public var currentSensorUID: Data? {
        SensorScanPlan.currentSensorUID(in: .standard)
    }

    public func resetManager() {
        proxy?.activePlugin?.reset()
        disconnect()
        let resetObservables = {
            self.transmitterInfoObservable.reset()
            self.sensorInfoObservable.reset()
            self.glucoseInfoObservable.reset()
        }
        if Thread.isMainThread {
            resetObservables()
        } else {
            DispatchQueue.main.async(execute: resetObservables)
        }
        lastSensorState.value = nil
        sensorNotDetected.value = false
        let currentSensor = UserDefaults.standard.currentSensor
        // Scheduled again for the sensor that gets paired; a failed or expired sensor's alert stays up
        retractLifecycleAlerts(LibreLifecycleAlert.sessionTimed + [.connectionProblem])
        updateManagerState { $0 = $0.resetForPairing(currentSensor: currentSensor, now: Date()) }
        updateSensorStatus()

    }

    /// Records a sensor that was started during pairing so warm-up shows immediately before Bluetooth data arrives.
    public func recordPairedSensorStart(uuid: Data, patchInfo: Data, startDate: Date, maxWearMinutes: Int) {
        let expiresAt = maxWearMinutes > 0 ? startDate + TimeInterval(minutes: Double(maxWearMinutes)) : nil
        let sensor = Sensor(uuid: uuid, patchInfo: patchInfo, maxAge: maxWearMinutes)
        let serial = Self.serialNumber(of: sensor)

        verifySensorChange(for: uuid, activatedAt: startDate, maxWearMinutes: maxWearMinutes)
        updateSensorTimes(activatedAt: startDate, expiresAt: expiresAt, maxWearMinutes: maxWearMinutes)
        updateManagerState { $0.sensorSerial = serial }

        let applyObservables = {
            self.sensorInfoObservable.activatedAt = startDate
            self.sensorInfoObservable.expiresAt = expiresAt
            self.sensorInfoObservable.sensorMaxMinutesWearTime = maxWearMinutes
            self.sensorInfoObservable.sensorMinutesLeft = maxWearMinutes
            self.sensorInfoObservable.sensorMinutesSinceStart = 0
            self.sensorInfoObservable.sensorSerial = serial ?? "-"
            self.updateSensorStatus()
        }
        if Thread.isMainThread {
            applyObservables()
        } else {
            DispatchQueue.main.async(execute: applyObservables)
        }
    }

    /// Completes a direct Libre 2 sensor change after the new sensor has been saved.
    public func finishDirectSensorChange(with info: SensorPairingInfo) {
        resetManager()
        // The old sensor's reading would show as the new one's until its first; its date still filters what Loop has
        if let latestBackfill {
            delegateStartDate.value = latestBackfill.startDate
        }
        latestBackfill = nil
        latestPrediction = nil
        glucoseDisplay = nil
        countTimesWithoutData = 0
        if let startDate = info.warmupStartDate() {
            recordPairedSensorStart(
                uuid: info.uuid,
                patchInfo: info.patchInfo,
                startDate: startDate,
                maxWearMinutes: info.sensorData?.maxMinutesWearTime ?? 0
            )
        }
        establishProxy()
    }

    public func disconnect() {
        if endConnection(atUsersRequest: true) {
            DispatchQueue.main.async { self.updateSensorStatus() }
        }
    }

    /// Returns whether ending the search or the connection changes the status. Without updating it or
    /// logging, for `deinit`, which must not hand `self` on.
    private func endConnection(atUsersRequest: Bool) -> Bool {
        logger.debug("LibreTransmitterManager disconnect called")

        // Logged here: the proxy's own messages arrive after its delegate is cleared below
        if atUsersRequest, proxy?.servesLibre2Direct == true {
            logDeviceCommunication("Disconnecting at the user's request", type: .connection)
        }
        proxy?.disconnectManually()
        proxy?.delegate = nil
        proxy = nil
        lastConnected = nil
        lastDirectUpdate = nil
        hasDeliveredReading = false

        // The proxy's own state change arrives after its delegate is cleared, so it can't end the search.
        var wasSearching = false
        isScanning.mutate { scanning in
            wasSearching = scanning
            scanning = false
        }
        var hadState = false
        deviceState.mutate { state in
            hadState = state != nil
            state = nil
        }
        return wasSearching || hadState
    }
    
    open func establishProxy() {
        logger.debug("LibreTransmitterManager establishProxy called")

        // Libre 2 direct: one proxy at a time, as each has a central manager with the same restore identifier
        if let proxy, proxy.servesLibre2Direct {
            proxy.disconnectManually()
            proxy.delegate = nil
        }
        proxy = LibreTransmitterProxyManager()
        proxy?.delegate = self
    }

    deinit {
        logger.debug("LibreTransmitterManager deinit called")
        // cleanup any references to events to this class
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        _ = endConnection(atUsersRequest: false)
    }

    public var proxy: LibreTransmitterProxyManager?

    /*
     These properties are mostly useful for swiftui
     */
    public var transmitterInfoObservable = TransmitterInfo()
    public var sensorInfoObservable = SensorInfo()
    public var glucoseInfoObservable = GlucoseInfo()

    var dateFormatter: DateFormatter = ({
        let df = DateFormatter()
        df.dateStyle = .long
        df.timeStyle = .full
        df.locale = Locale.current
        return df
    })()

    // when was the libre2 direct ble update last received?
    var lastDirectUpdate: Date?
    /// Whether a reading has been handed to Loop since this manager started
    var hasDeliveredReading = false

    internal var countTimesWithoutData: Int = 0

    open var pairingService: SensorPairingProtocol {
        #if targetEnvironment(simulator)
        return SimulatedSensorPairingService()
        #else
        let service = SensorPairingService()
        service.deviceLog = { [weak self] message, type in
            self?.logDeviceCommunication(message, type: type)
        }
        return service
        #endif
    }

    open var bluetoothSearcher: BluetoothSearcher {
        return BluetoothSearchManager()
    }
}

// MARK: - HUD status
extension LibreTransmitterManagerV3 {

    /// No reading for longer than this means signal loss: one 5-minute reading missed.
    static let signalLossInterval: TimeInterval = .minutes(6)

    /// The status Loop's HUD shows for a paired sensor, if any, in this order: failed, expired, not
    /// detected, warmup, signal loss. `sensorState` is the sensor's own state, nil when unknown (Libre 2
    /// direct, or no data yet); warmup then falls back to the first hour after `activatedAt`. Expiry by
    /// date needs a known wear limit (`maxWearMinutes` above 0). `lastReadingDate` is the newest
    /// reading's date, nil before the first reading after pairing, so there is no signal loss before it.
    static func sensorHUDStatus(now: Date, isPaired: Bool, sensorState: SensorState?, sensorNotDetected: Bool,
                                activatedAt: Date?, expiresAt: Date?, maxWearMinutes: Int,
                                lastReadingDate: Date?) -> SensorHUDStatus? {
        guard isPaired else {
            return nil
        }
        let sensorState = sensorState == .unknown ? nil : sensorState
        if sensorState == .failure {
            return .failed
        }
        if sensorState == .expired || sensorState == .shutdown {
            return .expired
        }
        if maxWearMinutes > 0, let expiresAt, expiresAt <= now {
            return .expired
        }
        if sensorNotDetected {
            return .notDetected
        }
        if let sensorState {
            if sensorState == .notYetStarted {
                return .notStarted
            }
            if sensorState == .starting {
                return .warmup
            }
        } else if let activatedAt, now.timeIntervalSince(activatedAt) < GlucoseAlgorithm.warmupInterval {
            return .warmup
        }
        if let lastReadingDate, now.timeIntervalSince(lastReadingDate) > signalLossInterval {
            return .signalLoss
        }
        return nil
    }

    /// The sensor issue event to record for the sensor `sensorId` (its UID in hex) with HUD status
    /// `status`: failed or not detected, unless that issue was the last one recorded for it (`reportedFor`,
    /// with error code `reportedCode`, kept across relaunches).
    static func sensorIssueEvent(status: SensorHUDStatus?, sensorId: String?, reportedFor: String?, reportedCode: String?,
                                 date: Date) -> PersistedCgmEvent? {
        guard let sensorId else {
            return nil
        }
        let error: CgmEventError
        switch status {
        case .failed:
            error = CgmEventError(code: "sensorFailed", message: "The sensor reports a failure", isFatal: true)
        case .notDetected:
            error = CgmEventError(code: "sensorNotDetected", message: "The transmitter does not detect a sensor")
        default:
            return nil
        }
        guard reportedFor != sensorId || reportedCode != error.code else {
            return nil
        }
        return PersistedCgmEvent(date: date, type: .sensorIssue, deviceIdentifier: sensorId, error: error)
    }

    /// Whether a recorded sensor issue is over: the status is neither failed nor not detected, and comes
    /// from what the transmitter reported since launch (`hasSensorReport`), not only from saved dates
    static func sensorIssueHasCleared(status: SensorHUDStatus?, hasSensorReport: Bool) -> Bool {
        hasSensorReport && status != .failed && status != .notDetected
    }

    /// The sensor end event to record for the sensor `sensorId` (its UID in hex) with HUD status `status`:
    /// once its session ends by expiry or failure, unless already recorded for it (`endReportedFor`), as
    /// G7SensorKit and LibreLoop do. Dated at the sensor's expiry when it has expired by date (known wear
    /// limit, `maxWearMinutes` above 0), otherwise `now`.
    static func sensorEndEvent(status: SensorHUDStatus?, sensorId: String?, endReportedFor: String?,
                               expiresAt: Date?, maxWearMinutes: Int, now: Date) -> PersistedCgmEvent? {
        guard status == .expired || status == .failed, let sensorId, sensorId != endReportedFor else {
            return nil
        }
        var date = now
        if status == .expired, maxWearMinutes > 0, let expiresAt, expiresAt <= now {
            date = expiresAt
        }
        return PersistedCgmEvent(date: date, type: .sensorEnd, deviceIdentifier: sensorId,
                                 failureMessage: status == .failed ? "The sensor reports a failure" : nil)
    }

    /// The status Loop reads for a sensor with HUD status `sensorStatus` and the persisted `state`. The
    /// session is valid for a paired sensor whose start is known (`activatedAt`) until it can give no more
    /// readings without the user: expired, failed, not started or not detected, as G7SensorKit and LibreLoop
    /// do. Expired and failed sensors are inoperable, as in LibreLoop. Signal loss keeps the session valid.
    static func cgmManagerStatus(isPaired: Bool, sensorStatus: SensorHUDStatus?, state: LibreCGMManagerState,
                                 device: HKDevice?) -> CGMManagerStatus {
        let sessionEnded: Bool
        switch sensorStatus {
        case .failed, .expired, .notStarted, .notDetected:
            sessionEnded = true
        case .warmup, .signalLoss, nil:
            sessionEnded = false
        }
        return CGMManagerStatus(
            hasValidSensorSession: isPaired && state.activatedAt != nil && !sessionEnded,
            inSensorWarmup: isPaired && sensorStatus == .warmup,
            isInoperable: isPaired && (sensorStatus == .failed || sensorStatus == .expired),
            lastCommunicationDate: state.latestReadingDate,
            device: device)
    }

    /// Why a sensor with HUD status `status` gives no readings until it is replaced, nil while it works
    static func inoperableDescription(status: SensorHUDStatus?) -> String? {
        switch status {
        case .failed:
            return LocalizedString("The sensor has failed. Replace it to get readings again.", comment: "Why the CGM is inoperable: the sensor has failed")
        case .expired:
            return LocalizedString("The sensor has expired. Replace it to get readings again.", comment: "Why the CGM is inoperable: the sensor has expired")
        default:
            return nil
        }
    }

    /// A short note for a small display on what stops readings or needs the user, the most pressing first: a
    /// sensor to replace, then Bluetooth (signal loss follows from it), the sensor, the search and the wait
    /// for readings. Nil when no sensor is paired or all is well.
    static func shortStatusNote(isPaired: Bool, status: SensorHUDStatus?, deviceState: BluetoothmanagerState?,
                                isSearching: Bool) -> String? {
        guard isPaired else {
            return nil
        }
        switch status {
        case .failed:
            return LocalizedString("Sensor failed. Replace it.", comment: "Short CGM status note when the sensor has failed")
        case .expired:
            return LocalizedString("Sensor expired. Replace it.", comment: "Short CGM status note when the sensor has expired")
        default:
            break
        }
        switch deviceState {
        case .powerOff:
            return LocalizedString("Bluetooth is off. Turn it on to get readings.", comment: "Short CGM status note when Bluetooth is off")
        case .unauthorized:
            return LocalizedString("Bluetooth is not allowed. Allow it in Settings.", comment: "Short CGM status note when the app may not use Bluetooth")
        default:
            break
        }
        switch status {
        case .notDetected:
            return LocalizedString("Sensor not found. Check the transmitter sits over it.", comment: "Short CGM status note when the transmitter finds no sensor")
        case .notStarted:
            return LocalizedString("Sensor not started. Start it with the Libre app or reader.", comment: "Short CGM status note when the sensor has not been started")
        default:
            break
        }
        if isSearching {
            return LocalizedString("Looking for your sensor. Keep your phone near it.", comment: "Short CGM status note while Bluetooth searches for the sensor")
        }
        switch status {
        case .warmup:
            return LocalizedString("Sensor warming up. Readings start within an hour.", comment: "Short CGM status note during the sensor's warmup")
        case .signalLoss:
            return LocalizedString("No recent readings. Keep your phone near your sensor.", comment: "Short CGM status note when readings have stopped coming")
        default:
            return nil
        }
    }

    public var localizedInoperableDescription: String? {
        Self.inoperableDescription(status: sensorHUDStatus)
    }

    public var shortStatusNote: String? {
        shortStatusNote(for: sensorHUDStatus)
    }

    func shortStatusNote(for status: SensorHUDStatus?) -> String? {
        Self.shortStatusNote(isPaired: isDeviceSelected, status: status, deviceState: deviceState.value, isSearching: isSearchingForSensor)
    }

    public var sensorHUDStatus: SensorHUDStatus? {
        let state = managerState.value
        return Self.sensorHUDStatus(now: Date(),
                                    isPaired: isDeviceSelected,
                                    sensorState: lastSensorState.value,
                                    sensorNotDetected: sensorNotDetected.value,
                                    activatedAt: state.activatedAt,
                                    expiresAt: state.expiresAt,
                                    maxWearMinutes: state.sensorMaxMinutesWearTime,
                                    lastReadingDate: state.latestReadingDate)
    }

    public var sensorHUDBadge: SensorHUDBadge? {
        let state = managerState.value
        // As for expiry by date in sensorHUDStatus, the end date needs a known wear limit
        let timeLeft = state.sensorMaxMinutesWearTime > 0 ? state.expiresAt?.timeIntervalSinceNow : nil
        return SensorHUDBadge.badge(for: sensorHUDStatus, timeLeft: timeLeft)
    }

    /// The sensor before the current one, for settings
    public var previousSensor: LibreSensorRecord? {
        managerState.value.previousSensor
    }

    /// The newest reading's date, kept across relaunches; nil before the current sensor's first reading
    public var latestReadingDate: Date? {
        managerState.value.latestReadingDate
    }

    public var sensorLifecycleProgress: SensorLifecycleProgress? {
        let state = managerState.value
        return SensorLifecycleProgress.hud(now: Date(), status: sensorHUDStatus, activatedAt: state.activatedAt,
                                           expiresAt: state.expiresAt, maxWearMinutes: state.sensorMaxMinutesWearTime)
    }

    /// Applies `change` to the persisted state, telling Loop to save it when it changed
    func updateManagerState(_ change: (inout LibreCGMManagerState) -> Void) {
        var changed = false
        managerState.mutate { state in
            let old = state
            change(&state)
            changed = state != old
        }
        if changed {
            delegate.notify { delegate in
                await delegate?.cgmManagerDidUpdateState(self)
            }
        }
    }

    /// Forgets the previous sensor's dates, wear limit and last reading, so the new sensor shows no
    /// signal loss before its first reading
    func clearSensorTimes() {
        updateManagerState { state in
            state.activatedAt = nil
            state.expiresAt = nil
            state.sensorMaxMinutesWearTime = 0
            state.latestReadingDate = nil
        }
    }

    /// Persists the sensor's dates and wear limit when they changed, see `hasDifferentSensorTimes(than:)`
    func updateSensorTimes(activatedAt: Date?, expiresAt: Date?, maxWearMinutes: Int) {
        updateManagerState { state in
            var new = state
            new.activatedAt = activatedAt
            new.expiresAt = expiresAt
            new.sensorMaxMinutesWearTime = maxWearMinutes
            if new.hasDifferentSensorTimes(than: state) {
                state = new
            }
        }
    }

    /// Records the state of a sensor the transmitter found (nil when unknown) and updates the HUD
    func recordSensorState(_ state: SensorState?) {
        lastSensorState.value = state
        sensorNotDetected.value = false
        DispatchQueue.main.async { self.updateSensorStatus() }
    }

    /// Records that the transmitter found no sensor and updates the HUD
    func recordSensorNotDetected() {
        sensorNotDetected.value = true
        DispatchQueue.main.async { self.updateSensorStatus() }
    }

    public func addStatusObserver(_ observer: CGMManagerStatusObserver, queue: DispatchQueue) {
        statusObservers.insert(observer, queue: queue)
    }

    public func removeStatusObserver(_ observer: CGMManagerStatusObserver) {
        statusObservers.removeElement(observer)
    }

    func cgmManagerStatus(for sensorStatus: SensorHUDStatus?) -> CGMManagerStatus {
        Self.cgmManagerStatus(isPaired: isDeviceSelected, sensorStatus: sensorStatus,
                              state: managerState.value, device: proxy?.device)
    }

    /// Records the current sensor's end event once its session has ended. Checked on every status
    /// update: a new sensor that has already ended leaves the HUD status unchanged.
    private func recordSensorEndIfNeeded(status: SensorHUDStatus?) {
        let sensorId = UserDefaults.standard.currentSensor
        var event: PersistedCgmEvent?
        updateManagerState { state in
            event = Self.sensorEndEvent(status: status, sensorId: sensorId, endReportedFor: state.sensorEndReportedFor,
                                        expiresAt: state.expiresAt, maxWearMinutes: state.sensorMaxMinutesWearTime, now: Date())
            if event != nil {
                state.sensorEndReportedFor = sensorId
                state.sensorEndReason = status == .failed ? .failed : .expired
            }
        }
        if let event {
            logger.debug("Recording sensor end")
            reportCgmEvents([event])
        }
    }

    /// Sensor events are dated from the phone's clock and the sensor's age in whole minutes, so up to this
    /// far ahead is rounding, dated now
    static let futureEventTolerance: TimeInterval = .minutes(2)

    /// `events` split into those to record, the ones dated up to `futureEventTolerance` after `now` dated
    /// `now`, and those dated further ahead, dropped as CGMBLEKit drops them: clock skew or an odd sensor
    /// age would put them in Loop's history ahead of every reading.
    static func eventsNotInTheFuture(_ events: [PersistedCgmEvent], now: Date) -> (kept: [PersistedCgmEvent], dropped: [PersistedCgmEvent]) {
        var kept = [PersistedCgmEvent]()
        var dropped = [PersistedCgmEvent]()
        for var event in events {
            if event.date.timeIntervalSince(now) > futureEventTolerance {
                dropped.append(event)
            } else {
                event.date = min(event.date, now)
                kept.append(event)
            }
        }
        return (kept, dropped)
    }

    /// Hands sensor events to Loop, none dated in the future, see `eventsNotInTheFuture`
    func reportCgmEvents(_ events: [PersistedCgmEvent]) {
        let (kept, dropped) = Self.eventsNotInTheFuture(events, now: Date())
        for event in dropped {
            logDeviceCommunication("Not recording the \(event.type) event dated \(event.date), which is in the future", type: .error)
        }
        guard !kept.isEmpty else {
            return
        }
        delegate.notify { delegate in
            await delegate?.cgmManager(self, hasNew: kept)
        }
    }

    /// Tells Loop when the HUD status or the CGM manager status has changed, so it redraws the HUD
    /// and updates the sensor session
    func updateSensorStatus() {
        let status = sensorHUDStatus
        let cgmStatus = cgmManagerStatus(for: status)
        var hudChanged = false
        reportedSensorStatus.mutate { reported in
            hudChanged = reported != status
            reported = status
        }
        var cgmStatusChanged = false
        reportedCGMStatus.mutate { reported in
            cgmStatusChanged = reported != cgmStatus
            reported = cgmStatus
        }
        let searching = isSearchingForSensor
        reportedSearching.mutate { reported in
            cgmStatusChanged = cgmStatusChanged || reported != searching
            reported = searching
        }
        let note = shortStatusNote(for: status)
        reportedNote.mutate { reported in
            cgmStatusChanged = cgmStatusChanged || reported != note
            reported = note
        }
        recordSensorEndIfNeeded(status: status)
        updateLifecycleAlerts(status: status)
        if hudChanged || cgmStatusChanged {
            if hudChanged {
                logger.debug("HUD sensor status changed to \(String(describing: status))")
            }
            statusObservers.forEach { $0.cgmManager(self, didUpdate: cgmStatus) }
            delegate.notify { delegate in
                delegate?.cgmManager(self, didUpdate: cgmStatus)
            }
        }
        recordSensorIssueIfNeeded(status: status)
        reportHeartbeatChangeIfNeeded()
    }

    /// Records a sensor issue event when the sensor fails or is not found, once per issue, and
    /// forgets it once the transmitter reports the sensor working again
    private func recordSensorIssueIfNeeded(status: SensorHUDStatus?) {
        let sensorId = UserDefaults.standard.currentSensor
        let hasSensorReport = lastSensorState.value != nil
        var event: PersistedCgmEvent?
        updateManagerState { state in
            event = Self.sensorIssueEvent(status: status, sensorId: sensorId, reportedFor: state.sensorIssueReportedFor,
                                          reportedCode: state.sensorIssueCode, date: Date())
            if let event {
                state.sensorIssueReportedFor = sensorId
                state.sensorIssueCode = event.error?.code
            } else if Self.sensorIssueHasCleared(status: status, hasSensorReport: hasSensorReport) {
                state.sensorIssueReportedFor = nil
                state.sensorIssueCode = nil
            }
        }
        if let event {
            reportCgmEvents([event])
        }
    }
}

// MARK: - Convenience functions
extension LibreTransmitterManagerV3 {

    /// The projected current glucose that approximates the official reader: a short forward
    /// extrapolation of the trend, the same distance for rises and falls (see
    /// `predictDisplayGlucose`), with a fall limited to `DisplayProjection.maximumFallMgdl` below the
    /// newest reading, stamped at the newest reading. With `Features.officialAgeOffsetEnabled` and a
    /// known `sensorStart`, the official reader's sensor-age offset is added as in the trend path.
    /// Only shown in the settings view, not sent to Loop.
    internal func createBloodSugarPrediction(_ measurements: [Measurement], calibration: SensorData.CalibrationInfo, sensorStart: Date? = nil) -> LibreGlucose? {
        guard let predicted = measurements.predictDisplayGlucose() else {
            logger.info("not creating blood sugar prediction: not enough usable readings (\(measurements.count))")
            return nil
        }

        // Use the same (filtered) temperature as the newest reading gets in the trend path
        let temperatures = GlucoseAlgorithm.temperatures(
            for: measurements,
            calibrationInfo: calibration,
            smoothTemperature: UserDefaults.standard.temperatureSmoothingEnabled)
        let newestIndex = measurements.indices.max { measurements[$0].date < measurements[$1].date }
        let bgDate = predicted.date

        guard let newestIndex,
              let temperature = temperatures[newestIndex],
              let unadjusted = predicted.calibratedGlucose(calibrationInfo: calibration, temperature: temperature) else {
            logger.debug("Tried to predict glucose value but the result was outside the model's domain")
            return nil
        }

        // Limit how far a fall is projected below the newest usable reading (the one the projection
        // starts from), in mg/dL
        let newestReading = measurements.first { $0.date == predicted.date && $0.rawGlucose > 0 && $0.error == [.OK] }
        // The official reader's sensor-age offset at the newest reading's age, each value at its own level
        let ageMinutes = sensorStart.map { predicted.date.timeIntervalSince($0) / 60 }
        let withAgeOffset: (Double) -> Double = { glucose in
            guard Features.officialAgeOffsetEnabled, let ageMinutes else { return glucose }
            return glucose + GlucoseAlgorithm.OfficialAgeOffset.offset(ageMinutes: ageMinutes, glucose: glucose)
        }
        let projected = withAgeOffset(unadjusted)
        let newest = newestReading?.calibratedGlucose(calibrationInfo: calibration, temperature: temperature).map(withAgeOffset)
        let limited = newest.map { [Measurement].DisplayProjection.limitingFall(projected, newest: $0) } ?? projected

        guard let currentBg = GlucoseAlgorithm.reportableGlucose(limited) else {
            logger.debug("Tried to predict glucose value but the result was outside the reportable range")
            return nil
        }

        logger.debug("Predicted glucose (shown in settings only) was: \(currentBg)")
        return LibreGlucose(unsmoothedGlucose: currentBg, glucoseDouble: currentBg, timestamp: bgDate)
    }

    public func setObservables(sensorData: SensorDataProtocol?, bleData: Libre2.LibreBLEResponse?, metaData: LibreTransmitterMetadata?) {
        logger.debug("setObservables called")
        if let macAddress = metaData?.macAddress {
            transmitterMacAddress.value = macAddress
        }
        DispatchQueue.main.async {

            if let metaData=metaData {
                self.logger.debug("will set transmitterInfoObservable")
                self.transmitterInfoObservable.battery = metaData.batteryString
                self.transmitterInfoObservable.hardware = metaData.hardware ?? ""
                self.transmitterInfoObservable.firmware = metaData.firmware ?? ""
                self.transmitterInfoObservable.sensorType = metaData.sensorType()?.description ?? "Unknown"
                self.transmitterInfoObservable.sensorRegion = metaData.sensorRegion()?.description ?? ""
                self.transmitterInfoObservable.transmitterMacAddress = metaData.macAddress?.formattedMacAddress ?? ""

            }
            let now = Date.now

            self.transmitterInfoObservable.connectionState = self.proxy?.connectionStateString ?? "n/a"
            self.transmitterInfoObservable.transmitterType = self.proxy?.shortTransmitterName ?? "Unknown"
            if let proxy = self.proxy, proxy.hasActivePlugin {
                UserDefaults.standard.libre2DirectDevice = proxy.isLibre2Direct ? UserDefaults.standard.preSelectedDevice : ""
            }

            if let sensorData {
                self.logger.debug("will set sensorInfoObservable")
                self.sensorInfoObservable.sensorAge = sensorData.humanReadableSensorAge
                self.sensorInfoObservable.sensorAgeLeft = sensorData.humanReadableTimeLeft
                self.sensorInfoObservable.sensorMinutesLeft = sensorData.minutesLeft
                self.sensorInfoObservable.activatedAt = now - TimeInterval(minutes: Double(sensorData.minutesSinceStart))
                self.sensorInfoObservable.expiresAt = now + TimeInterval(minutes: Double(sensorData.minutesLeft))
                
                self.sensorInfoObservable.sensorMinutesSinceStart = sensorData.minutesSinceStart
                self.sensorInfoObservable.sensorMaxMinutesWearTime = sensorData.maxMinutesWearTime
                self.updateSensorTimes(activatedAt: self.sensorInfoObservable.activatedAt,
                                       expiresAt: self.sensorInfoObservable.expiresAt,
                                       maxWearMinutes: sensorData.maxMinutesWearTime)

                self.sensorInfoObservable.sensorState = sensorData.state.description
                self.sensorInfoObservable.sensorSerial = sensorData.serialNumber
                self.updateManagerState { $0.sensorSerial = sensorData.serialNumber }

                self.glucoseInfoObservable.checksum = String(sensorData.footerCrc.byteSwapped)

                if let sensorEndTime = sensorData.sensorEndTime {
                    self.sensorInfoObservable.sensorEndTime = self.dateFormatter.string(from: sensorEndTime )

                } else {
                    self.sensorInfoObservable.sensorEndTime = "Unknown or ended"

                }

            } else if let bleData, let sensor = UserDefaults.standard.preSelectedSensor {
                let aday = 86_400.0 // in seconds
                var humanReadableSensorAge: String {
                    let days = TimeInterval(bleData.age * 60) / aday
                    return String(format: "%.2f", days) + " day(s)"
                }

                var maxMinutesWearTime: Int {
                    sensor.maxAge
                }
                
                var minutesSinceStart: Int {
                    bleData.age
                }

                var minutesLeft: Int {
                    maxMinutesWearTime - bleData.age
                }

                var humanReadableTimeLeft: String {
                    let days = TimeInterval(minutesLeft * 60) / aday
                    return String(format: "%.2f", days) + " day(s)"
                }

                // once the sensor has ended we don't know the exact date anymore
                var sensorEndTime: Date? {
                    if minutesLeft <= 0 {
                        return nil
                    }

                    // we can assume that the libre2 direct bluetooth packet is received immediately
                    // after the sensor has been done a new measurement, so using Date() should be fine here
                    return Date().addingTimeInterval(TimeInterval(minutes: Double(minutesLeft)))
                }
                
                self.sensorInfoObservable.sensorMinutesLeft = minutesLeft
                self.sensorInfoObservable.sensorMinutesSinceStart = minutesSinceStart
                
                self.sensorInfoObservable.activatedAt = now - TimeInterval(minutes: Double(minutesSinceStart))
                
                // Also at and past the wear limit, so the HUD shows the sensor expired
                self.sensorInfoObservable.expiresAt = now + TimeInterval(minutes: Double(minutesLeft))
                
                self.sensorInfoObservable.sensorMaxMinutesWearTime = maxMinutesWearTime
                self.updateSensorTimes(activatedAt: self.sensorInfoObservable.activatedAt,
                                       expiresAt: self.sensorInfoObservable.expiresAt,
                                       maxWearMinutes: maxMinutesWearTime)

                self.sensorInfoObservable.sensorAge = humanReadableSensorAge
                self.sensorInfoObservable.sensorAgeLeft = humanReadableTimeLeft
                // Only marks that the sensor has reported: settings shows the state from the HUD status
                self.sensorInfoObservable.sensorState = "Operational"
                let serial = Self.serialNumber(of: sensor)
                self.sensorInfoObservable.sensorSerial = serial ?? "-"
                self.updateManagerState { $0.sensorSerial = serial }

                if let mapping = UserDefaults.standard.calibrationMapping,
                   let calibration = self.calibrationData,
                   mapping.uuid == sensor.uuid && calibration.isValidForFooterWithReverseCRCs ==  mapping.reverseFooterCRC {
                    self.glucoseInfoObservable.checksum = "\(mapping.reverseFooterCRC)"
                }

                if let sensorEndTime {
                    self.sensorInfoObservable.sensorEndTime = self.dateFormatter.string(from: sensorEndTime )

                } else {
                    self.sensorInfoObservable.sensorEndTime = "Unknown or ended"

                }

            }

            if let d = self.latestBackfill {
                self.logger.debug("will set glucoseInfoObservable")
                self.glucoseInfoObservable.glucose = d.quantity
                self.glucoseInfoObservable.date = d.timestamp
                self.glucoseInfoObservable.condition = d.condition
            }

            if let d = self.latestPrediction {
                self.glucoseInfoObservable.prediction = d.quantity
                self.glucoseInfoObservable.predictionDate = d.timestamp

            } else {
                self.glucoseInfoObservable.prediction = nil
                self.glucoseInfoObservable.predictionDate = nil
            }

            self.updateSensorStatus()
        }
    }

    func getStartDateForFilter() -> Date? {
        // We prefer to use local cached glucose value for the date to filter
        // todo: fix this for ble packets
        var startDate = self.latestBackfill?.startDate

        //
        // but that might not be available when loop is restarted for example
        //
        if startDate == nil {
            startDate = delegateStartDate.value
        }

        // add one second to startdate to make this an exclusive (non overlapping) match
        return startDate?.addingTimeInterval(1)
    }

    func glucosesToSamplesFilter(_ array: [LibreGlucose], startDate: Date?, calculateTrends: Bool = true, isBackfill: Bool = false) -> [NewGlucoseSample] {
        let glucoses = array
            .filter { $0.isStateValid }
            .sorted { $0.startDate > $1.startDate }

        let trendCalculation = calculateTrends ? LibreGlucose.calculateRecentTrend(in: glucoses) : nil
        let trend = trendCalculation?.trend
        let trendRate = trendCalculation.map {
            LoopQuantity(unit: .milligramsPerDeciliterPerMinute, doubleValue: $0.rate)
        }

        if !calculateTrends {
            logger.debug("trend arrow calculation disabled for these samples")
        } else if let trendCalculation {
            logger.debug("created trend arrow \(trendCalculation.trend.symbol) at \(trendCalculation.rate) mg/dL/min using recent processed glucose")
        } else {
            logger.debug("not creating trend arrow because no valid 4-6 minute comparison is available")
        }

        return glucoses
            // filterDateRange uses a binary search that requires ascending order;
            // these glucoses are newest-first, so sort before filtering.
            .sorted { $0.startDate < $1.startDate }
            .filterDateRange(startDate, nil)
            .compactMap {
                return NewGlucoseSample(
                    date: $0.startDate,
                    quantity: $0.quantity,
                    condition: $0.condition,
                    trend: trend,
                    trendRate: trendRate,
                    isDisplayOnly: false,
                    wasUserEntered: false,
                    syncIdentifier: $0.syncId,
                    device: self.proxy?.device,
                    isBackfill: isBackfill)
            }
    }

    public var calibrationData: SensorData.CalibrationInfo? {
        KeychainManager.standard.getLibreNativeCalibrationData()
    }
    
    public func getSmallImage() -> UIImage {
        proxy?.activePluginType?.smallImage ?? UIImage(named: "libresensor", in: Bundle.current, compatibleWith: nil)!
    }
}


extension LibreTransmitterManagerV3: DisplayGlucoseUnitObserver {
    public func unitDidChange(to displayGlucoseUnit: LoopUnit) {
    }
}
