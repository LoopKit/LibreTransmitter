//
//  SensorPairing.swift
//  LibreDirect
//
//  Created by Reimar Metzen on 06.07.21.
//
import Foundation
import Combine


public class SensorPairingInfo: ObservableObject, Codable {
    @Published public var uuid: Data
    @Published public var patchInfo: Data
    @Published public var fram: Data
    @Published public var streamingEnabled: Bool

    @Published public var sensorName : String? = nil
    @Published public var macAddress : String? = nil

    // Gen2-only NFC credentials; nil for generation 1. See `Sensor`.
    @Published public var keyIndex : Int? = nil
    @Published public var streamingAuthData : Data? = nil

    @Published public var startDate: Date? = nil

    enum CodingKeys: CodingKey {
        case uuid, patchInfo, fram, streamingEnabled, sensorName, macAddress, keyIndex, streamingAuthData, startDate
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        try container.encode(uuid, forKey: .uuid)
        try container.encode(patchInfo, forKey: .patchInfo)
        try container.encode(fram, forKey: .fram)
        try container.encode(streamingEnabled, forKey: .streamingEnabled)
        try container.encode(sensorName, forKey: .sensorName)
        try container.encode(macAddress, forKey: .macAddress)
        try container.encodeIfPresent(keyIndex, forKey: .keyIndex)
        try container.encodeIfPresent(streamingAuthData, forKey: .streamingAuthData)
        try container.encodeIfPresent(startDate, forKey: .startDate)
    }
    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        uuid = try container.decode(Data.self, forKey: .uuid)
        patchInfo = try container.decode(Data.self, forKey: .patchInfo)

        fram = try container.decode(Data.self, forKey: .fram)
        streamingEnabled = try container.decode(Bool.self, forKey: .streamingEnabled)
        sensorName = try container.decode(String?.self, forKey: .sensorName)
        macAddress = try container.decode(String?.self, forKey: .macAddress)
        keyIndex = try container.decodeIfPresent(Int.self, forKey: .keyIndex)
        streamingAuthData = try container.decodeIfPresent(Data.self, forKey: .streamingAuthData)
        startDate = try container.decodeIfPresent(Date.self, forKey: .startDate)
    }


    public init(uuid: Data=Data(), patchInfo: Data=Data(), fram: Data=Data(), streamingEnabled: Bool = false, sensorName: String? = nil, macAddress: String? = nil, keyIndex: Int? = nil, streamingAuthData: Data? = nil, startDate: Date? = nil) {
        self.uuid = uuid
        self.patchInfo = patchInfo
        self.fram = fram
        self.streamingEnabled = streamingEnabled
        self.sensorName = sensorName
        self.macAddress = macAddress
        self.keyIndex = keyIndex
        self.streamingAuthData = streamingAuthData
        self.startDate = startDate
    }

    public var sensorData: SensorData? {
        SensorData(bytes: [UInt8](self.fram))
    }

    public var calibrationData: SensorData.CalibrationInfo? {
        sensorData?.calibrationData
    }
    
    public var description: String {
        let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted

            do {
                let data = try encoder.encode(self)  //convert user to json data here
                return String(data: data, encoding: .utf8)!   //print to console
            } catch {
                return "SensorPairingInfoError"
            }
    }

}

public protocol SensorPairingProtocol: AnyObject {
    var onCancel: (() -> Void)? { get set }
    var publisher: AnyPublisher<SensorPairingInfo, Never> { get }
    var startedPublisher: AnyPublisher<StartedSensor, Never> { get }
    /// Errors raised while the scan is running, after `pairSensor()` has returned.
    var errorPublisher: AnyPublisher<Error, Never> { get }
    func pairSensor() throws
    func scan(purpose: SensorScanPurpose) throws
}

public extension SensorPairingProtocol {
    var startedPublisher: AnyPublisher<StartedSensor, Never> { Empty().eraseToAnyPublisher() }
    var errorPublisher: AnyPublisher<Error, Never> { Empty().eraseToAnyPublisher() }

    func pairSensor() throws {
        try scan(purpose: .connect)
    }

    func scan(purpose: SensorScanPurpose) throws {
        switch purpose {
        case .connect:
            try pairSensor()
        case .startOnly:
            throw PairingError.startingNotAllowed
        }
    }
}

public extension SensorPairingInfo {
    /// When the sensor was started, if it was started by this scan or is still in its warm-up
    func warmupStartDate(now: Date = Date()) -> Date? {
        if let startDate { return startDate }
        guard let sensorData, sensorData.state == .starting else { return nil }
        return now.addingTimeInterval(-60 * TimeInterval(sensorData.minutesSinceStart))
    }
}
