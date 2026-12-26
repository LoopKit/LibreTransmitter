//
//  Libre2DirectSetup.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 30/08/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LibreTransmitter
import LoopKitUI
import LoopKit
import os.log

fileprivate var logger = Logger(forType: "Libre2DirectSetup")

/// Loop's Bluetooth state for the pairing screen, which has no Bluetooth manager of its own before pairing
@MainActor
final class LoopBluetoothStatus: ObservableObject, BluetoothObserver {
    @Published private(set) var warning: SettingsView.ConnectionWarning?
    private weak var provider: BluetoothProvider?

    init(provider: BluetoothProvider) {
        self.provider = provider
        bluetoothDidUpdateState(provider.bluetoothState)
        provider.addBluetoothObserver(self, queue: .main)
    }

    /// Loop creates its plugins' setup and settings screens on the main queue
    nonisolated static func onMainQueue(provider: BluetoothProvider) -> LoopBluetoothStatus {
        MainActor.assumeIsolated {
            LoopBluetoothStatus(provider: provider)
        }
    }

    func bluetoothDidUpdateState(_ state: BluetoothState) {
        let authorization = provider?.bluetoothAuthorization ?? .authorized
        warning = SettingsView.setupBluetoothWarning(state: state, authorization: authorization)
    }
}

extension EnvironmentValues {
    @Entry var loopBluetoothStatus: LoopBluetoothStatus? = nil
}

/// Bluetooth off or not allowed, which keeps the sensor from connecting after the scan
private struct SetupBluetoothWarning: View {
    @ObservedObject var status: LoopBluetoothStatus
    @Environment(\.guidanceColors) private var guidanceColors

    var body: some View {
        if let warning = status.warning {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(guidanceColors.warning)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(warning.title)
                            .font(.headline)
                        Text(warning.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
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
            .padding(.vertical, 4)
        }
    }
}

struct Libre2DirectSetup: View {

    @Environment(\.loopBluetoothStatus) private var bluetoothStatus

    @State private var presentableStatus: StatusMessage?
    @State private var showPairingInfo = false
    @State private var isPairing = false
    @State private var pairingInfo = SensorPairingInfo()

    @ObservedObject public var cancelNotifier: GenericObservableObject
    @ObservedObject public var saveNotifier: GenericObservableObject
    
    let pairingService: SensorPairingProtocol

    func pairSensor() {

        pairingService.onCancel = {
            DispatchQueue.main.async {
                isPairing = false
            }
        }
        
        showPairingInfo = false
        isPairing = true

        do {
            try pairingService.pairSensor()
        } catch {
            present(error)
        }
    }

    private func present(_ error: Error) {
        let message = (error as? LocalizedError)?.recoverySuggestion ?? error.localizedDescription
        presentableStatus = StatusMessage(title: error.localizedDescription, message: message)
    }

    /// An error during the scan: the NFC sheet closes by itself, so keep the reason on screen until it is acknowledged.
    func receivePairingError(_ error: Error) {
        isPairing = false
        #if !targetEnvironment(simulator)
        present(error)
        #endif
    }
    
    func receivePairingInfo(_ info: SensorPairingInfo) {

        print("Received Pairinginfo: \(String(describing: info))")

        pairingInfo = info

        isPairing = false
        showPairingInfo = true

        // calibrationdata must always be extracted from the full nfc scan
        if let calibrationData = info.calibrationData {
            do {
                try KeychainManager.standard.setLibreNativeCalibrationData(calibrationData)
            } catch {
                NotificationHelper.sendCalibrationNotification(.invalidCalibrationData)
                return
            }
            // here we assume success, data is not changed,
            // and we trust that the remote endpoint returns correct data for the sensor

            NotificationHelper.sendCalibrationNotification(.success)

            UserDefaults.standard.calibrationMapping = CalibrationToSensorMapping(uuid: info.uuid, reverseFooterCRC: calibrationData.isValidForFooterWithReverseCRCs)

        }

        let max = info.sensorData?.maxMinutesWearTime ?? 0

        let sensor = Sensor(uuid: info.uuid, patchInfo: info.patchInfo, maxAge: max, sensorName: info.sensorName, macAddress: info.macAddress,
                            keyIndex: info.keyIndex, streamingAuthData: info.streamingAuthData)
        UserDefaults.standard.preSelectedSensor = sensor

        SelectionState.shared.selectedUID = pairingInfo.uuid
        
        // only relevant for launch through settings, as selectionstate can be persisted
        // we need to enforce libre2 by removing any selected third party transmitter
        SelectionState.shared.selectedStringIdentifier = nil
        print("Paired and set selected UID to: \(String(describing: SelectionState.shared.selectedUID?.hex))")
        saveNotifier.notify()
        NotificationHelper.sendLibre2DirectFinishedSetupNotifcation()

    }

    var cancelButton: some View {
        Button("Cancel") {
            print("cancel button pressed")
            cancelNotifier.notify()

        }// .accentColor(.red)
    }
    
    
    var body : some View {
        GuidePage(content: {
            
            VStack {
                getLeadingImage()
                #if targetEnvironment(simulator)
                SimulatorPairingNotice(pairingService: pairingService)
                #endif
                if let bluetoothStatus {
                    SetupBluetoothWarning(status: bluetoothStatus)
                }
                HStack {
                    InstructionList(instructions: [
                        LocalizedString("Your sensor must be activated and fully warmed up.", comment: "Label text for step 1 of libre2 setup"),
                        LocalizedString("Disconnect and unpair any other app or device communicating with the sensor via bluetooth.", comment: "Label text for step 2 of libre2 setup"),
                        LocalizedString("Keep phone unlocked and your Loop app in the foreground.", comment: "Label text for step 3 of libre2 setup"),
                        LocalizedString("The Bluetooth connection will take up to four minutes before it starts working.", comment: "Label text for step 3 of libre2 setup")
                    ])
                }
            }

        }) {
            VStack(spacing: 10) {
                Button {
                    pairSensor()
                } label: {
                    if isPairing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(LocalizedString("Pairing...", comment: "Button title for pairing sensor when pairing"))
                        }
                    } else {
                        Text(LocalizedString("Pair Sensor", comment: "Button title for pairing sensor"))
                    }
                }
                .actionButtonStyle(.primary)
                .disabled(isPairing)
            }.padding()
        }
        .navigationTitle("Libre 2 Setup")
        .navigationBarBackButtonHidden(true)
        .navigationBarItems(leading: cancelButton)  // the pair button does the save process for us! //, trailing: saveButton)
        .onReceive(pairingService.publisher, perform: receivePairingInfo)
        .onReceive(pairingService.errorPublisher, perform: receivePairingError)
        .alert(item: $presentableStatus) { status in
            Alert(title: Text(status.title), message: Text(status.message), dismissButton: .default(Text("Got it!")))
        
        }
    }
}

struct Libre2DirectSetup_Previews: PreviewProvider {
    static var previews: some View {
        Libre2DirectSetup(cancelNotifier: GenericObservableObject(), saveNotifier: GenericObservableObject(), pairingService: MockSensorPairingService())
    }
}
