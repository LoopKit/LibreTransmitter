//
//  NotificationHelper.swift
//  MiaomiaoClient
//
//  Created by LoopKit Authors on 30/05/2019.
//  Copyright © 2019 LoopKit Authors. All rights reserved.
//

import Foundation
import UserNotifications
import os.log

private var logger = Logger(forType: "NotificationHelper")

/// What the phone's notification settings let this plugin's notifications do, checked in settings as
/// G7SensorKit's notification permissions view does
public struct NotificationPermissionStatus: Equatable {
    public enum Problem: Equatable {
        /// No notification can be seen
        case notificationsOff
        /// Neither Critical Alerts nor Time Sensitive Notifications are on, so a Focus can hold them back
        case timeSensitiveOff
    }

    public var authorized: Bool
    public var alerts: UNNotificationSetting
    public var criticalAlerts: UNNotificationSetting
    public var timeSensitive: UNNotificationSetting

    public init(authorized: Bool, alerts: UNNotificationSetting, criticalAlerts: UNNotificationSetting, timeSensitive: UNNotificationSetting) {
        self.authorized = authorized
        self.alerts = alerts
        self.criticalAlerts = criticalAlerts
        self.timeSensitive = timeSensitive
    }

    public init(_ settings: UNNotificationSettings) {
        self.init(authorized: settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional,
                  alerts: settings.alertSetting, criticalAlerts: settings.criticalAlertSetting,
                  timeSensitive: settings.timeSensitiveSetting)
    }

    /// The problem to show the user, nil when notifications get through. A setting the app does not
    /// support (`.notSupported`) is left out, as the user cannot turn it on.
    public var problem: Problem? {
        if !authorized || alerts == .disabled {
            return .notificationsOff
        }
        if criticalAlerts != .enabled && timeSensitive == .disabled {
            return .timeSensitiveOff
        }
        return nil
    }
}

// MARK: - Notification Utilities
public enum NotificationHelper {

    fileprivate enum Identifiers: String {
        case libre2directFinishedSetup = "com.loopkit.libremiaomiao.libre2direct-notification"
        case noSensorDetected = "com.loopkit.libremiaomiao.nosensordetected-notification"
        case sensorChange = "com.loopkit.libremiaomiao.sensorchange-notification"
        case invalidSensor = "com.loopkit.libremiaomiao.invalidsensor-notification"
        case lowBattery = "com.loopkit.libremiaomiao.lowbattery-notification"
        case noBridgeSelected = "com.loopkit.libremiaomiao.noBridgeSelected-notification"
        case invalidChecksum = "com.loopkit.libremiaomiao.invalidChecksum-notification"
        case calibrationOngoing = "com.loopkit.libremiaomiao.calibration-notification"
        case gen2KeysUnavailable = "com.loopkit.libremiaomiao.gen2keysunavailable-notification"
        case sensorNeedsScan = "com.loopkit.libremiaomiao.sensorneedsscan-notification"
    }
    
    private static func ensureCanSendNotification(_ completion: @escaping () -> Void ) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                logger.debug("\(#function) failed, authorization denied")
                return
            }
            logger.debug("\(#function) sending notification was allowed")

            completion()
        }
    }

    private static func addRequest(identifier: Identifiers, content: UNMutableNotificationContent, deleteOld: Bool = false) {
        let center = UNUserNotificationCenter.current()
        content.interruptionLevel = .timeSensitive
        
        let request = UNNotificationRequest(identifier: identifier.rawValue, content: content, trigger: nil)

        if deleteOld {
            // Required since ios12+ have started to cache/group notifications
            center.removeDeliveredNotifications(withIdentifiers: [identifier.rawValue])
            center.removePendingNotificationRequests(withIdentifiers: [identifier.rawValue])
        }

        center.add(request) { error in
            if let error {
                logger.debug("\(#function) unable to addNotificationRequest: \(error.localizedDescription)")
                return
            }

            logger.debug("\(#function) sending \(identifier.rawValue) notification")
        }
    }
    
}

