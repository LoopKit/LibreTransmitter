//
//  SensorPairingService+Gen2.swift
//  LibreTransmitter
//
//  NFC side of pairing a Libre 2 "generation 2" sensor. On top of the gen1
//  inputs, gen2 needs two credentials only NFC can provide: the root slot
//  (`keyIndex`) and streamingAuthData (the BLE provisioning).
//
//  The exchange follows Juggluco's Gen2.java (readAuthenticatedFram,
//  enableStreaming); the crypto is in Libre2Gen2.swift (Libre2Gen2NFCExchange).
//  A gen2 sensor refuses the gen1 commands (an unauthenticated A1 21 read and
//  the gen1 0x1E).
//
//  `Libre2Gen2Pairing.pair` is transport-agnostic: CoreNFC's customCommand here,
//  libre2sim's /nfc in SimulatedSensorPairingService, so the two cannot drift.
//
//  Order matters: everything read-only comes first, and enable-streaming (the
//  one command that changes sensor state, handing BLE to this app) is sent
//  last, only once FRAM and the root slot are known good. Every failure is
//  closed: nothing is handed to setup unless all of it succeeded.
//

import Foundation
import CoreNFC
import LoopKit
import os.log

/// What a gen2 NFC pairing yields.
struct Libre2Gen2PairingResult {
    let fram: Data                    // decrypted, 344 bytes, CRCs checked
    let rootSlot: Int                 // stored as Sensor.keyIndex
    let streamingAuthData: Data?      // 10 bytes, nil for .startOnly
    let bleAddress: Data?             // as the sensor sends it (least significant byte first), nil for .startOnly
    let startDate: Date?              // set when this scan started the sensor
    let startedSensor: StartedSensor? // set when this scan started the sensor
}

enum Libre2Gen2Pairing {
    static let framBlocks = 43
    static let blocksPerRequest = 3
    /// Attempts per command, as LibreLink (DefaultNfcRfModuleGen2.tranceiveWithRetries)
    static let attemptsPerCommand = 5

