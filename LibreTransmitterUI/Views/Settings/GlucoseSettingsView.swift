//
//  GlucoseSettingsView.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 26/05/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import SwiftUI
import Combine
import LibreTransmitter
import LocalAuthentication
import LoopKitUI

struct GlucoseSettingsView: View {

    @State private var presentableStatus: StatusMessage?

    @AppStorage("com.loopkit.libreSyncToNs") var mmSyncToNS: Bool = true
    @AppStorage("com.loopkit.libreBackfillFromHistory") var mmBackfillFromHistory: Bool = true
    @State private var smoothingMode = UserDefaults.standard.glucoseSmoothingMode
    @AppStorage("com.loopkit.libreshouldPersistSensorData") var shouldPersistSensorData: Bool = false

    @Environment(\.guidanceColors) private var guidanceColors

    private enum UnlockState {
        case locked
        case failed
        /// The phone has no passcode, so there is nothing to unlock with
        case unavailable
        case unlocked
    }

    @State private var unlockState = UnlockState.locked
    @State private var showingMinuteByMinuteWarning = false
    @AppStorage(Features.allowOneMinuteReadingsKey) private var minuteByMinuteForwardingEnabled = false
    @State private var showingAgeOffsetWarning = false
    @AppStorage(Features.officialAgeOffsetKey) private var officialAgeOffsetEnabled = false
    
    // Set this to true to require system authentication
    // for accessing the glucose section
    @State private var requiresAuthentication = Features.glucoseSettingsRequireAuthentication
    
    private var isLocked: Bool {
        requiresAuthentication && (unlockState == .locked || unlockState == .failed)
    }

    var body: some View {
        List {
            if requiresAuthentication {
                unlockSection
            }
            settingsSections
                .disabled(isLocked)
        }
        .onAppear {
            if requiresAuthentication && unlockState == .locked {
                unlock()
            }
        }
        .listStyle(InsetGroupedListStyle())
        .alert(item: $presentableStatus) { status in
            Alert(title: Text(status.title), message: Text(status.message), dismissButton: .default(Text(LocalizedString("Got it!", comment: "Button to dismiss an alert"))))
        }
        .sheet(isPresented: $showingMinuteByMinuteWarning) {
            MinuteByMinuteForwardingWarning {
                minuteByMinuteForwardingEnabled = true
                showingMinuteByMinuteWarning = false
            } onCancel: {
                showingMinuteByMinuteWarning = false
            }
        }
        .navigationBarTitle(LocalizedString("Glucose Settings", comment: "Title of the glucose settings screen"))
    }

    @ViewBuilder
    private var unlockSection: some View {
        switch unlockState {
        case .locked:
            Section {
                unlockNotice(title: LocalizedString("Locked", comment: "Glucose settings notice title while the settings are locked"),
                             message: LocalizedString("Unlock with Face ID, Touch ID or your passcode to change these settings.", comment: "Glucose settings notice text while the settings are locked"),
                             systemImage: "lock.fill", color: .secondary)
                unlockButton
            }
        case .failed:
            Section {
                unlockNotice(title: LocalizedString("Could Not Unlock", comment: "Glucose settings notice title when Face ID, Touch ID or the passcode was not accepted"),
                             message: LocalizedString("Face ID, Touch ID or your passcode was not accepted, or unlocking was cancelled. Tap Unlock to try again.", comment: "Glucose settings notice text when unlocking failed or was cancelled"),
                             systemImage: "exclamationmark.triangle.fill", color: guidanceColors.warning)
                unlockButton
            }
        case .unavailable:
            Section {
                unlockNotice(title: LocalizedString("Not Locked", comment: "Glucose settings notice title when the phone has no passcode to lock them with"),
                             message: LocalizedString("This iPhone has no passcode, so these settings cannot be locked.", comment: "Glucose settings notice text when the phone has no passcode to lock them with"),
                             systemImage: "lock.open.fill", color: .secondary)
            }
        case .unlocked:
            EmptyView()
        }
    }

    private var unlockButton: some View {
        Button(LocalizedString("Unlock", comment: "Button that asks for Face ID, Touch ID or the passcode to unlock the glucose settings"), action: unlock)
    }

