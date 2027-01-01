//
//  LibreTransmitterManager+UI.swift
//  Loop
//
//  Copyright © 2018 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LoopKit
import LoopKitUI
import LibreTransmitter
import Combine

struct LibreLifecycleProgress: DeviceLifecycleProgress {
    var percentComplete: Double

    var progressState: LoopKit.DeviceLifecycleProgressState
}

struct LibreDeviceStatusHighlight: DeviceStatusHighlight, Equatable {
    var localizedMessage: String

    var imageName: String

    var state: DeviceStatusHighlightState
}

struct LibreDeviceStatusBadge: DeviceStatusBadge {
    var image: UIImage?

    var state: DeviceStatusBadgeState
}

extension LibreTransmitterManagerV3: @retroactive CGMManagerUI {

    public var cgmStatusBadge: DeviceStatusBadge? {
        switch sensorHUDBadge {
        case .critical:
            return LibreDeviceStatusBadge(image: UIImage(systemName: "exclamationmark.triangle.fill"), state: SensorHUDBadge.critical.state)
        case .expiringSoon:
            return LibreDeviceStatusBadge(image: UIImage(systemName: "clock"), state: SensorHUDBadge.expiringSoon.state)
        case nil:
            return nil
        }
    }

    public func glucoseRangeCategory(for glucose: GlucoseSampleValue) -> GlucoseRangeCategory? {
        ConcreteGlucoseDisplayable.rangeCategory(for: glucose)
    }

    public static func setupViewController(bluetoothProvider: BluetoothProvider, displayGlucosePreference: DisplayGlucosePreference, colorPalette: LoopUIColorPalette, allowDebugFeatures: Bool, prefersToSkipUserInteraction: Bool) -> SetupUIResult<CGMManagerViewController, CGMManagerUI>
    {
        let cgmManager = self.init()
        let vc = LibreTransmitterSetupViewController(displayGlucosePreference: displayGlucosePreference, cgmManager: cgmManager,
                                                     bluetoothStatus: LoopBluetoothStatus.onMainQueue(provider: bluetoothProvider))

        return .userInteractionRequired(vc)
    }

    public func settingsViewController(bluetoothProvider: BluetoothProvider, displayGlucosePreference: DisplayGlucosePreference, colorPalette: LoopUIColorPalette, allowDebugFeatures: Bool) -> CGMManagerViewController {

        let doneNotifier = GenericObservableObject()
        let wantToTerminateNotifier = GenericObservableObject()
        
        let wantToResetCGMManagerNotifier = GenericObservableObject()
        
        let wantToRestablishConnectionNotifier = GenericObservableObject()

        let settingsView = SettingsView(
            transmitterInfo: self.transmitterInfoObservable,
            sensorInfo: self.sensorInfoObservable,
            glucoseMeasurement: self.glucoseInfoObservable,
            notifyComplete: doneNotifier,
            notifyDelete: wantToTerminateNotifier,
            notifyReset: wantToResetCGMManagerNotifier,
            notifyReconnect:wantToRestablishConnectionNotifier,
            pairingService: self.pairingService,
            bluetoothSearcher: self.bluetoothSearcher,
            sensorHUDStatus: { [weak self] in self?.sensorHUDStatus },
            sensorLifecycleProgress: { [weak self] in self?.sensorLifecycleProgress },
            isDeviceSelected: { [weak self] in self?.isDeviceSelected ?? false },
            isLibre2Direct: { [weak self] in self?.isLibre2DirectConnection ?? false },
            currentSensorUID: { [weak self] in self?.currentSensorUID },
            pauseCurrentSensor: { [weak self] in self?.disconnect() },
            resumeCurrentSensor: { [weak self] in self?.establishProxy() },
            finishSensorChange: { [weak self] info in self?.finishDirectSensorChange(with: info) },
            previousSensor: { [weak self] in self?.previousSensor },
            latestReadingDate: { [weak self] in self?.latestReadingDate },
            communicationLog: self.communicationLog,
            communicationLogIdentifiers: { [weak self] in self?.communicationLogIdentifiers ?? [] },
            recentReadings: self.recentReadings
        )

        let hostedView = DismissibleHostingController(
            content: settingsView
                .navigationTitle(self.localizedTitle)
                // Inline, as the long title would be cut off as a large title
                .navigationBarTitleDisplayMode(.inline)
                .environmentObject(displayGlucosePreference)
                .environment(\.guidanceColors, colorPalette.guidanceColors)
                .environment(\.glucoseTintColor, colorPalette.glucoseTintColor)
                .environment(\.loopBluetoothStatus, LoopBluetoothStatus.onMainQueue(provider: bluetoothProvider)),
            isModalInPresentation: false
        )

        let nav = CGMManagerSettingsNavigationViewController(rootViewController: hostedView)
        hostedView.navigationItem.largeTitleDisplayMode = .never
        nav.navigationBar.prefersLargeTitles = true
        
        wantToResetCGMManagerNotifier.listenOnce { [weak self] in
            self?.logger.debug("CGM wants to reset cgmmanager")
            self?.resetManager()

        }
        
        wantToRestablishConnectionNotifier.listenOnce { [weak self, weak nav] in
            self?.logger.debug("CGM wants to RestablishConnection")
            // Pairing has already disconnected; Reconnect Now in settings has not
            self?.disconnect()
            self?.establishProxy()
            nav?.notifyComplete()
        }
        
        doneNotifier.listenOnce { [weak nav] in
            nav?.notifyComplete()

        }

        wantToTerminateNotifier.listenOnce { [weak self, weak nav] in
            self?.logger.debug("CGM wants to terminate")
            self?.disconnect()

            UserDefaults.standard.preSelectedDevice = nil
            Task { @MainActor in
                await self?.delete()
                nav?.notifyComplete()
            }

        }

        return nav
    }

