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
struct SetupBluetoothWarning: View {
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
                    // Otherwise a tap anywhere in the list row opens Settings
                    .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct Libre2DirectSetup: View {
    private enum Phase {
        case intro
        case problem(SensorScanProblemContent)
        case result(SensorScanResultKind)
    }

    @Environment(\.loopBluetoothStatus) private var bluetoothStatus

    @State private var phase: Phase = .intro
    @State private var isPairing = false
    /// Errors count only for a scan still under way; a sensor that got paired always counts
    @State private var awaitsOutcome = false

    @ObservedObject public var cancelNotifier: GenericObservableObject
    @ObservedObject public var saveNotifier: GenericObservableObject

    let pairingService: SensorPairingProtocol
    /// Called before Done is tapped, so that leaving in another way does not lose the sensor
    var onDirectPaired: (SensorPairingInfo) -> Void
    var onDirectDone: () -> Void

    private var instructions: [String] {
        let firstLine: String
        if Features.allowsStartingSensors {
            firstLine = LocalizedString("Put the sensor on first. It can be new or already running.", comment: "Step 1 of Connect Your Sensor during setup")
        } else {
            firstLine = LocalizedString("Your sensor must be activated and fully warmed up.", comment: "Label text for step 1 of libre2 setup")
        }
        return [
            firstLine,
            LocalizedString("If another app uses this sensor, turn off Bluetooth for that app in the iPhone's Settings.", comment: "Step 2 of Connect Your Sensor during setup"),
            LocalizedString("Hold the top of your phone still against the sensor.", comment: "Step 3 of Connect Your Sensor during setup")
        ]
    }

    func pairSensor() {
        guard !isPairing else { return }

        pairingService.onCancel = {
            DispatchQueue.main.async {
                isPairing = false
                awaitsOutcome = false
            }
        }

        isPairing = true
        awaitsOutcome = true

        do {
            try pairingService.scan(purpose: .connect)
        } catch {
            receivePairingError(error)
        }
    }

    /// An error during the scan: the NFC sheet closes by itself, so keep the reason on screen until it is acknowledged.
    func receivePairingError(_ error: Error) {
        guard awaitsOutcome || (error as? PairingError) == .startUncertain else { return }
        awaitsOutcome = false
        isPairing = false
        if SensorScanProblemContent.isUserCancellation(error) {
            return
        }
        phase = .problem(SensorScanProblemContent.make(for: error))
    }

    func receivePairingInfo(_ info: SensorPairingInfo) {
        awaitsOutcome = false
        isPairing = false

        guard SensorPairingStorage.savePairedSensor(info) else {
            phase = .problem(SensorScanProblemContent.make(for: PairingError.noSensorData))
            return
        }

        onDirectPaired(info)
        phase = .result(.connected(info))
    }

    var cancelButton: some View {
        Button(LocalizedString("Cancel", comment: "Cancel button")) {
            cancelNotifier.notify()
        }
        .disabled(isPairing)
    }

    private var isResult: Bool {
        if case .result = phase { return true }
        return false
    }

    private var isIntro: Bool {
        if case .intro = phase { return true }
        return false
    }

    var body: some View {
        ZStack {
            switch phase {
            case .intro:
                introView
            case .problem(let problem):
                SensorScanProblemView(
                    problem: problem,
                    isScanning: isPairing,
                    onRetry: pairSensor,
                    onClose: { cancelNotifier.notify() }
                )
            case .result(let kind):
                SensorScanResultView(kind: kind) {
                    onDirectDone()
                }
            }
        }
        .navigationTitle(LocalizedString("Connect Your Sensor", comment: "Navigation title for the Libre 2 onboarding scan screen"))
        .navigationBarBackButtonHidden(isPairing || isResult)
        .toolbar {
            if isIntro {
                ToolbarItem(placement: .topBarTrailing) {
                    cancelButton
                }
            }
        }
        .onReceive(pairingService.publisher, perform: receivePairingInfo)
        .onReceive(pairingService.errorPublisher, perform: receivePairingError)
    }

    private var introView: some View {
        GuidePage(content: {
            VStack(alignment: .leading, spacing: 16) {
                ScanIllustration()
                    .frame(maxWidth: .infinity)
                #if targetEnvironment(simulator)
                SimulatorPairingNotice(pairingService: pairingService)
                #endif
                if let bluetoothStatus {
                    SetupBluetoothWarning(status: bluetoothStatus)
                }
                InstructionList(instructions: instructions)
            }
            .padding(.vertical, 8)
        }) {
            VStack(spacing: 10) {
                Button {
                    pairSensor()
                } label: {
                    if isPairing {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text(LocalizedString("Scanning...", comment: "Button title while scanning a sensor"))
                        }
                        .actionButtonStyle(.primary)
                    } else {
                        Text(LocalizedString("Scan Sensor", comment: "Button title on the Connect Your Sensor onboarding screen"))
                            .actionButtonStyle(.primary)
                    }
                }
                .disabled(isPairing)
            }
        }
    }
}

struct Libre2DirectSetup_Previews: PreviewProvider {
    static var previews: some View {
        Libre2DirectSetup(cancelNotifier: GenericObservableObject(), saveNotifier: GenericObservableObject(), pairingService: MockSensorPairingService(), onDirectPaired: { _ in }, onDirectDone: {})
    }
}
