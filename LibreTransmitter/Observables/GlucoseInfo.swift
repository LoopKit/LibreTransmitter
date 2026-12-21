//
//  GlucoseInfo.swift
//  LibreTransmitter
//
//  Created by LoopKit Authors on 02/07/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import Foundation
import LoopKit

public class GlucoseInfo: ObservableObject, Equatable, Hashable {

    @Published public var glucose: LoopQuantity?
    @Published public var date: Date?
    /// Below or above the sensor's range, when `glucose` is held at the range's limit
    @Published public var condition: GlucoseCondition?
    @Published public var checksum = ""
    // @Published var entryErrors = ""

    /// The trend and rate of change Loop got with the newest reading, nil when it had none
    @Published public var trend: GlucoseTrend?
    @Published public var trendRate: LoopQuantity?

    @Published public var prediction: LoopQuantity?
    @Published public var predictionDate: Date?

    public static func ==(lhs: GlucoseInfo, rhs: GlucoseInfo) -> Bool {
         lhs.glucose == rhs.glucose && lhs.date == rhs.date && lhs.condition == rhs.condition &&
         lhs.checksum == rhs.checksum && lhs.trend == rhs.trend && lhs.trendRate == rhs.trendRate &&
         lhs.prediction == rhs.prediction && lhs.predictionDate == rhs.predictionDate

     }

    /// LOW or HIGH, shown instead of the held value for a reading below or above the sensor's range
    /// (`condition`) as G7SensorKit and MockKit do; nil for a reading in range
    public static func outOfRangeText(for condition: GlucoseCondition?) -> String? {
        switch condition {
        case .belowRange:
            return LocalizedString("LOW", comment: "Shown instead of a glucose value below the sensor's range")
        case .aboveRange:
            return LocalizedString("HIGH", comment: "Shown instead of a glucose value above the sensor's range")
        case nil:
            return nil
        }
    }
}

/// How late the last reading is, for its age in settings. Readings come every 5 minutes, so as in
/// G7SensorKit, past 10 whole minutes something is late and past 20 something is wrong.
public enum ReadingAgeLevel: Equatable {
    case normal
    case warning
    case critical

    public init(age: TimeInterval) {
        let minutes = Int(age / 60)
        if minutes > 20 {
            self = .critical
        } else if minutes > 10 {
            self = .warning
        } else {
            self = .normal
        }
    }
}