    public var cgmStatusHighlight: DeviceStatusHighlight? {
        switch sensorHUDStatus {
        case .failed:
            return LibreDeviceStatusHighlight(
                localizedMessage: LocalizedString("Replace\nSensor", comment: "Libre status highlight text for a failed sensor"),
                imageName: "exclamationmark.circle.fill",
                state: .critical)
        case .expired:
            return LibreDeviceStatusHighlight(
                localizedMessage: LocalizedString("Sensor\nExpired", comment: "Libre status highlight text for sensor expired"),
                imageName: "clock",
                state: .critical)
        case .notDetected:
            return LibreDeviceStatusHighlight(
                localizedMessage: LocalizedString("Sensor\nNot Detected", comment: "Libre status highlight text for a sensor the transmitter does not find"),
                imageName: "exclamationmark.circle.fill",
                state: .critical)
        case .notStarted:
            // Gives no readings until it is activated, so not a normal state.
            return LibreDeviceStatusHighlight(
                localizedMessage: LocalizedString("Sensor\nNot Started", comment: "Libre status highlight text for a sensor that has not been activated yet"),
                imageName: "exclamationmark.circle.fill",
                state: .warning)
        case .warmup:
            return LibreDeviceStatusHighlight(
                localizedMessage: LocalizedString("Sensor\nWarmup", comment: "Libre status highlight text for sensor warmup"),
                imageName: "clock",
                state: .normalCGM)
        case .signalLoss:
            return LibreDeviceStatusHighlight(
                localizedMessage: LocalizedString("Signal\nLoss", comment: "Libre status highlight text for signal loss"),
                imageName: "exclamationmark.circle.fill",
                state: .warning)
        case nil:
            return nil
        }
    }

    public var cgmLifecycleProgress: DeviceLifecycleProgress? {
        sensorLifecycleProgress.map {
            LibreLifecycleProgress(percentComplete: $0.percentComplete, progressState: $0.progressState)
        }
    }
}

extension LibreTransmitterManagerV3: @retroactive DeviceManagerUI {
    public static var onboardingImage: UIImage? {
        pickerImage
    }

    public static var pickerImage: UIImage? {
        UIImage(named: "libresensor200", in: Bundle.current, compatibleWith: nil)
    }

    public var smallImage: UIImage? {
       self.getSmallImage()
    }
}
