//
//  CalibrationEditView.swift
//  LibreTransmitterUI
//
//  Created by LoopKit Authors on 24/03/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import SwiftUI
import Combine
import LibreTransmitter
import LoopKit
import LoopKitUI

struct CalibrationEditView: View {
    typealias Params = SensorData.CalibrationInfo

    @State private var isPressed = false

    @State private var presentableStatus: StatusMessage?

    public var isReadOnly: Bool {
        if debugMode {
            return false
        }

        return !hasExistingParams
    }

    @ObservedObject fileprivate var formstate = FormErrorState.shared

    var saveButtonSection: some View {
        Section {
            Button(action: {
                print("calibrationsaving in progress")

                self.isPressed.toggle()

                if formstate.hasAnyError {
                    presentableStatus = StatusMessage(title: LocalizedString("Could not save", comment: "Alert title when calibrations could not be saved"), message: LocalizedString("Some of the fields were not correctly entered", comment: "Alert text when calibration fields have errors"))
                    return
                }

                if isReadOnly {
                    presentableStatus = StatusMessage(title: LocalizedString("Could not save", comment: "Alert title when calibrations could not be saved"), message: LocalizedString("Calibration parameters are read-only and cannot be saved", comment: "Alert text when the calibration parameters are read-only"))
                    return
                }

                do {
                    try KeychainManager.standard.setLibreNativeCalibrationData(newParams)
                    print("calibrationsaving completed")

                    presentableStatus = StatusMessage(title: LocalizedString("OK", comment: "Alert title when calibrations were saved"), message: LocalizedString("Calibrations saved!", comment: "Alert text when calibrations were saved"))
                } catch {
                    print("error: \(error.localizedDescription)")
                    presentableStatus = StatusMessage(title: LocalizedString("Calibration error", comment: "Alert title when calibrations could not be stored"), message: LocalizedString("Calibrations could not be saved, Check that footer crc is non-zero and that all values have sane defaults", comment: "Alert text when calibrations could not be stored"))
                }

            }, label: {
                Text(LocalizedString("Save", comment: "Text describing Save button in calibrationeditview"))
                    .actionButtonStyle(.primary)
            })
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .alert(item: $presentableStatus) { status in
                Alert(title: Text(status.title), message: Text(status.message), dismissButton: .default(Text(LocalizedString("Got it!", comment: "Button to dismiss an alert"))))
            }

        }
    }

    /// The plain name, followed by the name in the code for anyone comparing with other tools
    private func parameterLabel(_ index: Int, _ name: String) -> String {
        String(format: LocalizedString("Parameter %1$d (%2$@)", comment: "Label of a factory calibration value (1: its number, 2: its technical name, such as i1)"), index, name)
    }

    var calibrationInputsSections : some View {
        Group {
            Section {
                NumericTextField(description: "i1", label: parameterLabel(1, "i1"), showDescription: true, numericValue: $newParams.i1, isReadOnly: isReadOnly)
                NumericTextField(description: "i2", label: parameterLabel(2, "i2"), showDescription: true, numericValue: $newParams.i2, isReadOnly: isReadOnly)
                NumericTextField(description: "i3", label: parameterLabel(3, "i3"), showDescription: true, numericValue: $newParams.i3, isReadOnly: isReadOnly)
                NumericTextField(description: "i4", label: parameterLabel(4, "i4"), showDescription: true, numericValue: $newParams.i4, isReadOnly: isReadOnly)
                NumericTextField(description: "i5", label: parameterLabel(5, "i5"), showDescription: true, numericValue: $newParams.i5, isReadOnly: isReadOnly)
                NumericTextField(description: "i6", label: parameterLabel(6, "i6"), showDescription: true, numericValue: $newParams.i6, isReadOnly: isReadOnly)
            } header: {
                Text(LocalizedString("Factory calibration", comment: "Header of the factory calibration values"))
            } footer: {
                Text(LocalizedString("Your sensor's factory calibration, read from the sensor itself. LibreTransmitter uses these values to turn the sensor's raw data into glucose readings. They normally should not be changed.", comment: "Footer explaining the factory calibration values"))
            }

            Section {
                NumericTextField(description: "extraSlope",
                                 label: String(format: LocalizedString("Slope adjustment (%@)", comment: "Label of the calibration slope adjustment (1: its technical name, extraSlope)"), "extraSlope"),
                                 showDescription: true, numericValue: $newParams.extraSlope, isReadOnly: isReadOnly)
                NumericTextField(description: "extraOffset",
                                 label: String(format: LocalizedString("Offset adjustment (%@)", comment: "Label of the calibration offset adjustment (1: its technical name, extraOffset)"), "extraOffset"),
                                 showDescription: true, numericValue: $newParams.extraOffset, isReadOnly: isReadOnly)
            } header: {
                Text(LocalizedString("Adjustments", comment: "Header of the calibration slope and offset adjustments"))
            } footer: {
                Text(LocalizedString("Applied to every reading after the factory calibration: the reading is multiplied by the slope adjustment, then the offset adjustment is added. They are normally 1 and 0, which leave readings unchanged.", comment: "Footer explaining the calibration slope and offset adjustments"))
            }
        }.disabled(!Features.allowsEditingFactoryCalibrationData)
    }

    var validForSection : some View {
        Section {
            LabeledContent(String(format: LocalizedString("Sensor checksum (%@)", comment: "Label of the checksum of the sensor the calibration was read from (1: its technical name, footer CRC)"), "footer CRC"),
                           value: String(newParams.isValidForFooterWithReverseCRCs))
                .monospacedDigit()
        } footer: {
            Text(LocalizedString("Identifies the sensor these values were read from.", comment: "Footer explaining the checksum of the sensor the calibration was read from"))
        }
    }


    private var readOnlyNotice: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "info.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedString("Read Only", comment: "Title of the notice that the factory calibration cannot be changed"))
                        .font(.headline)
                    Text(LocalizedString("These values cannot be changed in this version of the app.", comment: "Notice that the factory calibration cannot be changed"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }

    var body: some View {
        List {
            if !Features.allowsEditingFactoryCalibrationData {
                readOnlyNotice
            }
            calibrationInputsSections
            validForSection
            if Features.allowsEditingFactoryCalibrationData {
                saveButtonSection
            }
            
        }
        .listStyle(InsetGroupedListStyle())
        .navigationBarTitle(Features.allowsEditingFactoryCalibrationData ? LocalizedString("Calibration Edit", comment: "Title of the calibration editor") : LocalizedString("Factory Calibration", comment: "Settings row that shows the factory calibration"))
    }

    @ObservedObject private var newParams: Params

    private var debugMode = false
    private var hasExistingParams = false

    public init(debugMode: Bool=false) {
        self.debugMode = debugMode

        
        if let params = KeychainManager.standard.getLibreNativeCalibrationData() {
            hasExistingParams = true
            self.newParams = params
        } else {
            hasExistingParams = false
            self.newParams = Params(i1: 1, i2: 2, i3: 3, i4: 4, i5: 5, i6: 5, isValidForFooterWithReverseCRCs: 1337)
        }

    }

}

struct CalibrationEditView_Previews: PreviewProvider {
    static var previews: some View {
        // var testData = FormState.shared
        // testData.childStates["i1"] = true
        CalibrationEditView(debugMode: true)

    }
}
