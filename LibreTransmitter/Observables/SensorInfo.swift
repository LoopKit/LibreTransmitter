//
//  SensorInfo.swift
//  LibreTransmitter
//
//  Created by LoopKit Authors on 02/07/2021.
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//

import Foundation
public class SensorInfo: ObservableObject, Equatable, Hashable {
    @Published public var sensorAge = ""
    @Published public var sensorAgeLeft = ""
    @Published public var sensorEndTime = ""
    @Published public var sensorState = ""
    @Published public var sensorSerial = ""
    
    @Published public var sensorMinutesLeft : Int = 0
    @Published public var sensorMinutesSinceStart : Int = 0
    @Published public var sensorMaxMinutesWearTime : Int = 0
    
    @Published public var activatedAt : Date?
    @Published public var expiresAt : Date?
    
    public func calculateProgress(now: Date = .now) -> Double {
        let minutesLeft = Double(self.sensorMinutesLeft)
        let maxWearTime = Double(self.sensorMaxMinutesWearTime)

        guard let activatedAt, let expiresAt else {
            return 0
        }

        if minutesLeft <= 0 {
            return 1
        }
        if maxWearTime == 0 {
            // shouldn't really happen, but if it does we don't want to crash because of a minor UI issue
            return 0
        }
        // A clock change or odd sensor dates can put the start after the end, which a range cannot hold
        guard activatedAt < expiresAt else {
            return now >= expiresAt ? 1 : 0
        }

        let progress = now.getProgress(range: activatedAt...expiresAt)
        
        return progress == 0 ? progress : progress / 100
    }
    
    public var activatedAtString: String {
        if let activatedAt = activatedAt {
            return dateFormatter.string(from: activatedAt)
        } else {
            return "—"
        }
    }
    private let dateFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.timeStyle = .short
        dateFormatter.dateStyle = .medium
        dateFormatter.doesRelativeDateFormatting = true
        return dateFormatter
    }()
    public var expiresAtString: String {
        if let expiresAt = expiresAt {
            return dateFormatter.string(from: expiresAt)
        } else {
            return "—"
        }
    }
    
    public func reset() {
        sensorAge = ""
        sensorAgeLeft = ""
        sensorEndTime = ""
        sensorState = ""
        sensorSerial = ""
        sensorMinutesLeft = 0
        sensorMinutesSinceStart = 0
        sensorMaxMinutesWearTime = 0
        activatedAt = nil
        expiresAt = nil
    }

    public static func == (lhs: SensorInfo, rhs: SensorInfo) -> Bool {
         lhs.sensorAge == rhs.sensorAge && lhs.sensorAgeLeft == rhs.sensorAgeLeft &&
         lhs.sensorEndTime == rhs.sensorEndTime && lhs.sensorState == rhs.sensorState &&
         lhs.sensorSerial == rhs.sensorSerial

     }

}
