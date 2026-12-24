import MapKit
import UIKit
import WebKit

/// Peta native Apple Maps (MapKit) sebagai overlay di atas kontainer
/// peta webapp (v1.1.28 Leaflet, v1.1.40 MapLibre Kunjungan).
///
/// Webapp tetap apa adanya: bridge JS (nativeMapBridgeScript di
/// WebView.swift) mendeteksi kontainer `.leaflet-container` (trip
/// kurir #liveMap/#trip-map dan modul lain) dan MapLibre
/// `#sales-map`/`.maplibregl-map` (Kunjungan), menyembunyikan
/// tile/canvas web-nya, lalu mengirim posisi/ukuran kontainer,
/// pusat, zoom, marker, polyline/polygon/circle, dan lubang
/// (holes) tombol HTML di atas peta ke sini. MKMapView ditaruh
/// persis di posisi/ukuran yang sama (dipotong area klip
/// viewport dan di atas kapsul navbar bawah native), jadi UI
/// webapp tidak berubah — hanya petanya yang native. Lubang
/// dilubangi dari mask overlay dan sentuhannya diteruskan ke
/// webview, jadi tombol HTML (mis. "Rute Kunjungan") tetap
/// terlihat dan bisa diklik.
///
/// Geser/zoom/ketuk di peta native dikembalikan ke webapp sebagai
/// peristiwa klik/move Leaflet/MapLibre, jadi handler webapp
/// (pilih lokasi, isi koordinat, klik marker) tetap yang bekerja.
/// Tidak ada koordinat yang disimpan aplikasi.
final class NativeMapOverlayManager {
    weak var webView: WKWebView?
    private var overlays: [String: NativeMapOverlay] = [:]

