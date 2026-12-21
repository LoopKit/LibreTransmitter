//
//  NotificationSettingsView.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 27/05/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LibreTransmitter

struct NotificationSettingsView: View {
    private enum Key: String {
        case mmAlertLowBatteryWarning = "com.loopkit.libreLowBatteryWarning"
        case mmAlertInvalidSensorDetected = "com.loopkit.libreInvalidSensorDetected"
        case mmAlertNewSensorDetected = "com.loopkit.libreNewSensorDetected"
        case mmAlertNoSensorDetected = "com.loopkit.libreNoSensorDetected"
    }

    @AppStorage(Key.mmAlertLowBatteryWarning.rawValue) var mmAlertLowBatteryWarning: Bool = true
    @AppStorage(Key.mmAlertInvalidSensorDetected.rawValue) var mmAlertInvalidSensorDetected: Bool = true
    @AppStorage(Key.mmAlertNewSensorDetected.rawValue) var mmAlertNewSensorDetected: Bool = true
    @AppStorage(Key.mmAlertNoSensorDetected.rawValue) var mmAlertNoSensorDetected: Bool = true

    var additionalNotificationsSection: some View {
        Section(header: Text(LocalizedString("Additional notification types", comment: "Text describing heading for additional notification types for third party transmitters")),
                footer: Text(LocalizedString("Alerts when your sensor is about to expire, has expired or has failed come through Loop's alerts.", comment: "Footer of the notification settings, about the sensor alerts that come through Loop"))) {
            Toggle(LocalizedString("Low battery", comment: "Toggle for the transmitter low battery notification"), isOn: $mmAlertLowBatteryWarning)
            Toggle(LocalizedString("Invalid sensor", comment: "Toggle for the invalid sensor notification"), isOn: $mmAlertInvalidSensorDetected)
            Toggle(LocalizedString("Sensor change", comment: "Toggle for the sensor change notification"), isOn: $mmAlertNewSensorDetected)
            Toggle(LocalizedString("Sensor not found", comment: "Toggle for the sensor not found notification"), isOn: $mmAlertNoSensorDetected)

        }
    }

    var body: some View {
        List {
            additionalNotificationsSection
        }
        .listStyle(InsetGroupedListStyle())
        .navigationBarTitle(LocalizedString("Notifications", comment: "Title of the notification settings screen"))
    }
}

struct NotificationSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        NotificationSettingsView()
    }
}