// MARK: Sensor related notification sendouts
public extension NotificationHelper {
    static func sendLibre2DirectFinishedSetupNotifcation() {
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("Libre 2 Direct Setup Complete", comment: "Notification title when Libre 2 direct setup has finished")
            content.body = LocalizedString("Establishing initial connection can take up to 4 minutes. Keep your phone unlocked and Loop in the foreground while connecting", comment: "Notification body when Libre 2 direct setup has finished")

            addRequest(identifier: .libre2directFinishedSetup, content: content)
        }
    }

    
    static func sendSensorNotDetectedNotificationIfNeeded(noSensor: Bool) {
        guard UserDefaults.standard.mmAlertNoSensorDetected && noSensor else {
            logger.debug("\(#function) Not sending noSensorDetected notification")
            return
        }

        sendSensorNotDetectedNotification()
    }

    private static func sendSensorNotDetectedNotification() {
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("No Sensor Detected", comment: "Notification title when the transmitter finds no sensor")
            content.body = LocalizedString("This might be an intermittent problem, but please check that your transmitter is tightly secured over your sensor", comment: "Notification body when the transmitter finds no sensor")

            addRequest(identifier: .noSensorDetected, content: content)
        }
    }

    static func sendSensorChangeNotificationIfNeeded() {
        guard UserDefaults.standard.mmAlertNewSensorDetected else {
            logger.debug("\(#function) not sending sendSensorChange notification ")
            return
        }
        sendSensorChangeNotification()
    }

    /// Matches the warmup, `GlucoseAlgorithm.warmupInterval`
    static var sensorChangeBody: String {
        LocalizedString("Please wait up to an hour before glucose readings are available.", comment: "Notification body when a new sensor is detected")
    }

    static func sendSensorChangeNotification() {
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("New Sensor Detected", comment: "Notification title when a new sensor is detected")
            content.body = sensorChangeBody

            addRequest(identifier: .sensorChange, content: content)
            // content.sound = UNNotificationSound.

        }
    }

    /// Whether sensor data shows a sensor to notify about as invalid. An expired or failed sensor is left
    /// to the sensor expired and failed alerts, so the user hears about it once.
    static func isInvalidSensorToNotify(isLikelyLibre1FRAM: Bool, state: SensorState) -> Bool {
        guard isLikelyLibre1FRAM else {
            return true
        }
        return ![.starting, .ready, .expired, .shutdown, .failure].contains(state)
    }

    static func sendInvalidSensorNotificationIfNeeded(sensorData: SensorData) {
        guard UserDefaults.standard.mmAlertInvalidSensorDetected,
              isInvalidSensorToNotify(isLikelyLibre1FRAM: sensorData.isLikelyLibre1FRAM, state: sensorData.state) else {
            logger.debug("\(#function) not sending invalidSensorDetected notification")
            return
        }

        sendInvalidSensorNotification(sensorData: sensorData)
    }

    enum CalibrationMessage: String {
        case invalidCalibrationData = "Could not calibrate sensor, invalid calibration data"
        case success = "Success!"

        var localizedDescription: String {
            switch self {
            case .invalidCalibrationData:
                return LocalizedString("Could not calibrate sensor, invalid calibration data", comment: "Notification body when the sensor's calibration data is invalid")
            case .success:
                return LocalizedString("Success!", comment: "Notification body when the sensor's calibration data was extracted")
            }
        }
    }

    static func sendCalibrationNotification(_ calibrationMessage: CalibrationMessage) {
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.sound = .default
            content.title = LocalizedString("Extracting calibration data from sensor", comment: "Notification title for extracting the sensor's calibration data")
            content.body = calibrationMessage.localizedDescription

            addRequest(identifier: .calibrationOngoing,
                       content: content,
                       deleteOld: true)
        }
    }

    static func sendInvalidSensorNotification(sensorData: SensorData) {
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("Invalid Sensor Detected", comment: "Notification title for an invalid sensor")

            if !sensorData.isLikelyLibre1FRAM {
                content.body = LocalizedString("Detected sensor seems not to be a libre 1 sensor!", comment: "Notification body for a sensor that is not a Libre 1")
            } else if !(sensorData.state == .starting || sensorData.state == .ready) {
                content.body = String(format: LocalizedString("Detected sensor is invalid: %@", comment: "Notification body for a sensor in an invalid state (1: sensor state)"), sensorData.state.description)
            }

            content.sound = .default

            addRequest(identifier: .invalidSensor, content: content)
        }
    }
}

// MARK: - Notification sendout
public extension NotificationHelper {
   

    static func sendNoTransmitterSelectedNotification() {
        ensureCanSendNotification {
            logger.debug("\(#function) sending NoTransmitterSelectedNotification")

            let content = UNMutableNotificationContent()
            content.title = LocalizedString("No Libre Transmitter Selected", comment: "Notification title when no transmitter is selected")
            content.body = LocalizedString("Delete the CGM and set it up again", comment: "Notification body when no transmitter is selected")

            addRequest(identifier: .noBridgeSelected, content: content)
        }
    }

