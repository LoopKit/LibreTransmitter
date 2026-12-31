//
//  SensorPairingService.swift
//  LibreDirect
//
//  Created by Reimar Metzen on 06.07.21.
//

import Foundation
import Combine
import CoreNFC
import LoopKit
import OSLog

public enum PairingError: Error, Equatable {
    case noTagInfo
    case noSensorData
    /// The sensor's patch info, shown so that users can report it: a new Libre 2 batch
    /// can report a first byte we don't know yet.
    case wrongSensorType(patchInfo: Data)
    case decryptionError
    case noPatchInfo
    case nfcNotSupported
    case gen2CredentialsUnavailable
    case gen2KeysUnavailable
    case gen2KeysRejected
    case readInterrupted
    case startUncertain
    case sensorEnded
    case currentSensorScanned
    case startingNotAllowed
    case streamingNotEnabled
}

extension PairingError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noTagInfo:
            return LocalizedString("Could not get tag info", comment: "error description for PairingError.noTagInfo")
        case .noSensorData:
            return LocalizedString("Could not get sensor data", comment: "error description for PairingError.noSensorData")
        case .wrongSensorType(let patchInfo):
            let message = LocalizedString("Wrong sensor type detected", comment: "error description for PairingError.wrongSensorType")
            return "\(message) (patch info: \(patchInfo.hexEncodedString().uppercased()))"
        case .decryptionError:
            return LocalizedString("Could not decrypt sensor contents", comment: "error description for PairingError.decryptionError")
        case .noPatchInfo:
            return LocalizedString("Could not get patch info", comment: "error description for PairingError.noPatchInfo")
        case .nfcNotSupported:
            return LocalizedString("Phone NFC not supported!", comment: "error description for PairingError.nfcNotSupported")
        case .gen2CredentialsUnavailable:
            return LocalizedString("Could not read streaming credentials from this sensor", comment: "error description for PairingError.gen2CredentialsUnavailable")
        case .gen2KeysUnavailable:
            return LocalizedString("Libre 2 Gen 2 keys not downloaded", comment: "error description for PairingError.gen2KeysUnavailable")
        case .gen2KeysRejected:
            return LocalizedString("The downloaded Libre 2 Gen 2 keys failed their integrity check", comment: "error description for PairingError.gen2KeysRejected")
        case .readInterrupted:
            return LocalizedString("The sensor scan was interrupted", comment: "error description for PairingError.readInterrupted")
        case .startUncertain:
            return LocalizedString("Could not confirm that the sensor started", comment: "error description for PairingError.startUncertain")
        case .sensorEnded:
            return LocalizedString("This sensor has ended", comment: "error description for PairingError.sensorEnded")
        case .currentSensorScanned:
            return LocalizedString("This is the sensor you are currently using", comment: "error description for PairingError.currentSensorScanned")
        case .startingNotAllowed:
            return LocalizedString("This build cannot start a new sensor", comment: "error description for PairingError.startingNotAllowed")
        case .streamingNotEnabled:
            return LocalizedString("Could not turn on Bluetooth on this sensor", comment: "error description for PairingError.streamingNotEnabled")
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .nfcNotSupported:
            return LocalizedString("Your phone or app is not enabled for NFC communications, which is needed to pair to libre2 sensors", comment: "Recovery suggestion for PairingError.nfcNotSupported")
        case .gen2CredentialsUnavailable:
            return LocalizedString("This sensor uses a newer security generation that is not fully supported yet", comment: "Recovery suggestion for PairingError.gen2CredentialsUnavailable")
        case .gen2KeysUnavailable:
            return LocalizedString("This phone needs to download the Libre 2 Gen 2 keys once before it can pair this sensor. Connect to Wi-Fi or cellular data and scan again. Your sensor is not affected.", comment: "Recovery suggestion for PairingError.gen2KeysUnavailable")
        case .gen2KeysRejected:
            return LocalizedString("Nothing was installed. Try again on a different network, and report it if it keeps failing", comment: "Recovery suggestion for PairingError.gen2KeysRejected")
        case .readInterrupted:
            return LocalizedString("Hold the top of your phone still against the sensor until the scan finishes, and try again", comment: "Recovery suggestion for PairingError.readInterrupted")
        case .startUncertain:
            return LocalizedString("Scan the same sensor again to check. It will not be started twice.", comment: "Recovery suggestion for PairingError.startUncertain")
        case .streamingNotEnabled:
            return LocalizedString("Hold the top of your phone still against the sensor and try again", comment: "Recovery suggestion for PairingError.streamingNotEnabled")
        default:
            return nil
        }
    }
}

