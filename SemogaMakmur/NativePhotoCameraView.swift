import UIKit
import AVFoundation
import ImageIO
import CoreMedia

/// Layar kamera foto native (AVFoundation + AVCapturePhotoOutput).
///
/// Ditampilkan full-screen saat webapp meminta kamera untuk modul foto
/// (kunjungan, bukti dropship, dan sejenisnya — bukan scanner; lihat
/// bridge kamera di WebView.swift). Hasil jepretan dikirim balik ke
/// webapp sebagai data URL JPEG lewat callback; foto TIDAK disimpan
/// ke galeri. Resolusi tangkapan penuh diserahkan apa adanya
/// (v1.1.70: tanpa diperkecil/di-encode ulang di native, supaya
/// canvas watermark webapp 1440x2560 men-downscale dari sumber
/// besar dan hasil akhir jernih sekelas PWA), orientasi
/// dibenarkan sebelum dikirim.
final class NativePhotoCameraViewController: UIViewController,
                                             AVCapturePhotoCaptureDelegate {

    /// Dipanggil sekali dengan data URL JPEG hasil jepretan.
    var onPhoto: ((String) -> Void)?
    /// Dipanggil saat pengguna menutup kamera tanpa foto.
    var onCancel: (() -> Void)?
    /// Kamera awal dari facingMode getUserMedia webapp
    /// ("user" = depan, selain itu belakang).
    var initialFacing: String = "environment"

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "id.semogamakmur.photocamera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var captureDevice: AVCaptureDevice?
    private var currentInput: AVCaptureDeviceInput?
    private var position: AVCaptureDevice.Position = .back
    /// Menjaga callback hanya terpanggil sekali.
    private var finished = false
    private var capturing = false
    private var torchOn = false

    private let shutterButton = UIButton(type: .custom)
    private let switchButton = UIButton(type: .system)
    private let torchButton = UIButton(type: .system)
    private let deniedView = UIView()
    private let focusView = UIView()
    /// Bar tombol zoom lensa 0,5 / 1 / 2 gaya kamera iOS.
    private let zoomBar = UIView()
    private var zoomButtons: [UIButton] = []
    /// Preset zoom perangkat aktif: label tampilan + videoZoomFactor.
    private var zoomPresets: [(label: String, factor: CGFloat)] = []
    private var pinchStartZoom: CGFloat = 1
    /// Target zoom preset yang sedang diramp (v1.1.50): tanda
    /// pilihan mengikuti target sejak ketukan, bukan menunggu
    /// ramp selesai, dan KVO videoZoomFactor memperbaruinya
    /// selama ramp/cubit berjalan.
    private var zoomTargetFactor: CGFloat?
    private var zoomObservation: NSKeyValueObservation?

    // Layar hasil foto native: foto full-screen + Ambil Ulang/
    // Simpan/close native. TANPA live watermark native (v1.1.11):
    // tidak ada request lokasi, geocode, atau peta di preview —
    // watermark digambar webapp seperti biasa dari foto mentah
    // yang diserahkan, jadi hasil simpan tidak berubah.
    private let previewContainer = UIView()
    private let previewImageView = UIImageView()
    private var capturedDataURL: String?
    /// Simpan diketuk sebelum data resolusi penuh siap (v1.1.71).
    private var pendingSave = false
    /// Generasi jepretan (v1.1.71): proses latar jepretan lama
    /// tidak boleh menimpa hasil jepretan berikutnya sesudah
    /// Ambil Ulang cepat.
    private var captureGeneration = 0
    private let photoProcessingQueue = DispatchQueue(
        label: "id.semogamakmur.photocamera.processing",
        qos: .userInitiated)
    /// Tampilkan layar hasil native sesudah jepret (dropship/kunjungan).
    var showsNativePreview = true

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        // Full-screen harus ditentukan sebelum presentasi dimulai,
        // sama seperti scanner (v1.1.2).
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        modalPresentationStyle = .fullScreen
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        position = initialFacing == "user" ? .front : .back
        buildInterface()
        // Cubit untuk zoom, selain tombol 0,5 / 1 / 2.
        let pinch = UIPinchGestureRecognizer(target: self,
                                             action: #selector(pinchZoom(_:)))
        // Gesture tidak menahan/membatalkan sentuhan tombol
        // (v1.1.71): X/shutter/zoom/senter bereaksi saat disentuh.
        pinch.cancelsTouchesInView = false
        pinch.delaysTouchesBegan = false
        pinch.delaysTouchesEnded = false
        view.addGestureRecognizer(pinch)
        // Preview layer seketika (v1.1.71), sebelum konfigurasi
        // sesi selesai: frame pertama langsung tampil.
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        if let connection = preview.connection,
           connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        view.layer.insertSublayer(preview, at: 0)
        previewLayer = preview
        checkCameraPermissionAndStart()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Layar tetap menyala selama kamera foto ready
        // (v1.1.92), sama seperti scanner; idle timer
        // dihidupkan lagi di viewWillDisappear.
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    /// Panaskan sesi kamera sebelum ditampilkan (v1.1.51):
    /// memuat view memicu viewDidLoad -> konfigurasi sesi +
    /// startRunning di sessionQueue, jadi saat tombol Kamera
    /// diketuk presentasi tinggal menampilkan preview yang
    /// sudah hidup, tanpa jeda. Hanya bila izin sudah diberikan
    /// — prompt izin tidak boleh muncul hanya karena form
    /// dropship dibuka; tanpa izin, jalur buka biasa yang
    /// meminta izin seperti sebelumnya.
    func prewarmSession() {
        guard AVCaptureDevice.authorizationStatus(for: .video)
                == .authorized else { return }
        _ = view
    }

    /// Buang kamera hangat yang tidak jadi dipakai: hentikan
    /// sesi dan kembalikan perangkat ke keadaan netral supaya
    /// tidak bocor ke scanner/kamera berikutnya.
    func discardPrewarm() {
        zoomObservation?.invalidate()
        zoomObservation = nil
        captureDevice?.cancelVideoZoomRamp()
        NotificationCenter.default.removeObserver(self)
        stopSession()
        setTorch(on: false)
        if let device = captureDevice {
            resetDeviceState(device, forScanner: false)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        zoomObservation?.invalidate()
        zoomObservation = nil
        NotificationCenter.default.removeObserver(self)
        // Bersih-bersih perangkat async (v1.1.71): lock/reset di
        // main saat dismiss menunda hasil foto tampil di webapp.
        // Perangkat tetap dikembalikan netral di antrean sesi
        // (kunci fokus/zoom/bias tidak bocor ke scanner berikut).
        let device = captureDevice
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            device?.cancelVideoZoomRamp()
            if self.session.isRunning { self.session.stopRunning() }
            if let device = device {
                self.resetDeviceState(device, forScanner: false)
            }
        }
    }

    // MARK: - Antarmuka

    private func buildInterface() {
        // Tombol tutup (kiri atas).
        let closeButton = makeRoundButton(systemName: "xmark",
                                          accessibilityLabel: "Tutup kamera")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchDown)
        view.addSubview(closeButton)

        // Tombol senter (kanan atas).
        torchButton.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
        torchButton.tintColor = .white
        torchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        torchButton.layer.cornerRadius = 24
        torchButton.accessibilityLabel = "Senter"
        torchButton.translatesAutoresizingMaskIntoConstraints = false
        torchButton.addTarget(self, action: #selector(torchTapped), for: .touchDown)
        view.addSubview(torchButton)

        // Tombol jepret besar di bawah tengah, gaya kamera iOS:
        // lingkaran putih dengan cincin.
        shutterButton.backgroundColor = .white
        shutterButton.layer.cornerRadius = 36
        shutterButton.layer.borderColor = UIColor.white.cgColor
        shutterButton.layer.borderWidth = 4
        shutterButton.accessibilityLabel = "Ambil foto"
        shutterButton.translatesAutoresizingMaskIntoConstraints = false
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchDown)
        view.addSubview(shutterButton)

        // Tombol ganti kamera depan/belakang (kanan bawah).
        switchButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera.fill"),
                              for: .normal)
        switchButton.tintColor = .white
        switchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        switchButton.layer.cornerRadius = 24
        switchButton.accessibilityLabel = "Ganti kamera"
        switchButton.translatesAutoresizingMaskIntoConstraints = false
        switchButton.addTarget(self, action: #selector(switchTapped), for: .touchDown)
        view.addSubview(switchButton)

        // Kotak fokus saat layar diketuk.
        focusView.layer.borderColor = UIColor.systemYellow.cgColor
        focusView.layer.borderWidth = 2
        focusView.isHidden = true
        focusView.isUserInteractionEnabled = false
        view.addSubview(focusView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(focusTapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        view.addGestureRecognizer(tap)

        // Kapsul zoom lensa di atas tombol jepret, gaya kamera iOS:
        // latar hitam tembus pandang, pilihan aktif lingkaran putih.
        zoomBar.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        zoomBar.layer.cornerRadius = 22
        zoomBar.translatesAutoresizingMaskIntoConstraints = false
        zoomBar.isHidden = true
        view.addSubview(zoomBar)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            closeButton.widthAnchor.constraint(equalToConstant: 48),
            closeButton.heightAnchor.constraint(equalToConstant: 48),

            torchButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            torchButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            torchButton.widthAnchor.constraint(equalToConstant: 48),
            torchButton.heightAnchor.constraint(equalToConstant: 48),

            shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            shutterButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72),

            zoomBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            zoomBar.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -18),
            zoomBar.heightAnchor.constraint(equalToConstant: 44),

            switchButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            switchButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            switchButton.widthAnchor.constraint(equalToConstant: 48),
            switchButton.heightAnchor.constraint(equalToConstant: 48)
        ])

        buildDeniedView()
        buildNativePreview()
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
        message.text = "WMS membutuhkan kamera untuk mengambil foto kunjungan dan bukti dropship. Aktifkan izin kamera di Pengaturan iPhone > WMS > Kamera."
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
        shutterButton.isHidden = true
        switchButton.isHidden = true
        torchButton.isHidden = true
        zoomBar.isHidden = true
        view.bringSubviewToFront(deniedView)
        // Tombol tutup harus tetap bisa ditekan di atas tampilan penolakan.
        for subview in view.subviews where subview is UIButton && subview != torchButton
            && subview != shutterButton && subview != switchButton {
            view.bringSubviewToFront(subview)
        }
    }

    private func cameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if position == .back {
            // Kamera virtual (triple/dual-wide/dual) supaya lensa
            // 0,5x ultra-wide dan 2x bisa dipilih lewat
            // videoZoomFactor, sama seperti kamera bawaan iOS.
            // Perangkat wide tunggal hanya punya zoom digital >= 1x.
            return AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video)
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
            ?? AVCaptureDevice.default(for: .video)
    }

    /// videoZoomFactor yang setara lensa utama 1x. Pada kamera
    /// virtual ber-ultra-wide, zoomFactor 1 = lensa 0,5x dan
    /// faktor peralihan pertama (switchOverVideoZoomFactors)
    /// adalah titik lensa utama 1x (biasanya 2). Tanpa
    /// ultra-wide, 1x = zoomFactor 1.
    private func wideZoomFactor(for device: AVCaptureDevice) -> CGFloat {
        let hasUltraWide = device.constituentDevices.contains {
            $0.deviceType == .builtInUltraWideCamera
        }
        guard hasUltraWide,
              let firstSwitch = device.virtualDeviceSwitchOverVideoZoomFactors.first
        else { return 1 }
        // Sedikit DI ATAS titik peralihan: tepat di titik itu
        // kamera virtual bisa tetap memakai ultra-wide yang
        // di-crop digital 2x (hasil buram, beda dengan PWA yang
        // memakai lensa utama). +2% crop tidak terasa, tetapi
        // memaksa lensa utama wide yang jernih untuk 1x.
        return CGFloat(truncating: firstSwitch) * 1.02
    }

    /// Reset total keadaan perangkat tiap sesi dibuka/diganti/
    /// diulang, dan saat layar ditutup. AVCaptureDevice adalah
    /// objek bersama: kunci fokus sekali (.autoFocus dari ketuk
    /// fokus), titik fokus/exposure, zoom, bias exposure, dan
    /// rentang fokus dari sesi sebelumnya (kamera foto maupun
    /// scanner) tetap menempel pada perangkat yang sama —
    /// inilah penyebab scanner blur sesudah kamera foto dipakai.
    /// Di sini semuanya dikembalikan eksplisit: zoom ke 1x,
    /// fokus/exposure/white-balance continuous di tengah, bias
    /// 0, rentang fokus normal, smooth AF menyala (foto natural).
    private func resetDeviceState(_ device: AVCaptureDevice,
                                  forScanner: Bool) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let center = CGPoint(x: 0.5, y: 0.5)
            let wide = wideZoomFactor(for: device)
            device.cancelVideoZoomRamp()
            device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                         min(wide, device.maxAvailableVideoZoomFactor))
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = center
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isAutoFocusRangeRestrictionSupported {
                device.autoFocusRangeRestriction = forScanner ? .near : .none
            }
            if device.isSmoothAutoFocusSupported {
                device.isSmoothAutoFocusEnabled = false
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = center
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.setExposureTargetBias(0, completionHandler: nil)
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if device.hasTorch, device.torchMode != .off {
                device.torchMode = .off
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
        } catch {
            // Gagal reset bukan alasan menggagalkan kamera:
            // mode bawaan perangkat tetap dipakai.
        }
    }

    /// Bangun ulang tombol 0,5 / 1 / 2 sesuai lensa perangkat
    /// aktif: 0,5 hanya bila ada ultra-wide, 2 hanya bila zoom
    /// maksimum mencapai 2x lensa utama. Kamera depan tanpa
    /// pilihan (satu lensa) menyembunyikan bar.
    private func rebuildZoomButtons(for device: AVCaptureDevice) {
        zoomTargetFactor = nil
        observeZoomFactor(of: device)
        zoomButtons.forEach { $0.removeFromSuperview() }
        zoomButtons.removeAll()
        zoomPresets.removeAll()
        let wide = wideZoomFactor(for: device)
        let hasUltraWide = device.constituentDevices.contains {
            $0.deviceType == .builtInUltraWideCamera
        }
        if hasUltraWide {
            zoomPresets.append((label: "0,5",
                                factor: device.minAvailableVideoZoomFactor))
        }
        zoomPresets.append((label: "1", factor: wide))
        if position == .back, device.maxAvailableVideoZoomFactor >= wide * 2 {
            zoomPresets.append((label: "2", factor: wide * 2))
        }
        zoomBar.isHidden = zoomPresets.count < 2
        var previous: UIButton?
        for (index, preset) in zoomPresets.enumerated() {
            let button = UIButton(type: .custom)
            button.setTitle(preset.label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
            button.layer.cornerRadius = 18
            button.tag = index
            button.accessibilityLabel = "Zoom \(preset.label) kali"
            button.translatesAutoresizingMaskIntoConstraints = false
            button.addTarget(self, action: #selector(zoomPresetTapped(_:)),
                             for: .touchDown)
            zoomBar.addSubview(button)
            zoomButtons.append(button)
            NSLayoutConstraint.activate([
                button.centerYAnchor.constraint(equalTo: zoomBar.centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: 40),
                button.heightAnchor.constraint(equalToConstant: 36),
                button.leadingAnchor.constraint(
                    equalTo: previous?.trailingAnchor ?? zoomBar.leadingAnchor,
                    constant: 4)
            ])
            previous = button
        }
        if let previous = previous {
            previous.trailingAnchor.constraint(
                equalTo: zoomBar.trailingAnchor, constant: -4).isActive = true
        }
        updateZoomButtonSelection()
    }

    /// Ikuti videoZoomFactor selama ramp/cubit (v1.1.50):
    /// tanpa ini tanda pilihan baru berubah sesudah ramp
    /// selesai dan perpindahan terasa patah, tidak seperti
    /// kamera bawaan iOS.
    private func observeZoomFactor(of device: AVCaptureDevice) {
        zoomObservation?.invalidate()
        zoomObservation = device.observe(
            \.videoZoomFactor, options: [.new]
        ) { [weak self] device, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let target = self.zoomTargetFactor,
                   abs(log(max(device.videoZoomFactor, 0.01) / target)) < 0.01 {
                    self.zoomTargetFactor = nil
                }
                self.updateZoomButtonSelection()
            }
        }
    }

    /// Tandai preset terdekat dengan zoom saat ini / target ramp
    /// (juga sesudah cubit zoom): lingkaran putih teks hitam,
    /// sisanya putih, berpindah dengan fade singkat.
    private func updateZoomButtonSelection() {
        guard let device = captureDevice else { return }
        let current = zoomTargetFactor ?? device.videoZoomFactor
        var bestIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, preset) in zoomPresets.enumerated() {
            let distance = abs(log(max(current, 0.01) / preset.factor))
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        UIView.animate(withDuration: 0.22, delay: 0,
                       options: [.curveEaseInOut, .allowUserInteraction]) {
            for (index, button) in self.zoomButtons.enumerated() {
                let selected = index == bestIndex
                button.backgroundColor = selected ? .white : .clear
                button.setTitleColor(selected ? .black : .white,
                                     for: .normal)
                button.transform = selected
                    ? CGAffineTransform(scaleX: 1.06, y: 1.06)
                    : .identity
            }
        }
    }

    @objc private func zoomPresetTapped(_ sender: UIButton) {
        guard zoomPresets.indices.contains(sender.tag),
              let device = captureDevice else { return }
        setZoom(zoomPresets[sender.tag].factor, on: device, animated: true)
    }

    /// Pasang zoom dengan ramp halus gaya kamera iOS (v1.1.50).
    /// Rate lama 4 octave/detik terlalu cepat (0,5->1 selesai
    /// ~0,25 detik dan terasa melompat, apalagi saat lensa
    /// virtual berpindah). Rate sekarang dihitung dari jarak
    /// zoom supaya perpindahan selalu ~0,55 detik dengan
    /// batas wajar, ramp lama dibatalkan dulu supaya ketukan
    /// beruntun tidak saling melawan.
    private func setZoom(_ factor: CGFloat, on device: AVCaptureDevice,
                         animated: Bool) {
        let clamped = max(device.minAvailableVideoZoomFactor,
                          min(factor, device.maxAvailableVideoZoomFactor))
        do {
            try device.lockForConfiguration()
            device.cancelVideoZoomRamp()
            if animated {
                zoomTargetFactor = clamped
                let octaves = abs(log2(max(clamped, 0.01) /
                                       max(device.videoZoomFactor, 0.01)))
                let rate = Float(min(max(octaves / 0.55, 0.7), 2.4))
                device.ramp(toVideoZoomFactor: clamped, withRate: rate)
            } else {
                zoomTargetFactor = nil
                device.videoZoomFactor = clamped
            }
            device.unlockForConfiguration()
        } catch { }
        updateZoomButtonSelection()
    }

    @objc private func pinchZoom(_ gesture: UIPinchGestureRecognizer) {
        guard let device = captureDevice, !finished,
              previewContainer.isHidden else { return }
        if gesture.state == .began {
            pinchStartZoom = device.videoZoomFactor
            // Cubit mengambil alih dari ramp preset yang berjalan.
            device.cancelVideoZoomRamp()
            zoomTargetFactor = nil
        }
        let maxZoom = min(device.maxAvailableVideoZoomFactor,
                          wideZoomFactor(for: device) * 10)
        let target = max(device.minAvailableVideoZoomFactor,
                         min(pinchStartZoom * gesture.scale, maxZoom))
        if abs(target - device.videoZoomFactor) > 0.001 {
            setZoom(target, on: device, animated: false)
        }
    }

    /// Area subjek berubah jauh: lepas kunci fokus ketuk,
    /// kembali continuous di tengah.
    @objc private func subjectAreaChanged() {
        guard let device = captureDevice, !finished else { return }
        do {
            try device.lockForConfiguration()
            let center = CGPoint(x: 0.5, y: 0.5)
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = center
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = center
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        } catch { }
    }

    private func configureAndStartSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            guard let device = self.cameraDevice(for: self.position),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.captureDevice = device
            self.currentInput = input
            self.session.addInput(input)
            // Sesi baru = keadaan bersih, apa pun sesi sebelumnya
            // (scanner/kamera foto) tinggalkan di perangkat.
            self.resetDeviceState(device, forScanner: false)
            NotificationCenter.default.addObserver(
                self, selector: #selector(self.subjectAreaChanged),
                name: AVCaptureDevice.subjectAreaDidChangeNotification,
                object: device)

            guard self.session.canAddOutput(self.photoOutput) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.session.addOutput(self.photoOutput)
            self.photoOutput.maxPhotoQualityPrioritization = .quality
            self.applyMaxPhotoDimensions(for: device)
            self.session.commitConfiguration()

            // Preview layer sudah terpasang sejak viewDidLoad
            // (v1.1.71); tombol zoom dibangun di main, sesi
            // langsung jalan tanpa menunggu main.
            DispatchQueue.main.async {
                if let device = self.captureDevice {
                    self.rebuildZoomButtons(for: device)
                }
                self.view.setNeedsLayout()
            }
            self.session.startRunning()
        }
    }

    /// Pilihan dimensi tangkapan dari daftar resmi perangkat:
    /// `activeFormat.supportedMaxPhotoDimensions`. Ambil yang
    /// terbesar dengan sisi terpanjang <= 4032 px (12 MP,
    /// hasil akhir maks 2560 px; sensor penuh 48 MP berat);
    /// bila semua pilihan lebih besar, ambil yang terkecil; bila
    /// daftar kosong, nil = jangan set apa pun (default iOS).
    /// Nilai di luar daftar ini melempar exception
    /// "maxPhotoDimensions must match one of the
    /// supportedMaxPhotoDimensions" saat capturePhoto (crash
    /// v1.1.11 dari skala 2560 px hasil hitungan sendiri).
    private func chosenMaxPhotoDimensions(
        for device: AVCaptureDevice) -> CMVideoDimensions? {
        let supported = device.activeFormat.supportedMaxPhotoDimensions
            .filter { $0.width > 0 && $0.height > 0 }
        guard !supported.isEmpty else { return nil }
        func longest(_ dimensions: CMVideoDimensions) -> Int32 {
            max(dimensions.width, dimensions.height)
        }
        let withinLimit = supported.filter { longest($0) <= 4032 }
        if let best = withinLimit.max(by: { longest($0) < longest($1) }) {
            return best
        }
        return supported.min(by: { longest($0) < longest($1) })
    }

    /// Pasang dimensi pilihan ke output. Dipanggil di dalam
    /// konfigurasi sesi (awal + sesudah ganti kamera) supaya
    /// output dan settings jepret selalu konsisten dengan
    /// perangkat aktif. Daftar kosong = output tidak disentuh.
    private func applyMaxPhotoDimensions(for device: AVCaptureDevice) {
        guard let dimensions = chosenMaxPhotoDimensions(for: device)
        else { return }
        photoOutput.maxPhotoDimensions = dimensions
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    // MARK: - Jepret

    @objc private func shutterTapped() {
        guard !finished, !capturing, session.isRunning,
              photoOutput.connection(with: .video)?.isEnabled == true else {
            return
        }
        capturing = true
        captureGeneration += 1
        shutterButton.isEnabled = false
        // Kedip singkat seperti kamera iOS.
        let flash = UIView(frame: view.bounds)
        flash.backgroundColor = .black
        flash.alpha = 0
        view.addSubview(flash)
        UIView.animate(withDuration: 0.08, animations: { flash.alpha = 0.7 }) { _ in
            UIView.animate(withDuration: 0.18, animations: { flash.alpha = 0 }) { _ in
                flash.removeFromSuperview()
            }
        }
        // Fokus continuous yang sudah menetap adalah yang
        // dijepret, sama seperti PWA (getUserMedia continuous,
        // shutter menangkap frame yang sudah fokus). Mengganti
        // mode ke one-shot .autoFocus/.autoExpose tepat saat
        // shutter (v1.1.68) justru memicu AF berburu ulang, dan
        // isAdjustingFocus bisa masih false sesaat sebelum
        // perburuan mulai sehingga penantian lolos dan jepret
        // terjadi di tengah hunt = buram. Jadi mode TIDAK
        // diganti di sini; yang ditunggu hanya penyesuaian yang
        // memang sedang berjalan (sesudah ganti zoom/lensa atau
        // ketuk fokus), dengan jeda minimum sesudah ramp zoom
        // diselesaikan supaya AF sempat mulai lalu menetap.
        if let device = captureDevice {
            var rampFinished = false
            do {
                try device.lockForConfiguration()
                if let target = zoomTargetFactor {
                    device.cancelVideoZoomRamp()
                    device.videoZoomFactor = max(
                        device.minAvailableVideoZoomFactor,
                        min(target, device.maxAvailableVideoZoomFactor))
                    zoomTargetFactor = nil
                    rampFinished = true
                }
                device.unlockForConfiguration()
            } catch { }
            let started = Date()
            // Penantian menetap diperapat (v1.1.71): polling 16 ms,
            // jeda minimum sesudah ramp 0,12 dtk, batas 0,6 dtk.
            // Fokus continuous yang sudah menetap (keadaan biasa)
            // jepret seketika tanpa penantian sama sekali.
            let minWait: TimeInterval = rampFinished ? 0.12 : 0
            let deadline = started.addingTimeInterval(0.6)
            func waitSettled() {
                let adjusting = device.isAdjustingFocus ||
                    device.isAdjustingExposure
                if !self.finished, Date() < deadline,
                   adjusting || Date().timeIntervalSince(started) < minWait {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) {
                        waitSettled()
                    }
                    return
                }
                self.captureNow()
            }
            waitSettled()
            return
        }
        captureNow()
    }

    private func captureNow() {
        guard !finished else { return }
        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = .quality
        // Stabilisasi gambar diam: jepret malam/dalam ruangan
        // dengan prioritas kualitas memakai exposure lebih
        // panjang, guncangan tangan kecil jadi blur menyeluruh.
        if photoOutput.isStillImageStabilizationSupported {
            settings.isAutoStillImageStabilizationEnabled = true
        }
        // Flash hanya bila mode yang diminta benar-benar didukung
        // perangkat aktif; mode tak didukung melempar exception.
        let desiredFlash: AVCaptureDevice.FlashMode = torchOn ? .on : .auto
        if photoOutput.supportedFlashModes.contains(desiredFlash) {
            settings.flashMode = desiredFlash
        }
        // Dimensi tangkapan HANYA dari supportedMaxPhotoDimensions
        // format aktif perangkat (lihat chosenMaxPhotoDimensions):
        // nilai hasil hitungan sendiri (mis. skala 2560 px v1.1.10)
        // melempar exception di capturePhoto. Di sini settings
        // hanya diisi bila pilihan itu persis sama dengan yang
        // sudah terpasang di output saat konfigurasi sesi; bila
        // tidak, settings dibiarkan default dan output yang
        // menentukan. Codec tidak diatur (default JPEG aman).
        if let device = captureDevice,
           let dimensions = chosenMaxPhotoDimensions(for: device),
           dimensions.width == photoOutput.maxPhotoDimensions.width,
           dimensions.height == photoOutput.maxPhotoDimensions.height {
            settings.maxPhotoDimensions = dimensions
        }
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        // Callback delegate tidak dijamin di main queue: semua
        // sentuhan UI dipindah ke main, pemrosesan gambar berat
        // (decode + resize + base64) di antrean latar.
        guard error == nil, let data = photo.fileDataRepresentation() else {
            DispatchQueue.main.async { [weak self] in
                self?.capturing = false
                self?.shutterButton.isEnabled = true
            }
            return
        }
        // Preview tampil DULU (v1.1.71): thumbnail preview dibuat
        // dan ditampilkan seketika, data resolusi penuh (base64 /
        // render tegak) diproses sesudahnya di latar belakang.
        // Dulu keduanya ditunggu sebelum preview tampil, jadi
        // sesudah jepret layar terasa membeku. Kejernihan tidak
        // berubah: yang diserahkan ke webapp tetap resolusi penuh
        // v1.1.70, Simpan yang diketuk lebih dulu diantrekan.
        let generation = captureGeneration
        photoProcessingQueue.async { [weak self] in
            let previewImage = Self.previewThumbnail(data: data)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.capturing = false
                self.shutterButton.isEnabled = true
                guard !self.finished, generation == self.captureGeneration,
                      let previewImage = previewImage else {
                    return
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if self.showsNativePreview {
                    self.capturedDataURL = nil
                    self.pendingSave = false
                    self.showNativePreview(image: previewImage)
                }
            }
            let processed = Self.processPhoto(data: data)
            DispatchQueue.main.async {
                guard let self = self, !self.finished,
                      generation == self.captureGeneration else { return }
                guard let processed = processed else {
                    // Proses penuh gagal: bila pengguna sudah
                    // mengetuk Simpan, jawab batal supaya promise
                    // webapp tidak menggantung.
                    if self.pendingSave {
                        self.pendingSave = false
                        self.finished = true
                        let callback = self.onCancel
                        callback?()
                        self.dismiss(animated: false)
                    }
                    return
                }
                if self.showsNativePreview {
                    // Thumbnail preview gagal dibuat: tampilkan
                    // sekarang dari hasil proses penuh.
                    if self.previewContainer.isHidden {
                        self.showNativePreview(
                            image: processed.previewImage)
                    }
                    self.capturedDataURL = processed.dataURL
                    if self.pendingSave {
                        self.pendingSave = false
                        self.previewSaveTapped()
                    }
                } else {
                    self.finished = true
                    let callback = self.onPhoto
                    let dataURL = processed.dataURL
                    callback?(dataURL)
                    self.dismiss(animated: false)
                }
            }
        }
    }

    /// Thumbnail preview 1080 px saja (v1.1.71), terpisah dari
    /// proses resolusi penuh supaya hasil jepret langsung tampil.
    private static func previewThumbnail(data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1080,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// Serahkan tangkapan AVCapturePhotoOutput pada resolusi
    /// penuhnya ke webapp (v1.1.70). Rantai lama yang membuat
    /// hasil buram dibanding PWA: tangkapan 4032 px diperkecil
    /// thumbnail ImageIO ke 2560 px (filter thumbnail lunak),
    /// di-encode ulang JPEG 0,92, lalu canvas watermark webapp
    /// (1440x2560, crop tengah 9:16) mengambil potongan pas
    /// 1440 px lebar 1:1 dan encode lagi 0,9 — tiga kali
    /// kehilangan tanpa supersampling. Sekarang sumber yang
    /// diserahkan 3024x4032 utuh, canvas men-downscale
    /// potongan 2268 px ke 1440 px dengan smoothing high,
    /// hasil akhir jernih. Bila JPEG tangkapan sudah tegak
    /// (orientasi EXIF 1), data aslinya diserahkan tanpa
    /// encode ulang sama sekali; bila miring, didekode penuh
    /// dan dirender tegak pada ukuran piksel aslinya (maks
    /// sisi 4032) lalu JPEG 0,95 sekali. Preview native tetap
    /// thumbnail 1080 px supaya memori aman. Kegagalan apa
    /// pun = nil, bukan crash.
    private static func processPhoto(data: Data)
        -> (dataURL: String, previewImage: UIImage)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        func thumbnail(maxPixel: Int) -> UIImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }
        let previewImage = thumbnail(maxPixel: 1080) ?? UIImage()
        // Orientasi + dimensi piksel asli dari properti ImageIO.
        var orientation = 1
        var pixelWidth = 0
        var pixelHeight = 0
        if let properties = CGImageSourceCopyPropertiesAtIndex(
            source, 0, nil) as? [CFString: Any] {
            orientation = (properties[kCGImagePropertyOrientation]
                as? NSNumber)?.intValue ?? 1
            pixelWidth = (properties[kCGImagePropertyPixelWidth]
                as? NSNumber)?.intValue ?? 0
            pixelHeight = (properties[kCGImagePropertyPixelHeight]
                as? NSNumber)?.intValue ?? 0
        }
        let longest = max(pixelWidth, pixelHeight)
        if orientation == 1, longest > 0, longest <= 4032 {
            // Sudah tegak dan dalam batas tangkapan: serahkan
            // JPEG asli AVCapturePhotoOutput apa adanya.
            return ("data:image/jpeg;base64," + data.base64EncodedString(),
                    previewImage)
        }
        // Miring/terbalik: render tegak resolusi penuh.
        // UIImage(data:) membawa orientasi EXIF di .size/.imageOrientation;
        // renderer skala 1 menggambar piksel sebenarnya.
        guard let image = UIImage(data: data),
              image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        var targetSize = image.size
        let imageLongest = max(targetSize.width, targetSize.height)
        if imageLongest > 4032 {
            let scale = 4032 / imageLongest
            targetSize = CGSize(width: (targetSize.width * scale).rounded(),
                                height: (targetSize.height * scale).rounded())
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize,
                                               format: format)
        let upright = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let jpeg = upright.jpegData(compressionQuality: 0.95) else {
            return nil
        }
        return ("data:image/jpeg;base64," + jpeg.base64EncodedString(),
                previewImage)
    }

    // MARK: - Aksi tombol

    @objc private func closeTapped() {
        guard !finished else { return }
        finished = true
        let callback = onCancel
        // Callback sebelum dismiss (v1.1.71), sama seperti
        // scanner: cleanup web selesai di belakang kamera.
        callback?()
        dismiss(animated: false)
    }

    @objc private func switchTapped() {
        guard !finished else { return }
        position = position == .back ? .front : .back
        let newPosition = position
        setTorch(on: false)
        torchOn = false
        torchButton.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
        sessionQueue.async { [weak self] in
            guard let self = self,
                  let device = self.cameraDevice(for: newPosition),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                return
            }
            self.session.beginConfiguration()
            if let old = self.currentInput {
                self.session.removeInput(old)
            }
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                self.currentInput = input
                self.captureDevice = device
                self.resetDeviceState(device, forScanner: false)
                NotificationCenter.default.removeObserver(
                    self,
                    name: AVCaptureDevice.subjectAreaDidChangeNotification,
                    object: nil)
                NotificationCenter.default.addObserver(
                    self, selector: #selector(self.subjectAreaChanged),
                    name: AVCaptureDevice.subjectAreaDidChangeNotification,
                    object: device)
                DispatchQueue.main.async { [weak self] in
                    self?.rebuildZoomButtons(for: device)
                }
                // Kamera baru = daftar dimensi resmi baru: pasang
                // ulang supaya jepret berikutnya tidak memakai
                // dimensi kamera sebelumnya.
                self.applyMaxPhotoDimensions(for: device)
            } else if let old = self.currentInput, self.session.canAddInput(old) {
                // Gagal ganti: kembalikan kamera sebelumnya.
                self.session.addInput(old)
                if let oldDevice = self.captureDevice {
                    self.applyMaxPhotoDimensions(for: oldDevice)
                }
            }
            self.session.commitConfiguration()
        }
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
                // Senter gagal dinyalakan bukan alasan menggagalkan foto.
            }
        }
    }

    /// Ketuk layar: fokus + eksposur di titik itu, kotak kuning sesaat.
    @objc private func focusTapped(_ gesture: UITapGestureRecognizer) {
        guard let preview = previewLayer else { return }
        let point = gesture.location(in: view)
        // Ketukan pada tombol bukan ketukan fokus.
        if shutterButton.frame.contains(point) ||
           switchButton.frame.contains(point) ||
           torchButton.frame.contains(point) ||
           (!zoomBar.isHidden && zoomBar.frame.contains(point)) {
            return
        }
        let devicePoint = preview.captureDevicePointConverted(fromLayerPoint: point)
        if let device = captureDevice {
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
                } catch {
                    // Fokus manual gagal: fokus otomatis tetap jalan.
                }
            }
        }
        // Kunci fokus ketuk hanya sesaat: sesudah 1,2 detik
        // kembali continuous, supaya kunci .autoFocus tidak
        // menempel dan membocorkan blur ke sesi berikutnya.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self, !self.finished,
                  let device = self.captureDevice else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch { }
        }
        focusView.frame = CGRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80)
        focusView.isHidden = false
        focusView.alpha = 1
        view.bringSubviewToFront(focusView)
        UIView.animate(withDuration: 0.5, delay: 0.4, animations: {
            self.focusView.alpha = 0
        }, completion: { _ in
            self.focusView.isHidden = true
        })
    }


    // MARK: - Layar hasil foto native

    private func buildNativePreview() {
        previewContainer.backgroundColor = .black
        previewContainer.isHidden = true
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewContainer)

        previewImageView.contentMode = .scaleAspectFill
        previewImageView.clipsToBounds = true
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewImageView)

        let closeButton = makeRoundButton(systemName: "xmark",
                                          accessibilityLabel: "Tutup hasil foto")
        closeButton.addTarget(self, action: #selector(previewCloseTapped),
                              for: .touchDown)
        previewContainer.addSubview(closeButton)

        let retakeButton = UIButton(type: .system)
        retakeButton.setTitle("Ambil Ulang", for: .normal)
        retakeButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        retakeButton.backgroundColor = .white
        retakeButton.setTitleColor(.black, for: .normal)
        retakeButton.layer.cornerRadius = 14
        retakeButton.layer.borderColor = UIColor.systemGray4.cgColor
        retakeButton.layer.borderWidth = 1
        retakeButton.accessibilityLabel = "Ambil Ulang"
        retakeButton.translatesAutoresizingMaskIntoConstraints = false
        retakeButton.addTarget(self, action: #selector(previewRetakeTapped),
                               for: .touchDown)
        previewContainer.addSubview(retakeButton)

        let saveButton = UIButton(type: .system)
        saveButton.setTitle("Simpan", for: .normal)
        saveButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        saveButton.backgroundColor = UIColor(red: 0.13, green: 0.42, blue: 0.95, alpha: 1)
        saveButton.setTitleColor(.white, for: .normal)
        saveButton.layer.cornerRadius = 14
        saveButton.accessibilityLabel = "Simpan"
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.addTarget(self, action: #selector(previewSaveTapped),
                             for: .touchDown)
        previewContainer.addSubview(saveButton)

        NSLayoutConstraint.activate([
            previewContainer.topAnchor.constraint(equalTo: view.topAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            previewImageView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            previewImageView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
            previewImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            previewImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),

            closeButton.topAnchor.constraint(equalTo: previewContainer.safeAreaLayoutGuide.topAnchor, constant: 16),
            closeButton.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -20),
            closeButton.widthAnchor.constraint(equalToConstant: 48),
            closeButton.heightAnchor.constraint(equalToConstant: 48),

            retakeButton.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 20),
            retakeButton.bottomAnchor.constraint(equalTo: previewContainer.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            retakeButton.heightAnchor.constraint(equalToConstant: 56),
            saveButton.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -20),
            saveButton.bottomAnchor.constraint(equalTo: retakeButton.bottomAnchor),
            saveButton.heightAnchor.constraint(equalToConstant: 56),
            saveButton.leadingAnchor.constraint(equalTo: retakeButton.trailingAnchor, constant: 14),
            retakeButton.widthAnchor.constraint(equalTo: saveButton.widthAnchor)
        ])
    }

    private func showNativePreview(image: UIImage) {
        previewImageView.image = image
        // Foto tampil SEKETIKA tanpa fade (v1.1.71). Tidak ada
        // watermark/lokasi/peta native di sini (v1.1.11).
        previewContainer.alpha = 1
        previewContainer.isHidden = false
        view.bringSubviewToFront(previewContainer)
    }

    @objc private func previewRetakeTapped() {
        guard !finished else { return }
        capturedDataURL = nil
        pendingSave = false
        captureGeneration += 1
        previewImageView.image = nil
        // Tanpa fade (v1.1.71): kembali ke kamera seketika.
        previewContainer.isHidden = true
        previewContainer.alpha = 1
        // Kembali ke kamera native langsung, tanpa lewat webapp.
        // Keadaan perangkat direset dulu (zoom/fokus sesi jepret
        // sebelumnya tidak ikut), tombol zoom ditandai ulang.
        if let device = captureDevice {
            resetDeviceState(device, forScanner: false)
            updateZoomButtonSelection()
        }
        sessionQueue.async { [weak self] in
            guard let self = self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    @objc private func previewSaveTapped() {
        guard !finished else { return }
        // Data resolusi penuh mungkin masih diproses di latar
        // belakang sesudah preview tampil (v1.1.71): Simpan yang
        // diketuk lebih dulu diantrekan dan langsung jalan begitu
        // data siap, bukan diabaikan.
        guard let dataURL = capturedDataURL else {
            pendingSave = true
            return
        }
        finished = true
        let callback = onPhoto
        // Callback SEBELUM dismiss, tanpa animasi (v1.1.71):
        // webapp menggambar watermark di belakang layar kamera,
        // hasil langsung tampil begitu dismiss selesai. Foto
        // diserahkan MENTAH (watermark digambar webapp).
        callback?(dataURL)
        dismiss(animated: false)
    }

    @objc private func previewCloseTapped() {
        guard !finished else { return }
        finished = true
        let callback = onCancel
        // Callback sebelum dismiss, tanpa animasi (v1.1.71);
        // bersih-bersih perangkat async di viewWillDisappear.
        callback?()
        dismiss(animated: false)
    }

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
