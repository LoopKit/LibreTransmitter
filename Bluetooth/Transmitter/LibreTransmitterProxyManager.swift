//
//  MiaoMiaoManager.swift
//  LibreMonitor
//
//  Created by Uwe Petersen on 10.03.18.
//  Copyright © 2018 Uwe Petersen. All rights reserved.
//

import CoreBluetooth
import Foundation
import HealthKit
import os.log
import UIKit
import LoopKit

public enum BluetoothmanagerState: String {
    case Unassigned = "Unassigned"
    case Scanning = "Scanning"
    case Disconnected = "Disconnected"
    case DelayedReconnect = "Will soon reconnect"
    case DisconnectingDueToButtonPress = "Disconnecting due to button press"
    case Connecting = "Connecting"
    case Connected = "Connected"
    case Notifying = "Notifying"
    case powerOff = "powerOff"
    case unauthorized = "unauthorized"
    case UnknownDevice = "UnknownDevice"
}



public protocol LibreTransmitterDelegate: AnyObject {
    // Can happen on any queue
    func libreDeviceStateChanged(_ state: BluetoothmanagerState)
    func libreDeviceReceivedMessage(_ txFlags: UInt8, payloadData: Data) // actionable
    func libreDeviceLogMessage(payload: String, type: DeviceLogEntryType) //just log
    // Will always happen on managerQueue
    func libreTransmitterDidUpdate(with sensorData: SensorData, and Device: LibreTransmitterMetadata)
    func libreSensorDidUpdate(with bleData: Libre2.LibreBLEResponse, and Device: LibreTransmitterMetadata)
    func libreSensorDidUpdate(with error: LibreError)

    func noLibreTransmitterSelected()
    func libreManagerDidRestoreState(found peripherals: [CBPeripheral], connected to: CBPeripheral?)
    /// Libre 2 direct: `failures` connections in a row failed without a packet
    func libreDeviceConnectionKeepsFailing(failures: Int)
    /// Libre 2 direct, Gen 2: the sensor cannot be read, as its keys are missing and could not be downloaded.
    /// Can happen on any queue.
    func libreDeviceGen2KeysDownloadFailed()
}

extension LibreTransmitterDelegate {
    func noLibreTransmitterSelected() {}
    public func libreDeviceConnectionKeepsFailing(failures: Int) {}
    public func libreDeviceGen2KeysDownloadFailed() {}
    public func libreManagerDidRestoreState(found peripherals: [CBPeripheral], connected to: CBPeripheral?) {}

}

extension Logger {
    /// Logs `message` here and through `deviceLog`, to the communication log and Loop's device log.
    /// Never pass key material: identifiers are fine, the communication log hides them.
    func deviceLog(_ message: String, type: DeviceLogEntryType, to deviceLog: ((String, DeviceLogEntryType) -> Void)?) {
        if type == .error {
            error("\(message)")
        } else {
            info("\(message)")
        }
        deviceLog?(message, type)
    }

    func deviceLog(_ message: String, type: DeviceLogEntryType, to delegate: LibreTransmitterDelegate?) {
        deviceLog(message, type: type, to: delegate.map { delegate in { delegate.libreDeviceLogMessage(payload: $0, type: $1) } })
    }
}

public final class LibreTransmitterProxyManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, LibreTransmitterDelegate {
   
    
    public func libreSensorDidUpdate(with bleData: Libre2.LibreBLEResponse, and Device: LibreTransmitterMetadata) {
        linkHealth.didReceivePacket(at: Date())
        dispatchToDelegate { manager in
            manager.delegate?.libreSensorDidUpdate(with: bleData, and: Device)
        }
    }
    public func libreSensorDidUpdate(with error: LibreError) {
        dispatchToDelegate { manager in
            manager.delegate?.libreSensorDidUpdate(with: error)
        }
    }

    public func libreManagerDidRestoreState(found peripherals: [CBPeripheral], connected to: CBPeripheral?) {
        dispatchToDelegate { manager in
            manager.delegate?.libreManagerDidRestoreState(found: peripherals, connected: to)
        }
    }

    public func noLibreTransmitterSelected() {
        dispatchToDelegate { manager in
            manager.delegate?.noLibreTransmitterSelected()
        }
    }

    public func libreDeviceGen2KeysDownloadFailed() {
        dispatchToDelegate { manager in
            manager.delegate?.libreDeviceGen2KeysDownloadFailed()
        }
    }

    public func libreDeviceStateChanged(_ state: BluetoothmanagerState) {

        logger.debug("libreTransmitterStateChanged delegating")
        dispatchToDelegate { manager in
           manager.delegate?.libreDeviceStateChanged(state)
        }
    }
    
    public func libreDeviceLogMessage(payload: String, type: DeviceLogEntryType) {
        logger.debug("libreDeviceLogMessage delegating")
        dispatchToDelegate { manager in
            manager.delegate?.libreDeviceLogMessage(payload: payload, type: type)
        }
    }

    public func libreDeviceReceivedMessage(_ txFlags: UInt8, payloadData: Data) {

        logger.debug("libreTransmitterReceivedMessage delegating")
        dispatchToDelegate { manager in
            manager.delegate?.libreDeviceReceivedMessage(txFlags, payloadData: payloadData)
        }
    }

