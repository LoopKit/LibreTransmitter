//
//  DeviceCommunicationLog.swift
//  LibreTransmitter
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation
import LoopKit

/// A message the manager logged to Loop's device log, kept for the communication log in settings
public struct DeviceCommunicationLogEntry: Identifiable, Equatable {
    /// Increases with each entry
    public let id: Int
    public let date: Date
    public let type: DeviceLogEntryType
    public let message: String
}

/// The most recent `capacity` device communication messages, kept across launches in `store` when there
/// is one. Safe to use from any thread.
public final class DeviceCommunicationLog {
    public let capacity: Int
    private let store: DeviceCommunicationLogStore?

    private struct Storage {
        var entries: [DeviceCommunicationLogEntry] = []
        /// The oldest entry's index once full, where the next entry goes
        var oldest = 0
        var nextId = 0
    }

    private let storage = Locked(Storage())
    private let lastRedaction = Locked<(identifiers: Set<String>, redaction: LogRedaction)?>(nil)

    /// Starts with the entries `store` kept, which were redacted when they were added
    public init(capacity: Int = 500, store: DeviceCommunicationLogStore? = nil) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.store = store
        for entry in store?.load().suffix(capacity) ?? [] {
            insert(entry.message, type: entry.type, date: entry.date)
        }
    }

    /// Adds `message` with `identifiers`, and anything shaped like one, hidden: identifiers known now may
    /// be gone when the log is shown, after a sensor change say. Returns the message as kept.
    @discardableResult
    public func append(_ message: String, type: DeviceLogEntryType, date: Date = Date(), identifiers: [String] = []) -> String {
        let message = redaction(for: identifiers).redact(message)
        insert(message, type: type, date: date)
        store?.append(message, type: type, date: date)
        return message
    }

    private func insert(_ message: String, type: DeviceLogEntryType, date: Date) {
        storage.mutate { storage in
            let entry = DeviceCommunicationLogEntry(id: storage.nextId, date: date, type: type, message: message)
            storage.nextId += 1
            if storage.entries.count < capacity {
                storage.entries.append(entry)
            } else {
                storage.entries[storage.oldest] = entry
                storage.oldest = (storage.oldest + 1) % capacity
            }
        }
    }

    /// Newest first
    public var entries: [DeviceCommunicationLogEntry] {
        let storage = storage.value
        return (storage.entries[storage.oldest...] + storage.entries[..<storage.oldest]).reversed()
    }

    /// Removes every entry, the kept ones too. Later entries keep getting new ids, so an id never refers to
    /// two messages.
    public func clear() {
        storage.mutate { storage in
            storage.entries.removeAll()
            storage.oldest = 0
        }
        store?.clear()
    }

    /// Reuses the last redaction while the identifiers stay the same, which they mostly do
    private func redaction(for identifiers: [String]) -> LogRedaction {
        let identifierSet = Set(identifiers)
        if let last = lastRedaction.value, last.identifiers == identifierSet {
            return last.redaction
        }
        let redaction = LogRedaction(identifiers: identifiers)
        lastRedaction.value = (identifierSet, redaction)
        return redaction
    }
}

extension DeviceCommunicationLogEntry {
    public func redacted(by redaction: LogRedaction) -> DeviceCommunicationLogEntry {
        DeviceCommunicationLogEntry(id: id, date: date, type: type, message: redaction.redact(message))
    }
}

/// Redacts log entries, reusing earlier results by entry id so a refresh only redacts new entries.
/// Safe to use from any thread.
public final class LogRedactionCache {
    private struct State {
        var identifiers: Set<String> = []
        var messages: [Int: String] = [:]
    }

    private let state = Locked(State())

    public init() {}

    /// `entries` redacted with `identifiers`. Changing the identifiers redacts every entry again.
    public func redacted(_ entries: [DeviceCommunicationLogEntry], identifiers: [String]) -> [DeviceCommunicationLogEntry] {
        let identifierSet = Set(identifiers)
        let previous = state.value
        let cached = previous.identifiers == identifierSet ? previous.messages : [:]
        lazy var redaction = LogRedaction(identifiers: identifiers)
        var messages: [Int: String] = [:]
        var result: [DeviceCommunicationLogEntry] = []
        result.reserveCapacity(entries.count)
        for entry in entries {
            let message = cached[entry.id] ?? redaction.redact(entry.message)
            messages[entry.id] = message
            result.append(DeviceCommunicationLogEntry(id: entry.id, date: entry.date, type: entry.type, message: message))
        }
        state.value = State(identifiers: identifierSet, messages: messages)
        return result
    }
}

