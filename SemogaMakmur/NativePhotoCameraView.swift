import UIKit
import AVFoundation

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
    private var capturing = false
    private var torchOn = false

    private let shutterButton = UIButton(type: .custom)
    private let switchButton = UIButton(type: .system)
    private let torchButton = UIButton(type: .system)
    private let deniedView = UIView()
    private let focusView = UIView()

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
        checkCameraPermissionAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
        setTorch(on: false)
    }

    // MARK: - Antarmuka

    private func buildInterface() {
        // Tombol tutup (kiri atas).
        let closeButton = makeRoundButton(systemName: "xmark",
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
        view.addGestureRecognizer(tap)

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

            switchButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            switchButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            switchButton.widthAnchor.constraint(equalToConstant: 48),
            switchButton.heightAnchor.constraint(equalToConstant: 48)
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
        message.text = "Semoga Makmur membutuhkan kamera untuk mengambil foto kunjungan dan bukti dropship. Aktifkan izin kamera di Pengaturan iPhone > Semoga Makmur > Kamera."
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
        view.bringSubviewToFront(deniedView)
        // Tombol tutup harus tetap bisa ditekan di atas tampilan penolakan.
        for subview in view.subviews where subview is UIButton && subview != torchButton
            && subview != shutterButton && subview != switchButton {
            view.bringSubviewToFront(subview)
        }
    }

    private func cameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
            ?? AVCaptureDevice.default(for: .video)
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

            guard self.session.canAddOutput(self.photoOutput) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showDenied() }
                return
            }
            self.photoOutput.isHighResolutionCaptureEnabled = true
            self.session.addOutput(self.photoOutput)
            self.session.commitConfiguration()

            DispatchQueue.main.async {
                let preview = AVCaptureVideoPreviewLayer(session: self.session)
                // Preview memenuhi seluruh layar (termasuk di bawah
                // notch/home indicator), sama seperti scanner.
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
            self.session.startRunning()
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    // MARK: - Jepret

    @objc private func shutterTapped() {
        guard !finished, !capturing else { return }
        capturing = true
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
        let settings = AVCapturePhotoSettings()
        if photoOutput.supportedFlashModes.contains(.auto) {
            settings.flashMode = torchOn ? .on : .auto
        }
        settings.isHighResolutionPhotoEnabled = true
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        capturing = false
        shutterButton.isEnabled = true
        guard !finished, error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data),
              let dataURL = Self.jpegDataURL(from: image) else {
            // Jepretan gagal: tetap di kamera, pengguna bisa mencoba lagi.
            return
        }
        finished = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        stopSession()
        setTorch(on: false)
        let callback = onPhoto
        // Tanpa animasi, sama seperti scanner: webview/modal web tidak
        // terlihat di sekeliling kamera selama transisi.
        dismiss(animated: false) {
            callback?(dataURL)
        }
    }

    /// Benarkan orientasi, batasi sisi terpanjang 1920 px (tetap jernih,
    /// data URL tidak raksasa), lalu JPEG kualitas 0,85 sebagai data URL.
    private static func jpegDataURL(from image: UIImage) -> String? {
        let maxDimension: CGFloat = 1920
        let size = image.size
        let longest = max(size.width, size.height)
        let scale = longest > maxDimension ? maxDimension / longest : 1
        let target = CGSize(width: (size.width * scale).rounded(),
                            height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let jpeg = rendered.jpegData(compressionQuality: 0.85) else {
            return nil
        }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    // MARK: - Aksi tombol

    @objc private func closeTapped() {
        guard !finished else { return }
        finished = true
        stopSession()
        setTorch(on: false)
        let callback = onCancel
        dismiss(animated: false) {
            callback?()
        }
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
            } else if let old = self.currentInput, self.session.canAddInput(old) {
                // Gagal ganti: kembalikan kamera sebelumnya.
                self.session.addInput(old)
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
           torchButton.frame.contains(point) {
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

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