    public func libreTransmitterDidUpdate(with sensorData: SensorData, and Device: LibreTransmitterMetadata) {
        self.metadata = Device
        self.sensorData = sensorData

        logger.debug("libreTransmitterDidUpdate delegating")
        dispatchToDelegate { manager in
            manager.delegate?.libreTransmitterDidUpdate(with: sensorData, and: Device)
        }
    }

    // MARK: - Properties
    private var wantsToTerminate = false
    // private var lastConnectedIdentifier : String?

    var activePlugin: LibreTransmitterProxyProtocol? {
        didSet {

            logger.debug("activePlugin changed from \(oldValue.debugDescription) to \(self.activePlugin.debugDescription)")
            lockedIsLibre2Direct.value = activePlugin is Libre2DirectTransmitter
            lockedHasActivePlugin.value = activePlugin != nil
            updateSilentLinkWatchdog()
        }
    }

    /// Whether this is a Libre 2 sensor connected directly: the device in use is one, or, before there is
    /// one, a sensor paired over NFC waits to be found. Only these get the watchdog, the coalesced reconnect
    /// and the detailed connection log; a transmitter's connection works and is logged as it always has.
    /// Safe to read on any queue.
    var servesLibre2Direct: Bool {
        hasActivePlugin ? isLibre2Direct : UserDefaults.standard.preSelectedUid != nil
    }

    private let lockedHasActivePlugin = Locked(false)
    /// Whether a sensor or transmitter has been chosen to connect to, safe to read on any queue
    var hasActivePlugin: Bool {
        lockedHasActivePlugin.value
    }

    private let lockedIsLibre2Direct = Locked(false)
    /// Whether the device in use is a Libre 2 sensor connected directly, safe to read on any queue
    var isLibre2Direct: Bool {
        lockedIsLibre2Direct.value
    }

    var activePluginType: LibreTransmitterProxyProtocol.Type? {
        activePlugin?.staticType
    }

    var shortTransmitterName: String? {
        activePluginType?.shortTransmitterName
    }

    fileprivate lazy var logger = Logger(forType: Self.self)
    private let lockedMetadata = Locked<LibreTransmitterMetadata?>(nil)
    /// Written on the manager queue, read on any queue: the communication log reads its MAC address
    var metadata: LibreTransmitterMetadata? {
        get { lockedMetadata.value }
        set { lockedMetadata.value = newValue }
    }

    var centralManager: CBCentralManager!
    var peripheral: CBPeripheral?
    //    var slipBuffer = SLIPBuffer()
    var writeCharacteristic: CBCharacteristic?

    var sensorData: SensorData?

    private var linkHealth = Libre2LinkHealth() {
        didSet { lockedLastPacket.value = linkHealth.lastPacket }
    }
    private let lockedLastPacket = Locked<Date?>(nil)
    /// The last packet on the current connection, nil without one, safe to read on any queue
    var lastPacket: Date? {
        lockedLastPacket.value
    }
    private var silentLinkTimer: DispatchSourceTimer?
    /// Whether the watchdog checks the connection, on the manager queue
    var isSilentLinkWatchdogRunning: Bool {
        silentLinkTimer != nil
    }
    private var reconnectLoop = Libre2ReconnectLoop()

    public var identifier: UUID? {
        peripheral?.identifier
    }

    private let managerQueue = DispatchQueue(label: "com.loopkit.librebluetoothManagerQueue", qos: .utility)
    private let delegateQueue = DispatchQueue(label: "com.loopkit.libredelegateQueue", qos: .utility)

    fileprivate var serviceUUIDs: [CBUUID]? {
        activePluginType?.serviceUUID.map { $0.value }
    }
    fileprivate var writeCharachteristicUUID: CBUUID? {
        activePluginType?.writeCharacteristic?.value
    }
    fileprivate var notifyCharacteristicUUID: CBUUID? {
        activePluginType?.notifyCharacteristic?.value
    }

    weak var delegate: LibreTransmitterDelegate? {
        didSet {
           dispatchToDelegate { manager in
                // Help delegate initialize by sending current state directly after delegate assignment
                manager.delegate?.libreDeviceStateChanged(self.state)
           }
        }
    }

    public private(set) var state: BluetoothmanagerState = .Unassigned {
        didSet {
            dispatchToDelegate { manager in
                // Help delegate initialize by sending current state directly after delegate assignment
                manager.delegate?.libreDeviceStateChanged(self.state)
            }
        }
    }
    public var connectionStateString: String {
        self.state.rawValue
    }

    /// Libre 2 direct: `message` to os.log, the communication log and Loop's device log. For a transmitter
    /// `otherwise` runs instead, which logs what was always logged there, if anything.
    private func deviceLog(_ message: @autoclosure () -> String, type: DeviceLogEntryType = .connection,
                           otherwise: () -> Void = {}) {
        if servesLibre2Direct {
            logger.deviceLog(message(), type: type, to: self)
        } else {
            otherwise()
        }
    }

    public func dispatchToDelegate( _ closure :@escaping  (_ aself: LibreTransmitterProxyManager) -> Void ) {
        delegateQueue.async { [weak self] in
            if let self {
                closure(self)
            }
        }
    }

    // MARK: - Methods

