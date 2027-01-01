//
//  Features.swift
//  LibreTransmitter
//
//  Created on 30/08/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import Foundation

import CoreNFC

public final class Features {

    static public let allowOneMinuteReadingsKey = "com.loopkit.libre.experimentalMinuteByMinuteForwarding"

    static public var logSubsystem = "com.loopkit.libre"
    
    static public var glucoseSettingsRequireAuthentication = false
    
    static public var allowsEditingFactoryCalibrationData = false

    // Change it here, not with a compilation condition: this file is part of both LibreTransmitter and
    // LibreTransmitterUI, so a condition set on one would let the scan and the screens disagree.
    static public var allowsStartingSensors = true

    static public var allowOneMinuteReadings: Bool {
        get { UserDefaults.standard.bool(forKey: allowOneMinuteReadingsKey) }
        set { UserDefaults.standard.set(newValue, forKey: allowOneMinuteReadingsKey) }
    }

    static public let officialAgeOffsetKey = "com.loopkit.libre.officialAgeOffset"

    /// Add the official reader's sensor-age offset to readings (`GlucoseAlgorithm.OfficialAgeOffset`).
    /// On unless the user turned it off.
    static public var officialAgeOffsetEnabled: Bool {
        get { officialAgeOffsetEnabled(in: .standard) }
        set { UserDefaults.standard.set(newValue, forKey: officialAgeOffsetKey) }
    }

    static func officialAgeOffsetEnabled(in defaults: UserDefaults) -> Bool {
        defaults.optionalBool(forKey: officialAgeOffsetKey) ?? true
    }

    static var currentMinimumDirectUpdateInterval: TimeInterval {
        minimumDirectUpdateInterval(oneMinuteReadingsEnabled: allowOneMinuteReadings)
    }

    static func minimumDirectUpdateInterval(oneMinuteReadingsEnabled: Bool) -> TimeInterval {
        (oneMinuteReadingsEnabled ? 0.8 : 4.5) * 60
    }
    
    static var phoneNFCAvailable: Bool {
        #if targetEnvironment(simulator)
        return true // pairing talks to libre2sim instead of CoreNFC
        #else
        return NFCNDEFReaderSession.readingAvailable
        #endif
    }
}
