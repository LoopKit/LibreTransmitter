//
//  DeviceCommunicationLogTests.swift
//  LibreTransmitterTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import XCTest
@testable import LibreTransmitter
import LoopKit

class DeviceCommunicationLogTests: XCTestCase {

    func testEntriesAreNewestFirstWithTheirTypeAndDate() {
        let log = DeviceCommunicationLog(capacity: 5)
        XCTAssertEqual(log.entries, [])
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        log.append("first", type: .send, date: date)
        log.append("second", type: .receive, date: date + 60)

        XCTAssertEqual(log.entries.map(\.message), ["second", "first"])
        XCTAssertEqual(log.entries.map(\.type), [.receive, .send])
        XCTAssertEqual(log.entries.map(\.date), [date + 60, date])
    }

    func testOnlyTheNewestEntriesAreKept() {
        let log = DeviceCommunicationLog(capacity: 3)
        for index in 1...7 {
            log.append("\(index)", type: .connection)
        }
        XCTAssertEqual(log.entries.map(\.message), ["7", "6", "5"])
        XCTAssertEqual(Set(log.entries.map(\.id)).count, 3, "ids stay unique after wrapping")

        log.append("8", type: .connection)
        XCTAssertEqual(log.entries.map(\.message), ["8", "7", "6"])
        XCTAssertEqual(DeviceCommunicationLog().capacity, 500)
    }

    func testConcurrentAppendsAreAllKept() {
        let log = DeviceCommunicationLog(capacity: 1_000)
        DispatchQueue.concurrentPerform(iterations: 800) { index in
            log.append("\(index)", type: .receive)
            _ = log.entries
        }
        let entries = log.entries
        XCTAssertEqual(entries.count, 800)
        XCTAssertEqual(Set(entries.map(\.message)).count, 800)
        XCTAssertEqual(entries.map(\.id), entries.map(\.id).sorted(by: >), "newest first")
    }

    func testClearRemovesEveryEntryAndIdsKeepIncreasing() throws {
        let log = DeviceCommunicationLog(capacity: 3)
        for index in 1...5 {
            log.append("\(index)", type: .send)
        }
        let lastId = try XCTUnwrap(log.entries.first?.id)

        log.clear()
        XCTAssertEqual(log.entries, [])

        log.append("6", type: .receive)
        log.append("7", type: .receive)
        XCTAssertEqual(log.entries.map(\.message), ["7", "6"])
        XCTAssertGreaterThan(try XCTUnwrap(log.entries.last?.id), lastId)

        for index in 8...10 {
            log.append("\(index)", type: .receive)
        }
        XCTAssertEqual(log.entries.map(\.message), ["10", "9", "8"], "wraps as before once full again")
    }

    func testConcurrentClearsAndAppendsAreSafe() {
        let log = DeviceCommunicationLog(capacity: 10)
        DispatchQueue.concurrentPerform(iterations: 500) { index in
            if index.isMultiple(of: 7) {
                log.clear()
            } else {
                log.append("\(index)", type: .send)
            }
            _ = log.entries
        }
        let entries = log.entries
        XCTAssertLessThanOrEqual(entries.count, 10)
        XCTAssertEqual(entries.map(\.id), entries.map(\.id).sorted(by: >), "newest first")
    }

    func testRedactionCacheReusesEntriesItHasRedactedWithTheSameIdentifiers() {
        let cache = LogRedactionCache()
        let date = Date(timeIntervalSince1970: 1)
        let first = DeviceCommunicationLogEntry(id: 1, date: date, type: .receive, message: "sensor 0123456789abcdef")
        XCTAssertEqual(cache.redacted([first], identifiers: []).map(\.message), ["sensor ••••ef"])

        // A message with an id it has seen is not redacted again, only new ids are
        let sameId = DeviceCommunicationLogEntry(id: 1, date: date, type: .receive, message: "changed")
        let second = DeviceCommunicationLogEntry(id: 2, date: date, type: .send, message: "mac AA:BB:CC:DD:EE:01")
        let redacted = cache.redacted([second, sameId], identifiers: [])
        XCTAssertEqual(redacted.map(\.message), ["mac ••••01", "sensor ••••ef"])
        XCTAssertEqual(redacted.map(\.id), [2, 1])
        XCTAssertEqual(redacted.map(\.type), [.send, .receive])
    }