    private func unlockNotice(title: String, message: String, systemImage: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func unlock() {
        let context = LAContext()
        var error: NSError?
        // As before, the settings stay open when there is nothing to unlock with
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            unlockState = .unavailable
            return
        }
        let reason = LocalizedString("Unlock the glucose settings.", comment: "Reason shown with the Face ID, Touch ID or passcode prompt for the glucose settings")
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
            // The reply comes on a background queue
            DispatchQueue.main.async {
                unlockState = success ? .unlocked : .failed
            }
        }
    }

    private var settingsSections: some View {
        Group {
            Section(header: Text(LocalizedString("Backfill options", comment: "Text describing header for backfill options in glucosesettingsview")),
                    footer: Text(LocalizedString("When readings were missed, for example while your phone was out of range, fills the gap from the sensor's recent history.", comment: "Footer explaining the Backfill from history setting"))) {
                Toggle(LocalizedString("Backfill from history", comment: "Toggle to backfill readings from the sensor history"), isOn: $mmBackfillFromHistory)
            }
            Section(header: Text(LocalizedString("Remote data storage", comment: "Text describing header for remote data storage")),
                    footer: Text(LocalizedString("When on, Loop uploads these readings to the remote data services set up in Loop, such as Nightscout. Turn it off if another app already uploads your sensor readings.", comment: "Footer explaining the Upload to remote data service setting"))) {
                Toggle(LocalizedString("Upload to remote data service", comment: "Toggle to upload readings to a remote data service"), isOn: $mmSyncToNS)
            }
            Section {
                Picker(LocalizedString("Smoothing", comment: "Picker label for glucose smoothing"), selection: $smoothingMode) {
                    Text(LocalizedString("Off", comment: "Glucose smoothing option: off")).tag(GlucoseSmoothingMode.off)
                    Text(LocalizedString("Temperature", comment: "Glucose smoothing option: smooth the sensor temperature")).tag(GlucoseSmoothingMode.temperature)
                    Text(LocalizedString("Glucose (previous)", comment: "Glucose smoothing option: average glucose readings, the previous behaviour")).tag(GlucoseSmoothingMode.glucose)
                }
                .onChange(of: smoothingMode) { _, mode in
                    UserDefaults.standard.glucoseSmoothingMode = mode
                }
            } header: {
                Text(LocalizedString("Glucose processing", comment: "Section header for glucose processing settings"))
            } footer: {
                Text(LocalizedString("Temperature filters the sensor temperature over about five minutes before temperature compensation; readings are not averaged. Glucose (previous) averages newly received trend readings over about five minutes, as before, which calms jitter but makes readings lag a changing glucose by about two minutes. Only one is applied at a time.", comment: "Footer explaining the glucose smoothing options"))
            }
            Section {
                Toggle(LocalizedString("Match the official reader's sensor-age adjustment (experimental)", comment: "Toggle for the official sensor-age adjustment"), isOn: Binding(
                    get: { officialAgeOffsetEnabled },
                    set: { enabled in
                        if enabled {
                            showingAgeOffsetWarning = true
                        } else {
                            officialAgeOffsetEnabled = false
                        }
                    }
                ))
            } header: {
                Text(LocalizedString("Sensor age", comment: "Section header for the sensor-age adjustment"))
            } footer: {
                Text(LocalizedString("When on, readings are raised the way the official reader raises them early and late in a sensor's wear: up to about 18 mg/dL in the first day (more for low readings) and a few mg/dL in the last days. Off: readings are not adjusted for sensor age.", comment: "Footer explaining the sensor-age adjustment"))
            }
            Section {
                Toggle(LocalizedString("Send every Libre 2 / Libre 2 Plus reading (experimental)", comment: "Toggle to send every Libre 2 reading"), isOn: Binding(
                    get: { minuteByMinuteForwardingEnabled },
                    set: { enabled in
                        if enabled {
                            showingMinuteByMinuteWarning = true
                        } else {
                            minuteByMinuteForwardingEnabled = false
                        }
                    }
                ))
            } header: {
                Text(LocalizedString("Libre 2 / Libre 2 Plus forwarding", comment: "Section header for Libre 2 reading forwarding"))
            } footer: {
                if minuteByMinuteForwardingEnabled {
                    Text(LocalizedString("For direct Libre 2 and Libre 2 Plus connections only. LibreTransmitter forwards the newest available reading about once per minute.", comment: "Footer when every Libre 2 reading is sent"))
                } else {
                    Text(LocalizedString("For direct Libre 2 and Libre 2 Plus connections only. LibreTransmitter forwards the newest available reading about once every five minutes.", comment: "Footer when a Libre 2 reading is sent every five minutes"))
                }
            }
            Section(header: Text(LocalizedString("Debug options", comment: "Text describing header for debug options in glucosesettingsview")), footer: Text(LocalizedString("Adds a lot of data to the Issue Report", comment: "Text informing user of potentially large reports"))) {
                Toggle(LocalizedString("Persist sensor data", comment: "Toggle to keep raw sensor data for issue reports"), isOn: $shouldPersistSensorData)
                    .onChange(of: shouldPersistSensorData) { _, newValue in
                        if !newValue {
                            UserDefaults.standard.queuedSensorData = nil
                        }
                    }
            }
        }
        .sheet(isPresented: $showingAgeOffsetWarning) {
            OfficialAgeOffsetWarning {
                officialAgeOffsetEnabled = true
                showingAgeOffsetWarning = false
            } onCancel: {
                showingAgeOffsetWarning = false
            }
        }
    }
}