/// What a gen1 NFC scan yields.
struct Libre2Gen1ScanResult {
    let fram: Data                    // decrypted, 344 bytes, CRCs checked
    let macAddress: String?           // nil for .startOnly
    let startDate: Date?              // set when this scan started the sensor
    let startedSensor: StartedSensor? // set when this scan started the sensor

    func pairingInfo(sensorUID: Data, patchInfo: Data) -> SensorPairingInfo? {
        guard let macAddress else { return nil }
        return SensorPairingInfo(uuid: sensorUID, patchInfo: patchInfo, fram: fram, streamingEnabled: true,
                                 macAddress: macAddress, startDate: startDate)
    }
}

enum Libre2Gen1Pairing {
    static let framBlocks = 43
    static let blocksPerRequest = 3
    static let unlockCode: UInt32 = 42

    static func enableStreamingCommand(unlockCode: UInt32 = unlockCode, patchInfo: Data, sensorUID: Data) -> (code: UInt8, parameters: Data) {
        let patchInfo = Data(patchInfo)
        let b: [UInt8] = [
            UInt8(unlockCode & 0xFF),
            UInt8((unlockCode >> 8) & 0xFF),
            UInt8((unlockCode >> 16) & 0xFF),
            UInt8((unlockCode >> 24) & 0xFF)
        ]
        let y = UInt16(patchInfo[4...5]) ^ UInt16(b[1], b[0])
        let d = Libre2.usefulFunction(id: [UInt8](sensorUID), x: UInt16(0x1E), y: y)
        var parameters = Data([0x1E])
        parameters += b
        parameters += d
        return (0xA1, parameters)
    }

