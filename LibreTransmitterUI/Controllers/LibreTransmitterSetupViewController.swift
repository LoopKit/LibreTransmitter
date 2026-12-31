//
//  MiaomiaoClientSetupViewController.swift
//  Loop
//
//  Copyright © 2018 LoopKit Authors. All rights reserved.
//

import Combine
import LoopKit
import LoopKitUI
import LibreTransmitter
import SwiftUI
import UIKit
import os.log

class LibreTransmitterSetupViewController: UINavigationController, CGMManagerOnboarding, CompletionNotifying {
    weak var cgmManagerOnboardingDelegate: CGMManagerOnboardingDelegate?
    weak var completionDelegate: CompletionDelegate?

    fileprivate lazy var logger = Logger(forType: Self.self)

    var cgmManager: LibreTransmitterManagerV3
    private var hasOnboarded = false

    init(displayGlucosePreference: DisplayGlucosePreference, cgmManager: LibreTransmitterManagerV3, bluetoothStatus: LoopBluetoothStatus) {
        SelectionState.shared.selectedStringIdentifier = UserDefaults.standard.preSelectedDevice

        self.cgmManager = cgmManager

        let cancelNotifier = GenericObservableObject()
        let saveNotifier = GenericObservableObject()

        super.init(nibName: nil, bundle: nil)

        let myView = ModeSelectionView(
            cancelNotifier: cancelNotifier,
            saveNotifier: saveNotifier,
            pairingService: cgmManager.pairingService,
            bluetoothSearcher: cgmManager.bluetoothSearcher,
            onDirectPaired: { [weak self] info in
                self?.onboardDirectSensor(info)
            },
            onDirectDone: { [weak self] in
                self?.finishOnboarding()
            }
        )
        .environmentObject(displayGlucosePreference)
        .environment(\.loopBluetoothStatus, bluetoothStatus)

        setViewControllers([UIHostingController(rootView: myView)], animated: false)

        cancelNotifier.listenOnce { [weak self] in
            self?.cancel()
        }

        saveNotifier.listenOnce { [weak self] in
            self?.save()
        }

    }

    private func onboardDirectSensor(_ info: SensorPairingInfo) {
        guard !hasOnboarded else { return }
        hasOnboarded = true

        // Notify Loop before recording the start so cgmManagerDelegate is attached for the sensorStart event.
        cgmManagerOnboardingDelegate?.cgmManagerOnboarding(didCreateCGMManager: cgmManager)
        if let startDate = info.warmupStartDate() {
            cgmManager.recordPairedSensorStart(
                uuid: info.uuid,
                patchInfo: info.patchInfo,
                startDate: startDate,
                maxWearMinutes: info.sensorData?.maxMinutesWearTime ?? 0
            )
        }
        cgmManager.establishProxy()
        cgmManagerOnboardingDelegate?.cgmManagerOnboarding(didOnboardCGMManager: cgmManager)
    }

    private func finishOnboarding() {
        completionDelegate?.completionNotifyingDidComplete(self)
    }

    deinit {
        logger.debug("LibreTransmitterSetupViewController() deinit was called")
        // cgmManager = nil
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc
    private func cancel() {
        completionDelegate?.completionNotifyingDidComplete(self)

    }

    @objc
    private func save() {

        let hasNewDevice = SelectionState.shared.selectedStringIdentifier != UserDefaults.standard.preSelectedDevice
        if hasNewDevice, let newDevice = SelectionState.shared.selectedStringIdentifier {
            logger.debug("Setupcontroller will set new device to \(newDevice)")
            UserDefaults.standard.preSelectedDevice = newDevice
            SelectionState.shared.selectedUID = nil
            UserDefaults.standard.preSelectedUid = nil
            

        } else if let newUID = SelectionState.shared.selectedUID {
            // this one is only temporary,
            // as we don't know the bluetooth identifier during nfc setup
            logger.debug("Setupcontroller will set new libre2 device to \(newUID.hex)")
            

            UserDefaults.standard.preSelectedUid = newUID
            SelectionState.shared.selectedUID = nil
            UserDefaults.standard.preSelectedDevice = nil
            

        } else {

            // this cannot really happen unless you are a developer and have previously
            // stored both preSelectedDevice and selectedUID !
        }


        cgmManager.establishProxy()

        logger.debug("Setupcontroller Saving from setup")
        cgmManagerOnboardingDelegate?.cgmManagerOnboarding(didCreateCGMManager: cgmManager)
        cgmManagerOnboardingDelegate?.cgmManagerOnboarding(didOnboardCGMManager: cgmManager)

        completionDelegate?.completionNotifyingDidComplete(self)
    }
}
