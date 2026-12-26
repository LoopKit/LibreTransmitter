//
//  LibreLifecycleAlert.swift
//  LibreTransmitter
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation
import LoopKit

/// The sensor alerts this plugin raises through Loop's alert system, as G7SensorKit's lifecycle alerts
/// and LibreLoop's expiry alerts. Glucose alerts are Loop's. Loop turns a delayed trigger into a local
/// notification, so the timed ones fire whether or not the app runs at that moment.
public enum LibreLifecycleAlert: String, CaseIterable {
    /// 24 hours before the sensor expires
    case sensorExpiringSoon
    /// 2 hours before the sensor expires
    case sensorExpiringImminently
    /// When the sensor expires and its readings stop
    case sensorExpired
    case sensorFailed
    /// Libre 2 direct: connecting to the sensor keeps failing
    case connectionProblem

    static let expiringSoonLeadTime = TimeInterval(hours: 24)
    static let expiringImminentlyLeadTime = TimeInterval(hours: 2)

    /// The alerts timed from the sensor's expiry, scheduled together whenever it changes
    static let sessionTimed: [LibreLifecycleAlert] = [.sensorExpiringSoon, .sensorExpiringImminently, .sensorExpired]

    func identifier(managerIdentifier: String) -> Alert.Identifier {
        Alert.Identifier(managerIdentifier: managerIdentifier, alertIdentifier: rawValue)
    }

    /// A reminder to act on in your own time is `.active`; readings that stop, or are about to, interrupt.
    /// A failed sensor is critical, as in G7SensorKit.
    var interruptionLevel: Alert.InterruptionLevel {
        switch self {
        case .sensorExpiringSoon:
            return .active
        case .sensorExpiringImminently, .sensorExpired, .connectionProblem:
            return .timeSensitive
        case .sensorFailed:
            return .critical
        }
    }

    var title: String {
        switch self {
        case .sensorExpiringSoon:
            return LocalizedString("Sensor Expires in 24 Hours", comment: "Alert title 24 hours before the sensor expires")
        case .sensorExpiringImminently:
            return LocalizedString("Sensor Expires in 2 Hours", comment: "Alert title 2 hours before the sensor expires")
        case .sensorExpired:
            return LocalizedString("Sensor Expired", comment: "Alert title when the sensor has expired")
        case .sensorFailed:
            return LocalizedString("Sensor Failed", comment: "Alert title when the sensor has failed")
        case .connectionProblem:
            return LocalizedString("Sensor Connection Problem", comment: "Alert title when connecting to a Libre 2 sensor keeps failing")
        }
    }

    var body: String {
        switch self {
        case .sensorExpiringSoon:
            return LocalizedString("Your sensor ends in about a day. Have a new sensor ready.", comment: "Alert body 24 hours before the sensor expires")
        case .sensorExpiringImminently:
            return LocalizedString("Your sensor ends in about 2 hours. A new sensor needs up to an hour before readings start, so change it soon to keep the gap short.", comment: "Alert body 2 hours before the sensor expires")
        case .sensorExpired:
            return LocalizedString("Your sensor has ended and no longer sends readings. Replace it to get glucose readings again.", comment: "Alert body when the sensor has expired")
        case .sensorFailed:
            return LocalizedString("Your sensor has stopped working and is not sending readings. Replace it now. Check your glucose with a meter in the meantime.", comment: "Alert body when the sensor has failed")
        case .connectionProblem:
            return LocalizedString("Your phone keeps failing to connect to your sensor. Keep your phone near the sensor, and close other apps that connect to it. If readings do not come back, tap Reconnect Now in the CGM settings.", comment: "Alert body when connecting to a Libre 2 sensor keeps failing")
        }
    }

    func alert(managerIdentifier: String, trigger: Alert.Trigger = .immediate) -> Alert {
        let content = Alert.Content(title: title, body: body,
                                    acknowledgeActionButtonLabel: LocalizedString("OK", comment: "Alert acknowledgment button label"))
        return Alert(identifier: identifier(managerIdentifier: managerIdentifier), foregroundContent: content,
                     backgroundContent: content, trigger: trigger, interruptionLevel: interruptionLevel)
    }
}

/// When the alerts timed from the sensor's expiry fire
enum LibreLifecycleAlertSchedule {
    /// The delay from `now` of each alert still ahead for a sensor expiring at `expiresAt`. One already
    /// past is left out, as in G7SensorKit: a later one, or the HUD and settings, say what matters.
    static func delays(expiresAt: Date, now: Date) -> [LibreLifecycleAlert: TimeInterval] {
        let fireDates: [LibreLifecycleAlert: Date] = [
            .sensorExpiringSoon: expiresAt - LibreLifecycleAlert.expiringSoonLeadTime,
            .sensorExpiringImminently: expiresAt - LibreLifecycleAlert.expiringImminentlyLeadTime,
            .sensorExpired: expiresAt
        ]
        return fireDates.mapValues { $0.timeIntervalSince(now) }.filter { $0.value > 0 }
    }

    /// What the timed alerts were scheduled for: the sensor `sensorId` (its UID in hex) expiring at
    /// `expiresAt`, to the second. Persisted, so a relaunch does not schedule them again.
    static func key(sensorId: String, expiresAt: Date) -> String {
        "\(sensorId)|\(Int(expiresAt.timeIntervalSince1970))"
    }
}
