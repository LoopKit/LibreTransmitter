//
//  ModeSelectionView.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 02/09/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LoopKitUI
import LibreTransmitter

private extension Text {
    init(markdown: String) {
        self.init((try? AttributedString(markdown: markdown)) ?? AttributedString(markdown))
    }
}

struct ModeSelectionView: View {

    @ObservedObject public var cancelNotifier: GenericObservableObject
    @ObservedObject public var saveNotifier: GenericObservableObject

    var pairingService: SensorPairingProtocol
    var bluetoothSearcher: BluetoothSearcher
    var onDirectPaired: (SensorPairingInfo) -> Void
    var onDirectDone: () -> Void

    var modeSelectSection : some View {
        Section(header: Text(LocalizedString("Connection options", comment: "Text describing options for connecting to sensor or transmitter"))) {

            NavigationLink(destination: Libre2DirectSetup(cancelNotifier: cancelNotifier, saveNotifier: saveNotifier, pairingService: pairingService, onDirectPaired: onDirectPaired, onDirectDone: onDirectDone)) {
                Text(LocalizedString("Libre 2 Direct", comment: "Libre 2 connection option"))
                    .actionButtonStyle(.primary)
                    .padding([.top, .bottom], 8)
            }

            NavigationLink(destination: TransmitterSetupIntroView(cancelNotifier: cancelNotifier, saveNotifier: saveNotifier, bluetoothSearcher: bluetoothSearcher)) {
                Text(LocalizedString("Bluetooth Transmitter", comment: "Bluetooth Transmitter connection option"))
                    .actionButtonStyle(.primary)
                    .padding([.top, .bottom], 8)
            }
        }
    }

    var cancelButton: some View {
        Button(LocalizedString("Cancel", comment: "Cancel button")) {
            cancelNotifier.notify()

        }// .accentColor(.red)
    }

    var body : some View {
        GuidePage(content: {
            VStack {
                
                VStack(alignment: .leading, spacing: 12) {
                    ConnectionOptionRow(hasTransmitter: false, text: Text(markdown: LocalizedString("**Libre 2 Direct:** a Libre 2 or Libre 2 Plus sensor, connected straight to your phone.", comment: "Explains the Libre 2 Direct option")))
                    ConnectionOptionRow(hasTransmitter: true, text: Text(markdown: LocalizedString("**Bluetooth Transmitter:** an add-on such as MiaoMiao or Bubble, on a Libre 1 or Libre 2 sensor.", comment: "Explains the Bluetooth Transmitter option")))
                    Text(LocalizedString("Please note: the manufacturer's algorithm is not used, and some of its safety checks may be missing.", comment: "Safety warning on the first setup page"))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
  
            }

        }) {
            VStack(spacing: 10) {
                modeSelectSection
            }.padding()
        }
        
        .navigationBarTitle(LocalizedString("New Device Setup", comment: "Navigation title of the first setup page"), displayMode: .large)
        .navigationBarItems(trailing: cancelButton)
        .navigationBarBackButtonHidden(true)
    }
}

/// What to do before choosing a transmitter: unlike Libre 2 direct, the app cannot start the sensor
struct TransmitterSetupIntroView: View {
    @ObservedObject var cancelNotifier: GenericObservableObject
    @ObservedObject var saveNotifier: GenericObservableObject
    var bluetoothSearcher: BluetoothSearcher

    var body: some View {
        GuidePage(content: {
            VStack {
                ConnectionIllustration(hasTransmitter: true, size: 52)
                    .padding(.vertical, 16)
                InstructionList(instructions: [
                    LocalizedString("Start your sensor with the Libre app or reader first. It cannot be started through a transmitter.", comment: "Step 1 before choosing a transmitter"),
                    LocalizedString("Wait until the sensor has fully warmed up.", comment: "Step 2 before choosing a transmitter"),
                    LocalizedString("Put the transmitter on the sensor and keep your phone nearby.", comment: "Step 3 before choosing a transmitter")
                ])
            }
        }) {
            NavigationLink(destination: BluetoothSelection(cancelNotifier: cancelNotifier, saveNotifier: saveNotifier, searcher: bluetoothSearcher)) {
                Text(LocalizedString("Continue", comment: "Button title to go on to the list of transmitters"))
                    .actionButtonStyle(.primary)
            }
            .padding()
        }
        .navigationTitle(LocalizedString("Connect a Transmitter", comment: "Navigation title of the page before choosing a transmitter"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ModeSelectionView_Previews: PreviewProvider {
    static var previews: some View {
        ModeSelectionView(cancelNotifier: GenericObservableObject(), saveNotifier: GenericObservableObject(), pairingService: MockSensorPairingService(), bluetoothSearcher: MockBluetoothSearcher(), onDirectPaired: { _ in }, onDirectDone: {})
    }
}