    /// Run the gen2 NFC exchange. `custom` sends ISO 15693 custom command 0xA1
    /// with the given parameters and returns the reply as CoreNFC does.
    static func pair(uid: [UInt8],
                     patchInfo: Data = Data(),
                     purpose: SensorScanPurpose = .connect,
                     currentUID: Data? = nil,
                     userDefaults: UserDefaults = .standard,
                     startingAllowed: Bool = Features.allowsStartingSensors,
                     now: () -> Date = Date.init,
                     keyStore: Libre2Gen2KeyStore = Libre2Gen2RootKeyStore(),
                     log: ((String, DeviceLogEntryType) -> Void)? = nil,
                     custom: (Data) async throws -> Data) async throws -> Libre2Gen2PairingResult {
        // Each command is retried on its own, as LibreLink does, so one
        // dropped exchange in the 20 needed does not fail the pairing.
        func send(_ parameters: [UInt8]) async throws -> [UInt8] {
            var attempt = 1
            while true {
                do {
                    return [UInt8](try await custom(Data(parameters)))
                } catch {
                    guard attempt < attemptsPerCommand, !Task.isCancelled else { throw error }
                    attempt += 1
                }
            }
        }

        do {
            try await keyStore.prepare()
        } catch Libre2Gen2RootKeys.KeysError.digestMismatch {
            throw PairingError.gen2KeysRejected
        } catch {
            throw PairingError.gen2KeysUnavailable
        }

        // Root slot: A1 22, the u16 at raw[3..4], CoreNFC [2..3].
        let slotReply = try await send([Libre2Gen2.cmdReadRootSlot])
        guard slotReply.count >= 4 else {
            throw Libre2Gen2.Libre2Gen2Error("root slot reply of \(slotReply.count) bytes")
        }
        let rootSlot = Int(slotReply[2]) | (Int(slotReply[3]) << 8)
        guard let credential = keyStore.credential(forIndex: rootSlot) else {
            throw PairingError.gen2CredentialsUnavailable
        }
        log?("generation 2 root slot \(rootSlot)", .connection)

        // FRAM: an authenticated 0x1F, then encrypted A1 21 reads.
        let framExchange = try Libre2Gen2NFCExchange(uid: uid, credential: credential)
        let framRequest = try framExchange.request(challenge: try await send([Libre2Gen2.cmdReadChallenge]),
                                                   command: Libre2Gen2.cmdAuthenticateFRAMRead)
        let dataKey = try framExchange.dataKey(reply: try await send(framRequest))
        var fram = [UInt8]()
        for first in stride(from: 0, to: framBlocks, by: blocksPerRequest) {
            let count = min(blocksPerRequest, framBlocks - first)
            let reply = try await send([Libre2Gen2.cmdReadBlocks, UInt8(first), UInt8(count - 1)])
            let h = Libre2Gen2.nfcReplyHeaderLength
            guard reply.count == h + count * 8 else {
                throw Libre2Gen2.Libre2Gen2Error("A1 21 block \(first): reply of \(reply.count) bytes")
            }
            fram += try framExchange.decryptBlocks(dataKey: dataKey, firstBlock: first, encrypted: Array(reply[h...]))
        }

        // Decide after reading memory and before sending anything that changes the sensor (0x1E or 0x1B).
        let uidData = Data(uid)
        let sensorData = SensorData(bytes: fram)
        let memoryIsValid = sensorData?.hasValidCRCs == true
        let state = sensorData?.state ?? .unknown
        log?("generation 2 sensor \(uidData.hexEncodedString()) state \(state.description), memory valid: \(memoryIsValid)", .connection)

        let decision = SensorScanPlan.decide(
            purpose: purpose,
            uid: uidData,
            patchInfo: patchInfo,
            memoryIsValid: memoryIsValid,
            state: state,
            currentUID: currentUID,
            startedSensor: userDefaults.startedSensor,
            startingAllowed: startingAllowed,
            now: now()
        )
        log?("generation 2 scan decision for \(purpose.rawValue): \(decision)", .connection)

        if memoryIsValid, state == .starting || state == .ready,
           decision != .stop(.unreadable), decision != .stop(.unsupported) {
            SensorScanPlan.confirmStartedSensorIfNeeded(uid: uidData, in: userDefaults, log: log)
        }

        func enableStreaming() async throws -> (streamingAuthData: Data, bleAddress: Data) {
            let streamExchange = try Libre2Gen2NFCExchange(uid: uid, credential: credential)
            let challenge = try await send([Libre2Gen2.cmdReadChallenge])
            let streamRequest = try streamExchange.request(challenge: challenge, command: Libre2Gen2.cmdEnableStreaming)
            let payload: [UInt8]
            do {
                payload = try streamExchange.commandReply(try await send(streamRequest), payloadCount: 9)
            } catch {
                log?("generation 2 enable streaming failed: \(error.localizedDescription)", .error)
                throw PairingError.streamingNotEnabled
            }
            let bleAddress = Data(payload[0..<6])
            let mac = Data(bleAddress.reversed()).hexEncodedString().uppercased()
            log?("generation 2 streaming enabled, MAC address \(mac.formattedMacAddress)", .connection)
            return (Data(streamExchange.streamingAuthData(enableStreamingPayload: payload)), bleAddress)
        }

        func activate(maxWearMinutes: Int) async throws -> StartedSensor {
            let activateExchange = try Libre2Gen2NFCExchange(uid: uid, credential: credential)
            let challenge = try await send([Libre2Gen2.cmdReadChallenge])
            let activateRequest = try activateExchange.request(challenge: challenge, command: Libre2Gen2.cmdActivate)

            let startDate = now()
            let pending = StartedSensor(
                uid: uidData,
                patchInfo: patchInfo,
                serial: SensorScanPlan.serialNumber(uid: uidData, patchInfo: patchInfo),
                maxWearMinutes: maxWearMinutes,
                startDate: startDate,
                status: .startSent
            )
            // Persist intent before sending 0x1B so a lost reply leaves the sensor marked uncertain.
            userDefaults.startedSensor = pending
            log?("starting generation 2 sensor \(uidData.hexEncodedString())", .connection)

            // Send 0x1B once, never through the retrying `send`.
            do {
                let activateReply = [UInt8](try await custom(Data(activateRequest)))
                _ = try activateExchange.commandReply(activateReply, payloadCount: Libre2Gen2.activationPayloadCount)
            } catch {
                log?("generation 2 start command failed or reply invalid: \(error.localizedDescription)", .error)
                throw PairingError.startUncertain
            }

            var confirmed = pending
            confirmed.status = .started
            userDefaults.startedSensor = confirmed
            log?("generation 2 sensor \(uidData.hexEncodedString()) started", .connection)
            return confirmed
        }

        switch decision {
        case .stop(let problem):
            throw SensorScanPlan.pairingError(for: problem, patchInfo: patchInfo, framCount: fram.count, memoryIsValid: memoryIsValid)

        case .pair:
            let stream = try await enableStreaming()
            return Libre2Gen2PairingResult(fram: Data(fram), rootSlot: rootSlot,
                                           streamingAuthData: stream.streamingAuthData,
                                           bleAddress: stream.bleAddress,
                                           startDate: nil, startedSensor: nil)

        case .startAndPair:
            guard let sensorData else { throw PairingError.noSensorData }
            // LibreLink's order: 0x1E first, and only if its reply is valid, 0x1B.
            let stream = try await enableStreaming()
            let started = try await activate(maxWearMinutes: sensorData.maxMinutesWearTime)
            return Libre2Gen2PairingResult(fram: Data(fram), rootSlot: rootSlot,
                                           streamingAuthData: stream.streamingAuthData,
                                           bleAddress: stream.bleAddress,
                                           startDate: started.startDate, startedSensor: started)

        case .confirm:
            guard let sensorData else { throw PairingError.noSensorData }
            let started = SensorScanPlan.rememberRunningSensor(uid: uidData, patchInfo: patchInfo, sensorData: sensorData, now: now(), in: userDefaults)
            return Libre2Gen2PairingResult(fram: Data(fram), rootSlot: rootSlot,
                                           streamingAuthData: nil, bleAddress: nil,
                                           startDate: started.startDate, startedSensor: started)

        case .start:
            guard let sensorData else { throw PairingError.noSensorData }
            let started = try await activate(maxWearMinutes: sensorData.maxMinutesWearTime)
            return Libre2Gen2PairingResult(fram: Data(fram), rootSlot: rootSlot,
                                           streamingAuthData: nil, bleAddress: nil,
                                           startDate: started.startDate, startedSensor: started)
        }
    }
}