    static func sendInvalidChecksumIfDeveloper(_ sensorData: SensorData) {
        guard UserDefaults.standard.dangerModeActivated else {
            return
        }

        if sensorData.hasValidCRCs {
            return
        }

        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("Invalid libre checksum", comment: "Notification title for sensor data with invalid CRCs")
            content.body = LocalizedString("Libre sensor was incorrectly read, CRCs were not valid", comment: "Notification body for sensor data with invalid CRCs")

            addRequest(identifier: .invalidChecksum, content: content)
        }
    }

    private static var lastBatteryWarning: Date?

    static func sendLowBatteryNotificationIfNeeded(device: LibreTransmitterMetadata) {
        guard UserDefaults.standard.mmAlertLowBatteryWarning else {
            logger.debug("\(#function) mmAlertLowBatteryWarning toggle was not enabled, not sending low notification")
            return
        }

        if let battery = device.battery, battery > 20 {
            logger.debug("\(#function) device battery is \(battery), not sending low notification")
            return

        }

        let now = Date()
        // only once per mins minute
        let mins = 60.0 * 120
        if let earlierplus = lastBatteryWarning?.addingTimeInterval(mins) {
            if earlierplus < now {
                sendLowBatteryNotification(batteryPercentage: device.batteryString,
                                           deviceName: device.name)
                lastBatteryWarning = now
            } else {
                logger.debug("\(#function) Device battery is running low, but lastBatteryWarning Notification was sent less than 45 minutes ago, aborting. earlierplus: \(earlierplus), now: \(now)")
            }
        } else {
            sendLowBatteryNotification(batteryPercentage: device.batteryString,
                                       deviceName: device.name)
            lastBatteryWarning = now
        }
    }

    private static func sendLowBatteryNotification(batteryPercentage: String, deviceName: String) {
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("Low Battery", comment: "Notification title for a low transmitter battery")
            content.body = String(format: LocalizedString("Battery is running low (%1$@), consider charging your %2$@ device as soon as possible", comment: "Notification body for a low transmitter battery (1: battery percentage) (2: device name)"), batteryPercentage, deviceName)
            content.sound = .default

            addRequest(identifier: .lowBattery, content: content)
        }
    }

}

/// Which connection a notification can come from, to group its setting
public enum NotificationConnection {
    /// MiaoMiao, Bubble and other transmitters on the sensor
    case transmitter
    case libre2Direct

    /// From `TransmitterInfo.transmitterType`, the connected plugin's short name; nil when none is known yet
    public init?(transmitterType: String) {
        switch transmitterType {
        case Libre2DirectTransmitter.shortTransmitterName:
            self = .libre2Direct
        case MiaoMiaoTransmitter.shortTransmitterName, BubbleTransmitter.shortTransmitterName:
            self = .transmitter
        default:
            return nil
        }
    }
}

/// A Libre 2 direct problem that stops readings until the user acts, and that nothing else tells them about
public enum Libre2DirectProblem: String, CaseIterable {
    /// A Gen 2 sensor cannot be read: its keys are missing and could not be downloaded
    case gen2KeysUnavailable
    /// Readings arrive but cannot be used: the calibration is missing or belongs to another sensor
    case sensorNeedsScan

    static let repeatInterval = TimeInterval(hours: 6)

    /// Its notification setting, on unless turned off
    public var settingsKey: String {
        "com.loopkit.libre.\(rawValue)Notification"
    }

    /// How long it must last before it is notified. A key download is only tried when the keys are
    /// needed, so its first failure counts; a calibration mismatch may be a pairing still being saved.
    var persistence: TimeInterval {
        switch self {
        case .gen2KeysUnavailable: return 0
        case .sensorNeedsScan: return .minutes(10)
        }
    }

    fileprivate var identifier: NotificationHelper.Identifiers {
        switch self {
        case .gen2KeysUnavailable: return .gen2KeysUnavailable
        case .sensorNeedsScan: return .sensorNeedsScan
        }
    }
}

/// When a `Libre2DirectProblem` is notified: once it has lasted its `persistence`, then at most every
/// `repeatInterval`, even when it ends and comes back in between
struct Libre2DirectProblemState: Equatable {
    /// When the current occurrence was first seen, nil while there is none
    var since: Date?
    var lastNotified: Date?

    /// The problem was seen at `now`: returns whether to notify
    mutating func seen(at now: Date, persistence: TimeInterval, repeatInterval: TimeInterval) -> Bool {
        let since = self.since ?? now
        self.since = since
        guard now.timeIntervalSince(since) >= persistence else {
            return false
        }
        if let lastNotified, now.timeIntervalSince(lastNotified) < repeatInterval {
            return false
        }
        lastNotified = now
        return true
    }

    /// The problem is over: returns whether this occurrence was notified, so the notification is removed
    mutating func isOver() -> Bool {
        defer { since = nil }
        guard let since, let lastNotified else {
            return false
        }
        return lastNotified >= since
    }
}

// MARK: - Libre 2 direct problems
public extension NotificationHelper {

    private static let problemLock = NSLock()

    private static func sinceKey(_ problem: Libre2DirectProblem) -> String {
        "com.loopkit.libre.\(problem.rawValue).since"
    }

