//
//  UserDefaults+Bluetooth.swift
//  MiaomiaoClientUI
//
//  Created by LoopKit Authors on 27/07/2019.
//  Copyright © 2019 LoopKit Authors. All rights reserved.
//

import Foundation
// import MiaomiaoClient

extension UserDefaults {
    private enum Key: String {
        case bluetoothDeviceUUIDString = "com.loopkit.librebluetoothDeviceUUIDString"
        case libre2UiD = "com.loopkit.libre2uid"
    }

    public var preSelectedUid: Data? {
        get {
            return data(forKey: Key.libre2UiD.rawValue)

        }
        set {
            if let newValue {
                set(newValue, forKey: Key.libre2UiD.rawValue)
            } else {
                print("Removing preSelectedUid")
                removeObject(forKey: Key.libre2UiD.rawValue)
            }
        }
    }

    /// `preSelectedDevice` when it is a Libre 2 sensor and not a transmitter, known before it is found again.
    /// Empty for a transmitter, nil when neither has connected since this was added.
    var libre2DirectDevice: String? {
        get { string(forKey: "com.loopkit.libre2.directDevice") }
        set { set(newValue, forKey: "com.loopkit.libre2.directDevice") }
    }

    public var preSelectedDevice: String? {
        get {
            if let astr = string(forKey: Key.bluetoothDeviceUUIDString.rawValue) {
                return astr.count > 0 ? astr : nil
            }
            return nil
        }
        set {
            if let newValue {
                set(newValue, forKey: Key.bluetoothDeviceUUIDString.rawValue)
            } else {
                removeObject(forKey: Key.bluetoothDeviceUUIDString.rawValue)
            }
        }
    }
}
