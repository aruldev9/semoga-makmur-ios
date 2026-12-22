import UIKit
import AVFoundation
import AudioToolbox

/// Layar scanner barcode/QR native (AVFoundation).
///
/// Ditampilkan full-screen di atas webview saat webapp meminta kamera
/// lewat getUserMedia (lihat bridge scanner di WebView.swift). Hasil
/// bacaan dikirim balik ke webapp lewat callback; pengguna tidak
/// mengetik apa pun. Scanner web di dalam halaman tidak dipakai sama
/// sekali, jadi buka-tutup kamera terasa seperti aplikasi native dan
/// pembacaan barcode jauh lebih cepat/akurat daripada kamera web.
final class NativeScannerViewController: UIViewController,
                                         AVCaptureMetadataOutputObjectsDelegate {

    /// Dipanggil sekali saat barcode/QR terbaca.
    var onResult: ((String) -> Void)?
    /// Dipanggil saat pengguna menutup scanner tanpa hasil.
    var onCancel: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "id.semogamakmur.scanner.session")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var captureDevice: AVCaptureDevice?
    /// Menjaga callback hanya terpanggil sekali.
    private var finished = false
    private var torchOn = false

    private let aimFrameView = UIView()
    private let hintLabel = UILabel()
    private let torchButton = UIButton(type: .system)
    private let focusView = UIView()
    private let deniedView = UIView()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        // Full-screen harus ditentukan sebelum presentasi dimulai.
        // Menyetelnya di viewDidLoad terlambat: iOS sudah memutuskan
        // gaya sheet, sehingga kamera tidak memenuhi layar.
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        modalPresentationStyle = .fullScreen
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        buildInterface()
        observeSessionNotifications()
        let tap = UITapGestureRecognizer(target: self, action: #selector(focusTapped(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        checkCameraPermissionAndStart()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        // Bingkai bidik: kotak di tengah, lebar 78% layar, rasio lebar.
        let width = min(view.bounds.width * 0.78, 340)
        let height = width * 0.72
        aimFrameView.frame = CGRect(x: (view.bounds.width - width) / 2,
                                    y: (view.bounds.height - height) / 2 - 30,
                                    width: width, height: height)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
        setTorch(on: false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !finished && (isBeingDismissed || isMovingFromParent) {
            finished = true
            let callback = onCancel
            onCancel = nil
            onResult = nil
            callback?()
        }
    }

    // MARK: - Antarmuka

    private func buildInterface() {
        // Bingkai bidik.
        aimFrameView.layer.borderColor = UIColor.systemGreen.cgColor
        aimFrameView.layer.borderWidth = 3
        aimFrameView.layer.cornerRadius = 16
        aimFrameView.isUserInteractionEnabled = false
        view.addSubview(aimFrameView)

        hintLabel.text = "Arahkan kamera ke barcode / QR"
        hintLabel.textColor = .white
        hintLabel.font = .systemFont(ofSize: 16, weight: .medium)

        focusView.layer.borderColor = UIColor.systemYellow.cgColor
        focusView.layer.borderWidth = 2
        focusView.layer.cornerRadius = 8
        focusView.isHidden = true
        focusView.isUserInteractionEnabled = false
        view.addSubview(focusView)
        hintLabel.textAlignment = .center
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        // Tombol tutup (kiri atas).
        let closeButton = makeRoundButton(systemName: "xmark",
                                          accessibilityLabel: "Tutup scanner")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        // Tombol senter (kanan atas).
        torchButton.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
        torchButton.tintColor = .white
        torchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        torchButton.layer.cornerRadius = 24
        torchButton.accessibilityLabel = "Senter"
        torchButton.translatesAutoresizingMaskIntoConstraints = false
        torchButton.addTarget(self, action: #selector(torchTapped), for: .touchUpInside)
        view.addSubview(torchButton)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            closeButton.widthAnchor.constraint(equalToConstant: 48),
            closeButton.heightAnchor.constraint(equalToConstant: 48),

            torchButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            torchButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            torchButton.widthAnchor.constraint(equalToConstant: 48),
            torchButton.heightAnchor.constraint(equalToConstant: 48),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -48),
            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])

        buildDeniedView()
    }

    private func makeRoundButton(systemName: String, accessibilityLabel: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: systemName), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        button.layer.cornerRadius = 24
        button.accessibilityLabel = accessibilityLabel
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// Tampilan bila izin kamera ditolak: pesan + tombol ke Pengaturan.
    private func buildDeniedView() {
        deniedView.backgroundColor = .black
        deniedView.isHidden = true
        deniedView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(deniedView)

        let title = UILabel()
        title.text = "Izin kamera belum diberikan"
        title.textColor = .white
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.textAlignment = .center
        title.numberOfLines = 0

        let message = UILabel()
        message.text = "Semoga Makmur membutuhkan kamera untuk memindai barcode. Aktifkan izin kamera di Pengaturan iPhone > Semoga Makmur > Kamera."
        message.textColor = UIColor.white.withAlphaComponent(0.8)
        message.font = .systemFont(ofSize: 15)
        message.textAlignment = .center
        message.numberOfLines = 0

        let settingsButton = UIButton(type: .system)
        settingsButton.setTitle("Buka Pengaturan", for: .normal)
        settingsButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        settingsButton.backgroundColor = .systemBlue
        settingsButton.setTitleColor(.white, for: .normal)
        settingsButton.layer.cornerRadius = 12
        settingsButton.addTarget(self, action: #selector(openSettingsTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [title, message, settingsButton])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        deniedView.addSubview(stack)

        NSLayoutConstraint.activate([
            deniedView.topAnchor.constraint(equalTo: view.topAnchor),
            deniedView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            deniedView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            deniedView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.centerYAnchor.constraint(equalTo: deniedView.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: deniedView.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: deniedView.trailingAnchor, constant: -32),
            settingsButton.heightAnchor.constraint(equalToConstant: 50)
        ])
    }

    // MARK: - Izin & sesi kamera

    private func checkCameraPermissionAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStartSession()
        case .notDetermined:
            // Prompt sistem sekali saja; setelah diizinkan tidak ditanya lagi.
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if granted {
                        self.configureAndStartSession()
                    } else {
                        self.showDenied()
                    }
                }
            }
        case .denied, .restricted:
            showDenied()
        @unknown default:
            showDenied()
        }
    }

    private func showDenied() {
        deniedView.isHidden = false
        aimFrameView.isHidden = true
        hintLabel.isHidden = true
        torchButton.isHidden = true
        view.bringSubviewToFront(deniedView)
        // Tombol tutup harus tetap bisa ditekan di atas tampilan penolakan.
        for subview in view.subviews where subview is UIButton && subview != torchButton {
            view.bringSubviewToFront(subview)
        }
    }

    private func configureAndStartSession() {
        sessionQueue.async { [weak self] in
            // Sudah ditutup sebelum konfigurasi berjalan (buka-tutup
            // cepat): jangan nyalakan kamera di belakang layar.
            guard let self = self, !self.finished else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .high

            // Pilih virtual multi-cam (Triple/DualWide) lebih dulu agar iPhone
            // Pro/modern otomatis pindah ke lensa Macro saat barcode didekatkan
            // (lensa wide tunggal buram pada jarak dekat < 15 cm).
            let preferredTypes: [AVCaptureDevice.DeviceType] = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInWideAngleCamera
            ]
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: preferredTypes,
                mediaType: .video,
                position: .back
            )
            guard let device = discovery.devices.first
                    ?? AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.captureDevice = device
            self.session.addInput(input)
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                if device.isSmoothAutoFocusSupported {
                    device.isSmoothAutoFocusEnabled = false
                }
                if let switchFactor = device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue {
                    let targetZoom = CGFloat(switchFactor)
                    device.videoZoomFactor = min(max(targetZoom, device.minAvailableVideoZoomFactor),
                                                 device.activeFormat.videoMaxZoomFactor)
                }
                device.unlockForConfiguration()
            } catch {}

            let output = AVCaptureMetadataOutput()
            guard self.session.canAddOutput(output) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)

            // Format yang relevan untuk resi & barang. Diiris dengan yang
            // benar-benar didukung perangkat supaya tidak crash.
            let wanted: [AVMetadataObject.ObjectType] = [
                .qr, .code128, .code39, .code39Mod43, .code93,
                .ean13, .ean8, .upce, .pdf417, .aztec, .dataMatrix, .itf14,
                .interleaved2of5
            ]
            output.metadataObjectTypes = wanted.filter {
                output.availableMetadataObjectTypes.contains($0)
            }
            self.session.commitConfiguration()

            DispatchQueue.main.sync {
                guard !self.finished else { return }
                let preview = AVCaptureVideoPreviewLayer(session: self.session)
                preview.videoGravity = .resizeAspectFill
                preview.frame = self.view.bounds
                if let connection = preview.connection,
                   connection.isVideoOrientationSupported {
                    connection.videoOrientation = .portrait
                }
                self.view.layer.insertSublayer(preview, at: 0)
                self.previewLayer = preview
                self.view.setNeedsLayout()
            }
            if !self.finished && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    private func observeSessionNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleSessionInterruptionEnded),
                       name: .AVCaptureSessionInterruptionEnded, object: session)
        nc.addObserver(self, selector: #selector(handleSessionRuntimeError),
                       name: .AVCaptureSessionRuntimeError, object: session)
    }

    @objc private func handleSessionInterruptionEnded() {
        guard !finished else { return }
        sessionQueue.async { [weak self] in
            guard let self = self, !self.finished, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    @objc private func handleSessionRuntimeError(_ notification: Notification) {
        guard !finished else { return }
        sessionQueue.async { [weak self] in
            guard let self = self, !self.finished, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    /// Hentikan sesi di sessionQueue tanpa memblokir main thread, lalu
    /// jalankan completion di main thread setelah kamera benar-benar
    /// berhenti (mencegah UI macet saat buka-tutup cepat maupun bentrok
    /// sesi kamera berikutnya).
    private func stopSessionThen(_ completion: @escaping () -> Void) {
        sessionQueue.async { [weak self] in
            if let self = self {
                if let device = self.captureDevice, device.hasTorch, device.torchMode != .off {
                    try? device.lockForConfiguration()
                    device.torchMode = .off
                    device.unlockForConfiguration()
                }
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
            DispatchQueue.main.async {
                completion()
            }
        }
    }

    // MARK: - Hasil pindaian

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !finished,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue, !value.isEmpty else {
            return
        }
        finished = true
        // Umpan balik: getaran + bunyi bip singkat, seperti scanner kasir.
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        AudioServicesPlaySystemSound(1057)
        let callback = onResult
        // Tanpa animasi (v1.1.3): animasi dismiss memperlihatkan
        // webview/modal web di sekeliling scanner selama transisi.
        stopSessionThen { [weak self] in
            self?.dismiss(animated: false) {
                callback?(value)
            }
        }
    }

    // MARK: - Aksi tombol

    @objc private func closeTapped() {
        guard !finished else { return }
        finished = true
        let callback = onCancel
        setTorch(on: false)
        stopSession()
        dismiss(animated: false) {
            callback?()
        }
    }

    @objc private func focusTapped(_ gesture: UITapGestureRecognizer) {
        guard let preview = previewLayer, let device = captureDevice else { return }
        let point = gesture.location(in: view)
        if torchButton.frame.contains(point) { return }
        let devicePoint = preview.captureDevicePointConverted(fromLayerPoint: point)
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {}
        }
        focusView.frame = CGRect(x: point.x - 36, y: point.y - 36, width: 72, height: 72)
        focusView.isHidden = false
        focusView.alpha = 1
        view.bringSubviewToFront(focusView)
        UIView.animate(withDuration: 0.45, delay: 0.35, animations: {
            self.focusView.alpha = 0
        }, completion: { _ in
            self.focusView.isHidden = true
        })
    }

    @objc private func torchTapped() {
        torchOn.toggle()
        setTorch(on: torchOn)
        torchButton.setImage(UIImage(systemName: torchOn ? "bolt.fill" : "bolt.slash.fill"),
                             for: .normal)
    }

    private func setTorch(on: Bool) {
        guard let device = captureDevice, device.hasTorch else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                device.torchMode = on ? .on : .off
                device.unlockForConfiguration()
            } catch {
                // Senter gagal dinyalakan bukan alasan menggagalkan scan.
            }
        }
    }

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
