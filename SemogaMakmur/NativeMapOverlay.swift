import MapKit
import UIKit
import WebKit

/// Peta native Apple Maps (MapKit) sebagai overlay di atas kontainer
/// peta Leaflet/OpenStreetMap webapp (v1.1.28).
///
/// Webapp tetap apa adanya: bridge JS (nativeMapBridgeScript di
/// WebView.swift) mendeteksi kontainer `.leaflet-container` (kunjungan,
/// trip kurir, dan modul peta lain), menyembunyikan tile OSM-nya, lalu
/// mengirim posisi/ukuran kontainer, pusat, zoom, marker, dan
/// polyline/polygon/circle ke sini. MKMapView ditaruh persis di
/// posisi/ukuran yang sama (dipotong area klip viewport/navigasi
/// bawah), jadi UI webapp tidak berubah — hanya petanya yang native.
///
/// Geser/zoom/ketuk di peta native dikembalikan ke webapp sebagai
/// peristiwa klik/move Leaflet, jadi handler webapp (pilih lokasi,
/// isi koordinat, pindah marker) tetap yang bekerja. Tidak ada
/// koordinat yang disimpan aplikasi.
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

    init(coordinate: CLLocationCoordinate2D, title: String?) {
        self.coordinate = coordinate
        self.title = title
    }
}

private final class NativeMapOverlay: NSObject, MKMapViewDelegate,
    UIGestureRecognizerDelegate {
    let id: String
    let container = UIView()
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
        let radius = (body["borderRadius"] as? NSNumber)?.doubleValue ?? 0
        container.layer.cornerRadius = CGFloat(min(max(radius, 0), 24))
        let dark = (body["dark"] as? NSNumber)?.boolValue ?? false
        mapView.overrideUserInterfaceStyle = dark ? .dark : .light

        let zoom = (body["zoom"] as? NSNumber)?.doubleValue ?? 15
        applyRegion(center: center, zoom: zoom, size: rect.size)
        applyMarkers(body["markers"])
        applyPaths(body["paths"])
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
            return "\(lat),\(lng),\(item["title"] as? String ?? "")"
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
                title: title.isEmpty ? nil : title)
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
                if item["type"] as? String == "polygon" {
                    mapView.addOverlay(MKPolygon(
                        coordinates: points, count: points.count))
                } else {
                    mapView.addOverlay(MKPolyline(
                        coordinates: points, count: points.count))
                }
            default:
                break
            }
        }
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
        guard annotation is NativeMapAnnotation else { return nil }
        let identifier = "semoga-native-map-pin"
        let view = mapView.dequeueReusableAnnotationView(
            withIdentifier: identifier) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: annotation,
                                      reuseIdentifier: identifier)
        view.annotation = annotation
        view.canShowCallout = annotation.title != nil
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
            renderer.strokeColor = UIColor.systemBlue
            renderer.fillColor = UIColor.systemBlue.withAlphaComponent(0.15)
            renderer.lineWidth = 2
            return renderer
        }
        if let polyline = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = UIColor.systemBlue
            renderer.lineWidth = 3
            return renderer
        }
        return MKOverlayRenderer(overlay: overlay)
    }
}