private struct OfficialAgeOffsetWarning: View {
    let onEnable: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(LocalizedString("Experimental sensor-age adjustment", comment: "Heading of the sensor-age adjustment warning"), systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)

                    Text(LocalizedString("The official reader adds an amount to each reading that depends on how long the sensor has been worn. This setting adds the same amount, as measured from the official algorithm, so readings match it more closely.", comment: "Sensor-age adjustment warning: what it does"))

                    Text(LocalizedString("It raises readings: by up to about 18 mg/dL (1 mmol/L) during the first day, peaking around 5 to 6 hours after the sensor starts, and by a few mg/dL in the last days of wear. In the first 9 hours, low readings are raised more, for example a reading of 40 mg/dL (2.2 mmol/L) by about 30 mg/dL (1.7 mmol/L).", comment: "Sensor-age adjustment warning: how much it raises readings"))

                    Text(LocalizedString("Raised low readings can delay low alerts and make Loop dose as if glucose were higher. There is no evidence that the adjusted values are more accurate than unadjusted ones; they only match the official reader more closely.", comment: "Sensor-age adjustment warning: the risk"))

                    Text(LocalizedString("Use this only if you understand the effect and check fingerstick glucose when a reading doesn't match how you feel, especially on a new sensor.", comment: "Sensor-age adjustment warning: who should use it"))

                    Button(LocalizedString("Turn on the sensor-age adjustment", comment: "Button to turn on the sensor-age adjustment"), role: .destructive, action: onEnable)
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                }
                .padding()
            }
            .navigationTitle(LocalizedString("Sensor-age adjustment", comment: "Title of the sensor-age adjustment warning"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedString("Cancel", comment: "Button to close a warning without turning the setting on"), action: onCancel)
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct MinuteByMinuteForwardingWarning: View {
    let onEnable: () -> Void
    let onCancel: () -> Void

    @Environment(\.guidanceColors) private var guidanceColors

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(LocalizedString("Experimental Libre 2 / Libre 2 Plus setting", comment: "Heading of the every-minute readings warning"), systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(guidanceColors.warning)

                    Text(LocalizedString("This setting applies only when LibreTransmitter is connected directly to a Libre 2 or Libre 2 Plus sensor.", comment: "Every-minute readings warning: which connections it applies to"))

                    Text(LocalizedString("Loop's glucose processing and dosing behavior were designed around readings arriving about every five minutes.", comment: "Every-minute readings warning: how Loop was designed"))

                    Text(LocalizedString("With this enabled, LibreTransmitter sends the newest Libre 2 or Libre 2 Plus reading about once per minute. Loop can store and evaluate each reading, while its full dosing loop remains cadence-limited. The denser history may still affect glucose momentum, retrospective correction, alert timing, and other calculations.", comment: "Every-minute readings warning: the effect"))

                    Text(LocalizedString("Use this only if you understand the experimental behavior and monitor Loop closely after enabling it.", comment: "Every-minute readings warning: who should use it"))

                    Button(LocalizedString("Enable for Libre 2 / Libre 2 Plus", comment: "Button to turn on every-minute readings"), role: .destructive, action: onEnable)
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                }
                .padding()
            }
            .navigationTitle(LocalizedString("Every-minute readings", comment: "Title of the every-minute readings warning"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedString("Cancel", comment: "Button to close a warning without turning the setting on"), action: onCancel)
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

struct GlucoseSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        GlucoseSettingsView()
    }
}
