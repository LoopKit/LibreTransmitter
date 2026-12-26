//
//  ConcreteSensorDisplayable.swift
//  MiaomiaoClient
//
//  Created by LoopKit Authors on 04/11/2019.
//  Copyright © 2019 LoopKit Authors. All rights reserved.
//

import Foundation
import LoopKit

public struct ConcreteGlucoseDisplayable: GlucoseDisplayable {
    public var glucoseRangeCategory: GlucoseRangeCategory?

    public var isStateValid: Bool

    public var trendType: GlucoseTrend?

    public var isLocal: Bool

    // public var batteries : [(name: String, percentage: Int)]?

    public var trendRate: LoopQuantity?

    /// Below or above the sensor's range for a sensor reading's LOW/HIGH condition, so Loop shows LOW or
    /// HIGH as settings do. Nil in range: the manager keeps no glucose thresholds, so Loop's own colours apply.
    /// A user-entered value outside the sensor's range is no sensor limit, so it is urgent low or high,
    /// as in MockKit.
    public static func rangeCategory(for condition: GlucoseCondition?, wasUserEntered: Bool = false) -> GlucoseRangeCategory? {
        switch condition {
        case .belowRange:
            return wasUserEntered ? .urgentLow : .belowRange
        case .aboveRange:
            return wasUserEntered ? .high : .aboveRange
        case nil:
            return nil
        }
    }

    public static func rangeCategory(for glucose: GlucoseSampleValue) -> GlucoseRangeCategory? {
        rangeCategory(for: glucose.condition ?? LibreGlucose.rangeCondition(for: glucose.quantity.doubleValue(for: .milligramsPerDeciliter)),
                      wasUserEntered: glucose.wasUserEntered)
    }
}
