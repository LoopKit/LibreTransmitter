//
//  Libre2Gen2Credentials.swift
//  LibreTransmitter
//
//  The Gen 2 root keys are not part of this source tree. They are fetched once
//  from a content-addressed location, checked against a pinned SHA-256 and kept
//  in Application Support. A "root slot" (1 or 2) selects a pair of roots; the
//  per-sensor keys are derived from them in `Libre2Gen2.swift`.
//

import CryptoKit
import Foundation

enum Libre2Gen2RootKeys {

    /// The payload is JSON: `{"sensorRoots": [hex, hex], "sessionRoots": [hex, hex]}`,
    /// each root 16 bytes. Slot n uses entry n - 1 of both lists.
    struct Tables: Equatable {
        let sensorRoots: [[UInt8]]
        let sessionRoots: [[UInt8]]

        func credential(rootSlot: Int) -> Libre2Gen2Credential? {
            let i = rootSlot - 1
            guard sensorRoots.indices.contains(i), sessionRoots.indices.contains(i) else { return nil }
            return Libre2Gen2Credential(index: rootSlot, authKey: sensorRoots[i], sessionGeneratorKey: sessionRoots[i])
        }
    }

    enum KeysError: Error, Equatable {
        case notPublished
        case digestMismatch
        case malformed
    }

    /// Arweave data item that holds the payload. While empty, loading fails closed.
    nonisolated(unsafe) static var transactionID = "N_77okRUfcI3lHxWJ0B3Zu1f5HMXTdIyl4TlvQ27xD8"
    /// Any gateway is safe: a payload whose digest doesn't match is rejected.
    nonisolated(unsafe) static var gateways = ["https://arweave.net", "https://vilenarios.com", "https://ardrive.net"]
    nonisolated(unsafe) static var expectedPayloadSHA256 = "ff4cb20f77a1e37346996a6a6b2f059f1a7c3bcebab9aa0acf499c24ed000c5b"
    nonisolated(unsafe) static var fetch: @Sendable (URL) async throws -> Data = { url in
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        return data
    }
    nonisolated(unsafe) static var cacheURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LibreTransmitter", isDirectory: true)
        .appendingPathComponent("gen2-root-keys-v1.json")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed: Tables?
    nonisolated(unsafe) private static var inFlight: Task<Void, Error>?

    /// The installed tables, read from the cache when nothing is installed yet.
    static func current() -> Tables? {
        lock.withLock {
            if installed == nil, let saved = try? Data(contentsOf: cacheURL) {
                installed = try? validated(saved)
            }
            return installed
        }
    }

    /// Install a payload whose SHA-256 matches the pinned digest.
    static func install(payload: Data) throws {
        let tables = try validated(payload)
        lock.withLock { installed = tables }
    }

    /// Make the keys available: from the cache, or else downloaded once. Concurrent
    /// callers share one attempt.
    static func ensureInstalled() async throws {
        if current() != nil { return }
        let task: Task<Void, Error> = lock.withLock {
            if let inFlight { return inFlight }
            let task = Task {
                defer { lock.withLock { inFlight = nil } }
                try await download()
            }
            inFlight = task
            return task
        }
        try await task.value
    }

    static func reset() {
        lock.withLock {
            installed = nil
            inFlight = nil
        }
    }

    private static func download() async throws {
        guard !transactionID.isEmpty else { throw KeysError.notPublished }
        var lastError: Error = URLError(.badURL)
        var sawMismatch = false
        for gateway in gateways {
            guard let url = URL(string: "\(gateway)/\(transactionID)") else { continue }
            do {
                let data = try await fetch(url)
                try install(payload: data)
                // Caching is best effort: the keys are installed either way, and are fetched again next run if this fails.
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
                return
            } catch {
                if let keysError = error as? KeysError, keysError == .digestMismatch { sawMismatch = true }
                lastError = error
            }
        }
        throw sawMismatch ? KeysError.digestMismatch : lastError
    }

    private static func validated(_ payload: Data) throws -> Tables {
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedPayloadSHA256 else { throw KeysError.digestMismatch }
        struct Raw: Decodable { let sensorRoots: [String]; let sessionRoots: [String] }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: payload) else { throw KeysError.malformed }
        let sensor = raw.sensorRoots.compactMap(bytes), session = raw.sessionRoots.compactMap(bytes)
        guard !sensor.isEmpty, sensor.count == raw.sensorRoots.count,
              session.count == raw.sessionRoots.count, sensor.count == session.count else {
            throw KeysError.malformed
        }
        return Tables(sensorRoots: sensor, sessionRoots: session)
    }

    private static func bytes(_ hex: String) -> [UInt8]? {
        guard hex.count == 32 else { return nil }
        var out = [UInt8](), index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}

/// The keystore backed by the runtime root tables. `index` is the root slot (1 or 2).
/// A slot that is out of range, or keys that are not installed, fail closed.
struct Libre2Gen2RootKeyStore: Libre2Gen2KeyStore {
    /// The slot used when a caller has no NFC-read index to offer.
    let defaultRootSlot: Int

    init(defaultRootSlot: Int = 1) {
        self.defaultRootSlot = defaultRootSlot
    }

    func prepare() async throws {
        try await Libre2Gen2RootKeys.ensureInstalled()
    }

    func credential(forIndex index: Int) -> Libre2Gen2Credential? {
        Libre2Gen2RootKeys.current()?.credential(rootSlot: index)
    }

    func defaultCredential() -> Libre2Gen2Credential? {
        credential(forIndex: defaultRootSlot)
    }
}
