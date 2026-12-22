import UIKit
import AVFoundation
import CoreLocation
import MapKit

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

    // Layar hasil foto native (v1.1.9): preview ber-watermark gaya
    // webapp + Ambil Ulang/Simpan/close native. Watermark HANYA
    // tampilan preview; foto yang diserahkan ke webapp tetap mentah
    // karena webapp menggambar watermark-nya sendiri (tidak dobel).
    private let previewContainer = UIView()
    private let previewImageView = UIImageView()
    private let watermarkTimeLabel = UILabel()
    private let watermarkDateLabel = UILabel()
    private let watermarkPlaceLabel = UILabel()
    private let watermarkCoordLabel = UILabel()
    private let mapImageView = UIImageView()
    private var capturedDataURL: String?
    private var capturedImage: UIImage?
    private let previewLocationManager = CLLocationManager()
    private var previewLocation: CLLocation?
    /// Nama pengguna untuk watermark preview (diisi bridge bila ada).
    var watermarkUserName: String = ""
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
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        stopSession()
        setTorch(on: false)
        if showsNativePreview {
            capturedDataURL = dataURL
            capturedImage = image
            showNativePreview(image: image)
        } else {
            finished = true
            let callback = onPhoto
            dismiss(animated: false) { callback?(dataURL) }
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


    // MARK: - Layar hasil foto native (v1.1.9)

    private func buildNativePreview() {
        previewContainer.backgroundColor = .black
        previewContainer.isHidden = true
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewContainer)

        previewImageView.contentMode = .scaleAspectFill
        previewImageView.clipsToBounds = true
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewImageView)

        // Gradasi bawah supaya watermark terbaca.
        let gradient = CAGradientLayer()
        gradient.colors = [UIColor.clear.cgColor,
                           UIColor.black.withAlphaComponent(0.55).cgColor]
        gradient.name = "watermarkGradient"
        previewContainer.layer.addSublayer(gradient)

        let closeButton = makeRoundButton(systemName: "xmark",
                                          accessibilityLabel: "Tutup hasil foto")
        closeButton.addTarget(self, action: #selector(previewCloseTapped),
                              for: .touchUpInside)
        previewContainer.addSubview(closeButton)

        for label in [watermarkTimeLabel, watermarkDateLabel,
                      watermarkPlaceLabel, watermarkCoordLabel] {
            label.textColor = .white
            label.shadowColor = UIColor.black.withAlphaComponent(0.6)
            label.shadowOffset = CGSize(width: 0, height: 1)
            label.translatesAutoresizingMaskIntoConstraints = false
            previewContainer.addSubview(label)
        }
        watermarkTimeLabel.font = .systemFont(ofSize: 44, weight: .heavy)
        watermarkDateLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        watermarkDateLabel.numberOfLines = 2
        watermarkPlaceLabel.font = .systemFont(ofSize: 15, weight: .bold)
        watermarkCoordLabel.font = .systemFont(ofSize: 12, weight: .medium)

        mapImageView.contentMode = .scaleAspectFill
        mapImageView.clipsToBounds = true
        mapImageView.layer.cornerRadius = 12
        mapImageView.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        mapImageView.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(mapImageView)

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
            retakeButton.widthAnchor.constraint(equalTo: saveButton.widthAnchor),

            watermarkTimeLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 20),
            watermarkTimeLabel.bottomAnchor.constraint(equalTo: retakeButton.topAnchor, constant: -64),
            watermarkDateLabel.leadingAnchor.constraint(equalTo: watermarkTimeLabel.trailingAnchor, constant: 12),
            watermarkDateLabel.centerYAnchor.constraint(equalTo: watermarkTimeLabel.centerYAnchor),
            watermarkPlaceLabel.leadingAnchor.constraint(equalTo: watermarkTimeLabel.leadingAnchor),
            watermarkPlaceLabel.topAnchor.constraint(equalTo: watermarkTimeLabel.bottomAnchor, constant: 2),
            watermarkCoordLabel.leadingAnchor.constraint(equalTo: watermarkTimeLabel.leadingAnchor),
            watermarkCoordLabel.topAnchor.constraint(equalTo: watermarkPlaceLabel.bottomAnchor, constant: 2),

            mapImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -20),
            mapImageView.bottomAnchor.constraint(equalTo: retakeButton.topAnchor, constant: -20),
            mapImageView.widthAnchor.constraint(equalToConstant: 96),
            mapImageView.heightAnchor.constraint(equalToConstant: 96)
        ])
    }

    private func showNativePreview(image: UIImage) {
        previewImageView.image = image
        let now = Date()
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "id_ID")
        timeFormatter.dateFormat = "HH:mm"
        watermarkTimeLabel.text = timeFormatter.string(from: now)
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "id_ID")
        dateFormatter.dateFormat = "dd MMM yyyy\nEEEE"
        watermarkDateLabel.text = dateFormatter.string(from: now)
        watermarkPlaceLabel.text = "Memuat lokasi..."
        watermarkCoordLabel.text = watermarkUserName
        mapImageView.image = nil
        // Foto tampil seketika (tanpa kedip): container langsung di
        // atas preview kamera, fade sangat singkat.
        previewContainer.alpha = 0
        previewContainer.isHidden = false
        view.bringSubviewToFront(previewContainer)
        if let gradient = previewContainer.layer.sublayers?
            .first(where: { $0.name == "watermarkGradient" }) {
            gradient.frame = CGRect(x: 0, y: view.bounds.height * 0.55,
                                    width: view.bounds.width,
                                    height: view.bounds.height * 0.45)
        }
        UIView.animate(withDuration: 0.18) { self.previewContainer.alpha = 1 }
        loadWatermarkLocation()
    }

    private func loadWatermarkLocation() {
        previewLocationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if previewLocationManager.authorizationStatus == .notDetermined {
            previewLocationManager.requestWhenInUseAuthorization()
        }
        if let location = previewLocationManager.location {
            applyWatermarkLocation(location)
        }
        // Ambil posisi terbaru sekali; kegagalan tidak memblokir preview.
        previewLocationManager.requestLocation()
        // Delegate dipasang lewat ekstensi di bawah file ini.
        previewLocationManager.delegate = self
    }

    fileprivate func applyWatermarkLocation(_ location: CLLocation) {
        previewLocation = location
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        let latText = String(format: "%.5f\u{00B0}%@", abs(lat), lat < 0 ? "S" : "N")
        let lonText = String(format: "%.5f\u{00B0}%@", abs(lon), lon < 0 ? "W" : "E")
        watermarkCoordLabel.text = watermarkUserName.isEmpty
            ? "\(latText), \(lonText)"
            : "\(latText), \(lonText) \u{2022} \(watermarkUserName)"
        CLGeocoder().reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            DispatchQueue.main.async {
                guard let self = self, let place = placemarks?.first else {
                    self?.watermarkPlaceLabel.text = ""
                    return
                }
                let parts = [place.subLocality, place.locality]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                self.watermarkPlaceLabel.text = parts.joined(separator: ", ")
            }
        }
        // Thumbnail peta native; async dan tidak memblokir tombol.
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: location.coordinate,
            latitudinalMeters: 600, longitudinalMeters: 600)
        options.size = CGSize(width: 192, height: 192)
        options.scale = 2
        MKMapSnapshotter(options: options).start { [weak self] snapshot, _ in
            DispatchQueue.main.async {
                // Gagal/lambat: placeholder abu tetap rapi, bukan blank.
                if let image = snapshot?.image {
                    self?.mapImageView.image = image
                }
            }
        }
    }

    @objc private func previewRetakeTapped() {
        guard !finished else { return }
        capturedDataURL = nil
        capturedImage = nil
        UIView.animate(withDuration: 0.15, animations: {
            self.previewContainer.alpha = 0
        }, completion: { _ in
            self.previewContainer.isHidden = true
            self.previewContainer.alpha = 1
        })
        // Kembali ke kamera native langsung, tanpa lewat webapp.
        sessionQueue.async { [weak self] in
            guard let self = self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    @objc private func previewSaveTapped() {
        guard !finished, let dataURL = capturedDataURL else { return }
        finished = true
        let callback = onPhoto
        // Crossfade keluar ke preview webapp; foto MENTAH yang
        // diserahkan (watermark digambar webapp, tidak dobel).
        UIView.animate(withDuration: 0.18, animations: {
            self.view.alpha = 0
        }, completion: { _ in
            self.dismiss(animated: false) { callback?(dataURL) }
        })
    }

    @objc private func previewCloseTapped() {
        guard !finished else { return }
        finished = true
        stopSession()
        setTorch(on: false)
        let callback = onCancel
        UIView.animate(withDuration: 0.15, animations: {
            self.view.alpha = 0
        }, completion: { _ in
            self.dismiss(animated: false) { callback?() }
        })
    }

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}


extension NativePhotoCameraViewController: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager,
                         didUpdateLocations locations: [CLLocation]) {
        if let location = locations.last {
            applyWatermarkLocation(location)
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didFailWithError error: Error) {
        // Lokasi gagal: watermark jam/tanggal tetap tampil.
        if previewLocation == nil {
            watermarkPlaceLabel.text = ""
        }
    }
}