    override convenience init() {
        self.init(startsBluetooth: true)
    }

    /// Without Bluetooth for tests: state restoration needs an app with the bluetooth-central background mode
    init(startsBluetooth: Bool) {
        super.init()
        logger.debug("LibreTransmitterProxyManager called")
        guard startsBluetooth else {
            return
        }
        managerQueue.sync {
            let restoreID = "LibreTransmitterBluetoothRestoreIdentifierKey"
            centralManager = CBCentralManager(delegate: self, queue: managerQueue, options: [CBCentralManagerOptionShowPowerAlertKey: true, CBCentralManagerOptionRestoreIdentifierKey: restoreID])
        }
        var earlier = 0
        Self.restorableCentrals.mutate { centrals in
            earlier = centrals.allObjects.count
            centrals.add(centralManager)
        }
        if earlier > 0 {
            deviceLog("\(earlier) earlier Bluetooth central manager(s) with the same restore identifier still in memory")
        }
    }

    /// The central managers created with the restore identifier, held weakly: iOS expects one at a time
    private static let restorableCentrals = Locked(NSHashTable<CBCentralManager>.weakObjects())

    /// The watchdog runs only while the device is a Libre 2 sensor connected directly, until the proxy is
    /// discarded
    private func updateSilentLinkWatchdog() {
        guard activePlugin is Libre2DirectTransmitter, !wantsToTerminate else {
            silentLinkTimer?.cancel()
            silentLinkTimer = nil
            return
        }
        if silentLinkTimer == nil {
            startSilentLinkWatchdog()
        }
    }