    /// Run the gen1 NFC exchange: read all memory, decrypt, check and decide before sending anything
    /// that changes the sensor (0x1E or 0x1B).
    static func scan(uid: Data,
                     patchInfo: Data,
                     purpose: SensorScanPurpose = .connect,
                     currentUID: Data? = nil,
                     userDefaults: UserDefaults = .standard,
                     startingAllowed: Bool = Features.allowsStartingSensors,
                     now: () -> Date = Date.init,
                     log: ((String, DeviceLogEntryType) -> Void)? = nil,
                     readBlocks: (Int, Int) async throws -> [Data],
                     customCommand: (UInt8, Data) async throws -> Data) async throws -> Libre2Gen1ScanResult {
        var dataArray = [Data](repeating: Data(), count: framBlocks)
        do {
            for first in stride(from: 0, to: framBlocks, by: blocksPerRequest) {
                let count = min(blocksPerRequest, framBlocks - first)
                let blockArray = try await readBlocks(first, count)
                for j in 0 ..< min(blockArray.count, count) {
                    dataArray[first + j] = blockArray[j]
                }
            }
        } catch {
            // An unsupported tag may reject block reads; still report wrongSensorType when patchInfo says so.
            if patchInfo.count == 6 || patchInfo.count == 8, patchInfo[2] >> 4 != 3 {
                throw PairingError.wrongSensorType(patchInfo: patchInfo)
            }
            throw error
        }

        var fram = Data()
        for data in dataArray where !data.isEmpty {
            fram.append(data)
        }
        log?("read \(fram.count) bytes of sensor memory", .connection)

        var decryptedBytes: [UInt8]?
        var sensorData: SensorData?
        if uid.count == 8,
           patchInfo.count == 6 || patchInfo.count == 8,
           fram.count == 344,
           patchInfo[2] >> 4 == 3,
           SensorType(patchInfo: patchInfo) == .libre2 {
            do {
                let bytes = try Libre2.decryptCheckedFRAM(id: [UInt8](uid), info: patchInfo, data: [UInt8](fram))
                decryptedBytes = bytes
                sensorData = SensorData(bytes: bytes)
            } catch {
                log?("stopped, could not decrypt a first-generation Libre 2: patch info \(patchInfo.hexEncodedString()), \(String(describing: error))", .error)
            }
        }

        let memoryIsValid = sensorData?.hasValidCRCs == true
        let state = sensorData?.state ?? .unknown
        log?("sensor \(uid.hexEncodedString()) state \(state.description), memory valid: \(memoryIsValid)", .connection)

        let decision = SensorScanPlan.decide(
            purpose: purpose,
            uid: uid,
            patchInfo: patchInfo,
            memoryIsValid: memoryIsValid,
            state: state,
            currentUID: currentUID,
            startedSensor: userDefaults.startedSensor,
            startingAllowed: startingAllowed,
            now: now()
        )
        log?("scan decision for \(purpose.rawValue): \(decision)", .connection)

        if memoryIsValid, state == .starting || state == .ready,
           decision != .stop(.unreadable), decision != .stop(.unsupported) {
            SensorScanPlan.confirmStartedSensorIfNeeded(uid: uid, in: userDefaults, log: log)
        }

        switch decision {
        case .stop(let problem):
            throw SensorScanPlan.pairingError(for: problem, patchInfo: patchInfo, framCount: fram.count, memoryIsValid: memoryIsValid)

        case .pair:
            guard let decryptedBytes else { throw PairingError.noSensorData }
            let macAddress = try await enableStreaming(uid: uid, patchInfo: patchInfo, customCommand: customCommand, log: log)
            return Libre2Gen1ScanResult(fram: Data(decryptedBytes), macAddress: macAddress, startDate: nil, startedSensor: nil)

        case .startAndPair:
            guard let decryptedBytes, let sensorData else { throw PairingError.noSensorData }
            // LibreLink's order: 0x1E first, and only if its reply is valid, 0x1B.
            let macAddress = try await enableStreaming(uid: uid, patchInfo: patchInfo, customCommand: customCommand, log: log)
            let started = try await activate(uid: uid, patchInfo: patchInfo, maxWearMinutes: sensorData.maxMinutesWearTime,
                                             userDefaults: userDefaults, now: now, customCommand: customCommand, log: log)
            return Libre2Gen1ScanResult(fram: Data(decryptedBytes), macAddress: macAddress,
                                         startDate: started.startDate, startedSensor: started)

        case .confirm:
            guard let decryptedBytes, let sensorData else { throw PairingError.noSensorData }
            let started = SensorScanPlan.rememberRunningSensor(uid: uid, patchInfo: patchInfo, sensorData: sensorData, now: now(), in: userDefaults)
            return Libre2Gen1ScanResult(fram: Data(decryptedBytes), macAddress: nil,
                                        startDate: started.startDate, startedSensor: started)

        case .start:
            guard let decryptedBytes, let sensorData else { throw PairingError.noSensorData }
            let started = try await activate(uid: uid, patchInfo: patchInfo, maxWearMinutes: sensorData.maxMinutesWearTime,
                                             userDefaults: userDefaults, now: now, customCommand: customCommand, log: log)
            return Libre2Gen1ScanResult(fram: Data(decryptedBytes), macAddress: nil,
                                         startDate: started.startDate, startedSensor: started)
        }
    }

    private static func enableStreaming(uid: Data, patchInfo: Data,
                                        customCommand: (UInt8, Data) async throws -> Data,
                                        log: ((String, DeviceLogEntryType) -> Void)?) async throws -> String {
        let cmd = enableStreamingCommand(unlockCode: unlockCode, patchInfo: patchInfo, sensorUID: uid)
        let response: Data
        do {
            response = try await customCommand(cmd.code, cmd.parameters)
        } catch {
            log?("the sensor did not confirm that streaming is enabled: \(error.localizedDescription)", .error)
            throw PairingError.streamingNotEnabled
        }
        guard response.count == 6 else {
            log?("the sensor did not confirm that streaming is enabled (got \(response.count) bytes)", .error)
            throw PairingError.streamingNotEnabled
        }
        let macAddress = Data(response.reversed()).hexEncodedString().uppercased()
        // With colons, so the log hides it before the sensor is saved
        log?("streaming enabled, the sensor's MAC address is \(macAddress.formattedMacAddress)", .connection)
        return macAddress
    }

