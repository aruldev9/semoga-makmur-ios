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

    /// Service BLE printer thermal yang umum diiklankan (v1.1.52).
    /// Daftar Ganti Printer dulu menampilkan SEMUA perangkat BLE
    /// di sekitar (MacBook, gimbal, perangkat tanpa nama) karena
    /// webapp memakai acceptAllDevices. Sekarang hanya perangkat
    /// yang mengiklankan service printer ini, service dari filter
    /// webapp, atau bernama printer dikenal yang ditampilkan.
    /// Pemindaian tetap tanpa filter service CoreBluetooth karena
    /// banyak printer (termasuk RPP02N) tidak mengiklankan UUID
    /// service-nya dan hanya dikenali dari namanya.
    private static let printerServiceUUIDs: Set<String> = [
        "18F0", // printer POS umum (karakteristik tulis 2AF1)
        "FF00", // printer thermal ESC/POS umum (tulis FF02)
        "FFE0", // modul UART BLE pada sebagian printer (FFE1)
        "FFF0", // printer thermal umum (FFF1/FFF2)
        "AE30", // printer label/thermal sebagian merek
        // ISSC transparent UART (Microchip), dipakai banyak
        // printer thermal BLE termasuk keluarga RPP.
        "49535343-FE7D-4AE5-8FA9-9FAFD205E455",
        // Nordic UART Service, dipakai sebagian printer BLE.
        "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    ]

    /// Service standar generik (rentang 18xx Bluetooth SIG,
    /// mis. baterai 180F / info perangkat 180A) tidak
    /// membuktikan perangkat adalah printer, jadi tidak
    /// dihitung walau webapp menyebutnya di optionalServices.
    /// 18F0 pengecualian: itu service printer POS.
    private static func isGenericServiceUUID(_ uuid: String) -> Bool {
        uuid.count == 4 && uuid.hasPrefix("18") && uuid != "18F0"
    }

    /// Samakan bentuk UUID: 000018F0-0000-1000-8000-00805F9B34FB
    /// dan 18F0 adalah service yang sama.
    private static func normalizedServiceUUID(_ uuid: CBUUID) -> String {
        let string = uuid.uuidString.uppercased()
        if string.hasPrefix("0000"),
           string.hasSuffix("-0000-1000-8000-00805F9B34FB") {
            return String(string.dropFirst(4).prefix(4))
        }
        return string
    }

    /// Apakah nama perangkat dikenali sebagai printer thermal/
    /// label/kasir. Pencocokan token supaya "POS" tidak ikut
    /// menangkap nama lain yang kebetulan mengandungnya.
    private static func isKnownPrinterName(_ name: String) -> Bool {
        let upper = name.uppercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if upper.isEmpty { return false }
        let containsTokens = [
            "PRINTER", "THERMAL", "RPP", "GOOJPRT", "XPRINTER",
            "CASHINO", "INNERPRINTER", "BTPRINTER", "EPSON",
            "STAR MICRONICS", "MPOP", "BIXOLON", "SEWOO",
            "CITIZEN", "SNBC", "GAINSCHA", "HOIN", "ZEBRA",
            "BROTHER", "YHD", "MTP-", "MTP_", "XP-", "XP_",
            "PT-", "PT_", "QL-", "QL_", "TM-", "TM_",
            "TSP", "GP-", "GP_", "ZC-", "ZC_", "RP-",
            "RP_", "POS-", "POS_", "POS ", " POS"
        ]
        if containsTokens.contains(where: { upper.contains($0) }) {
            return true
        }
        // Awalan model printer umum tanpa pemisah, mis. RPP02N
        // (sudah kena RPP), POS58, RP80, MTP2.
        let prefixes = ["POS", "RP0", "RP8", "MTP", "XP"]
        return prefixes.contains(where: { upper.hasPrefix($0) })
    }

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
        // Filter service eksplisit dari webapp dipakai apa adanya.
        // Tanpa filter service / acceptAllDevices: pindai semua
        // lalu saring printer di didDiscover (v1.1.52) — memindai
        // dengan filter service saja akan melewatkan printer yang
        // tidak mengiklankan UUID service-nya, termasuk RPP02N
        // yang hanya dikenali dari namanya.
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
            picker.statusText = "Izin Bluetooth ditolak. Aktifkan di Pengaturan iPhone > WMS > Bluetooth."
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
        // Saring nama sesuai filter webapp.
        if !filterNames.isEmpty && !filterNames.contains(name) { return }
        if !filterPrefixes.isEmpty &&
            !filterPrefixes.contains(where: { name.hasPrefix($0) }) { return }
        // Hanya printer yang tampil (v1.1.52): perangkat lain di
        // sekitar (MacBook, gimbal, perangkat tanpa nama, dll)
        // tidak ditampilkan walau webapp acceptAllDevices.
        // Lolos bila salah satu: printer tersimpan (supaya tetap
        // bisa dipilih ulang), filter nama eksplisit webapp
        // cocok, pemindaian sudah disaring service oleh
        // CoreBluetooth, mengiklankan service printer thermal /
        // service non-generik dari webapp, atau namanya dikenal
        // sebagai printer (mis. RPP02N).
        let advertised = ((advertisementData[
            CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
            + ((advertisementData[
                CBAdvertisementDataOverflowServiceUUIDsKey]
                as? [CBUUID]) ?? [])
        let advertisedStrings = Set(
            advertised.map { Self.normalizedServiceUUID($0) })
        let webappServices = Set(
            scanServiceUUIDs.map { Self.normalizedServiceUUID($0) })
            .filter { !Self.isGenericServiceUUID($0) }
        let savedId = UserDefaults.standard.string(forKey: savedIdKey)
        let isSaved = savedId == peripheral.identifier.uuidString
        let explicitNameMatch = !filterNames.isEmpty
            || !filterPrefixes.isEmpty
        let scanFilteredByService = !acceptAllDevices
            && !scanServiceUUIDs.isEmpty
        let advertisesPrinterService =
            !advertisedStrings.intersection(Self.printerServiceUUIDs).isEmpty
            || !advertisedStrings.intersection(webappServices).isEmpty
        guard isSaved || explicitNameMatch || scanFilteredByService
                || advertisesPrinterService
                || Self.isKnownPrinterName(name) else { return }
        discovered[peripheral.identifier] =
            (name: name.isEmpty ? "Printer Bluetooth" : name,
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

/// UI pemilih perangkat BLE gaya webapp kita (v1.1.44):
/// latar abu muda, kartu putih membulat, ikon printer di
/// kotak biru muda, tombol biru — sama gaya popup
/// Pengaturan Printer Kasir di POS, bukan daftar iOS polos.
final class BluetoothDevicePickerViewController: UITableViewController {
    var onSelect: ((UUID) -> Void)?
    var onCancel: (() -> Void)?
    var statusText = "Mencari printer Bluetooth di sekitar…"
    var devices: [(id: UUID, name: String, rssi: Int)] = []

    private let webBlue = UIColor(red: 0x1D / 255, green: 0x6F / 255,
                                  blue: 0xF2 / 255, alpha: 1)
    private let webBlueSoft = UIColor(red: 0xE4 / 255, green: 0xEF / 255,
                                      blue: 0xFF / 255, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Ganti Printer"
        navigationController?.navigationBar.prefersLargeTitles = false
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark",
                               withConfiguration: UIImage.SymbolConfiguration(
                                   pointSize: 13, weight: .semibold)),
                       for: .normal)
        close.tintColor = .label
        close.backgroundColor = UIColor.secondarySystemFill
        close.layer.cornerRadius = 17
        close.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        close.addTarget(self, action: #selector(cancelTapped),
                        for: .touchUpInside)
        navigationItem.rightBarButtonItem =
            UIBarButtonItem(customView: close)
        tableView.backgroundColor = UIColor(
            red: 0xF6 / 255, green: 0xF8 / 255, blue: 0xFC / 255, alpha: 1)
        if traitCollection.userInterfaceStyle == .dark {
            tableView.backgroundColor = UIColor(
                red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255,
                alpha: 1)
        }
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 86
        tableView.register(BluetoothDeviceCell.self,
                           forCellReuseIdentifier: "device")
        tableView.contentInset = UIEdgeInsets(top: 14, left: 0,
                                              bottom: 14, right: 0)
        tableView.tableHeaderView = headerView()
    }

    private func headerView() -> UIView {
        let header = UIView(frame: CGRect(x: 0, y: 0,
                                          width: view.bounds.width,
                                          height: 92))
        let card = UIView()
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 18
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.separator.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(card)
        let iconBox = UIView()
        iconBox.backgroundColor = webBlueSoft
        iconBox.layer.cornerRadius = 14
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconBox)
        let icon = UIImageView(image: UIImage(
            systemName: "printer.fill",
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: 22, weight: .medium)))
        icon.tintColor = webBlue
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(icon)
        let titleLabel = UILabel()
        titleLabel.text = "Pilih Printer Bluetooth"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(titleLabel)
        let subtitle = UILabel()
        subtitle.text = "Printer thermal BLE di sekitar, ketuk untuk memilih."
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 2
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(subtitle)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(
                equalTo: header.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(
                equalTo: header.trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: header.topAnchor),
            card.bottomAnchor.constraint(
                equalTo: header.bottomAnchor, constant: -6),
            iconBox.leadingAnchor.constraint(
                equalTo: card.leadingAnchor, constant: 16),
            iconBox.centerYAnchor.constraint(
                equalTo: card.centerYAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: 52),
            iconBox.heightAnchor.constraint(equalToConstant: 52),
            icon.centerXAnchor.constraint(
                equalTo: iconBox.centerXAnchor),
            icon.centerYAnchor.constraint(
                equalTo: iconBox.centerYAnchor),
            titleLabel.leadingAnchor.constraint(
                equalTo: iconBox.trailingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(
                equalTo: card.trailingAnchor, constant: -16),
            titleLabel.topAnchor.constraint(
                equalTo: card.topAnchor, constant: 18),
            subtitle.leadingAnchor.constraint(
                equalTo: titleLabel.leadingAnchor),
            subtitle.trailingAnchor.constraint(
                equalTo: titleLabel.trailingAnchor),
            subtitle.topAnchor.constraint(
                equalTo: titleLabel.bottomAnchor, constant: 4)
        ])
        return header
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
        let cell = tableView.dequeueReusableCell(
            withIdentifier: "device", for: indexPath)
            as! BluetoothDeviceCell
        cell.webBlue = webBlue
        cell.webBlueSoft = webBlueSoft
        if devices.isEmpty {
            cell.configureStatus(statusText)
            cell.selectionStyle = .none
        } else {
            let device = devices[indexPath.row]
            cell.configureDevice(name: device.name, rssi: device.rssi)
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

/// Sel kartu perangkat Ganti Printer (v1.1.50). Dulu kartu
/// dibuat dengan menggeser frame contentView di cellForRowAt:
/// layout tabel mengembalikan frame itu dan accessoryView
/// (pill Pilih) dihitung dari tepi sel, jadi kartu melebar
/// keluar layar dan pill-nya di luar kartu. Sekarang kartu
/// adalah subview sungguhan dengan constraint: margin 16pt
/// dari tepi layar, pill Pilih di dalam kartu kanan dengan
/// margin 16pt, label tidak pernah menabrak pill, jarak
/// antar kartu konsisten 10pt (5 atas + 5 bawah tiap sel).
final class BluetoothDeviceCell: UITableViewCell {
    var webBlue: UIColor = .systemBlue
    var webBlueSoft: UIColor = .systemBlue.withAlphaComponent(0.12)

    private let card = UIView()
    private let iconBox = UIView()
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let detailLabel = UILabel()
    private let pillLabel = UILabel()

    override init(style: UITableViewCell.CellStyle,
                  reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 18
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.separator.cgColor
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        iconBox.layer.cornerRadius = 14
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconBox)
        iconView.contentMode = .center
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(iconView)

        nameLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 1
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(nameLabel)

        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(detailLabel)

        pillLabel.text = "Pilih"
        pillLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        pillLabel.textColor = .white
        pillLabel.textAlignment = .center
        pillLabel.layer.cornerRadius = 14
        pillLabel.clipsToBounds = true
        pillLabel.translatesAutoresizingMaskIntoConstraints = false
        pillLabel.setContentCompressionResistancePriority(
            .required, for: .horizontal)
        card.addSubview(pillLabel)

        selectedBackgroundView = {
            let v = UIView()
            v.backgroundColor = .clear
            return v
        }()

        NSLayoutConstraint.activate([
            // Kartu di dalam margin layar, jarak antar kartu
            // konsisten: 5pt atas + 5pt bawah tiap sel.
            card.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -16),
            card.topAnchor.constraint(
                equalTo: contentView.topAnchor, constant: 5),
            card.bottomAnchor.constraint(
                equalTo: contentView.bottomAnchor, constant: -5),
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),

            iconBox.leadingAnchor.constraint(
                equalTo: card.leadingAnchor, constant: 14),
            iconBox.centerYAnchor.constraint(
                equalTo: card.centerYAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: 48),
            iconBox.heightAnchor.constraint(equalToConstant: 48),
            iconView.centerXAnchor.constraint(
                equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(
                equalTo: iconBox.centerYAnchor),

            // Pill Pilih di dalam kartu, kanan, margin 16pt.
            pillLabel.trailingAnchor.constraint(
                equalTo: card.trailingAnchor, constant: -16),
            pillLabel.centerYAnchor.constraint(
                equalTo: card.centerYAnchor),
            pillLabel.widthAnchor.constraint(equalToConstant: 62),
            pillLabel.heightAnchor.constraint(equalToConstant: 28),

            nameLabel.leadingAnchor.constraint(
                equalTo: iconBox.trailingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: pillLabel.leadingAnchor,
                constant: -12),
            nameLabel.topAnchor.constraint(
                equalTo: card.topAnchor, constant: 14),
            detailLabel.leadingAnchor.constraint(
                equalTo: nameLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: pillLabel.leadingAnchor,
                constant: -12),
            detailLabel.topAnchor.constraint(
                equalTo: nameLabel.bottomAnchor, constant: 3),
            detailLabel.bottomAnchor.constraint(
                lessThanOrEqualTo: card.bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        card.backgroundColor = highlighted ? webBlueSoft : .systemBackground
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        card.backgroundColor = selected ? webBlueSoft : .systemBackground
    }

    func configureDevice(name: String, rssi: Int) {
        iconBox.backgroundColor = webBlueSoft
        iconView.image = UIImage(
            systemName: "printer.fill",
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: 20, weight: .medium))
        iconView.tintColor = webBlue
        nameLabel.text = name
        nameLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 1
        detailLabel.text = "Bluetooth • Sinyal \(rssi) dBm"
        detailLabel.isHidden = false
        pillLabel.backgroundColor = webBlue
        pillLabel.isHidden = false
    }

    func configureStatus(_ text: String) {
        iconBox.backgroundColor = webBlueSoft
        iconView.image = UIImage(
            systemName: "antenna.radiowaves.left.and.right",
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: 20, weight: .medium))
        iconView.tintColor = webBlue
        nameLabel.text = text
        nameLabel.font = .systemFont(ofSize: 15)
        nameLabel.textColor = .secondaryLabel
        nameLabel.numberOfLines = 0
        detailLabel.text = nil
        detailLabel.isHidden = true
        pillLabel.isHidden = true
    }
}
