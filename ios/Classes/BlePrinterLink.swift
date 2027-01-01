// Yaash change (2027-01): Bluetooth Low Energy printing for iPhone.
//
// Android talks to these printers over Bluetooth Classic, which iPhone apps
// can't use. This file speaks to them over BLE instead and answers the same
// method calls as the Android code, so the app's print code is shared.

import CoreBluetooth
import Flutter
import UIKit

/// Passes a stream's events to Dart while Dart is listening.
final class EventSinkHolder: NSObject, FlutterStreamHandler {
  private(set) var sink: FlutterEventSink?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }
}

/// One Bluetooth LE connection to a printer. Everything runs on the main
/// queue, which Flutter channels require.
final class BlePrinterLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  let replies = EventSinkHolder()
  let states = EventSinkHolder()

  /// The numbers Android uses for "Bluetooth is on" and "off".
  private static let stateOn = 12
  private static let stateOff = 10

  /// Services that small thermal printers print through, best first.
  private static let printerServices: [CBUUID] = [
    CBUUID(string: "18F0"),
    CBUUID(string: "FF00"),
    CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
    CBUUID(string: "49535343-FE7D-4AE5-8FA9-9FAFD205E455"),
    CBUUID(string: "FFE0"),
    CBUUID(string: "FFF0"),
  ]

  /// Generic access, attributes, device information and battery.
  private static let standardServices: [CBUUID] = [
    CBUUID(string: "1800"), CBUUID(string: "1801"),
    CBUUID(string: "180A"), CBUUID(string: "180F"),
  ]

  /// Names printers commonly advertise.
  private static let printerName =
    "(?i)(print|thermal|receipt|^pos|posbox|^pb ?58|^mtp|^mpt|^ptp|^pt-?2|^rpp|^kpc|^xp-|^zj-|^mht|^spp-|^bt-?[58])"

  private static let scanSeconds: TimeInterval = 4
  private static let connectSeconds: TimeInterval = 8
  private static let largestPiece = 244
  /// How much goes out before the printer has to confirm a piece. Small
  /// enough for the memory of a cheap printer.
  private static let bytesPerConfirmation = 2048

  private struct Found {
    let id: UUID
    let name: String
    let signal: Int
    let looksLikePrinter: Bool
  }

  private struct Write {
    let data: Data
    var offset: Int
    let result: FlutterResult
  }

  /// Made on first use, so iPhone asks for Bluetooth permission only when the
  /// app starts looking for printers.
  private lazy var central: CBCentralManager = CBCentralManager(delegate: self, queue: nil)
  private var stateWaiters: [(CBManagerState) -> Void] = []

  private var seen: [UUID: CBPeripheral] = [:]
  private var found: [UUID: Found] = [:]
  private var scanResults: [FlutterResult] = []

  private var peripheral: CBPeripheral?
  private var writeCharacteristic: CBCharacteristic?

  private var connectResult: FlutterResult?
  private var connectTimer: DispatchWorkItem?
  private var servicesLeft = 0
  private var notificationsLeft = 0
  private var disconnectResult: FlutterResult?

  private var writes: [Write] = []
  /// A piece is on its way and the next one has to wait.
  private var busy = false
  /// iPhone's send queue is full; the next piece waits for room.
  private var waitingForRoom = false
  /// Sent since the printer last confirmed a piece.
  private var unconfirmedBytes = 0
  /// Counts the waits for room, so an old timer can't end a later wait.
  private var roomWaits = 0
  /// Room didn't come in time, so the next piece asks for confirmation.
  private var confirmNext = false
  /// Goes up when a connection ends, so late timers are ignored.
  private var generation = 0

  private var isLinked: Bool {
    return connectResult == nil && writeCharacteristic != nil && peripheral?.state == .connected
  }

  // MARK: - Bluetooth state

  private func whenStateKnown(_ action: @escaping (CBManagerState) -> Void) {
    let state = central.state
    if state == .unknown || state == .resetting {
      stateWaiters.append(action)
    } else {
      action(state)
    }
  }

  private func whenReady(_ result: @escaping FlutterResult, _ action: @escaping () -> Void) {
    whenStateKnown { state in
      switch state {
      case .poweredOn:
        action()
      case .unauthorized:
        result(Self.noPermission())
      default:
        result(FlutterError(code: "bluetooth_unavailable", message: "Bluetooth is turned off", details: nil))
      }
    }
  }

  private static func noPermission() -> FlutterError {
    return FlutterError(code: "no_permissions", message: "Bluetooth permission denied", details: nil)
  }

  func isAvailable(_ result: @escaping FlutterResult) {
    whenStateKnown { result($0 != .unsupported) }
  }

  func isOn(_ result: @escaping FlutterResult) {
    whenStateKnown { state in
      if state == .unauthorized {
        result(Self.noPermission())
      } else {
        result(state == .poweredOn)
      }
    }
  }

  func state(_ result: @escaping FlutterResult) {
    whenStateKnown { result($0 == .poweredOn ? Self.stateOn : Self.stateOff) }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    let state = central.state
    if state == .unknown || state == .resetting { return }
    if state != .poweredOn {
      connectionEnded("Bluetooth is turned off")
      seen.removeAll()
    }
    states.sink?(state == .poweredOn ? Self.stateOn : Self.stateOff)
    let waiters = stateWaiters
    stateWaiters.removeAll()
    waiters.forEach { $0(state) }
  }

  // MARK: - Looking for printers

  /// Scans for a few seconds. BLE printers need no pairing in Settings, so
  /// this stands in for Android's list of paired devices.
  func nearbyDevices(_ result: @escaping FlutterResult) {
    whenReady(result) {
      self.scanResults.append(result)
      if self.scanResults.count > 1 { return }

      self.found.removeAll()
      // A connected printer stops advertising, so add those first.
      if let current = self.peripheral, self.isLinked {
        self.remember(current, name: current.name, signal: 0, looksLikePrinter: true)
      }
      for device in self.central.retrieveConnectedPeripherals(withServices: Self.printerServices) {
        self.remember(device, name: device.name, signal: 0, looksLikePrinter: true)
      }

      self.central.scanForPeripherals(
        withServices: nil,
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanSeconds) { self.finishScan() }
    }
  }

  private func remember(_ device: CBPeripheral, name: String?, signal: Int, looksLikePrinter: Bool) {
    guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
    let id = device.identifier
    seen[id] = device
    let before = found[id]
    found[id] = Found(
      id: id,
      name: name,
      signal: max(signal, before?.signal ?? -127),
      looksLikePrinter: looksLikePrinter || (before?.looksLikePrinter ?? false))
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
    let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
    let looksLikePrinter =
      services.contains { Self.printerServices.contains($0) }
      || name?.range(of: Self.printerName, options: .regularExpression) != nil
    // 127 means the signal strength couldn't be read.
    let signal = RSSI.intValue == 127 ? -127 : RSSI.intValue
    remember(peripheral, name: name, signal: signal, looksLikePrinter: looksLikePrinter)
  }

  private func finishScan() {
    if central.state == .poweredOn { central.stopScan() }
    let list: [[String: Any]] = found.values
      .sorted { a, b in
        if a.looksLikePrinter != b.looksLikePrinter { return a.looksLikePrinter }
        return a.signal > b.signal
      }
      .map { device in
        return [
          "name": device.name,
          "address": device.id.uuidString,
          "type": 2,
          "isPrinter": device.looksLikePrinter,
        ]
      }
    let waiting = scanResults
    scanResults.removeAll()
    waiting.forEach { $0(list) }
  }

  // MARK: - Connecting

  func connect(_ address: String, _ result: @escaping FlutterResult) {
    whenReady(result) {
      if self.connectResult != nil || self.isLinked {
        result(FlutterError(code: "connect_error", message: "already connected", details: nil))
        return
      }
      guard let id = UUID(uuidString: address),
        let device = self.seen[id] ?? self.central.retrievePeripherals(withIdentifiers: [id]).first
      else {
        result(FlutterError(code: "connect_error", message: "device not found", details: nil))
        return
      }
      self.seen[id] = device
      self.peripheral = device
      self.writeCharacteristic = nil
      self.connectResult = result
      device.delegate = self

      let timer = DispatchWorkItem { [weak self] in self?.failConnect("timed out connecting") }
      self.connectTimer = timer
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectSeconds, execute: timer)
      self.central.connect(device, options: nil)
    }
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    guard peripheral === self.peripheral, connectResult != nil else {
      central.cancelPeripheralConnection(peripheral)
      return
    }
    peripheral.discoverServices(nil)
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    guard peripheral === self.peripheral else { return }
    failConnect(error?.localizedDescription ?? "failed to connect")
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard peripheral === self.peripheral, connectResult != nil else { return }
    let services = (peripheral.services ?? []).filter { !Self.standardServices.contains($0.uuid) }
    if error != nil || services.isEmpty {
      failConnect("no printing service")
      return
    }
    servicesLeft = services.count
    services.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard peripheral === self.peripheral, connectResult != nil, servicesLeft > 0 else { return }
    servicesLeft -= 1
    if servicesLeft == 0 { chooseCharacteristics(of: peripheral) }
  }

  private func chooseCharacteristics(of peripheral: CBPeripheral) {
    func rank(_ service: CBService) -> Int {
      return Self.printerServices.firstIndex(of: service.uuid) ?? Self.printerServices.count
    }
    let services = (peripheral.services ?? [])
      .filter { !Self.standardServices.contains($0.uuid) }
      .sorted { rank($0) < rank($1) }

    func canWrite(_ c: CBCharacteristic) -> Bool {
      return c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse)
    }
    func canNotify(_ c: CBCharacteristic) -> Bool {
      return c.properties.contains(.notify) || c.properties.contains(.indicate)
    }

    guard let service = services.first(where: { ($0.characteristics ?? []).contains(where: canWrite) }),
      let writer = (service.characteristics ?? []).first(where: canWrite)
    else {
      failConnect("no printing service")
      return
    }
    writeCharacteristic = writer

    // Listen for the printer's replies (paper out, cover open).
    var notifiers = (service.characteristics ?? []).filter(canNotify)
    if notifiers.isEmpty {
      notifiers = services.flatMap { $0.characteristics ?? [] }.filter(canNotify)
    }
    notificationsLeft = notifiers.count
    if notifiers.isEmpty {
      finishConnect()
      return
    }
    notifiers.forEach { peripheral.setNotifyValue(true, for: $0) }
    // Some printers never confirm; print without their replies then.
    let started = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      if self.generation == started { self.finishConnect() }
    }
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    guard peripheral === self.peripheral, connectResult != nil, notificationsLeft > 0 else { return }
    notificationsLeft -= 1
    if notificationsLeft == 0 { finishConnect() }
  }

  private func finishConnect() {
    guard let result = connectResult, writeCharacteristic != nil else { return }
    connectTimer?.cancel()
    connectTimer = nil
    connectResult = nil
    result(true)
  }

  private func failConnect(_ reason: String) {
    guard connectResult != nil else { return }
    if let device = peripheral, central.state == .poweredOn {
      central.cancelPeripheralConnection(device)
    }
    connectionEnded(reason)
  }

  // MARK: - Disconnecting

  /// Lets queued data go out first, as Android's disconnect does.
  func disconnect(_ result: @escaping FlutterResult) {
    guard isLinked, disconnectResult == nil else {
      result(FlutterError(code: "disconnection_error", message: "not connected", details: nil))
      return
    }
    disconnectResult = result
    if writes.isEmpty { closeLink() }
  }

  /// Closes at once and drops data that isn't sent yet.
  func abort(_ result: @escaping FlutterResult) {
    if let device = peripheral, central.state == .poweredOn {
      central.cancelPeripheralConnection(device)
    }
    connectionEnded("connection closed")
    result(true)
  }

  private func closeLink() {
    guard let device = peripheral else { return }
    central.cancelPeripheralConnection(device)
    let started = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      if self.generation == started { self.connectionEnded("connection closed") }
    }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    error: Error?
  ) {
    // A late report about an earlier connection must not end a new one.
    guard peripheral === self.peripheral, peripheral.state == .disconnected else { return }
    connectionEnded(error?.localizedDescription ?? "disconnected")
  }

  /// Forgets the connection and answers everything still waiting on it.
  private func connectionEnded(_ reason: String) {
    generation += 1
    connectTimer?.cancel()
    connectTimer = nil
    peripheral?.delegate = nil
    peripheral = nil
    writeCharacteristic = nil
    busy = false
    waitingForRoom = false
    unconfirmedBytes = 0
    confirmNext = false
    servicesLeft = 0
    notificationsLeft = 0

    let connecting = connectResult
    connectResult = nil
    let unsent = writes
    writes.removeAll()
    let disconnecting = disconnectResult
    disconnectResult = nil

    connecting?(FlutterError(code: "connect_error", message: reason, details: nil))
    unsent.forEach {
      $0.result(FlutterError(code: "write_error", message: "write failed: \(reason)", details: nil))
    }
    disconnecting?(true)
  }

  // MARK: - Sending

  /// Answers [result] once the printer has taken all of [data].
  func send(_ data: Data, _ result: @escaping FlutterResult) {
    guard isLinked else {
      result(FlutterError(code: "write_error", message: "not connected", details: nil))
      return
    }
    if data.isEmpty {
      result(true)
      return
    }
    writes.append(Write(data: data, offset: 0, result: result))
    sendNextPiece()
  }

  private func sendNextPiece() {
    guard !busy, !writes.isEmpty, let device = peripheral, let writer = writeCharacteristic else { return }
    let size = max(20, min(Self.largestPiece, device.maximumWriteValueLength(for: .withoutResponse)))
    busy = true

    if writer.properties.contains(.write) {
      // Waiting for the printer to confirm every piece is slow, so send about
      // 2 KB without waiting. The confirmed piece after it goes through in
      // order, which keeps a small printer's memory from being flooded and
      // shows that the printer is still there. The last piece of a write is
      // always confirmed, so send() still answers only once the printer has
      // it all.
      if writer.properties.contains(.writeWithoutResponse) {
        while !confirmNext,
          unconfirmedBytes + size < Self.bytesPerConfirmation,
          writes[0].data.count - writes[0].offset > size
        {
          if !device.canSendWriteWithoutResponse {
            waitForRoom()
            return
          }
          device.writeValue(takePiece(size), for: writer, type: .withoutResponse)
          unconfirmedBytes += size
        }
      }
      confirmNext = false
      unconfirmedBytes = 0
      device.writeValue(takePiece(size), for: writer, type: .withResponse)
      return
    }

    let started = generation
    if !device.canSendWriteWithoutResponse {
      waitForRoom()
      return
    }

    device.writeValue(takePiece(size), for: writer, type: .withoutResponse)
    // A short pause, so a small printer's memory isn't flooded.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
      if self.generation == started { self.pieceSent() }
    }
  }

  /// peripheralIsReady resumes sending; the timer covers a missed call.
  private func waitForRoom() {
    waitingForRoom = true
    roomWaits += 1
    let wait = roomWaits
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      guard self.roomWaits == wait, self.waitingForRoom else { return }
      self.confirmNext = true
      self.roomToSend()
    }
  }

  /// The next piece of the first write, at most [size] bytes.
  private func takePiece(_ size: Int) -> Data {
    let start = writes[0].offset
    let end = min(start + size, writes[0].data.count)
    writes[0].offset = end
    return writes[0].data.subdata(in: start..<end)
  }

  private func pieceSent() {
    busy = false
    if let first = writes.first, first.offset >= first.data.count {
      writes.removeFirst()
      first.result(true)
    }
    if writes.isEmpty && disconnectResult != nil {
      closeLink()
    } else {
      sendNextPiece()
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
    guard peripheral === self.peripheral, busy else { return }
    if let error = error {
      central.cancelPeripheralConnection(peripheral)
      connectionEnded(error.localizedDescription)
    } else {
      pieceSent()
    }
  }

  func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
    if peripheral === self.peripheral { roomToSend() }
  }

  private func roomToSend() {
    guard waitingForRoom else { return }
    waitingForRoom = false
    busy = false
    sendNextPiece()
  }

  // MARK: - Replies

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, let value = characteristic.value,
      // Latin-1 keeps every byte as one character, whatever its value.
      let text = String(data: value, encoding: .isoLatin1)
    else { return }
    replies.sink?(text)
  }

  // MARK: - Helpers

  func isConnected(_ result: FlutterResult) {
    result(isLinked)
  }

  func isDeviceConnected(_ address: String, _ result: FlutterResult) {
    result(isLinked && peripheral?.identifier.uuidString == address)
  }
}
