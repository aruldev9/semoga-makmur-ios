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

    /// Dipanggil sekali saat barcode/QR terbaca (fallback).
    var onResult: ((String) -> Void)?
    /// Dipanggil berulang tanpa menutup kamera (selalu kontinu).
    var onContinuousResult: ((String) -> Void)?
    /// Mode kontinu hanya modul yang butuh scan beruntun
    /// (POS tambah barang, Scan Out, Sortir Pengiriman);
    /// ditentukan bridge JS, keluar hanya lewat X (v1.1.89).
    var continuousMode: Bool = false
    /// Dipanggil saat pengguna menutup scanner tanpa hasil.
    var onCancel: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "id.semogamakmur.scanner.session")
    private let metadataQueue = DispatchQueue(
        label: "id.semogamakmur.scanner.metadata", qos: .userInteractive)
    private let finishLock = NSLock()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var captureDevice: AVCaptureDevice?
    private var metadataOutputRef: AVCaptureMetadataOutput?
    private var lastAppliedROI: CGRect = .zero
    /// Menjaga callback hanya terpanggil sekali.
    private var finished = false
    private var torchOn = false
    /// Generator denyutan hasil scan, ditahan + disiapkan sejak
    /// layar tampil. Dulu dibuat sesaat di metadataOutput lalu
    /// langsung dilepas: di jalur cepat (POS) denyutannya sering
    /// tidak sempat terasa, sedangkan di Daftar Barang terasa —
    /// tidak konsisten antar modul.
    private let successHaptic = UINotificationFeedbackGenerator()

    private let topBar = UIView()
    private let titleLabel = UILabel()
    private let aimFrameView = UIView()
    private let laserLine = UIView()
    private var laserAnimating = false
    private let trackingBox = UIView()
    private let focusIndicatorView = UIView()
    private var pinchStartZoom: CGFloat = 1
    private let hintPill = UIView()
    private let hintLabel = UILabel()
    private let feedbackBanner = UIView()
    private let feedbackIconView = UIImageView()
    private let feedbackTitleLabel = UILabel()
    private let feedbackDetailLabel = UILabel()
    private var feedbackHideWork: DispatchWorkItem?
    private let torchButton = UIButton(type: .system)
    private let deniedView = UIView()
    private var lastContinuousValue: String = ""
    private var lastContinuousAt: Date = .distantPast
    private var lastContinuousSeenAt: Date = .distantPast
    /// Sejak kapan barcode tidak terlihat di frame (frame
    /// kosong dari metadataOutput): barcode sama yang sempat
    /// keluar frame sebentar lalu masuk lagi adalah scan baru
    /// seketika, tanpa menunggu jeda waktu (v1.1.93).
    private var continuousAbsentSince: Date?
    /// Pemutar nada feedback per hasil, dibuat + disiapkan di
    /// awal supaya bunyi seketika saat hasil datang (v1.1.93).
    private var feedbackSoundPlayers: [String: AVAudioPlayer] = [:]
    private var lastAnyScanAt: Date = .distantPast
    private var feedbackGeneration = 0
    private var lastFeedbackKey = ""
    private var lastFeedbackAt: Date = .distantPast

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
        successHaptic.prepare()
        prepareFeedbackSounds()
        buildInterface()
        // Ketuk untuk fokus + cubit untuk zoom: barcode kecil/jauh
        // bisa dibantu manual bila fokus otomatis lambat mengunci.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapToFocus(_:)))
        // Gesture TIDAK boleh menahan/membatalkan sentuhan tombol
        // (v1.1.71): bawaan delaysTouchesBegan/cancelsTouchesInView
        // membuat X/senter terasa telat merespons. Tombol bereaksi
        // saat disentuh, gesture fokus tetap jalan di area lain.
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        view.addGestureRecognizer(tap)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchZoom(_:)))
        pinch.cancelsTouchesInView = false
        pinch.delaysTouchesBegan = false
        pinch.delaysTouchesEnded = false
        view.addGestureRecognizer(pinch)
        // Preview layer dibuat SEKETIKA (v1.1.71), sebelum sesi
        // selesai dikonfigurasi di antrean latar: frame pertama
        // kamera langsung tampil begitu sesi jalan, tanpa menunggu
        // dispatch ke main untuk menyisipkan layer.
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
        // Layar tetap menyala selama kamera scanner ready
        // (v1.1.92): HP dipakai sebagai scanner, layar tidak
        // boleh sleep di tengah scan beruntun. Idle timer
        // dihidupkan lagi di viewWillDisappear.
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        // Bingkai bidik modern bergaya Video Packing: lebar 78%, sudut membulat bersih.
        let width = min(view.bounds.width * 0.78, 340)
        let height = width * 0.86
        aimFrameView.frame = CGRect(x: (view.bounds.width - width) / 2,
                                    y: (view.bounds.height - height) / 2 - 12,
                                    width: width, height: height)
        if !laserAnimating && aimFrameView.bounds.height > 40 {
            laserAnimating = true
            let w = aimFrameView.bounds.width - 24
            let h = aimFrameView.bounds.height
            laserLine.frame = CGRect(x: 12, y: 18, width: w, height: 2.5)
            UIView.animate(withDuration: 1.8, delay: 0, options: [.repeat, .autoreverse, .curveEaseInOut]) {
                self.laserLine.frame = CGRect(x: 12, y: h - 20, width: w, height: 2.5)
            }
        }
        updateMetadataRectOfInterest()
    }

    private func updateMetadataRectOfInterest() {
        guard let preview = previewLayer,
              let output = metadataOutputRef,
              !aimFrameView.frame.isEmpty else { return }
        let padded = aimFrameView.frame.insetBy(dx: -48, dy: -48)
            .intersection(view.bounds)
        let roi = preview.metadataOutputRectConverted(fromLayerRect: padded)
        guard !roi.isEmpty, roi != lastAppliedROI else { return }
        lastAppliedROI = roi
        sessionQueue.async {
            guard !self.finished else { return }
            output.rectOfInterest = roi
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        NotificationCenter.default.removeObserver(self)
        // Semua bersih-bersih perangkat di antrean sesi (v1.1.71):
        // lock konfigurasi + reset belasan setelan di main thread
        // saat dismiss membuat hasil scan terasa telat muncul di
        // halaman. Dismiss/callback jalan seketika; perangkat
        // dikembalikan netral (rentang fokus, zoom, kunci fokus
        // tidak bocor ke kamera berikutnya) di latar belakang.
        let device = captureDevice
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            if let device = device {
                // Kembalikan FPS default agar kamera foto tidak ikut terbatas (v1.1.98).
                if (try? device.lockForConfiguration()) != nil {
                    device.activeVideoMinFrameDuration = .invalid
                    device.activeVideoMaxFrameDuration = .invalid
                    device.unlockForConfiguration()
                }
                self.resetDeviceState(device, forScanner: false)
            }
        }
    }

    /// Panaskan sesi scanner sebelum ditampilkan (v1.1.71),
    /// sama seperti kamera foto: memuat view memicu konfigurasi
    /// + startRunning di latar belakang, ketukan tombol scan
    /// tinggal menampilkan preview yang sudah hidup. Hanya bila
    /// izin sudah diberikan; prompt tidak muncul dari prewarm.
    func prewarmSession() {
        guard AVCaptureDevice.authorizationStatus(for: .video)
                == .authorized else { return }
        _ = view
    }

    /// Buang scanner hangat yang tidak jadi dipakai.
    func discardPrewarm() {
        NotificationCenter.default.removeObserver(self)
        let device = captureDevice
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            if let device = device {
                // Kembalikan FPS default agar kamera foto tidak ikut terbatas (v1.1.98).
                if (try? device.lockForConfiguration()) != nil {
                    device.activeVideoMinFrameDuration = .invalid
                    device.activeVideoMaxFrameDuration = .invalid
                    device.unlockForConfiguration()
                }
                self.resetDeviceState(device, forScanner: false)
            }
        }
    }

    /// videoZoomFactor setara lensa utama 1x pada kamera virtual
    /// ber-ultra-wide (zoomFactor 1 = 0,5x; faktor peralihan
    /// pertama = 1x). Tanpa ultra-wide, 1x = zoomFactor 1.
    private func wideZoomFactor(for device: AVCaptureDevice) -> CGFloat {
        let hasUltraWide = device.constituentDevices.contains {
            $0.deviceType == .builtInUltraWideCamera
        }
        guard hasUltraWide,
              let firstSwitch = device.virtualDeviceSwitchOverVideoZoomFactors.first
        else { return 1 }
        return CGFloat(truncating: firstSwitch)
    }

    /// Reset total keadaan perangkat. AVCaptureDevice adalah
    /// objek bersama antar sesi: kunci fokus sekali dari ketuk
    /// fokus kamera foto, titik fokus/exposure, zoom 0,5/2x,
    /// bias exposure, dan rentang fokus sesi sebelumnya tetap
    /// menempel — penyebab scanner blur sesudah kamera foto
    /// bukti dropship dipakai. Setiap scanner dibuka semua
    /// dikembalikan eksplisit (zoom 1x, continuous di tengah,
    /// bias 0), dan saat ditutup dikembalikan netral untuk
    /// kamera berikutnya.
    private func resetDeviceState(_ device: AVCaptureDevice,
                                  forScanner: Bool) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let center = CGPoint(x: 0.5, y: 0.5)
            let wide = wideZoomFactor(for: device)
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
                device.isSmoothAutoFocusEnabled = !forScanner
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
            if device.isLowLightBoostSupported {
                device.automaticallyEnablesLowLightBoostWhenAvailable = forScanner
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
        } catch {
            // Gagal reset bukan alasan menggagalkan scan:
            // mode bawaan perangkat tetap dipakai.
        }
    }

    // MARK: - Antarmuka

    private func buildInterface() {
        // Kotak tracking kuning mengikuti barcode yang terdeteksi.
        trackingBox.layer.borderColor = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1.0).cgColor
        trackingBox.layer.borderWidth = 3
        trackingBox.layer.cornerRadius = 8
        trackingBox.backgroundColor = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 0.14)
        trackingBox.isUserInteractionEnabled = false
        trackingBox.isHidden = true
        view.addSubview(trackingBox)

        // Bingkai bidik modern bergaya Video Packing (putih transparan + garis laser cyan).
        aimFrameView.layer.borderColor = UIColor.white.withAlphaComponent(0.70).cgColor
        aimFrameView.layer.borderWidth = 2
        aimFrameView.layer.cornerRadius = 18
        aimFrameView.isUserInteractionEnabled = false
        view.addSubview(aimFrameView)

        laserLine.backgroundColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)
        laserLine.layer.cornerRadius = 1.25
        laserLine.layer.shadowColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0).cgColor
        laserLine.layer.shadowRadius = 6
        laserLine.layer.shadowOpacity = 0.9
        laserLine.layer.shadowOffset = .zero
        aimFrameView.addSubview(laserLine)

        focusIndicatorView.layer.borderColor = UIColor.systemYellow.cgColor
        focusIndicatorView.layer.borderWidth = 2
        focusIndicatorView.layer.cornerRadius = 8
        focusIndicatorView.isUserInteractionEnabled = false
        focusIndicatorView.alpha = 0
        view.addSubview(focusIndicatorView)

        // Top Bar modern gelap transparan (serasi dengan Video Packing).
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = UIColor(white: 0.04, alpha: 0.88)
        view.addSubview(topBar)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "Scan Barcode"
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = .white
        topBar.addSubview(titleLabel)

        // Pill petunjuk bawah bergaya Video Packing.
        hintPill.translatesAutoresizingMaskIntoConstraints = false
        hintPill.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        hintPill.layer.cornerRadius = 15
        hintPill.layer.borderWidth = 1
        hintPill.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        view.addSubview(hintPill)

        hintLabel.text = "Arahkan ke barcode / QR • ketuk untuk fokus"
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.95)
        hintLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        hintLabel.textAlignment = .center
        hintLabel.adjustsFontSizeToFitWidth = true
        hintLabel.minimumScaleFactor = 0.8
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintPill.addSubview(hintLabel)

        // Tombol tutup (kanan atas, merah bersih seperti Video Packing).
        let closeButton = UIButton(type: .system)
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = UIColor(red: 0.97, green: 0.44, blue: 0.44, alpha: 1.0)
        closeButton.accessibilityLabel = "Tutup scanner"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        // Bereaksi saat DISENTUH (v1.1.71), bukan saat jari diangkat.
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchDown)
        topBar.addSubview(closeButton)

        // Overlay feedback hasil scan di tengah kamera
        // (v1.1.85, diperbesar v1.1.89): bentuknya seperti
        // overlay modul webapp — kartu besar di tengah layar
        // kamera, bukan banner kecil di atas.
        feedbackBanner.layer.cornerRadius = 20
        feedbackBanner.layer.borderWidth = 1.5
        feedbackBanner.layer.shadowColor = UIColor.black.cgColor
        feedbackBanner.layer.shadowOpacity = 0.35
        feedbackBanner.layer.shadowRadius = 18
        feedbackBanner.layer.shadowOffset = CGSize(width: 0, height: 6)
        feedbackBanner.alpha = 0
        feedbackBanner.isUserInteractionEnabled = false
        feedbackBanner.translatesAutoresizingMaskIntoConstraints = false

        feedbackIconView.contentMode = .scaleAspectFit
        feedbackIconView.tintColor = .white
        feedbackIconView.translatesAutoresizingMaskIntoConstraints = false

        feedbackTitleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        feedbackTitleLabel.textColor = .white
        feedbackTitleLabel.numberOfLines = 2
        feedbackTitleLabel.textAlignment = .center

        feedbackDetailLabel.font = .systemFont(ofSize: 15, weight: .medium)
        feedbackDetailLabel.textColor = UIColor.white.withAlphaComponent(0.94)
        feedbackDetailLabel.numberOfLines = 3
        feedbackDetailLabel.textAlignment = .center

        let textStack = UIStackView(arrangedSubviews: [feedbackTitleLabel, feedbackDetailLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        feedbackBanner.addSubview(feedbackIconView)
        feedbackBanner.addSubview(textStack)
        view.addSubview(feedbackBanner)

        NSLayoutConstraint.activate([
            feedbackIconView.centerXAnchor.constraint(equalTo: feedbackBanner.centerXAnchor),
            feedbackIconView.topAnchor.constraint(equalTo: feedbackBanner.topAnchor, constant: 18),
            feedbackIconView.widthAnchor.constraint(equalToConstant: 48),
            feedbackIconView.heightAnchor.constraint(equalToConstant: 48),

            textStack.leadingAnchor.constraint(equalTo: feedbackBanner.leadingAnchor, constant: 18),
            textStack.trailingAnchor.constraint(equalTo: feedbackBanner.trailingAnchor, constant: -18),
            textStack.topAnchor.constraint(equalTo: feedbackIconView.bottomAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: feedbackBanner.bottomAnchor, constant: -18)
        ])

        // Tombol senter (di dalam top bar, kiri dari tombol X).
        torchButton.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
        torchButton.tintColor = .white
        torchButton.accessibilityLabel = "Senter"
        torchButton.translatesAutoresizingMaskIntoConstraints = false
        torchButton.addTarget(self, action: #selector(torchTapped), for: .touchDown)
        topBar.addSubview(torchButton)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            titleLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            titleLabel.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -13),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 38),
            closeButton.heightAnchor.constraint(equalToConstant: 38),

            torchButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),
            torchButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            torchButton.widthAnchor.constraint(equalToConstant: 38),
            torchButton.heightAnchor.constraint(equalToConstant: 38),

            feedbackBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            feedbackBanner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            feedbackBanner.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 28),
            feedbackBanner.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -28),
            feedbackBanner.widthAnchor.constraint(lessThanOrEqualToConstant: 340),

            hintPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintPill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -34),
            hintPill.heightAnchor.constraint(equalToConstant: 30),
            hintPill.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            hintPill.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),

            hintLabel.leadingAnchor.constraint(equalTo: hintPill.leadingAnchor, constant: 14),
            hintLabel.trailingAnchor.constraint(equalTo: hintPill.trailingAnchor, constant: -14),
            hintLabel.centerYAnchor.constraint(equalTo: hintPill.centerYAnchor)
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
        message.text = "WMS membutuhkan kamera untuk memindai barcode. Aktifkan izin kamera di Pengaturan iPhone > WMS > Kamera."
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
        hintPill.isHidden = true
        trackingBox.isHidden = true
        torchButton.isHidden = true
        view.bringSubviewToFront(deniedView)
        view.bringSubviewToFront(topBar)
    }

    private func configureAndStartSession() {
        sessionQueue.async { [weak self] in
            // Sudah ditutup sebelum konfigurasi berjalan (buka-tutup
            // cepat): jangan nyalakan kamera di belakang layar.
            guard let self = self, !self.finished else { return }
            self.session.beginConfiguration()
            // v1.1.99: kembalikan .high (1080p) agar barcode kecil/rapat tajam & cepat terbaca.
            // Panas tetap ditekan lewat rectOfInterest + cap 30fps + JS bridge ringan (v1.1.98).
            self.session.sessionPreset = .high

            // Kamera virtual (triple/dual-wide) dulu: iPhone Pro bisa
            // beralih sendiri ke ultra-wide untuk fokus makro jarak
            // dekat, jadi barcode yang ditempel dekat tidak blur.
            // Kamera wide tunggal jarak fokus minimumnya lebih jauh.
            guard let device = AVCaptureDevice.default(.builtInTripleCamera,
                                                       for: .video, position: .back)
                    ?? AVCaptureDevice.default(.builtInDualWideCamera,
                                               for: .video, position: .back)
                    ?? AVCaptureDevice.default(.builtInWideAngleCamera,
                                               for: .video, position: .back)
                    ?? AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.captureDevice = device
            self.session.addInput(input)
            self.configureFocusExposure(device)

            let output = AVCaptureMetadataOutput()
            guard self.session.canAddOutput(output) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.session.addOutput(output)
            self.metadataOutputRef = output
            // Callback deteksi di antrean khusus (v1.1.71), bukan
            // main: main yang sibuk (webview/render) tidak lagi
            // menunda hasil barcode yang sudah terbaca perangkat.
            output.setMetadataObjectsDelegate(self, queue: self.metadataQueue)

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

            // Preview layer sudah terpasang sejak viewDidLoad
            // (v1.1.71); sesi langsung jalan tanpa menunggu main.
            if !self.finished {
                self.session.startRunning()
                // v1.1.99: batasi frame rate scanner maks 30 fps (mencegah lonjakan 60 fps
                // yang bikin panas, tetapi tetap mulus & tajam untuk autofocus).
                if (try? device.lockForConfiguration()) != nil {
                    let supports30fps = device.activeFormat.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
                    }
                    if supports30fps {
                        let target = CMTime(value: 1, timescale: 30)
                        device.activeVideoMinFrameDuration = target
                        device.activeVideoMaxFrameDuration = target
                    }
                    device.unlockForConfiguration()
                }
                DispatchQueue.main.async { [weak self] in
                    self?.updateMetadataRectOfInterest()
                }
            }
        }
    }

    /// Fokus + exposure tajam dan cepat untuk barcode jarak dekat.
    /// Dulu tidak disetel sama sekali: mode bawaan perangkat bisa
    /// mengunci fokus di jarak jauh / berburu pelan (smooth AF),
    /// sehingga barcode dekat tampak blur dan lama terbaca.
    private func configureFocusExposure(_ device: AVCaptureDevice) {
        // Reset penuh gaya scanner: zoom kembali 1x (bukan 0,5/2x
        // sisa kamera foto), continuous auto focus + exposure di
        // tengah, smooth AF mati (kunci fokus cepat), rentang
        // fokus prioritas jarak dekat, bias exposure 0.
        resetDeviceState(device, forScanner: true)
        NotificationCenter.default.addObserver(
            self, selector: #selector(subjectAreaChanged),
            name: AVCaptureDevice.subjectAreaDidChangeNotification,
            object: device)
    }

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

    @objc private func tapToFocus(_ gesture: UITapGestureRecognizer) {
        guard let device = captureDevice, let preview = previewLayer,
              !finished else { return }
        let point = gesture.location(in: view)
        let devicePoint = preview.captureDevicePointConverted(fromLayerPoint: point)
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
            }
            if device.isFocusModeSupported(.autoFocus) {
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = devicePoint
            }
            if device.isExposureModeSupported(.autoExpose) {
                device.exposureMode = .autoExpose
            }
            device.unlockForConfiguration()
        } catch { }
        // Indikator kuning di titik ketuk, lalu memudar.
        focusIndicatorView.frame = CGRect(x: point.x - 36, y: point.y - 36,
                                          width: 72, height: 72)
        focusIndicatorView.alpha = 1
        focusIndicatorView.transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
        UIView.animate(withDuration: 0.25, animations: {
            self.focusIndicatorView.transform = .identity
        }, completion: { _ in
            UIView.animate(withDuration: 0.4, delay: 0.35, animations: {
                self.focusIndicatorView.alpha = 0
            })
        })
        // Sesudah fokus ketuk mengunci, kembali continuous supaya
        // barcode yang digeser tetap diikuti fokusnya.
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
    }

    @objc private func pinchZoom(_ gesture: UIPinchGestureRecognizer) {
        guard let device = captureDevice, !finished else { return }
        if gesture.state == .began {
            pinchStartZoom = device.videoZoomFactor
        }
        let maxZoom = min(device.maxAvailableVideoZoomFactor,
                          wideZoomFactor(for: device) * 4)
        let target = max(device.minAvailableVideoZoomFactor,
                         min(pinchStartZoom * gesture.scale, maxZoom))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = target
            device.unlockForConfiguration()
        } catch { }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    /// Hentikan sesi TANPA memblokir main thread. Dulu stopRunning
    /// ditunggu sinkron (sessionQueue.sync) sebelum dismiss: antrean
    /// sesi bisa berisi konfigurasi/start/torch, dan stopRunning
    /// sendiri tidak instan, jadi klik X terasa macet dan dismiss +
    /// callback batal tertunda — ketukan ikon berikutnya ikut lama.
    /// Sekarang dismiss/callback jalan seketika; sesi berhenti async
    /// di antreannya sendiri. Scanner berikutnya memakai sesi/VC
    /// baru, dan konfigurasi terlambat dijaga flag finished, jadi
    /// tidak ada kamera menyala di belakang layar.
    private func stopSessionAndWait() {
        stopSession()
    }

    // MARK: - Hasil pindaian

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        // Jalan di metadataQueue (v1.1.71): klaim hasil sekali saja
        // dengan lock, lalu serahkan ke main untuk callback+dismiss.
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue, !value.isEmpty else {
            // Frame kosong: catat sejak kapan barcode tidak
            // terlihat. Dipakai membedakan barcode sama yang
            // masih diam di depan kamera (satu scan) dari yang
            // sempat ditarik lalu disodorkan lagi (scan baru).
            if continuousMode && continuousAbsentSince == nil {
                continuousAbsentSince = Date()
            }
            DispatchQueue.main.async { [weak self] in
                self?.trackingBox.isHidden = true
            }
            return
        }
        if let preview = previewLayer,
           let transformed = preview.transformedMetadataObject(for: object) {
            let boxFrame = transformed.bounds.insetBy(dx: -4, dy: -4)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.finished else { return }
                self.trackingBox.frame = boxFrame
                self.trackingBox.isHidden = false
            }
        }
        if continuousMode {
            let now = Date()
            // Setiap barcode yang dibaca langsung dicek, dan
            // barcode SAMA berulang secepat mungkin (v1.1.93):
            // cukup sempat keluar frame >=0,08 detik lalu masuk
            // lagi sudah scan baru seketika; jalur cadangan
            // bila frame kosong tidak terkirim: gap bacaan
            // >=0,18 detik (sebelumnya 0,35) juga scan baru.
            // Barcode sama yang masih diam terus di depan
            // kamera tetap satu scan, tidak membanjiri webapp.
            let seenGap = now.timeIntervalSince(lastContinuousSeenAt)
            let absentFor = continuousAbsentSince.map {
                now.timeIntervalSince($0)
            } ?? 0
            continuousAbsentSince = nil
            lastContinuousSeenAt = now
            if now.timeIntervalSince(lastAnyScanAt) < 0.06 { return }
            if value == lastContinuousValue && seenGap < 0.18 &&
                absentFor < 0.08 { return }
            lastAnyScanAt = now
            lastContinuousValue = value
            lastContinuousAt = now
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.finished else { return }
                self.onContinuousResult?(value)
                // Overlay hanya untuk hasil akhir webapp
                // (berhasil/duplikat/tidak ditemukan) seperti
                // modul webapp-nya; "Memproses" tidak menutupi
                // bidikan saat scan beruntun (v1.1.89).
                self.successHaptic.notificationOccurred(.success)
                AudioServicesPlaySystemSound(1057)
            }
            return
        }
        finishLock.lock()
        let alreadyFinished = finished
        if !alreadyFinished { finished = true }
        finishLock.unlock()
        guard !alreadyFinished else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let callback = self.onResult
            callback?(value)
            self.dismiss(animated: false)
            self.successHaptic.notificationOccurred(.success)
            AudioServicesPlaySystemSound(1057)
        }
    }

    /// Bersihkan teks feedback dari HTML mentah webapp
    /// (mis. "⚠️ <b>No. pesanan tidak ditemukan.</b><br>
    /// <span style='font-size:0.85rem;'>…") jadi teks bersih
    /// sebelum tampil di overlay (v1.1.90). Bridge JS sudah
    /// membersihkan lebih dulu; ini penjaga terakhir untuk
    /// jalur jembatan eksplisit dari kode web.
    private static func cleanFeedbackText(_ text: String) -> String {
        var clean = text
        // Entity umum didecode dulu supaya HTML ter-encode
        // (&lt;b&gt;) ikut ter-strip di langkah berikutnya.
        for (entity, replacement) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&amp;", "&")
        ] {
            clean = clean.replacingOccurrences(
                of: entity, with: replacement,
                options: .caseInsensitive)
        }
        clean = clean.replacingOccurrences(
            of: "<br\\s*/?>", with: " ",
            options: [.regularExpression, .caseInsensitive])
        clean = clean.replacingOccurrences(
            of: "</(p|div|li|tr|h[1-6])>", with: " ",
            options: [.regularExpression, .caseInsensitive])
        clean = clean.replacingOccurrences(
            of: "<[^>]*>", with: " ",
            options: .regularExpression)
        clean = clean.replacingOccurrences(
            of: "\\s+", with: " ",
            options: .regularExpression)
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        // Simbol peringatan/centang di awal pesan webapp
        // tidak perlu: ikon overlay sudah menunjukkannya.
        let leadingSymbols: Set<Character> = [
            "⚠", "\u{FE0F}", "✔", "✖", "❌", "✅", " "
        ]
        while let first = clean.first, leadingSymbols.contains(first) {
            clean.removeFirst()
        }
        return clean.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Judul/detail sama persis cukup tampil sekali sebagai
    /// judul; detail lebih informatif tetap tampil, pengulangan
    /// judul di awal detail dibuang (v1.1.91). Penjaga terakhir
    /// untuk jembatan eksplisit kode web yang mengirim judul
    /// dan detail sama, mis. "Tidak Ditemukan" dua kali.
    private static func dedupeFeedbackDetail(
        title: String, detail: String
    ) -> (title: String, detail: String) {
        func key(_ text: String) -> String {
            var value = text.lowercased()
            while let last = value.last,
                  ".!?:;".contains(last) {
                value.removeLast()
            }
            return value.trimmingCharacters(
                in: .whitespacesAndNewlines)
        }
        if title.isEmpty { return (detail, "") }
        if detail.isEmpty || key(detail) == key(title) {
            return (title, "")
        }
        if detail.lowercased().hasPrefix(title.lowercased()) {
            var rest = String(detail.dropFirst(title.count))
            while let first = rest.first,
                  " .!?:;-".contains(first) {
                rest.removeFirst()
            }
            rest = rest.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if rest.isEmpty { return (title, "") }
            return (title, rest.prefix(1).uppercased() +
                String(rest.dropFirst()))
        }
        return (title, detail)
    }

    /// Tampilkan banner feedback hasil scan (berhasil / tidak ditemukan / duplikat)
    /// langsung di dalam layar kamera native (v1.1.85).
    func showFeedback(style: String, title: String, detail: String, duration: TimeInterval = 2.8) {
        let pair = Self.dedupeFeedbackDetail(
            title: Self.cleanFeedbackText(title),
            detail: Self.cleanFeedbackText(detail))
        let title = pair.title
        let detail = pair.detail
        guard !title.isEmpty else { return }
        // Anti-dobel HANYA untuk kejadian yang sama terkirim dua
        // jalur sekaligus (jembatan eksplisit + deteksi otomatis)
        // dalam 0,1 detik; hasil scan berikutnya — termasuk
        // hasil sama beruntun — selalu tampil lagi (v1.1.92).
        let feedbackKey = style.lowercased() + "|" + title +
            "|" + detail
        let now = Date()
        if feedbackKey == lastFeedbackKey &&
            now.timeIntervalSince(lastFeedbackAt) < 0.1 {
            return
        }
        lastFeedbackKey = feedbackKey
        lastFeedbackAt = now
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.finished else { return }
            self.feedbackGeneration += 1
            let generation = self.feedbackGeneration
            self.feedbackHideWork?.cancel()
            let bg: UIColor
            let border: UIColor
            let iconName: String
            switch style.lowercased() {
            case "success":
                bg = UIColor(red: 0x05 / 255, green: 0x96 / 255, blue: 0x69 / 255, alpha: 0.92)
                border = UIColor(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255, alpha: 0.55)
                iconName = "checkmark.circle.fill"
            case "error":
                bg = UIColor(red: 0xB9 / 255, green: 0x1C / 255, blue: 0x1C / 255, alpha: 0.92)
                border = UIColor(red: 0xF8 / 255, green: 0x71 / 255, blue: 0x71 / 255, alpha: 0.55)
                iconName = "xmark.circle.fill"
            case "warning":
                bg = UIColor(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x06 / 255, alpha: 0.92)
                border = UIColor(red: 0xFB / 255, green: 0xBF / 255, blue: 0x24 / 255, alpha: 0.55)
                iconName = "exclamationmark.triangle.fill"
            default:
                bg = UIColor(red: 0x0F / 255, green: 0x17 / 255, blue: 0x2A / 255, alpha: 0.88)
                border = UIColor.white.withAlphaComponent(0.22)
                iconName = "qrcode.viewfinder"
            }
            self.feedbackBanner.backgroundColor = bg
            self.feedbackBanner.layer.borderColor = border.cgColor
            self.feedbackIconView.image = UIImage(systemName: iconName)
            self.feedbackTitleLabel.text = title
            self.feedbackDetailLabel.text = detail
            self.feedbackDetailLabel.isHidden = detail.isEmpty
            self.view.bringSubviewToFront(self.feedbackBanner)
            // Overlay muncul langsung di tengah kamera dengan
            // pop halus seperti overlay modul webapp (v1.1.89).
            // Pop SELALU diulang dari awal, juga saat overlay
            // hasil sebelumnya masih tampil dan hasilnya sama:
            // setiap hasil scan terlihat tampil saat itu juga,
            // bukan diam seperti tidak ada feedback (v1.1.91).
            self.feedbackBanner.layer.removeAllAnimations()
            // Tampil penuh seketika (v1.1.93): alpha langsung 1,
            // pop skala saja yang dianimasikan singkat, jadi
            // feedback terasa muncul saat itu juga tiap scan.
            self.feedbackBanner.alpha = 1
            self.feedbackBanner.transform =
                CGAffineTransform(scaleX: 0.94, y: 0.94)
            UIView.animate(withDuration: 0.12,
                           delay: 0,
                           usingSpringWithDamping: 0.82,
                           initialSpringVelocity: 0.4,
                           options: [.allowUserInteraction]) {
                self.feedbackBanner.alpha = 1
                self.feedbackBanner.transform = .identity
            }
            // Suara + denyutan mengikuti hasil (v1.1.93):
            // berhasil nada naik, duplikat nada dobel, tidak
            // ditemukan nada rendah turun — beda jelas tanpa
            // melihat layar, dan bunyi setiap scan termasuk
            // barcode sama berulang. Sebelumnya overlay hanya
            // berdenyut tanpa suara hasil, jadi tidak ditemukan
            // tidak terdengar apa-apa selain tick bacaan.
            self.playFeedbackSound(style: style)
            switch style.lowercased() {
            case "success":
                self.successHaptic.notificationOccurred(.success)
            case "warning":
                self.successHaptic.notificationOccurred(.warning)
            case "error":
                self.successHaptic.notificationOccurred(.error)
            default:
                break
            }
            let work = DispatchWorkItem { [weak self] in
                // Timer sembunyi hasil lama tidak boleh
                // menyembunyikan overlay hasil yang lebih baru.
                guard let self = self,
                      generation == self.feedbackGeneration else {
                    return
                }
                UIView.animate(withDuration: 0.22) {
                    self.feedbackBanner.alpha = 0
                }
            }
            self.feedbackHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    /// Nada feedback per hasil scan (v1.1.93), disintesis
    /// sendiri (sine PCM) supaya tidak bergantung ID suara
    /// sistem yang mirip-mirip: berhasil dua nada naik cerah,
    /// duplikat dua nada sama, tidak ditemukan dua nada rendah
    /// turun. Kategori ambient + mixWithOthers sama seperti
    /// tick bacaan: tidak memunculkan kartu Now Playing dan
    /// mengikuti saklar senyap iPhone.
    private func prepareFeedbackSounds() {
        try? AVAudioSession.sharedInstance().setCategory(
            .ambient, mode: .default, options: [.mixWithOthers])
        let patterns: [String: [(Double, Double)]] = [
            "success": [(1568, 0.09), (2093, 0.13)],
            "warning": [(880, 0.10), (880, 0.10)],
            "error": [(392, 0.15), (262, 0.22)],
            "info": [(1047, 0.09)]
        ]
        for (style, notes) in patterns {
            if let player = Self.makeTonePlayer(notes: notes) {
                player.volume = 1
                player.prepareToPlay()
                feedbackSoundPlayers[style] = player
            }
        }
    }

    private func playFeedbackSound(style: String) {
        let key = ["success", "warning", "error"]
            .contains(style.lowercased())
            ? style.lowercased() : "info"
        guard let player = feedbackSoundPlayers[key] else {
            // Cadangan bila pemutar gagal dibuat: tick sistem
            // tetap bunyi daripada diam sama sekali.
            AudioServicesPlaySystemSound(1057)
            return
        }
        // Hasil sama beruntun: mulai lagi dari awal supaya
        // setiap scan terdengar bunyinya sendiri.
        player.stop()
        player.currentTime = 0
        player.play()
    }

    /// Buat AVAudioPlayer dari nada sine (frekuensi Hz, durasi
    /// detik) dengan jeda 45 ms antar nada dan envelope
    /// fade-in/out 8 ms supaya tidak bunyi klik.
    private static func makeTonePlayer(
        notes: [(Double, Double)]
    ) -> AVAudioPlayer? {
        let sampleRate = 44100.0
        var samples: [Int16] = []
        for (index, note) in notes.enumerated() {
            if index > 0 {
                samples.append(contentsOf: [Int16](
                    repeating: 0, count: Int(0.045 * sampleRate)))
            }
            let count = Int(note.1 * sampleRate)
            let fade = max(1.0, 0.008 * sampleRate)
            for i in 0..<count {
                let envelope = min(
                    1.0, min(Double(i), Double(count - i)) / fade)
                let value = sin(
                    2 * Double.pi * note.0 * Double(i) / sampleRate)
                    * 0.55 * envelope
                samples.append(Int16(value * 32767))
            }
        }
        // WAV PCM 16-bit mono.
        var data = Data()
        func appendText(_ text: String) {
            data.append(Data(text.utf8))
        }
        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            data.append(Data(bytes: &little, count: 4))
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            data.append(Data(bytes: &little, count: 2))
        }
        let byteCount = UInt32(samples.count * 2)
        appendText("RIFF")
        appendLE32(36 + byteCount)
        appendText("WAVEfmt ")
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate) * 2)
        appendLE16(2)
        appendLE16(16)
        appendText("data")
        appendLE32(byteCount)
        for sample in samples {
            appendLE16(UInt16(bitPattern: sample))
        }
        return try? AVAudioPlayer(data: data)
    }

    // MARK: - Aksi tombol

    @objc private func closeTapped() {
        finishLock.lock()
        let alreadyFinished = finished
        if !alreadyFinished { finished = true }
        finishLock.unlock()
        guard !alreadyFinished else { return }
        let callback = onCancel
        // Callback sebelum dismiss, sama seperti jalur hasil:
        // cleanup modal web selesai di belakang scanner native.
        // Senter/sesi/reset perangkat dibersihkan async di
        // viewWillDisappear (v1.1.71), tidak menahan X.
        callback?()
        dismiss(animated: false)
    }

    @objc private func torchTapped() {
        torchOn.toggle()
        setTorch(on: torchOn)
        torchButton.setImage(UIImage(systemName: torchOn ? "bolt.fill" : "bolt.slash.fill"),
                             for: .normal)
    }

    private func setTorch(on: Bool) {
        guard let device = captureDevice, device.hasTorch else { return }
        // Langsung, tidak diantrekan ke sessionQueue: antrean itu
        // bisa berisi konfigurasi/start yang lama, dan torch mati
        // saat close tidak boleh menunda dismiss.
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
        } catch {
            // Senter gagal dinyalakan bukan alasan menggagalkan scan.
        }
    }

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
