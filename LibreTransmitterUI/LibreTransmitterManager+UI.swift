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
        guard sensorHUDStatus == .expired else {
            return nil
        }
        return LibreDeviceStatusBadge(image: UIImage(systemName: "exclamationmark.triangle.fill"), state: .critical)
    }

    public static func setupViewController(bluetoothProvider: BluetoothProvider, displayGlucosePreference: DisplayGlucosePreference, colorPalette: LoopUIColorPalette, allowDebugFeatures: Bool, prefersToSkipUserInteraction: Bool) -> SetupUIResult<CGMManagerViewController, CGMManagerUI>
    {
        let cgmManager = self.init()
        let vc = LibreTransmitterSetupViewController(displayGlucosePreference: displayGlucosePreference, cgmManager: cgmManager)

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
            bluetoothSearcher: self.bluetoothSearcher
        )

        let hostedView = DismissibleHostingController(
            content: settingsView
                .navigationTitle(self.localizedTitle)
                .environmentObject(displayGlucosePreference),
            isModalInPresentation: false
        )

        let nav = CGMManagerSettingsNavigationViewController(rootViewController: hostedView)
        nav.navigationItem.largeTitleDisplayMode = .always
        nav.navigationBar.prefersLargeTitles = true
        
        wantToResetCGMManagerNotifier.listenOnce { [weak self] in
            self?.logger.debug("CGM wants to reset cgmmanager")
            self?.resetManager()

        }
        
        wantToRestablishConnectionNotifier.listenOnce { [weak self, weak nav] in
            self?.logger.debug("CGM wants to RestablishConnection")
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
        if sensorHUDStatus == .expired {
            return LibreLifecycleProgress(percentComplete: 1, progressState: .critical)
        }

        if self.sensorInfoObservable.activatedAt == nil {
            // This is the initial state before the plugin
            // has connected to the sensor and retrieved its cgmLifecycleProgress
            // We could show 0 here, but UX-wise it's probably wiser to not do so
            return nil
        }
        
        let minutesLeft = Double(self.sensorInfoObservable.sensorMinutesLeft)
        
        // This matches the manufacturere's app where it displays a notification when sensor has less than 3 days left
        if TimeInterval(minutes: minutesLeft) < TimeInterval(hours: 24*3) {
            let progress = self.sensorInfoObservable.calculateProgress()
            if TimeInterval(minutes: minutesLeft) < TimeInterval(hours: 24) {
                return LibreLifecycleProgress(percentComplete: progress, progressState: .warning)
            }
            return LibreLifecycleProgress(percentComplete: progress, progressState: .normalCGM)
        }
        
        return nil
        
    }
}

extension LibreTransmitterManagerV3: @retroactive DeviceManagerUI {
    public static var onboardingImage: UIImage? {
        nil
    }

    public static var pickerImage: UIImage? {
        UIImage(named: "libresensor200", in: Bundle.current, compatibleWith: nil)
    }

    public var smallImage: UIImage? {
       self.getSmallImage()
    }
}
