//
//  DeviceCommunicationLogStore.swift
//  LibreTransmitter
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation
import LoopKit

/// Keeps the communication log across launches, as LibreLoop's file logger keeps its log: one JSON line
/// per entry in a small file in the app's Application Support directory, left out of backups. Entries
/// come already redacted. Writes go to a serial background queue; the file is trimmed to the newest
/// entries once it holds more than `maxEntries` or `maxBytes`.
public final class DeviceCommunicationLogStore {
    public let fileURL: URL
    let maxEntries: Int
    let maxBytes: Int

    private let queue = DispatchQueue(label: "com.loopkit.libre.communicationLogStore", qos: .utility)
    /// Lines and bytes in the file, known on `queue` once the file has been read
    private var lineCount = 0
    private var byteCount = 0

    private struct Line: Codable {
        var date: Date
        var type: String
        var message: String
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    public init(fileURL: URL, maxEntries: Int = 500, maxBytes: Int = 256 * 1024) {
        self.fileURL = fileURL
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    /// In LibreTransmitter in Application Support; nil when there is no such directory
    public static var standard: DeviceCommunicationLogStore? {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return DeviceCommunicationLogStore(fileURL: directory.appendingPathComponent("LibreTransmitter", isDirectory: true)
                                            .appendingPathComponent("CommunicationLog.jsonl"))
    }

    /// The kept entries, oldest first, at most `maxEntries`. Lines that cannot be read are skipped.
    public func load() -> [(date: Date, type: DeviceLogEntryType, message: String)] {
        queue.sync {
            let lines = readLines()
            lineCount = lines.count
            byteCount = lines.reduce(0) { $0 + $1.count + 1 }
            return lines.suffix(maxEntries).compactMap { data in
                guard let line = try? Self.decoder.decode(Line.self, from: data),
                      let type = DeviceLogEntryType(rawValue: line.type) else {
                    return nil
                }
                return (line.date, type, line.message)
            }
        }
    }

    public func append(_ message: String, type: DeviceLogEntryType, date: Date) {
        guard let data = try? Self.encoder.encode(Line(date: date, type: type.rawValue, message: message)) else {
            return
        }
        queue.async {
            self.write(data)
        }
    }

    public func clear() {
        queue.async {
            try? FileManager.default.removeItem(at: self.fileURL)
            self.lineCount = 0
            self.byteCount = 0
        }
    }

    /// Waits for every write so far, for tests
    func flush() {
        queue.sync {}
    }

    private func readLines() -> [Data] {
        guard let contents = try? Data(contentsOf: fileURL) else {
            return []
        }
        return contents.split(separator: UInt8(ascii: "\n")).map { Data($0) }
    }

    private func write(_ line: Data) {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: fileURL.path) {
            prepareDirectory()
            fileManager.createFile(atPath: fileURL.path, contents: nil)
            excludeFromBackup()
            lineCount = 0
            byteCount = 0
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else {
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line + [UInt8(ascii: "\n")])
        lineCount += 1
        byteCount += line.count + 1
        if lineCount > maxEntries * 2 || byteCount > maxBytes {
            trim()
        }
    }

    /// Keeps the newest entries, at most `maxEntries` and half of `maxBytes`, so trimming is rare
    private func trim() {
        var kept: [Data] = []
        var bytes = 0
        for line in readLines().suffix(maxEntries).reversed() {
            guard bytes + line.count + 1 <= maxBytes / 2 else {
                break
            }
            kept.append(line)
            bytes += line.count + 1
        }
        let contents = kept.reversed().reduce(into: Data()) { $0 += $1 + [UInt8(ascii: "\n")] }
        try? contents.write(to: fileURL, options: .atomic)
        excludeFromBackup()
        lineCount = kept.count
        byteCount = bytes
    }

    private func prepareDirectory() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    private func excludeFromBackup() {
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