    func handle(body: [String: Any]) {
        guard let action = body["action"] as? String,
              let id = body["id"] as? String else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            switch action {
            case "upsert":
                self.upsert(id: id, body: body)
            case "remove":
                self.remove(id: id)
            default:
                break
            }
        }
    }

    /// Semua overlay dibuang saat halaman berganti (didCommit), supaya
    /// peta halaman lama tidak tertinggal di atas halaman baru. Bridge
    /// JS halaman baru akan mengirim ulang peta yang memang tampil.
    func clearAll() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            for overlay in self.overlays.values {
                overlay.container.removeFromSuperview()
            }
            self.overlays.removeAll()
        }
    }

    private func remove(id: String) {
        overlays[id]?.container.removeFromSuperview()
        overlays[id] = nil
    }

    private func upsert(id: String, body: [String: Any]) {
        guard let webView = webView,
              let superview = webView.superview,
              let rect = Self.rect(body["rect"]),
              let clipRect = Self.rect(body["clipRect"]),
              let center = Self.coordinate(body["center"]) else {
            return
        }
        let overlay: NativeMapOverlay
        if let existing = overlays[id] {
            overlay = existing
        } else {
            overlay = NativeMapOverlay(id: id)
            overlay.onEvent = { [weak self] type, coordinate, zoom in
                self?.sendEvent(id: id, type: type,
                                coordinate: coordinate, zoom: zoom)
            }
            overlays[id] = overlay
        }
        if overlay.container.superview !== superview {
            overlay.container.removeFromSuperview()
            // Tepat di atas webview: di bawah header native, snapshot
            // transisi, dan view controller yang dipresent (scanner,
            // kamera), yang semuanya ditambahkan sesudahnya.
            superview.insertSubview(overlay.container, aboveSubview: webView)
        }
        overlay.apply(body: body, rect: rect, clipRect: clipRect,
                      center: center, webViewFrame: webView.frame)
    }

    private func sendEvent(id: String, type: String,
                           coordinate: CLLocationCoordinate2D,
                           zoom: Double) {
        guard let data = try? JSONSerialization.data(
            withJSONObject: [id, type]),
            let json = String(data: data, encoding: .utf8) else { return }
        let literals = String(json.dropFirst().dropLast())
        let script = "window.__semogaNativeMapEvent && " +
            "window.__semogaNativeMapEvent(\(literals), " +
            "\(coordinate.latitude), \(coordinate.longitude), \(zoom));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(script, completionHandler: nil)
        }
    }

    static func rect(_ value: Any?) -> CGRect? {
        guard let dict = value as? [String: Any],
              let x = (dict["x"] as? NSNumber)?.doubleValue,
              let y = (dict["y"] as? NSNumber)?.doubleValue,
              let width = (dict["width"] as? NSNumber)?.doubleValue,
              let height = (dict["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func coordinate(_ value: Any?) -> CLLocationCoordinate2D? {
        guard let dict = value as? [String: Any],
              let lat = (dict["lat"] as? NSNumber)?.doubleValue,
              let lng = (dict["lng"] as? NSNumber)?.doubleValue else {
            return nil
        }
        let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
}

private final class NativeMapAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    /// "customer" (marker pelanggan Kunjungan), "user" (lokasi
    /// pengguna), atau kosong (marker generik).
    let kind: String

    init(coordinate: CLLocationCoordinate2D, title: String?,
         kind: String = "") {
        self.coordinate = coordinate
        self.title = title
        self.kind = kind
    }
}

/// Kontainer overlay dengan lubang untuk tombol HTML webapp di
/// atas peta (v1.1.40): titik di dalam lubang tidak ditangkap
/// overlay, sentuhannya jatuh ke webview di bawahnya sehingga
/// tombol (mis. "Rute Kunjungan") tetap bisa diklik.
private final class NativeMapContainerView: UIView {
    var holeRects: [CGRect] = []

    override func hitTest(_ point: CGPoint, with event: UIEvent?)
        -> UIView? {
        for hole in holeRects where hole.contains(point) {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}

private final class NativeMapOverlay: NSObject, MKMapViewDelegate,
    UIGestureRecognizerDelegate {
    let id: String
    let container = NativeMapContainerView()
    private let mapView = MKMapView()
    var onEvent: ((String, CLLocationCoordinate2D, Double) -> Void)?

    /// Tanda tangan marker/path terakhir, supaya sinkron berkala dari
    /// JS tidak menggambar ulang anotasi yang sama (kedip).
    private var markersSignature = ""
    private var pathsSignature = ""
    /// Saat region dipasang dari JS, delegate region tidak boleh
    /// menggemakan peristiwa yang sama kembali ke webapp.
    private var programmaticUntil = Date.distantPast
    private var lastRegionEventAt = Date.distantPast
    /// Jari pengguna sedang menggeser/mencubit peta: region dari JS
    /// (pusat Leaflet lama) tidak boleh melawan gerakan itu.
    private var userInteractingUntil = Date.distantPast

    init(id: String) {
        self.id = id
        super.init()
        container.clipsToBounds = true
        container.backgroundColor = .clear
        mapView.delegate = self
        mapView.mapType = .standard
        mapView.isZoomEnabled = true
        mapView.isScrollEnabled = true
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.showsCompass = false
        mapView.showsScale = false
        // Lokasi pengguna tidak ditampilkan otomatis: tidak memicu
        // prompt lokasi hanya karena peta tampil. Marker posisi dari
        // webapp (bila ada) tetap digambar sebagai anotasi.
        mapView.showsUserLocation = false
        container.addSubview(mapView)

        let tap = UITapGestureRecognizer(
            target: self, action: #selector(handleTap(_:)))
        // Ketukan diteruskan sebagai klik Leaflet (pilih lokasi);
        // geser/pinch tetap milik MKMapView.
        tap.cancelsTouchesInView = false
        mapView.addGestureRecognizer(tap)
        for recognizer in [UIPanGestureRecognizer(
                target: self, action: #selector(handleUserGesture(_:))),
            UIPinchGestureRecognizer(
                target: self, action: #selector(handleUserGesture(_:)))] {
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = false
            mapView.addGestureRecognizer(recognizer)
        }
    }

    func apply(body: [String: Any], rect: CGRect, clipRect: CGRect,
               center: CLLocationCoordinate2D, webViewFrame: CGRect) {
        // Kontainer = area klip yang terlihat; peta di dalamnya
        // digeser sebesar selisih rect penuh dan klip, supaya pusat
        // peta tetap sama walau sebagian tertutup navigasi bawah.
        container.frame = clipRect.offsetBy(dx: webViewFrame.origin.x,
                                            dy: webViewFrame.origin.y)
        mapView.frame = CGRect(x: rect.origin.x - clipRect.origin.x,
                               y: rect.origin.y - clipRect.origin.y,
                               width: rect.width, height: rect.height)
        let radius = CGFloat(min(max(
            (body["borderRadius"] as? NSNumber)?.doubleValue ?? 0,
            0), 24))
        // Sudut membulat hanya di tepi yang berimpit tepi peta
        // asli (v1.1.45): tepi bawah yang dipotong di atas
        // kapsul navbar lurus rapi dengan garis tepi, bukan
        // sudut membulat melayang di atas halaman.
        let corners = body["corners"] as? [String: Any] ?? [:]
        func rounded(_ key: String) -> Bool {
            (corners[key] as? NSNumber)?.boolValue ?? true
        }
        var masked: CACornerMask = []
        if rounded("top") && rounded("left") {
            masked.insert(.layerMinXMinYCorner)
        }
        if rounded("top") && rounded("right") {
            masked.insert(.layerMaxXMinYCorner)
        }
        if rounded("bottom") && rounded("left") {
            masked.insert(.layerMinXMaxYCorner)
        }
        if rounded("bottom") && rounded("right") {
            masked.insert(.layerMaxXMaxYCorner)
        }
        container.layer.cornerRadius = radius
        container.layer.maskedCorners = masked
        container.layer.borderWidth = 1
        container.layer.borderColor = UIColor.separator
            .withAlphaComponent(0.55).cgColor
        applyHoles(body["holes"], clipRect: clipRect,
                   cornerRadius: radius, maskedCorners: masked)
        // Logo/atribusi MapKit digeser masuk area yang terlihat
        // (di atas kapsul navbar), bukan tertutup klip bawah.
        mapView.layoutMargins = UIEdgeInsets(
            top: max(0, clipRect.minY - rect.minY),
            left: max(0, clipRect.minX - rect.minX),
            bottom: max(0, rect.maxY - clipRect.maxY),
            right: max(0, rect.maxX - clipRect.maxX))
        let dark = (body["dark"] as? NSNumber)?.boolValue ?? false
        mapView.overrideUserInterfaceStyle = dark ? .dark : .light

        let zoom = (body["zoom"] as? NSNumber)?.doubleValue ?? 15
        applyRegion(center: center, zoom: zoom, size: rect.size)
        applyMarkers(body["markers"])
        applyPaths(body["paths"])
    }

    /// Lubang tombol HTML (koordinat viewport dari JS) diubah ke
    /// koordinat kontainer, lalu mask overlay dilubangi di situ
    /// (even-odd) dan hitTest melewatkannya ke webview.
    private func applyHoles(_ value: Any?, clipRect: CGRect,
                            cornerRadius: CGFloat,
                            maskedCorners: CACornerMask) {
        let list = value as? [[String: Any]] ?? []
        var holes: [(rect: CGRect, radius: CGFloat)] = []
        for item in list {
            guard let hole = NativeMapOverlayManager.rect(item) else {
                continue
            }
            let local = hole.offsetBy(dx: -clipRect.origin.x,
                                      dy: -clipRect.origin.y)
                .intersection(container.bounds)
            guard local.width >= 16, local.height >= 12 else { continue }
            let holeRadius = (item["borderRadius"] as? NSNumber)?
                .doubleValue ?? 0
            holes.append((local, CGFloat(min(max(holeRadius, 0), 28))))
        }
        container.holeRects = holes.map { $0.rect }
        guard !holes.isEmpty else {
            container.layer.mask = nil
            return
        }
        var rectCorners: UIRectCorner = []
        if maskedCorners.contains(.layerMinXMinYCorner) {
            rectCorners.insert(.topLeft)
        }
        if maskedCorners.contains(.layerMaxXMinYCorner) {
            rectCorners.insert(.topRight)
        }
        if maskedCorners.contains(.layerMinXMaxYCorner) {
            rectCorners.insert(.bottomLeft)
        }
        if maskedCorners.contains(.layerMaxXMaxYCorner) {
            rectCorners.insert(.bottomRight)
        }
        let path = UIBezierPath(
            roundedRect: container.bounds,
            byRoundingCorners: rectCorners,
            cornerRadii: CGSize(width: cornerRadius,
                                height: cornerRadius))
        for hole in holes {
            path.append(UIBezierPath(
                roundedRect: hole.rect, cornerRadius: hole.radius))
        }
        let mask = CAShapeLayer()
        mask.path = path.cgPath
        mask.fillRule = .evenOdd
        container.layer.mask = mask
    }

    private func applyRegion(center: CLLocationCoordinate2D, zoom: Double,
                             size: CGSize) {
        let clampedZoom = min(max(zoom, 2), 20)
        // Zoom Leaflet: lebar dunia = 256 * 2^zoom titik.
        let longitudeDelta = 360.0 / pow(2.0, clampedZoom) *
            Double(max(size.width, 1)) / 256.0
        let latitudeDelta = longitudeDelta *
            Double(max(size.height, 1)) / Double(max(size.width, 1))
        let span = MKCoordinateSpan(
            latitudeDelta: min(max(latitudeDelta, 0.0001), 120),
            longitudeDelta: min(max(longitudeDelta, 0.0001), 240))
        let current = mapView.region
        let centerMoved = abs(current.center.latitude - center.latitude) > 0.00001
            || abs(current.center.longitude - center.longitude) > 0.00001
        let spanChanged = current.span.longitudeDelta <= 0
            || abs(log(current.span.longitudeDelta / span.longitudeDelta)) > 0.02
        guard centerMoved || spanChanged else { return }
        // Jangan melawan jari pengguna yang sedang menggeser peta;
        // sinkron berikutnya (sesudah region berhenti) menyamakan.
        guard Date() > userInteractingUntil else { return }
        programmaticUntil = Date().addingTimeInterval(0.9)
        mapView.setRegion(MKCoordinateRegion(center: center, span: span),
                          animated: false)
    }

    private func applyMarkers(_ value: Any?) {
        let list = value as? [[String: Any]] ?? []
        let signature = list.map { item in
            let lat = (item["lat"] as? NSNumber)?.doubleValue ?? 0
            let lng = (item["lng"] as? NSNumber)?.doubleValue ?? 0
            return "\(lat),\(lng),\(item["title"] as? String ?? ""),\(item["kind"] as? String ?? "")"
        }.joined(separator: ";")
        guard signature != markersSignature else { return }
        markersSignature = signature
        let old = mapView.annotations.filter { $0 is NativeMapAnnotation }
        mapView.removeAnnotations(old)
        let annotations = list.compactMap { item -> NativeMapAnnotation? in
            guard let coordinate = NativeMapOverlayManager.coordinate(item)
            else { return nil }
            let title = (item["title"] as? String) ?? ""
            return NativeMapAnnotation(
                coordinate: coordinate,
                title: title.isEmpty ? nil : title,
                kind: item["kind"] as? String ?? "")
        }
        mapView.addAnnotations(annotations)
    }

    private func applyPaths(_ value: Any?) {
        let list = value as? [[String: Any]] ?? []
        let signature = (try? JSONSerialization.data(withJSONObject: list))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        guard signature != pathsSignature else { return }
        pathsSignature = signature
        mapView.removeOverlays(mapView.overlays)
        for item in list {
            switch item["type"] as? String {
            case "circle":
                if let center = NativeMapOverlayManager.coordinate(
                    item["center"]),
                   let radius = (item["radius"] as? NSNumber)?.doubleValue,
                   radius > 0 {
                    mapView.addOverlay(MKCircle(center: center, radius: radius))
                }
            case "polygon", "polyline":
                let points = (item["points"] as? [[String: Any]] ?? [])
                    .compactMap { NativeMapOverlayManager.coordinate($0) }
                guard points.count >= 2 else { continue }
                let color = Self.color(item["color"] as? String)
                if item["type"] as? String == "polygon" {
                    let polygon = MKPolygon(
                        coordinates: points, count: points.count)
                    polygon.title = color
                    mapView.addOverlay(polygon)
                } else {
                    let polyline = MKPolyline(
                        coordinates: points, count: points.count)
                    polyline.title = color
                    mapView.addOverlay(polyline)
                }
            default:
                break
            }
        }
    }

    /// Warna garis rute dari webapp (paint line-color layer
    /// route-line MapLibre) diteruskan apa adanya bila hex valid.
    private static func color(_ value: String?) -> String? {
        guard let value = value, value.hasPrefix("#"),
              value.count == 7 || value.count == 4 else { return nil }
        return value
    }

    private static func uiColor(_ hex: String?) -> UIColor {
        guard let hex = hex, hex.hasPrefix("#") else {
            return .systemBlue
        }
        var digits = String(hex.dropFirst())
        if digits.count == 3 {
            digits = digits.map { "\($0)\($0)" }.joined()
        }
        guard digits.count == 6,
              let value = UInt64(digits, radix: 16) else {
            return .systemBlue
        }
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1)
    }

    @objc private func handleUserGesture(_ gesture: UIGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            userInteractingUntil = Date().addingTimeInterval(1.2)
        case .ended, .cancelled, .failed:
            userInteractingUntil = Date().addingTimeInterval(0.4)
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer)
        -> Bool {
        true
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: mapView)
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        onEvent?("tap", coordinate, currentZoom())
    }

    private func currentZoom() -> Double {
        let span = mapView.region.span.longitudeDelta
        guard span > 0, mapView.bounds.width > 0 else { return 15 }
        let zoom = log2(360.0 * Double(mapView.bounds.width) / 256.0 / span)
        return min(max(zoom, 2), 20)
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        // Region dari JS tidak digemakan balik; hanya geser/zoom
        // pengguna yang diteruskan ke webapp, dibatasi lajunya.
        guard Date() > programmaticUntil,
              Date().timeIntervalSince(lastRegionEventAt) > 0.15 else {
            return
        }
        lastRegionEventAt = Date()
        onEvent?("region", mapView.region.center, currentZoom())
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation)
        -> MKAnnotationView? {
        guard let pin = annotation as? NativeMapAnnotation else {
            return nil
        }
        let identifier = "semoga-native-map-pin-\(pin.kind)"
        let view = mapView.dequeueReusableAnnotationView(
            withIdentifier: identifier) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: annotation,
                                      reuseIdentifier: identifier)
        view.annotation = annotation
        view.isHidden = false
        view.alpha = 1
        view.canShowCallout = annotation.title != nil
        switch pin.kind {
        case "customer":
            // Marker pelanggan Kunjungan: pin merah toko seperti
            // marker DOM webapp.
            view.markerTintColor = .systemRed
            view.glyphImage = UIImage(systemName: "storefront.fill")
            view.displayPriority = .required
            view.zPriority = .max
        case "user":
            // Lokasi pengguna: titik biru seperti marker DOM.
            view.markerTintColor = .systemBlue
            view.glyphImage = UIImage(systemName: "location.fill")
            view.displayPriority = .required
            view.zPriority = .max
        default:
            view.markerTintColor = .systemRed
            view.glyphImage = nil
            view.displayPriority = .defaultHigh
        }
        return view
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay)
        -> MKOverlayRenderer {
        if let circle = overlay as? MKCircle {
            let renderer = MKCircleRenderer(circle: circle)
            renderer.strokeColor = UIColor.systemBlue
            renderer.fillColor = UIColor.systemBlue.withAlphaComponent(0.15)
            renderer.lineWidth = 2
            return renderer
        }
        if let polygon = overlay as? MKPolygon {
            let renderer = MKPolygonRenderer(polygon: polygon)
            let color = Self.uiColor(polygon.title)
            renderer.strokeColor = color
            renderer.fillColor = color.withAlphaComponent(0.15)
            renderer.lineWidth = 2
            return renderer
        }
        if let polyline = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = Self.uiColor(polyline.title)
            renderer.lineWidth = 4
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }
        return MKOverlayRenderer(overlay: overlay)
    }
}
