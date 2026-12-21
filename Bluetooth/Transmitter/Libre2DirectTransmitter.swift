//
//  Libre2DirectTransmitter.swift

import CoreBluetooth
import Foundation
import os.log
import UIKit

class Libre2DirectTransmitter: LibreTransmitterProxyProtocol {

    fileprivate lazy var logger = Logger(forType: Self.self)

    func reset() {
        rxBuffer.resetAllBytes()
        gen2?.reset()
    }

    class var manufacturerer: String {
        "Abbott"
    }

    class var smallImage: UIImage? {
        UIImage(named: "libresensor", in: Bundle.current, compatibleWith: nil)
    }

    class var shortTransmitterName: String {
        "libre2"
    }

    class var requiresDelayedReconnect: Bool {
        false
    }

    private let expectedBufferSize = 46
    static var requiresSetup = true
    static var requiresPhoneNFC: Bool = true

    static var writeCharacteristic: UUIDContainer? = "F001"// 0000f001-0000-1000-8000-00805f9b34fb"
    static var notifyCharacteristic: UUIDContainer? = "F002"// "0000f002-0000-1000-8000-00805f9b34fb"
    // static var serviceUUID: [UUIDContainer] = ["0000fde3-0000-1000-8000-00805f9b34fb"]
    static var serviceUUID: [UUIDContainer] = ["FDE3"]

    weak var delegate: LibreTransmitterDelegate?

    private var rxBuffer = Data()
    private var lastValueReceived: Date?
    private var sensorData: SensorData?
    private var metadata: LibreTransmitterMetadata?

    // MARK: Gen2 routing
    //
    // Gen2 sensors share this class (same service/characteristics/name). When
    // the paired sensor is gen2, everything BLE goes through Libre2Gen2Connection
    // instead of the gen1 unlock-then-decrypt path below; only the decoded
    // payload comes back here (emit).
    //
    // Routing follows what the sensor is, not whether it has credentials: a gen2
    // sensor without them must never fall back to the gen1 unlock.
    //
    // Taken from the paired sensor at the start of each connection, so a sensor
    // paired since this object was created is never handled with the previous
    // sensor's credentials.
    private var gen2: Libre2Gen2Connection?

    private func refreshGen2Sensor() {
        guard let sensor = UserDefaults.standard.preSelectedSensor, sensor.securityGeneration == 2 else {
            gen2 = nil
            return
        }
        if gen2?.isFor(sensor) != true {
            gen2 = Libre2Gen2Connection(sensor: sensor, delegate: delegate)
        }
    }

    class func canSupportPeripheral(_ peripheral: PeripheralProtocol) -> Bool {
        // name can be one of the following formats:
        // <description>: example
        //ABBOT<SerialNumber>: ABBOTT3MH015PCNC4
        // <MACADDRESS>: A4B7C9023F8D
        
        guard let name = peripheral.name else {
            return false
        }
        
        if name.lowercased().starts(with: "abbott") == true {
            print("Libre 2 detected using legacy name format as matcher")
            return true
        }
        
        print("Libre 2 detection using MAC address as matcher: \(String(describing: UserDefaults.standard.preSelectedSensor?.macAddress?.lowercased())) vs \(name.lowercased())")
        if let sensor = UserDefaults.standard.preSelectedSensor, let macAddress = sensor.macAddress {
            return name.lowercased().contains(macAddress.lowercased())
        }
        
        
        return false
    }

    class func getDeviceDetailsFromAdvertisement(advertisementData: [String: Any]?) -> String? {
        nil
    }

    required init(delegate: LibreTransmitterDelegate, advertisementData: [String: Any]?) {
        // advertisementData is unknown for the miaomiao
        self.delegate = delegate
        refreshGen2Sensor()
    }

    func requestData(writeCharacteristics: CBCharacteristic, peripheral: CBPeripheral) {
        // because of timing issues, we cannot use this method on libre2 eu sensors
    }

    func updateValueForNotifyCharacteristics(_ value: Data, peripheral: CBPeripheral, writeCharacteristic: CBCharacteristic?) {
        if let gen2 {
            if let payload = gen2.receive(value, peripheral: peripheral, writeCharacteristic: writeCharacteristic),
               let sensor = UserDefaults.standard.preSelectedSensor {
                emit(decryptedBLE: payload, sensor: sensor)
            }
            return
        }

        // A packet arrives as 20 + 20 + 6 bytes within milliseconds, and packets come a
        // minute apart. Bytes still here from seconds ago are an incomplete packet: left
        // in the buffer, they would misalign every later packet.
        if !rxBuffer.isEmpty, let lastValueReceived, Date().timeIntervalSince(lastValueReceived) > 5 {
            logger.deviceLog("libre2: dropped \(rxBuffer.count) bytes of an incomplete packet", type: .error, to: delegate)
            reset()
        }
        lastValueReceived = Date()
        rxBuffer.append(value)

        logger.debug("libre2 direct Appended value with length  \(String(describing: value.count)), buffer length is: \(String(describing: self.rxBuffer.count))")

        delegate?.libreDeviceLogMessage(payload: "libre2direct received value: \(value.toDebugString())", type: .receive)

        if rxBuffer.count == expectedBufferSize {
            handleCompleteMessage()
        }

    }

