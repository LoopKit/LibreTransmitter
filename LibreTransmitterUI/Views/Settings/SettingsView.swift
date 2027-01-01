//
//  SettingsOverview.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 12/06/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import Combine
import SwiftUI

import LibreTransmitter
import LoopKit
import LoopKitUI
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference
    @Environment(\.guidanceColors) private var guidanceColors
    @Environment(\.glucoseTintColor) private var glucoseTintColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.loopBluetoothStatus) private var bluetoothStatus

    private static let longDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .long
        df.timeStyle = .long
        df.doesRelativeDateFormatting = true
        return df
    }()

    private let sessionLengthFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        return formatter
    }()

    @ObservedObject private var transmitterInfo: LibreTransmitter.TransmitterInfo
    @ObservedObject private var sensorInfo: LibreTransmitter.SensorInfo

    @ObservedObject private var glucoseMeasurement: LibreTransmitter.GlucoseInfo

    @ObservedObject private var notifyComplete: GenericObservableObject
    @ObservedObject private var notifyDelete: GenericObservableObject
    @ObservedObject private var notifyReset: GenericObservableObject
    @ObservedObject private var notifyReconnect: GenericObservableObject

    @State private var presentableStatus: StatusMessage?
    @State private var notificationStatus: NotificationPermissionStatus?

    @State private var showingDestructQuestion = false
    @State private var showingReconnectQuestion = false
    @State private var startedSensor: StartedSensor? = UserDefaults.standard.startedSensor
    @State private var currentTime = Date()
    @State private var showsStartOrChange = false
    /// Fixed while the screens above settings are open: a change of flow would reset them in the middle of a scan
    @State private var isDirect: Bool
    private let minuteTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    // @State private var showingExporter = false
    // @Environment(\.presentationMode) var presentationMode

    var pairingService: SensorPairingProtocol
    var bluetoothSearcher: BluetoothSearcher
    var sensorHUDStatus: () -> SensorHUDStatus?
    var sensorLifecycleProgress: () -> SensorLifecycleProgress?
    var isDeviceSelected: () -> Bool
    var isLibre2Direct: () -> Bool
    var currentSensorUID: () -> Data?
    var pauseCurrentSensor: () -> Void
    var resumeCurrentSensor: () -> Void
    var finishSensorChange: (SensorPairingInfo) -> Void
    var previousSensor: () -> LibreSensorRecord?
    /// The persisted date of the newest reading, known after a relaunch before the first new one
    var latestReadingDate: () -> Date?
    var communicationLog: DeviceCommunicationLog
    var communicationLogIdentifiers: () -> [String]
    var recentReadings: RecentReadings
    /// Calls back with the phone's notification settings for this app; replaced where there is no app
    var loadNotificationStatus: (@escaping (NotificationPermissionStatus) -> Void) -> Void

    init(
        transmitterInfo: LibreTransmitter.TransmitterInfo,
        sensorInfo: LibreTransmitter.SensorInfo,
        glucoseMeasurement: LibreTransmitter.GlucoseInfo,
        notifyComplete: GenericObservableObject,
        notifyDelete: GenericObservableObject,
        notifyReset: GenericObservableObject,
        notifyReconnect: GenericObservableObject,
        pairingService: SensorPairingProtocol,
        bluetoothSearcher: BluetoothSearcher,
        sensorHUDStatus: @escaping () -> SensorHUDStatus?,
        sensorLifecycleProgress: @escaping () -> SensorLifecycleProgress?,
        isDeviceSelected: @escaping () -> Bool,
        isLibre2Direct: @escaping () -> Bool = { false },
        currentSensorUID: @escaping () -> Data? = { nil },
        pauseCurrentSensor: @escaping () -> Void = {},
        resumeCurrentSensor: @escaping () -> Void = {},
        finishSensorChange: @escaping (SensorPairingInfo) -> Void = { _ in },
        previousSensor: @escaping () -> LibreSensorRecord?,
        latestReadingDate: @escaping () -> Date?,
        communicationLog: DeviceCommunicationLog,
        communicationLogIdentifiers: @escaping () -> [String],
        recentReadings: RecentReadings = RecentReadings(),
        loadNotificationStatus: @escaping (@escaping (NotificationPermissionStatus) -> Void) -> Void = SettingsView.currentNotificationStatus)
    {
        self.transmitterInfo = transmitterInfo
        self.sensorInfo = sensorInfo
        self.glucoseMeasurement = glucoseMeasurement
        self.notifyComplete = notifyComplete
        self.notifyDelete = notifyDelete
        self.notifyReset = notifyReset
        self.notifyReconnect = notifyReconnect
        self.pairingService = pairingService
        self.bluetoothSearcher = bluetoothSearcher
        self.sensorHUDStatus = sensorHUDStatus
        self.sensorLifecycleProgress = sensorLifecycleProgress
        self.isDeviceSelected = isDeviceSelected
        self.isLibre2Direct = isLibre2Direct
        _isDirect = State(initialValue: isLibre2Direct())
        self.currentSensorUID = currentSensorUID
        self.pauseCurrentSensor = pauseCurrentSensor
        self.resumeCurrentSensor = resumeCurrentSensor
        self.finishSensorChange = finishSensorChange
        self.previousSensor = previousSensor
        self.latestReadingDate = latestReadingDate
        self.communicationLog = communicationLog
        self.communicationLogIdentifiers = communicationLogIdentifiers
        self.recentReadings = recentReadings
        self.loadNotificationStatus = loadNotificationStatus
    }

    static func currentNotificationStatus(_ completion: @escaping (NotificationPermissionStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            completion(NotificationPermissionStatus(settings))
        }
    }

    // no navigationview necessary when running inside a uihostingcontroller
    // uihostingcontroller seems to add a navigationview for us, causing problems if we
    // also add one herer
    var body: some View {
        List {
            Section {
                sensorCard
            }
            warningSections
            lastReadingSection
            deviceSection
            settingsSection
            advancedSection
            if !sessionIsOver {
                changeSensorSection
            }
            deleteSection
        }
        .listStyle(.insetGrouped)
        // Outside the list, whose rows come and go with the sensor's state and would close the open screen
        .background(
            NavigationLink(destination: startOrChangeSensorView, isActive: $showsStartOrChange) {
                EmptyView()
            }
            .hidden()
        )
        .onAppear {
            refreshNotificationStatus()
            startedSensor = UserDefaults.standard.startedSensor
            currentTime = Date()
            isDirect = isLibre2Direct()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            refreshNotificationStatus()
            startedSensor = UserDefaults.standard.startedSensor
            currentTime = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            DispatchQueue.main.async {
                startedSensor = UserDefaults.standard.startedSensor
            }
        }
        .onReceive(minuteTimer) { date in
            currentTime = date
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                doneButton
            }
        }
        .confirmationDialog(LocalizedString("Are you sure you want to delete this CGM?", comment: "Title of the confirmation before deleting the CGM"),
                            isPresented: $showingDestructQuestion, titleVisibility: .visible) {
            Button(LocalizedString("Delete CGM", comment: "Button title to delete CGM"), role: .destructive) {
                authenticate(reason: LocalizedString("Confirm to delete this CGM.", comment: "Reason shown by Face ID before deleting the CGM")) { success in
                    if success {
                        DispatchQueue.main.async {
                            notifyDelete.notify()
                        }
                    }
                }
            }
            Button(LocalizedString("Cancel", comment: "Cancel button"), role: .cancel) {}
        } message: {
            Text(LocalizedString("There is no undo. You will be asked to authenticate.", comment: "Message of the confirmation before deleting the CGM"))
        }
    }

    // MARK: Warnings

    /// One style for every warning in settings, as LoopKitUI's warning panel and G7SensorKit's warnings
    private func warningBanner(title: String, message: String, severity: SensorWarningBanner.Severity) -> some View {
        SensorWarningBanner(title: title, message: message, severity: severity)
    }

    @ViewBuilder
    private var warningSections: some View {
        if sessionIsOver {
            Section {
                if sensorHUDStatus() == .failed {
                    warningBanner(title: LocalizedString("Sensor Failed", comment: "Settings warning title when the sensor has failed"),
                                  message: LocalizedString("Your sensor has stopped working. Replace it now to get glucose readings again.", comment: "Settings warning text when the sensor has failed"),
                                  severity: .critical)
                } else {
                    warningBanner(title: LocalizedString("Sensor Expired", comment: "Settings warning title when the sensor has expired"),
                                  message: LocalizedString("Replace your sensor now. You will not get glucose readings until you do.", comment: "Settings warning text when the sensor has expired"),
                                  severity: .critical)
                }
                if let nextRow = changeSectionModel.nextSensorRow {
                    nextSensorInfoRow(nextRow)
                }
                pairNewSensorButton
            }
        }
        if let warning = connectionWarning {
            Section {
                warningBanner(title: warning.title, message: warning.message, severity: .warning)
                if warning.opensAppSettings {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label(LocalizedString("Open Settings", comment: "Button title to open the app's page in the iOS Settings app, where Bluetooth can be allowed"), systemImage: "gear")
                    }
                }
            }
        }
        if let problem = notificationStatus?.problem {
            Section {
                switch problem {
                case .notificationsOff:
                    warningBanner(title: LocalizedString("Notifications Are Off", comment: "Settings warning title when notifications are turned off for the app"),
                                  message: LocalizedString("You will not see alerts about your sensor, such as when it is about to expire. Turn on notifications for this app in Settings.", comment: "Settings warning text when notifications are turned off for the app"),
                                  severity: .warning)
                case .timeSensitiveOff:
                    warningBanner(title: LocalizedString("Time Sensitive Notifications Are Off", comment: "Settings warning title when neither Time Sensitive Notifications nor Critical Alerts are on"),
                                  message: LocalizedString("Alerts about your sensor may be held back while a Focus is on. Turn on Time Sensitive Notifications for this app in Settings.", comment: "Settings warning text when neither Time Sensitive Notifications nor Critical Alerts are on"),
                                  severity: .warning)
                }
                Button {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label(LocalizedString("Open Settings", comment: "Button title to open the app's notification settings in the iOS Settings app"), systemImage: "gear")
                }
            }
        }
    }

    // The way to the pairing flow while the sensor needs replacing, so the row below is hidden then
    private var pairNewSensorButton: some View {
        Button {
            showsStartOrChange = true
        } label: {
            Text(isDirect && Features.allowsStartingSensors
                ? changeSectionModel.rowTitle
                : LocalizedString("Pair New Sensor", comment: "Button title in settings to pair a replacement sensor"))
                .actionButtonStyle(.primary)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16))
        .listRowSeparator(.hidden)
    }

    /// A lost connection or sensor, while the sensor would otherwise give readings
    private var connectionWarning: ConnectionWarning? {
        Self.connectionWarning(isPaired: isDeviceSelected(), sessionIsOver: sessionIsOver, status: sensorHUDStatus(),
                               connectionState: transmitterInfo.connectionState)
    }

    struct ConnectionWarning: Equatable {
        var title: String
        var message: String
        /// Whether the fix is in this app's page in the Settings app
        var opensAppSettings = false
    }

    static func connectionWarning(isPaired: Bool, sessionIsOver: Bool, status: SensorHUDStatus?,
                                  connectionState: String) -> ConnectionWarning? {
        guard isPaired, !sessionIsOver else {
            return nil
        }
        let bluetoothState = BluetoothmanagerState(rawValue: connectionState)
        // Bluetooth first, as G7SensorKit's pairing screen: without it readings stop, so it is behind the signal loss
        if let warning = bluetoothWarning(bluetoothState) {
            return warning
        }
        switch status {
        case .notStarted:
            return ConnectionWarning(title: LocalizedString("Sensor Not Started", comment: "Settings warning title when the sensor has not been started yet"),
                                     message: LocalizedString("This sensor hasn't been started. Start it with the Libre app or reader.", comment: "Settings warning text when the sensor has not been started yet"))
        case .notDetected:
            return ConnectionWarning(title: LocalizedString("Sensor Not Found", comment: "Settings warning title when the transmitter does not find a sensor"),
                                     message: LocalizedString("The transmitter cannot find your sensor. Check that it sits firmly over the sensor.", comment: "Settings warning text when the transmitter does not find a sensor"))
        case .signalLoss:
            return ConnectionWarning(title: LocalizedString("Signal Loss", comment: "Settings warning title when readings have stopped coming"),
                                     message: LocalizedString("No new readings for a few minutes. Keep your phone near your sensor. If readings do not come back, tap Reconnect Now below.", comment: "Settings warning text when readings have stopped coming"))
        default:
            break
        }
        switch bluetoothState {
        case .Disconnected, .UnknownDevice:
            return ConnectionWarning(title: LocalizedString("Not Connected", comment: "Settings warning title when the phone is not connected to the sensor or transmitter"),
                                     message: LocalizedString("Your phone is not connected to the sensor or transmitter. Readings start again once it reconnects.", comment: "Settings warning text when the phone is not connected to the sensor or transmitter"))
        default:
            return nil
        }
    }

    static func bluetoothWarning(_ state: BluetoothmanagerState?) -> ConnectionWarning? {
        switch state {
        case .powerOff:
            return ConnectionWarning(title: LocalizedString("Bluetooth Is Off", comment: "Settings warning title when Bluetooth is turned off"),
                                     message: LocalizedString("Turn on Bluetooth in Control Center or Settings to get glucose readings.", comment: "Settings warning text when Bluetooth is turned off"))
        case .unauthorized:
            return ConnectionWarning(title: LocalizedString("Bluetooth Not Allowed", comment: "Settings warning title when the app is not allowed to use Bluetooth"),
                                     message: LocalizedString("This app is not allowed to use Bluetooth, so it cannot get glucose readings. Allow Bluetooth for this app in Settings.", comment: "Settings warning text when the app is not allowed to use Bluetooth"),
                                     opensAppSettings: true)
        default:
            return nil
        }
    }

    /// The Bluetooth warning for the pairing screen, from Loop's Bluetooth state
    static func setupBluetoothWarning(state: BluetoothState, authorization: BluetoothAuthorization) -> ConnectionWarning? {
        if authorization == .denied || authorization == .restricted || state == .unauthorized {
            return bluetoothWarning(.unauthorized)
        }
        return state == .poweredOff ? bluetoothWarning(.powerOff) : nil
    }

    // MARK: Latest reading

    private var lastReadingSection: some View {
        Section(header: Text(LocalizedString("Latest Reading", comment: "Header of the latest reading section in settings"))) {
            if let glucose = glucoseMeasurement.glucose {
                LabeledContent(LocalizedString("Glucose", comment: "Title describing glucose value"),
                               value: LastReadingText.glucose(glucose, condition: glucoseMeasurement.condition, trend: glucoseMeasurement.trend,
                                                              unit: displayGlucosePreference.unit))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LocalizedString("Glucose", comment: "Title describing glucose value"))
                    .accessibilityValue(LastReadingText.spokenGlucose(glucose, condition: glucoseMeasurement.condition, trend: glucoseMeasurement.trend,
                                                                      unit: displayGlucosePreference.unit))
                if let trendRate = glucoseMeasurement.trendRate {
                    LabeledContent(LocalizedString("Rate of Change", comment: "Row label for how fast glucose is rising or falling at the last reading"),
                                   value: LastReadingText.rate(trendRate, unit: displayGlucosePreference.unit))
                }
                if let date = glucoseMeasurement.date {
                    LabeledContent(LocalizedString("Date", comment: "Title describing glucose date"), value: Self.longDateFormatter.string(from: date))
                    readingAgeRow(since: date)
                }
            } else {
                let earlierReading = latestReadingDate()
                Text(LastReadingText.placeholder(sessionIsOver: sessionIsOver, hasEarlierReading: earlierReading != nil))
                    .foregroundStyle(.secondary)
                if !sessionIsOver, let earlierReading {
                    readingAgeRow(since: earlierReading)
                }
            }
            // Pushed screens don't reliably inherit environment objects from this UIKit-hosted view.
            NavigationLink(destination: RecentReadingsView(recentReadings: recentReadings).environmentObject(displayGlucosePreference)) {
                Label(LocalizedString("Recent Readings", comment: "Settings row that opens the list of readings given to Loop in the last hours"), systemImage: "list.bullet")
            }
        }
    }

    private static let readingAgeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    // Redrawn on each whole minute since the reading, as G7SensorKit's reading age
    private func readingAgeRow(since date: Date) -> some View {
        TimelineView(.periodic(from: date, by: 60)) { context in
            let age = max(0, context.date.timeIntervalSince(date))
            let minutes = Int(age / 60)
            LabeledContent(LocalizedString("Updated", comment: "Row label for how long ago the last reading came")) {
                Text(minutes == 0
                     ? LocalizedString("Just now", comment: "How long ago the last reading came, when less than a minute ago")
                     : Self.readingAgeFormatter.localizedString(fromTimeInterval: -TimeInterval(minutes * 60)))
                    .foregroundStyle(readingAgeColor(ReadingAgeLevel(age: age)))
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func readingAgeColor(_ level: ReadingAgeLevel) -> Color {
        switch level {
        case .normal:
            return .secondary
        case .warning:
            return guidanceColors.warning
        case .critical:
            return guidanceColors.critical
        }
    }

    private func refreshNotificationStatus() {
        loadNotificationStatus { status in
            DispatchQueue.main.async {
                notificationStatus = status
            }
        }
    }

    // MARK: Device

    @ViewBuilder
    private var deviceSection: some View {
        let deviceDetails = NavigationLink(destination: deviceInfoSection) {
            Label(LocalizedString("Device Details", comment: "Title of the device details screen in settings"), systemImage: "sensor.tag.radiowaves.forward")
        }
        if isDeviceSelected() {
            Section(header: Text(LocalizedString("Device", comment: "Header of the device section in settings")),
                    footer: Text(LocalizedString("Reconnect Now stops the Bluetooth connection and starts it again. Settings close while it reconnects. Try this if readings have stopped.", comment: "Footer under the Reconnect Now button in settings"))) {
                deviceDetails
                Button {
                    showingReconnectQuestion = true
                } label: {
                    Label(LocalizedString("Reconnect Now", comment: "Button title in settings to restart the Bluetooth connection to the sensor or transmitter"), systemImage: "arrow.triangle.2.circlepath")
                }
                .confirmationDialog(LocalizedString("Reconnect now?", comment: "Title of the confirmation before restarting the Bluetooth connection"),
                                    isPresented: $showingReconnectQuestion, titleVisibility: .visible) {
                    Button(LocalizedString("Reconnect Now", comment: "Button title in settings to restart the Bluetooth connection to the sensor or transmitter")) {
                        notifyReconnect.notify()
                    }
                    Button(LocalizedString("Cancel", comment: "Cancel button"), role: .cancel) {}
                } message: {
                    Text(LocalizedString("Readings pause until the connection is back, usually within a few minutes.", comment: "Message of the confirmation before restarting the Bluetooth connection"))
                }
            }
        } else {
            Section(header: Text(LocalizedString("Device", comment: "Header of the device section in settings"))) {
                deviceDetails
            }
        }
    }

    var deviceInfoSection: some View {
        List {
            Section(header: Text(LocalizedString("Device Info", comment: "Text describing header for device info section"))) {
                if !transmitterInfo.battery.isEmpty {
                    LabeledContent(LocalizedString("Battery", comment: "Row label for the transmitter battery level"), value: transmitterInfo.battery)
                }

                // The firmware version is not always extractable for all devices
                // and the libre2 direct version does not support it at all
                if !transmitterInfo.hardware.isEmpty {
                    LabeledContent(LocalizedString("Hardware", comment: "Row label for the transmitter hardware version"), value: transmitterInfo.hardware)
                }
                if !transmitterInfo.firmware.isEmpty {
                    LabeledContent(LocalizedString("Firmware", comment: "Row label for the transmitter firmware version"), value: transmitterInfo.firmware)
                }

                LabeledContent(LocalizedString("Connection State", comment: "Row label for the Bluetooth connection state")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connectionColor)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(transmitterInfo.connectionState.isEmpty ? "—" : transmitterInfo.connectionState)
                    }
                }
                .accessibilityElement(children: .combine)
                LabeledContent(LocalizedString("Transmitter Type", comment: "Row label for the transmitter type"), value: transmitterInfo.transmitterType)

                // The mac address of a given device is normally not available on ios
                // Only the bluetooth identifier, which is a normalized derivative of the mac address is available
                // However, some transmitters, such as the bubble, provide their own mac address as part of its advertisement info
                // which we extract and put herer
                if !transmitterInfo.transmitterMacAddress.isEmpty {
                    LabeledContent(LocalizedString("MAC address", comment: "Row label for the transmitter MAC address"), value: transmitterInfo.transmitterMacAddress)
                }

                LabeledContent(LocalizedString("Sensor Type", comment: "Row label for the sensor type"), value: transmitterInfo.sensorType)

                if !transmitterInfo.sensorRegion.isEmpty {
                    LabeledContent(LocalizedString("Sensor Region", comment: "Row label for the sensor region"), value: transmitterInfo.sensorRegion)
                }

                LabeledContent(LocalizedString("Sensor Start", comment: "Row label for when the sensor started"), value: sensorInfo.activatedAtString)
                if let activatedAt = sensorInfo.activatedAt {
                    LabeledContent(LocalizedString("Worn For", comment: "Row label for how long the current sensor has been worn so far"),
                                   value: sessionLengthFormatter.string(from: Date().timeIntervalSince(activatedAt)) ?? "")
                }
                LabeledContent(LocalizedString("Sensor End", comment: "Row label for when the sensor ends"), value: sensorInfo.expiresAtString)
            }
        }
        .listStyle(.insetGrouped)
        .textSelection(.enabled)
        .navigationTitle(LocalizedString("Device Details", comment: "Title of the device details screen in settings"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var connectionColor: Color {
        switch BluetoothmanagerState(rawValue: transmitterInfo.connectionState) {
        case .Connected, .Notifying:
            return Color(.systemGreen)
        case .Connecting, .Scanning, .DelayedReconnect:
            return guidanceColors.warning
        case .Disconnected, .DisconnectingDueToButtonPress, .powerOff, .unauthorized, .UnknownDevice:
            return guidanceColors.critical
        case .Unassigned, nil:
            return Color(.systemGray3)
        }
    }

    // MARK: Settings

    private var settingsSection: some View {
        Section(header: Text(LocalizedString("Settings", comment: "Header of the settings section in settings"))) {
            NavigationLink(destination: GlucoseSettingsView().navigationBarTitleDisplayMode(.inline)) {
                Label(LocalizedString("Glucose Settings", comment: "Title of the glucose settings screen"), systemImage: "slider.horizontal.3")
            }
            NavigationLink(destination: NotificationSettingsView(connection: NotificationConnection(transmitterType: transmitterInfo.transmitterType))
                .navigationBarTitleDisplayMode(.inline)) {
                Label(LocalizedString("Notifications", comment: "Title of the notification settings screen"), systemImage: "bell.badge")
            }
            NavigationLink(destination: CalibrationEditView().navigationBarTitleDisplayMode(.inline)) {
                Label(Features.allowsEditingFactoryCalibrationData
                      ? LocalizedString("Edit Calibrations", comment: "Settings row that opens the calibration editor")
                      : LocalizedString("Factory Calibration", comment: "Settings row that shows the factory calibration"),
                      systemImage: "tuningfork")
            }
            NavigationLink(destination: CommunicationLogView(log: communicationLog, identifiers: communicationLogIdentifiers)) {
                Label(LocalizedString("Communication Log", comment: "Title of the communication log screen"), systemImage: "list.bullet.rectangle")
            }
            if let previous = previousSensor() {
                NavigationLink(destination: previousSensorView(previous)) {
                    LabeledContent {
                        Text(previousSensorEndLabel(previous.endReason))
                    } label: {
                        Label(LocalizedString("Previous Sensor", comment: "Settings row linking to the previous sensor's details"), systemImage: "clock.arrow.circlepath")
                    }
                }
            }
        }
    }

    private static let previousSensorDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    // As G7SensorKit's previous sensor page
    private func previousSensorView(_ record: LibreSensorRecord) -> some View {
        List {
            if let serial = record.serial {
                Section(header: Text(LocalizedString("Sensor", comment: "Header of the previous sensor's serial number"))) {
                    LabeledContent(LocalizedString("Sensor Serial", comment: "Text describing Sensor serial label in settingsview")) {
                        HStack(spacing: 8) {
                            Text(serial)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = serial
                                UIAccessibility.post(notification: .announcement,
                                                     argument: LocalizedString("Serial number copied", comment: "Announced when the sensor serial number has been copied"))
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(LocalizedString("Copy Serial Number", comment: "Accessibility label of the button that copies the previous sensor's serial number"))
                        }
                    }
                }
            }
            Section(header: Text(LocalizedString("Session", comment: "Header of the previous sensor's start, end and time worn"))) {
                if let activatedAt = record.activatedAt {
                    LabeledContent(LocalizedString("Sensor Start", comment: "Row label for when the sensor started"), value: Self.previousSensorDateFormatter.string(from: activatedAt))
                }
                LabeledContent(previousSensorEndLabel(record.endReason), value: Self.previousSensorDateFormatter.string(from: record.endedAt))
                if let activatedAt = record.activatedAt {
                    LabeledContent(LocalizedString("Worn For", comment: "Row label for how long the current sensor has been worn so far"),
                                   value: sessionLengthFormatter.string(from: record.endedAt.timeIntervalSince(activatedAt)) ?? "")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(LocalizedString("Previous Sensor", comment: "Settings row linking to the previous sensor's details"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func previousSensorEndLabel(_ reason: LibreSensorRecord.EndReason) -> String {
        switch reason {
        case .expired:
            return LocalizedString("Expired", comment: "How the previous sensor ended: it reached the end of its life")
        case .failed:
            return LocalizedString("Failed", comment: "How the previous sensor ended: it reported a failure")
        case .replaced:
            return LocalizedString("Replaced", comment: "How the previous sensor ended: a new sensor was paired while it still ran")
        }
    }

    // MARK: Advanced

    // Developer-facing details, shown only once there is something to show
    @ViewBuilder
    private var advancedSection: some View {
        let checksum = glucoseMeasurement.checksum
        let prediction = glucoseMeasurement.prediction.flatMap { prediction in glucoseMeasurement.predictionDate.map { (prediction, $0) } }
        if !checksum.isEmpty || prediction != nil {
            Section(header: Text(LocalizedString("Advanced", comment: "Header of the advanced section in settings")),
                    footer: Text(LocalizedString("For troubleshooting. The projected glucose is shown only here; Loop does not use it.", comment: "Footer of the advanced section in settings"))) {
                if let (glucose, date) = prediction {
                    LabeledContent(LocalizedString("Projected Glucose", comment: "Row label for the projected current glucose in settings"),
                                   value: displayGlucosePreference.format(glucose))
                    LabeledContent(LocalizedString("Projected For", comment: "Row label for the time of the projected glucose in settings"),
                                   value: Self.longDateFormatter.string(from: date))
                }
                if !checksum.isEmpty {
                    LabeledContent(LocalizedString("Sensor Footer Checksum", comment: "Row label for the checksum of the sensor data footer"), value: checksum)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: Actions

    private var doneButton: some View {
        Button(LocalizedString("Done", comment: "Button title to close settings"), action: {
            notifyComplete.notify()
        })
    }

    private var connectAdvice: SensorConnectAdvice {
        SensorConnectAdvice(isPaired: isDeviceSelected(), sessionIsOver: sessionIsOver,
                            status: sensorHUDStatus(), latestReading: latestReadingDate(), now: Date())
    }

    /// Libre 2 direct: start a sensor, change to another one, or connect the one that was already started
    @ViewBuilder
    private var startOrChangeSensorView: some View {
        if isDirect {
            SensorChangeView(
                advice: changeSectionModel.offersStart ? connectAdvice : nil,
                otherAdvice: Features.allowsStartingSensors ? connectAdvice : nil,
                hasCurrentSensor: isDeviceSelected(),
                sessionIsOver: sessionIsOver,
                pairingService: pairingService,
                currentSensorUID: currentSensorUID,
                pauseCurrentSensor: pauseCurrentSensor,
                resumeCurrentSensor: resumeCurrentSensor,
                finishChange: finishSensorChange
            )
            .environment(\.guidanceColors, guidanceColors)
            .environment(\.loopBluetoothStatus, bluetoothStatus)
        } else {
            AuthView(completeNotifier: notifyComplete, notifyReset: notifyReset, notifyReconnect: notifyReconnect, pairingService: pairingService, bluetoothSearcher: bluetoothSearcher, onDirectPaired: finishSensorChange)
        }
    }

    private func nextSensorInfoRow(_ row: SettingsChangeSectionModel.NextSensorRow) -> some View {
        let icon: String
        let color: Color
        switch row {
        case .warmingUp:
            icon = "clock"
            color = .secondary
        case .ready:
            icon = "checkmark.circle"
            color = Color(.systemGreen)
        case .uncertain:
            icon = "exclamationmark.triangle"
            color = guidanceColors.warning
        }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(row.text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var changeSectionModel: SettingsChangeSectionModel {
        SettingsChangeSectionModel.make(
            isLibre2Direct: isDirect,
            allowsStartingSensors: Features.allowsStartingSensors,
            startedSensor: startedSensor,
            currentSensorUID: currentSensorUID(),
            now: currentTime
        )
    }

    private var changeSensorSection: some View {
        let model = changeSectionModel
        return Section(footer: Text(model.footer)) {
            if let nextRow = model.nextSensorRow {
                nextSensorInfoRow(nextRow)
            }
            Button {
                showsStartOrChange = true
            } label: {
                HStack {
                    Label(model.rowTitle, systemImage: "arrow.triangle.swap")
                    Spacer()
                    // As the disclosure indicator of the rows above
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .tint(.primary)
        }
    }

    private var deleteSection: some View {
        Section(footer: Text(LocalizedString("Removes this CGM from Loop. Loop gets no glucose readings until you add a CGM again.", comment: "Footer under the Delete CGM button in settings"))) {
            Button(role: .destructive) {
                showingDestructQuestion = true
            } label: {
                Label(LocalizedString("Delete CGM", comment: "Button title to delete CGM"), systemImage: "trash")
            }
        }
    }

    private var daysRemaining: Int? {
        if let remaining = sensorInfo.expiresAt?.timeIntervalSinceNow, remaining > .days(1) {
            return Int(remaining.days)
        }
        return nil
    }

    private var hoursRemaining: Int? {
        if let remaining = sensorInfo.expiresAt?.timeIntervalSinceNow, remaining > .hours(1) {
            return Int(remaining.hours.truncatingRemainder(dividingBy: 24))
        }
        return nil
    }

    private var minutesRemaining: Int? {
        if let remaining = sensorInfo.expiresAt?.timeIntervalSinceNow, remaining < .hours(2) {
            return Int(remaining.minutes.truncatingRemainder(dividingBy: 60))
        }
        return nil
    }

    var sensorIsExpired : Bool {
        if let expiresAt = sensorInfo.expiresAt {
            return expiresAt.timeIntervalSinceNow < 0
        }
        return false
    }

    var showProgress : Bool {
        if let expiresAt = sensorInfo.expiresAt {
            return expiresAt.timeIntervalSinceNow > 0
        }
        return false
    }

    /// Where the sensor is in its life, for the sensor card
    private struct Lifecycle {
        var label: String
        /// Secondary when nil
        var labelColor: Color?
        /// Big numbers with their units, empty when there is no time left to show
        var remaining: [(value: Int, unit: String)] = []
        var spokenRemaining: String?
        var progress: Double
        var barColor: Color
    }

    private func timeUnit(_ value: Int, singular: String, plural: String) -> (value: Int, unit: String) {
        (value, value == 1 ? singular : plural)
    }

    private var lifecycle: Lifecycle {
        if let warmup = sensorLifecycleProgress(), warmup.phase == .warmup {
            var lifecycle = Lifecycle(
                label: warmup.timeRemaining > 0
                    ? LocalizedString("Warmup completes in", comment: "Settings label during sensor warmup, followed by the remaining time")
                    : LocalizedString("Finishing warmup", comment: "Settings label when the sensor's warmup takes longer than the usual hour"),
                progress: warmup.percentComplete,
                barColor: glucoseTintColor)
            if warmup.timeRemaining > 0 {
                let minutes = Int((warmup.timeRemaining / 60).rounded(.up))
                lifecycle.remaining = [timeUnit(minutes, singular: LocalizedString("minute", comment: "Unit for singular minute in sensor life remaining"),
                                                plural: LocalizedString("minutes", comment: "Unit for plural minutes in sensor life remaining"))]
                lifecycle.spokenRemaining = sessionLengthFormatter.string(from: TimeInterval(minutes * 60))
            }
            return lifecycle
        }
        if sessionIsOver {
            return Lifecycle(
                label: sensorHUDStatus() == .failed
                    ? LocalizedString("Sensor failed", comment: "Sensor card label after the sensor reported a failure")
                    : LocalizedString("Sensor expired", comment: "Sensor card label once the sensor has expired"),
                labelColor: guidanceColors.critical,
                progress: 1,
                barColor: Color(.systemGray3))
        }
        if sensorHUDStatus() == .notStarted {
            return Lifecycle(
                label: LocalizedString("Sensor not started", comment: "Sensor card label when the sensor has not been started yet"),
                labelColor: guidanceColors.warning,
                progress: 0,
                barColor: Color(.systemGray3))
        }
        // The time left is no use while no readings come
        if sensorHUDStatus() == .notDetected {
            return Lifecycle(
                label: LocalizedString("Sensor not found", comment: "Sensor card label when the transmitter does not find the sensor"),
                labelColor: guidanceColors.warning,
                progress: showProgress ? sensorInfo.calculateProgress() : 0,
                barColor: Color(.systemGray3))
        }
        if showProgress, let expiresAt = sensorInfo.expiresAt {
            var remaining: [(value: Int, unit: String)] = []
            if let days = daysRemaining {
                remaining.append(timeUnit(days, singular: LocalizedString("day", comment: "Unit for singular day in sensor liferemaining"),
                                          plural: LocalizedString("days", comment: "Unit for plural days in sensor life remaining")))
            }
            if let hours = hoursRemaining {
                remaining.append(timeUnit(hours, singular: LocalizedString("hour", comment: "Unit for singular hour in sensor life remaining"),
                                          plural: LocalizedString("hours", comment: "Unit for plural hours in sensor life remaining")))
            }
            if let minutes = minutesRemaining {
                remaining.append(timeUnit(minutes, singular: LocalizedString("minute", comment: "Unit for singular minute in sensor life remaining"),
                                          plural: LocalizedString("minutes", comment: "Unit for plural minutes in sensor life remaining")))
            }
            return Lifecycle(
                label: LocalizedString("Sensor expires in", comment: "Sensor card label while the sensor runs, followed by the time left"),
                remaining: remaining,
                spokenRemaining: sessionLengthFormatter.string(from: expiresAt.timeIntervalSinceNow),
                progress: sensorInfo.calculateProgress(),
                barColor: progressColor)
        }
        return Lifecycle(
            label: isDeviceSelected()
                ? LocalizedString("Waiting for sensor data", comment: "Sensor card label before the sensor's start and end are known")
                : LocalizedString("No sensor paired", comment: "Sensor card label when no sensor or transmitter is paired"),
            progress: 0,
            barColor: glucoseTintColor)
    }

    @ScaledMetric(relativeTo: .title) private var remainingTimeSize: CGFloat = 28

    /// Side by side, or stacked at accessibility text sizes, where side by side squeezes both into narrow columns
    private func cardRowLayout(alignment: VerticalAlignment, spacing: CGFloat, stackedSpacing: CGFloat) -> AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: stackedSpacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
    }

    private func lifecycleView(_ lifecycle: Lifecycle) -> some View {
        let rowLayout = cardRowLayout(alignment: .firstTextBaseline, spacing: 8, stackedSpacing: 4)
        return VStack(alignment: .leading, spacing: 10) {
            rowLayout {
                Text(lifecycle.label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(lifecycle.labelColor ?? .secondary)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    ForEach(Array(lifecycle.remaining.enumerated()), id: \.offset) { index, component in
                        Text(String(component.value))
                            .font(.system(size: remainingTimeSize, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .padding(.leading, index == 0 ? 0 : 6)
                        Text(component.unit)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(lifecycle.spokenRemaining ?? "")
            }
            .accessibilityElement(children: .combine)
            LibreLifecycleBar(progress: lifecycle.progress, color: lifecycle.barColor)
                .accessibilityHidden(true)
        }
    }

    // The same limits as the HUD's lifecycle progress and expiring soon badge
    private var progressColor: Color {
        guard let remaining = sensorInfo.expiresAt?.timeIntervalSinceNow else {
            return glucoseTintColor
        }
        if remaining < .hours(2) {
            return guidanceColors.critical
        }
        if remaining < .hours(24) {
            return guidanceColors.warning
        }
        return glucoseTintColor
    }

    private var sensorImage: some View {
        Image(uiImage: UIImage(named: "libresensor200", in: Bundle.current, compatibleWith: nil)!)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(height: 120)
            .frame(maxWidth: .infinity)
            .saturation(sessionIsOver ? 0 : 1)
            .opacity(sessionIsOver ? 0.4 : 1)
            .accessibilityHidden(true)
    }

    private var sensorState: some View {
        let state = SensorStateText.state(status: sensorHUDStatus(),
                                          hasSensorData: !sensorInfo.sensorState.isEmpty || sensorInfo.activatedAt != nil)
        return VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedString("Sensor State", comment: "Text describing Sensor state label in settingsview"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(state.text)
                .foregroundStyle(stateColor(state.severity))
        }
        .accessibilityElement(children: .combine)
    }

    private func stateColor(_ severity: SensorStateText.Severity) -> Color {
        switch severity {
        case .normal:
            return .primary
        case .warning:
            return guidanceColors.warning
        case .critical:
            return guidanceColors.critical
        }
    }

    @State private var serialCopied = false

    // Tap to copy, for a replacement claim say
    private var sensorSerial: some View {
        let serial = sensorInfo.sensorSerial
        return Button {
            UIPasteboard.general.string = serial
            serialCopied = true
            UIAccessibility.post(notification: .announcement,
                                 argument: LocalizedString("Serial number copied", comment: "Announced when the sensor serial number has been copied"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                serialCopied = false
            }
        } label: {
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(LocalizedString("Sensor Serial", comment: "Text describing Sensor serial label in settingsview"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(serial.isEmpty ? "–" : serial)
                        .foregroundStyle(.primary)
                    if !serial.isEmpty {
                        Image(systemName: serialCopied ? "checkmark.circle.fill" : "doc.on.doc")
                            .font(.footnote)
                            .foregroundStyle(serialCopied ? Color(.systemGreen) : Color.accentColor)
                    }
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(serial.isEmpty)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LocalizedString("Sensor Serial", comment: "Text describing Sensor serial label in settingsview"))
        .accessibilityValue(serial)
        .accessibilityHint(serial.isEmpty ? "" : LocalizedString("Copies the serial number", comment: "Accessibility hint of the sensor serial number in settings"))
        .accessibilityAddTraits(.isButton)
    }

    private var sensorCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            sensorImage
            // Redrawn every minute, as the time left changes without a new reading
            TimelineView(.everyMinute) { _ in
                lifecycleView(lifecycle)
            }
            Divider()
            let rowLayout = cardRowLayout(alignment: .top, spacing: 16, stackedSpacing: 12)
            rowLayout {
                sensorState
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                }
                sensorSerial
            }
        }
        .padding(.vertical, 8)
    }

    /// Whether the sensor needs replacing: expired or failed
    private var sessionIsOver: Bool {
        needsNewSensor || sensorIsExpired
    }

    private var needsNewSensor: Bool {
        let status = sensorHUDStatus()
        return status == .expired || status == .failed
    }

}

/// Which rows and footer the settings change-sensor section displays.
struct SettingsChangeSectionModel: Equatable {
    enum NextSensorRow: Equatable {
        case warmingUp(String)
        case ready(String)
        case uncertain(String)

        var text: String {
            switch self {
            case .warmingUp(let text), .ready(let text), .uncertain(let text):
                return text
            }
        }
    }

    let nextSensorRow: NextSensorRow?
    /// Whether the user can choose to start a sensor and connect it later
    let offersStart: Bool
    let rowTitle: String
    let footer: String

    static func make(
        isLibre2Direct: Bool,
        allowsStartingSensors: Bool,
        startedSensor: StartedSensor?,
        currentSensorUID: Data?,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> SettingsChangeSectionModel {
        guard isLibre2Direct else {
            return SettingsChangeSectionModel(
                nextSensorRow: nil,
                offersStart: false,
                rowTitle: LocalizedString("Change Sensor", comment: "Settings row that opens the flow to pair a new sensor or transmitter"),
                footer: LocalizedString("Pair a new sensor or another transmitter. You confirm before the current one is disconnected.", comment: "Footer under the Change Sensor row in settings")
            )
        }

        guard allowsStartingSensors else {
            return SettingsChangeSectionModel(
                nextSensorRow: nil,
                offersStart: false,
                rowTitle: LocalizedString("Change Sensor", comment: "Settings row that opens the flow to pair a new sensor or transmitter"),
                footer: LocalizedString("Change Sensor disconnects the current one, after you confirm.", comment: "Footer under the Change Sensor row in settings when Start New Sensor is hidden")
            )
        }

        let nextSensor: StartedSensor?
        if let startedSensor,
           startedSensor.uid != currentSensorUID,
           !startedSensor.isOver(now: now) {
            nextSensor = startedSensor
        } else {
            nextSensor = nil
        }

        let nextRow: NextSensorRow?
        let offersStart: Bool
        if let nextSensor {
            switch nextSensor.status {
            case .startSent:
                nextRow = .uncertain(LocalizedString("Next sensor: could not confirm that it started. Scan it again.", comment: "Settings info row when starting a next sensor lost contact before confirmation"))
                offersStart = true
            case .started:
                if nextSensor.isReady(now: now) {
                    nextRow = .ready(LocalizedString("Next sensor: ready", comment: "Settings info row when a started next sensor has finished warming up"))
                } else {
                    let readyTime = SensorTimeFormatting.shortTime(nextSensor.readyDate, locale: locale, timeZone: timeZone)
                    nextRow = .warmingUp(String(
                        format: LocalizedString("Next sensor: ready at %@", comment: "Settings info row when a started next sensor is warming up (1: ready time)"),
                        readyTime
                    ))
                }
                offersStart = false
            }
        } else {
            nextRow = nil
            offersStart = true
        }

        return SettingsChangeSectionModel(
            nextSensorRow: nextRow,
            offersStart: offersStart,
            rowTitle: LocalizedString("Start or Change Sensor", comment: "Settings row that opens the screen to start a new sensor or change to another one"),
            footer: LocalizedString("You confirm before the current sensor is disconnected.", comment: "Footer under the Start or Change Sensor row in settings")
        )
    }
}

/// The sensor state on the sensor card, from the HUD status so it always matches the rest of settings
enum SensorStateText {
    enum Severity: Equatable {
        case normal
        case warning
        case critical
    }

    /// `hasSensorData` is whether the sensor has reported its state or dates since launch
    static func state(status: SensorHUDStatus?, hasSensorData: Bool) -> (text: String, severity: Severity) {
        switch status {
        case .expired:
            return (LocalizedString("Expired", comment: "Sensor state on the settings sensor card: the sensor has expired"), .critical)
        case .failed:
            return (LocalizedString("Failed", comment: "Sensor state on the settings sensor card: the sensor reports a failure"), .critical)
        case .notDetected:
            return (LocalizedString("Not Detected", comment: "Sensor state on the settings sensor card: the transmitter does not find the sensor"), .critical)
        case .notStarted:
            return (LocalizedString("Not Started", comment: "Sensor state on the settings sensor card: the sensor has not been started yet"), .warning)
        case .warmup:
            return (LocalizedString("Warming Up", comment: "Sensor state on the settings sensor card: the sensor is in its warmup"), .normal)
        case .signalLoss:
            return (LocalizedString("Signal Loss", comment: "Settings warning title when readings have stopped coming"), .warning)
        case nil:
            return hasSensorData
                ? (LocalizedString("Operational", comment: "Sensor state on the settings sensor card: the sensor works normally"), .normal)
                : ("–", .normal)
        }
    }
}

/// The latest reading's texts in settings, formatted as DisplayGlucosePreference formats them
enum LastReadingText {
    /// What settings shows before a reading has come since launch. After a relaunch the sensor may have
    /// given readings for days (`hasEarlierReading`), so it is not waiting for its first one.
    static func placeholder(sessionIsOver: Bool, hasEarlierReading: Bool) -> String {
        if sessionIsOver {
            return LocalizedString("No readings — replace the sensor.", comment: "Last measurement placeholder when the sensor has expired or failed")
        }
        return hasEarlierReading
            ? LocalizedString("Waiting for the next reading…", comment: "Last measurement placeholder after a relaunch, when the sensor has given readings before")
            : LocalizedString("Waiting for first reading…", comment: "Last measurement placeholder before the first reading")
    }

    /// The reading, or LOW or HIGH outside the sensor's range, followed by the trend arrow
    static func glucose(_ quantity: LoopQuantity, condition: GlucoseCondition?, trend: GlucoseTrend?, unit: LoopUnit,
                        locale: Locale = .current) -> String {
        let value = value(quantity, condition: condition, unit: unit, locale: locale)
        return trend.map { value + " " + $0.symbol } ?? value
    }

    /// As `glucose`, with the trend in words for VoiceOver
    static func spokenGlucose(_ quantity: LoopQuantity, condition: GlucoseCondition?, trend: GlucoseTrend?, unit: LoopUnit,
                              locale: Locale = .current) -> String {
        let value = value(quantity, condition: condition, unit: unit, locale: locale)
        return trend.map { value + ", " + $0.localizedDescription } ?? value
    }

    static func rate(_ rate: LoopQuantity, unit: LoopUnit, locale: Locale = .current) -> String {
        formatter(for: unit.unitDivided(by: .minute), locale: locale).string(from: rate) ?? "–"
    }

    private static func value(_ quantity: LoopQuantity, condition: GlucoseCondition?, unit: LoopUnit, locale: Locale) -> String {
        GlucoseInfo.outOfRangeText(for: condition) ?? formatter(for: unit, locale: locale).string(from: quantity) ?? "–"
    }

    private static func formatter(for unit: LoopUnit, locale: Locale) -> QuantityFormatter {
        let formatter = QuantityFormatter(for: unit)
        formatter.locale = locale
        formatter.numberFormatter.notANumberSymbol = "–"
        return formatter
    }
}

/// The sensor's life as a bar, drawn with capsules so it stays crisp and round at any width, as
/// G7SensorKit's lifecycle bar: the fill is never narrower than the bar is tall
struct LibreLifecycleBar: View {
    var progress: Double
    var color: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.tertiarySystemFill))
                Capsule()
                    .fill(color)
                    .frame(width: max(height, geometry.size.width * CGFloat(min(max(progress, 0), 1))))
            }
        }
        .frame(height: height)
    }
}

struct SettingsOverview_Previews: PreviewProvider {
    static var previews: some View {
        NotificationSettingsView()
    }
}
