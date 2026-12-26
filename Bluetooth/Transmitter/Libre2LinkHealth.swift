//
//  Libre2LinkHealth.swift
//  LibreTransmitter
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import CoreBluetooth
import Foundation

/// How a connection ended, from the error CoreBluetooth gave with the disconnection
enum Libre2Disconnection: Equatable {
    /// Without an error: this app ended it, at the user's request or the watchdog's
    case local
    /// The sensor ended it or went out of reach, as a Libre 2 sensor routinely does, as in CGMBLEKit
    case routine
    case failure

    init(error: Error?) {
        guard let error else {
            self = .local
            return
        }
        let nsError = error as NSError
        guard nsError.domain == CBErrorDomain else {
            self = .failure
            return
        }
        switch CBError.Code(rawValue: nsError.code) {
        case .peripheralDisconnected, .connectionTimeout:
            self = .routine
        default:
            self = .failure
        }
    }
}

/// How the connection to a Libre 2 sensor connected directly is doing: a run of failed connections
/// raises the connection problem alert, as LibreLoop's re-scan alert after repeated failed reconnects,
/// and a connection that goes silent is dropped by the watchdog, as LibreLoop's silence watchdog
/// re-arms a channel that goes quiet, so the usual reconnect starts afresh.
struct Libre2LinkHealth: Equatable {
    /// Failed connections in a row, with no packet in between, before the user is alerted, as in LibreLoop
    static let failuresBeforeAlert = 6

    /// No packet for this long on a connection that gave one: the sensor sends one a minute, in the 1- and
    /// the 5-minute mode alike, so 5 are missed. LibreLoop acts after 150 seconds of its one-a-minute
    /// frames; this waits twice that, still before settings show signal loss at 6 minutes.
    static let silenceThreshold: TimeInterval = .minutes(5)
    /// No first packet this long after the watchdog first saw the connection up, so 3 to 4 minutes after it
    /// was made: a working connection gives its first within a minute, the Gen 2 handshake included. Without
    /// one, enabling notifications failed or the handshake stalled, and only a new connection helps.
    static let firstPacketTimeout: TimeInterval = .minutes(3)
    static let checkInterval: TimeInterval = .minutes(1)
    /// The wait after a watchdog reconnect before the next one, doubling with each one up to the maximum
    static let firstRestartSpacing: TimeInterval = .minutes(15)
    static let maximumRestartSpacing: TimeInterval = .hours(1)
    /// Watchdog reconnects this far apart are no longer one run, so the spacing starts over
    static let restartRunEnd: TimeInterval = .hours(3)

    /// While the last packet came within this long, the sensor's packets wake Loop and the pump need not.
    /// One comes a minute, so this allows 2 to be missed, where CGMBLEKit allows 4.5 minutes for a reading
    /// every 5. It is shorter than `silenceThreshold`, so Loop is told to use the pump's heartbeat before the
    /// watchdog drops a silent connection. Neither happens while iOS has the app suspended: nothing here runs
    /// then, not the watchdog, nor the check that tells Loop, until something wakes the app.
    static let heartbeatFreshness: TimeInterval = .minutes(3)

    /// Whether a packet at `lastPacket` is recent enough at `now` for the sensor to wake Loop. A packet
    /// dated ahead of `now` by more than that (the clock set back) is not.
    static func isFresh(lastPacket: Date?, now: Date) -> Bool {
        guard let lastPacket else {
            return false
        }
        return abs(now.timeIntervalSince(lastPacket)) < heartbeatFreshness
    }

    /// The last packet on the current connection, nil before its first
    private(set) var lastPacket: Date?
    /// When the watchdog first saw the current connection up, nil until then
    private(set) var connectionSeen: Date?
    /// Failed connections since the last packet
    private(set) var failuresWithoutPacket = 0
    private(set) var lastRestart: Date?
    /// Watchdog reconnects in the current run, see `restartRunEnd`
    private(set) var restartsInRun = 0

    mutating func didConnect() {
        lastPacket = nil
        connectionSeen = nil
    }

    /// The watchdog saw the connection up at `now`. A connection restored by iOS is seen without `didConnect`.
    mutating func sawConnection(at now: Date) {
        if connectionSeen == nil {
            connectionSeen = now
        }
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

    /// The connection ended. One that gave no packet counts as failed unless the sensor ended it in the
    /// routine way; returns as `didFailToConnect`.
    mutating func didDisconnect(_ ending: Libre2Disconnection = .local) -> Bool {
        defer {
            lastPacket = nil
            connectionSeen = nil
        }
        return lastPacket == nil && ending != .routine ? didFailToConnect() : false
    }

    /// The least time from one watchdog reconnect to the next
    var restartSpacing: TimeInterval {
        let doublings = Double(max(restartsInRun - 1, 0))
        return min(Self.firstRestartSpacing * pow(2, doublings), Self.maximumRestartSpacing)
    }

    /// Whether the watchdog should drop the connection at `now`: packets stopped for `silenceThreshold`, or
    /// none came within `firstPacketTimeout` of it seeing the connection, which leaves a working Gen 2
    /// handshake time to finish.
    func shouldRestart(now: Date) -> Bool {
        if let lastPacket {
            guard now.timeIntervalSince(lastPacket) >= Self.silenceThreshold else {
                return false
            }
        } else {
            guard let connectionSeen, now.timeIntervalSince(connectionSeen) >= Self.firstPacketTimeout else {
                return false
            }
        }
        guard let lastRestart, now.timeIntervalSince(lastRestart) < Self.restartRunEnd else {
            return true
        }
        return now.timeIntervalSince(lastRestart) >= restartSpacing
    }

    /// The watchdog dropped the connection: the disconnection that follows counts as a failed connection
    mutating func didRestart(at now: Date) {
        if let lastRestart, now.timeIntervalSince(lastRestart) >= Self.restartRunEnd {
            restartsInRun = 0
        }
        restartsInRun += 1
        lastRestart = now
        lastPacket = nil
        connectionSeen = nil
    }
}

/// Libre 2 direct: connections ending again and again, as LibreLoop counts its connect-without-stream
/// cycles. A connection usually holds for hours, and out of range it ends once and waits for the sensor,
/// so more than `maxEnds` ends within `window` is a loop: the next connection waits `backoff`, which rests
/// the radio and shows the pattern in the log.
struct Libre2ReconnectLoop: Equatable {
    static let maxEnds = 6
    static let window: TimeInterval = .minutes(10)
    /// Two of the sensor's one-minute packets
    static let backoff: TimeInterval = .minutes(2)

    /// When connections ended or could not be made, within `window`
    private(set) var ends: [Date] = []

    /// A connection ended or could not be made at `now`. Returns how long to wait before connecting again.
    mutating func connectionEnded(at now: Date) -> TimeInterval {
        ends = ends.filter { (0..<Self.window).contains(now.timeIntervalSince($0)) } + [now]
        return ends.count > Self.maxEnds ? Self.backoff : 0
    }
}