    func didDiscoverWriteCharacteristics(_ peripheral: CBPeripheral, writeCharacteristics: CBCharacteristic) {
        refreshGen2Sensor()

        if let gen2 {
            // Gen2 uses a challenge/response handshake, not the gen1 streaming unlock
            gen2.didDiscoverWriteCharacteristic(peripheral, writeCharacteristics)
            return
        }

        guard let unlock = unlock() else {
            logger.deviceLog("libre2: cannot unlock the sensor, no paired sensor", type: .error, to: delegate)
            return
        }

        logger.debug("Writing streaming unlock code to peripheral: \(unlock.hexEncodedString())")
        
        delegate?.libreDeviceLogMessage(payload: "Writing streaming unlock code to peripheral: \(unlock.hexEncodedString())", type: .send)
        peripheral.writeValue(unlock, for: writeCharacteristics, type: .withResponse)

    }

    func didDiscoverNotificationCharacteristic(_ peripheral: CBPeripheral, notifyCharacteristic: CBCharacteristic) {
        refreshGen2Sensor()

        if let gen2 {
            gen2.didDiscoverNotificationCharacteristic(notifyCharacteristic)
            return
        }

        logger.deviceLog("libre2: enabling notifications on \(notifyCharacteristic.uuid.uuidString)", type: .connection, to: delegate)
        peripheral.setNotifyValue(true, for: notifyCharacteristic)
    }

    func didUpdateNotificationState(_ peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        gen2?.didUpdateNotificationState(peripheral, characteristic: characteristic)
    }

    private func unlock() -> Data? {

        guard var sensor = UserDefaults.standard.preSelectedSensor else {
            logger.debug("impossible to unlock sensor")
            return nil
        }

        sensor.unlockCount +=  1

        UserDefaults.standard.preSelectedSensor = sensor

        let unlockPayload = Libre2.streamingUnlockPayload(sensorUID: sensor.uuid, info: sensor.patchInfo, enableTime: 42, unlockCount: UInt16(sensor.unlockCount))
        return Data(unlockPayload)

    }

    // previously captured trend values, limit to the last 20-ish minutes
    // we have some leniency here by having up to 30 data elements
    private var bufferedTrends =  LimitedQueue<Measurement>(limit: 30)
    private var lastSensorUUID : [UInt8]?
    func handleCompleteMessage() {
        guard rxBuffer.count >= expectedBufferSize else {
            logger.deviceLog("libre2: dropped a packet of \(rxBuffer.count) bytes, expected \(expectedBufferSize)", type: .error, to: delegate)
            reset()
            return
        }

        guard let sensor = UserDefaults.standard.preSelectedSensor else {
            logger.deviceLog("libre2: dropped a packet, no paired sensor to decrypt it with", type: .error, to: delegate)
            reset()
            return
        }

        do {
            let decryptedBLE = Data(try Libre2.decryptBLE(id: [UInt8](sensor.uuid), data: [UInt8](rxBuffer)))
            emit(decryptedBLE: decryptedBLE, sensor: sensor)
        } catch {
            logger.deviceLog("libre2: could not decrypt a packet: \(error.localizedDescription)", type: .error, to: delegate)
        }

        reset()

    }

    /// Shared tail for both generations: parse a 44-byte decrypted BLE payload,
    /// verify its CRC, build metadata, merge buffered trends, and notify the
    /// delegate. Gen1 reaches here after `Libre2.decryptBLE`; gen2 after
    /// Libre2Gen2Connection has already decrypted and CRC-checked the packet.
    private func emit(decryptedBLE: Data, sensor: Sensor) {
            var sensorUpdate = Libre2.parseBLEData(decryptedBLE)


            guard sensorUpdate.crcVerified else {
                delegate?.libreSensorDidUpdate(with: .checksumValidationError)
                return
            }


            metadata = LibreTransmitterMetadata(hardware: nil, firmware: nil, battery: 100,
                                                name: Self.shortTransmitterName,
                                                macAddress: sensor.macAddress,
                                                patchInfo: sensor.patchInfo,
                                                uid: [UInt8](sensor.uuid))

            // When end user has changed sensor we cannot trust the current(new) calibrationdata
            // to apply for both old and new sensor.
            // Since we don't support multiple sets of calibration datas we chooce to remove
            // all buffered calibration data
            if let currentSensorUUID = metadata?.uid {
                if let lastSensorUUID,
                    lastSensorUUID != currentSensorUUID {
                    bufferedTrends.removeAll()

                }
                lastSensorUUID = currentSensorUUID
            }

            // todo: reset when sensor changes, but we currently don't need this
            // due to requirement of deleting cgmmanager when changing sensors
            if !sensorUpdate.trend.isEmpty {
                let buffered = bufferedTrends.array

                for trend in Libre2.trendsToBuffer(sensorUpdate.trend, buffered: buffered) {
                    bufferedTrends.enqueue(trend)
                }

                logger.debug("sensor updated with trends: \((sensorUpdate.trend.count)): \(sensorUpdate.trend)")

                // fill the minutes between the packet's trend slots with previously captured trends
                let merged = Libre2.mergeTrends(sensorUpdate.trend, buffered: buffered)
                if merged.count > sensorUpdate.trend.count {
                    logger.debug("Adding previously captured trends \((merged.count - sensorUpdate.trend.count))")
                }
                sensorUpdate.trend = merged
            }

            delegate?.libreSensorDidUpdate(with: sensorUpdate, and: metadata!)

            print("libre2 got sensorupdate: \(String(describing: sensorUpdate))")
    }

}