    private static func activate(uid: Data, patchInfo: Data, maxWearMinutes: Int,
                                 userDefaults: UserDefaults, now: () -> Date,
                                 customCommand: (UInt8, Data) async throws -> Data,
                                 log: ((String, DeviceLogEntryType) -> Void)?) async throws -> StartedSensor {
        let startDate = now()
        let pending = StartedSensor(
            uid: uid,
            patchInfo: patchInfo,
            serial: SensorScanPlan.serialNumber(uid: uid, patchInfo: patchInfo),
            maxWearMinutes: maxWearMinutes,
            startDate: startDate,
            status: .startSent
        )
        // Persist intent before sending 0x1B so a lost reply leaves the sensor marked uncertain.
        userDefaults.startedSensor = pending
        log?("starting sensor \(uid.hexEncodedString())", .connection)

        let parameters = Libre2.activateParameters(id: [UInt8](uid))
        do {
            _ = try await customCommand(0xA1, parameters)
        } catch {
            log?("start command failed or reply lost: \(error.localizedDescription)", .error)
            throw PairingError.startUncertain
        }

        var confirmed = pending
        confirmed.status = .started
        userDefaults.startedSensor = confirmed
        log?("sensor \(uid.hexEncodedString()) started", .connection)
        return confirmed
    }
}

public class SensorPairingService: NSObject, NFCTagReaderSessionDelegate, SensorPairingProtocol {
    private var session: NFCTagReaderSession?
    private var readingsSubject = PassthroughSubject<SensorPairingInfo, Never>()
    private var startedSubject = PassthroughSubject<StartedSensor, Never>()
    private var errorSubject  = PassthroughSubject<Error, Never>()

    private let nfcQueue = DispatchQueue(label: "libre-direct.nfc-queue")
    private let accessQueue = DispatchQueue(label: "libre-direct.nfc-access-queue")
    private let scanPurpose = Locked<SensorScanPurpose>(.connect)

    private let unlockCode: UInt32 = 42 // 42
    var userDefaults: UserDefaults = .standard

    private let logger = Logger(forType: SensorPairingService.self)

    public var onCancel: (() -> Void)?

    /// Set by the CGM manager, which exists during pairing, to add the pairing steps to its communication log
    var deviceLog: ((String, DeviceLogEntryType) -> Void)?

    func pairingLog(_ message: String, type: DeviceLogEntryType = .connection) {
        logger.deviceLog("NFC pairing: " + message, type: type, to: deviceLog)
    }

    public func pairSensor() throws {
        try scan(purpose: .connect)
    }

    public func scan(purpose: SensorScanPurpose) throws {
        if !Features.phoneNFCAvailable {
            throw PairingError.nfcNotSupported
        }
        pairingLog("scan started (\(purpose.rawValue))")

        if NFCTagReaderSession.readingAvailable {
            accessQueue.async {
                self.scanPurpose.value = purpose
                self.session = NFCTagReaderSession(pollingOption: .iso15693, delegate: self, queue: self.nfcQueue)
                switch purpose {
                case .connect:
                    self.session?.alertMessage = LocalizedString("Hold the top of your iPhone near the sensor to pair", comment: "NFC sheet prompt when scanning a sensor to connect")
                case .startOnly:
                    self.session?.alertMessage = LocalizedString("Hold the top of your iPhone near the new sensor to start it", comment: "NFC sheet prompt when scanning a new sensor to start it for later")
                }
                self.session?.begin()
            }
        }
    }

    public var publisher: AnyPublisher<SensorPairingInfo, Never> {
        readingsSubject.eraseToAnyPublisher()
    }

    public var startedPublisher: AnyPublisher<StartedSensor, Never> {
        startedSubject.eraseToAnyPublisher()
    }

    public var errorPublisher: AnyPublisher<Error, Never> {
        errorSubject.eraseToAnyPublisher()
    }

    /// An error of a scan that a newer one has replaced is dropped, unless it says a sensor may have been started
    func sendError(_ error: Error, from scan: NFCTagReaderSession) {
        // Not async: the error has to be on its way before the caller closes the sheet, which reports a cancel
        let isCurrent = accessQueue.sync { session === scan }
        guard isCurrent || (error as? PairingError) == .startUncertain else { return }
        sendError(error)
    }

