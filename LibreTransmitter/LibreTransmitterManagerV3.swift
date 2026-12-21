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

/// The sensor details Loop persists for the manager (its `rawState`), so the HUD status is known
/// after a relaunch before the first reading. Loop drops them when the CGM manager is deleted.
struct LibreCGMManagerState: RawRepresentable, Equatable {
    typealias RawValue = CGMManager.RawStateValue

    var activatedAt: Date?
    var expiresAt: Date?
    var sensorMaxMinutesWearTime: Int = 0
    /// The newest reading's date, nil until the first reading after pairing
    var latestReadingDate: Date?

    init(activatedAt: Date? = nil, expiresAt: Date? = nil, sensorMaxMinutesWearTime: Int = 0, latestReadingDate: Date? = nil) {
        self.activatedAt = activatedAt
        self.expiresAt = expiresAt
        self.sensorMaxMinutesWearTime = sensorMaxMinutesWearTime
        self.latestReadingDate = latestReadingDate
    }

    init(rawValue: RawValue) {
        activatedAt = rawValue["activatedAt"] as? Date
        expiresAt = rawValue["expiresAt"] as? Date
        sensorMaxMinutesWearTime = rawValue["sensorMaxMinutesWearTime"] as? Int ?? 0
        latestReadingDate = rawValue["latestReadingDate"] as? Date
    }