    private static func lastNotifiedKey(_ problem: Libre2DirectProblem) -> String {
        "com.loopkit.libre.\(problem.rawValue).lastNotified"
    }

    /// Persisted, so a relaunch neither repeats a notification nor restarts the wait before one
    private static func updateState<T>(of problem: Libre2DirectProblem, in defaults: UserDefaults,
                                       _ update: (inout Libre2DirectProblemState) -> T) -> T {
        problemLock.withLock {
            var state = Libre2DirectProblemState(since: defaults.object(forKey: sinceKey(problem)) as? Date,
                                                 lastNotified: defaults.object(forKey: lastNotifiedKey(problem)) as? Date)
            let before = state
            let result = update(&state)
            if state != before {
                defaults.set(state.since, forKey: sinceKey(problem))
                defaults.set(state.lastNotified, forKey: lastNotifiedKey(problem))
            }
            return result
        }
    }

    /// Whether the problem, seen at `now`, should be notified now
    internal static func shouldNotify(_ problem: Libre2DirectProblem, seenAt now: Date, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.optionalBool(forKey: problem.settingsKey) ?? true else {
            return false
        }
        return updateState(of: problem, in: defaults) {
            $0.seen(at: now, persistence: problem.persistence, repeatInterval: Libre2DirectProblem.repeatInterval)
        }
    }

    /// Whether the problem's notification is to be removed, now that it is over
    internal static func shouldRemoveNotification(_ problem: Libre2DirectProblem, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: sinceKey(problem)) != nil else {
            return false
        }
        return updateState(of: problem, in: defaults) { $0.isOver() }
    }

    static func libre2DirectProblemSeen(_ problem: Libre2DirectProblem) {
        guard shouldNotify(problem, seenAt: Date()) else {
            logger.debug("\(#function) not notifying \(problem.rawValue)")
            return
        }
        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            switch problem {
            case .gen2KeysUnavailable:
                content.title = LocalizedString("Sensor Keys Needed", comment: "Notification title when the keys to read a Libre 2 Plus sensor could not be downloaded")
                content.body = LocalizedString("Your phone needs to download keys once to read your sensor, and the download did not work. Connect to Wi-Fi or cellular data. Readings start once the keys are downloaded.", comment: "Notification body when the keys to read a Libre 2 Plus sensor could not be downloaded")
            case .sensorNeedsScan:
                content.title = LocalizedString("Scan Your Sensor Again", comment: "Notification title when a Libre 2 sensor's readings cannot be used until it is scanned again")
                content.body = Features.allowsStartingSensors
                    ? LocalizedString("Your sensor is sending readings, but they cannot be used until you scan it again. In the CGM settings, tap Start or Change Sensor, choose “Start now, connect now” and scan your current sensor.", comment: "Notification body when a Libre 2 sensor's readings cannot be used until it is scanned again")
                    : LocalizedString("Your sensor is sending readings, but they cannot be used until you scan it again. In the CGM settings, tap Change Sensor and scan your current sensor.", comment: "Notification body when a Libre 2 sensor's readings cannot be used until it is scanned again")
            }
            content.sound = .default
            addRequest(identifier: problem.identifier, content: content, deleteOld: true)
        }
    }

    static func libre2DirectProblemIsOver(_ problem: Libre2DirectProblem) {
        guard shouldRemoveNotification(problem) else {
            return
        }
        logger.debug("\(#function) removing the \(problem.rawValue) notification")
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [problem.identifier.rawValue])
    }

    /// One identifier, as only one sensor at a time is started for later
    private static let startedSensorReadyIdentifier = "com.loopkit.libre2.started-sensor-ready"

    /// Schedules a local reminder when a sensor started for later finishes its warm-up.
    static func scheduleStartedSensorReadyReminder(readyDate: Date) {
        let identifier = startedSensorReadyIdentifier
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])

        let delay = readyDate.timeIntervalSinceNow
        guard delay > 0 else {
            return
        }

        ensureCanSendNotification {
            let content = UNMutableNotificationContent()
            content.title = LocalizedString("New Sensor Ready", comment: "Notification title when a sensor started for later has finished warming up")
            content.body = LocalizedString("Your new sensor has finished warming up. Open CGM settings, tap Start or Change Sensor, and scan it.", comment: "Notification body when a sensor started for later has finished warming up")
            content.sound = .default
            content.interruptionLevel = .timeSensitive

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            center.add(request) { error in
                if let error {
                    logger.debug("\(#function) unable to schedule ready reminder: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Removes the warm-up ready reminder for a started sensor (for example when it gets paired).
    static func cancelStartedSensorReadyReminder() {
        let identifier = startedSensorReadyIdentifier
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
