//
//  MiaoMiao.swift
//  LibreMonitor
//
//  Created by Uwe Petersen on 02.11.18.
//  Copyright © 2018 Uwe Petersen. All rights reserved.
//

import Foundation

public struct LibreTransmitterMetadata: CustomStringConvertible {
    // hardware number
    public let hardware: String?
    // software number
    public let firmware: String?
    // battery level, percentage between 0 % and 100 %
    public let battery: Int?
    // battery level String
    public let batteryString: String

    public let macAddress: String?

    public let name: String

    public let patchInfo: Data?
    public let uid: [UInt8]?

    init(hardware: String?, firmware: String?, battery: Int?, name: String, macAddress: String?, patchInfo: Data?, uid: [UInt8]?) {
        self.hardware = hardware
        self.firmware = firmware
        self.battery = battery
        let batteryString = battery == nil ? "-" : "\(battery!)"
        self.batteryString = batteryString
        self.macAddress = macAddress
        self.name = name
        self.patchInfo = patchInfo
        self.uid = uid
    }

    public var description: String {
        "Transmitter: \(name), Hardware: \(String(describing: hardware)), firmware: \(String(describing: firmware))" +
        "battery: \(batteryString), macAddress: \(String(describing: macAddress)), patchInfo: \(String(describing: patchInfo)), uid: \(String(describing: uid))"
    }

    public func sensorType() -> SensorType? {
        guard let patchInfo else { return nil }
        return SensorType(patchInfo: patchInfo)
    }

    public func sensorRegion() -> SensorRegion? {
        guard let patchInfo else { return nil }
        return SensorRegion(patchInfo: patchInfo)
    }
}

extension String {
    /// Twelve hex digits as a MAC address, "AABBCCDDEEFF" as "AA:BB:CC:DD:EE:FF". Anything else,
    /// including an address that already has separators, is returned unchanged.
    var formattedMacAddress: String {
        guard count == 12, allSatisfy(\.isHexDigit) else {
            return self
        }
        let digits = Array(uppercased())
        return stride(from: 0, to: 12, by: 2).map { String(digits[$0...$0 + 1]) }.joined(separator: ":")
    }

    // https://stackoverflow.com/questions/39677330/how-does-string-substring-work-in-swift
    // usage
    // let s = "hello"
    // s[0..<3] // "hel"
    // s[3..<s.count] // "lo"
    subscript(_ range: CountableRange<Int>) -> String {
        let idx1 = index(startIndex, offsetBy: max(0, range.lowerBound))
        let idx2 = index(startIndex, offsetBy: min(self.count, range.upperBound))
        return String(self[idx1..<idx2])
    }

    func hexadecimal() -> Data? {
        var data = Data(capacity: count / 2)
        // swiftlint:disable:next force_try
        let regex = try! NSRegularExpression(pattern: "[0-9a-f]{1,2}", options: .caseInsensitive)
        regex.enumerateMatches(in: self, range: NSRange(startIndex..., in: self)) { match, _, _ in
            let byteString = (self as NSString).substring(with: match!.range)
            let num = UInt8(byteString, radix: 16)!
            data.append(num)
        }

        guard data.count > 0 else { return nil }

        return data
    }
}

/// The region a sensor was made for, from byte 3 of its patch info.
public enum SensorRegion: Int, CustomStringConvertible {
    case european           = 1
    case usa                = 2
    case australianCanadian = 4
    case easternRestOfWorld = 8

    /// `nil` for a 24-byte patch info (Libre 3 and later lay it out differently), a short one,
    /// or a region byte that isn't one of the known values.
    public init?(patchInfo: Data) {
        guard patchInfo.count >= 4, patchInfo.count != 24 else {
            return nil
        }
        self.init(rawValue: Int(patchInfo[3]))
    }

    public var description: String {
        switch self {
        case .european:           return "European"
        case .usa:                return "USA"
        case .australianCanadian: return "Australia / Canada"
        case .easternRestOfWorld: return "Eastern / rest of world"
        }
    }
}

public enum SensorFamily: Int, CustomStringConvertible {
    case libre      = 0
    case librePro   = 1
    case libre2     = 3
    case libreSense = 7

    public var description: String {
        switch self {
        case .libre:      return "Libre"
        case .librePro:   return "Libre Pro"
        case .libre2:     return "Libre 2"
        case .libreSense: return "Libre Sense"
        }
    }
}

public enum SensorType: String, CustomStringConvertible {
    case libre1       = "Libre 1"
    case libreUS14day = "Libre US 14d"
    case libreProH    = "Libre Pro/H"
    case libre2       = "Libre 2"
    case libre2US     = "Libre 2 US"
    case libre2CA     = "Libre 2 CA"
    case libre2Gen2   = "Libre 2 Gen 2"
    case libreSense   = "Libre Sense"
    case libre3       = "Libre 3"
    case dexcomOne    = "Dexcom ONE"
    case dexcomG7     = "Dexcom G7"
    case unknown      = "Libre"

    public init(patchInfo: Data) {
        // Every first-generation Libre 2 (family 3, security version below 9) is decrypted the
        // same way, whatever its first byte or region, so it is read from byte 2 alone. Pairing
        // checks the decrypted FRAM's CRCs, which would catch a batch that needs something else.
        if patchInfo.count != 24 && Self.isFirstGenerationLibre2(patchInfo) {
            self = .libre2
            return
        }
        // A generation 2 Libre 2 (family 3, security version 9 or more) pairs through Libre2Gen2
        // and must not be decrypted as a first-generation one. Whatever its first byte or
        // region, it is a Gen 2; the region byte only names the US and CA ones.
        if patchInfo.count != 24 && Self.isGeneration2Libre2(patchInfo) {
            self = patchInfo[3] == 0x02 ? .libre2US : patchInfo[3] == 0x04 ? .libre2CA : .libre2Gen2
            return
        }
        switch patchInfo[0] {
        case 0xDF, 0xA2: self = .libre1
        case 0xE5, 0xE6: self = .libreUS14day
        case 0x70: self = .libreProH
        case 0xC5, 0x9D, 0xC6, 0x7F, 0x84: self = .libre2
        case 0x76: self = patchInfo[3] == 0x02 ? .libre2US : patchInfo[3] == 0x04 ? .libre2CA : patchInfo[2] >> 4 == 7 ? .libreSense : .unknown
        default:
            if patchInfo.count == 24 {
                self = .libre3
            } else if patchInfo.count >= 4 && patchInfo[2] >> 4 == 7 {
                // Libre Sense (family 7), whatever its first byte
                self = .libreSense
            } else {
                self = .unknown
            }
        }
    }

    /// Libre 2 family (3) with a security version of generation 2 (9 or more)
    static func isGeneration2Libre2(_ patchInfo: Data) -> Bool {
        guard patchInfo.count >= 4 else {
            return false
        }
        return patchInfo[2] >> 4 == 3 && patchInfo[2] & 0x0F >= 9
    }

    /// Libre 2 family (3) with a first-generation security version (below 9), in any region.
    /// Patch info can be 6 or 8 bytes; only byte 2 is read.
    static func isFirstGenerationLibre2(_ patchInfo: Data) -> Bool {
        guard patchInfo.count >= 4 else {
            return false
        }
        return patchInfo[2] >> 4 == 3 && patchInfo[2] & 0x0F < 9
    }

    public var description: String { self.rawValue }
}
