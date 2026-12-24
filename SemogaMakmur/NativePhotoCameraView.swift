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
/// ke galeri. Kualitas penuh sensor (dibatasi sisi terpanjang
/// 1920 px supaya data URL dan unggahan webapp tetap wajar, hasil
/// tetap jernih), orientasi dibenarkan sebelum dikirim.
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
    /// Callback sesi ini sudah diserahkan (cancel/foto): jalur
    /// dismiss yang diulang watchdog tidak boleh mengirimnya
    /// dua kali ke webapp (v1.1.56).
    private var callbackDelivered = false
    private var capturing = false
    private var torchOn = false

    private let closeButton = UIButton(type: .system)
    private let previewCloseButton = UIButton(type: .system)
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
    /// Indeks tombol zoom yang sedang ditandai; animasi tanda
    /// hanya berjalan bila indeks benar-benar berganti
    /// (v1.1.55 — dulu KVO videoZoomFactor menganimasikan
    /// tombol tiap perubahan faktor selama ramp/cubit dan
    /// membuat zoom terasa berat/patah).
    private var selectedZoomIndex = -1
    private var lastPinchApplyAt: TimeInterval = 0
    /// Sesi sudah dikonfigurasi sekali; buka berikutnya hanya
    /// startRunning, tanpa konfigurasi ulang (v1.1.55).
    private var sessionConfigured = false

    // Layar hasil foto native: foto full-screen + Ambil Ulang/
    // Simpan/close native. TANPA live watermark native (v1.1.11):
    // tidak ada request lokasi, geocode, atau peta di preview —
    // watermark digambar webapp seperti biasa dari foto mentah
    // yang diserahkan, jadi hasil simpan tidak berubah.
    private let previewContainer = UIView()
    private let previewImageView = UIImageView()
    private var capturedDataURL: String?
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
        // Preview layer dibuat sekali di awal (sesi masih
        // kosong) supaya presentasi tidak menunggu konfigurasi
        // sesi selesai untuk menampilkan layar kamera.
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        if let connection = preview.connection,
           connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        view.layer.insertSublayer(preview, at: 0)
        previewLayer = preview
        // Cubit untuk zoom, selain tombol 0,5 / 1 / 2.
        let pinch = UIPinchGestureRecognizer(target: self,
                                             action: #selector(pinchZoom(_:)))
        // Gesture di view induk tidak boleh membatalkan sentuhan
        // tombol (terutama X): cancelsTouchesInView bawaan true
        // bisa membuat touchUpInside tombol tidak pernah sampai
        // dan layar kamera terasa nyangkut saat cancel (v1.1.56).
        pinch.cancelsTouchesInView = false
        view.addGestureRecognizer(pinch)
        checkCameraPermissionAndStart()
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
        // Kamera dipakai ulang: viewDidLoad tidak jalan lagi,
        // jadi sesi yang dihentikan cancel sebelumnya harus
        // dijalankan lagi di sini supaya preview sudah hidup
        // saat ditampilkan (v1.1.56).
        if sessionConfigured, viewIfLoaded?.window == nil,
           !isBeingPresented {
            finished = false
            callbackDelivered = false
            configureAndStartSession()
        }
    }

    /// Buang kamera hangat yang tidak jadi dipakai: hentikan
    /// sesi dan kembalikan perangkat ke keadaan netral supaya
    /// tidak bocor ke scanner/kamera berikutnya.
    func discardPrewarm() {
        // Kamera yang sedang tampil tidak boleh dibuang timer
        // prewarm: discard hanya untuk kamera hangat menganggur.
        guard !isBeingPresented, viewIfLoaded?.window == nil else {
            return
        }
        captureDevice?.cancelVideoZoomRamp()
        NotificationCenter.default.removeObserver(self)
        stopSession()
        setTorch(on: false)
        resetDeviceStateAsync()
    }

    /// Siapkan kamera yang sama untuk dipakai lagi (v1.1.55):
    /// sesi yang sudah dikonfigurasi tidak dibangun ulang,
    /// buka berikutnya hanya startRunning di antrean sesi.
    func prepareForReuse(facing: String) {
        // Jangan reset keadaan sesi yang sedang tampil: prewarm
        // yang datang terlambat tidak boleh menghidupkan lagi
        // callback/dismiss sesi yang sudah selesai (v1.1.56).
        guard !isBeingPresented, viewIfLoaded?.window == nil else {
            return
        }
        finished = false
        callbackDelivered = false
        capturing = false
        capturedDataURL = nil
        if isViewLoaded { view.alpha = 1 }
        previewContainer.isHidden = true
        previewContainer.alpha = 1
        previewImageView.image = nil
        shutterButton.isEnabled = true
        let wanted: AVCaptureDevice.Position =
            facing == "user" ? .front : .back
        initialFacing = facing
        if sessionConfigured, wanted != position {
            position = wanted
            switchCamera(to: wanted)
        } else {
            position = wanted
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Kamera dipakai ulang antar buka (v1.1.55): viewDidLoad
        // hanya jalan sekali, sedangkan viewWillDisappear
        // menghentikan sesi tiap cancel/simpan. Tanpa start
        // ulang di sini, buka berikutnya menampilkan frame beku
        // terakhir dan terasa nyangkut. Sesi yang sudah
        // dikonfigurasi cukup startRunning lagi; yang belum
        // (izin baru diberikan) lewat jalur konfigurasi biasa.
        if isViewLoaded { view.alpha = 1 }
        guard !finished else { return }
        if sessionConfigured {
            configureAndStartSession()
        }
        // X selalu paling atas dan bisa ditekan, apa pun lapisan
        // yang terakhir ditambahkan (preview hasil/denied).
        view.bringSubviewToFront(closeButton)
        if !previewContainer.isHidden {
            view.bringSubviewToFront(previewContainer)
            previewContainer.bringSubviewToFront(previewCloseButton)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        captureDevice?.cancelVideoZoomRamp()
        NotificationCenter.default.removeObserver(self)
        stopSession()
        setTorch(on: false)
        // Kembalikan perangkat ke keadaan netral di antrean
        // sesi (bukan main thread): kunci fokus ketuk, zoom 2x,
        // atau bias exposure kamera foto tidak boleh bocor ke
        // scanner/kamera web berikutnya, dan dismiss tidak
        // tertahan lockForConfiguration.
        resetDeviceStateAsync()
    }

    private func resetDeviceStateAsync() {
        guard let device = captureDevice else { return }
        sessionQueue.async { [weak self] in
            self?.resetDeviceState(device, forScanner: false)
        }
    }

    // MARK: - Antarmuka

    private func buildInterface() {
        // Tombol tutup (kiri atas).
        configureRoundButton(closeButton, systemName: "xmark",
                             accessibilityLabel: "Tutup kamera")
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

        // Tombol jepret besar di bawah tengah, gaya kamera iOS:
        // lingkaran putih dengan cincin.
        shutterButton.backgroundColor = .white
        shutterButton.layer.cornerRadius = 36
        shutterButton.layer.borderColor = UIColor.white.cgColor
        shutterButton.layer.borderWidth = 4
        shutterButton.accessibilityLabel = "Ambil foto"
        shutterButton.translatesAutoresizingMaskIntoConstraints = false
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        view.addSubview(shutterButton)

        // Tombol ganti kamera depan/belakang (kanan bawah).
        switchButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera.fill"),
                              for: .normal)
        switchButton.tintColor = .white
        switchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        switchButton.layer.cornerRadius = 24
        switchButton.accessibilityLabel = "Ganti kamera"
        switchButton.translatesAutoresizingMaskIntoConstraints = false
        switchButton.addTarget(self, action: #selector(switchTapped), for: .touchUpInside)
        view.addSubview(switchButton)

        // Kotak fokus saat layar diketuk.
        focusView.layer.borderColor = UIColor.systemYellow.cgColor
        focusView.layer.borderWidth = 2
        focusView.isHidden = true
        focusView.isUserInteractionEnabled = false
        view.addSubview(focusView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(focusTapped(_:)))
        tap.cancelsTouchesInView = false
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

    private func configureRoundButton(_ button: UIButton,
                                      systemName: String,
                                      accessibilityLabel: String) {
        button.setImage(UIImage(systemName: systemName), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        button.layer.cornerRadius = 24
        button.accessibilityLabel = accessibilityLabel
        button.translatesAutoresizingMaskIntoConstraints = false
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
        view.bringSubviewToFront(closeButton)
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
        return CGFloat(truncating: firstSwitch)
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
                // Smooth AF adalah mode lambat khusus rekam video;
                // untuk foto tajam & scanner harus dimatikan supaya
                // lensa langsung mengunci fokus cepat.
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
        selectedZoomIndex = -1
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
                             for: .touchUpInside)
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
        // Hanya animasikan bila pilihan benar-benar berganti;
        // panggilan beruntun selama cubit/ramp tidak menumpuk
        // animasi tombol (v1.1.55).
        guard bestIndex != selectedZoomIndex else { return }
        selectedZoomIndex = bestIndex
        UIView.animate(withDuration: 0.18, delay: 0,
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

    /// Pasang zoom dengan ramp halus gaya kamera iOS.
    /// Perpindahan ~0,35 detik (v1.1.55; 0,55 detik terasa
    /// berat/lambat), ramp lama dibatalkan dulu supaya
    /// ketukan beruntun tidak saling melawan. Tanda pilihan
    /// mengikuti target sejak ketukan, tanpa KVO per frame.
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
                let rate = Float(min(max(octaves / 0.35, 1.0), 3.0))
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
        // Cubit ringan (v1.1.55): terapkan paling rapat tiap
        // 16ms dan hanya bila berubah berarti; keadaan akhir
        // selalu diterapkan saat jari lepas. Lock konfigurasi
        // tiap peristiwa cubit membuat zoom terasa berat.
        let now = CACurrentMediaTime()
        let isFinal = gesture.state == .ended ||
            gesture.state == .cancelled
        if (isFinal || now - lastPinchApplyAt >= 0.016),
           abs(target - device.videoZoomFactor) > 0.001 {
            lastPinchApplyAt = now
            setZoom(target, on: device, animated: false)
        }
    }

    /// Area subjek berubah jauh: lepas kunci fokus ketuk,
    /// kembali continuous di tengah.
    @objc private func subjectAreaChanged() {
        guard let device = captureDevice, !finished else { return }
        sessionQueue.async {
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
    }

    private func configureAndStartSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            // Sudah dikonfigurasi (prewarm/pakai ulang): cukup
            // jalankan lagi, tanpa beginConfiguration dan
            // tanpa membangun ulang input/output (v1.1.55).
            if self.sessionConfigured {
                if let device = self.captureDevice {
                    self.resetDeviceState(device, forScanner: false)
                    NotificationCenter.default.removeObserver(
                        self,
                        name: AVCaptureDevice
                            .subjectAreaDidChangeNotification,
                        object: nil)
                    NotificationCenter.default.addObserver(
                        self,
                        selector: #selector(self.subjectAreaChanged),
                        name: AVCaptureDevice
                            .subjectAreaDidChangeNotification,
                        object: device)
                    DispatchQueue.main.async { [weak self] in
                        self?.rebuildZoomButtons(for: device)
                    }
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                return
            }
            self.session.beginConfiguration()
            // Preset .photo (v1.1.60): preset .high (v1.1.55)
            // membatasi supportedMaxPhotoDimensions format
            // aktif ke resolusi video, hasil dropship buram
            // dibanding PWA. Preview tetap ringan lewat cap
            // 30fps + sesi pakai ulang + tanpa KVO zoom;
            // jepret memakai dimensi foto penuh perangkat.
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
            self.capFrameRate(for: device)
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
            self.applyMaxPhotoDimensions(for: device)
            self.session.commitConfiguration()
            // Pastikan zoom lensa utama 1x + fokus continuous tetap
            // terpasang SESUDAH commitConfiguration() (v1.1.64):
            // di kamera virtual multi-lensa, commitConfiguration() bisa
            // mereset zoomFactor kembali ke 1.0 (ultra-wide 0.5x) yang
            // membuat hasil foto terlihat buram/terpotong.
            self.resetDeviceState(device, forScanner: false)
            self.sessionConfigured = true

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let device = self.captureDevice {
                    self.rebuildZoomButtons(for: device)
                }
                self.view.setNeedsLayout()
            }
            self.session.startRunning()
        }
    }

    /// Preview cukup 30fps (v1.1.55): format .high bisa
    /// berjalan 60fps dan membebani GPU/panas tanpa manfaat
    /// untuk foto bukti. Hanya dipasang bila format aktif
    /// memang mendukung rentang itu.
    private func capFrameRate(for device: AVCaptureDevice) {
        let ranges = device.activeFormat
            .videoSupportedFrameRateRanges
        guard ranges.contains(where: {
            $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
        }) else { return }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration =
                CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration =
                CMTime(value: 1, timescale: 30)
            device.unlockForConfiguration()
        } catch { }
    }

    /// Pilihan dimensi tangkapan dari daftar resmi perangkat:
    /// `activeFormat.supportedMaxPhotoDimensions`. Ambil yang
    /// terbesar dengan sisi terpanjang <= 4032 px (12 MP;
    /// sensor 48 MP penuh berat di memori tanpa manfaat
    /// untuk foto bukti);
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
        photoOutput.maxPhotoQualityPrioritization = .quality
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
        shutterButton.isEnabled = false
        // Fokus tajam tanpa memicu re-hunt (v1.1.62):
        // Mengubah focusMode ke .autoFocus saat tombol jepret
        // ditekan memicu pemindaian fokus ulang dari awal, dan
        // capture sering terjadi saat lensa baru mulai bergerak
        // sehingga hasil foto buram. Biarkan .continuousAutoFocus
        // yang sudah terkunci; tunggu singkat hanya bila lensa
        // memang sedang menyesuaikan fokus/exposure saat ini.
        if let device = captureDevice,
           (device.isAdjustingFocus || device.isAdjustingExposure) {
            waitForFocusThenCapture(device: device, attempts: 0)
            return
        }
        performCapture()
    }

    private func waitForFocusThenCapture(
        device: AVCaptureDevice, attempts: Int) {
        guard !finished, capturing else { return }
        if (!device.isAdjustingFocus &&
            !device.isAdjustingExposure) || attempts >= 9 {
            performCapture()
            return
        }
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.05) { [weak self] in
            self?.waitForFocusThenCapture(
                device: device, attempts: attempts + 1)
        }
    }

    private func performCapture() {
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
        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = .quality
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
        photoProcessingQueue.async { [weak self] in
            let processed = Self.processPhoto(data: data)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.capturing = false
                self.shutterButton.isEnabled = true
                guard !self.finished, let processed = processed else {
                    // Jepretan gagal diproses: tetap di kamera.
                    return
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.stopSession()
                self.setTorch(on: false)
                if self.showsNativePreview {
                    self.capturedDataURL = processed.dataURL
                    self.showNativePreview(image: processed.previewImage)
                } else {
                    let callback = self.onPhoto
                    let dataURL = processed.dataURL
                    self.finishSession { callback?(dataURL) }
                }
            }
        }
    }

    /// Proses foto tanpa mendekode resolusi sensor utuh: thumbnail
    /// ImageIO (orientasi dibenarkan transform) maks 2560 px untuk
    /// data URL yang diserahkan ke webapp (JPEG 0,92 supaya
    /// sejernih PWA sesudah watermark webapp, bukan 0,85
    /// sebelumnya) dan maks 1080 px untuk preview native supaya
    /// memori aman. Kegagalan apa pun = nil, bukan crash.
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
        guard let fullImage = thumbnail(maxPixel: 2560),
              fullImage.size.width > 0, fullImage.size.height > 0,
              let jpeg = fullImage.jpegData(compressionQuality: 0.92) else {
            return nil
        }
        let previewImage = thumbnail(maxPixel: 1080) ?? fullImage
        return ("data:image/jpeg;base64," + jpeg.base64EncodedString(),
                previewImage)
    }

    // MARK: - Aksi tombol

    /// Selesaikan sesi tepat sekali dan tutup layar SEKETIKA
    /// (v1.1.56). Callback diserahkan sekali, tidak digantungkan
    /// pada completion dismiss: bila dismiss pertama tidak
    /// terjadi (presenting VC sedang transisi), watchdog
    /// mengulang dismiss lewat presentingViewController sampai
    /// layar benar-benar hilang — cancel tidak boleh nyangkut
    /// dan callback tidak boleh dobel. Stop sesi/reset perangkat
    /// berjalan async di antrean sesi, tidak menahan dismiss.
    private func finishSession(deliver: @escaping () -> Void) {
        guard !finished else { return }
        finished = true
        capturing = false
        captureDevice?.cancelVideoZoomRamp()
        stopSession()
        setTorch(on: false)
        if isViewLoaded { view.alpha = 1 }
        let presenter = presentingViewController
        dismiss(animated: false)
        if !callbackDelivered {
            callbackDelivered = true
            deliver()
        }
        // Watchdog dismiss: periksa sesudah jeda singkat; masih
        // di window = dismiss pertama gagal, ulangi dari
        // presenter (atau diri sendiri) tanpa mengirim callback
        // lagi.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            [weak self] in
            guard let self = self, self.viewIfLoaded?.window != nil
            else { return }
            if let presenter = presenter,
               presenter.presentedViewController === self {
                presenter.dismiss(animated: false)
            } else {
                self.dismiss(animated: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                [weak self] in
                guard let self = self,
                      self.viewIfLoaded?.window != nil else { return }
                // Jalan terakhir: dismiss dari kedua sisi.
                self.presentingViewController?
                    .dismiss(animated: false)
                self.dismiss(animated: false)
            }
        }
    }

    @objc private func closeTapped() {
        let callback = onCancel
        finishSession { callback?() }
    }

    @objc private func switchTapped() {
        guard !finished else { return }
        position = position == .back ? .front : .back
        switchCamera(to: position)
    }

    private func switchCamera(to newPosition: AVCaptureDevice.Position) {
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
                self.capFrameRate(for: device)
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
            if !self.session.isRunning {
                self.session.startRunning()
            }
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
        if closeButton.frame.contains(point) ||
           shutterButton.frame.contains(point) ||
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
            self.sessionQueue.async {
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

        configureRoundButton(previewCloseButton, systemName: "xmark",
                             accessibilityLabel: "Tutup hasil foto")
        previewCloseButton.addTarget(self, action: #selector(previewCloseTapped),
                                     for: .touchUpInside)
        previewContainer.addSubview(previewCloseButton)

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
                               for: .touchUpInside)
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
                             for: .touchUpInside)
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

            previewCloseButton.topAnchor.constraint(equalTo: previewContainer.safeAreaLayoutGuide.topAnchor, constant: 16),
            previewCloseButton.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -20),
            previewCloseButton.widthAnchor.constraint(equalToConstant: 48),
            previewCloseButton.heightAnchor.constraint(equalToConstant: 48),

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
        // Foto tampil seketika (tanpa kedip): container langsung di
        // atas preview kamera, fade sangat singkat. Tidak ada
        // watermark/lokasi/peta native di sini (v1.1.11).
        previewContainer.alpha = 0
        previewContainer.isHidden = false
        view.bringSubviewToFront(previewContainer)
        previewContainer.bringSubviewToFront(previewCloseButton)
        UIView.animate(withDuration: 0.18) { self.previewContainer.alpha = 1 }
    }

    @objc private func previewRetakeTapped() {
        guard !finished else { return }
        capturedDataURL = nil
        previewImageView.image = nil
        UIView.animate(withDuration: 0.15, animations: {
            self.previewContainer.alpha = 0
        }, completion: { _ in
            self.previewContainer.isHidden = true
            self.previewContainer.alpha = 1
        })
        // Kembali ke kamera native langsung, tanpa lewat webapp.
        // Keadaan perangkat direset dulu (zoom/fokus sesi jepret
        // sebelumnya tidak ikut), tombol zoom ditandai ulang.
        resetDeviceStateAsync()
        selectedZoomIndex = -1
        updateZoomButtonSelection()
        sessionQueue.async { [weak self] in
            guard let self = self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    @objc private func previewSaveTapped() {
        guard !finished, let dataURL = capturedDataURL else { return }
        let callback = onPhoto
        // Foto diserahkan MENTAH (watermark digambar webapp);
        // dismiss seketika tanpa menunggu animasi fade selesai
        // (animasi terputus tidak boleh menahan layar, v1.1.56).
        finishSession { callback?(dataURL) }
    }

    @objc private func previewCloseTapped() {
        let callback = onCancel
        finishSession { callback?() }
    }

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
