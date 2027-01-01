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

    public func reset() {
        glucose = nil
        date = nil
        condition = nil
        checksum = ""
        trend = nil
        trendRate = nil
        prediction = nil
        predictionDate = nil
    }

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

/// A reading the manager gave Loop, for the recent readings in settings
public struct RecentReading: Identifiable, Equatable {
    public enum Source: Equatable {
        /// The newest reading of a packet
        case live
        /// Filling a gap from the sensor's history
        case backfill
    }

    public var id: String
    public var date: Date
    public var quantity: LoopQuantity
    /// LOW or HIGH, as `GlucoseInfo.condition`
    public var condition: GlucoseCondition?
    public var trend: GlucoseTrend?
    public var source: Source
    /// When the sensor started, for its age at the reading; nil when not known
    public var sensorStart: Date?
    /// Whether smoothing changed the value; nil when not known
    public var smoothed: Bool?

    public var sensorAge: TimeInterval? {
        sensorStart.map { date.timeIntervalSince($0) }
    }
}

/// The readings given to Loop in the last 3 hours, newest first. In memory only.
public final class RecentReadings: ObservableObject {
    public static let window: TimeInterval = .hours(3)
    /// Above the 180 readings in the window when every one-minute reading is sent
    public static let capacity = 200

    @Published public private(set) var readings: [RecentReading] = []

    public init() {}

    /// On the main queue, where settings read them
    func add(_ new: [RecentReading], now: Date = Date()) {
        guard !new.isEmpty else {
            return
        }
        DispatchQueue.main.async {
            self.readings = Self.merged(self.readings, adding: new, now: now)
        }
    }

    /// `existing` with `new`, a reading given again replacing the earlier one, without readings older than
    /// `window`, newest first and at most `capacity`
    static func merged(_ existing: [RecentReading], adding new: [RecentReading], now: Date) -> [RecentReading] {
        let newIDs = Set(new.map(\.id))
        return (existing.filter { !newIDs.contains($0.id) } + new)
            .filter { now.timeIntervalSince($0.date) <= window }
            .sorted { $0.date > $1.date }
            .prefix(capacity)
            .map { $0 }
    }

    /// The readings `samples` hands to Loop. `glucose` holds the computed readings they may come from,
    /// to tell whether smoothing changed them.
    static func readings(from samples: [NewGlucoseSample], glucose: [LibreGlucose], sensorStart: Date?) -> [RecentReading] {
        let computed = Dictionary(glucose.map { ($0.syncId, $0) }, uniquingKeysWith: { first, _ in first })
        return samples.map { sample in
            RecentReading(id: sample.syncIdentifier, date: sample.date, quantity: sample.quantity, condition: sample.condition,
                          trend: sample.trend, source: sample.isBackfill ? .backfill : .live, sensorStart: sensorStart,
                          smoothed: computed[sample.syncIdentifier].map { $0.glucoseDouble != $0.unsmoothedGlucose })
        }
    }
}

/// How late the last reading is, for its age in settings. Readings normally come every 5 minutes, or
/// every minute when every reading is sent. As in G7SensorKit, past 10 whole minutes something is
/// late and past 20 something is wrong.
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