    func testRedactionCacheRedactsEverythingAgainWhenTheIdentifiersChange() {
        let cache = LogRedactionCache()
        let entry = DeviceCommunicationLogEntry(id: 1, date: Date(), type: .connection, message: "device MiaoMiao42")
        XCTAssertEqual(cache.redacted([entry], identifiers: []).map(\.message), ["device MiaoMiao42"])
        XCTAssertEqual(cache.redacted([entry], identifiers: ["MiaoMiao42"]).map(\.message), ["device ••••42"])
        XCTAssertEqual(cache.redacted([entry], identifiers: ["MiaoMiao42"]).map(\.message), ["device ••••42"])
    }

    func testRedactionHidesKnownIdentifiersKeepingTheLastTwoCharacters() throws {
        let uid = Data([0x75, 0xce, 0x86, 0x00, 0x00, 0xa0, 0x07, 0xe0])
        let serial = try XCTUnwrap(SensorSerialNumber(withUID: uid, sensorFamily: .libre2)?.serialNumber)
        let redaction = LogRedaction(identifiers: [uid.hexEncodedString(), uid.toDebugString(), serial])

        XCTAssertEqual(redaction.redact("New sensor \(uid.hexEncodedString()) discovered"), "New sensor ••••e0 discovered")
        XCTAssertEqual(redaction.redact("New sensor \(uid.hexEncodedString().uppercased())"), "New sensor ••••E0")
        XCTAssertEqual(redaction.redact("Serial \(serial)."), "Serial ••••\(serial.suffix(2)).")
        // Inside a raw packet
        XCTAssertEqual(redaction.redact("received value: 1, 2, \(uid.toDebugString()), 9"), "received value: 1, 2, ••••24, 9")
        XCTAssertEqual(redaction.redact("command: 0a0b\(uid.hexEncodedString())0c"), "command: 0a0b••••e00c")
    }

    func testRedactionHidesMACAddressesUIDsAndSerialNumbersItWasNotTold() {
        let redaction = LogRedaction(identifiers: [])
        XCTAssertEqual(redaction.redact("Bubble AA:BB:CC:DD:EE:3F found"), "Bubble ••••3F found")
        XCTAssertEqual(redaction.redact("mac aa-bb-cc-dd-ee-ff"), "mac ••••ff")
        XCTAssertEqual(redaction.redact("New sensor 0123456789abcdef discovered"), "New sensor ••••ef discovered")
        XCTAssertEqual(redaction.redact("serial 3MH0012ACDE"), "serial ••••DE")
        // Another sensor nearby, by its Bluetooth name
        XCTAssertEqual(redaction.redact("Found ABBOTT3MH015PCNC4, but it is not the paired sensor, not connecting"),
                       "Found ABBOTT••••C4, but it is not the paired sensor, not connecting")
        XCTAssertEqual(redaction.redact("Connected to abbott3MH015PCNC4"), "Connected to abbott••••C4")
        XCTAssertEqual(redaction.redact("Found ABBOTTS"), "Found ABBOTTS")
    }

    func testRedactionKeepsOrdinaryText() {
        let redaction = LogRedaction(identifiers: ["", "-", "abc"])
        let messages = [
            "Sensor/Transmitter Device change state to: Notifying)",
            "No reading to report to Loop: 16 computed, 15 valid, newest valid 42 s old, filter start none",
            "Sensor error expiredSensor",
            "gen2 writing command: 0a0b0c0d0e0f00112233445566778899aabbccdd",
            "glucose 123 at 1800000000, 12345678901",
            "abc def",
        ]
        for message in messages {
            XCTAssertEqual(redaction.redact(message), message)
        }
    }

    func testRedactedEntryKeepsItsDetails() {
        let entry = DeviceCommunicationLogEntry(id: 3, date: Date(timeIntervalSince1970: 1), type: .error,
                                                message: "sensor 0123456789abcdef")
        let redacted = entry.redacted(by: LogRedaction(identifiers: []))
        XCTAssertEqual(redacted, DeviceCommunicationLogEntry(id: 3, date: Date(timeIntervalSince1970: 1), type: .error,
                                                             message: "sensor ••••ef"))
    }

    func testHexStringIsDecoded() {
        XCTAssertEqual(Data(hexString: "75ce8600"), Data([0x75, 0xce, 0x86, 0x00]))
        XCTAssertEqual(Data(hexString: ""), Data())
        XCTAssertNil(Data(hexString: "75c"))
        XCTAssertNil(Data(hexString: "zz"))
    }
}

class DeviceCommunicationLogStoreTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func store(maxEntries: Int = 500, maxBytes: Int = 256 * 1024) -> DeviceCommunicationLogStore {
        DeviceCommunicationLogStore(fileURL: directory.appendingPathComponent("Log.jsonl"), maxEntries: maxEntries, maxBytes: maxBytes)
    }

    func testTheLogIsKeptAcrossLaunchesAsRedacted() throws {
        let first = store()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let log = DeviceCommunicationLog(capacity: 5, store: first)
        log.append("Connected to A0:B1:C2:D3:E4:F5", type: .connection, date: date)
        log.append("second", type: .error, date: date + 60)
        first.flush()

        let relaunched = DeviceCommunicationLog(capacity: 5, store: store())
        XCTAssertEqual(relaunched.entries.map(\.message), ["second", "Connected to ••••F5"])
        XCTAssertEqual(relaunched.entries.map(\.type), [.error, .connection])
        XCTAssertEqual(relaunched.entries.map(\.date), [date + 60, date])

        let contents = try String(contentsOf: first.fileURL, encoding: .utf8)
        XCTAssertFalse(contents.contains("A0:B1"), "only redacted text is written")
        let values = try first.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testClearRemovesTheKeptLog() {
        let first = store()
        let log = DeviceCommunicationLog(capacity: 5, store: first)
        log.append("first", type: .connection)
        log.clear()
        log.append("after clearing", type: .connection)
        first.flush()

        XCTAssertEqual(DeviceCommunicationLog(capacity: 5, store: store()).entries.map(\.message), ["after clearing"])
    }

    func testTheFileIsTrimmedToTheNewestEntries() throws {
        let first = store(maxEntries: 10)
        for index in 1...25 {
            first.append("\(index)", type: .send, date: Date())
        }
        first.flush()

        let lines = try String(contentsOf: first.fileURL, encoding: .utf8).split(separator: "\n")
        XCTAssertLessThanOrEqual(lines.count, 20)
        XCTAssertEqual(store(maxEntries: 10).load().map(\.message), (16...25).map(String.init))
    }

    func testTheFileStaysUnderItsSizeCap() throws {
        let first = store(maxBytes: 4_096)
        let message = String(repeating: "x", count: 200)
        for _ in 1...100 {
            first.append(message, type: .send, date: Date())
        }
        first.flush()

        let size = try XCTUnwrap(first.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThanOrEqual(size, 4_096)
        XCTAssertFalse(store(maxBytes: 4_096).load().isEmpty)
    }

    func testLinesThatCannotBeReadAreSkipped() throws {
        let first = store()
        first.append("kept", type: .receive, date: Date())
        first.flush()
        let handle = try FileHandle(forWritingTo: first.fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n{\"date\":1,\"type\":\"unknown\",\"message\":\"m\"}\n".utf8))
        try handle.close()

        XCTAssertEqual(store().load().map(\.message), ["kept"])
    }

    func testNoFileMeansAnEmptyLog() {
        XCTAssertEqual(DeviceCommunicationLog(capacity: 5, store: store()).entries, [])
    }

    func testEachAppLifecycleChangeIsLoggedOnce() {
        var transitions = AppLifecycleTransitions()
        XCTAssertTrue(transitions.record(.didEnterBackground))
        XCTAssertFalse(transitions.record(.didEnterBackground))
        XCTAssertTrue(transitions.record(.protectedDataWillBecomeUnavailable))
        XCTAssertFalse(transitions.record(.protectedDataWillBecomeUnavailable))
        XCTAssertTrue(transitions.record(.protectedDataDidBecomeAvailable))
        XCTAssertTrue(transitions.record(.willEnterForeground))
        XCTAssertFalse(transitions.record(.willEnterForeground))
        XCTAssertFalse(transitions.record(.protectedDataDidBecomeAvailable))
        XCTAssertTrue(transitions.record(.didEnterBackground))
    }

    func testAppLifecycleMessagesGiveTheLastReadingsAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AppLifecycleTransitions.message(for: .didEnterBackground, lastReading: now - 200, now: now),
                       "The app went to the background, last reading 3 min ago")
        XCTAssertEqual(AppLifecycleTransitions.message(for: .protectedDataWillBecomeUnavailable, lastReading: nil, now: now),
                       "The phone locked, protected data becomes unavailable, no reading yet")
        XCTAssertEqual(AppLifecycleTransitions.message(for: .willEnterForeground, lastReading: now + 30, now: now),
                       "The app came to the foreground, last reading 0 min ago")
    }
}
