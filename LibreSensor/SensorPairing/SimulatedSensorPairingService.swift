//
//  SimulatedSensorPairingService.swift
//  LibreTransmitter
//

#if targetEnvironment(simulator)
import Foundation
import Combine

/// The iOS Simulator has no NFC, so Libre 2 pairing there talks to libre2sim,
/// whose HTTP API stands in for the sensor's NFC tag. It is asked the same
/// questions SensorPairingService asks over CoreNFC, in the same order, and the
/// answers go through the same checks. Set LIBRE2SIM_URL to reach it somewhere
/// other than port 8081.
public final class SimulatedSensorPairingService: SensorPairingProtocol {
    /// Lets developers try every scan outcome in the iOS Simulator without needing a real sensor.
    public enum SimulatedOutcome: String, CaseIterable, Identifiable {
        case libre2sim
        case newSensor
        case alreadyRunning
        case startUncertain
        case currentSensor
        case sensorEnded
        case startingNotAllowed
        case wrongSensorType
        case readInterrupted
        case userCancelled

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .libre2sim: return "libre2sim (live server)"
            case .newSensor: return "New sensor (starts now)"
            case .alreadyRunning: return "Already running sensor"
            case .startUncertain: return "Lost contact while starting"
            case .currentSensor: return "Current sensor scanned"
            case .sensorEnded: return "Ended sensor"
            case .startingNotAllowed: return "Starting not allowed"
            case .wrongSensorType: return "Wrong sensor type"
            case .readInterrupted: return "Could not read sensor"
            case .userCancelled: return "User closed scan sheet"
            }
        }
    }

    public static var simulatedOutcome: SimulatedOutcome = .libre2sim

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private enum ScanOutcome {
        case paired(SensorPairingInfo)
        case started(StartedSensor)
        case cancelled
    }

    private let readingsSubject = PassthroughSubject<SensorPairingInfo, Never>()
    private let startedSubject = PassthroughSubject<StartedSensor, Never>()
    private let errorSubject = PassthroughSubject<Error, Never>()

    var userDefaults: UserDefaults = .standard

    public var onCancel: (() -> Void)?

    public var publisher: AnyPublisher<SensorPairingInfo, Never> {
        readingsSubject.eraseToAnyPublisher()
    }

    public var startedPublisher: AnyPublisher<StartedSensor, Never> {
        startedSubject.eraseToAnyPublisher()
    }

    public var errorPublisher: AnyPublisher<Error, Never> {
        errorSubject.eraseToAnyPublisher()
    }

    public static var baseURL: URL {
        URL(string: ProcessInfo.processInfo.environment["LIBRE2SIM_URL"] ?? "http://127.0.0.1:8081")!
    }

    public func pairSensor() throws {
        try scan(purpose: .connect)
    }

    public func scan(purpose: SensorScanPurpose) throws {
        let outcome = Self.simulatedOutcome
        Task {
            do {
                let result: ScanOutcome
                if outcome == .libre2sim {
                    result = try await performScan(purpose: purpose)
                } else {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    result = try performSimulatedOutcome(outcome, purpose: purpose)
                }
                switch result {
                case .paired(let info):
                    DispatchQueue.main.async { self.readingsSubject.send(info) }
                case .started(let started):
                    DispatchQueue.main.async { self.startedSubject.send(started) }
                case .cancelled:
                    DispatchQueue.main.async { self.onCancel?() }
                }
            } catch {
                print("libre2sim pairing failed: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.errorSubject.send(error)
                    self.onCancel?()
                }
            }
        }
    }

    private func performSimulatedOutcome(_ outcome: SimulatedOutcome, purpose: SensorScanPurpose) throws -> ScanOutcome {
        let patchInfo = Data([0x9D, 0x08, 0x30, 0x01, 0x00, 0x00])
        let currentUID = SensorScanPlan.currentSensorUID(in: userDefaults)
        let uid = simulatedNewUID(differentFrom: currentUID)
        let now = Date()
        let maxWearMinutes = 20_160

        switch outcome {
        case .libre2sim:
            fatalError("handled before performSimulatedOutcome")

        case .userCancelled:
            return .cancelled

        case .newSensor:
            guard Features.allowsStartingSensors else {
                throw PairingError.startingNotAllowed
            }
            let started = StartedSensor(
                uid: uid,
                patchInfo: patchInfo,
                serial: SensorScanPlan.serialNumber(uid: uid, patchInfo: patchInfo),
                maxWearMinutes: maxWearMinutes,
                startDate: now,
                status: .started
            )
            userDefaults.startedSensor = started
            switch purpose {
            case .startOnly:
                return .started(started)
            case .connect:
                let fram = Self.simulatedFRAM(state: 0x01, maxWearMinutes: maxWearMinutes)
                return .paired(SensorPairingInfo(uuid: uid, patchInfo: patchInfo, fram: fram, streamingEnabled: true,
                                                 macAddress: "060504030201", startDate: now))
            }

        case .alreadyRunning:
            switch purpose {
            case .startOnly:
                let started = StartedSensor(uid: uid, patchInfo: patchInfo,
                                            serial: SensorScanPlan.serialNumber(uid: uid, patchInfo: patchInfo),
                                            maxWearMinutes: maxWearMinutes, startDate: now.addingTimeInterval(-20 * 60), status: .started)
                userDefaults.startedSensor = started
                return .started(started)
            case .connect:
                let fram = Self.simulatedFRAM(state: 0x03, maxWearMinutes: maxWearMinutes)
                return .paired(SensorPairingInfo(uuid: uid, patchInfo: patchInfo, fram: fram, streamingEnabled: true,
                                                 macAddress: "060504030201", startDate: nil))
            }

        case .startUncertain:
            userDefaults.startedSensor = StartedSensor(
                uid: uid,
                patchInfo: patchInfo,
                serial: SensorScanPlan.serialNumber(uid: uid, patchInfo: patchInfo),
                maxWearMinutes: maxWearMinutes,
                startDate: now,
                status: .startSent
            )
            throw PairingError.startUncertain

        case .currentSensor:
            switch purpose {
            case .startOnly:
                throw PairingError.currentSensorScanned
            case .connect:
                let sameUID = currentUID ?? uid
                let fram = Self.simulatedFRAM(state: 0x03, maxWearMinutes: maxWearMinutes)
                return .paired(SensorPairingInfo(uuid: sameUID, patchInfo: patchInfo, fram: fram, streamingEnabled: true,
                                                 macAddress: "060504030201", startDate: nil))
            }

        case .sensorEnded:
            throw PairingError.sensorEnded

        case .startingNotAllowed:
            throw PairingError.startingNotAllowed

        case .wrongSensorType:
            throw PairingError.wrongSensorType(patchInfo: Data([0xDF, 0x00, 0x00, 0x01, 0x00, 0x00]))

        case .readInterrupted:
            throw PairingError.readInterrupted
        }
    }

    private func simulatedNewUID(differentFrom currentUID: Data?) -> Data {
        let primary = Data([0x12, 0x34, 0x56, 0x00, 0x00, 0xA0, 0x07, 0xE0])
        let alternate = Data([0x75, 0xCE, 0x86, 0x00, 0x00, 0xA0, 0x07, 0xE0])
        return currentUID == primary ? alternate : primary
    }

    private static func simulatedFRAM(state: UInt8, maxWearMinutes: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: 344)
        bytes[4] = state
        bytes[326] = UInt8(maxWearMinutes & 0xFF)
        bytes[327] = UInt8((maxWearMinutes >> 8) & 0xFF)
        let header = Crc.bytesWithCorrectCRC(Array(bytes[0..<24]))
        let body = Crc.bytesWithCorrectCRC(Array(bytes[24..<320]))
        let footer = Crc.bytesWithCorrectCRC(Array(bytes[320..<344]))
        return Data(header + body + footer)
    }

    /// SensorPairingService's scan, with libre2sim as the tag.
    private func performScan(purpose: SensorScanPurpose) async throws -> ScanOutcome {
        let sensorUID = Data(try await nfc(["op": "identifier"]).reversed())
        _ = try await nfc(["op": "systemInfo"])
        let patchInfo = try await nfc(["op": "custom", "code": 0xA1, "parameters": ""])

        guard patchInfo.count == 6 || patchInfo.count == 8 else {
            throw PairingError.noPatchInfo
        }

        // A gen2 sensor takes its own path from here, as in SensorPairingService:
        // the same Libre2Gen2Pairing.pair, with libre2sim's /nfc as the tag.
        if (try? Libre2Gen2.securityGeneration(patchInfo: [UInt8](patchInfo))) == 2 {
            guard patchInfo[2] >> 4 == 3 else {
                throw PairingError.wrongSensorType(patchInfo: patchInfo)
            }
            guard sensorUID.count == Libre2Gen2.uidLength else { throw PairingError.noSensorData }
            let result = try await Libre2Gen2Pairing.pair(
                uid: [UInt8](sensorUID),
                patchInfo: patchInfo,
                purpose: purpose,
                currentUID: SensorScanPlan.currentSensorUID(in: userDefaults),
                userDefaults: userDefaults,
                startingAllowed: Features.allowsStartingSensors
            ) { parameters in
                try await self.nfc(["op": "custom", "code": 0xA1, "parameters": parameters.hexEncodedString()])
            }
            switch purpose {
            case .startOnly:
                guard let started = result.startedSensor else { throw PairingError.startUncertain }
                return .started(started)
            case .connect:
                guard let info = result.pairingInfo(sensorUID: sensorUID, patchInfo: patchInfo) else {
                    throw PairingError.streamingNotEnabled
                }
                return .paired(info)
            }
        }

        let result = try await Libre2Gen1Pairing.scan(
            uid: sensorUID,
            patchInfo: patchInfo,
            purpose: purpose,
            currentUID: SensorScanPlan.currentSensorUID(in: userDefaults),
            userDefaults: userDefaults,
            startingAllowed: Features.allowsStartingSensors,
            readBlocks: { first, count in
                try await self.readBlocks(first: first, count: count)
            },
            customCommand: { code, parameters in
                try await self.nfc(["op": "custom", "code": Int(code), "parameters": parameters.hexEncodedString()])
            }
        )
        switch purpose {
        case .startOnly:
            guard let started = result.startedSensor else { throw PairingError.startUncertain }
            return .started(started)
        case .connect:
            guard let info = result.pairingInfo(sensorUID: sensorUID, patchInfo: patchInfo) else {
                throw PairingError.streamingNotEnabled
            }
            return .paired(info)
        }
    }

    private func readBlocks(first: Int, count: Int) async throws -> [Data] {
        struct Reply: Decodable { let blocks: [String] }
        let reply = try JSONDecoder().decode(Reply.self, from: try await post(["op": "readBlocks", "first": first, "count": count]))
        return try reply.blocks.map { block in
            guard let bytes = Data(simulatorHex: block) else { throw Failure(message: "libre2sim sent a malformed block") }
            return bytes
        }
    }

    /// An ISO 15693 command, answered as CoreNFC would return it.
    private func nfc(_ request: [String: Any]) async throws -> Data {
        struct Reply: Decodable { let response: String }
        let reply = try JSONDecoder().decode(Reply.self, from: try await post(request))
        guard let data = Data(simulatorHex: reply.response) else {
            throw Failure(message: "libre2sim sent a malformed NFC response")
        }
        return data
    }

    private func post(_ body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent("nfc"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw Failure(message: "libre2sim is not running at \(Self.baseURL.absoluteString): \(error.localizedDescription)")
        }

        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            struct Reply: Decodable { let error: String? }
            let message = (try? JSONDecoder().decode(Reply.self, from: data))?.error ?? "HTTP \(status)"
            throw Failure(message: "libre2sim: \(message)")
        }
        return data
    }
}

private extension Data {
    init?(simulatorHex hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
#endif