    private func startSilentLinkWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: managerQueue)
        timer.schedule(deadline: .now() + Libre2LinkHealth.checkInterval, repeating: Libre2LinkHealth.checkInterval,
                       leeway: .seconds(10))
        timer.setEventHandler { [weak self] in
            self?.checkSilentLink(now: Date())
        }
        timer.resume()
        silentLinkTimer = timer
    }

    /// Libre 2 direct only: a sensor still connected that has stopped sending, or never sent its first packet,
    /// is disconnected, and the usual reconnect after a disconnection connects it again. Never once the user
    /// has disconnected, which pairing a new sensor over NFC does first.
    private func checkSilentLink(now: Date) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        guard activePlugin is Libre2DirectTransmitter, !wantsToTerminate, state != .DisconnectingDueToButtonPress,
              let peripheral, peripheral.state == .connected else {
            return
        }
        linkHealth.sawConnection(at: now)
        guard linkHealth.shouldRestart(now: now) else {
            return
        }
        if let lastPacket = linkHealth.lastPacket {
            deviceLog("No data from the sensor for \(Int(now.timeIntervalSince(lastPacket) / 60)) minutes although it is connected, reconnecting", type: .error)
        } else {
            deviceLog("No data from the sensor since it connected, reconnecting", type: .error)
        }
        linkHealth.didRestart(at: now)
        centralManager.cancelPeripheralConnection(peripheral)
    }

    func scanForDevices() {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        logger.debug("Scan for bluetoothdevice while internal state= \(String(describing: self.state)), bluetoothstate=\(String(describing: self.centralManager.state))")

        guard centralManager.state == .poweredOn else {
            return
        }

        logger.debug("Before scan for libre bluetooth device while central manager state was  \(String(describing: self.centralManager.state.rawValue)))")

        let scanForAllServices = false

        // this will search for all peripherals. Guaranteed to work
        if scanForAllServices {

            logger.debug("Scanning for all services:")
            centralManager.scanForPeripherals(withServices: nil, options: nil)
        } else {
            // This is what we should have done
            // Here we optimize by scanning only for relevant services
            // However, this doesn't work correctly with both miaomiao and bubble
            let services = LibreTransmitters.all.getServicesForDiscovery()
            deviceLog("Scanning for devices with services \(services.map(\.uuidString).joined(separator: ", "))") {
                logger.debug("Scanning for specific services: \(String(describing: services.map { $0.uuidString }))")
            }
            centralManager.scanForPeripherals(withServices: services, options: nil)

        }

        state = .Scanning
    }

    private func reset() {
        logger.debug("manager is resetting the activeplugin")

        self.activePlugin?.reset()
    }

    private func connect(force forceConnect: Bool = false, advertisementData: [String: Any]?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        logger.debug("connect while state: \(String(describing: self.state.rawValue))")
        if centralManager.isScanning {
            centralManager.stopScan()
        }
        if state == .DisconnectingDueToButtonPress && !forceConnect {

            deviceLog("Not connecting: disconnected by the user") {
                logger.debug("Connect aborted, user has actively disconnected and a reconnect was not forced")
            }
            return
        }

        if let peripheral = self.peripheral {
            peripheral.delegate = self

            if activePlugin?.canSupportPeripheral(peripheral) == true {
                // when reaching this part,
                // we are sure the peripheral is reconnecting and therefore needs reset

                deviceLog("Connecting to \(peripheral.name ?? "the device") again") {
                    logger.debug("Connecting to known device with known plugin")
                }

                self.reset()

                centralManager.connect(peripheral, options: nil)
                state = .Connecting
            } else if let plugin = LibreTransmitters.getSupportedPlugins(peripheral)?.first {
                self.activePlugin = plugin.init(delegate: self, advertisementData: advertisementData)

                deviceLog("Connecting to \(peripheral.name ?? "a new device") as \(plugin.shortTransmitterName)") {
                    logger.debug("Connecting to new device with known plugin")
                }

                // only connect to devices we can support (i.e. devices that has a suitable plugin)
                centralManager.connect(peripheral, options: nil)
                state = .Connecting
            } else {
                deviceLog("Not connecting to \(peripheral.name ?? "the device"): no supported transmitter", type: .error)
                state = .UnknownDevice
            }
        }
    }

    func disconnectManually() {
        dispatchPrecondition(condition: .notOnQueue(managerQueue))
        logger.debug("Disconnect manually while state \(String(describing: self.state))" )

        managerQueue.sync {
            switch self.state {
            case .Connected, .Connecting, .Notifying, .Scanning:
                self.state = .DisconnectingDueToButtonPress  // to avoid reconnect in didDisconnetPeripheral

                self.wantsToTerminate = true
            default:
                break
            }

            if centralManager.isScanning {
                logger.debug("Stopping scan")
                centralManager.stopScan()
            }
            if let peripheral {
                centralManager.cancelPeripheralConnection(peripheral)
            }
            // Libre 2 direct: the manager discards the proxy after this, so nothing it started may act later,
            // and its central manager, which has the restore identifier a new proxy uses too, gets no more events
            if servesLibre2Direct {
                wantsToTerminate = true
                silentLinkTimer?.cancel()
                silentLinkTimer = nil
                peripheral?.delegate = nil
                centralManager.delegate = nil
            }
        }
    }

    // MARK: - CBCentralManagerDelegate

     public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        deviceLog("Bluetooth is \(Self.describe(central.state))", type: [.poweredOn, .poweredOff].contains(central.state) ? .connection : .error) {
            logger.debug("Central Manager did update state to \(String(describing: central.state.rawValue))")
        }

        switch central.state {
        case .poweredOff:
            state = .powerOff
        case .resetting, .unauthorized, .unknown, .unsupported:
            logger.debug("Central Manager was either .poweredOff, .resetting, .unauthorized, .unknown, .unsupported:  \(String(describing: central.state))")
            state = central.state == .unauthorized ? .unauthorized : .Unassigned

            if central.state == .resetting, let peripheral = self.peripheral {
                deviceLog("Bluetooth is resetting, cancelling the connection") {
                    logger.debug("Central Manager resetting, will cancel peripheral connection")
                }
                central.cancelPeripheralConnection(peripheral)
                self.peripheral = nil
            }

            if central.isScanning {
                central.stopScan()
            }
        case .poweredOn:

            if state == .DisconnectingDueToButtonPress {
                logger.debug("Central Manager was powered on but sensorstate was DisconnectingDueToButtonPress: \(String(describing: central.state))")

                return
            }

            logger.debug("Central Manager was powered on")

            // not sure if needed, but can be helpful when state is restored
            if let peripheral, delegate != nil {
                // do not scan if already connected
                switch peripheral.state {
                case .disconnected, .disconnecting:
                    deviceLog("Bluetooth is on, connecting to \(peripheral.name ?? "the device")") {
                        logger.debug("Central Manager was powered on, peripheral state is disconnecting")
                    }
                    self.connect(advertisementData: nil)
                case .connected, .connecting:
                    // Logged once the plugin is known: a restored connection has none yet
                    if !servesLibre2Direct {
                        logger.debug("Central Manager was powered on, peripheral state is connected/connecting, renewing plugin")
                    }

                    // This is necessary
                    // Normally the connect() method would have set the correct plugin,
                    // however when we hit this path, it is likely a state restoration
                    let renewsPlugin = self.activePlugin == nil || self.activePlugin?.canSupportPeripheral(peripheral) == false
                    if renewsPlugin {
                        let plugin = LibreTransmitters.getSupportedPlugins(peripheral)?.first
                        self.activePlugin = plugin?.init(delegate: self, advertisementData: nil)

                        logger.debug("Central Manager was powered on, peripheral state is connected/connecting, stopping scan")
                        if central.isScanning && peripheral.state == .connected {
                            central.stopScan()
                        }
                        if peripheral.delegate == nil {
                            logger.debug("Central Manager was powered on, peripheral delegate was nil")

                        }
                    }
                    if Self.lostGen2Session(renewsPlugin: renewsPlugin, isLibre2Direct: isLibre2Direct,
                                            isConnected: peripheral.state == .connected,
                                            securityGeneration: UserDefaults.standard.preSelectedSensor?.securityGeneration) {
                        deviceLog("\(peripheral.name ?? "The sensor") is still connected from before the app started, reconnecting for a new session")
                        central.cancelPeripheralConnection(peripheral)
                        return
                    }
                    deviceLog("Bluetooth is on and \(peripheral.name ?? "the device") is still \(peripheral.state == .connected ? "connected" : "connecting"), discovering its services again")

                    if let serviceUUIDs, !serviceUUIDs.isEmpty {
                        peripheral.discoverServices(serviceUUIDs) // good practice to just discover the services, needed
                    } else {
                        deviceLog("Bluetooth is on, but there is no transmitter type to discover services for", type: .error) {
                            logger.debug("Central Manager was powered on, could not discover services")
                        }

                    }

                default:
                    logger.debug("Central Manager already connected")
                }
            } else {

                if let preselected = UserDefaults.standard.preSelectedDevice,
                   let uuid = UUID(uuidString: preselected),
                   let newPeripheral = centralManager.retrievePeripherals(withIdentifiers: [uuid]).first,
                   let plugin = LibreTransmitters.getSupportedPlugins(newPeripheral)?.first {
                    if !(plugin is Libre2DirectTransmitter.Type) {
                        logger.debug("Central Manager was powered on, directly connecting to already known peripheral \(newPeripheral): \(String(describing: self.state))")
                    }
                    self.peripheral = newPeripheral
                    self.peripheral?.delegate = self

                    self.activePlugin = plugin.init(delegate: self, advertisementData: nil)
                    deviceLog("Bluetooth is on, connecting directly to the known device \(newPeripheral.name ?? newPeripheral.identifier.uuidString)")

                    managerQueue.async {
                        self.state = .Connecting
                        self.centralManager.connect(newPeripheral, options: nil)

                    }

                } else {
                    // state should be nassigned here
                    logger.debug("Central Manager was powered on, scanningfordevice: \(String(describing: self.state))")
                    scanForDevices() // power was switched on, while app is running -> reconnect.

                }

            }
        @unknown default:
            fatalError("libre bluetooth state unhandled")
        }
    }

    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        logger.debug("Central Manager will restore state to \(String(describing: dict.debugDescription))")
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]
        deviceLog("iOS restored the Bluetooth state with \(restored?.count ?? 0) device(s)")

        guard self.peripheral == nil else {
            logger.debug("Central Manager tried to restore state while already connected")
            return
        }

        guard let preselected = UserDefaults.standard.preSelectedDevice else {
            logger.debug("Central Manager tried to restore state but no device was preselected")
            return
        }

        guard let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else {
            deviceLog("No device to restore, scanning") {
                logger.debug("Central Manager tried to restore state but no peripheral found")
            }
            self.scanForDevices()
            return
        }

        defer {
            self.libreManagerDidRestoreState(found: peripherals, connected: self.peripheral)
        }

        let restorablePeripheral = peripherals.first(where: { $0.identifier.uuidString == preselected })

        guard let peripheral = restorablePeripheral else {
            deviceLog("The selected device was not among the restored ones")
            return
        }

        self.peripheral = peripheral
        peripheral.delegate = self

        switch peripheral.state {
        case .disconnected, .disconnecting:
            deviceLog("Restored \(peripheral.name ?? "the device") disconnected, connecting") {
                logger.debug("Central Manager tried to restore state from disconnected peripheral")
            }
            state = .Disconnected
            self.connect(advertisementData: nil)
        case .connecting:
            deviceLog("Restored \(peripheral.name ?? "the device") while connecting") {
                logger.debug("Central Manager tried to restore state from connecting peripheral")
            }
            state = .Connecting
        case .connected:
            deviceLog("Restored \(peripheral.name ?? "the device") connected") {
                logger.debug("Central Manager tried to restore state from connected peripheral, letting centralManagerDidUpdateState() do the rest of the job")
            }
            // the idea here is to let centralManagerDidUpdateState() do the heavy lifting
            // after all, we did assign the periheral.delegate to self earlier

            // that means the following is not necessary:
            // state = .Connected
            // peripheral.discoverServices(serviceUUIDs) // good practice to just discover the services, needed
        @unknown default:
            fatalError("Failed due to unkown default, Uwe!")
        }
    }
    
   
    /// Whether a name of the form ABBOTT<serial number> belongs to the sensor with this uid. The
    /// serial number's first character is the product family, so only the ten characters derived
    /// from the uid are compared.
    static func nameMatchesSerial(_ name: String, uid: Data) -> Bool {
        let prefix = "ABBOTT"
        guard name.uppercased().hasPrefix(prefix),
              let serial = SensorSerialNumber(withUID: uid, sensorFamily: .libre2)?.serialNumber,
              serial.count == 11 else {
            return false
        }
        let advertised = name.uppercased().dropFirst(prefix.count)
        return advertised.count == 11 && advertised.dropFirst() == serial.dropFirst()
    }

    private func verifyLibre2ManufacturerData(peripheral: CBPeripheral, selectedUid: Data ,advertisementData: [String: Any]) -> Bool {
        guard let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else {
            logger.debug("manufacturerData was not retrieved")
            return false
        }

        guard manufacturerData.count == 8 else {
            logger.debug("manufacturerData was of incorrect size: \(manufacturerData.count)")
            return false
        }
         logger.debug("manufacturerdata is: \(manufacturerData.hex)")

        var foundUUID = manufacturerData.subdata(in: 2..<8)
        foundUUID.append(contentsOf: [0x07, 0xe0])
        
        logger.debug("ManufacturerData: \(manufacturerData.hex), found uid: \(foundUUID.hex)")

        guard foundUUID == selectedUid && Libre2DirectTransmitter.canSupportPeripheral(peripheral) else {
            return false
        }
        
        return true
    }
    
    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        logger.debug("Did discover peripheral while state \(String(describing: self.state.rawValue)) with name: \(String(describing: peripheral.name)), wantstoterminate?: \(self.wantsToTerminate)")

        // Libre2:
        // during setup, we find the uid by scanning via nfc
        // first time connecting to a libre2 sensor via bluetooth we don't know its peripheral identifier
        // but since the uid is also part of the libre 2bluetooth advertismentdata we trade uid for

         if let selectedUid = UserDefaults.standard.preSelectedUid {
            logger.debug("Was asked to connect preselected libre2 by uid: \(selectedUid.hex), discovered devicename is: \(String(describing: peripheral.name))")

             let sensor = UserDefaults.standard.preSelectedSensor
             logger.debug("preselected sensor is: \(String(describing:sensor))")
             
             var verified = false
             
             // Starting in mid 2025, libre2 plus sensors in europe identify them self with
             // their mac address in the device name
             if let peripheralName = peripheral.name, let preselectedMac = sensor?.macAddress  {
                 verified = peripheralName.caseInsensitiveCompare(preselectedMac) == .orderedSame
                 logger.debug("Verifiying libre2 connection using mac address method:. \(verified)")
             }

             // Older sensors identify themselves as ABBOTT<serial number>
             if !verified, let peripheralName = peripheral.name {
                 verified = Self.nameMatchesSerial(peripheralName, uid: selectedUid)
                 logger.debug("Verifiying libre2 connection using serial number method: \(verified)")
             }
             
             if !verified {
                 verified = verifyLibre2ManufacturerData(peripheral: peripheral, selectedUid: selectedUid, advertisementData: advertisementData)
                 logger.debug("Verifiying libre2 connection using legacy manufacturerData method: \(verified)")
                     
             }
             
             if !verified {
                 // Searching by UID is only done for a Libre 2 sensor paired over NFC
                 logger.deviceLog("Found \(peripheral.name ?? "a device"), but it is not the paired sensor, not connecting",
                                  type: .connection, to: self)
                 return
             }

            // next time we search via bluetooth, let's identify the sensor with its bluetooth identifier
            UserDefaults.standard.preSelectedUid = nil
            UserDefaults.standard.preSelectedDevice = peripheral.identifier.uuidString
            UserDefaults.standard.libre2DirectDevice = peripheral.identifier.uuidString

            logger.deviceLog("Found the paired sensor as \(peripheral.name ?? "a device") with identifier \(peripheral.identifier.uuidString)",
                             type: .connection, to: self)
            self.peripheral = peripheral

            self.connect(force: true, advertisementData: advertisementData)

            return

        }

        if let preselected = UserDefaults.standard.preSelectedDevice {
            if peripheral.identifier.uuidString == preselected {
                deviceLog("Found the selected device \(peripheral.name ?? peripheral.identifier.uuidString)") {
                    logger.debug("Did connect to preselected \(String(describing: peripheral.name)) with identifier \(String(describing: peripheral.identifier.uuidString))")
                }
                self.peripheral = peripheral

                self.connect(force: true, advertisementData: advertisementData)
            } else {
                deviceLog("Found \(peripheral.name ?? peripheral.identifier.uuidString), not connecting: another device is selected") {
                    logger.info(
                    """
                    Did not connect to \(String(describing: peripheral.name)),
                    with identifier \(String(describing: peripheral.identifier.uuidString)),
                    because another device with identifier \(preselected) was selected
                    """)
                }
            }

            return
        } else {
            self.noLibreTransmitterSelected()
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        deviceLog("Connected to \(peripheral.name ?? "the device")") {
            logger.debug("Did connect peripheral while state \(String(describing: self.state.rawValue)) with name: \(String(describing: peripheral.name))")
        }
        if central.isScanning {
            central.stopScan()
        }
        state = .Connected
        linkHealth.didConnect()
        // self.lastConnectedIdentifier = peripheral.identifier.uuidString
        // Discover all Services. This might be helpful if writing is needed some time
        peripheral.discoverServices(serviceUUIDs)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        deviceLog("Could not connect to \(peripheral.name ?? "the device")\(error.map { ": \($0.localizedDescription)" } ?? "")", type: .error) {
            logger.debug("Did fail to connect peripheral while state: \(String(describing: self.state.rawValue))")
            if let error {
                logger.error("Did fail to connect peripheral error: \(error.localizedDescription)")
            }
        }
        state = .Disconnected
        if linkHealth.didFailToConnect() {
            reportConnectionProblem()
        }

        self.reconnect()
    }

    private func reconnect() {
        let withDelay = self.activePluginType?.requiresDelayedReconnect == true
        if withDelay {
            delayedReconnect()
            return
        }
        if activePlugin is Libre2DirectTransmitter {
            let wait = reconnectLoop.connectionEnded(at: Date())
            if wait > 0 {
                deviceLog("More than \(Libre2ReconnectLoop.maxEnds) connections ended within "
                          + "\(Int(Libre2ReconnectLoop.window / 60)) minutes, waiting before connecting again")
                libre2DelayedReconnect(wait)
                return
            }
        }
        reconnectImmediately()
    }

    private func reconnectImmediately() {
        deviceLog("Reconnecting now")
        self.connect(advertisementData: nil)
    }

    /// For the transmitters that need it (`requiresDelayedReconnect`)
    private func delayedReconnect(_ seconds: Double = 7) {
        state = .DelayedReconnect

        logger.debug("Will reconnect peripheral in  \(String(describing: seconds)) seconds")
        self.reset()
        // attempt to avoid IOS killing app because of cpu usage.
        // postpone connecting for x seconds
        DispatchQueue.global(qos: .utility).async { [weak self] in
            Thread.sleep(forTimeInterval: seconds)
            self?.managerQueue.sync {
                self?.connect(advertisementData: nil)
            }
        }
    }

    /// Libre 2 direct, backing off from a reconnect loop. iOS holds the connection request, so the sensor
    /// still wakes the app if it is suspended during the wait, which a timer here would not survive. iOS
    /// ignores the delay while the app is in the foreground, and takes only whole seconds.
    private func libre2DelayedReconnect(_ seconds: TimeInterval) {
        guard let peripheral else {
            return
        }
        deviceLog("Reconnecting in \(Int(seconds)) seconds, or now if the app is open")
        self.reset()
        peripheral.delegate = self
        centralManager.connect(peripheral, options: [CBConnectPeripheralOptionStartDelayKey: NSNumber(value: Int(seconds))])
        state = .DelayedReconnect
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        let ending = Libre2Disconnection(error: error)
        if servesLibre2Direct {
            if let error {
                deviceLog("Disconnected from \(peripheral.name ?? "the device"): \(error.localizedDescription)",
                          type: ending == .routine ? .connection : .error)
            } else {
                deviceLog("Disconnected from \(peripheral.name ?? "the device")")
            }
        } else {
            logger.debug("Did disconnect peripheral while state: \(String(describing: self.state.rawValue)))")
            if let error {
                logger.error("Did disconnect peripheral error: \(error.localizedDescription)")
            }
        }
        if linkHealth.didDisconnect(ending), state != .DisconnectingDueToButtonPress {
            reportConnectionProblem()
        }

        switch state {
        case .DisconnectingDueToButtonPress:
            state = .Disconnected
            self.wantsToTerminate = true

        default:
            state = .Disconnected
            self.reconnect()

            //    scanForMiaoMiao()
        }
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        logger.debug("Did discover services. is plugin nil? \((self.activePlugin == nil ? "nil" : "not nil"))")
        if let error {
            deviceLog("Could not discover services: \(error.localizedDescription)", type: .error) {
                logger.error("Did discover services error: \(error.localizedDescription)")
            }
        }
        deviceLog("Found services: \((peripheral.services ?? []).map(\.uuid.uuidString).joined(separator: ", "))")

        if let services = peripheral.services {
            for service in services {
                let toDiscover = [writeCharachteristicUUID, notifyCharacteristicUUID].compactMap { $0 }

                logger.debug("Will discover : \(String(describing: toDiscover.count)) Characteristics for service \(String(describing: service.debugDescription))")

                if !toDiscover.isEmpty {
                    peripheral.discoverCharacteristics(toDiscover, for: service)

                    logger.debug("Did discover service: \(String(describing: service.debugDescription))")
                }
            }
        }
    }

    func didDiscoverNotificationCharacteristic(_ peripheral: CBPeripheral, notifyCharacteristic characteristic: CBCharacteristic) {

        logger.debug("Did discover characteristic: \(String(describing: characteristic.debugDescription)) and asking activeplugin to handle it as a notification Characteristic")

        self.activePlugin?.didDiscoverNotificationCharacteristic(peripheral, notifyCharacteristic: characteristic)

    }

    func didDiscoverWriteCharacteristic(_ peripheral: CBPeripheral, writeCharacteristic characteristic: CBCharacteristic) {
        writeCharacteristic = characteristic
        logger.debug("Did discover characteristic: \(String(describing: characteristic.debugDescription)) and asking activeplugin to handle it as a write Characteristic")
        self.activePlugin?.didDiscoverWriteCharacteristics(peripheral, writeCharacteristics: characteristic)

    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        logger.debug("Did discover characteristics for service \(String(describing: peripheral.name))")

        if let error {
            deviceLog("Could not discover characteristics in \(service.uuid.uuidString): \(error.localizedDescription)", type: .error) {
                logger.error("Did discover characteristics for service error: \(error.localizedDescription)")
            }
        }

        if let characteristics = service.characteristics {
            deviceLog("Found characteristics in \(service.uuid.uuidString): \(characteristics.map(\.uuid.uuidString).joined(separator: ", "))")
            for characteristic in characteristics {

                logger.debug("Did discover characteristic: \(String(describing: characteristic.debugDescription))")
                if characteristic.properties.intersection(.notify) == .notify && characteristic.uuid == notifyCharacteristicUUID {
                    didDiscoverNotificationCharacteristic(peripheral, notifyCharacteristic: characteristic)
                }
                if characteristic.uuid == writeCharachteristicUUID {
                    didDiscoverWriteCharacteristic(peripheral, writeCharacteristic: characteristic)
                }
            }
        } else {
            deviceLog("Found no characteristics in \(service.uuid.uuidString)", type: .error) {
                logger.debug("Discovered characteristics, but no characteristics listed. There must be some error.")
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        logger.debug("Did update notification state for characteristic: \(String(describing: characteristic.debugDescription))")

        if let error {
            deviceLog("Could not enable notifications on \(characteristic.uuid.uuidString): \(error.localizedDescription)", type: .error) {
                logger.error("Peripheral did update notification state for characteristic: \(error.localizedDescription) with error")
            }
        } else {
            deviceLog("Notifications \(characteristic.isNotifying ? "on" : "off") for \(characteristic.uuid.uuidString)")
            self.reset()
            requestData()
            self.activePlugin?.didUpdateNotificationState(peripheral, characteristic: characteristic)
        }
        state = .Notifying
    }

    private var lastNotifyUpdate: Date?
    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))

        let now = Date()

        // We can expect thedevices to complete well within 5 seconds for all the telegrams combined in a session
        // it is therefore reasonable to expect the time between one telegram
        // to the other in the same session to be well within 6 seconds
        // this path will be hit when a telegram for some reason is dropped
        // in a session. Or that the user disconnecting and reconnecting during a transmission
        // By resetting here we ensure that the rxbuffer doesn't leak over into the next session
        // Leaking over into the next session, is however not a problem for consitency as we always check the CRC's anyway
        if let lastNotifyUpdate = self.lastNotifyUpdate, now > lastNotifyUpdate.addingTimeInterval(6) {
            logger.debug("there hasn't been any traffic to  the \((self.activePluginType?.shortTransmitterName).debugDescription) plugin for more than 10 seconds, so we reset now")
            self.reset()
        }

        logger.debug("Did update value for characteristic: \(String(describing: characteristic.debugDescription))")

        self.lastNotifyUpdate = now

        if let error {
            deviceLog("Could not receive a value from \(characteristic.uuid.uuidString): \(error.localizedDescription)", type: .error) {
                logger.error("Characteristic update error: \(error.localizedDescription)")
            }
        } else {
            // gen2 Libre 2 sensors deliver the challenge/session-info handshake on
            // the *write* characteristic (F001) and the 46-byte glucose packets on
            // the notify characteristic (F002); gen1 only ever notifies on F002
            // (its write characteristic has no notifications enabled, so it never
            // produces values here). The gen2 handler demultiplexes by message
            // length, so values from both characteristics route to the same place.
            if let value = characteristic.value,
               characteristic.uuid == notifyCharacteristicUUID || characteristic.uuid == writeCharachteristicUUID {
                if self.activePlugin == nil {
                    deviceLog("Received a value, but there is no transmitter to handle it", type: .error) {
                        logger.error("Characteristic update error: activeplugin was nil")
                    }
                }
                self.activePlugin?.updateValueForNotifyCharacteristics(value, peripheral: peripheral, writeCharacteristic: writeCharacteristic)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        dispatchPrecondition(condition: .onQueue(managerQueue))
        logger.debug("Did Write value \(String(describing: characteristic.value?.hexEncodedString())) for characteristic \(String(characteristic.debugDescription))")
        if let error {
            deviceLog("Could not write to \(characteristic.uuid.uuidString): \(error.localizedDescription)", type: .error)
        }
        self.activePlugin?.didWrite(peripheral, characteristics: characteristic)

    }

    /// Only for a Libre 2 sensor connected directly: a transmitter's own link to the sensor is not ours
    private func reportConnectionProblem() {
        guard activePlugin is Libre2DirectTransmitter else {
            return
        }
        let failures = linkHealth.failuresWithoutPacket
        deviceLog("\(failures) connections in a row gave no data, telling the user", type: .error)
        dispatchToDelegate { manager in
            manager.delegate?.libreDeviceConnectionKeepsFailing(failures: failures)
        }
    }

    /// Whether a connection iOS restored must be made again: a Gen 2 sensor keeps streaming in the session of
    /// the app's previous run, whose keys are gone, and answers no new handshake until it is disconnected
    static func lostGen2Session(renewsPlugin: Bool, isLibre2Direct: Bool, isConnected: Bool, securityGeneration: Int?) -> Bool {
        renewsPlugin && isLibre2Direct && isConnected && securityGeneration == 2
    }

    static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "on"
        case .poweredOff: return "off"
        case .resetting: return "resetting"
        case .unauthorized: return "not allowed for this app"
        case .unsupported: return "not supported on this phone"
        case .unknown: return "in an unknown state"
        @unknown default: return "in state \(state.rawValue)"
        }
    }

    func requestData() {
       guard let peripheral,
            let writeCharacteristic else {
                return
        }
        self.activePlugin?.requestData(writeCharacteristics: writeCharacteristic, peripheral: peripheral)
    }

    deinit {
        silentLinkTimer?.cancel()
        self.activePlugin = nil
        self.delegate = nil
        logger.debug("miaomiaomanager deinit called")
    }
}

extension LibreTransmitterProxyManager {
    public var manufacturer: String {
        activePluginType?.manufacturerer ?? "n/a"
    }

    var device: HKDevice? {
        HKDevice(
            name: "LibreTransmitter",
            manufacturer: manufacturer,
            model: nil, // latestSpikeCollector,
            hardwareVersion: self.metadata?.hardware,
            firmwareVersion: self.metadata?.firmware,
            softwareVersion: nil,
            localIdentifier: identifier?.uuidString,
            udiDeviceIdentifier: nil
        )
    }
}
