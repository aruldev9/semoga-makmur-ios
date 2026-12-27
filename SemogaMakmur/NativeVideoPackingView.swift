import UIKit
import AVFoundation
import AudioToolbox

/// Kamera CCTV Video Packing native full-screen (v1.1.111).
/// Menggantikan kamera web di /scanout ketika tombol Video Packing ditekan:
/// - Preview kamera AVFoundation mulus tanpa delay WebKit + tap-to-focus + flash + switch kamera.
/// - Scanner barcode/QR hardware (AVCaptureMetadataOutput) otomatis mendeteksi resi/order.
/// - Input manual resi/order saat mode standby.
/// - Merekam video H.264 (.mp4) lewat AVCaptureMovieFileOutput dan langsung mengunggah ke
///   endpoint webapp `packing_video/ajax_upload` via URLSession multipart (memakai cookie
///   WKHTTPCookieStore + CSRF dari webapp), lalu melaporkan progres/hasil ke webapp.
final class NativeVideoPackingViewController: UIViewController,
    AVCaptureMetadataOutputObjectsDelegate,
    AVCaptureFileOutputRecordingDelegate,
    UITextFieldDelegate,
    URLSessionTaskDelegate {

    struct Config {
        let packerName: String
        let lookupURL: String
        let uploadURL: String
        let csrfName: String
        let csrfHash: String
        let cookies: [HTTPCookie]
    }

    struct OrderInfo {
        let orderId: String
        let orderType: String
        let orderCode: String
        let noResi: String
        let customerName: String
        let carrier: String
    }

    var config: Config!
    var onClose: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    var onUploadEvent: (([String: Any]) -> Void)?

    // MARK: - Capture
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "id.semogamakmur.videopacking.session")
    private let metadataOutput = AVCaptureMetadataOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var videoDeviceInput: AVCaptureDeviceInput?
    private var audioDeviceInput: AVCaptureDeviceInput?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var currentPosition: AVCaptureDevice.Position = .back
    private var torchEnabled = false

    // MARK: - State
    private var isLookingUp = false
    private var isRecording = false
    private var shouldUploadAfterStop = false
    private var shouldRetakeAfterStop = false
    private var lastScannedCode = ""
    private var lastScanResetWorkItem: DispatchWorkItem?
    private var currentOrder: OrderInfo?
    private var recordingStartTime: Date?
    private var clockTimer: Timer?
    private var uploadQueueCount = 0
    private var currentUploadTask: URLSessionUploadTask?
    private lazy var uploadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }()

    // MARK: - UI
    private let topBar = UIView()
    private let titleLabel = UILabel()
    private let flashButton = UIButton(type: .system)
    private let switchButton = UIButton(type: .system)
    private let historyButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private let previewContainer = UIView()
    private let trackingBox = UIView()
    private let scanFrameView = UIView()
    private let laserLine = UIView()
    private var laserTopConstraint: NSLayoutConstraint?

    private let hudCard = UIView()
    private let hudDot = UIView()
    private let hudStateLabel = UILabel()
    private let hudClockLabel = UILabel()
    private let hudOrderLabel = UILabel()
    private let hudPackerLabel = UILabel()

    private let feedbackBanner = UIView()
    private let feedbackLabel = UILabel()

    private let uploadPill = UIView()
    private let uploadLabel = UILabel()
    private let uploadProgress = UIProgressView(progressViewStyle: .default)

    private let waitingStack = UIStackView()
    private let hintPill = UILabel()
    private let manualContainer = UIView()
    private let manualField = UITextField()
    private let manualButton = UIButton(type: .system)

    private let recordingStack = UIStackView()
    private let activeOrderCard = UIView()
    private let activeOrderLabel = UILabel()
    private let activeResiLabel = UILabel()
    private let recordTimerLabel = UILabel()
    private let finishButton = UIButton(type: .system)
    private let retakeButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    private var bottomConstraint: NSLayoutConstraint?

    private lazy var wibFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.timeZone = TimeZone(identifier: "Asia/Jakarta") ?? .current
        return f
    }()

    // MARK: - Lifecycle
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        setupCapturePermissions()
        startClockTimer()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleKeyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = previewContainer.bounds
        if let conn = previewLayer?.connection, conn.isVideoOrientationSupported {
            conn.videoOrientation = .portrait
        }
        startLaserAnimationIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sessionQueue.async { [weak self] in
            guard let self = self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if movieOutput.isRecording {
            shouldUploadAfterStop = false
            shouldRetakeAfterStop = false
            movieOutput.stopRecording()
        }
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
        clockTimer?.invalidate()
        clockTimer = nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        clockTimer?.invalidate()
    }

    // MARK: - UI Setup
    private func setupUI() {
        // Preview full screen
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.backgroundColor = .black
        view.addSubview(previewContainer)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handlePreviewTap(_:)))
        previewContainer.addGestureRecognizer(tap)

        // Tracking box for detected barcode
        trackingBox.layer.borderColor = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1.0).cgColor
        trackingBox.layer.borderWidth = 3
        trackingBox.layer.cornerRadius = 8
        trackingBox.backgroundColor = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 0.14)
        trackingBox.isHidden = true
        view.addSubview(trackingBox)

        // Scan frame
        scanFrameView.translatesAutoresizingMaskIntoConstraints = false
        scanFrameView.layer.borderColor = UIColor.white.withAlphaComponent(0.65).cgColor
        scanFrameView.layer.borderWidth = 2
        scanFrameView.layer.cornerRadius = 18
        scanFrameView.isUserInteractionEnabled = false
        view.addSubview(scanFrameView)

        laserLine.translatesAutoresizingMaskIntoConstraints = false
        laserLine.backgroundColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95)
        laserLine.layer.shadowColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1).cgColor
        laserLine.layer.shadowRadius = 6
        laserLine.layer.shadowOpacity = 0.9
        laserLine.layer.shadowOffset = .zero
        scanFrameView.addSubview(laserLine)

        // Top Bar
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = UIColor(white: 0.04, alpha: 0.88)
        view.addSubview(topBar)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "Video Packing"
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = .white
        topBar.addSubview(titleLabel)

        configureIconButton(flashButton, symbol: "bolt.slash.fill", action: #selector(toggleTorch))
        configureIconButton(switchButton, symbol: "arrow.triangle.2.circlepath.camera", action: #selector(switchCamera))
        configureIconButton(historyButton, symbol: "clock.arrow.circlepath", action: #selector(openHistoryTapped))
        configureIconButton(closeButton, symbol: "xmark", tint: UIColor(red: 0.97, green: 0.44, blue: 0.44, alpha: 1), action: #selector(closeTapped))

        let topActions = UIStackView(arrangedSubviews: [flashButton, switchButton, historyButton, closeButton])
        topActions.translatesAutoresizingMaskIntoConstraints = false
        topActions.axis = .horizontal
        topActions.spacing = 6
        topBar.addSubview(topActions)

        // OSD HUD Top Left
        hudCard.translatesAutoresizingMaskIntoConstraints = false
        hudCard.backgroundColor = UIColor(red: 0.04, green: 0.09, blue: 0.18, alpha: 0.76)
        hudCard.layer.cornerRadius = 10
        hudCard.layer.borderWidth = 1
        hudCard.layer.borderColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.45).cgColor
        view.addSubview(hudCard)

        hudDot.translatesAutoresizingMaskIntoConstraints = false
        hudDot.layer.cornerRadius = 4
        hudDot.backgroundColor = UIColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1)

        hudStateLabel.translatesAutoresizingMaskIntoConstraints = false
        hudStateLabel.text = "STANDBY"
        hudStateLabel.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        hudStateLabel.textColor = UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1)

        hudClockLabel.translatesAutoresizingMaskIntoConstraints = false
        hudClockLabel.text = "--:--:-- WIB"
        hudClockLabel.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        hudClockLabel.textColor = .white

        let hudTopRow = UIStackView(arrangedSubviews: [hudDot, hudStateLabel, hudClockLabel])
        hudTopRow.translatesAutoresizingMaskIntoConstraints = false
        hudTopRow.axis = .horizontal
        hudTopRow.alignment = .center
        hudTopRow.spacing = 6

        hudOrderLabel.translatesAutoresizingMaskIntoConstraints = false
        hudOrderLabel.text = "ORD: - | RESI: -"
        hudOrderLabel.font = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        hudOrderLabel.textColor = .white

        hudPackerLabel.translatesAutoresizingMaskIntoConstraints = false
        hudPackerLabel.text = "PACKER: \(config?.packerName ?? "Admin")"
        hudPackerLabel.font = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        hudPackerLabel.textColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)

        let hudStack = UIStackView(arrangedSubviews: [hudTopRow, hudOrderLabel, hudPackerLabel])
        hudStack.translatesAutoresizingMaskIntoConstraints = false
        hudStack.axis = .vertical
        hudStack.spacing = 3
        hudCard.addSubview(hudStack)

        // Upload Progress Pill
        uploadPill.translatesAutoresizingMaskIntoConstraints = false
        uploadPill.backgroundColor = UIColor(red: 0.06, green: 0.11, blue: 0.22, alpha: 0.92)
        uploadPill.layer.cornerRadius = 10
        uploadPill.layer.borderWidth = 1
        uploadPill.layer.borderColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.45).cgColor
        uploadPill.isHidden = true
        view.addSubview(uploadPill)

        uploadLabel.translatesAutoresizingMaskIntoConstraints = false
        uploadLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
        uploadLabel.textColor = .white
        uploadLabel.text = "Mengunggah video..."

        uploadProgress.translatesAutoresizingMaskIntoConstraints = false
        uploadProgress.progressTintColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)
        uploadProgress.trackTintColor = UIColor.white.withAlphaComponent(0.2)

        let uploadStack = UIStackView(arrangedSubviews: [uploadLabel, uploadProgress])
        uploadStack.translatesAutoresizingMaskIntoConstraints = false
        uploadStack.axis = .vertical
        uploadStack.spacing = 5
        uploadPill.addSubview(uploadStack)

        // Feedback Banner
        feedbackBanner.translatesAutoresizingMaskIntoConstraints = false
        feedbackBanner.backgroundColor = UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.88)
        feedbackBanner.layer.cornerRadius = 10
        feedbackBanner.alpha = 0
        view.addSubview(feedbackBanner)

        feedbackLabel.translatesAutoresizingMaskIntoConstraints = false
        feedbackLabel.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
        feedbackLabel.textColor = .white
        feedbackLabel.textAlignment = .center
        feedbackLabel.numberOfLines = 2
        feedbackBanner.addSubview(feedbackLabel)

        // Waiting Controls (Standby)
        waitingStack.translatesAutoresizingMaskIntoConstraints = false
        waitingStack.axis = .vertical
        waitingStack.alignment = .center
        waitingStack.spacing = 10
        view.addSubview(waitingStack)

        hintPill.text = "  Scanner otomatis merekam saat resi terdeteksi  "
        hintPill.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        hintPill.textColor = .white
        hintPill.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        hintPill.layer.cornerRadius = 14
        hintPill.clipsToBounds = true
        hintPill.heightAnchor.constraint(equalToConstant: 28).isActive = true

        manualContainer.translatesAutoresizingMaskIntoConstraints = false
        manualContainer.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        manualContainer.layer.cornerRadius = 14
        manualContainer.layer.borderWidth = 1
        manualContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor

        manualField.translatesAutoresizingMaskIntoConstraints = false
        manualField.attributedPlaceholder = NSAttributedString(
            string: "Ketik no. resi atau nomor order...",
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.6)]
        )
        manualField.textColor = .white
        manualField.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        manualField.returnKeyType = .search
        manualField.autocorrectionType = .no
        manualField.autocapitalizationType = .allCharacters
        manualField.delegate = self

        manualButton.translatesAutoresizingMaskIntoConstraints = false
        manualButton.setTitle("OK", for: .normal)
        manualButton.setTitleColor(.white, for: .normal)
        manualButton.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .bold)
        manualButton.backgroundColor = UIColor(red: 0.10, green: 0.47, blue: 0.95, alpha: 1)
        manualButton.layer.cornerRadius = 10
        manualButton.addTarget(self, action: #selector(submitManualTapped), for: .touchUpInside)

        manualContainer.addSubview(manualField)
        manualContainer.addSubview(manualButton)
        waitingStack.addArrangedSubview(hintPill)
        waitingStack.addArrangedSubview(manualContainer)

        // Recording Controls
        recordingStack.translatesAutoresizingMaskIntoConstraints = false
        recordingStack.axis = .vertical
        recordingStack.spacing = 10
        recordingStack.isHidden = true
        view.addSubview(recordingStack)

        activeOrderCard.translatesAutoresizingMaskIntoConstraints = false
        activeOrderCard.backgroundColor = UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.88)
        activeOrderCard.layer.cornerRadius = 12
        activeOrderCard.layer.borderWidth = 1
        activeOrderCard.layer.borderColor = UIColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 0.55).cgColor

        activeOrderLabel.font = UIFont.systemFont(ofSize: 14, weight: .bold)
        activeOrderLabel.textColor = .white
        activeResiLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .medium)
        activeResiLabel.textColor = UIColor.white.withAlphaComponent(0.78)
        recordTimerLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 18, weight: .bold)
        recordTimerLabel.textColor = UIColor(red: 0.99, green: 0.45, blue: 0.45, alpha: 1)
        recordTimerLabel.text = "00:00"

        let activeInfoStack = UIStackView(arrangedSubviews: [activeOrderLabel, activeResiLabel])
        activeInfoStack.axis = .vertical
        activeInfoStack.spacing = 2
        let activeRow = UIStackView(arrangedSubviews: [activeInfoStack, recordTimerLabel])
        activeRow.translatesAutoresizingMaskIntoConstraints = false
        activeRow.axis = .horizontal
        activeRow.alignment = .center
        activeOrderCard.addSubview(activeRow)

        finishButton.setTitle("  Selesai & Upload", for: .normal)
        finishButton.setImage(UIImage(systemName: "checkmark.circle.fill"), for: .normal)
        finishButton.tintColor = .white
        finishButton.setTitleColor(.white, for: .normal)
        finishButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .bold)
        finishButton.backgroundColor = UIColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1)
        finishButton.layer.cornerRadius = 12
        finishButton.heightAnchor.constraint(equalToConstant: 46).isActive = true
        finishButton.addTarget(self, action: #selector(finishTapped), for: .touchUpInside)

        retakeButton.setTitle("Ulangi", for: .normal)
        retakeButton.setTitleColor(.white, for: .normal)
        retakeButton.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        retakeButton.backgroundColor = UIColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 0.9)
        retakeButton.layer.cornerRadius = 10
        retakeButton.heightAnchor.constraint(equalToConstant: 40).isActive = true
        retakeButton.addTarget(self, action: #selector(retakeTapped), for: .touchUpInside)

        cancelButton.setTitle("Batal", for: .normal)
        cancelButton.setTitleColor(.white, for: .normal)
        cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        cancelButton.backgroundColor = UIColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 0.9)
        cancelButton.layer.cornerRadius = 10
        cancelButton.heightAnchor.constraint(equalToConstant: 40).isActive = true
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        let secondaryRow = UIStackView(arrangedSubviews: [retakeButton, cancelButton])
        secondaryRow.axis = .horizontal
        secondaryRow.distribution = .fillEqually
        secondaryRow.spacing = 10

        recordingStack.addArrangedSubview(activeOrderCard)
        recordingStack.addArrangedSubview(finishButton)
        recordingStack.addArrangedSubview(secondaryRow)

        let laserTop = laserLine.topAnchor.constraint(equalTo: scanFrameView.topAnchor, constant: 18)
        laserTopConstraint = laserTop
        let bottomC = waitingStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        bottomConstraint = bottomC

        NSLayoutConstraint.activate([
            previewContainer.topAnchor.constraint(equalTo: view.topAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            titleLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            titleLabel.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -13),
            topActions.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            topActions.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            hudCard.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            hudCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            hudStack.topAnchor.constraint(equalTo: hudCard.topAnchor, constant: 8),
            hudStack.bottomAnchor.constraint(equalTo: hudCard.bottomAnchor, constant: -8),
            hudStack.leadingAnchor.constraint(equalTo: hudCard.leadingAnchor, constant: 10),
            hudStack.trailingAnchor.constraint(equalTo: hudCard.trailingAnchor, constant: -10),
            hudDot.widthAnchor.constraint(equalToConstant: 8),
            hudDot.heightAnchor.constraint(equalToConstant: 8),

            uploadPill.topAnchor.constraint(equalTo: hudCard.bottomAnchor, constant: 8),
            uploadPill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            uploadPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            uploadStack.topAnchor.constraint(equalTo: uploadPill.topAnchor, constant: 8),
            uploadStack.bottomAnchor.constraint(equalTo: uploadPill.bottomAnchor, constant: -8),
            uploadStack.leadingAnchor.constraint(equalTo: uploadPill.leadingAnchor, constant: 12),
            uploadStack.trailingAnchor.constraint(equalTo: uploadPill.trailingAnchor, constant: -12),

            scanFrameView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            scanFrameView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -10),
            scanFrameView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.78),
            scanFrameView.heightAnchor.constraint(equalTo: scanFrameView.widthAnchor, multiplier: 0.92),

            laserTop,
            laserLine.leadingAnchor.constraint(equalTo: scanFrameView.leadingAnchor, constant: 12),
            laserLine.trailingAnchor.constraint(equalTo: scanFrameView.trailingAnchor, constant: -12),
            laserLine.heightAnchor.constraint(equalToConstant: 2),

            feedbackBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            feedbackBanner.bottomAnchor.constraint(equalTo: waitingStack.topAnchor, constant: -14),
            feedbackBanner.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.88),
            feedbackLabel.topAnchor.constraint(equalTo: feedbackBanner.topAnchor, constant: 9),
            feedbackLabel.bottomAnchor.constraint(equalTo: feedbackBanner.bottomAnchor, constant: -9),
            feedbackLabel.leadingAnchor.constraint(equalTo: feedbackBanner.leadingAnchor, constant: 14),
            feedbackLabel.trailingAnchor.constraint(equalTo: feedbackBanner.trailingAnchor, constant: -14),

            waitingStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            waitingStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bottomC,

            manualContainer.widthAnchor.constraint(equalTo: waitingStack.widthAnchor),
            manualContainer.heightAnchor.constraint(equalToConstant: 50),
            manualField.leadingAnchor.constraint(equalTo: manualContainer.leadingAnchor, constant: 14),
            manualField.centerYAnchor.constraint(equalTo: manualContainer.centerYAnchor),
            manualField.trailingAnchor.constraint(equalTo: manualButton.leadingAnchor, constant: -8),
            manualButton.trailingAnchor.constraint(equalTo: manualContainer.trailingAnchor, constant: -7),
            manualButton.centerYAnchor.constraint(equalTo: manualContainer.centerYAnchor),
            manualButton.widthAnchor.constraint(equalToConstant: 54),
            manualButton.heightAnchor.constraint(equalToConstant: 36),

            recordingStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            recordingStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            recordingStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            activeRow.topAnchor.constraint(equalTo: activeOrderCard.topAnchor, constant: 10),
            activeRow.bottomAnchor.constraint(equalTo: activeOrderCard.bottomAnchor, constant: -10),
            activeRow.leadingAnchor.constraint(equalTo: activeOrderCard.leadingAnchor, constant: 14),
            activeRow.trailingAnchor.constraint(equalTo: activeOrderCard.trailingAnchor, constant: -14),
        ])
    }

    private func configureIconButton(_ btn: UIButton, symbol: String, tint: UIColor = .white, action: Selector) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(UIImage(systemName: symbol), for: .normal)
        btn.tintColor = tint
        btn.widthAnchor.constraint(equalToConstant: 38).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 38).isActive = true
        btn.addTarget(self, action: action, for: .touchUpInside)
    }

    private var laserAnimating = false
    private func startLaserAnimationIfNeeded() {
        guard !laserAnimating, scanFrameView.bounds.height > 40 else { return }
        laserAnimating = true
        let travel = scanFrameView.bounds.height - 38
        laserTopConstraint?.constant = 18
        view.layoutIfNeeded()
        UIView.animate(withDuration: 1.8, delay: 0, options: [.repeat, .autoreverse, .curveEaseInOut]) {
            self.laserTopConstraint?.constant = travel
            self.view.layoutIfNeeded()
        }
    }

    // MARK: - Permissions & Capture Setup
    private func setupCapturePermissions() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.configureSession()
                } else {
                    DispatchQueue.main.async {
                        self?.showFeedback("Izin kamera ditolak. Aktifkan di Pengaturan iPhone.")
                    }
                }
            }
        default:
            showFeedback("Izin kamera ditolak. Aktifkan di Pengaturan iPhone.")
        }
    }

    private func configureSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.session.beginConfiguration()
            if self.session.canSetSessionPreset(.hd1280x720) {
                self.session.sessionPreset = .hd1280x720
            }

            if let device = self.cameraDevice(for: self.currentPosition),
               let input = try? AVCaptureDeviceInput(device: device),
               self.session.canAddInput(input) {
                self.session.addInput(input)
                self.videoDeviceInput = input
            }

            if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
               let mic = AVCaptureDevice.default(for: .audio),
               let micInput = try? AVCaptureDeviceInput(device: mic),
               self.session.canAddInput(micInput) {
                self.session.addInput(micInput)
                self.audioDeviceInput = micInput
            }

            if self.session.canAddOutput(self.metadataOutput) {
                self.session.addOutput(self.metadataOutput)
                self.metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
                let wanted: [AVMetadataObject.ObjectType] = [
                    .code128, .code39, .ean13, .ean8, .qr, .dataMatrix, .upce, .pdf417
                ]
                self.metadataOutput.metadataObjectTypes = wanted.filter {
                    self.metadataOutput.availableMetadataObjectTypes.contains($0)
                }
            }

            if self.session.canAddOutput(self.movieOutput) {
                self.session.addOutput(self.movieOutput)
                if let conn = self.movieOutput.connection(with: .video), conn.isVideoOrientationSupported {
                    conn.videoOrientation = .portrait
                }
            }

            self.session.commitConfiguration()

            DispatchQueue.main.async {
                let layer = AVCaptureVideoPreviewLayer(session: self.session)
                layer.videoGravity = .resizeAspectFill
                layer.frame = self.previewContainer.bounds
                self.previewContainer.layer.insertSublayer(layer, at: 0)
                self.previewLayer = layer
            }

            self.session.startRunning()
        }
    }

    private func cameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    // MARK: - Actions
    @objc private func closeTapped() {
        if isRecording {
            let alert = UIAlertController(
                title: "Rekaman Berjalan",
                message: "Hentikan dan batalkan rekaman yang sedang berjalan?",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Lanjut Rekam", style: .cancel))
            alert.addAction(UIAlertAction(title: "Tutup", style: .destructive) { [weak self] _ in
                self?.shouldUploadAfterStop = false
                self?.shouldRetakeAfterStop = false
                self?.movieOutput.stopRecording()
                self?.dismiss(animated: true) { self?.onClose?() }
            })
            present(alert, animated: true)
            return
        }
        dismiss(animated: true) { [weak self] in self?.onClose?() }
    }

    @objc private func openHistoryTapped() {
        dismiss(animated: true) { [weak self] in self?.onOpenHistory?() }
    }

    @objc private func toggleTorch() {
        guard let device = videoDeviceInput?.device, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            torchEnabled.toggle()
            device.torchMode = torchEnabled ? .on : .off
            device.unlockForConfiguration()
            flashButton.setImage(UIImage(systemName: torchEnabled ? "bolt.fill" : "bolt.slash.fill"), for: .normal)
            flashButton.tintColor = torchEnabled ? UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1) : .white
        } catch {}
    }

    @objc private func switchCamera() {
        guard !isRecording else { return }
        let nextPos: AVCaptureDevice.Position = (currentPosition == .back) ? .front : .back
        sessionQueue.async { [weak self] in
            guard let self = self,
                  let newDevice = self.cameraDevice(for: nextPos),
                  let newInput = try? AVCaptureDeviceInput(device: newDevice) else { return }
            self.session.beginConfiguration()
            if let old = self.videoDeviceInput { self.session.removeInput(old) }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.videoDeviceInput = newInput
                self.currentPosition = nextPos
            } else if let old = self.videoDeviceInput, self.session.canAddInput(old) {
                self.session.addInput(old)
            }
            self.session.commitConfiguration()
        }
    }

    @objc private func handlePreviewTap(_ gesture: UITapGestureRecognizer) {
        view.endEditing(true)
        guard let layer = previewLayer, let device = videoDeviceInput?.device else { return }
        let point = layer.captureDevicePointConverted(fromLayerPoint: gesture.location(in: previewContainer))
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                device.exposureMode = .autoExpose
            }
            device.unlockForConfiguration()
        } catch {}
    }

    @objc private func submitManualTapped() {
        let code = (manualField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        view.endEditing(true)
        manualField.text = ""
        lookupOrder(code: code)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitManualTapped()
        return true
    }

    @objc private func finishTapped() {
        guard movieOutput.isRecording else { return }
        shouldUploadAfterStop = true
        shouldRetakeAfterStop = false
        finishButton.isEnabled = false
        movieOutput.stopRecording()
    }

    @objc private func retakeTapped() {
        guard movieOutput.isRecording else { return }
        shouldUploadAfterStop = false
        shouldRetakeAfterStop = true
        movieOutput.stopRecording()
    }

    @objc private func cancelTapped() {
        guard movieOutput.isRecording else {
            resetToWaiting()
            return
        }
        shouldUploadAfterStop = false
        shouldRetakeAfterStop = false
        movieOutput.stopRecording()
        resetToWaiting()
    }

    @objc private func handleKeyboardWillChange(_ note: Notification) {
        guard let userInfo = note.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let converted = view.convert(endFrame, from: nil)
        let overlap = max(0, view.bounds.maxY - converted.minY)
        bottomConstraint?.constant = overlap > 0 ? -(overlap + 8) : -16
        UIView.animate(withDuration: 0.22) {
            self.view.layoutIfNeeded()
        }
    }

    // MARK: - Barcode Delegate
    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !isRecording, !isLookingUp,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let raw = obj.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 3 else {
            trackingBox.isHidden = true
            return
        }

        if let transformed = previewLayer?.transformedMetadataObject(for: obj) {
            trackingBox.frame = transformed.bounds.insetBy(dx: -4, dy: -4)
            trackingBox.isHidden = false
        }

        guard raw != lastScannedCode else { return }
        lookupOrder(code: raw)
    }

    // MARK: - Order Lookup & Recording
    private func lookupOrder(code: String) {
        guard !isLookingUp, !isRecording, let url = URL(string: config.lookupURL) else { return }
        isLookingUp = true
        lastScannedCode = code
        AudioServicesPlaySystemSound(1057)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        hudOrderLabel.text = "ORD: \(code) | RESI: Mencari..."
        showFeedback("Memeriksa Order: \(code)...")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if !config.cookies.isEmpty {
            let hdr = HTTPCookie.requestHeaderFields(with: config.cookies)
            hdr.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        }
        let bodyParams = [
            "keyword": code,
            config.csrfName: config.csrfHash
        ]
        req.httpBody = bodyParams
            .map { "\($0.key)=\(Self.urlEncode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)

        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isLookingUp = false
                if let err = err {
                    self.showFeedback("Koneksi error: \(err.localizedDescription)", autoHide: 2.2)
                    self.scheduleScanReset(after: 1.8)
                    return
                }
                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.showFeedback("Respon server tidak valid", autoHide: 2.2)
                    self.scheduleScanReset(after: 1.8)
                    return
                }
                if (json["success"] as? Bool) == true {
                    let order = OrderInfo(
                        orderId: String(describing: json["order_id"] ?? ""),
                        orderType: String(describing: json["order_type"] ?? ""),
                        orderCode: String(describing: json["order_code"] ?? code),
                        noResi: String(describing: json["no_resi"] ?? ""),
                        customerName: String(describing: json["customer_name"] ?? ""),
                        carrier: String(describing: json["carrier"] ?? "")
                    )
                    self.beginRecording(for: order)
                } else {
                    let msg = (json["message"] as? String) ?? "Order tidak ditemukan"
                    self.showFeedback(msg, autoHide: 2.4)
                    self.hudOrderLabel.text = "ORD: - | RESI: -"
                    self.scheduleScanReset(after: 1.6)
                }
            }
        }.resume()
    }

    private func beginRecording(for order: OrderInfo) {
        currentOrder = order
        isRecording = true
        shouldUploadAfterStop = false
        shouldRetakeAfterStop = false
        trackingBox.isHidden = true
        scanFrameView.isHidden = true
        waitingStack.isHidden = true
        recordingStack.isHidden = false
        finishButton.isEnabled = true

        hudDot.backgroundColor = UIColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 1)
        hudStateLabel.text = "REC"
        hudStateLabel.textColor = UIColor(red: 0.99, green: 0.45, blue: 0.45, alpha: 1)
        hudOrderLabel.text = "ORD: \(order.orderCode) | RESI: \(order.noResi.isEmpty ? "-" : order.noResi)"
        activeOrderLabel.text = "#\(order.orderCode)"
        activeResiLabel.text = order.noResi.isEmpty ? order.customerName : order.noResi
        recordTimerLabel.text = "00:00"
        recordingStartTime = Date()

        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("vp_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: tmp)
        movieOutput.startRecording(to: tmp, recordingDelegate: self)
        showFeedback("Merekam #\(order.orderCode)", autoHide: 1.6)
    }

    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        let duration = max(1, Int(Date().timeIntervalSince(recordingStartTime ?? Date())))
        let order = currentOrder
        let doUpload = shouldUploadAfterStop && error == nil && order != nil
        let doRetake = shouldRetakeAfterStop && order != nil

        isRecording = false
        shouldUploadAfterStop = false
        shouldRetakeAfterStop = false

        if doRetake, let order = order {
            try? FileManager.default.removeItem(at: outputFileURL)
            beginRecording(for: order)
            return
        }

        if doUpload, let order = order {
            resetToWaiting()
            uploadVideo(fileURL: outputFileURL, order: order, duration: duration)
        } else {
            try? FileManager.default.removeItem(at: outputFileURL)
            if let error = error {
                showFeedback("Rekam gagal: \(error.localizedDescription)", autoHide: 2.5)
            }
            resetToWaiting()
        }
    }

    private func resetToWaiting() {
        currentOrder = nil
        recordingStartTime = nil
        scanFrameView.isHidden = false
        recordingStack.isHidden = true
        waitingStack.isHidden = false
        trackingBox.isHidden = true
        hudDot.backgroundColor = UIColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1)
        hudStateLabel.text = "STANDBY"
        hudStateLabel.textColor = UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1)
        hudOrderLabel.text = "ORD: - | RESI: -"
        scheduleScanReset(after: 1.2)
    }

    private func scheduleScanReset(after seconds: TimeInterval) {
        lastScanResetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.lastScannedCode = ""
        }
        lastScanResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: - Upload via URLSession Multipart
    private func uploadVideo(fileURL: URL, order: OrderInfo, duration: Int) {
        guard let url = URL(string: config.uploadURL),
              let videoData = try? Data(contentsOf: fileURL) else {
            showFeedback("Gagal membaca file video.", autoHide: 2.5)
            return
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        let appendField: (String, String) -> Void = { key, value in
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("order_id", order.orderId)
        appendField("order_type", order.orderType)
        appendField("order_code", order.orderCode)
        appendField("no_resi", order.noResi)
        appendField("video_duration", "\(duration)")
        appendField("video_width", "720")
        appendField("video_height", "1280")
        appendField("mime_type", "video/mp4")
        appendField(config.csrfName, config.csrfHash)

        let fileName = "cctv_\(order.orderCode.isEmpty ? order.noResi : order.orderCode).mp4"
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"video\"; filename=\"\(fileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: video/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(videoData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if !config.cookies.isEmpty {
            let hdr = HTTPCookie.requestHeaderFields(with: config.cookies)
            hdr.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        }

        uploadQueueCount += 1
        uploadPill.isHidden = false
        uploadProgress.progress = 0
        uploadLabel.text = "Mengunggah #\(order.orderCode) (0%)..."

        let task = uploadSession.uploadTask(with: req, from: body) { [weak self] data, _, err in
            try? FileManager.default.removeItem(at: fileURL)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.uploadQueueCount = max(0, self.uploadQueueCount - 1)
                if let err = err {
                    self.uploadLabel.text = "Gagal upload #\(order.orderCode)"
                    self.onUploadEvent?(["status": "failed", "orderCode": order.orderCode, "message": err.localizedDescription])
                    self.showFeedback("Gagal upload: \(err.localizedDescription)", autoHide: 3.0)
                } else if let data = data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          (json["success"] as? Bool) == true {
                    self.uploadProgress.progress = 1.0
                    self.uploadLabel.text = "✓ #\(order.orderCode) terkirim ke Telegram!"
                    self.onUploadEvent?(["status": "success", "orderCode": order.orderCode, "noResi": order.noResi])
                    self.showFeedback("✓ Video #\(order.orderCode) terkirim!", autoHide: 2.2)
                } else {
                    let msg = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["message"] as? String) ?? "Upload gagal"
                    self.uploadLabel.text = "Gagal #\(order.orderCode): \(msg)"
                    self.onUploadEvent?(["status": "failed", "orderCode": order.orderCode, "message": msg])
                    self.showFeedback(msg, autoHide: 3.0)
                }
                if self.uploadQueueCount == 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                        if self.uploadQueueCount == 0 {
                            self.uploadPill.isHidden = true
                        }
                    }
                }
            }
        }
        currentUploadTask = task
        task.resume()
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let pct = Float(totalBytesSent) / Float(totalBytesExpectedToSend)
        uploadProgress.progress = pct
        let orderCode = currentOrder?.orderCode ?? ""
        uploadLabel.text = "Mengunggah \(orderCode.isEmpty ? "video" : "#" + orderCode) (\(Int(pct * 100))%)..."
    }

    // MARK: - Helpers
    private func startClockTimer() {
        updateClock()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateClock()
        }
    }

    private func updateClock() {
        hudClockLabel.text = "\(wibFormatter.string(from: Date())) WIB"
        if isRecording, let start = recordingStartTime {
            let secs = max(0, Int(Date().timeIntervalSince(start)))
            recordTimerLabel.text = String(format: "%02d:%02d", secs / 60, secs % 60)
        }
    }

    private func showFeedback(_ text: String, autoHide: TimeInterval = 0) {
        feedbackLabel.text = text
        UIView.animate(withDuration: 0.18) {
            self.feedbackBanner.alpha = 1
        }
        if autoHide > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHide) { [weak self] in
                UIView.animate(withDuration: 0.25) {
                    self?.feedbackBanner.alpha = 0
                }
            }
        }
    }

    private static func urlEncode(_ string: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?/")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }
}
