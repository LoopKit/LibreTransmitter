//
//  DataExtensions.swift
//  MiaomiaoClient
//
//  Created by LoopKit Authors on 22/09/2019.
//  Copyright © 2019 LoopKit Authors. All rights reserved.
//

import Foundation

extension Data {
    mutating func resetAllBytes() {
        self = Data()
    }

    // From Stackoverflow, see https://stackoverflow.com/questions/39075043/how-to-convert-data-to-hex-string-in-swift
    private static let hexAlphabet = "0123456789abcdef".unicodeScalars.map { $0 }

    public var hex: String {
        return map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public func hexEncodedString() -> String {
        String(self.reduce(into: "".unicodeScalars, { result, value in
            result.append(Data.hexAlphabet[Int(value / 16)])
            result.append(Data.hexAlphabet[Int(value % 16)])
        }))
    }

    func toDebugString() -> String {
           self.map { "\($0)" }.joined(separator: ", ")
    }

    /// The bytes of `hexString`, two hex digits each, nil if it is not that
    init?(hexString: String) {
        let digits = Array(hexString)
        guard digits.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes = [UInt8]()
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(digits[index...index + 1]), radix: 16) else {
                return nil
            }
            bytes.append(byte)
        }
        self.init(bytes)
    }
}
