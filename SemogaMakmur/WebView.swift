import SwiftUI
import WebKit
import UIKit
import CoreLocation

/// Cangkang WKWebView full-screen. UI webapp CodeIgniter ditampilkan
/// apa adanya — tidak ada yang dibangun ulang di sisi native.
///
/// Perbaikan v1.0.1 (hasil tes build 1 di iPhone):
/// - Izin kamera/mikrofon: WKUIDelegate memberi .grant, jadi izin sistem
///   iOS cukup diminta sekali dan webapp tidak ditanya lagi tiap halaman.
/// - Izin lokasi: bridge native CLLocationManager menggantikan
///   navigator.geolocation, karena geolocation bawaan WKWebView tidak
///   andal dan prompt-nya berulang.
/// - Tampilan: user agent menyerupai Safari iPhone (pendeteksi iOS di
///   webapp berperilaku sama seperti di Safari), webview benar-benar
///   full-screen tanpa penyesuaian safe-area ganda, dan meta viewport
///   dipastikan benar bila webapp belum memasangnya.
struct WebView: UIViewRepresentable {
    let url: URL
    /// Dipanggil saat halaman utama gagal dimuat (server mati, alamat salah, dsb).
    var onLoadFailure: (Error) -> Void
    /// Dipanggil saat halaman berhasil dimuat, untuk menyembunyikan layar error.
    var onLoadSuccess: () -> Void
    /// Warna tema halaman webapp saat ini (dari bridge theme-color).
    /// Dipakai menyamakan latar webview supaya tidak ada kedip warna lain.
    var themeColor: UIColor
    /// Dipanggil saat warna tema halaman berubah (terang/gelap, pindah halaman).
    var onThemeColor: (UIColor) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoadFailure: onLoadFailure, onLoadSuccess: onLoadSuccess,
                    onThemeColor: onThemeColor)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Cookie & sesi login persisten antar buka-tutup aplikasi.
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Izinkan video inline (kalau webapp memakainya) tanpa memaksa fullscreen.
        config.allowsInlineMediaPlayback = true

        // User agent menyerupai Safari iPhone. UA default WKWebView tidak
        // mengandung token "Safari", sehingga pendeteksi iOS di webapp
        // masuk cabang berbeda dari Safari dan navbar jadi kedip/loncat
        // serta teks tidak pas. Dengan token ini webapp berperilaku
        // persis seperti dibuka di Safari.
        config.applicationNameForUserAgent =
            "Version/\(UIDevice.current.systemVersion) Mobile/15E148 Safari/604.1"

        // Bridge geolocation native + penjaga meta viewport.
        let userContentController = WKUserContentController()
        userContentController.add(context.coordinator, name: "geolocation")
        userContentController.add(context.coordinator, name: "scanner")
        userContentController.add(context.coordinator, name: "theme")
        userContentController.addUserScript(WKUserScript(
            source: Self.geolocationBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        userContentController.addUserScript(WKUserScript(
            source: Self.viewportGuardScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge scanner native: getUserMedia video dialihkan ke scanner
        // AVFoundation native (lihat scannerBridgeScript).
        userContentController.addUserScript(WKUserScript(
            source: Self.scannerBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge warna tema: strip status bar mengikuti tema webapp.
        userContentController.addUserScript(WKUserScript(
            source: Self.themeBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // Geser dari tepi kiri untuk kembali, seperti Safari.
        webView.allowsBackForwardNavigationGestures = true

        // Full-screen sungguhan: jangan sesuaikan inset konten/indikator
        // scroll secara otomatis. Webapp yang iOS-aware menangani
        // env(safe-area-inset-*) sendiri seperti di Safari; penyesuaian
        // ganda dari native membuat navbar loncat/kedip.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.scrollView.contentInset = .zero
        webView.scrollView.scrollIndicatorInsets = .zero

        // Latar webview disamakan dengan warna tema webapp supaya jeda
        // muat halaman tidak berkedip putih/warna lain.
        applyThemeColor(themeColor, to: webView)

        // Pull-to-refresh sengaja TIDAK diaktifkan: mengganggu POS.
        context.coordinator.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        applyThemeColor(themeColor, to: uiView)
        // Muat ulang hanya bila alamat server berubah (dari layar pengaturan).
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            uiView.load(URLRequest(url: url))
        }
    }

    private func applyThemeColor(_ color: UIColor, to webView: WKWebView) {
        webView.isOpaque = true
        webView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    // MARK: - Skrip yang disuntikkan

    /// Menggantikan navigator.geolocation dengan bridge ke CLLocationManager
    /// native lewat WKScriptMessageHandler "geolocation". Callback disimpan
    /// per id; native memanggil __semogaGeoResolve/__semogaGeoReject.
    /// Bila webapp tidak memakai geolocation, skrip ini tidak berpengaruh
    /// apa-apa selain mengganti objek navigator.geolocation.
    private static let geolocationBridgeScript = """
    (function () {
      if (window.__semogaGeoInstalled) { return; }
      window.__semogaGeoInstalled = true;
      var callbacks = {};
      var nextId = 1;
      function post(msg) {
        try { window.webkit.messageHandlers.geolocation.postMessage(msg); } catch (e) {}
      }
      function makePosition(d) {
        return {
          coords: {
            latitude: d.latitude,
            longitude: d.longitude,
            accuracy: d.accuracy,
            altitude: (d.altitude !== undefined ? d.altitude : null),
            altitudeAccuracy: (d.altitudeAccuracy !== undefined ? d.altitudeAccuracy : null),
            heading: (d.heading !== undefined ? d.heading : null),
            speed: (d.speed !== undefined ? d.speed : null)
          },
          timestamp: d.timestamp
        };
      }
      window.__semogaGeoResolve = function (id, data) {
        var c = callbacks[id];
        if (!c) { return; }
        if (!c.watch) { delete callbacks[id]; }
        if (c.success) { c.success(makePosition(data)); }
      };
      window.__semogaGeoReject = function (id, code, message) {
        var c = callbacks[id];
        if (!c) { return; }
        var err = {
          code: code,
          message: message || '',
          PERMISSION_DENIED: 1,
          POSITION_UNAVAILABLE: 2,
          TIMEOUT: 3
        };
        // Watch yang ditolak izinnya (code 1) tidak akan pernah berhasil,
        // jadi callback-nya dibuang; error lain pada watch tetap dipertahankan.
        if (!c.watch || code === 1) { delete callbacks[id]; }
        if (c.error) { c.error(err); }
      };
      var geo = {
        getCurrentPosition: function (success, error, options) {
          var id = nextId++;
          callbacks[id] = { success: success, error: error, watch: false };
          post({ action: 'getCurrentPosition', id: id, options: options || {} });
        },
        watchPosition: function (success, error, options) {
          var id = nextId++;
          callbacks[id] = { success: success, error: error, watch: true };
          post({ action: 'watchPosition', id: id, options: options || {} });
          return id;
        },
        clearWatch: function (id) {
          delete callbacks[id];
          post({ action: 'clearWatch', id: id });
        }
      };
      try {
        Object.defineProperty(navigator, 'geolocation', { value: geo, configurable: true });
      } catch (e) {
        try { navigator.geolocation = geo; } catch (e2) {}
      }
    })();
    """

    /// Memastikan meta viewport ada dan memuat width=device-width, HANYA
    /// bila meta belum ada atau belum memuat width=device-width. Viewport
    /// webapp yang sudah benar tidak disentuh. Pemeriksaan dijalankan saat
    /// DOMContentLoaded (head sudah ter-parse) supaya tidak menduplikasi
    /// meta yang sebenarnya sudah dipasang webapp — di documentStart head
    /// masih kosong sehingga meta webapp belum terlihat. Tanpa viewport
    /// yang benar, layout memakai lebar default 980px dan teks kekecilan.
    private static let viewportGuardScript = """
    (function () {
      function fix() {
        var m = document.querySelector('meta[name="viewport"]');
        if (!m) {
          m = document.createElement('meta');
          m.name = 'viewport';
          m.content = 'width=device-width, initial-scale=1, viewport-fit=cover';
          (document.head || document.documentElement).appendChild(m);
        } else if (!/width\\s*=\\s*device-width/i.test(m.content || '')) {
          m.content = 'width=device-width, initial-scale=1, viewport-fit=cover';
        }
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', fix);
      } else {
        fix();
      }
    })();
    """

    /// Bridge scanner native. Membungkus navigator.mediaDevices.getUserMedia:
    /// permintaan video TIDAK membuka kamera web, melainkan menampilkan
    /// scanner native AVFoundation (pesan "scanner" ke native). Promise
    /// getUserMedia ditahan selama scanner native tampil.
    ///
    /// Urutan saat barcode terbaca (penting): hasil disuntikkan ke textbox
    /// manual modal scanner + tombol OK diklik TERLEBIH DAHULU, baru promise
    /// getUserMedia di-reject AbortError setelah jeda singkat. Alasannya:
    /// bila promise di-reject dulu, handler error scanner web bisa menutup
    /// modal/menghapus textbox sebelum hasil sempat dimasukkan. Dengan
    /// urutan ini handler OK webapp memproses hasil persis seperti ketik
    /// manual (modal tertutup oleh handler-nya sendiri), dan penolakan
    /// sesudahnya hanya membersihkan penantian stream yang memang tidak
    /// pernah ada. Bila pengguna membatalkan scanner native, promise
    /// di-reject NotAllowedError supaya modal web menampilkan keadaan
    /// manualnya (tetap bisa ketik manual / Tutup).
    /// getUserMedia tanpa video diteruskan ke implementasi asli.
    private static let scannerBridgeScript = """
    (function () {
      if (window.__semogaScannerInstalled) { return; }
      window.__semogaScannerInstalled = true;
      if (!navigator.mediaDevices) {
        try { navigator.mediaDevices = {}; } catch (e) { return; }
      }
      var original = navigator.mediaDevices.getUserMedia
        ? navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices)
        : null;
      var pending = [];

      function makeError(name, message) {
        try { return new DOMException(message, name); }
        catch (e) { var err = new Error(message); err.name = name; return err; }
      }
      function rejectAll(name, message) {
        var list = pending; pending = [];
        list.forEach(function (p) { p.reject(makeError(name, message)); });
      }
      function isVisible(el) {
        if (!el) { return false; }
        var style = window.getComputedStyle ? getComputedStyle(el) : null;
        if (style && (style.display === 'none' || style.visibility === 'hidden')) { return false; }
        return !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
      }
      function setValue(el, value) {
        var proto = window.HTMLInputElement && window.HTMLInputElement.prototype;
        var desc = proto && Object.getOwnPropertyDescriptor(proto, 'value');
        if (desc && desc.set) { desc.set.call(el, value); } else { el.value = value; }
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
      }
      function pressEnter(el) {
        ['keydown', 'keypress', 'keyup'].forEach(function (type) {
          var ev = new KeyboardEvent(type, { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true });
          try { Object.defineProperty(ev, 'keyCode', { value: 13 }); } catch (e) {}
          try { Object.defineProperty(ev, 'which', { value: 13 }); } catch (e) {}
          el.dispatchEvent(ev);
        });
      }
      function findManualTextbox() {
        var needles = ['Ketik nomor resi', 'Ketik barcode'];
        var inputs = document.querySelectorAll('input');
        for (var i = 0; i < inputs.length; i++) {
          var ph = inputs[i].getAttribute('placeholder') || '';
          for (var j = 0; j < needles.length; j++) {
            if (ph.indexOf(needles[j]) !== -1 && isVisible(inputs[i])) { return inputs[i]; }
          }
        }
        return null;
      }
      function findOkButton(nearEl) {
        var scope = nearEl;
        while (scope && scope !== document.body) {
          if (scope.classList && (scope.classList.contains('modal') ||
              scope.getAttribute('role') === 'dialog')) { break; }
          scope = scope.parentElement;
        }
        var roots = scope && scope !== document.body ? [scope, document] : [document];
        for (var r = 0; r < roots.length; r++) {
          var buttons = roots[r].querySelectorAll('button, input[type="button"], input[type="submit"]');
          for (var i = 0; i < buttons.length; i++) {
            var label = (buttons[i].textContent || buttons[i].value || '').trim();
            if (label === 'OK' && isVisible(buttons[i])) { return buttons[i]; }
          }
        }
        return null;
      }
      function injectResult(value) {
        var manual = findManualTextbox();
        if (manual) {
          manual.focus();
          setValue(manual, value);
          var ok = findOkButton(manual);
          if (ok) { ok.click(); } else { pressEnter(manual); }
          return true;
        }
        // Fallback: textbox readonly "Arahkan pemindai..." (picking) atau
        // input pencarian barcode yang terlihat.
        var inputs = document.querySelectorAll('input');
        for (var i = 0; i < inputs.length; i++) {
          var ph = inputs[i].getAttribute('placeholder') || '';
          if ((ph.indexOf('Arahkan pemindai') !== -1 ||
               ph.toLowerCase().indexOf('barcode') !== -1) && isVisible(inputs[i])) {
            var wasReadonly = inputs[i].readOnly;
            inputs[i].readOnly = false;
            inputs[i].focus();
            setValue(inputs[i], value);
            pressEnter(inputs[i]);
            inputs[i].readOnly = wasReadonly;
            return true;
          }
        }
        return false;
      }

      window.__semogaScanResult = function (value) {
        var done = injectResult(value);
        if (!done) {
          // Modal mungkin belum selesai dirender; coba sekali lagi sebentar.
          setTimeout(function () { injectResult(value); }, 300);
        }
        // Reject SETELAH injeksi + klik OK berjalan (lihat catatan di atas).
        setTimeout(function () {
          rejectAll('AbortError', 'Scanner native selesai, stream web tidak dipakai.');
        }, done ? 450 : 800);
      };
      window.__semogaScanCancel = function () {
        rejectAll('NotAllowedError', 'Scanner native ditutup pengguna.');
      };

      navigator.mediaDevices.getUserMedia = function (constraints) {
        var wantsVideo = !!(constraints && constraints.video);
        if (!wantsVideo) {
          if (original) { return original(constraints); }
          return Promise.reject(makeError('NotSupportedError', 'getUserMedia tidak tersedia.'));
        }
        return new Promise(function (resolve, reject) {
          pending.push({ resolve: resolve, reject: reject });
          try {
            window.webkit.messageHandlers.scanner.postMessage({ action: 'open' });
          } catch (e) {
            rejectAll('AbortError', 'Bridge scanner native tidak tersedia.');
          }
        });
      };
    })();
    """

    /// Bridge warna tema: melaporkan warna tema halaman (meta theme-color,
    /// atau latar body/header) ke native supaya strip status bar dan latar
    /// webview menyatu dengan webapp, tidak ada garis pemisah hitam vs navy
    /// di mode gelap. Berjalan saat halaman termuat dan setiap tema
    /// terang/gelap berubah (class/style di html/body, meta berubah).
    private static let themeBridgeScript = """
    (function () {
      if (window.__semogaThemeInstalled) { return; }
      window.__semogaThemeInstalled = true;
      var lastSent = '';

      function parseColor(text) {
        if (!text) { return null; }
        text = String(text).trim().toLowerCase();
        var m = text.match(/^#([0-9a-f]{3}|[0-9a-f]{6})$/);
        if (m) {
          var hex = m[1];
          if (hex.length === 3) {
            hex = hex[0] + hex[0] + hex[1] + hex[1] + hex[2] + hex[2];
          }
          return {
            r: parseInt(hex.substring(0, 2), 16),
            g: parseInt(hex.substring(2, 4), 16),
            b: parseInt(hex.substring(4, 6), 16)
          };
        }
        m = text.match(/^rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*(?:,\\s*([0-9.]+)\\s*)?\\)$/);
        if (m) {
          var alpha = m[4] === undefined ? 1 : parseFloat(m[4]);
          if (alpha < 0.5) { return null; }
          return { r: +m[1], g: +m[2], b: +m[3] };
        }
        return null;
      }
      function metaThemeColor() {
        var metas = document.querySelectorAll('meta[name="theme-color"]');
        var fallback = null;
        for (var i = 0; i < metas.length; i++) {
          var color = parseColor(metas[i].getAttribute('content'));
          if (!color) { continue; }
          var media = metas[i].getAttribute('media');
          if (!media) { fallback = fallback || color; continue; }
          try {
            if (window.matchMedia(media).matches) { return color; }
          } catch (e) {}
        }
        return fallback;
      }
      function backgroundOf(el) {
        if (!el || !window.getComputedStyle) { return null; }
        return parseColor(getComputedStyle(el).backgroundColor);
      }
      function pickColor() {
        return metaThemeColor() ||
          backgroundOf(document.body) ||
          backgroundOf(document.querySelector('header, nav, .navbar, .app-header')) ||
          backgroundOf(document.documentElement);
      }
      function send() {
        var color = pickColor();
        if (!color) { return; }
        var key = color.r + ',' + color.g + ',' + color.b;
        if (key === lastSent) { return; }
        lastSent = key;
        try {
          window.webkit.messageHandlers.theme.postMessage(color);
        } catch (e) {}
      }
      function start() {
        send();
        try {
          var observer = new MutationObserver(send);
          var opts = { attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'content'] };
          observer.observe(document.documentElement, opts);
          if (document.body) { observer.observe(document.body, opts); }
          if (document.head) {
            observer.observe(document.head, { childList: true, subtree: true, attributes: true, attributeFilter: ['content'] });
          }
        } catch (e) {}
        try {
          var mq = window.matchMedia('(prefers-color-scheme: dark)');
          if (mq.addEventListener) { mq.addEventListener('change', send); }
        } catch (e) {}
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
      } else {
        start();
      }
      window.addEventListener('load', send);
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate,
                             WKDownloadDelegate, WKScriptMessageHandler,
                             CLLocationManagerDelegate {
        weak var webView: WKWebView?
        var loadedURL: URL?
        private let onLoadFailure: (Error) -> Void
        private let onLoadSuccess: () -> Void
        private let onThemeColor: (UIColor) -> Void

        // MARK: Transisi halaman (snapshot crossfade)
        /// Overlay snapshot halaman sebelumnya selama halaman baru dimuat,
        /// supaya tidak ada flash putih/lompatan seperti di browser.
        private var snapshotOverlay: UIView?
        private var snapshotTimeout: DispatchWorkItem?
        private var hasLoadedPage = false
        private var shouldSnapshotNextNavigation = false

        // MARK: Scanner native
        private var scannerPresented = false

        // MARK: Geolocation native
        private lazy var locationManager: CLLocationManager = {
            let manager = CLLocationManager()
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            return manager
        }()
        /// Lokasi terakhir yang diketahui, untuk menjawab panggilan
        /// berulang tanpa memicu proses/prompt baru.
        private var cachedLocation: CLLocation?
        /// Id getCurrentPosition yang menunggu hasil.
        private var pendingOneShotIds: [Int] = []
        /// Id watchPosition yang aktif.
        private var watchIds: Set<Int> = []
        /// Timer timeout per id permintaan.
        private var timeoutTimers: [Int: Timer] = [:]

        init(onLoadFailure: @escaping (Error) -> Void,
             onLoadSuccess: @escaping () -> Void,
             onThemeColor: @escaping (UIColor) -> Void) {
            self.onLoadFailure = onLoadFailure
            self.onLoadSuccess = onLoadSuccess
            self.onThemeColor = onThemeColor
        }

        // MARK: - Navigasi

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""

            // Skema non-web (tel:, mailto:, whatsapp:, dsb) -> aplikasi luar.
            if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            // Link wa.me / api.whatsapp.com -> buka WhatsApp, jangan di dalam webview.
            if let host = url.host?.lowercased(),
               host == "wa.me" || host.hasSuffix(".whatsapp.com") || host == "whatsapp.com" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            // Unduhan yang ditandai eksplisit oleh webapp.
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }

            // Tandai navigasi halaman utama (link/form/reload) untuk
            // snapshot crossfade. Back/forward dilewati karena gesture
            // back native sudah punya animasi snapshot sendiri; iframe
            // dan muat pertama juga tidak di-snapshot.
            if hasLoadedPage,
               navigationAction.targetFrame?.isMainFrame == true,
               scheme == "http" || scheme == "https" {
                switch navigationAction.navigationType {
                case .linkActivated, .formSubmitted, .formResubmitted, .reload:
                    shouldSnapshotNextNavigation = true
                default:
                    break
                }
            }

            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            // File yang tidak bisa ditampilkan webview (zip, xlsx, pdf lampiran, dsb)
            // dijadikan unduhan, bukan halaman kosong.
            if !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            // Halaman baru mulai dimuat: callback geolocation halaman lama
            // sudah tidak ada dan id-nya mulai lagi dari 1 di halaman baru,
            // jadi keadaan bridge lama dibersihkan supaya tidak bentrok.
            resetGeolocationState()
        }

        func webView(_ webView: WKWebView,
                     didStartProvisionalNavigation navigation: WKNavigation!) {
            guard shouldSnapshotNextNavigation else { return }
            shouldSnapshotNextNavigation = false
            showSnapshotOverlay(of: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasLoadedPage = true
            fadeOutSnapshotOverlay()
            onLoadSuccess()
        }

        // MARK: Snapshot crossfade antar halaman

        private func showSnapshotOverlay(of webView: WKWebView) {
            removeSnapshotOverlay(animated: false)
            guard let snapshot = webView.snapshotView(afterScreenUpdates: false),
                  let superview = webView.superview else { return }
            snapshot.frame = webView.frame
            snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Overlay tidak boleh memblokir sentuhan.
            snapshot.isUserInteractionEnabled = false
            superview.addSubview(snapshot)
            snapshotOverlay = snapshot
            // Pengaman: overlay tidak pernah menggantung lebih dari 3 detik,
            // misalnya halaman baru sangat lambat atau didFinish tidak datang.
            let timeout = DispatchWorkItem { [weak self] in
                self?.fadeOutSnapshotOverlay()
            }
            snapshotTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
        }

        private func fadeOutSnapshotOverlay() {
            snapshotTimeout?.cancel()
            snapshotTimeout = nil
            guard let overlay = snapshotOverlay else { return }
            snapshotOverlay = nil
            UIView.animate(withDuration: 0.25, animations: {
                overlay.alpha = 0
            }, completion: { _ in
                overlay.removeFromSuperview()
            })
        }

        private func removeSnapshotOverlay(animated: Bool) {
            snapshotTimeout?.cancel()
            snapshotTimeout = nil
            snapshotOverlay?.removeFromSuperview()
            snapshotOverlay = nil
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            // Navigasi gagal: overlay langsung dibuang supaya layar error tampil.
            removeSnapshotOverlay(animated: false)
            reportFailure(error)
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!,
                     withError error: Error) {
            removeSnapshotOverlay(animated: false)
            reportFailure(error)
        }

        private func reportFailure(_ error: Error) {
            let nsError = error as NSError
            // Abaikan error "dibatalkan" (mis. pengguna pindah halaman di tengah muat).
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            // Abaikan kegagalan frame turunan (iframe/iklan), yang penting halaman utama.
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return
            }
            onLoadFailure(error)
        }

        // MARK: - Jendela baru (target="_blank", window.open)

        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            // Muat di webview yang sama supaya tidak ada jendela yatim.
            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        // MARK: - Izin kamera/mikrofon (getUserMedia)
        // Beri .grant selalu: izin sistem iOS (NSCameraUsageDescription /
        // NSMicrophoneUsageDescription) cukup diminta sekali oleh sistem,
        // setelah itu webapp tidak ditanya lagi di setiap halaman. Tanpa
        // delegate ini WKWebView menanyakan izin per origin/per halaman.

        func webView(_ webView: WKWebView,
                     requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo,
                     type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.grant)
        }

        // MARK: - Dialog JavaScript (alert/confirm/prompt)
        // Tanpa ini, alert() dan confirm() dari webapp tidak akan muncul sama sekali.

        func webView(_ webView: WKWebView,
                     runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            presentAlert(title: nil, message: message, actions: [
                UIAlertAction(title: "OK", style: .default) { _ in completionHandler() }
            ], fallback: completionHandler)
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            presentAlert(title: nil, message: message, actions: [
                UIAlertAction(title: "Batal", style: .cancel) { _ in completionHandler(false) },
                UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) }
            ], fallback: { completionHandler(false) })
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Batal", style: .cancel) { _ in
                completionHandler(nil)
            })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                completionHandler(alert.textFields?.first?.text)
            })
            present(alert, fallback: { completionHandler(nil) })
        }

        private func presentAlert(title: String?,
                                  message: String,
                                  actions: [UIAlertAction],
                                  fallback: @escaping () -> Void) {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            actions.forEach { alert.addAction($0) }
            present(alert, fallback: fallback)
        }

        private func topViewController() -> UIViewController? {
            guard let root = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })?.rootViewController else {
                return nil
            }
            var top = root
            while let presented = top.presentedViewController {
                top = presented
            }
            return top
        }

        private func present(_ alert: UIAlertController, fallback: @escaping () -> Void) {
            guard let top = topViewController() else {
                fallback()
                return
            }
            top.present(alert, animated: true)
        }

        // MARK: - Scanner native & warna tema: pesan dari JS

        private func handleScannerMessage() {
            guard !scannerPresented, let top = topViewController() else {
                // Scanner sudah tampil atau tidak ada tempat menampilkan:
                // batalkan penantian getUserMedia di halaman.
                evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
                return
            }
            scannerPresented = true
            let scanner = NativeScannerViewController()
            scanner.onResult = { [weak self] value in
                guard let self = self else { return }
                self.scannerPresented = false
                // Kirim hasil ke halaman; skrip bridge mengisi textbox
                // manual + klik OK dulu, baru me-reject getUserMedia.
                guard let data = try? JSONSerialization.data(withJSONObject: [value]),
                      let jsonArray = String(data: data, encoding: .utf8) else { return }
                let literal = String(jsonArray.dropFirst().dropLast())
                self.evaluateScannerJS("window.__semogaScanResult && window.__semogaScanResult(\(literal));")
            }
            scanner.onCancel = { [weak self] in
                guard let self = self else { return }
                self.scannerPresented = false
                self.evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
            }
            top.present(scanner, animated: true)
        }

        private func evaluateScannerJS(_ script: String) {
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(script, completionHandler: nil)
            }
        }

        private func handleThemeMessage(_ body: [String: Any]) {
            guard let r = (body["r"] as? NSNumber)?.doubleValue,
                  let g = (body["g"] as? NSNumber)?.doubleValue,
                  let b = (body["b"] as? NSNumber)?.doubleValue else { return }
            let color = UIColor(red: CGFloat(r) / 255,
                                green: CGFloat(g) / 255,
                                blue: CGFloat(b) / 255,
                                alpha: 1)
            DispatchQueue.main.async { [weak self] in
                self?.onThemeColor(color)
            }
        }

        // MARK: - Unduhan

        func webView(_ webView: WKWebView,
                     navigationAction: WKNavigationAction,
                     didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView,
                     navigationResponse: WKNavigationResponse,
                     didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload,
                      decideDestinationUsing response: URLResponse,
                      suggestedFilename: String,
                      completionHandler: @escaping (URL?) -> Void) {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            let destination = docs?.appendingPathComponent(suggestedFilename)
            // Hapus file lama dengan nama sama supaya unduhan tidak gagal.
            if let destination = destination {
                try? FileManager.default.removeItem(at: destination)
            }
            completionHandler(destination)
        }

        func downloadDidFinish(_ download: WKDownload) {
            // File tersimpan di folder Documents aplikasi (terlihat di app Files
            // karena UIFileSharingEnabled aktif). Beri tahu pengguna secukupnya.
            presentAlert(title: "Unduhan selesai",
                         message: "File tersimpan di folder Semoga Makmur pada aplikasi Files.",
                         actions: [UIAlertAction(title: "OK", style: .default)],
                         fallback: {})
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            presentAlert(title: "Unduhan gagal",
                         message: error.localizedDescription,
                         actions: [UIAlertAction(title: "OK", style: .default)],
                         fallback: {})
        }

        // MARK: - Bridge geolocation: pesan dari JS

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if message.name == "scanner" {
                handleScannerMessage()
                return
            }
            if message.name == "theme" {
                if let body = message.body as? [String: Any] {
                    handleThemeMessage(body)
                }
                return
            }
            guard message.name == "geolocation",
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String,
                  let id = (body["id"] as? NSNumber)?.intValue else {
                return
            }
            let options = body["options"] as? [String: Any] ?? [:]

            switch action {
            case "getCurrentPosition":
                handleGetCurrentPosition(id: id, options: options)
            case "watchPosition":
                handleWatchPosition(id: id, options: options)
            case "clearWatch":
                watchIds.remove(id)
                cancelTimeout(id: id)
                stopLocationUpdatesIfIdle()
            default:
                break
            }
        }

        private func handleGetCurrentPosition(id: Int, options: [String: Any]) {
            // Jawab dari cache bila masih cukup segar: hormati maximumAge
            // dari webapp bila diberikan; tanpa maximumAge, cache < 10 detik
            // dianggap segar supaya panggilan beruntun tidak memicu proses baru.
            if let cached = cachedLocation {
                let ageSeconds = Date().timeIntervalSince(cached.timestamp)
                let maximumAgeSeconds = (options["maximumAge"] as? NSNumber)
                    .map { $0.doubleValue / 1000.0 }
                let allowedAge = maximumAgeSeconds ?? 10
                if ageSeconds <= allowedAge {
                    resolveGeolocation(id: id, location: cached)
                    return
                }
            }
            pendingOneShotIds.append(id)
            scheduleTimeout(id: id, options: options)
            applyAccuracy(options: options)
            ensureLocationAuthorizationAndStart()
        }

        private func handleWatchPosition(id: Int, options: [String: Any]) {
            watchIds.insert(id)
            scheduleTimeout(id: id, options: options)
            applyAccuracy(options: options)
            // Kirim cache dulu bila ada supaya watch langsung dapat posisi,
            // pembaruan berikutnya menyusul dari CLLocationManager.
            if let cached = cachedLocation {
                resolveGeolocation(id: id, location: cached)
            }
            ensureLocationAuthorizationAndStart()
        }

        private func applyAccuracy(options: [String: Any]) {
            if (options["enableHighAccuracy"] as? NSNumber)?.boolValue == true {
                locationManager.desiredAccuracy = kCLLocationAccuracyBest
            }
        }

        /// Minta izin sekali (bila belum ditentukan), tolak dengan kode 1
        /// bila izin ditolak, atau mulai mengambil lokasi bila sudah diizinkan.
        private func ensureLocationAuthorizationAndStart() {
            switch locationManager.authorizationStatus {
            case .notDetermined:
                // Prompt sistem muncul sekali; hasilnya ditangani di
                // locationManagerDidChangeAuthorization.
                locationManager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                rejectAllGeolocation(code: 1,
                                     message: "Izin lokasi ditolak. Aktifkan di Pengaturan iPhone > Semoga Makmur > Lokasi.")
            case .authorizedWhenInUse, .authorizedAlways:
                startLocationUpdates()
            @unknown default:
                startLocationUpdates()
            }
        }

        private func startLocationUpdates() {
            // startUpdatingLocation melayani watch sekaligus permintaan
            // sekali-jalan yang sedang menunggu; dihentikan saat tidak ada
            // lagi yang membutuhkan.
            locationManager.startUpdatingLocation()
        }

        private func stopLocationUpdatesIfIdle() {
            if watchIds.isEmpty && pendingOneShotIds.isEmpty {
                locationManager.stopUpdatingLocation()
            }
        }

        private func resetGeolocationState() {
            pendingOneShotIds.removeAll()
            watchIds.removeAll()
            timeoutTimers.values.forEach { $0.invalidate() }
            timeoutTimers.removeAll()
            locationManager.stopUpdatingLocation()
            // cachedLocation sengaja dipertahankan antar halaman.
        }

        // MARK: Timeout permintaan lokasi

        private func scheduleTimeout(id: Int, options: [String: Any]) {
            cancelTimeout(id: id)
            // Hormati options.timeout (ms) dari webapp; tanpa itu pakai
            // 20 detik supaya callback tidak menggantung selamanya.
            let timeoutMs = (options["timeout"] as? NSNumber)?.doubleValue
            let seconds = timeoutMs.map { $0 / 1000.0 } ?? 20
            guard seconds > 0 else {
                // timeout 0 menurut spesifikasi: hanya boleh menjawab dari cache.
                if pendingOneShotIds.contains(id) {
                    pendingOneShotIds.removeAll { $0 == id }
                    rejectGeolocation(id: id, code: 3, message: "Waktu permintaan lokasi habis.")
                    stopLocationUpdatesIfIdle()
                }
                return
            }
            timeoutTimers[id] = Timer.scheduledTimer(withTimeInterval: seconds,
                                                     repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.timeoutTimers[id] = nil
                if self.pendingOneShotIds.contains(id) {
                    self.pendingOneShotIds.removeAll { $0 == id }
                    self.rejectGeolocation(id: id, code: 3,
                                           message: "Waktu permintaan lokasi habis.")
                } else if self.watchIds.contains(id), self.cachedLocation == nil {
                    // Watch yang belum pernah dapat posisi: laporkan timeout
                    // sekali, watch tetap berjalan untuk pembaruan berikutnya.
                    self.rejectGeolocation(id: id, code: 3,
                                           message: "Waktu permintaan lokasi habis.")
                }
                self.stopLocationUpdatesIfIdle()
            }
        }

        private func cancelTimeout(id: Int) {
            timeoutTimers[id]?.invalidate()
            timeoutTimers[id] = nil
        }

        // MARK: CLLocationManagerDelegate

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            guard !pendingOneShotIds.isEmpty || !watchIds.isEmpty else { return }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                startLocationUpdates()
            case .denied, .restricted:
                rejectAllGeolocation(code: 1,
                                     message: "Izin lokasi ditolak. Aktifkan di Pengaturan iPhone > Semoga Makmur > Lokasi.")
            case .notDetermined:
                break
            @unknown default:
                break
            }
        }

        func locationManager(_ manager: CLLocationManager,
                             didUpdateLocations locations: [CLLocation]) {
            guard let location = locations.last else { return }
            cachedLocation = location

            // Semua permintaan sekali-jalan yang menunggu dijawab sekali.
            let oneShotIds = pendingOneShotIds
            pendingOneShotIds.removeAll()
            for id in oneShotIds {
                cancelTimeout(id: id)
                resolveGeolocation(id: id, location: location)
            }
            // Watch menerima setiap pembaruan.
            for id in watchIds {
                cancelTimeout(id: id)
                resolveGeolocation(id: id, location: location)
            }
            stopLocationUpdatesIfIdle()
        }

        func locationManager(_ manager: CLLocationManager,
                             didFailWithError error: Error) {
            let clError = error as? CLError
            if clError?.code == .denied {
                rejectAllGeolocation(code: 1,
                                     message: "Izin lokasi ditolak. Aktifkan di Pengaturan iPhone > Semoga Makmur > Lokasi.")
                return
            }
            // Error sementara (mis. lokasi belum diketahui): bila ada cache,
            // jawab permintaan sekali-jalan dari cache; bila tidak, kode 2.
            // Watch dibiarkan berjalan, pembaruan berikutnya bisa berhasil.
            let oneShotIds = pendingOneShotIds
            pendingOneShotIds.removeAll()
            for id in oneShotIds {
                cancelTimeout(id: id)
                if let cached = cachedLocation {
                    resolveGeolocation(id: id, location: cached)
                } else {
                    rejectGeolocation(id: id, code: 2,
                                      message: "Lokasi tidak tersedia saat ini.")
                }
            }
            stopLocationUpdatesIfIdle()
        }

        // MARK: Mengirim hasil ke JS

        private func rejectAllGeolocation(code: Int, message: String) {
            let ids = pendingOneShotIds + Array(watchIds)
            pendingOneShotIds.removeAll()
            watchIds.removeAll()
            for id in ids {
                cancelTimeout(id: id)
                rejectGeolocation(id: id, code: code, message: message)
            }
            locationManager.stopUpdatingLocation()
        }

        private func resolveGeolocation(id: Int, location: CLLocation) {
            var data: [String: Any] = [
                "latitude": location.coordinate.latitude,
                "longitude": location.coordinate.longitude,
                "accuracy": max(location.horizontalAccuracy, 0),
                "timestamp": location.timestamp.timeIntervalSince1970 * 1000
            ]
            if location.verticalAccuracy >= 0 {
                data["altitude"] = location.altitude
                data["altitudeAccuracy"] = location.verticalAccuracy
            }
            if location.course >= 0 {
                data["heading"] = location.course
            }
            if location.speed >= 0 {
                data["speed"] = location.speed
            }
            guard let jsonData = try? JSONSerialization.data(withJSONObject: data),
                  let json = String(data: jsonData, encoding: .utf8) else {
                return
            }
            evaluateGeolocationJS("window.__semogaGeoResolve && window.__semogaGeoResolve(\(id), \(json));")
        }

        private func rejectGeolocation(id: Int, code: Int, message: String) {
            guard let jsonData = try? JSONSerialization.data(withJSONObject: [message]),
                  let jsonArray = String(data: jsonData, encoding: .utf8) else {
                return
            }
            // jsonArray berbentuk ["pesan"]; ambil isinya sebagai literal string JS yang aman.
            let messageLiteral = String(jsonArray.dropFirst().dropLast())
            evaluateGeolocationJS("window.__semogaGeoReject && window.__semogaGeoReject(\(id), \(code), \(messageLiteral));")
        }

        private func evaluateGeolocationJS(_ script: String) {
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(script, completionHandler: nil)
            }
        }
    }
}
