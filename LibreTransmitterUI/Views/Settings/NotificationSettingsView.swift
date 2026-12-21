//
//  NotificationSettingsView.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 27/05/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LibreTransmitter

/// The notification settings, grouped by the connection they can come from
enum NotificationSettingsSection: Hashable {
    /// Notifications and alerts for every connection
    case general
    case transmitter
    case libre2Direct

    /// The connection in use first, then what applies to every connection, then the other connection's.
    /// While the connection is not known yet, what applies to every connection comes first.
    static func order(for connection: NotificationConnection?) -> [NotificationSettingsSection] {
        switch connection {
        case .transmitter?: return [.transmitter, .general, .libre2Direct]
        case .libre2Direct?: return [.libre2Direct, .general, .transmitter]
        case nil: return [.general, .transmitter, .libre2Direct]
        }
    }

    /// Whether the section is for a connection other than the one in use
    func isUnused(with connection: NotificationConnection?) -> Bool {
        switch (self, connection) {
        case (.transmitter, .libre2Direct?), (.libre2Direct, .transmitter?): return true
        default: return false
        }
    }
}

struct NotificationSettingsView: View {
    private enum Key: String {
        case mmAlertLowBatteryWarning = "com.loopkit.libreLowBatteryWarning"
        case mmAlertInvalidSensorDetected = "com.loopkit.libreInvalidSensorDetected"
        case mmAlertNewSensorDetected = "com.loopkit.libreNewSensorDetected"
        case mmAlertNoSensorDetected = "com.loopkit.libreNoSensorDetected"
    }

    /// The connection in use, nil while it is not known
    var connection: NotificationConnection?

    @AppStorage(Key.mmAlertLowBatteryWarning.rawValue) var mmAlertLowBatteryWarning: Bool = true
    @AppStorage(Key.mmAlertInvalidSensorDetected.rawValue) var mmAlertInvalidSensorDetected: Bool = true
    @AppStorage(Key.mmAlertNewSensorDetected.rawValue) var mmAlertNewSensorDetected: Bool = true
    @AppStorage(Key.mmAlertNoSensorDetected.rawValue) var mmAlertNoSensorDetected: Bool = true
    @AppStorage(Libre2DirectProblem.gen2KeysUnavailable.settingsKey) var gen2KeysUnavailable: Bool = true
    @AppStorage(Libre2DirectProblem.sensorNeedsScan.settingsKey) var sensorNeedsScan: Bool = true

    private var unusedFooter: Text {
        Text(LocalizedString("Not used with your current connection.", comment: "Footer sentence under the notification settings for the connection type that is not in use"))
    }

    private var generalSection: some View {
        Section(header: Text(LocalizedString("All connections", comment: "Header of the notification settings that apply to every connection type")),
                footer: Text(LocalizedString("These are always on. Loop's alerts follow Loop's own notification settings.", comment: "Footer of the notification settings that apply to every connection type"))) {
            LabeledContent(LocalizedString("Sensor expiring, expired or failed", comment: "Row in the notification settings for the sensor lifecycle alerts"),
                           value: LocalizedString("Loop alert", comment: "Value in the notification settings: the alert comes through Loop's alerts"))
            LabeledContent(LocalizedString("Setup and calibration", comment: "Row in the notification settings for the setup and calibration notifications"),
                           value: LocalizedString("Always on", comment: "Value in the notification settings: the notification cannot be turned off"))
        }
    }

    private func transmitterSection(isUnused: Bool) -> some View {
        Section {
            Toggle(LocalizedString("Low battery", comment: "Toggle for the transmitter low battery notification"), isOn: $mmAlertLowBatteryWarning)
            Toggle(LocalizedString("Invalid sensor", comment: "Toggle for the invalid sensor notification"), isOn: $mmAlertInvalidSensorDetected)
            Toggle(LocalizedString("Sensor change", comment: "Toggle for the sensor change notification"), isOn: $mmAlertNewSensorDetected)
            Toggle(LocalizedString("Sensor not found", comment: "Toggle for the sensor not found notification"), isOn: $mmAlertNoSensorDetected)
        } header: {
            Text(LocalizedString("Transmitter (MiaoMiao, Bubble …)", comment: "Header of the notification settings for a transmitter on the sensor"))
        } footer: {
            if isUnused {
                unusedFooter
            }
        }
    }

    private func libre2DirectSection(isUnused: Bool) -> some View {
        Section {
            Toggle(LocalizedString("Sensor keys needed", comment: "Toggle for the notification that the keys to read a Libre 2 Plus sensor could not be downloaded"), isOn: $gen2KeysUnavailable)
            Toggle(LocalizedString("Sensor needs a new scan", comment: "Toggle for the notification that a Libre 2 sensor must be scanned again"), isOn: $sensorNeedsScan)
        } header: {
            Text(LocalizedString("Libre 2 direct", comment: "Header of the notification settings for a Libre 2 sensor connected directly"))
        } footer: {
            let footer = Text(LocalizedString("Sent for problems that stop readings until you act, at most every 6 hours. Loop alerts you when connecting to the sensor keeps failing.", comment: "Footer of the notification settings for a Libre 2 sensor connected directly"))
            if isUnused {
                footer + Text(verbatim: " ") + unusedFooter
            } else {
                footer
            }
        }
    }

    @ViewBuilder
    private func section(_ section: NotificationSettingsSection) -> some View {
        switch section {
        case .general:
            generalSection
        case .transmitter:
            transmitterSection(isUnused: section.isUnused(with: connection))
        case .libre2Direct:
            libre2DirectSection(isUnused: section.isUnused(with: connection))
        }
    }

    var body: some View {
        List {
            ForEach(NotificationSettingsSection.order(for: connection), id: \.self) { section in
                self.section(section)
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationBarTitle(LocalizedString("Notifications", comment: "Title of the notification settings screen"))
    }
}

struct NotificationSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        NotificationSettingsView(connection: .libre2Direct)
    }
}