    var rawValue: RawValue {
        var rawValue: RawValue = ["sensorMaxMinutesWearTime": sensorMaxMinutesWearTime]
        rawValue["activatedAt"] = activatedAt
        rawValue["expiresAt"] = expiresAt
        rawValue["latestReadingDate"] = latestReadingDate
        return rawValue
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

open class LibreTransmitterManagerV3: CGMManager, LibreTransmitterDelegate {
    public var inSignalLoss: Bool {
        sensorHUDStatus == .signalLoss
    }

    private let statusObservers = WeakSynchronizedSet<CGMManagerStatusObserver>()
    /// The HUD status observers were last told about
    private let reportedSensorStatus = Locked<SensorHUDStatus?>(nil)
    /// The CGM manager status observers were last told about
    private let reportedCGMStatus = Locked<CGMManagerStatus?>(nil)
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
    public lazy var logger = Logger(forType: Self.self)

    public let isOnboarded = true   // No distinction between created and onboarded

    public var hasValidSensorSession: Bool {
        cgmManagerStatus.hasValidSensorSession
    }

    public var cgmManagerStatus: CGMManagerStatus {
        cgmManagerStatus(for: sensorHUDStatus)
    }

    public var glucoseDisplay: GlucoseDisplayable?

    public func acknowledgeAlert(alertIdentifier: Alert.AlertIdentifier) {

    }

    public func getSoundBaseURL() -> URL? {
        nil
    }

    public func getSounds() -> [Alert.Sound] {
        []
    }

    public func acknowledgeAlert(alertIdentifier: Alert.AlertIdentifier, completion: @escaping (Error?) -> Void) {
        completion(nil)
    }
    
    func logDeviceCommunication(_ message: String, type: DeviceLogEntryType = .send) {
        self.cgmManagerDelegate?.deviceManager(self, logEventForDeviceIdentifier: UserDefaults.standard.currentSensor, type: type, message: message, completion: nil)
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

    private func getPersistedSensorDataForDebug() -> String {
        guard let data = UserDefaults.standard.queuedSensorData else {
            return "nil"
        }

        let c = self.calibrationData?.description ?? "no calibrationdata"
        return data.array.map {
            "SensorData(uuid: \"0123\".data(using: .ascii)!, bytes: \($0.bytes))!"
        }
        .joined(separator: ",\n")
        + ",\n Calibrationdata: \(c)"
    }
    
    public func verifySensorChange(for sensor: Data, activatedAt: Date) {
        
        let sensorId = sensor.hexEncodedString()
        let currentSensor = UserDefaults.standard.currentSensor
        
        logger.debug("\(#function) for potential new sensor identified by uid: \(sensorId), currentsensor: \(String(describing: currentSensor))")
        
        guard currentSensor == nil || currentSensor != sensorId else {
            logger.debug("\(#function) no sensorchange detected")
            return
        }
        
        logDeviceCommunication("New sensor \(sensorId) discovered, activated at \(activatedAt)", type: .connection)
        
        logger.debug("\(#function) sensorchange detected")
        clearSensorTimes()

        let event = PersistedCgmEvent(
                        date: activatedAt,
                        type: .sensorStart,
                        deviceIdentifier: sensorId,
                        expectedLifetime: .hours(24 * 14 + 12),
                        warmupPeriod: .hours(1)
                        )
        
        delegate.notify { delegate in
            await delegate?.cgmManager(self, hasNew: [event])
        }
        
        
        UserDefaults.standard.currentSensor = sensorId
        
        
        
    }

    public var debugDescription: String {

        return [
            "## LibreTransmitterManager",
            "Testdata: foo",
            "lastConnected: \(String(describing: lastConnected))",
            "Connection state: \(String(describing: self.proxy?.connectionStateString))",
            "Sensor state: \(String(describing: proxy?.sensorData?.state.description))",
            "transmitterbattery: \(String(describing: proxy?.metadata?.batteryString))",
            "SensorData: \(getPersistedSensorDataForDebug())",
            "providesBLEHeartbeat: \(providesBLEHeartbeat)",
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

                self.glucoseDisplay = ConcreteGlucoseDisplayable(isStateValid: newValue.isStateValid, trendType: trend, isLocal: true, trendRate: nil)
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

    public let providesBLEHeartbeat = true
    public let providesOwnGlucoseAlerts = false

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
    }

    var isDeviceSelected: Bool {
        return UserDefaults.standard.preSelectedDevice != nil || UserDefaults.standard.preSelectedUid != nil || SelectionState.shared.selectedUID != nil
    }
    
    public func resetManager() {
        proxy?.activePlugin?.reset()
        disconnect()
        transmitterInfoObservable = TransmitterInfo()
        sensorInfoObservable = SensorInfo()
        glucoseInfoObservable = GlucoseInfo()
        lastSensorState.value = nil
        sensorNotDetected.value = false
        updateManagerState { $0 = LibreCGMManagerState() }
        updateSensorStatus()

    }

    public func disconnect() {
        logger.debug("LibreTransmitterManager disconnect called")

        proxy?.disconnectManually()
        proxy?.delegate = nil
        proxy = nil
        lastConnected = nil
        lastDirectUpdate = nil
        hasDeliveredReading = false
    }
    
    open func establishProxy() {
        logger.debug("LibreTransmitterManager establishProxy called")

        proxy = LibreTransmitterProxyManager()
        proxy?.delegate = self
    }

    deinit {
        logger.debug("LibreTransmitterManager deinit called")
        // cleanup any references to events to this class
        disconnect()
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
        return SensorPairingService()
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

    /// Forgets the previous sensor's dates and wear limit
    func clearSensorTimes() {
        updateManagerState { state in
            state.activatedAt = nil
            state.expiresAt = nil
            state.sensorMaxMinutesWearTime = 0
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
        guard hudChanged || cgmStatusChanged else {
            return
        }
        if hudChanged {
            logger.debug("HUD sensor status changed to \(String(describing: status))")
        }
        statusObservers.forEach { $0.cgmManager(self, didUpdate: cgmStatus) }
        delegate.notify { delegate in
            delegate?.cgmManager(self, didUpdate: cgmStatus)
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
                self.sensorInfoObservable.sensorMinutesSinceStart = minutesLeft
                
                self.sensorInfoObservable.activatedAt = now - TimeInterval(minutes: Double(minutesSinceStart))
                
                // Also at and past the wear limit, so the HUD shows the sensor expired
                self.sensorInfoObservable.expiresAt = now + TimeInterval(minutes: Double(minutesLeft))
                
                self.sensorInfoObservable.sensorMaxMinutesWearTime = maxMinutesWearTime
                self.updateSensorTimes(activatedAt: self.sensorInfoObservable.activatedAt,
                                       expiresAt: self.sensorInfoObservable.expiresAt,
                                       maxWearMinutes: maxMinutesWearTime)

                self.sensorInfoObservable.sensorAge = humanReadableSensorAge
                self.sensorInfoObservable.sensorAgeLeft = humanReadableTimeLeft
                self.sensorInfoObservable.sensorState = "Operational"
                self.sensorInfoObservable.sensorState = "Operational"
                // The serial number starts with the product family, patchInfo[2]'s high nibble
                let family = sensor.patchInfo.count > 2 ? SensorFamily(rawValue: Int(sensor.patchInfo[2] >> 4)) ?? .libre2 : .libre2
                self.sensorInfoObservable.sensorSerial = SensorSerialNumber(withUID: sensor.uuid, sensorFamily: family)?.serialNumber ?? "-"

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