/// Hides sensor and transmitter identifiers in log text, keeping their last 2 characters
public struct LogRedaction {
    private static let patterns: [NSRegularExpression] = [
        // MAC address, with colons or dashes
        #"(?<![0-9A-Fa-f:-])(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:-])"#,
        // Sensor UID: 8 bytes in hex
        #"(?<![0-9A-Fa-f])[0-9A-Fa-f]{16}(?![0-9A-Fa-f])"#,
        // Libre serial number: a family digit and 10 characters of its alphabet, with a letter, alone or
        // in a Libre 2 sensor's Bluetooth name, ABBOTT<serial number>, which keeps the ABBOTT
        #"(?:(?<![0-9A-Za-z])|(?<=[Aa][Bb][Bb][Oo][Tt][Tt]))(?=[0-9]*[A-Z])[0-9][0-9ACDEFGHJ-NP-RT-Z]{10}(?![0-9A-Za-z])"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    private let regexes: [NSRegularExpression]

    /// Hides each of `identifiers` anywhere in the text, ignoring case, and anything shaped like a MAC
    /// address, a sensor UID or a serial number. Identifiers shorter than 6 characters are ignored.
    public init(identifiers: [String]) {
        // Longest first, so an identifier containing another is hidden whole
        let identifiers = Set(identifiers.filter { $0.count >= 6 }).sorted { $0.count > $1.count }
        regexes = identifiers.map {
            try! NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: $0), options: .caseInsensitive)
        } + Self.patterns
    }

    /// `text` with each identifier replaced by "••••" and its last 2 characters
    public func redact(_ text: String) -> String {
        regexes.reduce(text) { Self.masking($1, in: $0) }
    }

    static func masked(_ identifier: Substring) -> String {
        "••••" + identifier.suffix(2)
    }

    private static func masking(_ regex: NSRegularExpression, in text: String) -> String {
        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: masked(result[range]))
        }
        return result
    }
}

/// App lifecycle and protected-data changes for the communication log, each change once: iOS may post one
/// again (another scene going to the background), which says nothing new
struct AppLifecycleTransitions {
    enum Event: Equatable {
        case didEnterBackground
        case willEnterForeground
        case protectedDataWillBecomeUnavailable
        case protectedDataDidBecomeAvailable
    }

    private var inBackground: Bool?
    private var protectedDataAvailable: Bool?

    /// Records `event`; returns whether it changed what was known
    mutating func record(_ event: Event) -> Bool {
        switch event {
        case .didEnterBackground:
            return Self.update(&inBackground, to: true)
        case .willEnterForeground:
            return Self.update(&inBackground, to: false)
        case .protectedDataWillBecomeUnavailable:
            return Self.update(&protectedDataAvailable, to: false)
        case .protectedDataDidBecomeAvailable:
            return Self.update(&protectedDataAvailable, to: true)
        }
    }

    private static func update(_ value: inout Bool?, to newValue: Bool) -> Bool {
        defer { value = newValue }
        return value != newValue
    }

    /// With the age of the last reading, which tells whether readings stopped around the change
    static func message(for event: Event, lastReading: Date?, now: Date) -> String {
        let change: String
        switch event {
        case .didEnterBackground:
            change = "The app went to the background"
        case .willEnterForeground:
            change = "The app came to the foreground"
        case .protectedDataWillBecomeUnavailable:
            change = "The phone locked, protected data becomes unavailable"
        case .protectedDataDidBecomeAvailable:
            change = "The phone unlocked, protected data is available"
        }
        guard let lastReading else {
            return "\(change), no reading yet"
        }
        return "\(change), last reading \(max(Int(now.timeIntervalSince(lastReading) / 60), 0)) min ago"
    }
}
