//
//  Libre2LinkHealth.swift
//  LibreTransmitter
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import Foundation

/// How the connection to a Libre 2 sensor connected directly is doing: a run of failed connections
/// raises the connection problem alert, as LibreLoop's re-scan alert after repeated failed reconnects.
struct Libre2LinkHealth: Equatable {
    /// Failed connections in a row, with no packet in between, before the user is alerted, as in LibreLoop
    static let failuresBeforeAlert = 6

    /// The last packet on the current connection, nil before its first
    private(set) var lastPacket: Date?
    /// Failed connections since the last packet
    private(set) var failuresWithoutPacket = 0

    mutating func didConnect() {
        lastPacket = nil
    }

    mutating func didReceivePacket(at now: Date) {
        lastPacket = now
        failuresWithoutPacket = 0
    }

    /// A connection attempt failed. Returns whether this failure reaches the alert threshold, once per run.
    mutating func didFailToConnect() -> Bool {
        failuresWithoutPacket += 1
        return failuresWithoutPacket == Self.failuresBeforeAlert
    }

    /// The connection ended. One that gave no packet counts as failed; returns as `didFailToConnect`.
    mutating func didDisconnect() -> Bool {
        defer { lastPacket = nil }
        return lastPacket == nil ? didFailToConnect() : false
    }
}