extension Libre2Gen2PairingResult {
    /// The BLE name, as gen1 derives it from its enable-streaming reply.
    var macAddress: String? {
        bleAddress.map { Data($0.reversed()).hexEncodedString().uppercased() }
    }

    func pairingInfo(sensorUID: Data, patchInfo: Data) -> SensorPairingInfo? {
        guard let streamingAuthData, let macAddress else { return nil }
        return SensorPairingInfo(uuid: sensorUID, patchInfo: patchInfo, fram: fram, streamingEnabled: true,
                                 macAddress: macAddress, keyIndex: rootSlot, streamingAuthData: streamingAuthData,
                                 startDate: startDate)
    }
}

extension SensorPairingService {

    func pairGen2(session: NFCTagReaderSession, tag: NFCISO15693Tag, sensorUID: Data, patchInfo: Data,
                  purpose: SensorScanPurpose = .connect) {
        guard sensorUID.count == Libre2Gen2.uidLength, patchInfo.count == 6 || patchInfo.count == 8 else {
            pairingLog("generation 2: UID of \(sensorUID.count) bytes or patch info of \(patchInfo.count) bytes", type: .error)
            sendError(PairingError.noSensorData)
            session.invalidate(errorMessage: PairingError.noSensorData.localizedDescription)
            return
        }

        Task {
            do {
                let result = try await Libre2Gen2Pairing.pair(
                    uid: [UInt8](sensorUID),
                    patchInfo: patchInfo,
                    purpose: purpose,
                    currentUID: SensorScanPlan.currentSensorUID(in: userDefaults),
                    userDefaults: userDefaults,
                    startingAllowed: Features.allowsStartingSensors,
                    log: { self.pairingLog($0, type: $1) }
                ) { parameters in
                    try await withCheckedThrowingContinuation { continuation in
                        tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA1,
                                          customRequestParameters: parameters) { response, error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else {
                                continuation.resume(returning: response)
                            }
                        }
                    }
                }
                switch purpose {
                case .startOnly:
                    guard let started = result.startedSensor else {
                        throw PairingError.startUncertain
                    }
                    self.sendStarted(started)
                case .connect:
                    guard let info = result.pairingInfo(sensorUID: sensorUID, patchInfo: patchInfo),
                          let macAddress = result.macAddress else {
                        throw PairingError.streamingNotEnabled
                    }
                    self.pairingLog("generation 2 sensor \(sensorUID.hexEncodedString()) \(info.startDate == nil ? "paired" : "started and paired"), root slot \(result.rootSlot), MAC address \(macAddress.formattedMacAddress)")
                    self.sendUpdate(info)
                }
                session.invalidate()
            } catch {
                self.pairingLog("generation 2 pairing failed: \(error.localizedDescription)", type: .error)
                // Only an unknown root slot means the sensor can't be supported; anything
                // else (a dropped NFC exchange, an unexpected reply) is worth a new scan
                let pairingError = error as? PairingError ?? .readInterrupted
                self.sendError(pairingError, from: session)
                session.invalidate(errorMessage: pairingError.localizedDescription)
            }
        }
    }
}
