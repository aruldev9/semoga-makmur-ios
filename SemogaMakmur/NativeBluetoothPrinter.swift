import UIKit
import CoreBluetooth

/// Bridge Bluetooth Low Energy native untuk printer thermal kasir
/// (v1.1.23). WKWebView tidak punya Web Bluetooth, jadi
/// `navigator.bluetooth` di webapp POS dipolyfill di WebView.swift
/// dan diteruskan ke sini lewat WKScriptMessageHandler "bluetooth".
///
/// Cakupan yang ditiru dari Web Bluetooth:
/// requestDevice (filter services/name/namePrefix/acceptAllDevices,
/// optionalServices), getDevices (perangkat terakhir tersimpan),
/// gatt.connect/disconnect, getPrimaryService(s),
/// getCharacteristic(s), readValue, writeValue /
/// writeValueWithResponse / writeValueWithoutResponse,
/// startNotifications/stopNotifications, event
/// gattserverdisconnected + characteristicvaluechanged.
///
/// Catatan iOS: hanya BLE yang bisa diakses CoreBluetooth.
/// Printer Bluetooth Classic (SPP) tidak bisa dipakai aplikasi
/// iOS pihak ketiga — printer harus mendukung BLE (RPP02N dan
/// printer thermal ESC/POS BLE umum mendukungnya).
final class BluetoothPrinterBridge: NSObject, CBCentralManagerDelegate,
                                    CBPeripheralDelegate {
    /// Mengirim JS ke webview (resolve/reject/notify/disconnect).
    var evaluateJS: ((String) -> Void)?
    /// Penyedia view controller teratas untuk UI pemilih perangkat.
    var presenter: (() -> UIViewController?)?

    typealias Completion = ([String: Any]?, String?, String?) -> Void

    private var central: CBCentralManager?
    /// Perangkat yang pernah terlihat/dipakai, per identifier.
    private var knownPeripherals: [UUID: CBPeripheral] = [:]
    private var knownNames: [UUID: String] = [:]
    private var connectedPeripheral: CBPeripheral?

    // Keadaan requestDevice yang sedang berjalan.
    private var requestCompletion: Completion?
    private var picker: BluetoothDevicePickerViewController?
    private var discovered: [UUID: (name: String, rssi: Int)] = [:]
    private var scanServiceUUIDs: [CBUUID] = []
    private var filterNames: [String] = []
    private var filterPrefixes: [String] = []
    private var acceptAllDevices = false

    // Keadaan connect yang sedang berjalan.
    private var connectCompletion: Completion?
    private var connectTargetId: UUID?
    private var servicesAwaitingCharacteristics = 0
    private var connectTimeout: DispatchWorkItem?
    /// Connect ke perangkat tersimpan yang belum dikenal sistem:
    /// pindai sebentar mencari identifier itu.
    private var connectScanDeadline: Date?

    // Operasi baca/tulis/notify yang menunggu.
    private var readCompletions: [String: Completion] = [:]
    private var notifyCompletions: [String: Completion] = [:]
    private struct WriteJob {
        var chunks: [Data]
        var type: CBCharacteristicWriteType
        var characteristic: CBCharacteristic
        var completion: Completion
    }
    private var writeQueue: [WriteJob] = []
    private var writeInFlight = false

    private let savedIdKey = "semogaBluetoothPrinterId"
    private let savedNameKey = "semogaBluetoothPrinterName"

    // MARK: - Pesan dari JS

    func handle(body: [String: Any]) {
        guard let action = body["action"] as? String,
              let id = (body["id"] as? NSNumber)?.intValue else { return }
        let completion: Completion = { [weak self] result, errorName, message in
            self?.respond(id: id, result: result,
                          errorName: errorName, message: message)
        }
        switch action {
        case "getAvailability":
            // Jangan buat CBCentralManager hanya untuk ini: membuat
            // manager memicu prompt izin Bluetooth. Tanpa manager,
            // anggap tersedia; prompt muncul saat benar-benar dipakai.
            if let central = central {
                completion(["available": central.state == .poweredOn], nil, nil)
            } else {
                completion(["available": true], nil, nil)
            }
        case "getDevices":
            var devices: [[String: Any]] = []
            if let savedId = UserDefaults.standard.string(forKey: savedIdKey) {
                devices.append([
                    "id": savedId,
                    "name": UserDefaults.standard.string(forKey: savedNameKey) ?? ""
                ])
            }
            completion(["devices": devices], nil, nil)
        case "requestDevice":
            requestDevice(body: body, completion: completion)
        case "connect":
            guard let deviceId = body["deviceId"] as? String,
                  let uuid = UUID(uuidString: deviceId) else {
                completion(nil, "NetworkError", "ID perangkat Bluetooth tidak valid.")
                return
            }
            connect(to: uuid, completion: completion)
        case "disconnect":
            if let peripheral = connectedPeripheral {
                ensureCentral().cancelPeripheralConnection(peripheral)
            }
            completion([:], nil, nil)
        case "readValue":
            guard let characteristic = findCharacteristic(body: body) else {
                completion(nil, "NetworkError", "Karakteristik Bluetooth tidak ditemukan / belum tersambung.")
                return
            }
            readCompletions[characteristic.uuid.uuidString] = completion
            connectedPeripheral?.readValue(for: characteristic)
        case "writeValue":
            writeValue(body: body, completion: completion)
        case "startNotifications", "stopNotifications":
            guard let characteristic = findCharacteristic(body: body) else {
                completion(nil, "NetworkError", "Karakteristik Bluetooth tidak ditemukan / belum tersambung.")
                return
            }
            notifyCompletions[characteristic.uuid.uuidString] = completion
            connectedPeripheral?.setNotifyValue(
                action == "startNotifications", for: characteristic)
        default:
            completion(nil, "NotSupportedError", "Aksi Bluetooth tidak dikenal: \(action)")
        }
    }

    private func respond(id: Int, result: [String: Any]?,
                         errorName: String?, message: String?) {
        if let errorName = errorName {
            let payload: [String: Any] = [
                "name": errorName,
                "message": message ?? errorName
            ]
            guard let json = jsonString(payload) else { return }
            evaluateJS?("window.__semogaBtReject && window.__semogaBtReject(\(id), \(json));")
        } else {
            let json = jsonString(result ?? [:]) ?? "{}"
            evaluateJS?("window.__semogaBtResolve && window.__semogaBtResolve(\(id), \(json));")
        }
    }

    private func jsonString(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else { return nil }
        return string
    }

    private func ensureCentral() -> CBCentralManager {
        if let central = central { return central }
        let manager = CBCentralManager(delegate: self, queue: .main)
        central = manager
        return manager
    }

    // MARK: - requestDevice + pemilih perangkat

    private func requestDevice(body: [String: Any], completion: @escaping Completion) {
        if requestCompletion != nil {
            completion(nil, "InvalidStateError", "Pemilihan perangkat Bluetooth masih berlangsung.")
            return
        }
        acceptAllDevices = (body["acceptAllDevices"] as? NSNumber)?.boolValue == true
        filterNames = (body["names"] as? [String]) ?? []
        filterPrefixes = (body["namePrefixes"] as? [String]) ?? []
        let serviceStrings = (body["services"] as? [String]) ?? []
        scanServiceUUIDs = serviceStrings.map { CBUUID(string: $0) }
        discovered.removeAll()
        requestCompletion = completion

        let picker = BluetoothDevicePickerViewController()
        picker.onCancel = { [weak self] in
            self?.finishRequestDevice(selected: nil)
        }
        picker.onSelect = { [weak self] uuid in
            self?.finishRequestDevice(selected: uuid)
        }
        self.picker = picker
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .pageSheet
        if let top = presenter?() {
            top.present(navigation, animated: true)
        } else {
            finishRequestDevice(selected: nil)
            return
        }
        startScanIfPoweredOn()
        refreshPicker()
    }

    private func startScanIfPoweredOn() {
        let manager = ensureCentral()
        guard manager.state == .poweredOn else { return }
        // Filter service dari webapp dipakai apa adanya (generik,
        // tidak menghardcode UUID printer tertentu). Tanpa filter
        // service / acceptAllDevices: pindai semua, nama disaring
        // di didDiscover.
        let services: [CBUUID]? =
            (acceptAllDevices || scanServiceUUIDs.isEmpty) ? nil : scanServiceUUIDs
        manager.scanForPeripherals(withServices: services,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func refreshPicker() {
        guard let picker = picker else { return }
        let state = central?.state ?? .unknown
        switch state {
        case .poweredOn:
            picker.statusText = discovered.isEmpty
                ? "Mencari printer Bluetooth di sekitar… pastikan printer menyala."
                : "Pilih printer untuk disambungkan."
        case .poweredOff:
            picker.statusText = "Bluetooth iPhone mati. Nyalakan Bluetooth lalu coba lagi."
        case .unauthorized:
            picker.statusText = "Izin Bluetooth ditolak. Aktifkan di Pengaturan iPhone > Semoga Makmur > Bluetooth."
        case .unsupported:
            picker.statusText = "Perangkat ini tidak mendukung Bluetooth Low Energy."
        default:
            picker.statusText = "Menyiapkan Bluetooth…"
        }
        picker.devices = discovered
            .map { (id: $0.key, name: $0.value.name, rssi: $0.value.rssi) }
            .sorted { $0.rssi > $1.rssi }
        picker.reload()
    }

    private func finishRequestDevice(selected: UUID?) {
        central?.stopScan()
        let completion = requestCompletion
        requestCompletion = nil
        let pickerToDismiss = picker
        picker = nil
        pickerToDismiss?.dismiss(animated: true)
        guard let completion = completion else { return }
        guard let selected = selected else {
            completion(nil, "NotFoundError", "Pemilihan perangkat Bluetooth dibatalkan.")
            return
        }
        let name = knownNames[selected] ?? discovered[selected]?.name ?? ""
        saveLastDevice(id: selected, name: name)
        completion(["id": selected.uuidString, "name": name], nil, nil)
    }

    private func saveLastDevice(id: UUID, name: String) {
        UserDefaults.standard.set(id.uuidString, forKey: savedIdKey)
        if !name.isEmpty {
            UserDefaults.standard.set(name, forKey: savedNameKey)
        }
    }

    // MARK: - Connect / disconnect

    private func connect(to uuid: UUID, completion: @escaping Completion) {
        if let connected = connectedPeripheral,
           connected.identifier == uuid, connected.state == .connected {
            completion(connectResult(for: connected), nil, nil)
            return
        }
        if connectCompletion != nil {
            completion(nil, "InvalidStateError", "Penyambungan Bluetooth masih berlangsung.")
            return
        }
        connectCompletion = completion
        connectTargetId = uuid
        let manager = ensureCentral()
        let timeout = DispatchWorkItem { [weak self] in
            self?.failConnect(name: "NetworkError",
                              message: "Waktu menyambung ke printer habis. Pastikan printer menyala dan dekat.")
        }
        connectTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timeout)
        if manager.state == .poweredOn {
            beginConnect()
        }
        // Bila Bluetooth belum siap, centralManagerDidUpdateState
        // yang melanjutkan beginConnect.
    }

    private func beginConnect() {
        guard let uuid = connectTargetId, connectCompletion != nil else { return }
        let manager = ensureCentral()
        guard manager.state == .poweredOn else { return }
        var peripheral = knownPeripherals[uuid]
        if peripheral == nil {
            peripheral = manager.retrievePeripherals(withIdentifiers: [uuid]).first
        }
        if let peripheral = peripheral {
            knownPeripherals[uuid] = peripheral
            peripheral.delegate = self
            manager.connect(peripheral, options: nil)
        } else {
            // Perangkat tersimpan belum dikenal sistem (mis. sesudah
            // aplikasi dipasang ulang): pindai mencari identifier-nya.
            connectScanDeadline = Date().addingTimeInterval(10)
            manager.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    private func failConnect(name: String, message: String) {
        connectTimeout?.cancel()
        connectTimeout = nil
        connectScanDeadline = nil
        central?.stopScan()
        let completion = connectCompletion
        connectCompletion = nil
        connectTargetId = nil
        completion?(nil, name, message)
    }

    private func connectResult(for peripheral: CBPeripheral) -> [String: Any] {
        var services: [[String: Any]] = []
        for service in peripheral.services ?? [] {
            var characteristics: [[String: Any]] = []
            for characteristic in service.characteristics ?? [] {
                let properties = characteristic.properties
                characteristics.append([
                    "uuid": characteristic.uuid.uuidString.lowercased(),
                    "properties": [
                        "read": properties.contains(.read),
                        "write": properties.contains(.write),
                        "writeWithoutResponse": properties.contains(.writeWithoutResponse),
                        "notify": properties.contains(.notify),
                        "indicate": properties.contains(.indicate)
                    ]
                ])
            }
            services.append([
                "uuid": service.uuid.uuidString.lowercased(),
                "characteristics": characteristics
            ])
        }
        return [
            "id": peripheral.identifier.uuidString,
            "name": knownNames[peripheral.identifier] ?? peripheral.name ?? "",
            "services": services
        ]
    }

    private func findCharacteristic(body: [String: Any]) -> CBCharacteristic? {
        guard let peripheral = connectedPeripheral,
              peripheral.state == .connected,
              let serviceString = body["service"] as? String,
              let characteristicString = body["characteristic"] as? String
        else { return nil }
        let serviceUUID = CBUUID(string: serviceString)
        let characteristicUUID = CBUUID(string: characteristicString)
        for service in peripheral.services ?? [] where service.uuid == serviceUUID {
            for characteristic in service.characteristics ?? []
            where characteristic.uuid == characteristicUUID {
                return characteristic
            }
        }
        return nil
    }

    // MARK: - Tulis (dipotong per MTU)

    private func writeValue(body: [String: Any], completion: @escaping Completion) {
        guard let peripheral = connectedPeripheral,
              peripheral.state == .connected,
              let characteristic = findCharacteristic(body: body),
              let base64 = body["data"] as? String,
              let data = Data(base64Encoded: base64) else {
            completion(nil, "NetworkError", "Printer belum tersambung / data cetak tidak valid.")
            return
        }
        let withoutResponse =
            (body["withoutResponse"] as? NSNumber)?.boolValue == true
        let type: CBCharacteristicWriteType =
            withoutResponse ? .withoutResponse : .withResponse
        // Potong per MTU yang dinegosiasikan; dibatasi 200 byte
        // supaya buffer printer thermal kecil tidak meluap.
        let mtu = peripheral.maximumWriteValueLength(for: type)
        let chunkSize = max(20, min(mtu, 200))
        var chunks: [Data] = []
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            chunks.append(data.subdata(in: offset..<end))
            offset = end
        }
        if chunks.isEmpty { chunks.append(Data()) }
        writeQueue.append(WriteJob(chunks: chunks, type: type,
                                   characteristic: characteristic,
                                   completion: completion))
        pumpWriteQueue()
    }

    private func pumpWriteQueue() {
        guard !writeInFlight, !writeQueue.isEmpty,
              let peripheral = connectedPeripheral,
              peripheral.state == .connected else { return }
        writeInFlight = true
        sendNextChunk(peripheral: peripheral)
    }

    private func sendNextChunk(peripheral: CBPeripheral) {
        guard !writeQueue.isEmpty else {
            writeInFlight = false
            return
        }
        if writeQueue[0].chunks.isEmpty {
            let job = writeQueue.removeFirst()
            writeInFlight = false
            job.completion([:], nil, nil)
            pumpWriteQueue()
            return
        }
        let chunk = writeQueue[0].chunks.removeFirst()
        let job = writeQueue[0]
        if job.type == .withoutResponse && !peripheral.canSendWriteWithoutResponse {
            // Buffer kirim penuh: kembalikan chunk, tunggu
            // peripheralIsReady(toSendWriteWithoutResponse:).
            writeQueue[0].chunks.insert(chunk, at: 0)
            return
        }
        peripheral.writeValue(chunk, for: job.characteristic, type: job.type)
        if job.type == .withoutResponse {
            // Jeda singkat antar potongan supaya printer sempat
            // memproses; write with response menunggu callback.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
                guard let self = self,
                      let current = self.connectedPeripheral else { return }
                self.sendNextChunk(peripheral: current)
            }
        }
    }

    private func failPendingOperations(message: String) {
        for completion in readCompletions.values {
            completion(nil, "NetworkError", message)
        }
        readCompletions.removeAll()
        for completion in notifyCompletions.values {
            completion(nil, "NetworkError", message)
        }
        notifyCompletions.removeAll()
        for job in writeQueue {
            job.completion(nil, "NetworkError", message)
        }
        writeQueue.removeAll()
        writeInFlight = false
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if picker != nil {
            if central.state == .poweredOn {
                startScanIfPoweredOn()
            }
            refreshPicker()
        }
        if connectCompletion != nil {
            if central.state == .poweredOn {
                beginConnect()
            } else if central.state == .poweredOff ||
                        central.state == .unauthorized ||
                        central.state == .unsupported {
                failConnect(name: "NetworkError",
                            message: "Bluetooth tidak tersedia (mati / izin ditolak).")
            }
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? ""
        knownPeripherals[peripheral.identifier] = peripheral
        if !name.isEmpty {
            knownNames[peripheral.identifier] = name
        }
        // Connect ke perangkat tersimpan yang sedang dicari.
        if connectCompletion != nil, peripheral.identifier == connectTargetId {
            central.stopScan()
            connectScanDeadline = nil
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
            return
        }
        guard picker != nil else { return }
        // Saring nama sesuai filter webapp; tanpa filter nama,
        // tampilkan semua yang bernama (printer tanpa nama tetap
        // ditampilkan bila filter service yang menyaringnya).
        if !filterNames.isEmpty && !filterNames.contains(name) { return }
        if !filterPrefixes.isEmpty &&
            !filterPrefixes.contains(where: { name.hasPrefix($0) }) { return }
        discovered[peripheral.identifier] =
            (name: name.isEmpty ? "Perangkat Bluetooth" : name,
             rssi: RSSI.intValue)
        refreshPicker()
    }

    func centralManager(_ central: CBCentralManager,
                        didConnect peripheral: CBPeripheral) {
        connectedPeripheral = peripheral
        peripheral.delegate = self
        saveLastDevice(id: peripheral.identifier,
                       name: knownNames[peripheral.identifier] ?? peripheral.name ?? "")
        // Temukan semua service: webapp yang memilih service/
        // karakteristiknya (generik untuk UUID printer apa pun).
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        failConnect(name: "NetworkError",
                    message: error?.localizedDescription
                        ?? "Gagal menyambung ke printer Bluetooth.")
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        if connectedPeripheral?.identifier == peripheral.identifier {
            connectedPeripheral = nil
        }
        failPendingOperations(message: "Sambungan printer Bluetooth terputus.")
        if connectCompletion != nil,
           connectTargetId == peripheral.identifier {
            failConnect(name: "NetworkError",
                        message: error?.localizedDescription
                            ?? "Sambungan printer Bluetooth terputus.")
        }
        let payload: [String: Any] = ["id": peripheral.identifier.uuidString]
        if let json = jsonString(payload) {
            evaluateJS?("window.__semogaBtDisconnected && window.__semogaBtDisconnected(\(json));")
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        if services.isEmpty {
            finishConnect(peripheral: peripheral)
            return
        }
        servicesAwaitingCharacteristics = services.count
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        servicesAwaitingCharacteristics -= 1
        if servicesAwaitingCharacteristics <= 0 {
            finishConnect(peripheral: peripheral)
        }
    }

    private func finishConnect(peripheral: CBPeripheral) {
        connectTimeout?.cancel()
        connectTimeout = nil
        let completion = connectCompletion
        connectCompletion = nil
        connectTargetId = nil
        completion?(connectResult(for: peripheral), nil, nil)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        let key = characteristic.uuid.uuidString
        let base64 = characteristic.value?.base64EncodedString() ?? ""
        if let completion = readCompletions.removeValue(forKey: key) {
            if let error = error {
                completion(nil, "NetworkError", error.localizedDescription)
            } else {
                completion(["data": base64], nil, nil)
            }
            return
        }
        // Notifikasi karakteristik.
        let payload: [String: Any] = [
            "id": peripheral.identifier.uuidString,
            "service": characteristic.service?.uuid.uuidString.lowercased() ?? "",
            "characteristic": characteristic.uuid.uuidString.lowercased(),
            "data": base64
        ]
        if let json = jsonString(payload) {
            evaluateJS?("window.__semogaBtNotify && window.__semogaBtNotify(\(json));")
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard writeInFlight, !writeQueue.isEmpty else { return }
        if let error = error {
            let job = writeQueue.removeFirst()
            writeInFlight = false
            job.completion(nil, "NetworkError", error.localizedDescription)
            pumpWriteQueue()
            return
        }
        sendNextChunk(peripheral: peripheral)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if writeInFlight {
            sendNextChunk(peripheral: peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        let key = characteristic.uuid.uuidString
        guard let completion = notifyCompletions.removeValue(forKey: key)
        else { return }
        if let error = error {
            completion(nil, "NetworkError", error.localizedDescription)
        } else {
            completion([:], nil, nil)
        }
    }
}

/// UI pemilih perangkat BLE sederhana: daftar perangkat terdekat
/// (nama + kekuatan sinyal), ketuk untuk memilih, Batal untuk
/// membatalkan requestDevice.
final class BluetoothDevicePickerViewController: UITableViewController {
    var onSelect: ((UUID) -> Void)?
    var onCancel: (() -> Void)?
    var statusText = "Mencari printer Bluetooth di sekitar…"
    var devices: [(id: UUID, name: String, rssi: Int)] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Pilih Printer Bluetooth"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self,
            action: #selector(cancelTapped))
        // Sel dibuat manual gaya subtitle (nama + sinyal).
    }

    @objc private func cancelTapped() {
        onCancel?()
    }

    func reload() {
        if isViewLoaded {
            tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView,
                            numberOfRowsInSection section: Int) -> Int {
        max(devices.count, 1)
    }

    override func tableView(_ tableView: UITableView,
                            cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "device")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "device")
        if devices.isEmpty {
            cell.textLabel?.text = statusText
            cell.textLabel?.numberOfLines = 0
            cell.detailTextLabel?.text = nil
            cell.accessoryType = .none
            cell.selectionStyle = .none
        } else {
            let device = devices[indexPath.row]
            cell.textLabel?.text = device.name
            cell.detailTextLabel?.text = "Sinyal \(device.rssi) dBm"
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        }
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < devices.count else { return }
        onSelect?(devices[indexPath.row].id)
    }
}
