//
//  LibreTransmitterManager+Alerts.swift
//  LibreTransmitter
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation
import LoopKit

// MARK: - Lifecycle alerts
extension LibreTransmitterManagerV3 {

    func issueLifecycleAlert(_ alert: LibreLifecycleAlert, delay: TimeInterval = 0) {
        let loopAlert = alert.alert(managerIdentifier: pluginIdentifier, trigger: delay > 0 ? .delayed(interval: delay) : .immediate)
        logDeviceCommunication(delay > 0
                               ? "Scheduling the \(alert.rawValue) alert in \(Int(delay / 60)) minutes"
                               : "Issuing the \(alert.rawValue) alert", type: .connection)
        delegate.notify { delegate in
            await delegate?.issueAlert(loopAlert)
        }
    }

    /// Returns the task that delivers the retractions, after everything told to the delegate before them
    @discardableResult
    func retractLifecycleAlerts(_ alerts: [LibreLifecycleAlert]) -> Task<Void, Never> {
        let identifiers = alerts.map { $0.identifier(managerIdentifier: pluginIdentifier) }
        return delegate.notify { delegate in
            for identifier in identifiers {
                await delegate?.retractAlert(identifier: identifier)
            }
        }
    }

    /// Schedules the timed alerts for the sensor's expiry, and issues or retracts the sensor failed and
    /// expired alerts. Checked on every status update; nothing is issued twice, see `planLifecycleAlerts`.
    func updateLifecycleAlerts(status: SensorHUDStatus?) {
        let sensorId = UserDefaults.standard.currentSensor
        let hasSensorReport = lastSensorState.value != nil
        var plan = LifecycleAlertPlan()
        updateManagerState { state in
            plan = state.planLifecycleAlerts(status: status, sensorId: sensorId, hasSensorReport: hasSensorReport, now: Date())
        }
        if !plan.retract.isEmpty {
            retractLifecycleAlerts(plan.retract)
        }
        for (alert, delay) in plan.issue.sorted(by: { $0.value < $1.value }) {
            issueLifecycleAlert(alert, delay: delay)
        }
    }

    /// Libre 2 direct: connecting keeps failing, see `Libre2LinkHealth`. Alerted once until the next packet,
    /// and not while the sensor has expired or failed. In warmup there are no readings to miss, so it waits
    /// until a little after it.
    public func libreDeviceConnectionKeepsFailing(failures: Int) {
        let status = sensorHUDStatus
        var isNew = false
        updateManagerState { state in
            isNew = state.shouldIssueConnectionProblemAlert(status: status)
        }
        if isNew {
            var delay: TimeInterval = 0
            if status == .warmup, let activatedAt = managerState.value.activatedAt {
                delay = max(0, activatedAt.addingTimeInterval(GlucoseAlgorithm.warmupInterval + .minutes(10)).timeIntervalSinceNow)
            }
            issueLifecycleAlert(.connectionProblem, delay: delay)
        }
    }

    /// A packet came from the sensor, so the connection works again
    func connectionProblemIsOver() {
        var wasIssued = false
        updateManagerState { state in
            wasIssued = state.connectionProblemAlertIssued
            state.connectionProblemAlertIssued = false
        }
        if wasIssued {
            logDeviceCommunication("The sensor is sending again, retracting the connectionProblem alert", type: .connection)
            retractLifecycleAlerts([.connectionProblem])
        }
    }

    public func acknowledgeAlert(alertIdentifier: Alert.AlertIdentifier) {
        // Nothing to undo: each alert is issued once per sensor, or once per connection problem, and the
        // state already records that
        logDeviceCommunication("The \(alertIdentifier) alert was acknowledged", type: .connection)
    }

    /// Ends the Bluetooth connection and search and retracts every alert, scheduled ones too, before Loop
    /// removes the manager, so none goes on or fires later, and removes the kept communication log. The
    /// current sensor is forgotten, so adding the CGM again records its start again.
    public func delete() async {
        disconnect()
        UserDefaults.standard.currentSensor = nil
        UserDefaults.standard.libre2DirectDevice = nil
        if UserDefaults.standard.startedSensor != nil {
            UserDefaults.standard.startedSensor = nil
            NotificationHelper.cancelStartedSensorReadyReminder()
        }
        await retractLifecycleAlerts(LibreLifecycleAlert.allCases).value
        communicationLog.clear()
        await cgmManagerDelegate?.cgmManagerWantsDeletion(self)
    }
}