    func sendError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.errorSubject.send(error)
        }
    }

    func sendUpdate(_ info: SensorPairingInfo) {
        DispatchQueue.main.async { [weak self] in
            self?.readingsSubject.send(info)
        }
    }

    func sendStarted(_ sensor: StartedSensor) {
        DispatchQueue.main.async { [weak self] in
            self?.startedSubject.send(sensor)
        }
    }

    public func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {
    }

    public func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        if let error = error as? NFCReaderError, error.code != .readerSessionInvalidationErrorUserCanceled {
            pairingLog("the scan ended: \(error.localizedDescription)", type: .error)
            self.sendError(error)
            session.invalidate(errorMessage: "Connection failure: \(error.localizedDescription)")
        }

        self.onCancel?()
    }

    public func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard let firstTag = tags.first else { return }
        guard case .iso15693(let tag) = firstTag else { return }
        let purpose = scanPurpose.value

        session.connect(to: firstTag) { error in
            if let error {
                self.pairingLog("could not connect to the sensor: \(error.localizedDescription)", type: .error)
                self.sendError(PairingError.readInterrupted)
                session.invalidate(errorMessage: PairingError.readInterrupted.localizedDescription)
                return
            }

            tag.getSystemInfo(requestFlags: [.address, .highDataRate]) { result in
                switch result {
                case .failure(let error):
                    self.pairingLog("could not read the tag info: \(error.localizedDescription)", type: .error)
                    self.sendError(PairingError.noTagInfo)
                    session.invalidate(errorMessage: PairingError.noTagInfo.localizedDescription)
                    return
                case .success:
                    tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA1, customRequestParameters: Data()) { response, error in

                        // Without patchInfo the sensor type, and so its generation, is unknown
                        guard error == nil, response.count == 6 || response.count == 8 else {
                            self.pairingLog("could not read the patch info\(error.map { ": \($0.localizedDescription)" } ?? ", got \(response.count) bytes")", type: .error)
                            self.sendError(PairingError.noPatchInfo)
                            session.invalidate(errorMessage: PairingError.noPatchInfo.localizedDescription)
                            return
                        }

                        let sensorUID = Data(tag.identifier.reversed())
                        let generation = (try? Libre2Gen2.securityGeneration(patchInfo: [UInt8](response))) ?? 0
                        self.pairingLog("patch info \(response.hexEncodedString().uppercased()), security generation \(generation)")

                        // Gen2 sensors do not answer the standard block read used below,
                        // so they take their own path from here (SensorPairingService+Gen2).
                        if generation == 2 {
                            // Reject non-Libre 2 Gen 2 (e.g. Libre Sense) before downloading Gen 2 keys.
                            guard response[2] >> 4 == 3 else {
                                let error = PairingError.wrongSensorType(patchInfo: response)
                                self.pairingLog("stopped, not a Libre 2 sensor: patch info \(response.hexEncodedString())", type: .error)
                                self.sendError(error)
                                session.invalidate(errorMessage: error.localizedDescription)
                                return
                            }
                            self.pairGen2(session: session, tag: tag,
                                          sensorUID: sensorUID,
                                          patchInfo: response,
                                          purpose: purpose)
                            return
                        }

                        self.pairGen1(session: session, tag: tag,
                                      sensorUID: sensorUID,
                                      patchInfo: response,
                                      purpose: purpose)
                    }
                }
            }
        }
    }

    private func pairGen1(session: NFCTagReaderSession, tag: NFCISO15693Tag,
                          sensorUID: Data, patchInfo: Data, purpose: SensorScanPurpose) {
        Task {
            do {
                let result = try await Libre2Gen1Pairing.scan(
                    uid: sensorUID,
                    patchInfo: patchInfo,
                    purpose: purpose,
                    currentUID: SensorScanPlan.currentSensorUID(in: userDefaults),
                    userDefaults: userDefaults,
                    startingAllowed: Features.allowsStartingSensors,
                    log: { self.pairingLog($0, type: $1) },
                    readBlocks: { first, count in
                        try await withCheckedThrowingContinuation { continuation in
                            tag.readMultipleBlocks(
                                requestFlags: [.highDataRate, .address],
                                blockRange: NSRange(location: first, length: count)
                            ) { blockArray, error in
                                if let error {
                                    continuation.resume(throwing: error)
                                } else {
                                    continuation.resume(returning: blockArray)
                                }
                            }
                        }
                    },
                    customCommand: { code, parameters in
                        try await withCheckedThrowingContinuation { continuation in
                            tag.customCommand(
                                requestFlags: .highDataRate,
                                customCommandCode: Int(code),
                                customRequestParameters: parameters
                            ) { response, error in
                                if let error {
                                    continuation.resume(throwing: error)
                                } else {
                                    continuation.resume(returning: response)
                                }
                            }
                        }
                    }
                )

                switch purpose {
                case .startOnly:
                    guard let started = result.startedSensor else {
                        throw PairingError.startUncertain
                    }
                    self.sendStarted(started)
                case .connect:
                    guard let info = result.pairingInfo(sensorUID: sensorUID, patchInfo: patchInfo) else {
                        throw PairingError.streamingNotEnabled
                    }
                    self.pairingLog("sensor \(sensorUID.hexEncodedString()) \(info.startDate == nil ? "paired" : "started and paired")")
                    self.sendUpdate(info)
                }
                session.invalidate()
            } catch {
                let pairingError = error as? PairingError ?? .readInterrupted
                self.pairingLog("scan failed: \(error.localizedDescription)", type: .error)
                let message: String
                if case .decryptionError = pairingError {
                    message = "\(pairingError.localizedDescription) (patch info: \(patchInfo.hexEncodedString().uppercased()))"
                } else {
                    message = pairingError.localizedDescription
                }
                self.sendError(pairingError, from: session)
                session.invalidate(errorMessage: message)
            }
        }
    }

    private func readRaw(_ address: UInt16, _ bytes: Int, buffer: Data = Data(), tag: NFCISO15693Tag, handler: @escaping (UInt16, Data, Error?) -> Void) {
        
        var buffer = buffer
        let addressToRead = address + UInt16(buffer.count)

        var remainingBytes = bytes
        let bytesToRead = remainingBytes > 24 ? 24 : bytes

        var remainingWords = bytes / 2
        if bytes % 2 == 1 || (bytes % 2 == 0 && addressToRead % 2 == 1) { remainingWords += 1 }
        let wordsToRead = UInt8(remainingWords > 12 ? 12 : remainingWords) // real limit is 15

        // this is for libre 2 only, ignoring other libre types
        let readRawCommand = NFCCommand(code: 0xB3, parameters: Data([UInt8(addressToRead & 0x00FF), UInt8(addressToRead >> 8), wordsToRead]))

        tag.customCommand(requestFlags: .highDataRate, customCommandCode: Int(readRawCommand.code), customRequestParameters: readRawCommand.parameters) { response, error in
            var data = response

            if error != nil {
                remainingBytes = 0
            } else {
                if addressToRead % 2 == 1 { data = data.subdata(in: 1 ..< data.count) }
                if data.count - Int(bytesToRead) == 1 { data = data.subdata(in: 0 ..< data.count - 1) }
            }

            buffer += data
            remainingBytes -= data.count

            if remainingBytes == 0 {
                handler(address, buffer, error)
            } else {
                self.readRaw(address, remainingBytes, buffer: buffer, tag: tag) { address, data, error in handler(address, data, error) }
            }
        }
    }

    private func writeRaw(_ address: UInt16, _ data: Data, tag: NFCISO15693Tag, handler: @escaping (UInt16, Data, Error?) -> Void) {
        let backdoor = "deadbeef".utf8

        tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA4, customRequestParameters: Data(backdoor)) {
            _, error in

            let addressToRead = (address / 8) * 8
            let startOffset = Int(address % 8)
            let endAddressToRead = ((Int(address) + data.count - 1) / 8) * 8 + 7
            let blocksToRead = (endAddressToRead - Int(addressToRead)) / 8 + 1

            self.readRaw(addressToRead, blocksToRead * 8, tag: tag) { _, readData, error in
                if error != nil {
                    handler(address, data, error)
                    return
                }

                var bytesToWrite = readData
                bytesToWrite.replaceSubrange(startOffset ..< startOffset + data.count, with: data)

                let startBlock = Int(addressToRead / 8)
                let blocks = bytesToWrite.count / 8

                if address < 0xF860 { // lower than FRAM blocks
                    for i in 0 ..< blocks {
                        let blockToWrite = bytesToWrite[i * 8 ... i * 8 + 7]

                        // FIXME: doesn't work as the custom commands C1 or A5 for other chips
                        tag.extendedWriteSingleBlock(requestFlags: .highDataRate, blockNumber: startBlock + i, dataBlock: blockToWrite) { error in
                            if error != nil {
                                if i != blocks - 1 { return }
                            }

                            if i == blocks - 1 {
                                tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA2, customRequestParameters: Data(backdoor)) { _, error in
                                    handler(address, data, error)
                                }
                            }
                        }
                    }

                } else { // address >= 0xF860: write to FRAM blocks
                    let requestBlocks = 2 // 3 doesn't work
                    let requests = Int(ceil(Double(blocks) / Double(requestBlocks)))
                    let remainder = blocks % requestBlocks
                    var blocksToWrite = [Data](repeating: Data(), count: blocks)

                    for i in 0 ..< blocks {
                        blocksToWrite[i] = Data(bytesToWrite[i * 8 ... i * 8 + 7])
                    }

                    for i in 0 ..< requests {
                        let startIndex = startBlock - 0xF860 / 8 + i * requestBlocks
                        let endIndex = startIndex + (i == requests - 1 ? (remainder == 0 ? requestBlocks : remainder) : requestBlocks) - (requestBlocks > 1 ? 1 : 0)
                        let blockRange = NSRange(UInt8(startIndex) ... UInt8(endIndex))

                        var dataBlocks = [Data]()
                        for j in startIndex ... endIndex { dataBlocks.append(blocksToWrite[j - startIndex]) }

                        // TODO: write to 16-bit addresses as the custom cummand C4 for other chips
                        tag.writeMultipleBlocks(requestFlags: [.highDataRate, .address], blockRange: blockRange, dataBlocks: dataBlocks) { error in // TEST
                            if error != nil {
                                if i != requests - 1 { return }
                            }

                            if i == requests - 1 {
                                // Lock
                                tag.customCommand(requestFlags: .highDataRate, customCommandCode: 0xA2, customRequestParameters: Data(backdoor)) {
                                    _, error in

                                    handler(address, data, error)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    fileprivate func nfcCommand(_ code: Subcommand, unlockCode: UInt32, patchInfo: Data, sensorUID: Data) -> NFCCommand {
        var b: [UInt8] = []
        var y: UInt16

        if code == .enableStreaming {
            // Enables Bluetooth on Libre 2. Returns peripheral MAC address to connect to.
            // unlockCode could be any 32 bit value. The unlockCode and sensor Uid / patchInfo
            // will have also to be provided to the login function when connecting to peripheral.
            b = [UInt8(unlockCode & 0xFF), UInt8((unlockCode >> 8) & 0xFF), UInt8((unlockCode >> 16) & 0xFF), UInt8((unlockCode >> 24) & 0xFF)]
            y = UInt16(patchInfo[4...5]) ^ UInt16(b[1], b[0])
        } else {
            y = 0x1b6a
        }

        let d = Libre2.usefulFunction(id: [UInt8](sensorUID), x: UInt16(code.rawValue), y: y)

        var parameters = Data([code.rawValue])

        if code == .enableStreaming {
            parameters += b
        }

        parameters += d

        return NFCCommand(code: 0xA1, parameters: parameters)
    }
}

extension UInt16 {
    init(_ high: UInt8, _ low: UInt8) {
        self = UInt16(high) << 8 + UInt16(low)
    }

    init(_ data: Data) {
        self = UInt16(data[data.startIndex + 1]) << 8 + UInt16(data[data.startIndex])
    }
}

private struct NFCCommand {
    let code: UInt8
    let parameters: Data
}

private enum Subcommand: UInt8, CustomStringConvertible {
    case activate = 0x1b
    case enableStreaming = 0x1e
    case unknown0x1a = 0x1a
    case unknown0x1c = 0x1c
    case unknown0x1d = 0x1d
    case unknown0x1f = 0x1f

    var description: String {
        switch self {
        case .activate: return "activate"
        case .enableStreaming: return "enable BLE streaming"
        default: return "[unknown: 0x\(String(format: "%x", rawValue))]"
        }
    }
}

#if targetEnvironment(simulator)
extension SensorPairingService {
    /// The enable-streaming command exactly as pairSensor sends it over CoreNFC,
    /// for SimulatedSensorPairingService, which sends it to libre2sim instead.
    static func enableStreamingCommand(unlockCode: UInt32, patchInfo: Data, sensorUID: Data) -> (code: UInt8, parameters: Data) {
        Libre2Gen1Pairing.enableStreamingCommand(unlockCode: unlockCode, patchInfo: patchInfo, sensorUID: sensorUID)
    }
}
#endif
