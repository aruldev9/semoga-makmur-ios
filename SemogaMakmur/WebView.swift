import SwiftUI
import WebKit
import UIKit
import CoreLocation
import AVFoundation
import MediaPlayer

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
/// Pegangan ke WKWebView yang sedang tampil, supaya header native bisa
/// meneruskan ketukan lonceng/avatar/logo ke elemen web yang sama.
final class WebViewController: ObservableObject {
    weak var webView: WKWebView?

    func headerTap(_ action: String) {
        let script = "window.__semogaHeaderTap && window.__semogaHeaderTap('\\(action)');"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(script, completionHandler: nil)
        }
    }

    /// Ketukan menu navbar bawah native diteruskan ke tautan
    /// navbar web yang sebenarnya menurut indeks + href menu itu
    /// (v1.1.30, dinamis per role v1.1.31 — tidak ada label tetap).
    func bottomBarTap(_ item: NativeBottomBarItem) {
        let payload: [Any] = [item.index, item.href]
        guard let data = try? JSONSerialization.data(
                withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        let literals = String(json.dropFirst().dropLast())
        let script = "window.__semogaBottomBarTap && " +
            "window.__semogaBottomBarTap(\(literals));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(script, completionHandler: nil)
        }
    }
}

struct WebView: UIViewRepresentable {
    let url: URL
    /// Dipanggil saat halaman utama gagal dimuat (server mati, alamat salah, dsb).
    var onLoadFailure: (Error) -> Void
    /// Dipanggil saat halaman berhasil dimuat, untuk menyembunyikan layar error.
    var onLoadSuccess: () -> Void
    /// Warna palette tetap untuk latar webview (v1.1.4), disamakan
    /// dengan strip status bar/header native supaya tidak ada kedip
    /// warna lain saat pindah halaman.
    var themeColor: UIColor
    /// Skema antarmuka yang harus dilihat webview (v1.1.43):
    /// pilihan manual webapp (light/dark) selalu menang, mode
    /// auto mengikuti sistem iPhone. Native hanya MENGIKUTI
    /// pilihan itu; deteksi halaman/strip tidak pernah
    /// menggerakkan prefers-color-scheme webapp. Environment
    /// colorScheme root hanya untuk ikon status bar native.
    var interfaceIsDark: Bool = false
    /// Dipanggil saat tema halaman berubah: mode gelap efektif,
    /// backdrop modal, warna header, dan preferensi webapp
    /// ("light" / "dark" / "auto" / nil bila tidak diketahui).
    var onThemeColor: (Bool, UIColor?, UIColor?, String?) -> Void
    /// Dipanggil saat keadaan header halaman terdeteksi/berubah
    /// (layout utama vs mobile khusus vs login, avatar, titik lonceng).
    var onHeaderState: (NativeHeaderState) -> Void
    /// Dipanggil saat keadaan navbar bawah terdeteksi/berubah
    /// (halaman punya navbar web atau tidak, daftar menu role
    /// yang sedang login, keyboard/scanner terbuka)
    /// (v1.1.30, dinamis v1.1.31).
    var onBottomBarState: (NativeBottomBarState) -> Void
    /// Diisi webview yang tampil untuk meneruskan ketukan header native.
    var controller: WebViewController

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoadFailure: onLoadFailure, onLoadSuccess: onLoadSuccess,
                    onThemeColor: onThemeColor, onHeaderState: onHeaderState,
                    onBottomBarState: onBottomBarState)
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = Self.makeConfiguredWebView(
            coordinator: context.coordinator,
            themeColor: themeColor,
            interfaceIsDark: interfaceIsDark)
        controller.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    private static let sharedProcessPool = WKProcessPool()

    /// Pabrik WKWebView berkonfigurasi penuh (semua bridge),
    /// dipakai pool keep-alive v1.1.59 untuk membuat satu
    /// webview per menu navbar yang dipertahankan hidup ala
    /// tab Shisen. Pemanggil yang memuat URL-nya.
    static func makeConfiguredWebView(
        coordinator: Coordinator,
        themeColor: UIColor,
        interfaceIsDark: Bool) -> WKWebView {
        // Cache HTTP besar (v1.1.44 & v1.1.62) untuk permintaan
        // URLSession native; cache halaman/aset WKWebView sendiri
        // hidup di WKWebsiteDataStore.default() di bawah dan
        // mengikuti header server, jadi HTML/data tidak basi.
        if URLCache.shared.memoryCapacity < 32 * 1024 * 1024 ||
           URLCache.shared.diskCapacity < 128 * 1024 * 1024 {
            URLCache.shared = URLCache(
                memoryCapacity: 32 * 1024 * 1024,
                diskCapacity: 128 * 1024 * 1024,
                diskPath: "wms-web-cache")
        }
        let config = WKWebViewConfiguration()
        // Satu process pool bersama antar semua halaman pool
        // (v1.1.62): berbagi proses WebContent, koneksi HTTP/2,
        // sesi TLS, dan cache memori aset agar pindah menu
        // secepat PWA tanpa overhead spawn proses baru.
        config.processPool = Self.sharedProcessPool
        // Cookie & sesi login persisten antar buka-tutup aplikasi.
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Selalu mode mobile seperti PWA di iPhone (v1.1.26): mode
        // recommended bisa memilih layout desktop di layar lebar
        // sehingga skala halaman (terutama login/PIN) beda dari PWA.
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        // Izinkan video inline (kalau webapp memakainya) tanpa memaksa fullscreen.
        config.allowsInlineMediaPlayback = true
        // Suara pendek webapp (beep POS/scan) tidak boleh memunculkan
        // kartu Now Playing di notch/Dynamic Island (v1.1.25).
        Self.quietNowPlaying()

        // User agent menyerupai Safari iPhone. UA default WKWebView tidak
        // mengandung token "Safari", sehingga pendeteksi iOS di webapp
        // masuk cabang berbeda dari Safari dan navbar jadi kedip/loncat
        // serta teks tidak pas. Dengan token ini webapp berperilaku
        // persis seperti dibuka di Safari.
        config.applicationNameForUserAgent =
            "Version/\(UIDevice.current.systemVersion) Mobile/15E148 Safari/604.1"

        // Bridge geolocation native + penjaga meta viewport.
        let userContentController = WKUserContentController()
        userContentController.add(coordinator, name: "geolocation")
        userContentController.add(coordinator, name: "scanner")
        userContentController.add(coordinator, name: "photoCamera")
        userContentController.add(coordinator, name: "theme")
        userContentController.add(coordinator, name: "header")
        userContentController.add(coordinator, name: "bottomBar")
        userContentController.add(coordinator, name: "bluetooth")
        userContentController.add(coordinator, name: "passkey")
        userContentController.add(coordinator, name: "nativeMap")
        userContentController.addUserScript(WKUserScript(
            source: Self.geolocationBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        userContentController.addUserScript(WKUserScript(
            source: Self.viewportGuardScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Pemuatan malas bridge berat (v1.1.57): loader kecil
        // dulu, lalu stub Bluetooth/passkey/peta; skrip penuhnya
        // disuntik saat dibutuhkan (lihat lazyBridgeLoaderScript).
        userContentController.addUserScript(WKUserScript(
            source: Self.lazyBridgeLoaderScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Polyfill Web Bluetooth untuk printer thermal kasir (v1.1.23).
        userContentController.addUserScript(WKUserScript(
            source: Self.bluetoothStubScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Suara senyap Now Playing (v1.1.25): audioSession ambient +
        // mediaSession dinetralkan. WAJIB sebelum scannerBridgeScript
        // supaya getUserMedia asli yang ditangkap scanner bridge
        // adalah pembungkus mikrofon di skrip ini (CCTV bermikrofon
        // beralih ke play-and-record, lalu kembali ambient).
        userContentController.addUserScript(WKUserScript(
            source: Self.quietAudioBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge scanner native dimuat malas (v1.1.58): skrip
        // penuhnya ±108 KB, terbesar dari semua bridge, dulu
        // di-parse di SETIAP halaman pada documentStart dan
        // membebani first paint pindah menu. Stub kecil di
        // bawah menjaga getUserMedia: panggilan video pertama
        // (scanner/foto/CCTV) memuat skrip penuh lalu
        // meneruskan panggilan ke sana; ketukan tombol
        // scan/kamera dan halaman yang memang punya tombol
        // scan memuatnya lebih awal saat idle, jadi ketukan
        // scan sungguhan tidak menunggu parse.
        userContentController.addUserScript(WKUserScript(
            source: Self.scannerStubScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge kamera dropship native: kontrak resmi webapp
        // InfiNativeDropshipCamera (v1.1.8, lihat
        // dropshipCameraBridgeScript).
        userContentController.addUserScript(WKUserScript(
            source: Self.dropshipCameraBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge mode tema: hanya terang/gelap; warna dari palette tetap native (v1.1.4).
        userContentController.addUserScript(WKUserScript(
            source: Self.themeBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge header native: deteksi layout halaman, sembunyikan
        // header web di layout utama, laporkan avatar/titik lonceng.
        userContentController.addUserScript(WKUserScript(
            source: Self.headerBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Navbar bawah native (v1.1.30, dinamis v1.1.31): deteksi
        // navbar web apa pun yang dirender untuk role yang sedang
        // login (beda role beda menu), sembunyikan, sesuaikan
        // padding bawah, laporkan daftar menu/keyboard/scanner
        // ke navbar kapsul native. Menggantikan indikator
        // menu bawah v1.1.4 dan perilaku keyboard v1.1.29.
        userContentController.addUserScript(WKUserScript(
            source: Self.nativeBottomBarScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Polyfill passkey/WebAuthn native Face ID (v1.1.27): toggle
        // "Login Biometrik" webapp yang sudah ada dibuat bekerja.
        userContentController.addUserScript(WKUserScript(
            source: Self.passkeyStubScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Peta native Apple Maps di atas kontainer Leaflet/OSM
        // webapp (v1.1.28, kunjungan/trip kurir/modul peta lain).
        userContentController.addUserScript(WKUserScript(
            source: Self.nativeMapStubScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Prefetch ringan halaman menu bawah saat idle (v1.1.3).
        userContentController.addUserScript(WKUserScript(
            source: Self.prefetchScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true))
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        // prefers-color-scheme webapp mengikuti pilihan manual
        // webapp, atau sistem pada mode auto (v1.1.43). Override
        // eksplisit ini mengisolasi webview dari colorScheme root
        // SwiftUI yang hanya mengatur ikon status bar native.
        applyInterfaceStyle(interfaceIsDark, to: webView)
        // Skala halaman persis 1 seperti PWA (v1.1.26), tidak ada
        // zoom bawaan yang membuat login/PIN terasa lebih luas.
        webView.pageZoom = 1.0
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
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
        coordinator.webView = webView
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        Self.applyThemeColor(themeColor, to: uiView)
        Self.applyInterfaceStyle(interfaceIsDark, to: uiView)
        // Muat ulang hanya bila alamat server berubah (dari layar pengaturan).
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            uiView.load(URLRequest(url: url))
        }
    }

    static func applyInterfaceStyle(_ interfaceIsDark: Bool,
                                    to webView: WKWebView) {
        let style: UIUserInterfaceStyle = interfaceIsDark ? .dark : .light
        if webView.overrideUserInterfaceStyle != style {
            webView.overrideUserInterfaceStyle = style
        }
        if webView.scrollView.overrideUserInterfaceStyle != style {
            webView.scrollView.overrideUserInterfaceStyle = style
        }
    }

    static func applyThemeColor(_ color: UIColor, to webView: WKWebView) {
        // updateUIView terpanggil tiap alpha backdrop berubah
        // selama fade sheet; jangan sentuh layer webview bila
        // warnanya sama (v1.1.53).
        if webView.backgroundColor == color &&
            webView.underPageBackgroundColor == color &&
            webView.scrollView.backgroundColor == color {
            return
        }
        webView.isOpaque = true
        webView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    /// Beep pendek webapp (scan/transaksi POS) memunculkan kartu
    /// Now Playing "Pusat Penjualan" lengkap dengan kontrol
    /// play/±10 detik di notch/Dynamic Island (laporan v1.1.24).
    /// Suara harus tetap bunyi, hanya tampilannya yang hilang.
    /// Sisi native: kategori sesi audio ambient (suara nonprimer,
    /// bercampur dengan audio aplikasi lain, tidak mengklaim slot
    /// Now Playing), info Now Playing dibersihkan, dan perintah
    /// remote dimatikan. Sisi web: quietAudioBridgeScript memasang
    /// navigator.audioSession.type = "ambient" — itulah yang
    /// mengatur kategori sesi proses web WKWebView. Sesi tidak
    /// diaktifkan paksa di sini; WebKit yang mengaktifkan saat
    /// suara benar-benar diputar, dan getUserMedia bermikrofon
    /// (CCTV Video Packing) beralih ke play-and-record lewat
    /// pembungkus di skrip tersebut.
    private static func quietNowPlaying() {
        try? AVAudioSession.sharedInstance().setCategory(
            .ambient, mode: .default, options: [.mixWithOthers])
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let commands = MPRemoteCommandCenter.shared()
        let allCommands: [MPRemoteCommand] = [
            commands.playCommand,
            commands.pauseCommand,
            commands.togglePlayPauseCommand,
            commands.nextTrackCommand,
            commands.previousTrackCommand,
            commands.seekForwardCommand,
            commands.seekBackwardCommand,
            commands.skipForwardCommand,
            commands.skipBackwardCommand,
            commands.changePlaybackPositionCommand
        ]
        for command in allCommands {
            command.isEnabled = false
        }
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

    /// Memastikan meta viewport sama seperti PWA (v1.1.26):
    /// width=device-width, initial-scale=1, viewport-fit=cover.
    /// Direktif lain webapp (maximum-scale, user-scalable, dsb)
    /// dipertahankan. Tanpa initial-scale=1/viewport-fit=cover,
    /// skala dan tinggi viewport login/PIN di wrapper beda dari
    /// PWA iPhone (terasa zoom/rasio mengecil). Pemeriksaan dijalankan saat
    /// DOMContentLoaded (head sudah ter-parse) supaya tidak menduplikasi
    /// meta yang sebenarnya sudah dipasang webapp — di documentStart head
    /// masih kosong sehingga meta webapp belum terlihat. Tanpa viewport
    /// yang benar, layout memakai lebar default 980px dan teks kekecilan.
    private static let viewportGuardScript = """
    (function () {
      // Sentuhan native iOS (v1.1.63): hilangkan callout tekan lama
      // ala Safari, tap highlight abu-abu web, dan seleksi teks tak
      // sengaja pada tombol/menu, sambil tetap menjaga input/form.
      function installNativeTouchStyle() {
        if (document.getElementById('semoga-native-touch-style')) { return; }
        var style = document.createElement('style');
        style.id = 'semoga-native-touch-style';
        style.textContent = [
          'html, body { -webkit-touch-callout: none !important; -webkit-tap-highlight-color: transparent !important; touch-action: manipulation; }',
          'a, button, [role="button"], nav, header, .btn, .nav-link, .card-header { -webkit-user-select: none !important; user-select: none !important; -webkit-touch-callout: none !important; -webkit-tap-highlight-color: transparent !important; }',
          'input, textarea, select, [contenteditable="true"] { -webkit-user-select: text !important; user-select: text !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(style);
      }
      installNativeTouchStyle();
      function fix() {
        installNativeTouchStyle();
        var m = document.querySelector('meta[name=\"viewport\"]');
        if (!m) {
          m = document.createElement('meta');
          m.name = 'viewport';
          m.content = 'width=device-width, initial-scale=1, viewport-fit=cover';
          (document.head || document.documentElement).appendChild(m);
          return;
        }
        var parts = (m.content || '').split(',');
        var out = [];
        var seen = {};
        for (var i = 0; i < parts.length; i++) {
          var kv = parts[i].split('=');
          var key = (kv[0] || '').trim().toLowerCase();
          if (!key) { continue; }
          seen[key] = true;
          if (key === 'width') { out.push('width=device-width'); }
          else if (key === 'initial-scale') { out.push('initial-scale=1'); }
          else if (key === 'viewport-fit') { out.push('viewport-fit=cover'); }
          else { out.push(parts[i].trim()); }
        }
        if (!seen['width']) { out.push('width=device-width'); }
        if (!seen['initial-scale']) { out.push('initial-scale=1'); }
        if (!seen['viewport-fit']) { out.push('viewport-fit=cover'); }
        var next = out.join(', ');
        if (next !== (m.content || '')) { m.content = next; }
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', fix);
      } else {
        fix();
      }
    })();
    """

    /// Suara webapp tanpa kartu Now Playing (v1.1.25). Beep pendek
    /// POS/scan lewat elemen <audio> membuat WebKit mendaftarkan
    /// halaman sebagai pemutar media: kartu Now Playing judul
    /// halaman ("Pusat Penjualan") + kontrol play/±10 detik muncul
    /// di notch/Dynamic Island dan tertinggal sesudah beep selesai.
    /// iOS memutuskan itu per sesi audio halaman, bukan per elemen:
    /// tipe sesi bawaan elemen media adalah "playback" (kelas
    /// musik/podcast, dapat slot Now Playing). Audio Session API
    /// (Safari 16.4+) menyatakan tipe sebenarnya: "ambient" untuk
    /// efek/beep — tetap bunyi, bercampur audio lain, tidak
    /// mengklaim Now Playing. Konsekuensi ambient: tunduk saklar
    /// senyap iPhone, sama seperti bunyi efek aplikasi lain.
    /// navigator.mediaSession sekalian dinetralkan (metadata null,
    /// handler kosong, playbackState "none", setter dijaga) supaya
    /// webapp tidak bisa memasang kartu lewat jalur itu.
    /// Pengecualian mikrofon: tipe ambient/output-saja membuat
    /// capture mikrofon ditolak/dihentikan, jadi getUserMedia yang
    /// meminta audio (CCTV Video Packing) beralih ke
    /// "play-and-record" selama track mikrofon hidup dan kembali
    /// ambient sesudah track berhenti/berakhir. Video pratinjau
    /// CCTV memakai srcObject dan tidak disentuh pembungkus play().
    /// Skrip ini disuntikkan SEBELUM scannerBridgeScript supaya
    /// getUserMedia asli yang ditangkap scanner bridge adalah
    /// pembungkus mikrofon ini.
    private static let quietAudioBridgeScript = """
    (function () {
      if (window.__semogaQuietAudioInstalled) { return; }
      window.__semogaQuietAudioInstalled = true;
      var micActive = 0;
      function setType(type) {
        try {
          if (navigator.audioSession) { navigator.audioSession.type = type; }
        } catch (e) {}
      }
      function ambient() {
        if (!micActive) { setType('ambient'); }
      }
      ambient();
      try {
        var ms = navigator.mediaSession;
        if (ms) {
          var actions = ['play', 'pause', 'seekbackward', 'seekforward',
            'previoustrack', 'nexttrack', 'skipad', 'stop', 'seekto',
            'togglemicrophone', 'togglecamera', 'hangup',
            'previousslide', 'nextslide', 'enterpictureinpicture'];
          actions.forEach(function (action) {
            try { ms.setActionHandler(action, null); } catch (e) {}
          });
          try { ms.metadata = null; } catch (e) {}
          try { ms.playbackState = 'none'; } catch (e) {}
          try {
            Object.defineProperty(ms, 'metadata', {
              configurable: true,
              get: function () { return null; },
              set: function () {}
            });
          } catch (e) {}
          try {
            Object.defineProperty(ms, 'playbackState', {
              configurable: true,
              get: function () { return 'none'; },
              set: function () {}
            });
          } catch (e) {}
          try { ms.setActionHandler = function () {}; } catch (e) {}
        }
      } catch (e) {}
      try {
        var proto = window.HTMLMediaElement && HTMLMediaElement.prototype;
        if (proto && proto.play && !proto.__semogaQuietPlay) {
          var originalPlay = proto.play;
          proto.play = function () {
            if (!this.srcObject) { ambient(); }
            return originalPlay.apply(this, arguments);
          };
          proto.__semogaQuietPlay = true;
        }
      } catch (e) {}
      try {
        var md = navigator.mediaDevices;
        if (md && md.getUserMedia && !md.__semogaQuietGum) {
          var originalGum = md.getUserMedia.bind(md);
          md.getUserMedia = function (constraints) {
            var wantsAudio = !!(constraints && constraints.audio);
            if (!wantsAudio) { return originalGum(constraints); }
            micActive += 1;
            setType('play-and-record');
            var released = false;
            function release() {
              if (released) { return; }
              released = true;
              micActive = Math.max(0, micActive - 1);
              ambient();
            }
            return originalGum(constraints).then(function (stream) {
              try {
                var tracks = stream.getAudioTracks
                  ? stream.getAudioTracks() : [];
                if (!tracks.length) { release(); return stream; }
                var remaining = tracks.length;
                tracks.forEach(function (track) {
                  var done = false;
                  function onEnd() {
                    if (done) { return; }
                    done = true;
                    remaining -= 1;
                    if (remaining <= 0) { release(); }
                  }
                  try { track.addEventListener('ended', onEnd); } catch (e) {}
                  try {
                    var originalStop = track.stop.bind(track);
                    track.stop = function () {
                      try { originalStop(); } finally { onEnd(); }
                    };
                  } catch (e) {}
                });
              } catch (e) { release(); }
              return stream;
            }, function (err) {
              release();
              throw err;
            });
          };
          md.__semogaQuietGum = true;
        }
      } catch (e) {}
    })();
    """

    /// Bridge kamera dropship native (v1.1.8). Webapp sudah punya
    /// kontrak kamera native untuk APK Android-nya di
    /// theme/js/mobile-sidebar-dropship.js: bila
    /// window.InfiNativeDropshipCamera.isAvailable() benar,
    /// goToCameraStep() tidak membuka kamera web sama sekali,
    /// melainkan memanggil takePhoto() dan hasil { webPath }
    /// diteruskan ke handleGlobalTakePhoto(nativeImage) yang
    /// menggambar watermark, menampilkan preview, dan tombol
    /// Simpan/Batal webapp sendiri. Jalur getUserMedia v1.1.7
    /// (substitusi drawImage + klik tombol jepret web) ternyata
    /// tidak kena di perangkat: habis jepret modal kamera web
    /// tampil hitam tanpa preview/Simpan-Batal. Kontrak resmi
    /// webapp ini jalur yang benar: modal kamera web tidak pernah
    /// dibuka, watermark/preview/simpan berjalan apa adanya.
    /// Batal kamera menolak promise dengan pesan "User cancelled"
    /// supaya webapp diam saja kembali ke form (regex batalnya).
    /// "Ambil Ulang" (gdRetakePhoto) di webapp membuka kamera web
    /// langsung tanpa cek bridge, jadi dibelokkan ke
    /// gdTakeNativePhoto() yang sama.
    private static let dropshipCameraBridgeScript = """
    (function () {
      if (window.InfiNativeDropshipCamera) { return; }
      var pending = null;
      var dropshipSuppressUntil = 0;
      window.__semogaDropshipPhotoResult = function (dataURL) {
        clearForcedDropshipClose();
        if (!pending) { return; }
        var p = pending; pending = null;
        p.resolve({ webPath: dataURL });
      };
      window.__semogaDropshipPhotoCancel = function () {
        if (!pending) { return; }
        var p = pending; pending = null;
        p.reject(new Error('User cancelled'));
      };
      // Panaskan kamera native lebih awal (v1.1.51): begitu form
      // Data Dropship tampil (tombol Kamera terlihat), sesi
      // AVCapture dikonfigurasi + dijalankan di latar belakang,
      // jadi ketukan Kamera tinggal menampilkan layar yang
      // sudah hidup — tanpa jeda konfigurasi sesi. Sekali per
      // kemunculan form; native mengabaikan prewarm dobel dan
      // membuangnya bila tidak dipakai.
      var prewarmSentFor = null;
      function sendPrewarm(facing) {
        try {
          window.webkit.messageHandlers.photoCamera.postMessage(
            { action: 'prewarm', facing: facing || 'environment' });
        } catch (e) {}
      }
      function isCameraButton(b) {
        if (!b || !b.textContent) { return false; }
        var label = b.textContent.replace(/\\s+/g, ' ').trim();
        return label === 'Kamera' || label === 'Ambil Foto' ||
          label === 'Ambil Foto Selfie di Toko' ||
          /selfie/i.test(label);
      }
      function maybePrewarmCamera(root) {
        // Hanya periksa node yang baru muncul (v1.1.55), bukan
        // menyapu semua button/a + getBoundingClientRect tiap
        // mutasi DOM — sapuan lama itu sendiri membuat halaman
        // terasa berat. Tanpa root (pemeriksaan awal) baru
        // pindai dokumen sekali.
        var scope = root && root.querySelectorAll ? root : document;
        var buttons = scope.querySelectorAll('button, a');
        for (var i = 0; i < buttons.length; i++) {
          var b = buttons[i];
          if (!isCameraButton(b)) { continue; }
          var rect = b.getBoundingClientRect
            ? b.getBoundingClientRect() : null;
          if (!rect || rect.width <= 0 || rect.height <= 0 ||
              rect.bottom <= 0 || rect.top >= window.innerHeight) {
            continue;
          }
          if (prewarmSentFor === b) { return; }
          prewarmSentFor = b;
          sendPrewarm(/selfie/i.test(b.textContent || '')
            ? 'user' : 'environment');
          return;
        }
      }
      try {
        new MutationObserver(function (mutations) {
          for (var i = 0; i < mutations.length; i++) {
            var added = mutations[i].addedNodes || [];
            for (var j = 0; j < added.length; j++) {
              var node = added[j];
              if (node.nodeType !== 1) { continue; }
              if (isCameraButton(node)) {
                maybePrewarmCamera(node.parentElement || document);
                return;
              }
              if (node.querySelector &&
                  node.querySelector('button, a')) {
                maybePrewarmCamera(node);
                return;
              }
            }
          }
        }).observe(document.documentElement,
            { childList: true, subtree: true });
      } catch (e) {}
      // Panaskan sejak jari menyentuh tombol kamera (sebelum
      // klik membuka kamera): konfigurasi sesi berjalan
      // selama animasi form/modal web, presentasi tinggal
      // menampilkan preview hidup.
      document.addEventListener('pointerdown', function (e) {
        var t = e && e.target;
        var btn = t && t.closest ? t.closest('button, a') : null;
        if (btn && isCameraButton(btn)) {
          sendPrewarm(/selfie/i.test(btn.textContent || '')
            ? 'user' : 'environment');
        }
      }, true);
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', function () {
          maybePrewarmCamera(document);
        });
      } else {
        maybePrewarmCamera(document);
      }
      window.InfiNativeDropshipCamera = Object.freeze({
        isAvailable: function () { return true; },
        takePhoto: function () {
          if (pending && pending.promise) { return pending.promise; }
          // Sesi foto baru (v1.1.46): penekanan sesudah X dicabut
          // supaya preview berikutnya boleh tampil; sembunyi
          // paksa baru dilepas saat hasil foto tiba.
          dropshipSuppressUntil = 0;
          var promise = new Promise(function (resolve, reject) {
            pending = { resolve: resolve, reject: reject, promise: null };
            try {
              window.webkit.messageHandlers.photoCamera.postMessage(
                { action: 'open', facing: 'environment', dropship: true });
            } catch (e) {
              pending = null;
              reject(e);
            }
          });
          if (pending) { pending.promise = promise; }
          return promise;
        }
      });
      // gdRetakePhoto didefinisikan script sidebar webapp setelah
      // bridge ini dan bisa terdefinisi ulang saat navigasi
      // fragment. v1.1.9: perangkap setter supaya definisi ulang
      // langsung terbungkus (celah interval 700 ms membuat Ambil
      // Ulang kadang membuka kamera web/tidak merespons), plus
      // interval sebagai cadangan. Setiap ketukan Ambil Ulang
      // membuka kamera foto native; bila gdTakeNativePhoto belum
      // ada, tunggu sebentar lalu coba lagi, jangan jatuh ke
      // kamera web. Batal dari kamera native menolak promise
      // "User cancelled" dan pending dibersihkan, jadi ketukan
      // berikutnya selalu bisa membuka lagi.
      var retakeOriginal = null;
      function wrapRetake(fn) {
        if (typeof fn !== 'function' || fn.__semogaWrapped) { return fn; }
        var wrapped = function () {
          var tries = 0;
          (function attempt() {
            if (typeof window.gdTakeNativePhoto === 'function') {
              window.gdTakeNativePhoto();
            } else if (tries < 10) {
              tries += 1;
              setTimeout(attempt, 150);
            } else {
              fn();
            }
          })();
        };
        wrapped.__semogaWrapped = true;
        wrapped.__semogaOriginal = fn;
        return wrapped;
      }
      try {
        Object.defineProperty(window, 'gdRetakePhoto', {
          configurable: true,
          enumerable: true,
          get: function () { return retakeOriginal; },
          set: function (fn) { retakeOriginal = wrapRetake(fn); }
        });
      } catch (e) { /* interval di bawah tetap menjaga */ }
      setInterval(function () {
        if (document.hidden) { return; }
        var fn = window.gdRetakePhoto;
        if (typeof fn === 'function' && !fn.__semogaWrapped) {
          window.gdRetakePhoto = wrapRetake(fn);
        }
      }, 700);
      // v1.1.9: popup hasil foto webapp tidak punya tombol close
      // dan tidak hilang saat pindah menu. Bridge menyuntik tombol
      // X di pojok popup preview (Hasil Foto / Ambil Ulang+Simpan)
      // dan menutup popup + modal form/kamera dropship bersih
      // (backdrop hilang, scroll pulih) saat menu bawah diketuk
      // atau halaman berpindah. Scanner/CCTV tidak disentuh.
      function dropshipPopupRoot(el) {
        var node = el;
        for (var i = 0; i < 8 && node && node !== document.body; i += 1) {
          var cls = (node.className && node.className.toString()) || '';
          if (/modal|popup|sheet|dialog|overlay/i.test(cls) ||
              node.getAttribute('role') === 'dialog') { return node; }
          node = node.parentElement;
        }
        return el;
      }
      // v1.1.46: X tampil tapi diklik tidak menutup. Penyebabnya
      // penutupan lama hanya menyembunyikan elemen ber-class
      // modal/popup/sheet/fixed/inset-0; kartu Hasil Foto custom
      // webapp tidak kena selector itu, jadi tidak ada yang
      // disembunyikan. Sekarang root preview dicari dari tombol
      // Ambil Ulang + judul Hasil Foto (leluhur bersama terbesar
      // yang bukan halaman/navbar), fungsi tutup webapp dicoba
      // dulu, lalu root + wadah dropship dikenal disembunyikan
      // paksa display:none !important. Sesudah X, penekanan
      // dijaga sebentar: bila webapp menampilkan ulang preview
      // (render ulang state), disembunyikan lagi; sesi foto
      // berikutnya (takePhoto/hasil foto) mencabutnya.
      function previewParts() {
        var retake = null;
        document.querySelectorAll('button, a').forEach(function (b) {
          if ((b.textContent || '').trim() === 'Ambil Ulang') { retake = b; }
        });
        var titleEl = null;
        document.querySelectorAll('h1, h2, h3, h4, h5, div, span, p')
          .forEach(function (el) {
            if (!titleEl && el.children.length === 0 &&
                (el.textContent || '').trim() === 'Hasil Foto') {
              titleEl = el;
            }
          });
        return { retake: retake, titleEl: titleEl };
      }
      function previewRoot() {
        var parts = previewParts();
        if (!parts.retake) { return null; }
        var chain = [];
        var node = parts.retake;
        for (var i = 0; i < 12 && node && node !== document.body; i += 1) {
          chain.push(node);
          node = node.parentElement;
        }
        var modalish = null;
        var largest = null;
        chain.forEach(function (el) {
          if (parts.titleEl && !el.contains(parts.titleEl)) { return; }
          if (el.querySelector &&
              el.querySelector('nav.mobile-bottom-nav')) { return; }
          var clsId = ((el.className && el.className.toString()) || '') +
            ' ' + (el.id || '');
          if (/modal|popup|sheet|dialog|overlay|fixed|inset-0|dropship/i
              .test(clsId) ||
              el.getAttribute('role') === 'dialog') { modalish = el; }
          if ((el.textContent || '').indexOf('Riwayat Dropship') === -1) {
            largest = el;
          }
        });
        return modalish || largest || chain[0] || null;
      }
      function forceHideDropship(node) {
        if (!node || node === document.body ||
            node === document.documentElement) { return false; }
        if (node.querySelector &&
            node.querySelector('nav.mobile-bottom-nav')) { return false; }
        node.setAttribute('data-semoga-dropship-closed', '1');
        node.style.setProperty('display', 'none', 'important');
        node.classList.remove('show', 'open', 'active');
        node.setAttribute('aria-hidden', 'true');
        return true;
      }
      function clearForcedDropshipClose() {
        dropshipSuppressUntil = 0;
        document.querySelectorAll('[data-semoga-dropship-closed]')
          .forEach(function (node) {
            node.removeAttribute('data-semoga-dropship-closed');
            node.style.removeProperty('display');
            node.removeAttribute('aria-hidden');
          });
      }
      function enforceDropshipClosed() {
        if (Date.now() > dropshipSuppressUntil) { return; }
        document.querySelectorAll('[data-semoga-dropship-closed]')
          .forEach(function (node) {
            node.style.setProperty('display', 'none', 'important');
          });
        var root = previewRoot();
        if (root) { forceHideDropship(root); }
      }
      function closeDropshipPopups() {
        dropshipSuppressUntil = Date.now() + 15000;
        var closed = false;
        var root = previewRoot();
        // Fungsi tutup webapp sendiri didahulukan bila ada.
        ['gdCloseDropship', 'closeGlobalDropship', 'gdCloseModal',
         'closeDropshipModal', 'hideGlobalDropship', 'gdClosePreview',
         'gdCancelPhoto'].forEach(function (name) {
          try {
            if (typeof window[name] === 'function') { window[name](); }
          } catch (e) {}
        });
        if (root) {
          root.querySelectorAll(
            '[data-bs-dismiss], [data-dismiss]').forEach(function (b) {
            if (!b.getAttribute('data-semoga-preview-close')) {
              try { b.click(); } catch (e) {}
            }
          });
          if (forceHideDropship(root)) { closed = true; }
        }
        ['global_dropship_modal', 'gd_step_preview',
         'global-dropship-modal'].forEach(function (id) {
          var el = document.getElementById(id);
          if (el && forceHideDropship(el)) { closed = true; }
        });
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"], .popup, .sheet, .fixed, ' +
          '[class*="inset-0"], [id*="dropship"], [class*="dropship"]');
        candidates.forEach(function (node) {
          var text = node.textContent || '';
          if (/Hasil Foto|Data Dropship|Ambil Ulang/.test(text) &&
              forceHideDropship(node)) {
            closed = true;
          }
        });
        document.querySelectorAll(
          '.modal-backdrop, .backdrop, .overlay-backdrop').forEach(
          function (node) { node.remove(); });
        document.body.classList.remove('modal-open');
        document.body.style.overflow = '';
        document.documentElement.style.overflow = '';
        // Webapp bisa menampilkan ulang sesaat sesudah ditutup
        // (render ulang); jaga tetap tertutup selama penekanan.
        [50, 300, 1000].forEach(function (ms) {
          setTimeout(enforceDropshipClosed, ms);
        });
        return closed;
      }
      window.__semogaCloseDropshipPopups = closeDropshipPopups;
      var lastPreviewCloseAt = 0;
      function handlePreviewClose(event) {
        if (event) {
          event.preventDefault();
          event.stopPropagation();
        }
        var now = Date.now();
        if (now - lastPreviewCloseAt < 350) { return; }
        lastPreviewCloseAt = now;
        closeDropshipPopups();
      }
      // Delegasi capture (v1.1.46): walau handler tombol tertelan
      // lapisan popup atau tombol diganti render ulang webapp,
      // ketukan pada X tetap menutup.
      ['pointerdown', 'click'].forEach(function (type) {
        document.addEventListener(type, function (event) {
          var t = event.target;
          if (t && t.closest &&
              t.closest('[data-semoga-preview-close]')) {
            handlePreviewClose(event);
          }
        }, true);
      });
      function injectPreviewClose() {
        if (Date.now() < dropshipSuppressUntil) {
          enforceDropshipClosed();
          return;
        }
        var buttons = document.querySelectorAll('button, a');
        var retake = null;
        buttons.forEach(function (b) {
          if ((b.textContent || '').trim() === 'Ambil Ulang') { retake = b; }
        });
        if (!retake) { return; }
        // Root popup = leluhur bersama tombol Ambil Ulang dan judul
        // "Hasil Foto". dropshipPopupRoot berhenti di container
        // modal pertama (footer tombol), yang tidak memuat judul,
        // jadi naik terus sampai judul ikut di dalamnya.
        var titleEl = null;
        document.querySelectorAll('h1, h2, h3, h4, h5, div, span, p')
          .forEach(function (el) {
            if (!titleEl && el.children.length === 0 &&
                (el.textContent || '').trim() === 'Hasil Foto') {
              titleEl = el;
            }
          });
        var root = dropshipPopupRoot(retake);
        if (titleEl) {
          var node = retake;
          for (var i = 0; i < 10 && node && node !== document.body; i += 1) {
            if (node.contains && node.contains(titleEl)) { root = node; break; }
            node = node.parentElement;
          }
        }
        if (!root) { return; }
        // Webapp sudah punya close sendiri: jangan dobel.
        var hasClose = false;
        root.querySelectorAll('button, a').forEach(function (b) {
          if (b.getAttribute('data-semoga-preview-close')) { return; }
          var label = (b.getAttribute('aria-label') || b.textContent || '').trim();
          if (/^(x|\\u00D7|tutup|close)$/i.test(label)) { hasClose = true; }
        });
        if (hasClose) { return; }
        // v1.1.14: anchor X ke baris judul "Hasil Foto", BUKAN ke
        // root hasil dropshipPopupRoot. Root itu container modal
        // pertama yang cocok class-nya saat naik dari tombol Ambil
        // Ulang, dan di perangkat ternyata yang kena container
        // footer tombolnya sendiri, jadi top:10px jatuh menimpa
        // tombol Ambil Ulang di bawah popup. Baris judul selalu di
        // atas popup; X dipasang absolut di pojok kanan baris itu.
        var title = (titleEl && root.contains(titleEl)) ? titleEl : null;
        var anchor = title ? (title.parentElement || title) : null;
        if (!anchor || anchor === root || anchor.contains(retake)) {
          // Tanpa judul yang bisa dipercaya: pakai popup utuh hanya
          // bila tingginya jauh melebihi baris tombol; footer pendek
          // tidak pernah jadi anchor.
          anchor = (root.getBoundingClientRect().height > 240) ? root : null;
        }
        if (!anchor) { return; }
        var existing = document.querySelector('[data-semoga-preview-close]');
        if (existing) {
          var er = existing.getBoundingClientRect();
          if (existing.parentElement === anchor && er.width > 0 &&
              er.height > 0 &&
              getComputedStyle(existing).display !== 'none' &&
              getComputedStyle(existing).visibility !== 'hidden') {
            return;
          }
          existing.remove();
        }
        var closeBtn = document.createElement('button');
        closeBtn.type = 'button';
        closeBtn.textContent = '\\u00D7';
        closeBtn.setAttribute('data-semoga-preview-close', '1');
        closeBtn.setAttribute('aria-label', 'Tutup hasil foto');
        closeBtn.style.cssText = 'position:absolute;right:10px;' +
          (anchor === root
            ? 'top:10px;'
            : 'top:50%;transform:translateY(-50%);') +
          'width:48px;height:48px;border-radius:24px;border:none;' +
          'background:rgba(0,0,0,0.08);color:inherit;font-size:24px;' +
          'line-height:48px;text-align:center;z-index:2147483647;' +
          'pointer-events:auto;touch-action:manipulation;' +
          '-webkit-tap-highlight-color:transparent;' +
          'cursor:pointer;padding:0;';
        if (getComputedStyle(anchor).position === 'static') {
          anchor.style.position = 'relative';
        }
        if (title && anchor !== root) {
          anchor.style.paddingRight = '56px';
          anchor.style.minHeight = '48px';
        }
        // v1.1.46: bukan sekali-pakai. Guard lama membuat klik
        // pertama yang gagal menutup mematikan semua klik X
        // berikutnya. Debounce pendek saja; menutup itu
        // idempoten dan klik ulang selalu boleh mencoba lagi.
        closeBtn.addEventListener('pointerdown', handlePreviewClose);
        closeBtn.addEventListener('click', handlePreviewClose);
        closeBtn.addEventListener('touchend', handlePreviewClose);
        anchor.appendChild(closeBtn);
      }
      // v1.1.44: gerbang .modal.show/[role=dialog] lama membuat
      // X tidak pernah keluar di popup Hasil Foto custom yang
      // bukan modal Bootstrap. injectPreviewClose sendiri sudah
      // berhenti cepat bila tombol Ambil Ulang tidak ada.
      var injectTimer = null;
      function scheduleInject() {
        if (injectTimer) { return; }
        injectTimer = setTimeout(function () {
          injectTimer = null;
          injectPreviewClose();
        }, 350);
      }
      // Interval pengaman diperjarang (v1.1.57): pemindaian
      // semua button/a tiap detik di semua halaman membebani
      // main thread (termasuk heartbeat POS). Popup hasil
      // foto selalu muncul lewat mutasi DOM, jadi observer
      // di bawah jalur utamanya; interval 5 detik hanya
      // jaring pengaman terakhir.
      setInterval(function () {
        if (!document.hidden) { scheduleInject(); }
      }, 5000);
      try {
        new MutationObserver(function (mutations) {
          // Hanya mutasi yang membawa teks pratinjau foto
          // yang memicu pemindaian; mutasi lain (tabel,
          // timer, heartbeat) diabaikan.
          for (var i = 0; i < mutations.length; i++) {
            var added = mutations[i].addedNodes;
            for (var j = 0; j < added.length; j++) {
              var node = added[j];
              if (node.nodeType !== 1) { continue; }
              var text = node.textContent || '';
              if (text.indexOf('Ambil Ulang') >= 0 ||
                  text.indexOf('Hasil Foto') >= 0) {
                scheduleInject();
                return;
              }
            }
          }
        }).observe(document.documentElement,
          { childList: true, subtree: true });
      } catch (e) {}
      document.addEventListener('click', function (event) {
        var target = event.target;
        var link = target.closest ? target.closest('a, button') : null;
        if (!link) { return; }
        // Ketukan di dalam popup (Ambil Ulang/Simpan/X) bukan pindah menu.
        if (link.closest && link.closest('.modal, [role="dialog"]')) { return; }
        var label = (link.textContent || '').trim();
        var href = link.getAttribute('href') || '';
        // Membuka dropship lagi sesudah X (v1.1.46): cabut
        // sembunyi paksa supaya form/preview berikutnya tampil.
        if (label === '+' || label === 'Kamera' ||
            link.getAttribute('data-nav') === 'dropship') {
          clearForcedDropshipClose();
          return;
        }
        if (/^(Home|Absen|Scan|Dropship|Resi)$/.test(label) ||
            /\\/(dashboard|attendance|scanout|picking|resi)/.test(href)) {
          closeDropshipPopups();
        }
      }, true);
      window.addEventListener('popstate', closeDropshipPopups);
      window.addEventListener('hashchange', closeDropshipPopups);
    })();
    """

    /// Bridge scanner native. Membungkus navigator.mediaDevices.getUserMedia:
    /// permintaan video HANYA dalam konteks scanner terverifikasi (halaman
    /// /scanout, /picking/mobile_scan, /picking/scan, modal scanner yang
    /// terdeteksi cirinya — termasuk judul generik "Scanner <nama modul>"
    /// seperti "Scanner Daftar Barang" di semua menu — atau tombol
    /// Scan Resi/Scanner yang baru
    /// diketuk) yang dialihkan ke scanner native AVFoundation (pesan
    /// "scanner" ke native); promise getUserMedia ditahan selama scanner
    /// native tampil. Di luar konteks itu adalah konteks FOTO (modul
    /// kunjungan, bukti dropship, dan sejenisnya): permintaan video
    /// dialihkan ke kamera foto native full-screen (pesan "photoCamera"
    /// ke native, AVCapturePhotoOutput kualitas penuh), BUKAN scanner
    /// barcode dan bukan kamera web. Hasil jepretan dikembalikan ke
    /// webapp lewat stream canvas berisi foto native bila
    /// canvas.captureStream didukung (handler jepret webapp berjalan
    /// apa adanya), atau injeksi langsung data URL ke input
    /// tersembunyi/preview webapp bila tidak (WKWebView umumnya tidak
    /// mendukung captureStream; di WKWebView hasil foto dimasukkan
    /// lewat handler jepret webapp sendiri dengan substitusi
    /// drawImage(video) -> foto native, supaya watermark/preview
    /// webapp tetap jalan). Pengecualian total (v1.1.7): modul CCTV
    /// Video Packing di /scanout (video kontinu + scanner resi
    /// bawaan + rekaman otomatis) tidak dialihkan ke scanner/foto
    /// native dan modalnya tidak disembunyikan; getUserMedia
    /// diteruskan ke implementasi asli webview.
    /// Modal/preview kamera web disembunyikan
    /// selama sesi foto, jadi pengguna hanya melihat kamera native.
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
    /// Bridge berat dimuat malas (v1.1.57): Bluetooth (±13 KB),
    /// passkey (±10 KB), dan peta native (±49 KB) dulu di-parse
    /// di SETIAP halaman pada documentStart, padahal hanya
    /// dipakai di POS/profil/halaman peta. Sekarang yang
    /// dipasang di documentStart hanya stub kecil yang menjaga
    /// permukaan API yang dicek webapp (navigator.bluetooth,
    /// PublicKeyCredential + credentials.create/get publicKey,
    /// penangkap window.L/window.maplibregl + kontainer peta);
    /// skrip penuhnya disuntik native sekali saat benar-benar
    /// dibutuhkan (pesan {action: "__load"}), lalu panggilan
    /// aslinya diteruskan ke implementasi penuh. Pindah menu
    /// biasa tidak lagi membayar parse ±71 KB JS itu.
    private static let lazyBridgeLoaderScript = """
    (function () {
      if (window.__semogaLazyLoad) { return; }
      var pending = {};
      window.__semogaLazyLoad = function (name) {
        if (pending[name]) { return pending[name]; }
        pending[name] = new Promise(function (resolve) {
          window['__semogaLazyReady_' + name] = function () {
            resolve(true);
          };
          try {
            window.webkit.messageHandlers[name].postMessage(
              { action: '__load' });
          } catch (e) { resolve(false); }
          setTimeout(function () { resolve(false); }, 5000);
        });
        return pending[name];
      };
    })();
    """

    private static let bluetoothStubScript = """
    (function () {
      if (window.__semogaBluetoothInstalled ||
          window.__semogaBluetoothStub) { return; }
      window.__semogaBluetoothStub = true;
      function load() {
        return window.__semogaLazyLoad('bluetooth').then(function () {
          var real = navigator.bluetooth;
          if (!real || real.__semogaStub) {
            throw new Error('Bridge Bluetooth native tidak tersedia.');
          }
          return real;
        });
      }
      var stub = {
        __semogaStub: true,
        getAvailability: function () {
          return load().then(function (r) {
            return r.getAvailability();
          });
        },
        getDevices: function () {
          return load().then(function (r) { return r.getDevices(); });
        },
        requestDevice: function (options) {
          return load().then(function (r) {
            return r.requestDevice(options);
          });
        },
        addEventListener: function () {},
        removeEventListener: function () {}
      };
      try {
        Object.defineProperty(navigator, 'bluetooth', {
          value: stub, configurable: true
        });
      } catch (e) {
        try { navigator.bluetooth = stub; } catch (e2) {}
      }
    })();
    """

    private static let passkeyStubScript = """
    (function () {
      if (window.__semogaPasskeyInstalled ||
          window.__semogaPasskeyStub) { return; }
      window.__semogaPasskeyStub = true;
      if (!window.PublicKeyCredential) {
        window.PublicKeyCredential =
          function PublicKeyCredential() {};
      }
      window.PublicKeyCredential
        .isUserVerifyingPlatformAuthenticatorAvailable =
        function () { return Promise.resolve(true); };
      window.PublicKeyCredential
        .isConditionalMediationAvailable =
        function () { return Promise.resolve(false); };
      if (!navigator.credentials) {
        try {
          Object.defineProperty(navigator, 'credentials', {
            value: {}, configurable: true
          });
        } catch (e) {}
      }
      var originalCreate = navigator.credentials.create
        ? navigator.credentials.create.bind(navigator.credentials)
        : null;
      var originalGet = navigator.credentials.get
        ? navigator.credentials.get.bind(navigator.credentials)
        : null;
      function load() {
        return window.__semogaLazyLoad('passkey');
      }
      navigator.credentials.create = function (options) {
        if (options && options.publicKey) {
          return load().then(function () {
            return navigator.credentials.create(options);
          });
        }
        if (originalCreate) { return originalCreate(options); }
        return Promise.reject(new Error(
          'Jenis kredensial ini tidak didukung.'));
      };
      navigator.credentials.get = function (options) {
        if (options && options.publicKey) {
          if (options.mediation === 'conditional') {
            return Promise.resolve(null);
          }
          return load().then(function () {
            return navigator.credentials.get(options);
          });
        }
        if (originalGet) { return originalGet(options); }
        return Promise.reject(new Error(
          'Jenis kredensial ini tidak didukung.'));
      };
    })();
    """

    /// Stub peta: menangkap window.L/window.maplibregl sejak
    /// documentStart (konstruktor Map/Marker dibungkus pencatat
    /// kecil) dan kontainer peta di DOM, lalu meminta skrip
    /// peta penuh. Instance yang terlanjur dibuat sebelum
    /// skrip penuh tiba dicatat di __semogaMapPending dan
    /// didaftarkan skrip penuh saat ia jalan, jadi marker/
    /// pusat/zoom tidak hilang karena pemuatan malas ini.
    private static let nativeMapStubScript = """
    (function () {
      if (window.__semogaNativeMapInstalled ||
          window.__semogaNativeMapStub) { return; }
      window.__semogaNativeMapStub = true;
      var pending = window.__semogaMapPending =
        { maps: [], markers: [] };
      var loadRequested = false;
      function load() {
        if (loadRequested) { return; }
        loadRequested = true;
        window.__semogaLazyLoad('nativeMap');
      }
      function wrapLeaflet(L) {
        if (!L || typeof L.map !== 'function' ||
            L.__semogaMapStubWrapped) { return L; }
        try {
          Object.defineProperty(L, '__semogaMapStubWrapped',
            { value: true, configurable: true });
        } catch (e) { L.__semogaMapStubWrapped = true; }
        var originalMap = L.map;
        L.map = function () {
          var map = originalMap.apply(this, arguments);
          try {
            var target = arguments[0];
            var el = typeof target === 'string'
              ? document.getElementById(target) : target;
            if (!el && map && map.getContainer) {
              el = map.getContainer();
            }
            if (el) {
              pending.maps.push(
                { el: el, map: map, kind: 'leaflet' });
            }
          } catch (e) {}
          load();
          return map;
        };
        return L;
      }
      function wrapMapLibre(gl) {
        if (!gl || typeof gl.Map !== 'function' ||
            gl.__semogaMapStubWrapped) { return gl; }
        try {
          Object.defineProperty(gl, '__semogaMapStubWrapped',
            { value: true, configurable: true });
        } catch (e) { gl.__semogaMapStubWrapped = true; }
        var OriginalMap = gl.Map;
        function WrappedMap(options) {
          var map = new OriginalMap(options);
          try {
            var el = map.getContainer ? map.getContainer() : null;
            if (!el && options && options.container) {
              el = typeof options.container === 'string'
                ? document.getElementById(options.container)
                : options.container;
            }
            if (el) {
              pending.maps.push(
                { el: el, map: map, kind: 'maplibre' });
            }
          } catch (e) {}
          load();
          return map;
        }
        WrappedMap.prototype = OriginalMap.prototype;
        Object.keys(OriginalMap).forEach(function (key) {
          WrappedMap[key] = OriginalMap[key];
        });
        gl.Map = WrappedMap;
        if (typeof gl.Marker === 'function') {
          var OriginalMarker = gl.Marker;
          function WrappedMarker(options) {
            var marker = new OriginalMarker(options);
            try {
              var element = marker.getElement
                ? marker.getElement()
                : (options && options.element) || null;
              pending.markers.push(
                { marker: marker, element: element });
              if (pending.markers.length > 500) {
                pending.markers.splice(0,
                  pending.markers.length - 500);
              }
            } catch (e) {}
            return marker;
          }
          WrappedMarker.prototype = OriginalMarker.prototype;
          Object.keys(OriginalMarker).forEach(function (key) {
            WrappedMarker[key] = OriginalMarker[key];
          });
          gl.Marker = WrappedMarker;
        }
        return gl;
      }
      var currentL = window.L;
      if (currentL) { wrapLeaflet(currentL); load(); }
      try {
        Object.defineProperty(window, 'L', {
          configurable: true, enumerable: true,
          get: function () { return currentL; },
          set: function (value) {
            currentL = wrapLeaflet(value);
            if (value) { load(); }
          }
        });
      } catch (e) {}
      var currentGL = window.maplibregl;
      if (currentGL) { wrapMapLibre(currentGL); load(); }
      try {
        Object.defineProperty(window, 'maplibregl', {
          configurable: true, enumerable: true,
          get: function () { return currentGL; },
          set: function (value) {
            currentGL = wrapMapLibre(value);
            if (value) { load(); }
          }
        });
      } catch (e) {}
      var MAP_SELECTOR = '.leaflet-container, .maplibregl-map, ' +
        '#sales-map, #liveMap, #trip-map, ' +
        'iframe[src*="openstreetmap"]';
      function checkDom() {
        try {
          if (document.querySelector(MAP_SELECTOR)) { load(); }
        } catch (e) {}
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', checkDom);
      } else {
        checkDom();
      }
      window.addEventListener('load', checkDom);
      try {
        new MutationObserver(function (mutations) {
          if (loadRequested) { return; }
          for (var i = 0; i < mutations.length; i++) {
            var added = mutations[i].addedNodes;
            for (var j = 0; j < added.length; j++) {
              var node = added[j];
              if (node.nodeType !== 1) { continue; }
              var cls = (node.className &&
                node.className.toString()) || '';
              if (cls.indexOf('leaflet-container') >= 0 ||
                  cls.indexOf('maplibregl-map') >= 0 ||
                  node.id === 'sales-map' ||
                  node.id === 'liveMap' ||
                  node.id === 'trip-map') {
                load();
                return;
              }
              if (node.querySelector &&
                  node.querySelector(MAP_SELECTOR)) {
                load();
                return;
              }
            }
          }
        }).observe(document.documentElement,
          { childList: true, subtree: true });
      } catch (e) {}
    })();
    """

    /// Polyfill Web Bluetooth (v1.1.23): WKWebView tidak punya
    /// navigator.bluetooth, jadi POS tidak bisa menyambung printer
    /// thermal Bluetooth (RPP02N) dari iOS. Polyfill ini meniru
    /// requestDevice/getDevices/gatt.connect/getPrimaryService(s)/
    /// getCharacteristic(s)/readValue/writeValue(+With/Without
    /// Response)/startNotifications dan meneruskannya ke bridge
    /// CoreBluetooth native (NativeBluetoothPrinter.swift) lewat
    /// WKScriptMessageHandler "bluetooth". Filter service/nama dari
    /// webapp diteruskan apa adanya (generik, tidak menghardcode
    /// UUID printer tertentu).
    private static let bluetoothBridgeScript = """
    (function () {
      if (window.__semogaBluetoothInstalled) { return; }
      window.__semogaBluetoothInstalled = true;
      var nextId = 1;
      var pending = {};
      var devicesById = {};

      function post(msg) {
        window.webkit.messageHandlers.bluetooth.postMessage(msg);
      }
      function callNative(action, fields) {
        return new Promise(function (resolve, reject) {
          var id = nextId++;
          pending[id] = { resolve: resolve, reject: reject };
          var msg = { action: action, id: id };
          if (fields) {
            for (var key in fields) { msg[key] = fields[key]; }
          }
          try { post(msg); } catch (e) {
            delete pending[id];
            reject(makeError('NotSupportedError',
              'Bridge Bluetooth native tidak tersedia.'));
          }
        });
      }
      function makeError(name, message) {
        var error = new Error(message || name);
        error.name = name;
        return error;
      }
      window.__semogaBtResolve = function (id, result) {
        var entry = pending[id];
        if (!entry) { return; }
        delete pending[id];
        entry.resolve(result || {});
      };
      window.__semogaBtReject = function (id, payload) {
        var entry = pending[id];
        if (!entry) { return; }
        delete pending[id];
        entry.reject(makeError(
          (payload && payload.name) || 'NetworkError',
          (payload && payload.message) || 'Bluetooth gagal.'));
      };
      window.__semogaBtDisconnected = function (payload) {
        var device = payload && devicesById[payload.id];
        if (!device) { return; }
        device.gatt.connected = false;
        device.gatt._services = null;
        device.dispatchEvent(new Event('gattserverdisconnected'));
      };
      window.__semogaBtNotify = function (payload) {
        var device = payload && devicesById[payload.id];
        if (!device || !device.gatt._services) { return; }
        var service = findService(device, payload.service);
        var characteristic = service &&
          findCharacteristic(service, payload.characteristic);
        if (!characteristic) { return; }
        characteristic.value = base64ToDataView(payload.data || '');
        characteristic.dispatchEvent(
          new Event('characteristicvaluechanged'));
      };

      // UUID Web Bluetooth: angka 16/32-bit, string pendek, nama
      // standar, atau UUID penuh -> UUID penuh huruf kecil.
      var STANDARD_NAMES = {
        'generic_access': '00001800-0000-1000-8000-00805f9b34fb',
        'generic_attribute': '00001801-0000-1000-8000-00805f9b34fb',
        'device_information': '0000180a-0000-1000-8000-00805f9b34fb',
        'battery_service': '0000180f-0000-1000-8000-00805f9b34fb'
      };
      function normalizeUUID(value) {
        if (typeof value === 'number') {
          var hex = value.toString(16);
          while (hex.length < 8) { hex = '0' + hex; }
          return hex + '-0000-1000-8000-00805f9b34fb';
        }
        var text = String(value).toLowerCase();
        if (STANDARD_NAMES[text]) { return STANDARD_NAMES[text]; }
        if (text.length === 4 || text.length === 8) {
          var padded = text;
          while (padded.length < 8) { padded = '0' + padded; }
          return padded + '-0000-1000-8000-00805f9b34fb';
        }
        return text;
      }
      function bytesToBase64(bytes) {
        var binary = '';
        var chunk = 8192;
        for (var i = 0; i < bytes.length; i += chunk) {
          binary += String.fromCharCode.apply(null,
            bytes.subarray(i, Math.min(i + chunk, bytes.length)));
        }
        return btoa(binary);
      }
      function dataToBase64(data) {
        var bytes;
        if (data instanceof ArrayBuffer) {
          bytes = new Uint8Array(data);
        } else if (ArrayBuffer.isView(data)) {
          bytes = new Uint8Array(data.buffer, data.byteOffset,
            data.byteLength);
        } else {
          throw makeError('TypeError', 'Data tulis Bluetooth tidak valid.');
        }
        return bytesToBase64(bytes);
      }
      function base64ToDataView(base64) {
        var binary = atob(base64 || '');
        var bytes = new Uint8Array(binary.length);
        for (var i = 0; i < binary.length; i++) {
          bytes[i] = binary.charCodeAt(i);
        }
        return new DataView(bytes.buffer);
      }

      function findService(device, uuid) {
        var services = device.gatt._services || [];
        for (var i = 0; i < services.length; i++) {
          if (services[i].uuid === normalizeUUID(uuid)) {
            return services[i];
          }
        }
        return null;
      }
      function findCharacteristic(service, uuid) {
        var characteristics = service._characteristics || [];
        for (var i = 0; i < characteristics.length; i++) {
          if (characteristics[i].uuid === normalizeUUID(uuid)) {
            return characteristics[i];
          }
        }
        return null;
      }

      class BluetoothRemoteGATTCharacteristic extends EventTarget {
        constructor(device, service, info) {
          super();
          this.device = device;
          this.service = service;
          this.uuid = info.uuid;
          this.properties = info.properties || {};
          this.value = null;
        }
      }
      BluetoothRemoteGATTCharacteristic.prototype.readValue = function () {
        var self = this;
        return callNative('readValue', {
          deviceId: this.device.id,
          service: this.service.uuid,
          characteristic: this.uuid
        }).then(function (result) {
          self.value = base64ToDataView(result.data || '');
          return self.value;
        });
      };
      BluetoothRemoteGATTCharacteristic.prototype._write =
        function (data, withoutResponse) {
          return callNative('writeValue', {
            deviceId: this.device.id,
            service: this.service.uuid,
            characteristic: this.uuid,
            data: dataToBase64(data),
            withoutResponse: !!withoutResponse
          }).then(function () { return undefined; });
        };
      BluetoothRemoteGATTCharacteristic.prototype.writeValue =
        function (data) {
          // writeValue lama: dengan respons bila didukung, selain itu
          // tanpa respons (printer thermal umumnya hanya yang kedua).
          var without = !this.properties.write &&
            !!this.properties.writeWithoutResponse;
          return this._write(data, without);
        };
      BluetoothRemoteGATTCharacteristic.prototype.writeValueWithResponse =
        function (data) { return this._write(data, false); };
      BluetoothRemoteGATTCharacteristic.prototype.writeValueWithoutResponse =
        function (data) { return this._write(data, true); };
      BluetoothRemoteGATTCharacteristic.prototype.startNotifications =
        function () {
          var self = this;
          return callNative('startNotifications', {
            deviceId: this.device.id,
            service: this.service.uuid,
            characteristic: this.uuid
          }).then(function () { return self; });
        };
      BluetoothRemoteGATTCharacteristic.prototype.stopNotifications =
        function () {
          var self = this;
          return callNative('stopNotifications', {
            deviceId: this.device.id,
            service: this.service.uuid,
            characteristic: this.uuid
          }).then(function () { return self; });
        };

      class BluetoothRemoteGATTService extends EventTarget {
        constructor(device, info) {
          super();
          this.device = device;
          this.uuid = info.uuid;
          this.isPrimary = true;
          var self = this;
          this._characteristics = (info.characteristics || []).map(
            function (charInfo) {
              return new BluetoothRemoteGATTCharacteristic(
                device, self, charInfo);
            });
        }
      }
      BluetoothRemoteGATTService.prototype.getCharacteristic =
        function (uuid) {
          var characteristic = findCharacteristic(this, uuid);
          if (!characteristic) {
            return Promise.reject(makeError('NotFoundError',
              'Karakteristik tidak ditemukan: ' + uuid));
          }
          return Promise.resolve(characteristic);
        };
      BluetoothRemoteGATTService.prototype.getCharacteristics =
        function (uuid) {
          if (uuid === undefined) {
            return Promise.resolve(this._characteristics.slice());
          }
          var characteristic = findCharacteristic(this, uuid);
          return Promise.resolve(
            characteristic ? [characteristic] : []);
        };

      function BluetoothRemoteGATTServer(device) {
        this.device = device;
        this.connected = false;
        this._services = null;
      }
      BluetoothRemoteGATTServer.prototype.connect = function () {
        var self = this;
        if (this.connected && this._services) {
          return Promise.resolve(this);
        }
        return callNative('connect', { deviceId: this.device.id })
          .then(function (result) {
            self.connected = true;
            if (result.name) { self.device.name = result.name; }
            self._services = (result.services || []).map(
              function (info) {
                return new BluetoothRemoteGATTService(self.device, info);
              });
            return self;
          });
      };
      BluetoothRemoteGATTServer.prototype.disconnect = function () {
        this.connected = false;
        this._services = null;
        callNative('disconnect', { deviceId: this.device.id })
          .catch(function () {});
      };
      BluetoothRemoteGATTServer.prototype.getPrimaryService =
        function (uuid) {
          var service = findService(this.device, uuid);
          if (!service) {
            return Promise.reject(makeError('NotFoundError',
              'Service tidak ditemukan: ' + uuid));
          }
          return Promise.resolve(service);
        };
      BluetoothRemoteGATTServer.prototype.getPrimaryServices =
        function (uuid) {
          if (uuid === undefined) {
            return Promise.resolve((this._services || []).slice());
          }
          var service = findService(this.device, uuid);
          return Promise.resolve(service ? [service] : []);
        };

      class BluetoothDevice extends EventTarget {
        constructor(id, name) {
          super();
          this.id = id;
          this.name = name || '';
          this.gatt = new BluetoothRemoteGATTServer(this);
          devicesById[id] = this;
        }
      }
      BluetoothDevice.prototype.watchAdvertisements = function () {
        return Promise.resolve();
      };
      BluetoothDevice.prototype.unwatchAdvertisements = function () {};
      BluetoothDevice.prototype.forget = function () {
        return Promise.resolve();
      };

      function deviceFor(id, name) {
        var existing = devicesById[id];
        if (existing) {
          if (name) { existing.name = name; }
          return existing;
        }
        return new BluetoothDevice(id, name);
      }

      var bluetooth = {
        getAvailability: function () {
          return callNative('getAvailability', {}).then(function (result) {
            return !!result.available;
          });
        },
        getDevices: function () {
          return callNative('getDevices', {}).then(function (result) {
            return (result.devices || []).map(function (info) {
              return deviceFor(info.id, info.name);
            });
          });
        },
        requestDevice: function (options) {
          options = options || {};
          var services = [];
          var names = [];
          var namePrefixes = [];
          function collect(list) {
            (list || []).forEach(function (uuid) {
              var normalized = normalizeUUID(uuid);
              if (services.indexOf(normalized) === -1) {
                services.push(normalized);
              }
            });
          }
          (options.filters || []).forEach(function (filter) {
            collect(filter.services);
            if (filter.name) { names.push(filter.name); }
            if (filter.namePrefix) { namePrefixes.push(filter.namePrefix); }
          });
          collect(options.optionalServices);
          return callNative('requestDevice', {
            services: services,
            names: names,
            namePrefixes: namePrefixes,
            acceptAllDevices: !!options.acceptAllDevices
          }).then(function (result) {
            return deviceFor(result.id, result.name);
          });
        }
      };

      try {
        Object.defineProperty(navigator, 'bluetooth', {
          value: bluetooth, configurable: true
        });
      } catch (e) {
        try { navigator.bluetooth = bluetooth; } catch (e2) {}
      }
    })();
    """

    /// Stub scanner (v1.1.58): lihat komentar pemuatan malas
    /// di makeUIView. Urutan penting: stub dipasang SESUDAH
    /// quietAudioBridgeScript (pembungkus mikrofon CCTV) dan
    /// skrip penuh scanner menangkap stub ini sebagai
    /// "original"-nya; jalur passthrough skrip penuh
    /// (CCTV/foto web) memanggil stub, yang sesudah skrip
    /// penuh terpasang meneruskan langsung ke getUserMedia
    /// asli (pembungkus quiet audio), tanpa putaran.
    private static let scannerStubScript = """
    (function () {
      if (window.__semogaScannerInstalled ||
          window.__semogaScannerStub) { return; }
      window.__semogaScannerStub = true;
      if (!navigator.mediaDevices) {
        try { navigator.mediaDevices = {}; } catch (e) { return; }
      }
      var real = navigator.mediaDevices.getUserMedia
        ? navigator.mediaDevices.getUserMedia
            .bind(navigator.mediaDevices)
        : null;
      function load() {
        return window.__semogaLazyLoad('scanner');
      }
      navigator.mediaDevices.getUserMedia = function (constraints) {
        var wantsVideo = !!(constraints && constraints.video);
        if (!wantsVideo || window.__semogaScannerInstalled) {
          if (real) { return real(constraints); }
          return Promise.reject(new Error(
            'getUserMedia tidak tersedia.'));
        }
        return load().then(function () {
          return navigator.mediaDevices.getUserMedia(constraints);
        });
      };
      // Muat lebih awal begitu jari menyentuh tombol yang
      // mungkin membuka scanner/kamera, supaya parse skrip
      // penuh berjalan selama modal web dibuka, bukan
      // sesudah getUserMedia dipanggil.
      document.addEventListener('pointerdown', function (e) {
        if (window.__semogaScannerInstalled) { return; }
        var t = e && e.target;
        var btn = t && t.closest ? t.closest('button, a') : null;
        if (!btn) { return; }
        var label = ((btn.textContent || '') + ' ' +
          (btn.getAttribute('aria-label') || '') + ' ' +
          (btn.className && btn.className.toString() || ''));
        if (/scan|barcode|kamera|camera|selfie|cctv/i.test(label)) {
          load();
        }
      }, true);
      // Halaman yang memang punya tombol scan/kamera: muat
      // saat idle sesudah DOM siap, di luar jalur first
      // paint pindah menu. Halaman tanpa tombol itu tidak
      // pernah membayar parse-nya.
      function idleLoadIfNeeded() {
        if (window.__semogaScannerInstalled) { return; }
        var buttons = document.querySelectorAll('button, a');
        for (var i = 0; i < buttons.length; i++) {
          var label = (buttons[i].textContent || '') + ' ' +
            (buttons[i].getAttribute('aria-label') || '');
          if (/scan|barcode/i.test(label)) { load(); return; }
        }
      }
      function scheduleIdle() {
        if (window.requestIdleCallback) {
          window.requestIdleCallback(idleLoadIfNeeded,
            { timeout: 2000 });
        } else {
          setTimeout(idleLoadIfNeeded, 800);
        }
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', scheduleIdle);
      } else {
        scheduleIdle();
      }
    })();
    """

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
      // Dedupe sesi scanner (v1.1.2): satu sesi pada satu waktu, panggilan
      // berikutnya bergabung; pemicu ulang sesaat setelah hasil/batal
      // ditolak tanpa membuka scanner lagi. Scan beruntun yang sah tetap
      // bisa setelah jendela abaikan lewat.
      var sessionActive = false;
      // Waktu sesi native dibuka + apakah native sudah mengakui
      // scanner benar-benar tampil (v1.1.19). Ketukan pengguna yang
      // sampai ke webview membuktikan scanner native TIDAK menutupi
      // layar; bila sessionActive masih true padahal sesi sudah
      // lama dibuka, flag itu nyangkut (callback batal/hasil tidak
      // sampai) dan buka-ulang tidak boleh ditahan olehnya.
      var sessionOpenedAt = 0;
      var sessionAcked = false;
      var suppressUntil = 0;
      // Waktu sesi scanner terakhir selesai (hasil/batal). Ketukan
      // pengguna SESUDAH waktu ini = buka-ulang eksplisit yang
      // tidak boleh ditelan suppress, walau tombol ikonnya tidak
      // terdeteksi sebagai tombol scan (Daftar Barang v1.1.15).
      var lastScanFinishAt = 0;
      // Klik programatik bridge sendiri (tombol tutup modal, OK
      // hasil) tidak boleh tercatat sebagai ketukan pengguna:
      // kalau tercatat, pemicu ulang otomatis webapp sesudah
      // batal/hasil terlihat seperti buka-ulang eksplisit dan
      // lolos suppress.
      var bridgeProgrammaticClick = false;
      function bridgeClick(el) {
        bridgeProgrammaticClick = true;
        try { el.click(); } catch (e) {}
        bridgeProgrammaticClick = false;
      }
      // Ketukan tombol scan terakhir (v1.1.6): sinyal konteks scanner
      // untuk getUserMedia yang dipanggil sesaat setelah tombol Scan
      // Resi/Scanner/Buka Scanner diketuk, sebelum modal scanner
      // sempat muncul di DOM.
      var lastScanTapAt = 0;
      // Ketukan tombol CCTV Video Packing terakhir (v1.1.7): konteks
      // pengecualian total, lihat isCctvContext di bawah.
      var lastCctvTapAt = 0;
      // Ketukan tombol selfie/absensi terakhir (v1.1.14): modul
      // Selfie Keberangkatan/Kepulangan sempat menampilkan modal
      // kamera web hitam, jadi konteksnya ditegaskan eksplisit
      // sebagai foto native kamera depan.
      var lastSelfieTapAt = 0;
      // Keadaan visual sesi (v1.1.3): selama scanner native aktif, modal
      // scanner web disembunyikan berlapis dan agresif. Di perangkat,
      // modal web ternyata masih terlihat menutupi scanner native:
      // deteksi lama bergantung pada .modal/[role="dialog"], textbox
      // manual, dan judul h1-h5 — modal custom dalam keadaan error
      // kamera ("Aktifkan Kamera / Kamera tidak dapat dibuka") bisa
      // tidak punya textbox manual, judulnya di div biasa, dan
      // containernya bukan .modal Bootstrap, sehingga lolos semua.
      // Sekarang: CSS blanket selama class sesi aktif + penandaan JS
      // elemen overlay fixed yang berciri scanner + observer/interval
      // hanya selama sesi.
      var visualSession = false;
      var sweepTimer = null;
      var modalObserver = null;
      var cleanupTimer = null;
      // Generasi penjaga cleanup batal (v1.1.18): penjaga 150 ms
      // sesudah X tidak boleh memaksa sembunyi modal sesi berikutnya
      // bila pengguna membuka scanner lagi dengan cepat sebelum
      // webapp sempat memanggil getUserMedia (sessionActive masih
      // false saat itu). Ketukan scan baru menaikkan generasi ini.
      var cancelGuardGeneration = 0;
      // Generasi sesi visual: cleanup sesi lama (timer tutup modal
      // sesudah hasil/batal) tidak boleh menyentuh sesi scanner baru
      // yang dibuka cepat sesudahnya (buka-ulang beruntun).
      var visualGeneration = 0;
      // Sinyal sesi scanner native untuk bridge navbar (v1.1.34):
      // class webapp scanner-active/infi-native-scanner-active
      // bisa tertinggal sesudah sesi selesai dan menyembunyikan
      // navbar (mobile-sidebar-main.css display:none !important),
      // jadi bridge navbar perlu tahu apakah sesi scanner NATIVE
      // benar-benar masih aktif, bukan menebak dari class itu.
      try {
        Object.defineProperty(window, '__semogaScannerSessionActive', {
          configurable: true,
          get: function () { return !!(sessionActive || visualSession); }
        });
      } catch (e) {}
      // Sapuan observer dibatasi: MutationObserver subtree di halaman
      // ber-DOM besar (Daftar Barang) bisa menembak berkali-kali dan
      // tiap sapuan memindai modal/video + getComputedStyle anak
      // body — itu membuat ketukan terasa macet selama sesi/cleanup.
      var lastSweepAt = 0;
      var sweepQueued = false;
      function sweepScannerOverlaysThrottled() {
        var now = Date.now();
        if (now - lastSweepAt >= 100) {
          lastSweepAt = now;
          sweepScannerOverlays();
          return;
        }
        if (sweepQueued) { return; }
        sweepQueued = true;
        setTimeout(function () {
          sweepQueued = false;
          if (visualSession) {
            lastSweepAt = Date.now();
            sweepScannerOverlays();
          }
        }, 100);
      }

      function makeError(name, message) {
        try { return new DOMException(message, name); }
        catch (e) { var err = new Error(message); err.name = name; return err; }
      }
      function rejectList(list, name, message) {
        list.forEach(function (p) { p.reject(makeError(name, message)); });
      }
      function rejectAll(name, message) {
        var list = pending; pending = [];
        rejectList(list, name, message);
      }

      // --- CSS blanket penyembunyi modal scanner web ---
      // Hanya berlaku selama class semoga-native-scanning aktif (sesi
      // scanner native), jadi modal non-scanner di luar sesi tidak
      // tersentuh. Targetnya luas: modal/backdrop Bootstrap, elemen
      // ber-class/id scanner, dan elemen yang ditandai JS
      // (semoga-scanner-hidden). visibility (bukan display:none)
      // supaya textbox + tombol OK modal tetap bisa dipakai sebagai
      // jalur handler injeksi hasil.
      function installScannerHideStyle() {
        if (document.getElementById('semoga-scanner-hide-style')) { return; }
        var hide = '{ visibility: hidden !important; opacity: 0 !important; pointer-events: none !important; }';
        var style = document.createElement('style');
        style.id = 'semoga-scanner-hide-style';
        style.textContent =
          '.semoga-scanner-hidden ' + hide +
          'html.semoga-native-scanning .modal, ' +
          'html.semoga-native-scanning .modal-backdrop, ' +
          'html.semoga-native-scanning [role="dialog"], ' +
          'html.semoga-native-scanning [class*="scanner" i], ' +
          'html.semoga-native-scanning [id*="scanner" i], ' +
          'html.semoga-native-scanning [class*="scan-modal" i], ' +
          'html.semoga-native-scanning [id*="scan-modal" i], ' +
          'body.semoga-native-scanning .modal, ' +
          'body.semoga-native-scanning .modal-backdrop, ' +
          'body.semoga-native-scanning [role="dialog"], ' +
          'body.semoga-native-scanning [class*="scanner" i], ' +
          'body.semoga-native-scanning [id*="scanner" i] ' + hide +
          // Selama kamera foto native aktif, modal kamera web (mis.
          // modal kamera dropship) juga tidak boleh terlihat.
          'html.semoga-native-photo .modal, ' +
          'html.semoga-native-photo .modal-backdrop, ' +
          'html.semoga-native-photo [role="dialog"], ' +
          'body.semoga-native-photo .modal, ' +
          'body.semoga-native-photo .modal-backdrop, ' +
          'body.semoga-native-photo [role="dialog"] ' + hide +
          // Pengecualian CCTV Video Packing (v1.1.7): modalnya tidak
          // pernah disembunyikan blanket sesi mana pun.
          '.semoga-cctv-exempt, .semoga-cctv-exempt * ' +
          '{ visibility: visible !important; opacity: 1 !important; ' +
          'pointer-events: auto !important; }' +
          // Pengecualian chrome halaman (v1.1.20): header/nav tidak
          // pernah disembunyikan blanket sesi scanner. Di Susun Rak
          // dan Stock Opname header mobile memuat tombol scan,
          // sehingga blanket [class*="scanner"] dan penandaan JS
          // ikut menyembunyikan header -> header kedip saat scanner
          // dibuka dan ketukan header jatuh ke tombol scan di
          // bawahnya (kamera kebuka sendiri).
          'html.semoga-native-scanning .semoga-chrome-exempt, ' +
          'html.semoga-native-scanning .semoga-chrome-exempt *, ' +
          '.semoga-chrome-exempt, .semoga-chrome-exempt * ' +
          '{ visibility: visible !important; opacity: 1 !important; ' +
          'pointer-events: auto !important; }' +
          // TAPI pengecualian chrome tidak pernah berlaku di dalam
          // modal scanner (v1.1.22): header modal "Scanner Daftar
          // Barang" adalah <header>/top-bar di dalam modal, dulu
          // ikut ditandai chrome-exempt sehingga aturan visible di
          // atas mengalahkan penyembunyian modal dan modal web
          // tampil lagi ("Menghubungkan kamera..."). Aturan ini
          // paling akhir + paling spesifik: apa pun di dalam
          // elemen bertanda scanner-hidden selalu sembunyi.
          'html.semoga-native-scanning .semoga-scanner-hidden, ' +
          'html.semoga-native-scanning .semoga-scanner-hidden *, ' +
          '.semoga-scanner-hidden, .semoga-scanner-hidden * ' + hide;
        (document.head || document.documentElement).appendChild(style);
      }
      // Pasang sedini mungkin supaya CSS siap sebelum modal dibuat.
      installScannerHideStyle();

      var SCANNER_TEXTS = ['Scanner Scan Out', 'Scanner Barcode',
        'Scanner Daftar Barang',
        'Aktifkan Kamera', 'Izinkan & Mulai Scanner',
        'Kamera barcode tidak dapat dibuka',
        'Kamera tidak dapat dibuka', 'Kamera Nonaktif'];
      // Placeholder textbox manual berbeda per modul (audit
      // v1.1.21): penerimaan/retur/transfer memakai redaksi lain
      // dari Daftar Barang/scanout. Pencocokan tidak peka huruf
      // besar/kecil supaya varian redaksi tetap tertangkap.
      var MANUAL_PLACEHOLDERS = ['ketik nomor resi', 'ketik barcode',
        'ketik kode barang', 'masukkan barcode', 'scan / ketik',
        'ketik sku', 'ketik no. resi', 'ketik no resi'];
      // Judul modal scanner berbeda per modul (v1.1.17): Daftar
      // Barang memakai "Scanner Daftar Barang", bukan "Scanner
      // Barcode"/"Scanner Scan Out", dan menu lain kemungkinan
      // memakai pola yang sama ("Scanner <nama modul>"). Karena
      // judulnya tidak dikenal, modal webnya tidak tertandai
      // sembunyi/tertutup bersih dan native scanner terasa
      // nyangkut. Deteksinya generik untuk semua menu: kata
      // "Scanner" diikuti nama modul apa pun. Dua pengecualian
      // tetap kamera asli dan dijaga konteksnya masing-masing:
      // CCTV Video Packing (frasa "Scanner otomatis merekam" di
      // modalnya bukan judul scanner) dan WhatsApp Scan QR
      // (dijaga isWhatsAppScanPage sebelum konteks scanner).
      var SCANNER_TITLE_PATTERN =
        /(^|[^a-z0-9])scanner\\s+(?!otomatis\\b|whatsapp\\b)[a-z0-9]/i;
      function hasScannerTitleText(text) {
        var normalized = String(text || '').replace(/\\s+/g, ' ');
        return normalized.indexOf('Scanner Daftar Barang') !== -1 ||
          SCANNER_TITLE_PATTERN.test(normalized);
      }

      function hasScannerText(el) {
        var text = (el && el.textContent) || '';
        if (hasScannerTitleText(text)) { return true; }
        for (var i = 0; i < SCANNER_TEXTS.length; i++) {
          if (text.indexOf(SCANNER_TEXTS[i]) !== -1) { return true; }
        }
        return false;
      }
      function manualInputIn(root) {
        if (!root || !root.querySelectorAll) { return null; }
        var inputs = root.querySelectorAll('input');
        for (var i = 0; i < inputs.length; i++) {
          var ph = (inputs[i].getAttribute('placeholder') || '')
            .toLowerCase();
          for (var j = 0; j < MANUAL_PLACEHOLDERS.length; j++) {
            if (ph.indexOf(MANUAL_PLACEHOLDERS[j]) !== -1) { return inputs[i]; }
          }
        }
        return null;
      }
      // --- Pengecualian CCTV Video Packing (v1.1.7) ---
      // Tombol "CCTV Video Packing (Kamera Full & Scanner)" di header
      // /scanout membuka modal fullscreen "Video Packing": kamera
      // video kontinu gaya CCTV, scanner resi bawaan di kamera yang
      // sama, rekaman mulai otomatis saat resi terdeteksi, unggah ke
      // Telegram. Karena halamannya /scanout, bridge lama
      // memperlakukannya sebagai konteks scanner dan
      // menyembunyikan/membelokkan kameranya -> blank hitam. Konteks
      // ini dikecualikan total dari scanner native, kamera foto
      // native, dan penyembunyian modal.
      var CCTV_TEXTS = ['Video Packing',
        'Scanner otomatis merekam',
        'Ketik no. resi manual'];
      function hasCctvText(el) {
        var text = (el && el.textContent) || '';
        for (var i = 0; i < CCTV_TEXTS.length; i++) {
          if (text.indexOf(CCTV_TEXTS[i]) !== -1) { return true; }
        }
        // Overlay CCTV: STANDBY + PACKER bersamaan di satu overlay.
        return text.indexOf('STANDBY') !== -1 &&
               text.indexOf('PACKER') !== -1;
      }
      function isCctvElement(el) {
        if (!el) { return false; }
        if (el.classList && el.classList.contains('semoga-cctv-exempt')) {
          return true;
        }
        var node = el;
        while (node && node !== document.body &&
               node !== document.documentElement) {
          if (node.classList &&
              node.classList.contains('semoga-cctv-exempt')) {
            return true;
          }
          if ((node.classList && (node.classList.contains('modal') ||
               node.getAttribute('role') === 'dialog')) &&
              hasCctvText(node)) {
            return true;
          }
          node = node.parentElement;
        }
        return hasCctvText(el) &&
          !!(el.querySelector && el.querySelector('video'));
      }
      function cctvModalPresent() {
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"], .semoga-cctv-exempt');
        for (var i = 0; i < candidates.length; i++) {
          if (hasCctvText(candidates[i]) &&
              modalStillOpen(candidates[i])) {
            if (candidates[i].classList &&
                !candidates[i].classList.contains('semoga-cctv-exempt')) {
              candidates[i].classList.add('semoga-cctv-exempt');
            }
            return true;
          }
        }
        return false;
      }
      function isCctvContext() {
        if (cctvModalPresent()) { return true; }
        // Tombol CCTV baru diketuk: modal mungkin belum dibuat saat
        // getUserMedia dipanggil. Ketukan Scan Resi membersihkan
        // penanda ini, jadi scanner biasa sesudahnya tetap native.
        return !!(lastCctvTapAt && Date.now() - lastCctvTapAt < 10000);
      }
      // Akar modal scanner (v1.1.22): modal custom fullscreen
      // "Scanner Daftar Barang" memuat <header>/top-bar sendiri
      // (judul + ikon ganti kamera + X). Sejak pengecualian chrome
      // v1.1.20, header di dalam modal itu ikut dianggap chrome
      // halaman: containsChrome(modal) true sehingga tagHidden/
      // forceHideModal menolak menyembunyikan modal custom (bukan
      // class .modal), overlayOf berhenti sebelum akar modal, dan
      // markChromeExempt menandai header modal sebagai
      // chrome-exempt (visible !important). Hasilnya modal web
      // tampil lagi di 1.1.21. Header DI DALAM modal scanner
      // bukan chrome halaman; yang dilindungi dari kedip hanya
      // header halaman (Susun Rak/Stock Opname).
      function isScannerModalRoot(el) {
        if (!el || el === document.body ||
            el === document.documentElement) { return false; }
        if (isCctvElement(el)) { return false; }
        var text = el.textContent || '';
        var scannerLike = hasScannerTitleText(text) ||
          !!manualInputIn(el);
        if (!scannerLike) { return false; }
        if (isModalElement(el)) { return true; }
        var clsId = ((el.className && String(el.className)) + ' ' +
          (el.id || '')).toLowerCase();
        if (clsId.indexOf('scanner') !== -1 ||
            clsId.indexOf('scan-modal') !== -1 ||
            clsId.indexOf('camera-modal') !== -1 ||
            clsId.indexOf('modal') !== -1 ||
            clsId.indexOf('overlay') !== -1) { return true; }
        // Modal custom tanpa ciri class: overlay fixed/absolute
        // yang memuat judul Scanner + textbox manual/video.
        try {
          var style = window.getComputedStyle
            ? getComputedStyle(el) : null;
          if (style && (style.position === 'fixed' ||
                        style.position === 'absolute') &&
              hasScannerTitleText(text) &&
              (manualInputIn(el) ||
               (el.querySelector && el.querySelector('video')))) {
            return true;
          }
        } catch (e) {}
        return false;
      }
      function scannerModalAncestor(el) {
        var node = el;
        for (var depth = 0; node && depth < 12; depth++) {
          if (isScannerModalRoot(node)) { return node; }
          node = node.parentElement;
        }
        return null;
      }
      function isChromeElement(el) {
        // Navigasi bawah, header, drawer/sidebar tidak boleh ditandai
        // sembunyi: bukan modal scanner. Dikenali struktural
        // (chromeAncestor, v1.1.20), bukan hanya class AdminLTE:
        // header mobile Susun Rak/Stock Opname class-nya beda dan
        // dulu lolos, lalu ikut tertandai sembunyi karena memuat
        // tombol scan -> header kedip/error saat scanner dibuka.
        return !!chromeAncestor(el);
      }
      function containsChrome(el) {
        // Hanya chrome HALAMAN yang dihitung (v1.1.22): header/
        // top-bar di dalam modal scanner sendiri bukan chrome,
        // jadi modal "Scanner Daftar Barang" tidak lagi lolos
        // penandaan sembunyi hanya karena memuat header modal.
        if (!el || !el.querySelectorAll) { return false; }
        if (isScannerModalRoot(el)) { return false; }
        var found = el.querySelectorAll(
          'header, nav, [role="banner"], .main-header, .navbar, ' +
          '.topbar, .top-bar, .app-header, .mobile-header, .app-bar, ' +
          '.bottom-nav, .bottom-bar, .tab-bar, .mobile-nav, ' +
          '.nav-bottom, .main-sidebar, .sidebar, .drawer, ' +
          '.semoga-chrome-exempt');
        for (var i = 0; i < found.length; i++) {
          if (!scannerModalAncestor(found[i])) { return true; }
        }
        return false;
      }
      function isModalElement(el) {
        return !!(el && el.classList &&
          (el.classList.contains('modal') ||
           el.getAttribute('role') === 'dialog'));
      }
      // Tandai akar chrome halaman sebagai pengecualian blanket
      // sesi scanner, termasuk header mobile div fixed/sticky
      // menempel di tepi atas dengan class apa pun.
      function markChromeExempt() {
        var roots = document.querySelectorAll(
          'header, nav, [role="banner"], .main-header, .navbar, ' +
          '.topbar, .top-bar, .app-header, .mobile-header, .app-bar, ' +
          '.bottom-nav, .bottom-bar, .tab-bar, .mobile-nav, ' +
          '.nav-bottom, .main-sidebar, .sidebar, .drawer');
        for (var i = 0; i < roots.length; i++) {
          if (!roots[i].classList) { continue; }
          // Header/top-bar DI DALAM modal scanner bukan chrome
          // halaman (v1.1.22): jangan ditandai exempt, dan cabut
          // tanda yang terlanjur nempel dari sesi sebelumnya,
          // supaya modal web tidak tampil lagi.
          if (isModalElement(roots[i]) ||
              scannerModalAncestor(roots[i])) {
            roots[i].classList.remove('semoga-chrome-exempt');
            continue;
          }
          roots[i].classList.add('semoga-chrome-exempt');
        }
        if (!document.body) { return; }
        var pool = document.body.querySelectorAll('div, section');
        for (var j = 0; j < pool.length; j++) {
          var el = pool[j];
          if (isModalElement(el) || el.querySelector('video') ||
              manualInputIn(el) || scannerModalAncestor(el) ||
              hasScannerTitleText(el.textContent || '')) {
            if (el.classList && scannerModalAncestor(el)) {
              el.classList.remove('semoga-chrome-exempt');
            }
            continue;
          }
          try {
            var style = window.getComputedStyle
              ? getComputedStyle(el) : null;
            if (!style || (style.position !== 'fixed' &&
                           style.position !== 'sticky')) { continue; }
            var rect = el.getBoundingClientRect
              ? el.getBoundingClientRect() : null;
            // Bilah atas dua baris (judul + pencarian/scan) bisa
            // setinggi ~200px di modul wave/packing/opname; bilah
            // bawah navigasi/aksi juga chrome yang tidak boleh
            // ikut tersembunyi blanket sesi scanner (v1.1.21).
            var vh = window.innerHeight || 0;
            if (rect && rect.width >= (window.innerWidth || 0) * 0.6 &&
                ((rect.top <= 8 && rect.height > 0 &&
                  rect.height <= 200) ||
                 (vh && rect.bottom >= vh - 8 && rect.height > 0 &&
                  rect.height <= 120))) {
              el.classList.add('semoga-chrome-exempt');
            }
          } catch (e) {}
        }
      }
      // Naik dari elemen berciri scanner ke container overlay-nya:
      // .modal/[role=dialog], atau leluhur fixed ber-z-index tinggi,
      // atau anak langsung body. Ini yang gagal di deteksi lama bila
      // container modalnya custom.
      function overlayOf(el) {
        if (!el) { return null; }
        // Elemen di dalam header/chrome (tombol scan di header
        // Susun Rak/Stock Opname) bukan modal: jangan naik ke
        // header fixed-nya lalu menandai header sebagai overlay
        // scanner — itulah header kedip saat scanner dibuka.
        if (chromeAncestor(el) && !isModalElement(el)) { return null; }
        var node = el;
        var best = null;
        while (node && node !== document.body && node !== document.documentElement) {
          if (isModalElement(node)) {
            return node;
          }
          if (containsChrome(node)) {
            // Wrapper halaman yang memuat header: berhenti, jangan
            // tandai wrapper/header sebagai modal scanner.
            return (best && !containsChrome(best)) ? best : null;
          }
          var style = window.getComputedStyle ? getComputedStyle(node) : null;
          if (style && (style.position === 'fixed' || style.position === 'absolute')) {
            var z = parseInt(style.zIndex, 10);
            if (style.position === 'fixed' || (!isNaN(z) && z >= 100)) {
              best = node;
            }
          }
          if (node.parentElement === document.body) {
            return best || node;
          }
          node = node.parentElement;
        }
        return best;
      }
      function tagHidden(el) {
        if (!el || !el.classList) { return; }
        // Header/chrome dan wrapper yang memuatnya tidak pernah
        // ditandai sembunyi (v1.1.20, kedip header Susun Rak &
        // Stock Opname), kecuali elemen modal itu sendiri.
        if (!isModalElement(el) &&
            (chromeAncestor(el) || containsChrome(el))) { return; }
        if (!el.classList.contains('semoga-scanner-hidden')) {
          el.classList.add('semoga-scanner-hidden');
        }
      }
      // Sapuan penandaan: cari elemen berciri scanner (teks khas, video,
      // textbox manual) lalu tandai overlay-nya. Berjalan saat tombol
      // scan diketuk, getUserMedia dipanggil, modal muncul di DOM
      // (observer), dan berkala selama sesi (interval) supaya modal
      // yang dibuat terlambat / berubah jadi keadaan error tetap
      // tertangkap tanpa menunggu textbox manual ada.
      function sweepScannerOverlays() {
        installScannerHideStyle();
        markChromeExempt();
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"], [class*="scanner" i], [id*="scanner" i], ' +
          '[class*="scan-modal" i], [id*="scan-modal" i], video');
        var i, el;
        for (i = 0; i < candidates.length; i++) {
          el = candidates[i];
          if (isChromeElement(el)) { continue; }
          if (isCctvElement(el)) {
            var cctvOverlay = overlayOf(el) || el;
            if (cctvOverlay.classList &&
                !cctvOverlay.classList.contains('semoga-cctv-exempt')) {
              cctvOverlay.classList.add('semoga-cctv-exempt');
            }
            cctvOverlay.classList.remove('semoga-scanner-hidden');
            continue;
          }
          if (el.tagName === 'VIDEO' || hasScannerText(el) || manualInputIn(el)) {
            tagHidden(overlayOf(el) || el);
          }
        }
        // Elemen fixed anak body yang memuat teks scanner, apa pun
        // class-nya (modal custom tanpa ciri class sama sekali).
        if (document.body) {
          var children = document.body.children;
          for (i = 0; i < children.length; i++) {
            el = children[i];
            if (isChromeElement(el) || containsChrome(el)) { continue; }
            if (isCctvElement(el)) { continue; }
            var style = window.getComputedStyle ? getComputedStyle(el) : null;
            if (style && style.position === 'fixed' &&
                (hasScannerText(el) || manualInputIn(el) ||
                 el.querySelector('video'))) {
              tagHidden(el);
            }
          }
        }
        // Textbox manual di mana pun: tandai overlay-nya.
        var manual = manualInputIn(document);
        if (manual) { tagHidden(overlayOf(manual)); }
      }
      function findScannerModal() {
        var tagged = document.querySelector('.semoga-scanner-hidden');
        if (tagged) { return tagged; }
        sweepScannerOverlays();
        tagged = document.querySelector('.semoga-scanner-hidden');
        if (tagged) { return tagged; }
        var manual = manualInputIn(document);
        if (manual) { return overlayOf(manual); }
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
          var byVideo = overlayOf(videos[i]);
          if (byVideo && !isCctvElement(byVideo) &&
              hasScannerText(byVideo)) { return byVideo; }
        }
        return null;
      }
      function modalStillOpen(modal) {
        if (!modal || !modal.isConnected) { return false; }
        if (modal.classList && (modal.classList.contains('show') ||
            modal.classList.contains('in') ||
            modal.classList.contains('open') ||
            modal.classList.contains('active'))) {
          var shownStyle = window.getComputedStyle ? getComputedStyle(modal) : null;
          return !(shownStyle && shownStyle.display === 'none');
        }
        var style = window.getComputedStyle ? getComputedStyle(modal) : null;
        if (style && style.display === 'none') { return false; }
        // Masih di DOM dan tidak display:none = anggap masih terbuka,
        // walau ukurannya 0 (modal sheet bisa tertutup lewat transform/
        // opacity). Menganggapnya terbuka itu aman: modal tetap
        // bertanda sembunyi dan tidak mengganjal sentuhan.
        return true;
      }
      function clickCloseButton(modal) {
        if (!modal) { return false; }
        var buttons = modal.querySelectorAll(
          'button, a, [role="button"], [data-dismiss], [data-bs-dismiss]');
        for (var i = 0; i < buttons.length; i++) {
          var b = buttons[i];
          var label = (b.textContent || '').trim();
          var aria = ((b.getAttribute('aria-label') || '') + ' ' +
                      (b.getAttribute('title') || '')).toLowerCase();
          var cls = (b.className && String(b.className).toLowerCase()) || '';
          if (label === 'Tutup' || label === 'Close' ||
              label === '×' || label === '✕' || label === 'X' ||
              aria.indexOf('close') !== -1 || aria.indexOf('tutup') !== -1 ||
              cls.indexOf('btn-close') !== -1 || cls.indexOf('close') !== -1 ||
              b.getAttribute('data-dismiss') === 'modal' ||
              b.getAttribute('data-bs-dismiss') === 'modal') {
            bridgeClick(b);
            return true;
          }
        }
        // Cadangan: tombol Escape, banyak modal custom menutup dengannya.
        try {
          document.dispatchEvent(new KeyboardEvent('keydown',
            { key: 'Escape', code: 'Escape', bubbles: true, cancelable: true }));
        } catch (e) {}
        return false;
      }

      // Paksa sembunyi modal + backdrop-nya (v1.1.5, bug blank hitam
      // setelah batal): backdrop adalah elemen terpisah dari modal dan
      // selama sesi hanya disembunyikan CSS blanket class sesi. Begitu
      // class sesi dibersihkan, backdrop yang masih di DOM muncul lagi
      // sebagai lapisan gelap menutupi halaman (blank hitam, tidak bisa
      // diketuk). Jadi backdrop + modal bandel disembunyikan inline
      // display:none !important sebelum class sesi dilepas.
      function restoreBodyScroll() {
        if (document.body) {
          document.body.classList.remove('modal-open');
          document.body.style.removeProperty('overflow');
          document.body.style.removeProperty('padding-right');
        }
        document.documentElement.style.removeProperty('overflow');
      }
      function visibleNonScannerModal() {
        var modals = document.querySelectorAll('.modal, [role="dialog"]');
        for (var i = 0; i < modals.length; i++) {
          var m = modals[i];
          if (m.classList.contains('semoga-scanner-hidden')) { continue; }
          if (hasScannerText(m) || manualInputIn(m)) { continue; }
          var style = window.getComputedStyle ? getComputedStyle(m) : null;
          if (style && style.display !== 'none' &&
              style.visibility !== 'hidden' && modalStillOpen(m)) {
            return m;
          }
        }
        return null;
      }
      // Penanda paksa-sembunyi (v1.1.19): elemen yang dipaksa
      // display:none !important inline WAJIB ditandai, karena
      // endVisualSession dulu melepas class semoga-scanner-hidden
      // (modal dianggap tertutup justru karena display:none itu)
      // sehingga beginVisualSession berikutnya tidak menemukan
      // elemennya untuk memulihkan inline style. Akibatnya modal
      // scanner tidak pernah bisa ditampilkan webapp lagi
      // (!important mengalahkan style tampil webapp), handler
      // buka scanner webapp macet di tengah, getUserMedia tidak
      // dipanggil, dan buka-ulang sesudah X delay parah/macet di
      // semua modul bermodal web. POS aman karena tanpa modal.
      function markForceHidden(el) {
        if (!el || !el.style) { return; }
        try { el.setAttribute('data-semoga-force-hidden', '1'); } catch (e) {}
        el.style.setProperty('display', 'none', 'important');
        el.style.setProperty('pointer-events', 'none', 'important');
      }
      function restoreForceHidden() {
        var forced = document.querySelectorAll(
          '[data-semoga-force-hidden], .semoga-scanner-hidden');
        for (var i = 0; i < forced.length; i++) {
          forced[i].style.removeProperty('display');
          forced[i].style.removeProperty('pointer-events');
          try {
            forced[i].removeAttribute('data-semoga-force-hidden');
          } catch (e) {}
        }
      }
      // Wrapper overlay fixed pembungkus modal scanner (v1.1.19):
      // sebagian modul membungkus modal dalam div fixed sepenuh
      // layar. Menyembunyikan modalnya saja meninggalkan wrapper
      // transparan yang menelan ketukan pertama sesudah X
      // (target klik = wrapper, bukan tombol scan, jadi deteksi
      // ketukan + fallback buka native tidak pernah jalan).
      // Wrapper seperti itu dinetralkan total saat cleanup.
      // Syarat ketat supaya wadah konten halaman tidak tersentuh:
      // fixed, menutupi hampir seluruh viewport, z-index tinggi
      // atau berciri modal/overlay/scanner, dan isinya praktis
      // hanya modal scanner itu sendiri.
      function neutralizeScannerWrappers(modal) {
        if (!modal) { return; }
        var modalText = (modal.textContent || '').length;
        var node = modal.parentElement;
        while (node && node !== document.body &&
               node !== document.documentElement) {
          var style = window.getComputedStyle
            ? getComputedStyle(node) : null;
          if (style && style.position === 'fixed' && !isChromeElement(node)) {
            var rect = node.getBoundingClientRect
              ? node.getBoundingClientRect() : null;
            var vw = window.innerWidth || 0;
            var vh = window.innerHeight || 0;
            var covers = rect && vw && vh &&
              rect.width >= vw * 0.85 && rect.height >= vh * 0.85;
            var clsId = ((node.className && String(node.className)) +
              ' ' + (node.id || '')).toLowerCase();
            var overlayLike =
              clsId.indexOf('modal') !== -1 ||
              clsId.indexOf('overlay') !== -1 ||
              clsId.indexOf('backdrop') !== -1 ||
              clsId.indexOf('scanner') !== -1 ||
              clsId.indexOf('scan') !== -1 ||
              parseInt(style.zIndex, 10) >= 100;
            var mostlyModal =
              (node.textContent || '').length <= modalText * 3 + 200;
            if (covers && overlayLike && mostlyModal) {
              markForceHidden(node);
            }
          }
          node = node.parentElement;
        }
      }
      function hideStrayBackdrops() {
        // Jangan sentuh backdrop bila modal non-scanner (mis. konfirmasi
        // hasil scan) sedang tampil sah.
        if (visibleNonScannerModal()) { return; }
        var backs = document.querySelectorAll(
          '.modal-backdrop, [class*="backdrop" i]');
        for (var i = 0; i < backs.length; i++) {
          markForceHidden(backs[i]);
        }
      }
      function forceHideModal(modal) {
        // Jangan pernah memaksa sembunyi header/chrome atau wrapper
        // yang memuatnya (v1.1.20): header yang dipaksa display:none
        // saat cleanup membuat header kedip/hilang dan ketukan
        // header jatuh ke tombol scan di bawahnya.
        if (modal && !isModalElement(modal) &&
            (chromeAncestor(modal) || containsChrome(modal))) {
          modal = null;
        }
        if (modal) {
          tagHidden(modal);
          neutralizeScannerWrappers(modal);
          markForceHidden(modal);
          // Bila yang ditemukan wrapper-nya, modal scanner di
          // dalamnya juga ditandai: jangan sampai inline
          // paksa-sembunyi modal tertinggal tanpa penanda.
          if (modal.querySelectorAll) {
            var innerModals = modal.querySelectorAll(
              '.modal, [role="dialog"]');
            for (var i = 0; i < innerModals.length; i++) {
              tagHidden(innerModals[i]);
              markForceHidden(innerModals[i]);
            }
          }
        }
        hideStrayBackdrops();
        restoreBodyScroll();
      }
      // Toast error kamera web ("Kamera barcode tidak dapat
      // dibuka.") yang muncul akibat promise getUserMedia di-reject
      // sesudah scan berhasil/batal, atau akibat pemicu ulang yang
      // tertahan jendela suppress: pada jalur native ini toast itu
      // menyesatkan (scan sebenarnya berhasil), jadi disapu.
      var SCANNER_ERROR_TEXTS = ['Kamera barcode tidak dapat dibuka',
        'Kamera tidak dapat dibuka', 'Kamera Gagal'];
      function sweepScannerErrorToasts() {
        var candidates = document.querySelectorAll(
          '.toast, .swal2-container, .alert, [role="alert"], ' +
          '[class*="toast" i], [class*="iziToast" i], ' +
          '[class*="notyf" i], [class*="snackbar" i]');
        for (var i = 0; i < candidates.length; i++) {
          var el = candidates[i];
          var text = el.textContent || '';
          for (var j = 0; j < SCANNER_ERROR_TEXTS.length; j++) {
            if (text.indexOf(SCANNER_ERROR_TEXTS[j]) !== -1) {
              el.style.setProperty('display', 'none', 'important');
              el.style.setProperty('pointer-events', 'none', 'important');
              break;
            }
          }
        }
      }
      function sweepScannerErrorsBriefly() {
        sweepScannerErrorToasts();
        var count = 0;
        var timer = setInterval(function () {
          count++;
          sweepScannerErrorToasts();
          if (count >= 12) { clearInterval(timer); }
        }, 250);
      }

      // --- Siklus visual sesi ---
      function beginVisualSession() {
        cancelGuardGeneration++;
        installScannerHideStyle();
        if (cleanupTimer) { clearTimeout(cleanupTimer); cleanupTimer = null; }
        // Sesi baru: cleanup timer sesi sebelumnya tidak berlaku lagi.
        visualGeneration++;
        visualSession = true;
        // Modal scanner yang sesi sebelumnya dipaksa display:none
        // inline (forceHideModal) bisa dipakai ulang webapp saat
        // scanner dibuka lagi: bersihkan paksa-sembunyi inline-nya
        // supaya modal berfungsi lagi sebagai jalur injeksi hasil.
        // Selama sesi ini modal tetap tersembunyi oleh class sesi.
        restoreForceHidden();
        markChromeExempt();
        sweepScannerErrorToasts();
        if (!document.documentElement.classList.contains('semoga-native-scanning')) {
          document.documentElement.classList.add('semoga-native-scanning');
        }
        if (document.body && !document.body.classList.contains('semoga-native-scanning')) {
          document.body.classList.add('semoga-native-scanning');
        }
        sweepScannerOverlays();
        // Observer + interval HANYA selama sesi (v1.1.3, demi kecepatan
        // pindah menu): di luar sesi tidak ada pengamatan subtree besar.
        if (!modalObserver) {
          try {
            modalObserver = new MutationObserver(function () {
              if (visualSession) { sweepScannerOverlaysThrottled(); }
            });
            modalObserver.observe(document.documentElement,
              { childList: true, subtree: true });
          } catch (e) { modalObserver = null; }
        }
        if (!sweepTimer) {
          sweepTimer = setInterval(function () {
            if (visualSession) { sweepScannerOverlays(); }
          }, 250);
        }
        // Modal bisa dibuat sesaat setelah klik: sapu beberapa kali.
        // Dijaga generasi sesi (v1.1.16): sapuan tertunda sesi lama
        // tidak menyentuh sesi berikutnya di modul scanner mana pun.
        var sweepGeneration = visualGeneration;
        [0, 50, 150, 300, 600].forEach(function (delay) {
          setTimeout(function () {
            if (visualSession && sweepGeneration === visualGeneration) {
              sweepScannerOverlays();
            }
          }, delay);
        });
      }
      function endVisualSession() {
        visualSession = false;
        visualGeneration++;
        // Sebelum class sesi dilepas: backdrop sisa dan modal yang
        // masih terbuka dipaksa display:none inline, supaya tidak ada
        // lapisan hitam tersisa setelah batal/hasil (v1.1.5).
        var stillTagged = document.querySelectorAll('.semoga-scanner-hidden');
        for (var t = 0; t < stillTagged.length; t++) {
          if (!isModalElement(stillTagged[t]) &&
              (chromeAncestor(stillTagged[t]) ||
               containsChrome(stillTagged[t]))) {
            // Chrome yang terlanjur tertandai: pulihkan penuh,
            // jangan dipaksa sembunyi (kedip header v1.1.20).
            stillTagged[t].style.removeProperty('display');
            stillTagged[t].style.removeProperty('pointer-events');
            try {
              stillTagged[t].removeAttribute(
                'data-semoga-force-hidden');
            } catch (e) {}
            stillTagged[t].classList.remove('semoga-scanner-hidden');
          } else if (modalStillOpen(stillTagged[t])) {
            forceHideModal(stillTagged[t]);
          }
        }
        hideStrayBackdrops();
        restoreBodyScroll();
        if (sweepTimer) { clearInterval(sweepTimer); sweepTimer = null; }
        if (modalObserver) { modalObserver.disconnect(); modalObserver = null; }
        document.documentElement.classList.remove('semoga-native-scanning');
        if (document.body) {
          document.body.classList.remove('semoga-native-scanning');
        }
        // Lepas tanda sembunyi hanya dari modal yang sudah tertutup.
        // Modal bandel sudah dipaksa display:none di atas; tanda
        // sembunyinya dipertahankan supaya sesi berikutnya tetap
        // mengenalinya sebagai jalur injeksi.
        var tagged = document.querySelectorAll('.semoga-scanner-hidden');
        for (var i = 0; i < tagged.length; i++) {
          var wasForced = tagged[i].getAttribute &&
            tagged[i].getAttribute('data-semoga-force-hidden');
          if (!modalStillOpen(tagged[i]) && !wasForced) {
            // Modal tertutup normal oleh webapp: tidak ada inline
            // paksa-sembunyi yang tertinggal, tanda boleh dilepas.
            tagged[i].style.removeProperty('display');
            tagged[i].style.removeProperty('pointer-events');
            tagged[i].classList.remove('semoga-scanner-hidden');
          }
          // Yang dipaksa sembunyi tetap bertanda + berpenanda
          // sampai restoreForceHidden() di ketukan scan berikutnya
          // memulihkannya SEBELUM handler webapp membuka modal.
        }
      }
      // Batal (X native): bersihkan SEKETIKA, tanpa menunggu modal
      // web tertutup. Jalur lama menunggu 250 ms + cek tiap 200 ms
      // sampai 5x (~1,05 dtk) sebelum class sesi dilepas; selama itu
      // CSS blanket masih aktif, observer/interval sapuan masih
      // jalan, dan modal Daftar Barang yang handler tutupnya tidak
      // bekerja dianggap "masih terbuka" terus (modalStillOpen:
      // masih di DOM + bukan display:none) — ketukan ikon scanner
      // berikutnya terasa macet/lama merespons, beda dengan POS yang
      // handler tutupnya bekerja. Sekarang: klik tutup webapp,
      // paksa sembunyi modal + backdrop, pulihkan scroll, lepas
      // class sesi dan hentikan observer/interval saat itu juga.
      // Penjaga ringan sesudahnya menyapu modal error yang mungkin
      // dimunculkan handler reject webapp, tanpa blanket/observer,
      // dan berhenti begitu sesi scanner baru dimulai.
      function endSessionImmediatelyAfterCancel() {
        var modal = findScannerModal();
        if (modal && modalStillOpen(modal)) {
          clickCloseButton(modal);
          forceHideModal(modal);
        }
        hideStrayBackdrops();
        restoreBodyScroll();
        if (cleanupTimer) { clearTimeout(cleanupTimer); cleanupTimer = null; }
        endVisualSession();
        var guardCount = 0;
        var guardGeneration = ++cancelGuardGeneration;
        var guard = setInterval(function () {
          guardCount++;
          if (sessionActive || guardCount > 6 ||
              guardGeneration !== cancelGuardGeneration) {
            clearInterval(guard);
            return;
          }
          var current = findScannerModal();
          if (current && modalStillOpen(current)) {
            forceHideModal(current);
          }
          hideStrayBackdrops();
          sweepScannerErrorToasts();
        }, 150);
      }
      // Setelah hasil: tutup modal web, tunggu benar-benar
      // tertutup, BARU bersihkan class sesi — supaya modal error tidak
      // berkedip muncul di antara penutupan scanner native dan modal
      // web tertutup (gejala di screenshot fatchur).
      // Penjaga generasi (v1.1.16, semua modul scanner): cleanup
      // tertunda sesudah hasil (700/1100 ms) dulu menangkap generasi
      // saat timer-nya JALAN, bukan saat dijadwalkan — jadi bila
      // pengguna membuka scanner lagi dengan cepat (scanout,
      // picking, Daftar Barang, Wave Picking, Tugas Packing, rak,
      // POS, modul Scanner Barcode lain), cleanup lama mengklik
      // tombol X modal sesi BARU dan menutup modal webnya di tengah
      // sesi. Sekarang generasi ditangkap pemanggil saat
      // menjadwalkan; bila sesi sudah berganti/aktif lagi, cleanup
      // lama berhenti total tanpa menyentuh apa pun.
      function closeModalThenEndSession(expectedGeneration) {
        if (sessionActive) { return; }
        if (expectedGeneration !== undefined &&
            expectedGeneration !== visualGeneration) { return; }
        var generation = visualGeneration;
        var modal = findScannerModal();
        if (modal && modalStillOpen(modal)) {
          clickCloseButton(modal);
        }
        var attempts = 0;
        function check() {
          // Scanner dibuka lagi di tengah cleanup: sesi baru yang
          // berkuasa, cleanup lama berhenti tanpa menyentuh apa pun.
          if (generation !== visualGeneration || sessionActive) { return; }
          attempts++;
          hideStrayBackdrops();
          var current = findScannerModal();
          if (!current || !modalStillOpen(current)) {
            endVisualSession();
            return;
          }
          if (attempts === 3) { clickCloseButton(current); }
          if (attempts >= 5) {
            // Handler tutup webapp tidak bekerja: modal + backdrop
            // dipaksa display:none inline (bukan hanya visibility),
            // scroll body dipulihkan, class sesi dibersihkan. Tidak
            // ada lapisan hitam tersisa (v1.1.5).
            forceHideModal(current);
            endVisualSession();
            return;
          }
          cleanupTimer = setTimeout(check, 200);
        }
        cleanupTimer = setTimeout(check, 250);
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
        // Tanpa syarat terlihat: textbox berada di modal yang sengaja
        // disembunyikan, tapi tetap jalur handler yang sah.
        return manualInputIn(document);
      }
      function findOkButton(nearEl) {
        var scope = overlayOf(nearEl);
        var roots = scope ? [scope, document] : [document];
        for (var r = 0; r < roots.length; r++) {
          var buttons = roots[r].querySelectorAll('button, input[type="button"], input[type="submit"]');
          for (var i = 0; i < buttons.length; i++) {
            var label = (buttons[i].textContent || buttons[i].value || '').trim();
            if (label === 'OK') { return buttons[i]; }
          }
        }
        return null;
      }
      function injectResult(value) {
        var manual = findManualTextbox();
        if (manual) {
          try { manual.focus(); } catch (e) {}
          setValue(manual, value);
          var ok = findOkButton(manual);
          if (ok) { bridgeClick(ok); } else { pressEnter(manual); }
          return true;
        }
        // Fallback: textbox readonly "Arahkan pemindai..." (picking),
        // input pencarian barcode, atau kotak cari Daftar Barang.
        var inputs = document.querySelectorAll('input');
        for (var i = 0; i < inputs.length; i++) {
          var ph = inputs[i].getAttribute('placeholder') || '';
          var phLower = ph.toLowerCase();
          if (ph.indexOf('Arahkan pemindai') !== -1 ||
              phLower.indexOf('barcode') !== -1 ||
              phLower.indexOf('kode barang') !== -1 ||
              phLower.indexOf('cari barang') !== -1 ||
              phLower.indexOf('scan') !== -1) {
            var wasReadonly = inputs[i].readOnly;
            inputs[i].readOnly = false;
            try { inputs[i].focus(); } catch (e) {}
            setValue(inputs[i], value);
            pressEnter(inputs[i]);
            inputs[i].readOnly = wasReadonly;
            return true;
          }
        }
        return false;
      }

      // --- Konteks scanner (v1.1.6) ---
      // Scanner barcode native hanya untuk modul khusus scanner.
      // Modul kamera foto (kunjungan, bukti dropship, dll) juga
      // memanggil getUserMedia video; dulu semuanya ikut memunculkan
      // scanner barcode. Sekarang getUserMedia video hanya dialihkan
      // bila konteksnya terverifikasi scanner; selebihnya diteruskan
      // ke kamera asli webview. Bila ragu, kamera asli yang menang.
      var STRICT_SCANNER_TEXTS = ['Scanner Scan Out', 'Scanner Barcode',
        'Scanner Daftar Barang', 'Izinkan & Mulai Scanner'];
      function isWhatsAppScanPage() {
        // WhatsApp Scan QR (pairing): kamera web asli saja, jangan
        // dialihkan ke scanner native yang menginjeksi textbox dan
        // jangan disembunyikan modalnya — sesi WA tidak diganggu.
        var path = ((window.location && window.location.pathname) || '')
          .toLowerCase();
        return path.indexOf('whatsapp') !== -1 &&
               path.indexOf('scan') !== -1;
      }
      function isScannerPage() {
        var path = ((window.location && window.location.pathname) || '')
          .toLowerCase();
        if (path === '/scanout' || path.indexOf('/scanout/') === 0 ||
            path === '/picking/mobile_scan' ||
            path.indexOf('/picking/mobile_scan/') === 0 ||
            path === '/picking/scan' ||
            path.indexOf('/picking/scan/') === 0) {
          return true;
        }
        // Daftar Barang + modul drawer yang memakai komponen
        // Scanner Barcode yang sama (Wave Picking, Tugas Packing,
        // Susun & Pindah Rak): di halaman-halaman ini getUserMedia
        // video hanya datang dari tombol scan di samping pencarian,
        // jadi konteksnya scanner. Dropship/kunjungan/selfie tidak
        // cocok pola ini dan tetap kamera foto native.
        if (/dropship|sales_visits|attendance|absen|presensi|courier_trips/.test(path)) {
          return false;
        }
        return /(^|\\/)(items?|products?|daftar[-_]barang|customer[-_]item[-_]check|wave[-_]?picking|tugas[-_]?packing|packing[-_]?task|susun|pindah[-_]?rak|rak|opname)(\\/|$)/.test(path);
      }
      function scannerModalPresent() {
        // Deteksi murni tanpa efek samping (tidak menandai sembunyi):
        // ciri ketat saja, teks generik kamera ("Aktifkan Kamera")
        // tidak dihitung karena modul foto bisa memuatnya juga.
        if (manualInputIn(document)) { return true; }
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"], [class*="scanner" i], ' +
          '[id*="scanner" i], [class*="scan-modal" i], ' +
          '[id*="scan-modal" i]');
        for (var i = 0; i < candidates.length; i++) {
          if (isCctvElement(candidates[i])) { continue; }
          var text = candidates[i].textContent || '';
          // Judul generik "Scanner <nama modul>" (v1.1.17): semua
          // menu scanner, bukan hanya Daftar Barang. CCTV sudah
          // dilewati di atas dan WhatsApp Scan QR dijaga
          // isScannerContext sebelum fungsi ini dipanggil.
          if (hasScannerTitleText(text)) { return true; }
          for (var j = 0; j < STRICT_SCANNER_TEXTS.length; j++) {
            if (text.indexOf(STRICT_SCANNER_TEXTS[j]) !== -1) {
              return true;
            }
          }
        }
        // Modal custom tanpa class modal/scanner: overlay fixed
        // anak body yang judulnya "Scanner <nama modul>".
        if (document.body) {
          var children = document.body.children;
          for (var k = 0; k < children.length; k++) {
            var child = children[k];
            if (isChromeElement(child) || isCctvElement(child)) {
              continue;
            }
            var style = window.getComputedStyle
              ? getComputedStyle(child) : null;
            if (style && style.position === 'fixed' &&
                hasScannerTitleText(child.textContent || '')) {
              return true;
            }
          }
        }
        return false;
      }
      function isSelfieContext() {
        var path = (window.location && window.location.pathname) || '';
        if (/attendance|absen|presensi/i.test(path)) { return true; }
        if (lastSelfieTapAt && Date.now() - lastSelfieTapAt < 15000) {
          return true;
        }
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"]');
        for (var i = 0; i < candidates.length; i++) {
          var text = candidates[i].textContent || '';
          if (/selfie|keberangkatan|kepulangan/i.test(text)) {
            return true;
          }
        }
        return false;
      }
      function isScannerContext() {
        if (isWhatsAppScanPage()) { return false; }
        if (isCctvContext()) { return false; }
        if (isSelfieContext()) { return false; }
        if (isScannerPage()) { return true; }
        // Tombol scan baru saja diketuk (modal mungkin belum muncul).
        if (lastScanTapAt && Date.now() - lastScanTapAt < 10000) {
          return true;
        }
        return scannerModalPresent();
      }


      // --- Kamera foto native (v1.1.6) ---
      // Konteks foto = getUserMedia video di luar konteks scanner.
      // Modul kunjungan/dropship/salesman bukan scanner, tapi
      // kameranya tetap native: layar kamera foto full-screen
      // AVFoundation, hasil jernih kualitas penuh.
      var photoPending = [];
      var photoSessionActive = false;
      // Setelah batal/hasil, getUserMedia berikutnya TIDAK langsung
      // menampilkan kamera lagi (halaman kunjungan menyalakan kamera
      // otomatis; tanpa penjaga ini batal akan berputar membuka
      // kamera terus). Kamera tampil lagi hanya setelah ketukan
      // pengguna berikutnya (tombol Kamera/jepret/preview).
      var photoRequireTapAfter = 0;
      var lastUserTapAt = 0;
      var photoDelivered = false;
      // Klik jepret programatik (jalur stream canvas) tidak boleh
      // dicegat handler jepret-ulang di bawah.
      var programmaticShutterClick = false;

      function facingFromConstraints(constraints) {
        var video = constraints && constraints.video;
        if (video && typeof video === 'object' && video.facingMode) {
          var facing = video.facingMode;
          if (typeof facing === 'object') {
            facing = facing.exact || facing.ideal || '';
          }
          if (facing === 'user') { return 'user'; }
        }
        return 'environment';
      }
      function beginPhotoVisual() {
        installScannerHideStyle();
        if (!document.documentElement.classList.contains('semoga-native-photo')) {
          document.documentElement.classList.add('semoga-native-photo');
        }
        if (document.body && !document.body.classList.contains('semoga-native-photo')) {
          document.body.classList.add('semoga-native-photo');
        }
      }
      function endPhotoVisual() {
        hideStrayBackdrops();
        restoreBodyScroll();
        document.documentElement.classList.remove('semoga-native-photo');
        if (document.body) {
          document.body.classList.remove('semoga-native-photo');
        }
      }
      // Modal kamera foto web (dropship): memuat video atau judul
      // kamera, dan BUKAN modal form (Data Dropship memuat kolom
      // Toko/Jumlah Koly dan harus tetap ada setelah foto terpasang).
      function isPhotoCameraModal(modal) {
        if (!modal) { return false; }
        if (hasScannerText(modal) || manualInputIn(modal)) { return false; }
        var text = modal.textContent || '';
        if (text.indexOf('Jumlah Koly') !== -1 ||
            text.indexOf('SIMPAN KUNJUNGAN') !== -1) { return false; }
        if (modal.querySelector('video')) { return true; }
        if (/selfie|keberangkatan|kepulangan/i.test(text)) { return true; }
        return text.indexOf('Kamera') !== -1;
      }
      function findPhotoCameraModal() {
        var modals = document.querySelectorAll('.modal, [role="dialog"]');
        for (var i = 0; i < modals.length; i++) {
          if (isPhotoCameraModal(modals[i]) && modalStillOpen(modals[i])) {
            return modals[i];
          }
        }
        return null;
      }
      // Dialog error kamera web ("Kamera Gagal" dsb) yang muncul
      // akibat promise ditolak: tutup/sembunyikan supaya pengguna
      // tidak melihat error kamera web setelah memakai kamera native.
      var PHOTO_ERROR_TEXTS = ['Kamera Gagal', 'Kamera tidak dapat dibuka',
        'Aktifkan Kamera', 'Kamera Nonaktif'];
      function sweepPhotoErrorDialogs() {
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"]');
        for (var i = 0; i < candidates.length; i++) {
          var m = candidates[i];
          var text = m.textContent || '';
          var isError = false;
          for (var j = 0; j < PHOTO_ERROR_TEXTS.length; j++) {
            if (text.indexOf(PHOTO_ERROR_TEXTS[j]) !== -1) { isError = true; }
          }
          // Dialog error kamera disapu walau teksnya memuat "Kamera"
          // (yang membuatnya mirip modal kamera foto).
          if (isError && modalStillOpen(m)) {
            if (!clickCloseButton(m)) { forceHideModal(m); }
          }
        }
        hideStrayBackdrops();
      }
      function sweepPhotoErrorsBriefly() {
        var count = 0;
        var timer = setInterval(function () {
          count++;
          sweepPhotoErrorDialogs();
          if (count >= 8) { clearInterval(timer); }
        }, 250);
      }
      function closePhotoModalThenEnd() {
        var modal = findPhotoCameraModal();
        if (modal) {
          if (!clickCloseButton(modal)) { forceHideModal(modal); }
          // Handler tutup webapp bisa gagal; pastikan tidak ada
          // lapisan modal/backdrop tersisa (pelajaran blank hitam).
          setTimeout(function () {
            var current = findPhotoCameraModal();
            if (current) { forceHideModal(current); }
            endPhotoVisual();
          }, 350);
        } else {
          endPhotoVisual();
        }
      }
      function openPhotoSession(facing) {
        if (photoSessionActive) { return true; }
        photoSessionActive = true;
        beginPhotoVisual();
        try {
          window.webkit.messageHandlers.photoCamera.postMessage(
            { action: 'open', facing: facing || 'environment' });
          return true;
        } catch (e) {
          photoSessionActive = false;
          endPhotoVisual();
          return false;
        }
      }
      function findPhotoVideo() {
        var videos = document.querySelectorAll('video');
        for (var i = 0; i < videos.length; i++) {
          if (!isCctvElement(videos[i])) { return videos[i]; }
        }
        return null;
      }
      function findShutterButton() {
        var buttons = document.querySelectorAll(
          'button, a, [role="button"]');
        for (var i = 0; i < buttons.length; i++) {
          var b = buttons[i];
          var hay = ((b.textContent || '') + ' ' +
                     (b.className && String(b.className)) + ' ' +
                     (b.id || '') + ' ' +
                     (b.getAttribute('aria-label') || '') +
                     (b.getAttribute('title') || '')).toLowerCase();
          if (hay.indexOf('scan') !== -1) { continue; }
          if (hay.indexOf('capture') !== -1 ||
              hay.indexOf('jepret') !== -1 ||
              hay.indexOf('shutter') !== -1 ||
              hay.indexOf('ambil foto') !== -1 ||
              hay.indexOf('ambil-foto') !== -1) {
            return b;
          }
        }
        // Tombol jepret lingkaran ikon-saja (kunjungan/dropship tidak
        // berlabel teks): cari tombol ikon di wadah yang sama dengan
        // elemen video, sesudah video dalam urutan DOM, bukan tombol
        // tutup/ganti kamera/senter.
        var video = findPhotoVideo();
        if (!video) { return null; }
        var root = video;
        for (var depth = 0; depth < 5 && root.parentElement; depth++) {
          root = root.parentElement;
          var near = root.querySelectorAll('button, a, [role="button"]');
          var fallback = null;
          for (var j = 0; j < near.length; j++) {
            var btn = near[j];
            var label = (btn.textContent || '').trim();
            var info = (label + ' ' +
              (btn.className && String(btn.className)) + ' ' +
              (btn.id || '') + ' ' +
              (btn.getAttribute('aria-label') || '') + ' ' +
              (btn.getAttribute('title') || '')).toLowerCase();
            if (label === '×' || label === '✕' || label === 'X' ||
                info.indexOf('tutup') !== -1 ||
                info.indexOf('close') !== -1 ||
                info.indexOf('ganti') !== -1 ||
                info.indexOf('switch') !== -1 ||
                info.indexOf('senter') !== -1 ||
                info.indexOf('flash') !== -1 ||
                info.indexOf('scan') !== -1 ||
                info.indexOf('simpan') !== -1 ||
                info.indexOf('kamera') !== -1) { continue; }
            var afterVideo = !!(video.compareDocumentPosition(btn) &
              Node.DOCUMENT_POSITION_FOLLOWING);
            if (afterVideo && label === '') { return btn; }
            if (!fallback && label === '') { fallback = btn; }
          }
          if (fallback && depth >= 2) { return fallback; }
        }
        return null;
      }
      function isShutterElement(el) {
        if (!el) { return false; }
        var hay = ((el.textContent || '') + ' ' +
                   (el.className && String(el.className)) + ' ' +
                   (el.id || '') + ' ' +
                   (el.getAttribute && (el.getAttribute('aria-label') || '')) +
                   ' ' +
                   (el.getAttribute && (el.getAttribute('title') || ''))
                  ).toLowerCase();
        if (hay.indexOf('scan') !== -1) { return false; }
        return hay.indexOf('capture') !== -1 ||
               hay.indexOf('jepret') !== -1 ||
               hay.indexOf('shutter') !== -1 ||
               hay.indexOf('ambil foto') !== -1 ||
               hay.indexOf('ambil-foto') !== -1;
      }
      // Injeksi langsung (jalur utama di WKWebView, yang umumnya
      // tidak mendukung canvas.captureStream): data URL foto native
      // dimasukkan ke input tersembunyi foto webapp + preview-nya,
      // persis hasil handler jepret webapp sendiri.
      var PHOTO_FIELD_HINTS = ['foto', 'photo', 'image', 'gambar',
        'bukti', 'evidence', 'kunjungan', 'dropship'];
      function fieldHintScore(el) {
        var hay = ((el.id || '') + ' ' + (el.name || '') + ' ' +
                   (el.className && String(el.className))).toLowerCase();
        var score = 0;
        for (var i = 0; i < PHOTO_FIELD_HINTS.length; i++) {
          if (hay.indexOf(PHOTO_FIELD_HINTS[i]) !== -1) { score++; }
        }
        return score;
      }
      function injectPhotoDirect(dataURL) {
        var delivered = false;
        // Input file tersembunyi (bila ada): isi File JPEG asli.
        var fileInputs = document.querySelectorAll('input[type="file"]');
        for (var f = 0; f < fileInputs.length; f++) {
          try {
            var parts = dataURL.split(',');
            var mime = (parts[0].match(/:(.*?);/) || [])[1] || 'image/jpeg';
            var binary = atob(parts[1]);
            var bytes = new Uint8Array(binary.length);
            for (var k = 0; k < binary.length; k++) {
              bytes[k] = binary.charCodeAt(k);
            }
            var file = new File([bytes], 'foto-' + Date.now() + '.jpg',
                                { type: mime });
            var transfer = new DataTransfer();
            transfer.items.add(file);
            fileInputs[f].files = transfer.files;
            fileInputs[f].dispatchEvent(new Event('input', { bubbles: true }));
            fileInputs[f].dispatchEvent(new Event('change', { bubbles: true }));
            delivered = true;
          } catch (e) {}
        }
        // Input/textarea tersembunyi foto: yang paling cocok namanya.
        var fields = document.querySelectorAll(
          'input[type="hidden"], textarea');
        var best = null;
        var bestScore = 0;
        for (var i = 0; i < fields.length; i++) {
          var score = fieldHintScore(fields[i]);
          if (score > bestScore) { bestScore = score; best = fields[i]; }
        }
        if (best) {
          setValue(best, dataURL);
          delivered = true;
        }
        // Preview foto: img berciri preview/foto, atau img kosong di
        // dalam form/modal.
        var images = document.querySelectorAll('img');
        for (var m = 0; m < images.length; m++) {
          var img = images[m];
          var src = img.getAttribute('src') || '';
          if (fieldHintScore(img) > 0 || src === '' ||
              src.indexOf('placeholder') !== -1) {
            img.src = dataURL;
            img.classList.remove('hidden', 'd-none');
            if (img.style && img.style.display === 'none') {
              img.style.display = '';
            }
            delivered = true;
          }
        }
        return delivered;
      }
      function resolvePhotoPending(list, stream) {
        list.forEach(function (p) { p.resolve(stream); });
      }
      // Substitusi drawImage (v1.1.7): handler jepret webapp
      // menggambar elemen video ke canvas lalu menggambar watermark
      // di canvas yang sama sebelum toDataURL. WKWebView umumnya
      // tidak mendukung canvas.captureStream, dan blob video pendek
      // dari foto tidak bisa dibuat tanpa captureStream/MediaRecorder
      // canvas, jadi jalur handler yang andal adalah: foto native
      // disubstitusikan saat handler menggambar video ke canvas.
      // Watermark, preview, dan input tersembunyi webapp berjalan
      // persis seperti jepretan kameranya sendiri.
      var pendingNativePhotoImg = null;
      var drawImageHookInstalled = false;
      function installDrawImageHook() {
        if (drawImageHookInstalled) { return; }
        drawImageHookInstalled = true;
        if (!window.CanvasRenderingContext2D) { return; }
        var proto = window.CanvasRenderingContext2D.prototype;
        var originalDrawImage = proto.drawImage;
        proto.drawImage = function () {
          var args = Array.prototype.slice.call(arguments);
          var source = args[0];
          if (pendingNativePhotoImg && source &&
              source.tagName === 'VIDEO') {
            var img = pendingNativePhotoImg;
            if (args.length === 9) {
              // Bentuk sumber persegi: skala ke ukuran foto native.
              var vw = source.videoWidth || img.naturalWidth;
              var vh = source.videoHeight || img.naturalHeight;
              if (vw && vh) {
                args[1] = args[1] * img.naturalWidth / vw;
                args[2] = args[2] * img.naturalHeight / vh;
                args[3] = args[3] * img.naturalWidth / vw;
                args[4] = args[4] * img.naturalHeight / vh;
              }
            }
            args[0] = img;
          }
          return originalDrawImage.apply(this, args);
        };
      }
      function photoStateSnapshot() {
        var values = [];
        var fields = document.querySelectorAll(
          'input[type="hidden"], textarea, input[type="file"]');
        for (var i = 0; i < fields.length; i++) {
          values.push(fields[i].value || '');
        }
        var images = document.querySelectorAll('img');
        for (var j = 0; j < images.length; j++) {
          values.push(images[j].getAttribute('src') || '');
        }
        return values.join('|');
      }
      function showNativePhotoPreview(dataURL) {
        // Jalur terakhir: preview foto native di dalam form/modal
        // form (dropship/kunjungan) supaya pengguna melihat fotonya
        // terpasang. Data foto sendiri dimasukkan injectPhotoDirect
        // ke input yang terdeteksi; nama input tidak ditebak untuk
        // dibuat sendiri karena server belum tentu menerimanya.
        var host = null;
        var modals = document.querySelectorAll('.modal, [role="dialog"]');
        for (var i = 0; i < modals.length; i++) {
          var text = modals[i].textContent || '';
          if (text.indexOf('Jumlah Koly') !== -1 ||
              text.indexOf('Data Dropship') !== -1) {
            host = modals[i];
            break;
          }
        }
        if (!host) {
          host = document.querySelector('form') || document.body;
        }
        if (!host) { return; }
        var img = document.getElementById('semoga-native-photo-preview');
        if (!img) {
          img = document.createElement('img');
          img.id = 'semoga-native-photo-preview';
          img.alt = 'Foto';
          img.style.cssText = 'display:block;max-width:100%;' +
            'border-radius:12px;margin:12px auto;';
          host.appendChild(img);
        }
        img.src = dataURL;
        img.style.display = 'block';
      }
      function clickWebShutter() {
        var shutter = findShutterButton();
        if (!shutter) { return false; }
        programmaticShutterClick = true;
        try { shutter.click(); } catch (e) {}
        programmaticShutterClick = false;
        return true;
      }
      function deliverPhoto(dataURL, list, onDone) {
        var img = new Image();
        var settled = false;
        function finish() {
          pendingNativePhotoImg = null;
          if (onDone) { onDone(); }
        }
        function fallbackInject() {
          injectPhotoDirect(dataURL);
          showNativePhotoPreview(dataURL);
          try {
            resolvePhotoPending(list, new MediaStream());
          } catch (e) {
            rejectList(list, 'AbortError',
              'Foto native terpasang, stream web tidak dipakai.');
          }
          finish();
        }
        var guard = setTimeout(function () {
          if (settled) { return; }
          settled = true;
          fallbackInject();
        }, 1500);
        img.onload = function () {
          if (settled) { return; }
          settled = true;
          clearTimeout(guard);
          installDrawImageHook();
          pendingNativePhotoImg = img;
          var before = photoStateSnapshot();
          var canvas = document.createElement('canvas');
          canvas.width = img.naturalWidth || img.width;
          canvas.height = img.naturalHeight || img.height;
          var ctx = canvas.getContext && canvas.getContext('2d');
          if (ctx && canvas.captureStream) {
            // Jalur stream: foto native jadi stream, dipasang webapp
            // ke elemen videonya, handler jepret diklik setelah frame
            // pertama benar-benar tampil (loadeddata + rAF), bukan
            // jeda tetap. Watermark webapp jalan apa adanya.
            ctx.drawImage(img, 0, 0);
            var stream = canvas.captureStream(30);
            resolvePhotoPending(list, stream);
            var attempts = 0;
            var waitFrame = function () {
              attempts++;
              var video = findPhotoVideo();
              var ready = video && video.srcObject === stream &&
                video.readyState >= 2;
              if (ready || attempts >= 20) {
                var raf = window.requestAnimationFrame ||
                  function (cb) { setTimeout(cb, 16); };
                raf(function () { raf(function () {
                  if (!clickWebShutter()) {
                    injectPhotoDirect(dataURL);
                    showNativePhotoPreview(dataURL);
                  }
                  setTimeout(function () {
                    try {
                      stream.getTracks().forEach(function (t) {
                        t.stop();
                      });
                    } catch (e) {}
                    finish();
                  }, 700);
                }); });
                return;
              }
              setTimeout(waitFrame, 100);
            };
            setTimeout(waitFrame, 100);
            return;
          }
          // Jalur substitusi drawImage: promise diselesaikan stream
          // kosong supaya handler error kamera web tidak muncul,
          // dimensi video dipalsukan ke ukuran foto, lalu tombol
          // jepret webapp diklik. Handler menggambar "video" ->
          // yang tergambar foto native -> watermark webapp di atasnya.
          try {
            resolvePhotoPending(list, new MediaStream());
          } catch (e) {
            rejectList(list, 'AbortError',
              'Foto native terpasang, stream web tidak dipakai.');
          }
          setTimeout(function () {
            var video = findPhotoVideo();
            if (video) {
              try {
                Object.defineProperty(video, 'videoWidth',
                  { configurable: true, get: function () {
                    return img.naturalWidth; } });
                Object.defineProperty(video, 'videoHeight',
                  { configurable: true, get: function () {
                    return img.naturalHeight; } });
              } catch (e) {}
              // Gambar foto menutupi area video persis selama handler
              // berjalan, supaya tidak ada preview hitam berkedip.
              try {
                var parent = video.parentElement;
                if (parent) {
                  if (window.getComputedStyle &&
                      getComputedStyle(parent).position === 'static') {
                    parent.style.position = 'relative';
                  }
                  var overlay = document.createElement('img');
                  overlay.id = 'semoga-native-photo-overlay';
                  overlay.src = dataURL;
                  overlay.style.cssText = 'position:absolute;inset:0;' +
                    'width:100%;height:100%;object-fit:cover;';
                  parent.appendChild(overlay);
                  setTimeout(function () {
                    if (overlay.parentElement) {
                      overlay.parentElement.removeChild(overlay);
                    }
                  }, 1500);
                }
              } catch (e) {}
            }
            var clicked = clickWebShutter();
            setTimeout(function () {
              if (!clicked || photoStateSnapshot() === before) {
                // Handler tidak menghasilkan apa-apa yang teramati:
                // injeksi langsung + preview di form.
                injectPhotoDirect(dataURL);
                showNativePhotoPreview(dataURL);
              }
              finish();
            }, 700);
          }, 300);
        };
        img.onerror = function () {
          if (settled) { return; }
          settled = true;
          clearTimeout(guard);
          fallbackInject();
        };
        img.src = dataURL;
      }
      window.__semogaPhotoResult = function (dataURL) {
        photoSessionActive = false;
        photoDelivered = true;
        // Kamera tidak tampil lagi sendiri setelah foto terpasang;
        // jepret ulang hanya lewat ketukan pengguna.
        photoRequireTapAfter = Date.now();
        var list = photoPending; photoPending = [];
        deliverPhoto(dataURL, list, function () {
          closePhotoModalThenEnd();
          setTimeout(sweepPhotoErrorsBriefly, 200);
        });
      };
      window.__semogaPhotoCancel = function () {
        photoSessionActive = false;
        photoRequireTapAfter = Date.now();
        var list = photoPending; photoPending = [];
        // Tutup modal kamera web dulu, baru tolak promise, lalu sapu
        // dialog error kamera yang mungkin muncul akibat penolakan:
        // pengguna kembali bersih ke form, tanpa blank hitam.
        closePhotoModalThenEnd();
        setTimeout(function () {
          rejectList(list, 'NotAllowedError',
            'Kamera foto native ditutup pengguna.');
          sweepPhotoErrorsBriefly();
        }, 400);
      };

      // Buka scanner native SEKETIKA dari ketukan (v1.1.19),
      // tanpa menunggu webapp sama sekali. Fallback 300 ms
      // v1.1.18 masih bergantung pada webapp dan pada ketukan
      // yang terdeteksi; di perangkat buka-ulang sesudah X tetap
      // delay parah. Sekarang ketukan tombol scan langsung
      // membuka native di tick yang sama; klik tetap diteruskan
      // ke webapp (tidak di-preventDefault) supaya modalnya
      // terbuka tersembunyi sebagai jalur injeksi hasil, dan
      // getUserMedia webapp yang menyusul bergabung ke sesi ini
      // (sessionActive). Bila native tidak mengakui tampil dalam
      // 2,5 detik, sesi direset dan dibuka ulang sekali.
      function openNativeScannerNow(isRetry) {
        sessionActive = true;
        sessionOpenedAt = Date.now();
        sessionAcked = false;
        suppressUntil = 0;
        try {
          window.webkit.messageHandlers.scanner.postMessage(
            { action: 'open' });
        } catch (e) {
          sessionActive = false;
          sessionOpenedAt = 0;
          return false;
        }
        var openedAt = sessionOpenedAt;
        setTimeout(function () {
          if (sessionActive && !sessionAcked &&
              sessionOpenedAt === openedAt) {
            // Presentasi native tidak terkonfirmasi: jangan biarkan
            // sessionActive menahan buka-ulang selamanya.
            sessionActive = false;
            sessionOpenedAt = 0;
            rejectAll('AbortError',
              'Scanner native tidak terkonfirmasi tampil.');
            if (!isRetry) { openNativeScannerNow(true); }
          }
        }, 2500);
        return true;
      }
      window.__semogaScannerPresented = function () {
        sessionAcked = true;
      };
      window.__semogaScanResult = function (value) {
        // Tutup sesi + mulai jendela abaikan SEBELUM injeksi: handler OK
        // webapp bisa langsung mencoba membuka kamera lagi secara
        // sinkron, dan percobaan itu harus tertahan jendela ini.
        sessionActive = false;
        sessionOpenedAt = 0;
        sessionAcked = false;
        lastScanTapAt = 0;
        lastScanFinishAt = Date.now();
        suppressUntil = Date.now() + 2000;
        var sessionPending = pending; pending = [];
        var generation = visualGeneration;
        var done = injectResult(value);
        if (!done) {
          setTimeout(function () {
            // Jangan injeksi ulang ke modal sesi scanner berikutnya.
            if (!sessionActive && generation === visualGeneration) {
              injectResult(value);
            }
          }, 300);
        }
        lastScanFinishAt = Date.now();
        suppressUntil = Date.now() + 2000;
        // Reject di bawah bisa memicu toast "Kamera barcode tidak
        // dapat dibuka." padahal scan berhasil: sapu toast-nya.
        sweepScannerErrorsBriefly();
        // Reject SETELAH injeksi + klik OK berjalan, hanya promise sesi
        // ini. Class sesi visual tetap aktif selama penolakan ini,
        // supaya modal yang berubah jadi keadaan error akibat reject
        // tetap tersembunyi.
        setTimeout(function () {
          rejectList(sessionPending, 'AbortError', 'Scanner native selesai, stream web tidak dipakai.');
        }, done ? 450 : 800);
        // Beri handler OK waktu menutup modalnya sendiri, lalu pastikan
        // tertutup sebelum class sesi dibersihkan. Generasi sesi ini
        // diteruskan (v1.1.16): bila pengguna membuka scanner lagi
        // sebelum timer jalan, cleanup lama tidak menyentuh sesi baru
        // di modul scanner mana pun.
        setTimeout(function () {
          closeModalThenEndSession(generation);
        }, done ? 700 : 1100);
      };
      window.__semogaScanCancel = function () {
        sessionActive = false;
        sessionOpenedAt = 0;
        sessionAcked = false;
        lastScanTapAt = 0;
        lastScanFinishAt = Date.now();
        // Suppress batal cukup pendek: hanya menahan pemicu ulang
        // otomatis webapp sesaat, bukan ketukan pengguna berikutnya
        // (ketukan sesudah lastScanFinishAt selalu eksplisit).
        suppressUntil = Date.now() + 600;
        // Bersihkan modal/backdrop/flag SEKETIKA sebelum reject,
        // supaya ikon scanner bisa langsung diketuk lagi; reject
        // sesudahnya hanya memicu handler error webapp yang modal/
        // toast-nya disapu penjaga ringan di atas.
        endSessionImmediatelyAfterCancel();
        lastScanFinishAt = Date.now();
        suppressUntil = Date.now() + 600;
        rejectAll('NotAllowedError', 'Scanner native ditutup pengguna.');
        sweepScannerErrorsBriefly();
      };

      // Chrome halaman (v1.1.20): header/nav/drawer/sidebar/navigasi
      // bawah. Tombol di sini (kembali, menu, lonceng, avatar, judul)
      // BUKAN tombol scan — dulu heuristik ikon-saja di halaman
      // scanner menganggap tombol ikon apa pun sebagai tombol scan,
      // jadi ketukan tombol header kadang membuka kamera (Susun
      // Rak). Header mobile bisa div fixed/sticky tanpa class
      // main-header, jadi dikenali juga dari struktur: leluhur
      // header/nav/banner, class header/navbar/topbar/appbar, atau
      // leluhur fixed/sticky yang menempel di tepi atas viewport.
      function chromeAncestor(el) {
        if (!el || !el.closest) { return null; }
        // Di dalam modal scanner, <header>/top-bar modal bukan
        // chrome halaman (v1.1.22) — menganggapnya chrome membuat
        // modal web lolos penyembunyian dan tampil lagi.
        if (scannerModalAncestor(el)) { return null; }
        var hit = el.closest(
          'header, nav, [role="banner"], [role="navigation"], ' +
          '.main-header, .navbar, .topbar, .top-bar, .app-header, ' +
          '.mobile-header, .app-bar, .bottom-nav, .bottom-bar, ' +
          '.tab-bar, .mobile-nav, .nav-bottom, .main-sidebar, ' +
          '.sidebar, .drawer');
        if (hit) { return hit; }
        var node = el;
        for (var depth = 0; node && depth < 8; depth++) {
          var cls = ((node.className && String(node.className)) || '')
            .toLowerCase();
          if (/(^|[-_ ])(header|navbar|topbar|top-bar|appbar|app-bar|tabbar|tab-bar|bottom-bar|mobile-nav|nav-bottom)([-_ ]|$)/.test(cls)) {
            return node;
          }
          try {
            var style = window.getComputedStyle
              ? getComputedStyle(node) : null;
            if (style && (style.position === 'fixed' ||
                          style.position === 'sticky') &&
                node.getBoundingClientRect) {
              var rect = node.getBoundingClientRect();
              // Bilah atas kecil saja: modal scanner fullscreen
              // juga fixed di tepi atas, tapi tingginya sepenuh
              // layar dan bukan chrome header.
              // Header dua baris sampai ~200px tetap chrome;
              // modal scanner (video/textbox manual/judul Scanner)
              // tidak pernah chrome walau fixed di tepi atas.
              if (rect.top <= 8 && rect.height > 0 &&
                  rect.height <= 200 &&
                  rect.width >= (window.innerWidth || 0) * 0.6 &&
                  !(node.querySelector &&
                    (node.querySelector('video') ||
                     manualInputIn(node))) &&
                  !hasScannerTitleText(node.textContent || '')) {
                return node;
              }
            }
          } catch (e) {}
          node = node.parentElement;
        }
        return null;
      }
      function isNavChrome(el) {
        // Navigasi bawah/drawer/sidebar murni menu pindah halaman:
        // item "Scan" di sana membuka halaman scanout, bukan kamera.
        // Varian class lain (tab-bar/bottom-bar/mobile-nav/offcanvas)
        // dan bilah bawah fixed berisi tautan scanout + menu lain
        // juga navigasi, walau itemnya button bukan anchor
        // (audit v1.1.21). Bilah aksi bawah berisi tombol Scan
        // Barcode tanpa tautan menu tidak ikut tersaring.
        if (!el || !el.closest) { return false; }
        if (el.closest(
            '.bottom-nav, .bottom-bar, .tab-bar, .mobile-nav, ' +
            '.nav-bottom, .main-sidebar, .sidebar, .drawer, ' +
            '.offcanvas, .side-menu, .mobile-menu, ' +
            '[class*="bottom-nav"], [class*="tab-bar"], ' +
            '[class*="drawer"], [class*="offcanvas"]')) {
          return true;
        }
        var node = el.parentElement;
        for (var depth = 0; node && depth < 5; depth++) {
          try {
            var style = window.getComputedStyle
              ? getComputedStyle(node) : null;
            if (style && style.position === 'fixed' &&
                node.getBoundingClientRect) {
              var rect = node.getBoundingClientRect();
              var vh = window.innerHeight || 0;
              if (vh && rect.bottom >= vh - 8 && rect.height > 0 &&
                  rect.height <= 120 &&
                  rect.width >= (window.innerWidth || 0) * 0.6) {
                var links = node.querySelectorAll('a[href]');
                var hasScanout = false;
                for (var i = 0; i < links.length; i++) {
                  var href = links[i].getAttribute('href') || '';
                  if (href.indexOf('scanout') !== -1) {
                    hasScanout = true;
                  }
                }
                return hasScanout && links.length >= 3;
              }
            }
          } catch (e) {}
          node = node.parentElement;
        }
        return false;
      }
      function isNavigationLink(el) {
        // Anchor ke halaman lain = navigasi, bukan pemicu scanner,
        // walau labelnya mengandung scan (mis. menu "Scan Out").
        if (!el || el.tagName !== 'A') { return false; }
        var href = (el.getAttribute && el.getAttribute('href')) || '';
        if (!href || href.charAt(0) === '#' ||
            /^javascript:/i.test(href)) { return false; }
        try {
          var url = new URL(href, window.location.href);
          return url.pathname !== window.location.pathname;
        } catch (e) { return false; }
      }
      function isScanButtonElement(el) {
        if (!el) { return false; }
        if (isNavChrome(el) || isNavigationLink(el)) { return false; }
        var label = (el.textContent || '').replace(/\\s+/g, ' ')
          .trim().toLowerCase();
        if (label.indexOf('cctv') !== -1 ||
            label.indexOf('video packing') !== -1 ||
            /selfie|keberangkatan|kepulangan/.test(label)) {
          return false;
        }
        var titleAttr = (((el.getAttribute && el.getAttribute('title')) || '') +
          ' ' + ((el.getAttribute && el.getAttribute('aria-label')) || ''))
          .toLowerCase();
        // Tombol bukan pemicu scanner walau memuat kata scan/barcode
        // (audit v1.1.21, semua menu): riwayat/hasil/rekap/laporan
        // scan membuka halaman data, cetak/print/label barcode
        // mencetak label — bukan membuka kamera.
        var nonScanWords = ['riwayat', 'history', 'hasil scan',
          'rekap', 'laporan', 'log scan', 'cetak', 'print',
          'label barcode'];
        for (var nw = 0; nw < nonScanWords.length; nw++) {
          if (label.indexOf(nonScanWords[nw]) !== -1 ||
              titleAttr.indexOf(nonScanWords[nw]) !== -1) {
            return false;
          }
        }
        if (titleAttr.indexOf('cctv') !== -1 ||
            titleAttr.indexOf('video packing') !== -1 ||
            /selfie|keberangkatan|kepulangan/.test(titleAttr)) {
          return false;
        }
        // Teks scan eksplisit dan pendek: "Scan Barang", "Scan
        // Barcode", "Scan Resi", "Scanner ...". Label panjang
        // (judul header/container yang memuat kata scan di tengah
        // teks lain) bukan tombol scan.
        var explicitText =
          (label.length <= 40 &&
           /(^|[^a-z])scan(ner)?([^a-z]|$)/.test(label)) ||
          (titleAttr.length <= 40 &&
           /(^|[^a-z])(scan(ner)?|barcode)([^a-z]|$)/.test(titleAttr));
        var clsId = ((el.className && String(el.className)) + ' ' +
                     (el.id || '')).toLowerCase();
        var inner = '';
        try { inner = (el.innerHTML || '').toLowerCase(); } catch (e) {}
        // Tombol printer/pengaturan printer/Bluetooth di POS bukan
        // tombol scan (v1.1.23): membuka Pengaturan Printer Kasir
        // malah membuka kamera. Ikon printer (fa-print) di toolbar/
        // header POS lolos heuristik ikon/barcode di bawah, jadi
        // saring eksplisit dari label/title/class/ikon sebelum
        // cabang mana pun. Tombol "Scan Barang" tidak memuat kata
        // ini dan tetap membuka scanner + denyutan.
        if (/(printer|fa-print|bluetooth|pengaturan printer)/.test(
              label + ' ' + titleAttr + ' ' + clsId + ' ' + inner)) {
          return false;
        }
        if (chromeAncestor(el)) {
          // Di header hanya tombol scan eksplisit yang membuka
          // native (mis. "Scan Resi" di header scanout); ikon
          // kembali/menu/lonceng/avatar dan judul selalu normal.
          // Tombol scan ikon-saja berclass/berikon barcode yang
          // jelas juga sah (v1.1.22): toolbar pencarian sticky di
          // Daftar Barang terbaca sebagai chrome struktural,
          // sehingga ketukan ikon scan-nya tidak lagi membuka
          // native dan modal web tampil sendiri.
          return explicitText ||
            clsId.indexOf('scan') !== -1 ||
            clsId.indexOf('barcode') !== -1 ||
            inner.indexOf('fa-barcode') !== -1 ||
            inner.indexOf('fa-qrcode') !== -1;
        }
        if (explicitText) { return true; }
        return clsId.indexOf('scan') !== -1 ||
          clsId.indexOf('barcode') !== -1 ||
          inner.indexOf('fa-barcode') !== -1 ||
          inner.indexOf('fa-qrcode') !== -1 ||
          (isScannerPage() && inner.indexOf('barcode') !== -1) ||
          // Ikon-saja di samping kotak pencarian (Daftar Barang):
          // label kosong, isinya SVG/ikon, bukan tombol cari, dan
          // BUKAN chrome header (sudah disaring chromeAncestor di
          // atas — inilah yang dulu membuat tombol header membuka
          // kamera di halaman scanner).
          (isScannerPage() && label === '' &&
           (inner.indexOf('<svg') !== -1 ||
            inner.indexOf('<i') !== -1 ||
            inner.indexOf('icon') !== -1) &&
           inner.indexOf('fa-search') === -1 &&
           inner.indexOf('magnif') === -1 &&
           clsId.indexOf('search') === -1 &&
           // Ikon aksi lain di halaman scanner (edit/hapus/filter/
           // cetak/lonceng/menu/dll di baris tabel atau toolbar
           // modul mana pun) bukan tombol scan (v1.1.21).
           !/(fa-(edit|trash|filter|sort|print|bell|bars|eye|plus|download|upload|refresh|ellipsis|cog|times|arrow|chevron)|edit|hapus|delete|filter|cetak|print|setting|bell|menu|kembali|tutup|tambah|lihat|detail|download|upload)/.test(
             clsId + ' ' + titleAttr + ' ' + inner));
      }
      // Sembunyikan modal sedini mungkin: saat tombol scan diketuk
      // (capture, sebelum modal dibuat). Label dicocokkan longgar
      // karena tombol bisa memuat ikon + teks.
      document.addEventListener('click', function (event) {
        if (bridgeProgrammaticClick) { return; }
        // Ketukan header native (lonceng/avatar/brand) diteruskan
        // programatik oleh bridge header (v1.1.20): jangan pernah
        // diperlakukan sebagai ketukan tombol scan.
        if (window.__semogaSuppressScanTapUntil &&
            Date.now() < window.__semogaSuppressScanTapUntil) {
          return;
        }
        lastUserTapAt = Date.now();
        // WhatsApp Scan QR: tidak disentuh sama sekali.
        if (isWhatsAppScanPage()) { return; }
        var el = event.target && event.target.closest
          ? event.target.closest('button, a, [role="button"]') : null;
        // Ketukan printer/pengaturan printer/Bluetooth (v1.1.23):
        // bukan ketukan scan sama sekali, termasuk bila ikonnya
        // bukan <button> — jangan sampai penyelamatan overlay di
        // bawah mengubahnya jadi ketukan tombol scan.
        if (event.target && event.target.closest &&
            event.target.closest(
              '[class*="printer"], [id*="printer"], ' +
              '[class*="bluetooth"], [id*="bluetooth"], ' +
              '[title*="Printer"], [aria-label*="Printer"], ' +
              '[title*="printer"], [aria-label*="printer"]')) {
          return;
        }
        // Jepret ulang / coba lagi setelah foto terpasang atau kamera
        // dibatalkan: ketukan tombol jepret atau area preview video
        // membuka kamera foto native lagi, bukan handler jepret web
        // (stream web-nya kosong/tidak ada).
        if (!programmaticShutterClick && !photoSessionActive &&
            !isScannerPage() &&
            (photoDelivered || photoRequireTapAfter) &&
            (isShutterElement(el) ||
             (event.target && event.target.tagName === 'VIDEO'))) {
          event.preventDefault();
          event.stopPropagation();
          openPhotoSession(isSelfieContext() ? 'user' : 'environment');
          return;
        }
        // Ketukan tertelan sisa overlay tak terlihat (v1.1.19):
        // backdrop/wrapper modal scanner yang tertinggal sesudah X
        // menutupi tombol scan, target klik jadi overlay itu dan
        // deteksi ketukan tidak pernah jalan — buka-ulang macet
        // walau tombolnya terlihat. Cari tombol scan di bawah
        // titik ketuk; overlay di atasnya dinetralkan, lalu
        // ketukan diperlakukan sebagai ketukan tombol scan itu
        // (handler webapp dipicu programatik di bawah supaya
        // modalnya tetap terbuka sebagai jalur injeksi hasil).
        var rescuedScanButton = null;
        // Penyelamatan hanya bila ketukan TIDAK mengenai elemen
        // interaktif sungguhan (target = sisa overlay tak terlihat)
        // atau mengenai sisa modal paksa-sembunyi. Bila pengguna
        // mengetuk tombol lain yang sah — tombol header kembali/
        // menu/lonceng/avatar — ketukan itu milik tombol tersebut;
        // mencari tombol scan di bawah titik ketuk (v1.1.19) membuat
        // ketukan header kadang membuka kamera bila tombol scan
        // kebetulan berada di bawah header pada koordinat itu.
        var tapOnLeftover = !!(event.target && event.target.closest &&
          event.target.closest(
            '[data-semoga-force-hidden], .semoga-scanner-hidden, ' +
            '[data-semoga-overlay-neutralized]'));
        if ((!el || tapOnLeftover) && !isScanButtonElement(el) &&
            !(event.target && chromeAncestor(event.target)) &&
            document.elementsFromPoint &&
            typeof event.clientX === 'number') {
          try {
            var stack = document.elementsFromPoint(
              event.clientX, event.clientY) || [];
            for (var si = 0; si < stack.length; si++) {
              var cand = stack[si].closest
                ? stack[si].closest('button, a, [role="button"]')
                : null;
              if (cand && isScanButtonElement(cand)) {
                // Ada elemen interaktif lain yang sah di atas tombol
                // scan pada titik ini: ketukan milik elemen itu.
                var blockedByInteractive = false;
                for (var sk = 0; sk < si; sk++) {
                  var above = stack[sk].closest
                    ? stack[sk].closest(
                        'button, a, [role="button"], input, select, ' +
                        'textarea, label')
                    : null;
                  if (above && above !== cand &&
                      !above.closest(
                        '[data-semoga-force-hidden], ' +
                        '.semoga-scanner-hidden')) {
                    blockedByInteractive = true;
                    break;
                  }
                }
                if (blockedByInteractive) { break; }
                rescuedScanButton = cand;
                for (var sj = 0; sj < si; sj++) {
                  var over = stack[sj];
                  if (over !== cand && !cand.contains(over) &&
                      over !== document.body &&
                      over !== document.documentElement &&
                      !isChromeElement(over)) {
                    // Permanen tidak menerima ketukan: elemen ini
                    // terbukti menelan ketukan tombol scan, dan
                    // tidak boleh dipulihkan restoreForceHidden()
                    // di ketukan yang sama.
                    try {
                      over.setAttribute(
                        'data-semoga-overlay-neutralized', '1');
                    } catch (e) {}
                    over.style.setProperty(
                      'pointer-events', 'none', 'important');
                  }
                }
                el = cand;
                break;
              }
            }
          } catch (e) {}
        }
        if (!el) { return; }
        var label = (el.textContent || '').replace(/\\s+/g, ' ').trim().toLowerCase();
        var titleAttr = ((el.getAttribute('title') || '') + ' ' +
          (el.getAttribute('aria-label') || '')).toLowerCase();
        if (/selfie|keberangkatan|kepulangan/.test(label) ||
            /selfie|keberangkatan|kepulangan/.test(titleAttr)) {
          // Selfie absensi: tandai konteks foto native kamera
          // depan dan sembunyikan modal kamera web sedini mungkin.
          // Klik TIDAK dicegah: webapp tetap membuka modalnya
          // untuk handler hasil foto, tapi tidak terlihat.
          lastSelfieTapAt = Date.now();
          lastScanTapAt = 0;
          beginPhotoVisual();
          return;
        }
        if (label.indexOf('cctv') !== -1 ||
            label.indexOf('video packing') !== -1 ||
            titleAttr.indexOf('cctv') !== -1 ||
            titleAttr.indexOf('video packing') !== -1) {
          // CCTV Video Packing: pengecualian total (v1.1.7). Jangan
          // mulai sesi visual penyembunyi modal; bersihkan sisa sesi
          // scanner bila ada supaya modal CCTV tampil apa adanya.
          lastCctvTapAt = Date.now();
          lastScanTapAt = 0;
          if (visualSession) { endVisualSession(); }
          return;
        }
        // Satu-satunya penentu tombol scan (v1.1.20): fungsi yang
        // sama dengan penyelamatan overlay, sudah menyaring chrome
        // header/nav/drawer dan link navigasi. Dulu handler ini
        // punya daftar pola sendiri yang lebih longgar (label/class
        // mengandung scan apa pun, ikon apa pun di halaman scanner)
        // sehingga tombol header ikut membuka kamera.
        var isScanButton = isScanButtonElement(el);
        if (isScanButton) {
          lastScanTapAt = Date.now();
          lastCctvTapAt = 0;
          // Ketukan eksplisit pengguna selalu boleh membuka scanner
          // lagi, walau baru saja scan berhasil/batal: jendela
          // suppress hanya untuk pemicu ulang otomatis webapp.
          // Tanpa ini buka-ulang cepat ditolak AbortError dan
          // webapp menampilkan toast "Kamera barcode tidak dapat
          // dibuka."
          suppressUntil = 0;
          // Denyutan saat tombol scan diketuk, sama di semua modul
          // termasuk POS (v1.1.18). Dulu hanya Daftar Barang yang
          // terasa berdenyut; POS tidak, karena ketukannya tidak
          // terdeteksi dan tidak ada haptic ketukan sama sekali.
          try {
            window.webkit.messageHandlers.scanner.postMessage(
              { action: 'haptic' });
          } catch (e) {}
          // Pulihkan modal/backdrop yang sesi sebelumnya dipaksa
          // sembunyi SEBELUM handler webapp membuka modal lagi
          // (handler capture ini jalan lebih dulu): tanpa ini
          // display:none !important tertinggal mengalahkan style
          // tampil webapp dan handler bukanya macet (v1.1.19).
          restoreForceHidden();
          beginVisualSession();
          // Buka native SEKETIKA dari ketukan (v1.1.19), tanpa
          // menunggu getUserMedia webapp sama sekali — fallback
          // 300 ms v1.1.18 terbukti masih delay parah di
          // perangkat. Klik asli tetap diteruskan ke webapp
          // supaya modalnya terbuka tersembunyi sebagai jalur
          // injeksi hasil; getUserMedia yang menyusul bergabung
          // ke sesi ini. Ketukan yang sampai ke webview berarti
          // scanner native tidak menutupi layar: sessionActive
          // lama yang masih true adalah flag nyangkut dan
          // direset, bukan menahan buka-ulang ini.
          if (sessionActive && sessionOpenedAt &&
              Date.now() - sessionOpenedAt > 1000) {
            sessionActive = false;
            sessionOpenedAt = 0;
            rejectAll('AbortError', 'Sesi scanner lama direset.');
          }
          if (!sessionActive) {
            openNativeScannerNow();
          }
          if (rescuedScanButton) {
            // Ketukan asli tertelan overlay: picu handler webapp
            // secara programatik supaya modal scannernya terbuka
            // (tersembunyi) sebagai jalur injeksi hasil.
            bridgeClick(rescuedScanButton);
          }
        }
      }, true);

      navigator.mediaDevices.getUserMedia = function (constraints) {
        var wantsVideo = !!(constraints && constraints.video);
        if (!wantsVideo) {
          if (original) { return original(constraints); }
          return Promise.reject(makeError('NotSupportedError', 'getUserMedia tidak tersedia.'));
        }
        if (isWhatsAppScanPage()) {
          // WhatsApp Scan QR pairing: kamera asli webview.
          if (original) { return original(constraints); }
          return Promise.reject(makeError('NotSupportedError',
            'getUserMedia tidak tersedia.'));
        }
        if (isCctvContext()) {
          // CCTV Video Packing: video kontinu + scanner resi bawaan
          // + rekaman otomatis webapp berjalan apa adanya lewat
          // kamera asli webview. Tidak dialihkan ke scanner/foto
          // native, modalnya tidak disembunyikan.
          if (original) { return original(constraints); }
          return Promise.reject(makeError('NotSupportedError',
            'getUserMedia tidak tersedia.'));
        }
        if (sessionActive && !sessionAcked && sessionOpenedAt &&
            Date.now() - sessionOpenedAt > 2500) {
          // Sesi lama tidak pernah terkonfirmasi tampil: reset,
          // jangan biarkan modal web menunggu kamera selamanya
          // ("Menghubungkan kamera...", v1.1.22).
          sessionActive = false;
          sessionOpenedAt = 0;
          rejectAll('AbortError',
            'Sesi scanner lama tidak terkonfirmasi tampil.');
        }
        if (sessionActive) {
          // Gabung sesi yang jalan, tapi modal web tetap wajib
          // sembunyi: dulu cabang ini langsung menahan promise
          // tanpa memulai sesi visual, jadi bila ketukan tidak
          // terdeteksi modal tampil apa adanya.
          if (!visualSession) { beginVisualSession(); }
          else { sweepScannerOverlays(); }
          return new Promise(function (resolve, reject) {
            pending.push({ resolve: resolve, reject: reject });
          });
        }
        if (!isScannerContext()) {
          // Konteks foto (kunjungan/dropship/salesman/dll): kamera
          // foto native full-screen, bukan scanner dan bukan kamera
          // web. Setelah batal/hasil, kamera tidak tampil lagi
          // sendiri tanpa ketukan pengguna (anti-loop halaman
          // kunjungan yang menyalakan kamera otomatis).
          if (photoSessionActive) {
            return new Promise(function (resolve, reject) {
              photoPending.push({ resolve: resolve, reject: reject });
            });
          }
          if (!isSelfieContext() && photoRequireTapAfter &&
              lastUserTapAt <= photoRequireTapAfter) {
            return Promise.reject(makeError('NotAllowedError',
              'Kamera foto native ditutup pengguna.'));
          }
          return new Promise(function (resolve, reject) {
            photoPending.push({ resolve: resolve, reject: reject });
            var facing = facingFromConstraints(constraints);
            if (isSelfieContext() && facing !== 'user' &&
                !(constraints.video && typeof constraints.video === 'object' &&
                  constraints.video.facingMode)) {
              facing = 'user';
            }
            if (!openPhotoSession(facing)) {
              var list = photoPending; photoPending = [];
              rejectList(list, 'AbortError',
                'Bridge kamera foto native tidak tersedia.');
            }
          });
        }
        // Modal scanner web tidak boleh terlihat sama sekali:
        // sembunyikan berlapis sekarang juga, sebelum scanner native
        // tampil (presentasi native tanpa animasi, latar hitam opak).
        // Ketukan pengguna sesudah sesi terakhir selesai = buka-ulang
        // eksplisit, walau tombol ikonnya lolos deteksi tombol scan:
        // jangan ditelan suppress. Pemicu ulang otomatis webapp
        // tidak didahului ketukan baru, jadi tetap tertahan.
        if (Date.now() < suppressUntil &&
            lastUserTapAt > lastScanFinishAt &&
            Date.now() - lastUserTapAt < 3000) {
          suppressUntil = 0;
        }
        beginVisualSession();
        if (Date.now() < suppressUntil) {
          // Pemicu ulang otomatis webapp sesaat setelah hasil/batal
          // (ketukan eksplisit pengguna sudah membersihkan
          // suppressUntil di handler klik). Jangan di-reject:
          // penolakan itulah yang memunculkan toast "Kamera barcode
          // tidak dapat dibuka." Selesaikan dengan stream kosong,
          // sapu toast error, dan biarkan cleanup menutup modal web.
          sweepScannerErrorsBriefly();
          var suppressGeneration = visualGeneration;
          setTimeout(function () {
            closeModalThenEndSession(suppressGeneration);
          }, 300);
          try {
            return Promise.resolve(new MediaStream());
          } catch (e) {
            return Promise.reject(makeError('AbortError',
              'Scanner native baru selesai, pemicu ulang diabaikan.'));
          }
        }
        return new Promise(function (resolve, reject) {
          pending.push({ resolve: resolve, reject: reject });
          if (!openNativeScannerNow()) {
            rejectAll('AbortError', 'Bridge scanner native tidak tersedia.');
            closeModalThenEndSession();
          }
        });
      };
    })();
    """

    /// Bridge mode tema (v1.1.4): hanya melaporkan mode terang/gelap
    /// halaman, BUKAN warna persisnya. Warna header/strip/latar diambil
    /// native dari palette tetap (putih / slate #1E293B / navy
    /// #0F1D3A), jadi stabil dan tidak berubah di tengah navigasi.
    /// Mode dibaca dari penanda eksplisit webapp (class/data-theme
    /// gelap/terang di html/body), lalu luminansi latar body, lalu
    /// meta theme-color, terakhir prefers-color-scheme.
    /// v1.1.37: bridge ini juga melaporkan modal/popup yang sedang
    /// terbuka beserta warna backdrop-nya, supaya strip status bar
    /// native ikut digelapkan backdrop seperti halaman di belakang
    /// modal (laporan popup Pengaturan Printer Kasir di POS: strip
    /// atas tetap putih terang padahal halaman sudah digelapkan).
    /// Modal tutup: strip kembali ke warna palette halaman.
    private static let themeBridgeScript = """
    (function () {
      if (window.__semogaThemeInstalled) { return; }
      window.__semogaThemeInstalled = true;
      var lastSent = null;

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
      function isDarkColor(c) {
        return !!c && (0.299 * c.r + 0.587 * c.g + 0.114 * c.b) < 128;
      }
      function normalizePreference(value) {
        value = String(value || '').trim().toLowerCase();
        if (value === 'light' || value === 'terang') { return 'light'; }
        if (value === 'dark' || value === 'gelap') { return 'dark'; }
        if (value === 'auto' || value === 'automatic' ||
            value === 'otomatis' || value === 'system' ||
            value === 'sistem') { return 'auto'; }
        return null;
      }
      // Preferensi tema PILIHAN PENGGUNA di webapp (v1.1.43).
      // Webapp menyimpan themeMode/theme (dan sebagian halaman
      // lama membaca theme_mode): light/dark adalah pilihan
      // manual, auto mengikuti sistem. Class dark-mode/
      // light-mode adalah HASIL penerapan tema, bukan pilihan,
      // jadi tidak dipakai di sini — hasil auto yang gelap
      // tidak boleh mengunci native ke gelap, dan sebaliknya.
      function themePreference() {
        try {
          var stored = normalizePreference(
            window.localStorage.getItem('themeMode') ||
            window.localStorage.getItem('theme') ||
            window.localStorage.getItem('theme_mode'));
          if (stored) { return stored; }
        } catch (e) {}
        var els = [document.documentElement, document.body];
        for (var i = 0; i < els.length; i++) {
          var el = els[i];
          if (!el || !el.getAttribute) { continue; }
          var attr = normalizePreference(
            el.getAttribute('data-theme-mode') ||
            el.getAttribute('data-color-mode') ||
            el.getAttribute('data-theme') ||
            el.getAttribute('data-bs-theme'));
          if (attr) { return attr; }
        }
        // Deklarasi color-scheme tunggal adalah pilihan manual;
        // "light dark" berarti otomatis mengikuti sistem.
        var declared = '';
        var meta = document.querySelector(
          'meta[name="color-scheme"]');
        if (meta) { declared = meta.getAttribute('content') || ''; }
        if (!declared && window.getComputedStyle &&
            document.documentElement) {
          declared = getComputedStyle(document.documentElement)
            .colorScheme || '';
        }
        declared = String(declared).toLowerCase();
        var hasLight = /(^|\\s)light(\\s|$)/.test(declared);
        var hasDark = /(^|\\s)dark(\\s|$)/.test(declared);
        if (hasLight && hasDark) { return 'auto'; }
        if (hasLight) { return 'light'; }
        if (hasDark) { return 'dark'; }
        return null;
      }
      function explicitMode() {
        var els = [document.documentElement, document.body];
        for (var i = 0; i < els.length; i++) {
          var el = els[i];
          if (!el) { continue; }
          var theme = (el.getAttribute && (el.getAttribute('data-theme') ||
            el.getAttribute('data-bs-theme') || '')) || '';
          theme = theme.toLowerCase();
          if (theme === 'dark') { return true; }
          if (theme === 'light') { return false; }
          var cls = ' ' + (el.className && el.className.baseVal !== undefined
            ? el.className.baseVal : (el.className || '')) + ' ';
          if (/\\s(dark|dark-mode|theme-dark)\\s/.test(cls)) { return true; }
          if (/\\s(light|light-mode|theme-light)\\s/.test(cls)) { return false; }
        }
        return null;
      }
      function backgroundOf(el) {
        if (!el || !window.getComputedStyle) { return null; }
        return parseColor(getComputedStyle(el).backgroundColor);
      }
      function metaIsDark() {
        var metas = document.querySelectorAll('meta[name="theme-color"]');
        for (var i = 0; i < metas.length; i++) {
          var media = metas[i].getAttribute('media');
          if (media) {
            try {
              if (!window.matchMedia(media).matches) { continue; }
            } catch (e) {}
          }
          var color = parseColor(metas[i].getAttribute('content'));
          if (color) { return isDarkColor(color); }
        }
        return null;
      }
      function detectDark() {
        // v1.1.43: pilihan manual webapp menang mutlak. Mode
        // light tidak pernah dilaporkan gelap hanya karena
        // class/latar halaman sempat gelap, dan native mematok
        // prefers-color-scheme ke light sehingga skrip webapp
        // yang membaca media query tidak membalik halaman.
        var preference = themePreference();
        if (preference === 'light') { return false; }
        if (preference === 'dark') { return true; }
        // v1.1.41: latar halaman TERUKUR didahulukan. Class
        // dark/auto-dark bisa tertinggal dari halaman/modal
        // sebelumnya (PJAX) dan membuat halaman terang
        // terdeteksi gelap; sebaliknya halaman yang benar-benar
        // gelap latarnya memang gelap. Penanda eksplisit hanya
        // dipakai bila latar tidak terbaca (transparan).
        var body = backgroundOf(document.body) ||
          backgroundOf(document.documentElement);
        if (body) { return isDarkColor(body); }
        var mode = explicitMode();
        if (mode !== null) { return mode; }
        var meta = metaIsDark();
        if (meta !== null) { return meta; }
        try {
          return window.matchMedia('(prefers-color-scheme: dark)').matches;
        } catch (e) { return false; }
      }
      // Warna header halaman terukur (v1.1.41): elemen header
      // teratas yang terlihat dan berlatar opak; cadangan latar
      // body. Strip status bar native memakai warna persis ini,
      // bukan palette tebakan layout (strip Dropship sempat abu
      // gelap padahal header halamannya putih).
      var headerFound = false;
      function headerColor() {
        headerFound = false;
        var els = document.querySelectorAll(
          'header, .main-header, .mobile-header, .app-header, ' +
          '.topbar, .top-bar, [class*="header" i]');
        var best = null;
        var bestTop = 1e9;
        for (var i = 0; i < els.length; i++) {
          var el = els[i];
          var rect = el.getBoundingClientRect
            ? el.getBoundingClientRect() : null;
          // Hanya bilah header sungguhan di tepi atas layar
          // (v1.1.44): [class*=header] juga menangkap card-header/
          // modal-header biru terang di dalam konten, yang
          // membuat strip atas biru mencolok padahal header
          // halaman navy gelap.
          var cls = (el.className && el.className.toString()) || '';
          if (/card|modal|table|accordion|tab/i.test(cls)) {
            continue;
          }
          if (!rect || rect.width < (window.innerWidth || 0) * 0.9 ||
              rect.height < 36 || rect.height > 140) { continue; }
          if (rect.top < -4 || rect.top > 12) { continue; }
          var style = window.getComputedStyle
            ? getComputedStyle(el) : null;
          if (style && (style.display === 'none' ||
              style.visibility === 'hidden')) { continue; }
          var color = backgroundOf(el);
          if (!color) { continue; }
          if (rect.top < bestTop) { bestTop = rect.top; best = color; }
        }
        headerFound = !!best;
        return best || backgroundOf(document.body) ||
          backgroundOf(document.documentElement);
      }
      // --- Modal/popup terbuka + warna backdrop (v1.1.37) ---
      // Warna backdrop dibaca apa adanya (rgba + opacity elemen),
      // native yang mencampurnya di atas warna strip palette.
      function parseColorAlpha(text) {
        if (!text) { return null; }
        text = String(text).trim().toLowerCase();
        var m = text.match(/^rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*(?:,\\s*([0-9.]+)\\s*)?\\)$/);
        if (m) {
          return {
            r: +m[1], g: +m[2], b: +m[3],
            a: m[4] === undefined ? 1 : parseFloat(m[4])
          };
        }
        var hex = parseColor(text);
        if (hex) { hex.a = 1; return hex; }
        return null;
      }
      // Opacity efektif termasuk leluhur: sheet tertutup sering
      // hanya opacity-0 di wadahnya, elemen di dalamnya tetap
      // "terlihat" menurut style-nya sendiri (v1.1.45, strip
      // Detail Penjualan abu gelap padahal popup sudah tutup).
      function effectiveOpacity(el) {
        var opacity = 1;
        var node = el;
        while (node && node.nodeType === 1) {
          if (node.getAttribute &&
              node.getAttribute('aria-hidden') === 'true') {
            return 0;
          }
          var style = window.getComputedStyle
            ? getComputedStyle(node) : null;
          if (style) {
            if (style.display === 'none' ||
                style.visibility === 'hidden' ||
                style.visibility === 'collapse') {
              return 0;
            }
            var value = parseFloat(style.opacity || '1');
            if (!isNaN(value)) { opacity = opacity * value; }
            if (opacity <= 0.01) { return 0; }
          }
          node = node.parentElement;
        }
        return opacity;
      }
      function isVisible(el) {
        if (!el || !el.isConnected) { return false; }
        if (effectiveOpacity(el) <= 0.01) { return false; }
        var rect = el.getBoundingClientRect
          ? el.getBoundingClientRect() : null;
        if (rect && (rect.width <= 0 || rect.height <= 0)) { return false; }
        return true;
      }
      // Backdrop yang benar-benar menggelapkan strip harus
      // mencapai tepi atas viewport. pointer-events:none
      // BUKAN tanda tertutup (v1.1.54): backdrop sheet sering
      // click-through (klik ditangani wadahnya) sehingga tidak
      // muncul di elementsFromPoint dan dulu ditolak di sini,
      // strip jam tetap putih padahal halaman sudah blur+pudar
      // full. Lapisan tertutup dibedakan dari opacity efektif/
      // visibility/display di effectiveOpacity, bukan sentuhan.
      function reachesTop(el) {
        var rect = el.getBoundingClientRect
          ? el.getBoundingClientRect() : null;
        if (!rect || rect.top > 4) { return false; }
        return true;
      }
      // Warna pudar backdrop bisa datang dari backgroundColor,
      // gradient di backgroundImage, atau pseudo-element
      // ::before/::after (overlay blur sheet sering digambar
      // di pseudo-element, backgroundColor wadahnya transparan
      // sehingga deteksi lama melewatkannya, v1.1.54).
      function gradientColorOf(image) {
        if (!image || image === 'none') { return null; }
        var re = /rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*(?:,\\s*([0-9.]+)\\s*)?\\)/g;
        var m;
        var best = null;
        while ((m = re.exec(String(image).toLowerCase())) !== null) {
          var a = m[4] === undefined ? 1 : parseFloat(m[4]);
          if (a >= 0.01 && (!best || a > best.a)) {
            best = { r: +m[1], g: +m[2], b: +m[3], a: a };
          }
        }
        return best;
      }
      function styleBackdropColor(style) {
        if (!style) { return null; }
        var candidates = [
          parseColorAlpha(style.backgroundColor),
          gradientColorOf(style.backgroundImage)
        ];
        var opaque = null;
        for (var i = 0; i < candidates.length; i++) {
          var c = candidates[i];
          if (!c || c.a < 0.01) { continue; }
          if (c.a < 0.95) { return c; }
          if (!opaque) { opaque = c; }
        }
        return opaque;
      }
      function backdropColorOf(el) {
        if (!el || !window.getComputedStyle) { return null; }
        var opacity = effectiveOpacity(el);
        if (opacity <= 0.01) { return null; }
        var styles = [getComputedStyle(el)];
        try {
          styles.push(getComputedStyle(el, '::before'));
          styles.push(getComputedStyle(el, '::after'));
        } catch (e) {}
        var opaque = null;
        var hasBlur = false;
        for (var i = 0; i < styles.length; i++) {
          var style = styles[i];
          if (!style) { continue; }
          var filter = String(style.backdropFilter ||
            style.webkitBackdropFilter || '');
          if (/blur\\(/.test(filter)) { hasBlur = true; }
          var color = styleBackdropColor(style);
          if (!color) { continue; }
          // Alpha TARGET sesudah fade selesai (v1.1.55):
          // overlay native dianimasikan ke target ini dari
          // sinyal buka saja, tanpa sampling alpha per frame.
          // Warna rgba tembus pandang: alpha-nya sendiri
          // targetnya. Warna opak (backdrop Bootstrap hitam,
          // opacity elemen yang dianimasikan ke 0,5): target
          // pudar lazim 0,5.
          var targetA = color.a < 0.95 ? color.a : 0.5;
          color = { r: color.r, g: color.g, b: color.b,
                    a: color.a * opacity, targetA: targetA };
          if (color.a >= 0.005 && color.targetA < 0.95) {
            return color;
          }
          if (color.a >= 0.95 && !opaque) { opaque = color; }
        }
        // Lapisan blur full-screen tanpa warna latar: halaman
        // di belakangnya tetap tampak pudar/abu, strip jam
        // diberi pudar slate setara supaya menyatu, bukan putih.
        if (hasBlur && !opaque) {
          return { r: 15, g: 23, b: 42, a: 0.5 * opacity,
                   targetA: 0.5 };
        }
        return opaque;
      }
      // Elemen backdrop terakhir yang terbukti menggelapkan
      // strip (v1.1.53): selama transisi sheet/popup, alpha-nya
      // disampel langsung dari elemen ini saja per frame,
      // tanpa pemindaian penuh (probe elementsFromPoint +
      // getComputedStyle/getBoundingClientRect banyak elemen)
      // yang dulu berjalan tiap 16ms dan membuat animasi
      // transform/opacity sheet web patah-patah.
      var cachedBackdropEl = null;
      var promotedSheetEls = [];
      function promoteSheet(el) {
        // Naikkan backdrop + kartu sheet ke layer kompositor
        // selama transisi supaya geser/fade tidak melukis ulang
        // halaman di belakangnya tiap frame; dilepas sesudahnya.
        try {
          if (!el || promotedSheetEls.indexOf(el) !== -1) { return; }
          el.style.willChange = 'opacity';
          promotedSheetEls.push(el);
          var kids = el.children || [];
          for (var i = 0; i < kids.length; i++) {
            var r = kids[i].getBoundingClientRect
              ? kids[i].getBoundingClientRect() : null;
            if (r && r.height > 150 && r.width > 200) {
              kids[i].style.willChange = 'transform, opacity';
              promotedSheetEls.push(kids[i]);
            }
          }
        } catch (e) {}
      }
      function demoteSheet() {
        promotedSheetEls.forEach(function (el) {
          try { el.style.willChange = ''; } catch (e) {}
        });
        promotedSheetEls = [];
      }
      // Backdrop terlihat: elemen backdrop Bootstrap/custom.
      function visibleBackdrop() {
        var els = document.querySelectorAll(
          '.modal-backdrop, .backdrop, .overlay-backdrop, ' +
          '[class*="backdrop" i]');
        var vw = window.innerWidth || 0;
        var vh = window.innerHeight || 0;
        for (var i = 0; i < els.length; i++) {
          if (!isVisible(els[i])) { continue; }
          // Backdrop sungguhan menutupi hampir seluruh layar;
          // elemen berclass backdrop kecil/parsial di halaman
          // biasa bukan modal (v1.1.41).
          var rect = els[i].getBoundingClientRect
            ? els[i].getBoundingClientRect() : null;
          if (rect && vw > 0 && vh > 0 &&
              (rect.width < vw * 0.8 || rect.height < vh * 0.5)) {
            continue;
          }
          if (!reachesTop(els[i])) { continue; }
          var color = backdropColorOf(els[i]);
          if (color && color.targetA <= 0.92) {
            cachedBackdropEl = els[i]; return color;
          }
        }
        return null;
      }
      // Modal/dialog/popup/sheet yang benar-benar terbuka dan cukup
      // besar (toast kecil bukan modal). Modal scanner/kamera web
      // yang disembunyikan bridge native display:none, jadi tidak
      // terhitung; sesi native-nya sendiri full-screen.
      function openModal() {
        // v1.1.41: hanya modal yang BENAR-BENAR terbuka.
        // Selector generik [class*=overlay]/[class*=modal] lama
        // menangkap elemen biasa di halaman terang (Dropship)
        // dan menggelapkan strip tanpa modal apa pun.
        var els = document.querySelectorAll(
          '.modal.show, .modal.in, dialog[open], ' +
          '[aria-modal="true"], .popup.show, .sheet.show');
        var vw = window.innerWidth || 0;
        var vh = window.innerHeight || 0;
        // Lintasan pertama: wadah modal custom yang sekaligus
        // backdrop-nya (latar rgba tembus pandang menutupi hampir
        // seluruh layar) — warnanya yang dipakai, bukan default.
        // Sheet putih di dalamnya tidak boleh mendahului overlay-nya.
        for (var i = 0; i < els.length; i++) {
          var el = els[i];
          if (!isVisible(el)) { continue; }
          var rect = el.getBoundingClientRect
            ? el.getBoundingClientRect() : null;
          var color = backdropColorOf(el);
          if (color && color.targetA < 0.95 && rect && vw > 0 && vh > 0 &&
              rect.width >= vw * 0.8 && rect.height >= vh * 0.6 &&
              reachesTop(el)) {
            cachedBackdropEl = el;
            return color;
          }
        }
        for (var j = 0; j < els.length; j++) {
          var modal = els[j];
          if (!isVisible(modal)) { continue; }
          var mrect = modal.getBoundingClientRect
            ? modal.getBoundingClientRect() : null;
          if (mrect && vw > 0 && mrect.width < vw * 0.4) { continue; }
          // Default gelap hanya bila wadah modalnya sendiri
          // menutupi tepi atas; sheet bawah tanpa backdrop di
          // atas tidak menggelapkan strip.
          if (!mrect || vh <= 0 || mrect.top > 4 ||
              mrect.height < vh * 0.6 || !reachesTop(modal)) {
            continue;
          }
          return { r: 0, g: 0, b: 0, a: 0.5, targetA: 0.5 };
        }
        return null;
      }
      // Popup custom gaya Tailwind (mis. Pengaturan Printer
      // Kasir POS): wadah fixed inset-0 berlatar rgba gelap
      // menutupi layar, kartu putih di dalamnya. Bukan
      // .modal.show dan bukan .modal-backdrop, jadi deteksi
      // lama melewatkannya dan strip atas tetap putih padahal
      // halaman sudah dipudarkan backdrop (v1.1.44).
      function customOverlayBackdrop() {
        var els = document.querySelectorAll(
          '.fixed, [class*="inset-0"], [style*="position: fixed"], ' +
          '[style*="position:fixed"]');
        var vw = window.innerWidth || 0;
        var vh = window.innerHeight || 0;
        if (!vw || !vh) { return null; }
        for (var i = 0; i < els.length; i++) {
          var el = els[i];
          if (!isVisible(el)) { continue; }
          var style = window.getComputedStyle
            ? getComputedStyle(el) : null;
          if (!style || style.position !== 'fixed') { continue; }
          var rect = el.getBoundingClientRect
            ? el.getBoundingClientRect() : null;
          if (!rect || rect.width < vw * 0.9 ||
              rect.height < vh * 0.85 || !reachesTop(el)) {
            continue;
          }
          var color = backdropColorOf(el);
          var layer = el;
          if (!color || color.a < 0.005 || color.targetA > 0.92) {
            // Backdrop-nya bisa anak absolute inset-0 di dalam
            // wadah fixed transparan (sheet bawah): wadahnya
            // sendiri tidak berwarna, anaknya yang blur+pudar.
            color = null;
            var kids = el.querySelectorAll('*');
            for (var k = 0; k < kids.length; k++) {
              var kr = kids[k].getBoundingClientRect
                ? kids[k].getBoundingClientRect() : null;
              if (!kr || kr.width < vw * 0.9 ||
                  kr.height < vh * 0.85 || kr.top > 4) { continue; }
              if (!isVisible(kids[k])) { continue; }
              var kc = backdropColorOf(kids[k]);
              if (kc && kc.a >= 0.005 && kc.targetA <= 0.92) {
                color = kc; layer = kids[k]; break;
              }
            }
            if (!color) { continue; }
          }
          // Harus memuat kartu/dialog yang terlihat, bukan
          // sekadar lapisan gelap dekoratif.
          var card = el.querySelector(
            'button, input, select, textarea, a[href]');
          if (!card) { continue; }
          cachedBackdropEl = layer;
          return color;
        }
        return null;
      }
      // Probe tumpukan elemen di tepi atas viewport (v1.1.45):
      // inilah yang benar-benar menyatu dengan strip status
      // bar. Lapisan tembus pandang gelap yang menutupi titik
      // atas (backdrop popup printer/sheet Bagikan Faktur)
      // adalah backdrop-nya, apa pun class-nya; lapisan opak
      // pertama (header putih) berarti tidak ada popup.
      // Sheet tertutup opacity-0/pointer-events:none tidak
      // muncul di tumpukan ini, jadi strip kembali normal.
      function topStack() {
        var vw = window.innerWidth || 0;
        if (!vw || !document.elementsFromPoint) { return null; }
        var fractions = [0.5, 0.25, 0.75];
        var opaque = null;
        for (var f = 0; f < fractions.length; f++) {
          var stack = document.elementsFromPoint(
            Math.round(vw * fractions[f]), 2) || [];
          for (var i = 0; i < stack.length; i++) {
            var el = stack[i];
            if (!el || el === document.documentElement ||
                el === document.body) { continue; }
            var opacity = effectiveOpacity(el);
            if (opacity <= 0.01) { continue; }
            var color = backdropColorOf(el);
            if (!color) { continue; }
            var alpha = color.a;
            if (alpha >= 0.95) {
              if (!opaque) {
                opaque = { r: color.r, g: color.g, b: color.b };
              }
              break;
            }
            if (alpha < 0.005) { continue; }
            var rect = el.getBoundingClientRect
              ? el.getBoundingClientRect() : null;
            var vh = window.innerHeight || 0;
            if (rect && rect.width >= vw * 0.8 &&
                rect.height >= vh * 0.5 && rect.top <= 4) {
              cachedBackdropEl = el;
              return {
                backdrop: { r: color.r, g: color.g, b: color.b,
                            a: alpha,
                            targetA: color.targetA || alpha },
                opaque: opaque
              };
            }
          }
        }
        return { backdrop: null, opaque: opaque };
      }
      function modalBackdrop() {
        var rootCls = ' ' + ((document.documentElement &&
          document.documentElement.className) || '') + ' ' +
          ((document.body && document.body.className) || '') + ' ';
        // Scanner/kamera foto native full-screen menutupi strip;
        // modal web di belakangnya sedang disembunyikan bridge.
        if (rootCls.indexOf(' semoga-native-scanning ') !== -1 ||
            rootCls.indexOf(' semoga-native-photo ') !== -1) {
          return null;
        }
        var probe = topStack();
        if (probe && probe.backdrop) { return probe.backdrop; }
        // Probe melihat header opak BUKAN bukti tidak ada
        // backdrop (v1.1.54): backdrop click-through
        // (pointer-events:none) atau pseudo-element tidak
        // muncul di elementsFromPoint, jadi header opak yang
        // sebenarnya sudah dipudarkan tetap terbaca pertama
        // dan strip jam tertinggal putih. Detektor class/
        // wadah di bawah tetap dijalankan; lapisan tertutup
        // sudah disaring opacity efektif/visibility/ukuran,
        // jadi deteksi tertinggal tidak menggelapkan strip.
        return visibleBackdrop() || customOverlayBackdrop() ||
          openModal();
      }
      // Indikator loading bawaan web saat tarik refresh
      // disembunyikan (v1.1.50): snapshot reload sudah punya
      // spinner native, jadi indikator web yang ikut tertangkap
      // membuat loading dobel. Selector class yang lazim
      // disembunyikan selalu; elemen indikator custom tanpa
      // class itu dikenali heuristik saat tarikan (lingkaran
      // kecil tetap di tengah atas, tanpa tombol/teks).
      var refreshIndicatorStyle = document.createElement('style');
      refreshIndicatorStyle.textContent =
        '[class*="pull-refresh" i], [class*="pull_to_refresh" i], ' +
        '[id*="pull-refresh" i], [class*="ptr-" i], ' +
        '[class*="refresh-indicator" i], ' +
        '[id*="refresh-indicator" i], ' +
        '[class*="pull-indicator" i] ' +
        '{ visibility: hidden !important; opacity: 0 !important; }';
      (document.head || document.documentElement)
        .appendChild(refreshIndicatorStyle);
      var hiddenRefreshIndicators = [];
      function hideWebRefreshIndicator() {
        var vw = window.innerWidth || 0;
        if (!vw) { return; }
        var els = document.querySelectorAll('body > div, body > span');
        for (var i = 0; i < els.length; i++) {
          var el = els[i];
          if (!el.getBoundingClientRect || !window.getComputedStyle) {
            continue;
          }
          var style = getComputedStyle(el);
          if (style.position !== 'fixed' &&
              style.position !== 'absolute') { continue; }
          var rect = el.getBoundingClientRect();
          if (rect.width < 24 || rect.width > 84 ||
              rect.height < 24 || rect.height > 84) { continue; }
          if (rect.top < -10 || rect.top > 260) { continue; }
          if (Math.abs((rect.left + rect.width / 2) - vw / 2) > 64) {
            continue;
          }
          if (el.querySelector('button, a[href], input, select')) {
            continue;
          }
          var text = (el.textContent || '').replace(/\\s+/g, '');
          if (text.length > 2) { continue; }
          var cls = ((el.className && el.className.toString()) || '') +
            ' ' + (el.id || '');
          var hasIcon = !!el.querySelector('svg, i, img');
          if (!hasIcon &&
              !/refresh|loading|spinner|pull/i.test(cls)) { continue; }
          if (hiddenRefreshIndicators.indexOf(el) === -1) {
            hiddenRefreshIndicators.push(el);
          }
          el.style.setProperty('visibility', 'hidden', 'important');
          el.style.setProperty('opacity', '0', 'important');
        }
      }
      function restoreWebRefreshIndicator() {
        hiddenRefreshIndicators.forEach(function (el) {
          if (el.style) {
            el.style.removeProperty('visibility');
            el.style.removeProperty('opacity');
          }
        });
        hiddenRefreshIndicators = [];
      }
      var sendTimer = null;
      var lastSendAt = 0;
      // Tarik refresh (v1.1.46): saat halaman ditarik ke bawah
      // dari posisi atas, header web bergeser turun dan probe
      // tepi atas membaca latar body/indikator refresh, bukan
      // header/backdrop sebenarnya. Laporan tema dibekukan
      // selama tarikan supaya strip/header native tidak kedip
      // berubah warna; sesudah jari lepas dan halaman kembali
      // ke atas, laporan dilanjutkan.
      var pullTouchY = null;
      var pullFrozen = false;
      function pullIsFrozen() {
        if (pullFrozen) { return true; }
        var y = window.scrollY || document.documentElement.scrollTop || 0;
        return y < -2;
      }
      // --- Popup buka/tutup saja (v1.1.55, cara lain) ---
      // Cara lama menyampel warna/alpha backdrop dari JS per
      // frame lalu mengganti warna strip native mengikuti
      // sampel itu; di perangkat tetap terasa patah/delay
      // walau sampelnya rapat, karena JS, bridge, dan render
      // SwiftUI selalu tertinggal dari fade web. Sekarang JS
      // hanya melaporkan popup BUKA atau TUTUP beserta
      // warna+alpha TARGET backdrop sekali per perubahan
      // keadaan; lapisan pudar native di atas strip+header
      // dianimasikan SwiftUI sendiri 60fps seirama fade popup.
      var modalOpenState = false;
      var modalStateChangedAt = 0;
      // Sesudah ketukan penutup, backdrop yang sedang fade-out
      // tidak boleh membuka lagi overlay native; penekanan
      // dibuka lagi hanya bila sesudah 450ms popup ternyata
      // tetap terbuka (validasi form).
      var modalClosingUntil = 0;
      var modalCheckTimers = [];
      function scheduleModalChecks(delays) {
        modalCheckTimers.forEach(function (t) {
          clearTimeout(t);
        });
        modalCheckTimers = delays.map(function (delay) {
          return setTimeout(function () { sendNow(); }, delay);
        });
      }
      function send() {
        // Throttle ringan 60ms + dedupe di sendNow: mutasi
        // selama fade popup tidak memicu pemindaian beruntun
        // yang merebut main thread dari animasi sheet.
        var now = Date.now();
        if (sendTimer) { return; }
        if (now - lastSendAt >= 60) {
          lastSendAt = now;
          sendNow();
          return;
        }
        sendTimer = setTimeout(function () {
          sendTimer = null;
          lastSendAt = Date.now();
          sendNow();
        }, 60 - (now - lastSendAt));
      }
      function sendNow(forceClosed) {
        if (pullIsFrozen()) { return; }
        var preference = themePreference();
        var dark = detectDark();
        var found = forceClosed ? null : modalBackdrop();
        var header = headerColor();
        if (!headerFound) {
          var probe = topStack();
          if (probe && probe.opaque) { header = probe.opaque; }
        }
        // Alpha yang sudah jauh di bawah target saat popup
        // tercatat terbuka = sedang fade-out (ditutup
        // programatik/geser), laporkan tutup sekarang supaya
        // overlay native memudar keluar barengan, bukan
        // menunggu backdrop hilang total.
        // Rasio alpha rendah hanya berarti fade-out bila
        // popup sudah terbuka melewati fade-in-nya (>650ms);
        // di awal fade-in alpha memang masih jauh di bawah
        // target dan tidak boleh terbaca sebagai tutup
        // (overlay akan berkedip buka-tutup-buka).
        var open = !!found && Date.now() >= modalClosingUntil &&
          !(modalOpenState && found.targetA &&
            Date.now() - modalStateChangedAt > 650 &&
            found.a < found.targetA * 0.6);
        if (open && cachedBackdropEl) {
          promoteSheet(cachedBackdropEl);
        }
        if (!open) { demoteSheet(); }
        var backdrop = open ? {
          r: found.r, g: found.g, b: found.b,
          a: Math.round((found.targetA || found.a) * 20) / 20
        } : null;
        if (open !== modalOpenState) {
          modalOpenState = open;
          modalStateChangedAt = Date.now();
        }
        var key = (preference || 'unknown') + '|' + dark + '|' +
          (backdrop
            ? backdrop.r + ',' + backdrop.g + ',' + backdrop.b +
              ',' + backdrop.a.toFixed(2)
            : 'none') + '|' + (header
            ? header.r + ',' + header.g + ',' + header.b : 'none');
        if (key !== lastSent) {
          lastSent = key;
          try {
            window.webkit.messageHandlers.theme.postMessage({
              preference: preference,
              dark: dark,
              modalOpen: open,
              backdrop: backdrop,
              header: header
            });
          } catch (e) {}
        }
      }
      // Optimisasi v1.1.38: mutasi DOM yang tidak menyangkut
      // tema/modal/backdrop (heartbeat stok/harga POS, timer,
      // tabel) tidak lagi memicu pemindaian modal penuh.
      // Hanya mutasi pada elemen berclass modal/backdrop/dialog/
      // popup/sheet/overlay, html/body (tema), atau node baru/
      // hilang yang memuat elemen seperti itu yang relevan.
      function themeMutationRelevant(mutations) {
        for (var i = 0; i < mutations.length; i++) {
          var m = mutations[i];
          // Popup dibuka/ditutup lewat class/style pada elemen
          // berclass apa pun (translate/opacity sheet custom):
          // semua mutasi atribut relevan, send() ter-throttle
          // 60ms dan dedupe (v1.1.45).
          if (m.type === 'attributes') {
            // Mutasi style transform sheet yang dianimasikan
            // JS webapp tiap frame bukan perubahan backdrop;
            // hanya style wadah modal/backdrop dan class/
            // data-theme yang relevan (v1.1.53).
            if (m.attributeName === 'style') {
              var st = m.target;
              if (st === document.documentElement ||
                  st === document.body) { return true; }
              var scls = (st && st.className &&
                          st.className.toString()) || '';
              return /modal|backdrop|dialog|popup|overlay|fixed|inset-0/i
                .test(scls);
            }
            return true;
          }
          var t = m.target;
          if (t === document.documentElement || t === document.body) {
            return true;
          }
          var cls = (t && t.className && t.className.toString()) || '';
          if (/modal|backdrop|dialog|popup|sheet|overlay|fixed|inset-0/i.test(cls)) {
            return true;
          }
          var nodes = m.addedNodes && m.addedNodes.length
            ? m.addedNodes : m.removedNodes;
          for (var j = 0; nodes && j < nodes.length; j++) {
            var node = nodes[j];
            if (node.nodeType !== 1) { continue; }
            var ncls = (node.className &&
                        node.className.toString()) || '';
            if (/modal|backdrop|dialog|popup|sheet|overlay|fixed|inset-0/i
                  .test(ncls)) { return true; }
            if (node.querySelector && node.querySelector(
                  '.modal, .modal-backdrop, [role="dialog"], ' +
                  '.popup, .sheet')) { return true; }
          }
        }
        return false;
      }
      function start() {
        send();
        try {
          var observer = new MutationObserver(function (mutations) {
            if (themeMutationRelevant(mutations)) { send(); }
          });
          // Satu observasi subtree saja (dulu html+body diamati
          // dobel): modal dibuka/ditutup lewat class/style/
          // childList di kedalaman berapa pun (v1.1.37), send()
          // ter-throttle 120ms dan dedupe.
          observer.observe(document.documentElement, {
            childList: true, subtree: true,
            attributes: true,
            attributeFilter: ['class', 'style', 'open',
                              'data-theme', 'data-bs-theme']
          });
        } catch (e) {}
        try {
          var mq = window.matchMedia('(prefers-color-scheme: dark)');
          if (mq.addEventListener) { mq.addEventListener('change', send); }
        } catch (e) {}
        // Pilihan tema diganti di webapp (toggle Profil) atau tab
        // lain: laporkan segera supaya patokan native mengikuti.
        window.addEventListener('storage', function (e) {
          if (!e || e.key === 'themeMode' || e.key === 'theme' ||
              e.key === 'theme_mode') { send(); }
        });
        window.addEventListener('themeChanged', send);
        // Ketukan yang membuka/menutup popup: periksa ulang
        // sesudah transisi singkat supaya strip berubah
        // seketika, tidak menunggu mutasi berikutnya.
        // Popup dibuka/ditutup: sampel alpha backdrop selama
        // transisi fade web (~300ms) supaya strip native
        // mengikuti pudarnya bertahap, bukan melompat di akhir
        // (v1.1.50). send() dedupe, jadi sampel yang tidak
        // berubah tidak terkirim.
        // Ketukan: periksa keadaan popup pada 16/90/380ms
        // (tiga pemindaian, bukan sampling per frame) supaya
        // popup yang baru fade-in terdeteksi di awal fade dan
        // overlay native mulai memudar hampir barengan.
        // Ketukan penutup yang jelas (Tutup/Batal/X/backdrop
        // itu sendiri) saat popup terbuka langsung melaporkan
        // tutup: overlay native fade-out seirama sheet, tidak
        // menunggu backdrop hilang. Bila ternyata popup tetap
        // terbuka (validasi), pemeriksaan 380ms membukanya lagi.
        document.addEventListener('click', function (e) {
          var t = e && e.target;
          var btn = t && t.closest ? t.closest('button, a') : null;
          var label = btn
            ? (btn.textContent || '').replace(/\\s+/g, ' ').trim()
            : '';
          if (label === 'Kamera' || label === 'Ambil Ulang') {
            return;
          }
          var aria = btn
            ? String(btn.getAttribute('aria-label') || '') : '';
          var dismiss = btn && (btn.hasAttribute('data-dismiss') ||
            btn.hasAttribute('data-bs-dismiss'));
          var closeIntent = dismiss ||
            /^(tutup|batal|close|cancel|×|x)$/i.test(label) ||
            /tutup|close/i.test(aria) ||
            (cachedBackdropEl && t === cachedBackdropEl);
          if (closeIntent && modalOpenState) {
            modalClosingUntil = Date.now() + 450;
            sendNow(true);
            scheduleModalChecks([500]);
            return;
          }
          scheduleModalChecks([16, 90, 380]);
        }, true);
        document.addEventListener('keydown', function (e) {
          if (e && e.key === 'Escape') {
            if (modalOpenState) {
              modalClosingUntil = Date.now() + 450;
              sendNow(true);
              scheduleModalChecks([500]);
            } else {
              scheduleModalChecks([90, 380]);
            }
          }
        }, true);
        document.addEventListener('touchstart', function (e) {
          var y = window.scrollY ||
            document.documentElement.scrollTop || 0;
          pullTouchY = (y <= 2 && e.touches && e.touches[0])
            ? e.touches[0].clientY : null;
        }, { passive: true, capture: true });
        document.addEventListener('touchmove', function (e) {
          if (pullTouchY === null || !e.touches || !e.touches[0]) {
            return;
          }
          if (e.touches[0].clientY - pullTouchY > 6) {
            pullFrozen = true;
            hideWebRefreshIndicator();
          }
        }, { passive: true, capture: true });
        function pullEnd() {
          pullTouchY = null;
          if (!pullFrozen) { return; }
          pullFrozen = false;
          // Indikator web tetap disembunyikan sampai snapshot
          // reload native terpasang, baru dipulihkan untuk
          // tarikan berikutnya bila halaman tidak jadi reload.
          setTimeout(restoreWebRefreshIndicator, 900);
          setTimeout(send, 350);
        }
        document.addEventListener('touchend', pullEnd,
          { passive: true, capture: true });
        document.addEventListener('touchcancel', pullEnd,
          { passive: true, capture: true });
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
      } else {
        start();
      }
      window.addEventListener('load', send);
      // Rekonsiliasi berkala (v1.1.54): sheet yang dibuka
      // tanpa ketukan/mutasi yang terbaca tetap membuat strip
      // menyatu backdrop paling lambat 2 detik kemudian;
      // dedupe membuat laporan yang sama tidak terkirim.
      setInterval(function () {
        if (!document.hidden) { send(); }
      }, 5000);
    })();
    """

    /// Bridge header native (v1.1.0). Mendeteksi jenis layout halaman:
    /// layout utama (header AdminLTE berisi brand + lonceng + avatar)
    /// header web-nya disembunyikan dan diganti header native yang diam
    /// saat navigasi; halaman mobile khusus (scanout/picking) dan login
    /// dibiarkan apa adanya. Ketukan header native diteruskan lewat
    /// window.__semogaHeaderTap ke elemen web yang sama, jadi dropdown
    /// notifikasi/profil tetap bekerja.
    private static let headerBridgeScript = """
    (function () {
      if (window.__semogaHeaderInstalled) { return; }
      window.__semogaHeaderInstalled = true;
      var lastSent = '';
      var decided = false;
      var decidedLayout = null;
      var brandCheckedFinal = false;
      var cachedHeader = null;
      var cachedBrand = null;
      var cachedMobileHeader = null;

      // CSS penyembunyi header web. Hanya aktif bila JS memutuskan halaman
      // ini layout utama (class semoga-native-header di <html>) dan hanya
      // menyentuh elemen yang ditandai JS sebagai header utama
      // (semoga-hidden-web-header) — bukan selector umum seperti header/nav,
      // supaya header halaman mobile khusus, navigasi bawah, drawer, dan
      // modal scanner tidak ikut tersembunyi.
      //
      // Header disembunyikan dengan collapse (height 0) + visibility hidden,
      // BUKAN display:none, supaya dropdown notifikasi/profil yang merupakan
      // anak header tetap bisa tampil: dropdown diberi visibility visible +
      // pointer-events auto, dan header overflow visible. display:none pada
      // induk akan membunuh dropdown apa pun yang dilakukan anaknya.
      // Dropdown juga digeser turun 58px (setinggi header native): tanpa
      // itu dropdown terbuka dari y=0 dan tertutup header native di atasnya,
      // sehingga lonceng/avatar terasa tidak merespons padahal dropdown-nya
      // terbuka di belakang header native.
      var css = [
        'html.semoga-header-pending .main-header, html.semoga-header-pending .brand-link, html.semoga-header-pending .mobile-header, html.semoga-header-pending .app-header, html.semoga-header-pending .topbar, html.semoga-header-pending .top-bar { visibility: hidden !important; }',
        'html.semoga-native-header .semoga-hidden-web-header { height: 0 !important; min-height: 0 !important; max-height: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; margin-top: 0 !important; margin-bottom: 0 !important; border-bottom: 0 !important; overflow: visible !important; visibility: hidden !important; pointer-events: none !important; }',
        'html.semoga-native-header .semoga-hidden-web-header .dropdown-menu { visibility: visible !important; pointer-events: auto !important; z-index: 1050 !important; top: 58px !important; max-height: calc(100vh - 70px) !important; overflow-y: auto !important; }',
        'html.semoga-native-header .semoga-hidden-brand { display: none !important; }',
        'html.semoga-native-header .content-wrapper { padding-top: 0 !important; margin-top: 0 !important; }',
        'html.semoga-native-header body { padding-top: 0 !important; }'
      ].join('\\n');

      function installStyle() {
        if (document.getElementById('semoga-header-style')) { return; }
        var style = document.createElement('style');
        style.id = 'semoga-header-style';
        style.textContent = css;
        (document.head || document.documentElement).appendChild(style);
      }
      installStyle();
      // Pengaman lebih singkat (v1.1.62): bila halaman ternyata
      // memakai header web kompleks, segera pulihkan begitu
      // DOMContentLoaded (atau maksimal 800 ms).
      document.documentElement.classList.add('semoga-header-pending');
      setTimeout(function () {
        document.documentElement.classList.remove('semoga-header-pending');
      }, 800);

      function textOf(el) {
        return ((el && el.textContent) || '').replace(/\\s+/g, ' ').trim();
      }
      function findBell(root) {
        if (!root || !root.querySelectorAll) { return null; }
        var els = root.querySelectorAll('a, button, [role="button"]');
        var i, label;
        for (i = 0; i < els.length; i++) {
          label = ((els[i].getAttribute('title') || '') + ' ' +
                   (els[i].getAttribute('aria-label') || '')).toLowerCase();
          if (label.indexOf('notifikasi') !== -1) { return els[i]; }
        }
        for (i = 0; i < els.length; i++) {
          if (els[i].querySelector('.fa-bell, .fas.fa-bell, [class*="bell"]')) {
            return els[i];
          }
        }
        return null;
      }
      function findAvatarImg(root) {
        if (!root || !root.querySelector) { return null; }
        return root.querySelector(
          'img[alt="User Image"], img.user-image, img.img-circle, ' +
          '.user-menu img, .user-panel img, img[alt*="avatar" i]');
      }
      function findBrandLink() {
        if (cachedBrand && cachedBrand.isConnected) { return cachedBrand; }
        // Hasil negatif sesudah DOM lengkap di-cache (v1.1.58):
        // halaman mobile tanpa brand dulu memindai SEMUA tautan
        // + textContent-nya di setiap detect() (DOMContentLoaded,
        // load, mutasi tema) — beban parse yang tidak perlu.
        if (brandCheckedFinal) { return null; }
        var el = document.querySelector('a.brand-link, .brand-link');
        if (el) { cachedBrand = el; return el; }
        var links = document.querySelectorAll('a');
        for (var i = 0; i < links.length; i++) {
          if (/SEMOGA MAKMUR/i.test(textOf(links[i])) && textOf(links[i]).length < 60) {
            cachedBrand = links[i];
            return links[i];
          }
        }
        return null;
      }
      function findMainHeader() {
        if (cachedHeader && cachedHeader.isConnected) { return cachedHeader; }
        var el = document.querySelector('.main-header, header.main-header, nav.main-header');
        if (el) { cachedHeader = el; return el; }
        // Cadangan bila class AdminLTE tidak dipakai: elemen header/nav/
        // navbar teratas yang memuat lonceng notifikasi sekaligus avatar
        // atau brand toko. Tanpa kombinasi itu, elemen tidak dianggap
        // header utama (lebih baik tidak menyembunyikan apa pun).
        var candidates = document.querySelectorAll('header, nav, .navbar, .app-header, .topbar');
        for (var i = 0; i < candidates.length; i++) {
          var c = candidates[i];
          if (findBell(c) && (findAvatarImg(c) || /SEMOGA MAKMUR/i.test(textOf(c)))) {
            cachedHeader = c;
            return c;
          }
        }
        return null;
      }
      function bellHasIndicator(bell) {
        if (!bell) { return false; }
        var scope = bell.parentElement || bell;
        var marks = scope.querySelectorAll(
          '.badge, .dot, .indicator, [class*="badge"], [class*="dot"], [class*="indicator"]');
        for (var i = 0; i < marks.length; i++) {
          // Hanya display yang diperiksa: visibility elemen ini ikut hidden
          // karena header induknya memang sedang disembunyikan oleh kita.
          var style = window.getComputedStyle ? getComputedStyle(marks[i]) : null;
          if (style && style.display === 'none') { continue; }
          if (marks[i].classList && (marks[i].classList.contains('d-none') ||
              marks[i].classList.contains('hidden'))) { continue; }
          return true;
        }
        return false;
      }
      function userNameOf(header, avatarImg) {
        var el = header.querySelector('.user-menu .d-none, .user-name, .username');
        var name = textOf(el);
        if (name) { return name; }
        if (avatarImg) {
          var alt = (avatarImg.getAttribute('alt') || '').trim();
          if (alt && alt.toLowerCase() !== 'user image' && alt.toLowerCase() !== 'avatar') {
            return alt;
          }
          var holder = avatarImg.closest ? avatarImg.closest('a, button') : null;
          name = textOf(holder);
          if (name && name.length < 40) { return name; }
        }
        return '';
      }

      function send(state) {
        var key = JSON.stringify(state);
        if (key === lastSent) { return; }
        lastSent = key;
        try {
          window.webkit.messageHandlers.header.postMessage(state);
        } catch (e) {}
      }

      // Header mobile sederhana yang bisa diganti native
      // (v1.1.50): bilah atas dalam aliran halaman (static/
      // relative/sticky, bukan fixed melayang) berisi judul +
      // tombol ikon yang semuanya dikenali (kembali/menu/
      // bell/avatar/plus/cari/dll). Header kompleks (input
      // cari, tab, pill teks, ikon tak dikenal, POS) tetap
      // header web apa adanya — lebih baik tidak menyentuh
      // daripada menghilangkan aksi halaman.
      var ACTION_ICONS = [
        [/arrow-left|chevron-left|angle-left|kembali|back/i, 'back', 'chevron.left'],
        [/bars|hamburger|\\bmenu\\b/i, 'menu', 'line.3.horizontal'],
        [/bell|notifikasi|notification/i, 'bell', 'bell'],
        [/plus|add-line|tambah/i, 'plus', 'plus'],
        [/search|magnifying|cari/i, 'search', 'magnifyingglass'],
        [/ellipsis|dots|more|lainnya/i, 'more', 'ellipsis'],
        [/barcode|scan/i, 'scan', 'barcode.viewfinder'],
        [/camera|kamera/i, 'camera', 'camera'],
        [/print|cetak/i, 'print', 'printer'],
        [/filter|sliders/i, 'filter', 'line.3.horizontal.decrease'],
        [/refresh|rotate|sync/i, 'refresh', 'arrow.clockwise'],
        [/times|xmark|close|tutup/i, 'close', 'xmark'],
        [/cog|gear|setting|pengaturan/i, 'settings', 'gearshape'],
        [/share|bagikan/i, 'share', 'square.and.arrow.up'],
        [/download|unduh/i, 'download', 'arrow.down.circle'],
        [/upload|unggah/i, 'upload', 'arrow.up.circle'],
        [/history|clock|riwayat/i, 'history', 'clock.arrow.circlepath'],
        [/video|cctv/i, 'video', 'video'],
        [/trash|hapus/i, 'delete', 'trash'],
        [/pen|edit|pencil/i, 'edit', 'pencil'],
        [/calendar|kalender/i, 'calendar', 'calendar']
      ];
      function actionKindOf(el) {
        var img = el.querySelector ? el.querySelector('img') : null;
        if (img && (/avatar|user/i.test(img.className || '') ||
            /avatar|user/i.test(img.getAttribute('alt') || ''))) {
          return { kind: 'avatar', icon: 'avatar' };
        }
        var hint = ((el.getAttribute('aria-label') || '') + ' ' +
          (el.getAttribute('title') || '') + ' ' +
          (el.className && el.className.toString()) + ' ' +
          (el.id || '') + ' ' +
          Array.prototype.map.call(
            el.querySelectorAll('i, svg, span'),
            function (n) {
              return (n.className && n.className.toString()) || '';
            }).join(' '));
        for (var i = 0; i < ACTION_ICONS.length; i++) {
          if (ACTION_ICONS[i][0].test(hint)) {
            return { kind: ACTION_ICONS[i][1], icon: ACTION_ICONS[i][2] };
          }
        }
        return null;
      }
      function findMobileHeader() {
        if (cachedMobileHeader && cachedMobileHeader.isConnected) {
          return cachedMobileHeader;
        }
        var vw = window.innerWidth || 0;
        if (!vw) { return null; }
        var candidates = document.querySelectorAll(
          'header, .mobile-header, .app-header, .topbar, .top-bar, ' +
          '[class*="header" i]');
        for (var i = 0; i < candidates.length; i++) {
          var el = candidates[i];
          var cls = (el.className && el.className.toString()) || '';
          if (/card|modal|table|accordion|tab|bottom|drawer|sidebar/i
                .test(cls)) { continue; }
          if (el.closest && el.closest(
                '.modal, nav.mobile-bottom-nav, aside')) { continue; }
          var rect = el.getBoundingClientRect
            ? el.getBoundingClientRect() : null;
          if (!rect || rect.top < -4 || rect.top > 12 ||
              rect.width < vw * 0.9 || rect.height < 44 ||
              rect.height > 96) { continue; }
          var style = window.getComputedStyle
            ? getComputedStyle(el) : null;
          if (!style || style.display === 'none' ||
              style.visibility === 'hidden') { continue; }
          // Hanya header dalam aliran: collapse-nya digantikan
          // persis header native di atas webview. Header fixed/
          // absolute melayang di atas konten + spacer halaman,
          // menyembunyikannya bisa menggeser konten.
          if (style.position === 'fixed' ||
              style.position === 'absolute') { continue; }
          if (el.querySelector('input, select, textarea')) { continue; }
          var titleEl = el.querySelector(
            'h1, h2, h3, [class*="title" i], strong');
          var title = textOf(titleEl);
          if (!title || title.length < 2 || title.length > 60) {
            continue;
          }
          var buttons = el.querySelectorAll(
            'a, button, [role="button"]');
          if (buttons.length > 5) { continue; }
          var ok = true;
          for (var b = 0; b < buttons.length; b++) {
            var bRect = buttons[b].getBoundingClientRect();
            if (bRect.width <= 0 || bRect.height <= 0) { continue; }
            // Tombol berteks panjang (pill Lunas, UMUM, tab)
            // bukan aksi ikon sederhana.
            if (textOf(buttons[b]).length > 2 &&
                !buttons[b].querySelector('img')) { ok = false; break; }
            if (!actionKindOf(buttons[b])) { ok = false; break; }
          }
          if (!ok) { continue; }
          cachedMobileHeader = el;
          return el;
        }
        return null;
      }
      function mobileHeaderState(el) {
        var titleEl = el.querySelector(
          'h1, h2, h3, [class*="title" i], strong');
        var title = textOf(titleEl);
        var subtitle = '';
        var subs = el.querySelectorAll(
          'small, [class*="subtitle" i], [class*="sub-title" i], p');
        for (var i = 0; i < subs.length; i++) {
          var t = textOf(subs[i]);
          if (t && t !== title && t.length <= 60) { subtitle = t; break; }
        }
        var leading = '', leadingId = '', trailing = [];
        var buttons = el.querySelectorAll('a, button, [role="button"]');
        var vw = window.innerWidth || 0;
        for (var b = 0; b < buttons.length; b++) {
          var btn = buttons[b];
          var rect = btn.getBoundingClientRect();
          if (rect.width <= 0 || rect.height <= 0) { continue; }
          var action = actionKindOf(btn);
          if (!action) { continue; }
          var id = 'h' + b;
          btn.setAttribute('data-semoga-header-action', id);
          var label = btn.getAttribute('aria-label') ||
            btn.getAttribute('title') || action.kind;
          if (!leading && rect.left < vw * 0.25 &&
              (action.kind === 'back' || action.kind === 'menu')) {
            leading = action.kind;
            leadingId = id;
          } else {
            trailing.push({
              id: id, icon: action.icon, label: label,
              badge: action.kind === 'bell' && bellHasIndicator(btn)
            });
          }
        }
        var avatarImg = findAvatarImg(el);
        return {
          pageTitle: title, pageSubtitle: subtitle,
          leadingAction: leading, leadingActionId: leadingId,
          trailingActions: trailing,
          avatarURL: avatarImg
            ? (avatarImg.currentSrc || avatarImg.src || '') : ''
        };
      }

      function applyLayout(layout, header) {
        var html = document.documentElement;
        html.classList.remove('semoga-header-pending');
        if ((layout === 'main' || layout === 'mobileNative') && header) {
          html.classList.remove('semoga-web-header');
          html.classList.add('semoga-native-header');
          header.classList.add('semoga-hidden-web-header');
          // Brand link di luar sidebar (tampil di kiri atas pada layout
          // utama) ikut disembunyikan; brand di dalam sidebar/drawer
          // dibiarkan supaya drawer tetap utuh.
          var brand = layout === 'main' ? findBrandLink() : null;
          if (brand && !(brand.closest && brand.closest('.main-sidebar, aside'))) {
            brand.classList.add('semoga-hidden-brand');
          }
        } else {
          html.classList.remove('semoga-native-header');
          html.classList.add('semoga-web-header');
          var hidden = document.querySelectorAll('.semoga-hidden-web-header, .semoga-hidden-brand');
          for (var i = 0; i < hidden.length; i++) {
            hidden[i].classList.remove('semoga-hidden-web-header');
            hidden[i].classList.remove('semoga-hidden-brand');
          }
        }
      }

      function detect(final) {
        installStyle();
        // Layout mobile/login yang sudah diputuskan tidak
        // berubah tanpa navigasi (v1.1.58): detect ulang dari
        // load/mutasi tema tidak perlu memindai header/brand/
        // semua tautan lagi. Layout main/mobileNative tetap
        // dideteksi ulang untuk bell/avatar/judul terbaru.
        if (final && decided &&
            (decidedLayout === 'mobile' ||
             decidedLayout === 'login')) {
          return decidedLayout;
        }
        var header = findMainHeader();
        var bell = header ? findBell(header) : null;
        var avatarImg = header ? findAvatarImg(header) : null;
        var brand = findBrandLink();
        var layout = null;

        if (header && (bell || avatarImg || brand)) {
          layout = 'main';
        } else if (!final) {
          // Deteksi dini header mobile sederhana (v1.1.62) supaya
          // langsung di-collapse sebelum first paint dan tidak
          // berkedip ganda di bawah NativeHeaderView.
          var earlyMobile = findMobileHeader();
          if (earlyMobile) {
            layout = 'mobileNative';
            header = earlyMobile;
          } else {
            return;
          }
        } else if (document.querySelector('input[type="password"]') ||
            (document.querySelector('input[placeholder*="PIN" i], input[placeholder*="pin"], input[name*="pin" i], input[id*="pin" i]') &&
             !document.querySelector('.bottom-nav, .bottom-bar, .tab-bar, .mobile-nav'))) {
          // Login dan layar PIN mandiri (tanpa navigasi bawah):
          // full-screen seperti PWA (v1.1.26). PIN absensi yang
          // punya navigasi bawah tetap layout mobile biasa.
          layout = 'login';
        } else {
          // Halaman mobile: header sederhana diganti native
          // (v1.1.50); header kompleks/tak dikenal tetap web.
          var mobileHeader = findMobileHeader();
          if (mobileHeader) {
            layout = 'mobileNative';
            header = mobileHeader;
          } else {
            layout = 'mobile';
          }
        }

        decided = true;
        decidedLayout = layout;
        if (final && !brand) { brandCheckedFinal = true; }
        applyLayout(layout, header);

        var title = 'SEMOGA MAKMUR PART';
        var brandText = textOf(brand);
        if (brandText && brandText.length < 60) { title = brandText.toUpperCase(); }

        var mobile = layout === 'mobileNative' && header
          ? mobileHeaderState(header) : null;
        send({
          layout: layout,
          title: title,
          avatarURL: (mobile && mobile.avatarURL) ||
            (avatarImg ? (avatarImg.currentSrc || avatarImg.src || '') : ''),
          userName: layout === 'main' && header
            ? userNameOf(header, avatarImg) : '',
          bellDot: bellHasIndicator(bell),
          pageTitle: mobile ? mobile.pageTitle : '',
          pageSubtitle: mobile ? mobile.pageSubtitle : '',
          leadingAction: mobile ? mobile.leadingAction : '',
          leadingActionId: mobile ? mobile.leadingActionId : '',
          trailingActions: mobile ? mobile.trailingActions : []
        });
        return layout;
      }

      // Ketukan dari header native diteruskan ke elemen web yang sama,
      // jadi dropdown notifikasi/profil webapp tetap yang bekerja.
      window.__semogaHeaderTap = function (action) {
        var header = findMainHeader() || document;
        var el = null;
        if (action && action.indexOf('action:') === 0) {
          el = document.querySelector(
            '[data-semoga-header-action="' +
            action.substring(7) + '"]');
          if (el) {
            window.__semogaSuppressScanTapUntil = Date.now() + 500;
            el.click();
          }
          return;
        }
        if (action === 'bell') {
          el = findBell(header) || findBell(document);
        } else if (action === 'avatar') {
          var img = findAvatarImg(header);
          el = img && img.closest ? img.closest('a, button') : null;
          if (!el && header.querySelector) {
            el = header.querySelector('.user-menu > a, .user-menu a, a[href*="profile"]');
          }
        } else if (action === 'brand') {
          el = findBrandLink();
          if (!el) { window.location.href = '/dashboard'; return; }
        }
        if (el) {
          // Tandai supaya bridge scanner tidak memperlakukan klik
          // programatik header ini sebagai ketukan tombol scan.
          window.__semogaSuppressScanTapUntil = Date.now() + 500;
          el.click();
        }
      };

      // Deteksi dini saat DOM masih di-parse: begitu header utama muncul,
      // langsung sembunyikan supaya tidak berkedip di bawah header native.
      var earlyObserver = null;
      try {
        var earlyQueued = false;
        earlyObserver = new MutationObserver(function () {
          // Optimisasi v1.1.38: gabungkan ledakan mutasi parse
          // DOM jadi satu detect per frame.
          if (decided || earlyQueued) { return; }
          earlyQueued = true;
          var raf = window.requestAnimationFrame ||
            function (cb) { setTimeout(cb, 16); };
          raf(function () {
            earlyQueued = false;
            // Hanya deteksi dini bila header utama benar-benar
            // sudah ter-parse (v1.1.58): detect(false) penuh
            // tiap frame selama parse (pindai header/brand/
            // semua tautan) membebani first paint halaman
            // mobile yang tidak punya .main-header sama sekali.
            if (!decided &&
                (document.querySelector('.main-header') ||
                 document.querySelector('.mobile-header, .app-header, .topbar, .top-bar'))) {
              detect(false);
            }
            if (decided && earlyObserver) {
              earlyObserver.disconnect();
            }
          });
        });
        earlyObserver.observe(document.documentElement, { childList: true, subtree: true });
      } catch (e) {}

      function start() {
        var layout = detect(true);
        if (earlyObserver) { earlyObserver.disconnect(); }
        // Pantau perubahan sesudahnya (tema terang/gelap, titik lonceng,
        // avatar) dengan debounce; pengiriman didedupe di send().
        // Dirampingkan di v1.1.3: dulu seluruh subtree body diamati
        // (childList + class/style/src), sehingga halaman berat yang
        // terus berubah (timer, tabel, POS) memicu detect() berulang
        // dan pindah menu terasa lambat. Sekarang hanya subtree header
        // itu sendiri (layout utama) + atribut html; halaman mobile/
        // login tidak diamati sama sekali karena layout-nya tidak
        // berubah tanpa navigasi, dan navigasi memuat ulang skrip ini.
        var timer = null;
        function schedule() {
          if (timer) { clearTimeout(timer); }
          timer = setTimeout(function () { detect(true); }, 600);
        }
        try {
          var observer = new MutationObserver(schedule);
          if (layout === 'main' && cachedHeader) {
            observer.observe(cachedHeader, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'src'] });
          }
          if (layout === 'mobileNative' && cachedMobileHeader) {
            observer.observe(cachedMobileHeader, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'src'] });
          }
          observer.observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'style', 'data-theme'] });
        } catch (e) {}
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
      } else {
        start();
      }
      window.addEventListener('load', function () { detect(true); });
    })();
    """


    /// Navbar bawah native (v1.1.30, dinamis per role v1.1.31,
    /// selector persis webapp v1.1.32).
    /// Navbar web diganti kapsul native (NativeBottomBarView, cara
    /// Shisen iOS pengguna: melayang membulat rapat 14pt dari tepi
    /// fisik bawah, tetap tampil saat scroll) dengan desain web.
    /// Webapp punya banyak navbar — beda role beda menu yang
    /// tampil — jadi TIDAK ada daftar menu tetap: skrip ini
    /// membaca menu yang benar-benar dirender webapp untuk role
    /// yang sedang login dari struktur DOM (label, tautan, urutan,
    /// status aktif, ikon dari class webapp, badge), berapa pun
    /// jumlahnya, menyembunyikan navbar web, menyamakan padding
    /// bawah halaman ke ruang kapsul native supaya konten tidak
    /// tertutup/memanjangan, dan melaporkan daftar menu itu,
    /// keyboard/form terbuka (navbar sembunyi, menggantikan
    /// v1.1.29) serta scanner terbuka ke native lewat handler
    /// "bottomBar". Ganti role/halaman dengan navbar berbeda,
    /// kapsul ikut berubah. Login tidak pernah menampilkan navbar
    /// native. Ketukan menu native diteruskan
    /// window.__semogaBottomBarTap ke tautan navbar web yang
    /// sebenarnya menurut indeks + href menu itu.
    private static let nativeBottomBarScript = """
    (function () {
      if (window.__semogaBottomBarInstalled) { return; }
      window.__semogaBottomBarInstalled = true;
      var ACTIVE_TOKENS = ['active', 'current', 'selected', 'is-active',
        'nav-active', 'menu-active', 'tab-active'];
      var editableFocused = false;
      var focusAt = 0;
      var keyboardOpen = false;
      // v1.1.35: TIDAK ada fallback menu terakhir dan TIDAK ada
      // deteksi generik. Pengguna: tidak semua menu menampilkan
      // navbar — kapsul hanya di halaman yang webapp-nya memang
      // menampilkan nav.mobile-bottom-nav. Tab kategori/filter
      // (mis. POS Semua/AKI/ASLI/BAN/CAIRAN) bukan navbar.
      var blurTimer = null;
      var scanTimer = null;
      var baselineHeight = 0;
      var lastSent = '';
      // Optimisasi v1.1.38: tanda tangan menu terakhir; detect
      // berkala yang tidak menemukan perubahan melewati kerja
      // berat (clearMarks/markSpacers/protectBottomBars/
      // buildItems) dan hanya mengirim perubahan keadaan
      // keyboard/scanner.
      var lastNavSignature = '';
      var lastBuiltItems = [];
      var lastScannerCheckAt = 0;
      var lastScannerOpen = false;
      var currentNav = null;
      var currentItemEls = [];
      // Class shell webapp yang menyembunyikan navbar bawah
      // (v1.1.34): scanner-active (mobile-sidebar-main.css
      // display:none !important, ditambah JS webapp saat scanner
      // kamera dibuka) dan infi-native-scanner-active
      // (pwa-shell.js). Dashboard dan Kunjungan sama-sama memuat
      // nav.mobile-bottom-nav tanpa syarat; satu-satunya
      // mekanisme shell yang menyembunyikannya adalah class ini
      // tertinggal di html/body sesudah sesi scanner. Deteksi
      // navbar mengabaikannya (nav tetap dianggap ada), dan class
      // tertinggal dibersihkan bila tidak ada sesi scanner
      // native/web yang benar-benar aktif.
      var SCANNER_SHELL_CLASSES = ['scanner-active',
        'infi-native-scanner-active'];
      var scannerClassFirstSeenAt = 0;
      var scannerClassObserver = null;
      var observedScannerRoots = [];

      function classNameOf(el) {
        if (!el) { return ''; }
        var cls = el.className;
        if (cls && cls.baseVal !== undefined) { cls = cls.baseVal; }
        return String(cls || '').toLowerCase();
      }
      function cleanText(value) {
        return String(value || '').replace(/[ \\t\\r\\n]+/g, ' ').trim();
      }
      function textOf(el) {
        return cleanText(el && el.textContent).toLowerCase();
      }
      function isExcluded(el) {
        var node = el;
        while (node && node !== document.body) {
          var cls = ' ' + classNameOf(node) + ' ';
          if (node.tagName === 'ASIDE' || node.tagName === 'HEADER' ||
              cls.indexOf(' sidebar ') >= 0 ||
              cls.indexOf(' drawer ') >= 0 ||
              cls.indexOf(' offcanvas ') >= 0 ||
              cls.indexOf(' off-canvas ') >= 0 ||
              cls.indexOf(' modal ') >= 0 ||
              cls.indexOf(' main-header ') >= 0 ||
              cls.indexOf(' pagination ') >= 0 ||
              cls.indexOf(' breadcrumb ') >= 0 ||
              cls.indexOf(' dropdown-menu ') >= 0) {
            return true;
          }
          node = node.parentElement;
        }
        return false;
      }
      function isEditable(el) {
        if (!el || el.disabled || el.readOnly) { return false; }
        if (el.isContentEditable) { return true; }
        var editable = el.getAttribute &&
          el.getAttribute('contenteditable');
        if (editable !== null && editable !== undefined &&
            String(editable).toLowerCase() !== 'false') {
          return true;
        }
        var tag = String(el.tagName || '').toUpperCase();
        if (tag === 'TEXTAREA' || tag === 'SELECT') { return true; }
        if (tag !== 'INPUT') {
          return !!(el.getAttribute &&
            el.getAttribute('role') === 'textbox');
        }
        var type = String(el.type || 'text').toLowerCase();
        return ['hidden', 'button', 'submit', 'reset', 'checkbox',
          'radio', 'file', 'range', 'color', 'image'].indexOf(type) < 0;
      }
      function hrefOf(el) {
        if (!el || !el.getAttribute) { return ''; }
        return el.getAttribute('href') ||
          el.getAttribute('data-href') ||
          el.getAttribute('data-url') || '';
      }
      function badgeOf(el) {
        var nodes = el.querySelectorAll(
          '[class*="badge"], [class*="count"], [class*="notif"], sup');
        for (var i = 0; i < nodes.length; i++) {
          var value = cleanText(nodes[i].textContent);
          if (value && value.length <= 4 &&
              /^[0-9]+[+]?$/.test(value) && value !== '0') {
            return value;
          }
        }
        return '';
      }
      function usableLabel(value) {
        value = cleanText(value);
        if (!value || value.length > 32) { return ''; }
        if (!/[A-Za-z]/.test(value)) { return ''; }
        if (value.split(' ').length > 4) { return ''; }
        return value;
      }
      function labelFromHref(el) {
        var href = hrefOf(el);
        if (!href || href === '#') { return ''; }
        try {
          var path = new URL(href, window.location.href).pathname;
          var parts = path.split('/');
          for (var i = parts.length - 1; i >= 0; i--) {
            var part = decodeURIComponent(parts[i] || '')
              .replace(/[-_]+/g, ' ').trim();
            if (part && !/^[0-9]+$/.test(part) &&
                ['index', 'mobile', 'view'].indexOf(
                  part.toLowerCase()) < 0) {
              return part.charAt(0).toUpperCase() + part.slice(1);
            }
          }
          return 'Home';
        } catch (e) { return ''; }
      }
      // Label dibaca apa adanya dari DOM navbar role yang sedang
      // login — tidak ada daftar menu tetap. Urutan sumber: elemen
      // label di dalam tautan, teks tautan, aria-label/title, lalu
      // segmen URL untuk menu ikon saja. Menu tidak pernah dibuang
      // hanya karena label/ikonnya tidak dikenal.
      function labelOf(el) {
        // Markup persis webapp (sidebar-mobile.php):
        // <a class="mobile-nav-item"><span class="nav-ico">SVG
        // duotone</span><span>Label</span></a> — label span kedua,
        // bukan span.nav-ico. Ambil span bukan .nav-ico terakhir.
        if (el.classList && el.classList.contains('mobile-nav-item')) {
          var spans = el.querySelectorAll('span');
          var exact = '';
          for (var q = 0; q < spans.length; q++) {
            if (spans[q].classList &&
                spans[q].classList.contains('nav-ico')) { continue; }
            var spanText = usableLabel(spans[q].textContent);
            if (spanText) { exact = spanText; }
          }
          if (exact) { return exact; }
        }
        var badge = badgeOf(el);
        var nodes = el.querySelectorAll('span, div, small, p');
        var best = '';
        var bestScore = -1;
        for (var i = 0; i < nodes.length; i++) {
          var node = nodes[i];
          var cls = classNameOf(node);
          if (cls.indexOf('badge') >= 0 || cls.indexOf('count') >= 0 ||
              cls.indexOf('icon') >= 0 ||
              cls.indexOf('material') >= 0) {
            continue;
          }
          if (node.querySelector('a[href], button')) { continue; }
          var value = usableLabel(node.textContent);
          if (!value || value === badge) { continue; }
          var score = 0;
          if (cls.indexOf('label') >= 0 || cls.indexOf('title') >= 0 ||
              cls.indexOf('text') >= 0 || cls.indexOf('menu') >= 0 ||
              cls.indexOf('name') >= 0) {
            score += 10;
          }
          score -= value.length / 100;
          if (score > bestScore) { bestScore = score; best = value; }
        }
        if (best) { return best; }
        var text = cleanText(el.textContent);
        if (badge && text.slice(-badge.length) === badge) {
          text = cleanText(text.slice(0, -badge.length));
        }
        text = usableLabel(text.replace(/^[0-9]+[ ]*/, ''));
        if (text) { return text; }
        var attrs = ['aria-label', 'title', 'data-label', 'data-title'];
        for (var j = 0; j < attrs.length; j++) {
          var attr = usableLabel(el.getAttribute &&
            el.getAttribute(attrs[j]));
          if (attr) { return attr; }
        }
        return labelFromHref(el) || 'Menu';
      }
      function iconHintOf(el) {
        var parts = [classNameOf(el), String(el.id || '').toLowerCase()];
        var attrs = ['data-icon', 'data-lucide', 'data-nav',
          'aria-label', 'title', 'href'];
        for (var i = 0; i < attrs.length; i++) {
          parts.push(String((el.getAttribute &&
            el.getAttribute(attrs[i])) || '').toLowerCase());
        }
        var nodes = el.querySelectorAll('i, svg, use, img, span');
        for (var j = 0; j < nodes.length; j++) {
          parts.push(classNameOf(nodes[j]));
          parts.push(String(nodes[j].id || '').toLowerCase());
          var extra = ['data-icon', 'data-lucide', 'href', 'src', 'alt'];
          for (var k = 0; k < extra.length; k++) {
            parts.push(String((nodes[j].getAttribute &&
              nodes[j].getAttribute(extra[k])) || '').toLowerCase());
          }
          var cls = classNameOf(nodes[j]);
          if (cls.indexOf('material') >= 0) {
            parts.push(textOf(nodes[j]));
          }
        }
        return ' ' + parts.join(' ') + ' ';
      }
      // Petakan class ikon webapp (FontAwesome/Bootstrap/Lucide/
      // Material) atau kata label ke SF Symbol terdekat. Urutan
      // spesifik dulu. Tidak dikenal: ikon generik, menu tetap tampil.
      var ICON_RULES = [
        [['qr_code_scanner', 'scan-barcode', 'barcode', 'qrcode',
          'qr-code', 'scan', 'pindai'], 'barcode.viewfinder',
          'barcode.viewfinder'],
        [['cari-barang', 'cari barang', 'customer_item_check'],
          'magnifyingglass', 'magnifyingglass'],
        [['photo_camera', 'camera', 'kamera', 'dropship'], 'camera',
          'camera.fill'],
        [['receipt_long', 'printer', 'print', 'cetak', 'resi'],
          'printer', 'printer.fill'],
        [['fa-house', 'bi-house', 'lucide-house', 'home', 'beranda',
          'dashboard'], 'house', 'house.fill'],
        [['schedule', 'clock', 'absen', 'presensi', 'kehadiran'],
          'clock', 'clock.fill'],
        [['calendar', 'jadwal', 'tanggal'], 'calendar', 'calendar'],
        [['shopping_cart', 'cart-shopping', 'cart', 'keranjang',
          'kasir', 'pos'], 'cart', 'cart.fill'],
        [['shopping_bag', 'bag', 'beli', 'pembelian', 'jual',
          'penjualan'], 'bag', 'bag.fill'],
        [['warehouse', 'gudang', 'inventory', 'stok', 'stock'],
          'archivebox', 'archivebox.fill'],
        [['package', 'boxes', 'box', 'barang', 'produk', 'item',
          'packing', 'picking'], 'shippingbox', 'shippingbox.fill'],
        [['local_shipping', 'truck', 'kurir', 'pengiriman', 'trip',
          'delivery'], 'truck.box', 'truck.box.fill'],
        [['map-pin', 'location', 'lokasi', 'kunjungan', 'visit',
          'rute', 'route', 'peta', 'map'], 'map', 'map.fill'],
        [['storefront', 'store', 'toko', 'outlet'], 'storefront',
          'storefront.fill'],
        [['person', 'user', 'profil', 'profile', 'akun', 'account',
          'pelanggan', 'customer'], 'person.circle',
          'person.circle.fill'],
        [['bell', 'notifikasi', 'notification'], 'bell', 'bell.fill'],
        [['gear', 'settings', 'pengaturan', 'setting'], 'gearshape',
          'gearshape.fill'],
        [['chart', 'laporan', 'report', 'statistik'], 'chart.bar',
          'chart.bar.fill'],
        [['wallet', 'dompet', 'keuangan', 'finance', 'piutang',
          'hutang', 'uang'], 'wallet.pass', 'wallet.pass.fill'],
        [['credit-card', 'creditcard', 'bayar', 'payment'],
          'creditcard', 'creditcard.fill'],
        [['clipboard-check', 'checklist', 'tugas', 'task'],
          'checklist', 'checklist'],
        [['arrow-uturn', 'retur', 'return'], 'arrow.uturn.left',
          'arrow.uturn.left'],
        [['transfer', 'pindah', 'mutasi'], 'arrow.left.arrow.right',
          'arrow.left.arrow.right'],
        [['magnifying-glass', 'search', 'cari'], 'magnifyingglass',
          'magnifyingglass'],
        [['layout-grid', 'grid', 'menu', 'lainnya', 'more', 'semua'],
          'square.grid.2x2', 'square.grid.2x2.fill'],
        [['heart', 'favorit'], 'heart', 'heart.fill'],
        [['star', 'bintang'], 'star', 'star.fill'],
        [['quotation', 'purchase-order', 'po'], 'doc.text',
          'doc.text.fill'],
        [['file', 'dokumen', 'document', 'doc'], 'doc.text',
          'doc.text.fill'],
        [['folder', 'arsip'], 'folder', 'folder.fill'],
        [['tag', 'harga', 'promo'], 'tag', 'tag.fill'],
        [['building', 'supplier', 'cabang'], 'building.2',
          'building.2.fill'],
        [['wrench', 'servis', 'service', 'bengkel'],
          'wrench.and.screwdriver', 'wrench.and.screwdriver.fill'],
        [['shield', 'keamanan', 'security'], 'shield', 'shield.fill'],
        [['phone', 'telepon', 'kontak'], 'phone', 'phone.fill'],
        [['envelope', 'mail', 'email', 'pesan'], 'envelope',
          'envelope.fill'],
        [['photo', 'gambar', 'galeri'], 'photo', 'photo.fill']
      ];
      function iconOf(el, label) {
        // Token generik markup persis webapp bukan petunjuk ikon:
        // 'item' di .mobile-nav-item dulu membuat SEMUA menu jadi
        // shippingbox, 'dt-icon'/'nav-ico' tidak bermakna. Ikon
        // SVG duotone inline tidak membawa nama, jadi pemetaan
        // bertumpu pada data-nav/href/label di bawah.
        var hint = iconHintOf(el)
          .replace(/mobile-nav-item/g, ' ')
          .replace(/mobile-bottom-nav/g, ' ')
          .replace(/dt-icon/g, ' ')
          .replace(/nav-ico/g, ' ');
        var i, j;
        for (i = 0; i < ICON_RULES.length; i++) {
          for (j = 0; j < ICON_RULES[i][0].length; j++) {
            if (hint.indexOf(ICON_RULES[i][0][j]) >= 0) {
              return ICON_RULES[i];
            }
          }
        }
        var lower = ' ' + String(label || '').toLowerCase() + ' ';
        for (i = 0; i < ICON_RULES.length; i++) {
          for (j = 0; j < ICON_RULES[i][0].length; j++) {
            if (lower.indexOf(ICON_RULES[i][0][j]) >= 0) {
              return ICON_RULES[i];
            }
          }
        }
        return [[], 'square.grid.2x2', 'square.grid.2x2.fill'];
      }
      function hasActiveMark(el) {
        var holders = [el];
        var holder = el.closest ? el.closest('li') : null;
        if (holder && holder !== el) { holders.push(holder); }
        for (var i = 0; i < holders.length; i++) {
          if (holders[i].getAttribute &&
              holders[i].getAttribute('aria-current')) {
            return true;
          }
          if (holders[i].getAttribute &&
              String(holders[i].getAttribute('data-active'))
                .toLowerCase() === 'true') {
            return true;
          }
          var tokens = classNameOf(holders[i]).split(' ');
          for (var j = 0; j < tokens.length; j++) {
            if (ACTIVE_TOKENS.indexOf(tokens[j]) >= 0) { return true; }
          }
        }
        return false;
      }
      // Selector persis webapp (terverifikasi dari repo pengguna
      // aruldev9/WMS, application/views/mobile/sidebar-mobile.php
      // dan theme/css/mobile-app.css): <nav class="mobile-bottom-nav">
      // berisi <a class="mobile-nav-item [active] [scan]">
      // <span class="nav-ico">SVG duotone</span><span>Label</span></a>,
      // Dropship ber-data-nav="dropship" membuka popup.
      // Jalur ini TANPA syarat skor/posisi/ukuran/jumlah/label dan
      // TANPA pengecualian leluhur: di v1.1.31 deteksi generik
      // menggagalkan navbar asli karena (a) isExcluded menolak
      // tautan yang leluhurnya sidebar/drawer/modal/header, dan
      // (b) isLoginPage menolak halaman apa pun yang punya field
      // password di DOM (mis. modal ubah password tersembunyi di
      // dashboard). Keduanya dibuktikan di jsdom dengan markup
      // persis ini. Bila nav persis ada, halaman ini ber-navbar.
      function findExactBottomNav() {
        var navs = document.querySelectorAll('nav.mobile-bottom-nav');
        for (var i = 0; i < navs.length; i++) {
          var items = navs[i].querySelectorAll('.mobile-nav-item');
          if (items.length >= 1) {
            var els = [];
            for (var j = 0; j < items.length; j++) { els.push(items[j]); }
            return { container: navs[i], itemEls: els, exact: true };
          }
        }
        return null;
      }
      function findBottomNav() {
        return findExactBottomNav();
      }
      // Halaman yang SENGAJA menyembunyikan navbar (mis.
      // purchase-add, purchase-invoice, sales-payment di repo
      // WMS: .mobile-bottom-nav { display:none !important })
      // dihormati: kapsul tidak tampil. Pengecualian hanya class
      // scanner-active/infi-native-scanner-active tertinggal dan
      // tanda sembunyi dari bridge ini sendiri
      // (data-semoga-native-nav). Class sementara lain yang
      // menyembunyikan nav (mis. item-sheet-open) juga dihormati.
      function navIntentionallyHidden(navEl) {
        if (!navEl || navEl.hasAttribute('data-semoga-native-nav')) {
          return false;
        }
        var roots = [document.documentElement, document.body];
        for (var i = 0; i < roots.length; i++) {
          if (!roots[i]) { continue; }
          for (var j = 0; j < SCANNER_SHELL_CLASSES.length; j++) {
            if (roots[i].classList.contains(
                  SCANNER_SHELL_CLASSES[j])) {
              return false;
            }
          }
        }
        // Ukur keadaan navbar menurut WEBAPP, bukan menurut CSS
        // penyembunyi kita sendiri (v1.1.51): class probe
        // mematikan aturan menyeluruh sesaat, pengukuran sinkron
        // lalu class dicabut sebelum frame berikutnya digambar,
        // jadi navbar web tidak pernah sempat terlihat.
        var root = document.documentElement;
        var style = null;
        try {
          root.classList.add('semoga-nav-probe');
          style = window.getComputedStyle(navEl);
          var hidden = style.display === 'none' ||
            style.visibility === 'hidden' ||
            style.visibility === 'collapse' ||
            parseFloat(style.opacity) === 0;
          root.classList.remove('semoga-nav-probe');
          return hidden;
        } catch (e) {
          root.classList.remove('semoga-nav-probe');
          return false;
        }
      }
      // Halaman auth sungguhan (login/PIN): URL auth atau field
      // password yang BENAR-BENAR terlihat. Modal password
      // tersembunyi di dashboard bukan halaman auth (v1.1.32/33).
      function isAuthPage() {
        var path = String(window.location.pathname || '').toLowerCase();
        if (path.indexOf('login') >= 0 || path.indexOf('/auth') >= 0 ||
            path.indexOf('/pin') >= 0 ||
            path.indexOf('pin_lock') >= 0 ||
            path.indexOf('lockscreen') >= 0) {
          return true;
        }
        var pw = document.querySelectorAll('input[type="password"]');
        for (var i = 0; i < pw.length; i++) {
          var rect = null;
          try { rect = pw[i].getBoundingClientRect(); } catch (e) {}
          if (rect && rect.width > 0 && rect.height > 0 &&
              rect.bottom > 0 && rect.top < window.innerHeight) {
            return true;
          }
        }
        return false;
      }
      // Keyboard hanya dianggap terbuka bila elemen editable
      // BENAR-BENAR fokus saat ini (dihitung ulang tiap detect,
      // tidak pernah macet oleh elemen yang hilang via PJAX) dan
      // viewport menyusut karenanya — atau sesaat sesudah fokus
      // sebelum animasi keyboard selesai. Penyusutan viewport
      // tanpa fokus (header native muncul, safe area, baseline
      // halaman login full-screen) tidak pernah menyembunyikan
      // kapsul (penyebab paling mungkin v1.1.32 tidak tampil).
      function keyboardIsOpen() {
        editableFocused = isEditable(document.activeElement);
        if (!editableFocused) { return false; }
        if (!window.visualViewport || !baselineHeight) { return true; }
        if (keyboardOpen) { return true; }
        return Date.now() - focusAt < 700;
      }
      function elementIsVisible(el) {
        if (!el) { return false; }
        var rect = null;
        try { rect = el.getBoundingClientRect(); } catch (e) {}
        if (!rect || rect.width <= 0 || rect.height <= 0 ||
            rect.bottom <= 0 || rect.right <= 0 ||
            rect.top >= (window.innerHeight || 844) ||
            rect.left >= (window.innerWidth || 390)) {
          return false;
        }
        var style = null;
        try { style = window.getComputedStyle(el); } catch (e) {}
        if (style && (style.display === 'none' ||
            style.visibility === 'hidden' ||
            style.visibility === 'collapse' ||
            parseFloat(style.opacity) === 0)) {
          return false;
        }
        return true;
      }
      // Scanner WEB yang benar-benar terbuka (pengecualian kamera
      // asli CCTV/WhatsApp atau modal scanner web): modal/dialog
      // atau overlay fixed besar yang terlihat dan berciri scanner
      // (judul Scanner <modul>, textbox manual, video). Modal
      // scanner tersembunyi yang tinggal di DOM dan section
      // scanner inline halaman tidak dihitung. Class
      // scanner-active sendiri BUKAN bukti scanner terbuka.
      function visibleWebScannerOpen() {
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"], [class*="scanner" i], ' +
          '[id*="scanner" i], [class*="scan-modal" i], ' +
          '[id*="scan-modal" i]');
        var viewW = window.innerWidth || 390;
        var viewH = window.innerHeight || 844;
        for (var i = 0; i < candidates.length; i++) {
          var el = candidates[i];
          if (el.closest && el.closest('nav.mobile-bottom-nav')) {
            continue;
          }
          if (!elementIsVisible(el)) { continue; }
          var rect = el.getBoundingClientRect();
          if (rect.width < viewW * 0.6 || rect.height < viewH * 0.35) {
            continue;
          }
          var style = null;
          try { style = window.getComputedStyle(el); } catch (e) {}
          var overlay = el.classList.contains('modal') ||
            el.getAttribute('role') === 'dialog' ||
            (style && (style.position === 'fixed' ||
                       style.position === 'absolute'));
          if (!overlay) { continue; }
          var text = cleanText(el.textContent).toLowerCase();
          if (text.length > 4000) { continue; }
          var scannerText = text.indexOf('scanner ') >= 0 ||
            text.indexOf('video packing') >= 0 ||
            text.indexOf('aktifkan kamera') >= 0 ||
            text.indexOf('izinkan & mulai scanner') >= 0 ||
            text.indexOf('menghubungkan kamera') >= 0;
          var manual = false;
          var inputs = el.querySelectorAll('input');
          for (var j = 0; j < inputs.length; j++) {
            var ph = String(inputs[j].getAttribute('placeholder') || '')
              .toLowerCase();
            if (ph.indexOf('ketik barcode') >= 0 ||
                ph.indexOf('ketik nomor resi') >= 0 ||
                ph.indexOf('ketik kode barang') >= 0 ||
                ph.indexOf('ketik no. resi') >= 0 ||
                ph.indexOf('masukkan barcode') >= 0) {
              manual = true;
              break;
            }
          }
          var video = el.querySelector('video');
          if (scannerText || manual ||
              (video && elementIsVisible(video))) {
            return true;
          }
        }
        return false;
      }
      function scannerSessionIsActive(force) {
        if (window.__semogaScannerSessionActive) { return true; }
        var html = document.documentElement;
        if (html.classList.contains('semoga-native-scanning') ||
            (document.body &&
             document.body.classList.contains(
               'semoga-native-scanning'))) {
          return true;
        }
        // Pemindaian modal scanner web mahal; hasil dipakai
        // ulang maks 400ms kecuali dipaksa mutasi relevan.
        var now = Date.now();
        if (!force && now - lastScannerCheckAt < 400) {
          return lastScannerOpen;
        }
        lastScannerCheckAt = now;
        lastScannerOpen = visibleWebScannerOpen();
        return lastScannerOpen;
      }
      // Kembalikan true hanya bila scanner benar-benar terbuka
      // (kapsul boleh sembunyi). Class shell tertinggal tanpa
      // sesi aktif tidak menyembunyikan kapsul dan dibersihkan
      // sesudah masa tenggang 1,2 detik — tenggang supaya class
      // yang baru ditambah webapp saat scanner mulai dibuka
      // (modal/sesi belum sempat terlihat) tidak dibuang di
      // tengah pembukaan; bila sesi/modal muncul, hitungan
      // dibatalkan. Sesudah X/tutup, kapsul kembali seketika
      // karena scannerOpen langsung false, pembersihan menyusul.
      function reconcileScannerShellClasses(force) {
        var roots = [document.documentElement, document.body];
        var present = false;
        var i, j;
        for (i = 0; i < roots.length; i++) {
          if (!roots[i]) { continue; }
          for (j = 0; j < SCANNER_SHELL_CLASSES.length; j++) {
            if (roots[i].classList.contains(
                  SCANNER_SHELL_CLASSES[j])) {
              present = true;
            }
          }
        }
        if (scannerSessionIsActive(force)) {
          scannerClassFirstSeenAt = 0;
          return true;
        }
        if (!present) {
          scannerClassFirstSeenAt = 0;
          return false;
        }
        if (!scannerClassFirstSeenAt) {
          scannerClassFirstSeenAt = Date.now();
          scheduleDetect(1300);
          return false;
        }
        if (Date.now() - scannerClassFirstSeenAt >= 1200) {
          for (i = 0; i < roots.length; i++) {
            if (!roots[i]) { continue; }
            for (j = 0; j < SCANNER_SHELL_CLASSES.length; j++) {
              roots[i].classList.remove(SCANNER_SHELL_CLASSES[j]);
            }
          }
          scannerClassFirstSeenAt = 0;
        }
        return false;
      }
      // Perubahan class html/body (scanner-active ditambah/dilepas
      // webapp, semoga-native-scanning dilepas bridge scanner
      // sesudah X) memicu deteksi seketika, tidak menunggu detak
      // 1 detik, supaya kapsul kembali begitu scanner tutup.
      function observeScannerShellClasses() {
        var roots = [document.documentElement, document.body];
        for (var i = 0; i < roots.length; i++) {
          if (!roots[i] ||
              observedScannerRoots.indexOf(roots[i]) >= 0) {
            continue;
          }
          observedScannerRoots.push(roots[i]);
          try {
            if (!scannerClassObserver) {
              scannerClassObserver = new MutationObserver(function () {
                scheduleDetect(0, true);
              });
            }
            scannerClassObserver.observe(roots[i], {
              attributes: true, attributeFilter: ['class']
            });
          } catch (e) {}
        }
      }
      function normalizePath(path) {
        path = String(path || '/').toLowerCase();
        if (path.length > 1 &&
            path.charAt(path.length - 1) === '/') {
          path = path.substring(0, path.length - 1);
        }
        return path;
      }
      function linkPath(el) {
        try {
          var href = hrefOf(el);
          if (!href || href === '#') { return ''; }
          return normalizePath(
            new URL(href, window.location.href).pathname);
        } catch (e) { return ''; }
      }
      function matchScore(label, el, current) {
        var path = linkPath(el);
        if (!path) { return -1; }
        if (path === current) { return 1000 + path.length; }
        var lower = String(label || '').toLowerCase();
        if ((lower === 'home' || lower === 'beranda' ||
             lower === 'dashboard') &&
            (current === '/dashboard' || current === '/home' ||
             current === '/') &&
            (path === '/dashboard' || path === '/home' ||
             path === '/')) {
          return 900;
        }
        if (path.length > 1 && current.indexOf(path + '/') === 0) {
          return 500 + path.length;
        }
        return -1;
      }
      function buildItems(itemEls) {
        var current = normalizePath(window.location.pathname);
        var labels = [];
        var bestIndex = -1;
        var bestScore = -1;
        var i;
        for (i = 0; i < itemEls.length; i++) {
          labels.push(labelOf(itemEls[i]));
          var score = matchScore(labels[i], itemEls[i], current);
          if (score > bestScore) { bestScore = score; bestIndex = i; }
        }
        var markedActive = -1;
        for (i = 0; i < itemEls.length; i++) {
          if (hasActiveMark(itemEls[i])) { markedActive = i; break; }
        }
        var items = [];
        for (i = 0; i < itemEls.length; i++) {
          var icon = iconOf(itemEls[i], labels[i]);
          var href = hrefOf(itemEls[i]);
          var absolute = '';
          try {
            absolute = href && href !== '#'
              ? new URL(href, window.location.href).href : '';
          } catch (e) { absolute = href; }
          items.push({
            index: i,
            label: labels[i],
            href: absolute,
            icon: icon[1],
            activeIcon: icon[2],
            // Class active webapp yang menentukan (markup persis);
            // pencocokan URL hanya cadangan bila tidak ada tanda.
            active: markedActive >= 0 ? i === markedActive
                    : (bestScore >= 0 ? i === bestIndex
                                      : hasActiveMark(itemEls[i])),
            badge: badgeOf(itemEls[i]),
            // Menu ber-data-nav (mis. Dropship) handler-nya
            // membuka popup, bukan navigasi: pool keep-alive
            // v1.1.59 tidak boleh membypass klik aslinya.
            dataNav: itemEls[i].getAttribute('data-nav') || ''
          });
        }
        return items;
      }

      function installStyle() {
        if (document.getElementById('semoga-bottom-bar-style')) {
          return;
        }
        var style = document.createElement('style');
        style.id = 'semoga-bottom-bar-style';
        style.textContent =
          // Navbar web SELALU tersembunyi (v1.1.51): kapsul
          // native menggantikannya di halaman ber-navbar, dan di
          // halaman yang sengaja tanpa navbar webapp sendiri
          // menyembunyikannya. Aturan menyeluruh ini menutup
          // semua celah dobel: nav kedua/duplikat hasil render
          // ulang, nav yang muncul lagi saat popup/modal dibuka
          // (Data Dropship), dan nav yang belum sempat ditandai
          // detect(). Satu-satunya pengecualian class probe
          // sinkron untuk mengukur keadaan menurut webapp.
          'html:not(.semoga-nav-probe) nav.mobile-bottom-nav {' +
          'display:none !important;visibility:hidden !important;' +
          'pointer-events:none !important;}' +
          'html.semoga-native-bottom-bar [data-semoga-native-nav] {' +
          'display:none !important;visibility:hidden !important;' +
          'pointer-events:none !important;}' +
          'html.semoga-native-bottom-bar [data-semoga-native-spacer] {' +
          'padding-bottom:92px !important;}' +
          'html.semoga-native-bottom-bar ' +
          '[data-semoga-native-empty-spacer] {' +
          'display:none !important;}' +
          'html.semoga-keyboard-open ' +
          '[data-semoga-native-spacer] {' +
          'padding-bottom:0 !important;margin-bottom:0 !important;}' +
          // Area putih di atas keyboard (v1.1.36): padding bawah
          // halaman untuk navbar (92-110px di body/kontainer)
          // dinolkan selama keyboard terbuka di halaman apa pun,
          // termasuk halaman tanpa navbar yang tidak melewati
          // markSpacers. Pulih sendiri saat keyboard tutup
          // (class dilepas). Konten jadi rapat sampai bilah
          // aksesori keyboard, tanpa ruang kosong.
          'html.semoga-keyboard-open body,' +
          'html.semoga-keyboard-open main,' +
          'html.semoga-keyboard-open .content,' +
          'html.semoga-keyboard-open .content-wrapper,' +
          'html.semoga-keyboard-open .page-content,' +
          'html.semoga-keyboard-open .main-content {' +
          'padding-bottom:0 !important;margin-bottom:0 !important;}' +
          'html.semoga-keyboard-open ' +
          '[data-semoga-native-empty-spacer] {' +
          'display:none !important;}';
        (document.head || document.documentElement).appendChild(style);
      }
      function markSpacers() {
        var selectors = [
          'body', 'main', '.content', '.content-wrapper',
          '.page-content', '.main-content', '.container',
          '.container-fluid', '[class*="content"]'
        ];
        var seen = [];
        var markedAny = false;
        var i, j, nodes, el, style, padding;
        for (i = 0; i < selectors.length; i++) {
          nodes = document.querySelectorAll(selectors[i]);
          for (j = 0; j < nodes.length; j++) {
            el = nodes[j];
            if (seen.indexOf(el) >= 0 || isExcluded(el) ||
                el.hasAttribute('data-semoga-native-nav')) {
              continue;
            }
            seen.push(el);
            try {
              style = window.getComputedStyle(el);
              padding = parseFloat(style.paddingBottom) || 0;
            } catch (e) { padding = 0; }
            if (padding >= 48 && padding <= 280) {
              el.setAttribute('data-semoga-native-spacer', '1');
              markedAny = true;
            }
          }
        }
        if (!markedAny && document.body &&
            !document.body.hasAttribute('data-semoga-native-nav')) {
          document.body.setAttribute('data-semoga-native-spacer', '1');
        }
        var parents = [document.body, document.querySelector('main')];
        for (i = 0; i < parents.length; i++) {
          if (!parents[i]) { continue; }
          var children = parents[i].children;
          for (j = 0; j < children.length; j++) {
            el = children[j];
            if (el.hasAttribute('data-semoga-native-nav') ||
                el.hasAttribute('data-semoga-native-spacer') ||
                textOf(el) ||
                el.querySelector('a[href], button, input, textarea, select, img')) {
              continue;
            }
            var rect = null;
            try { rect = el.getBoundingClientRect(); } catch (e) {}
            var cls = classNameOf(el);
            if (rect && rect.height >= 48 && rect.height <= 200 &&
                (cls.indexOf('spacer') >= 0 ||
                 cls.indexOf('bottom') >= 0 ||
                 cls.indexOf('padding') >= 0 ||
                 j === children.length - 1)) {
              el.setAttribute('data-semoga-native-empty-spacer', '1');
            }
          }
        }
      }
      // Bilah keranjang/checkout fixed di bawah (POS) tidak boleh
      // tertutup kapsul: bila masuk zona kapsul (bottom < 92px)
      // geser naik; bila sudah di atas navbar web, biarkan.
      function protectBottomBars() {
        var nodes = document.querySelectorAll(
          '[class*="cart" i], [class*="checkout" i], ' +
          '[id*="cart" i], [id*="checkout" i]');
        var viewH = window.innerHeight || 844;
        var viewW = window.innerWidth || 390;
        for (var i = 0; i < nodes.length; i++) {
          var el = nodes[i];
          if (el.closest && el.closest('nav.mobile-bottom-nav')) {
            continue;
          }
          if (el.hasAttribute('data-semoga-cart-shifted')) { continue; }
          var style = null;
          try { style = window.getComputedStyle(el); } catch (e) {}
          if (!style || (style.position !== 'fixed' &&
              style.position !== 'sticky')) { continue; }
          var rect = null;
          try { rect = el.getBoundingClientRect(); } catch (e) {}
          if (!rect || rect.width < viewW * 0.5 ||
              rect.height <= 0 || rect.height > 160 ||
              rect.bottom < viewH - 170) { continue; }
          var bottom = parseFloat(style.bottom);
          if (isNaN(bottom) || bottom >= 92) { continue; }
          el.setAttribute('data-semoga-cart-shifted',
            el.style.bottom || '');
          el.style.bottom = '92px';
        }
      }
      function clearMarks() {
        var shifted = document.querySelectorAll(
          '[data-semoga-cart-shifted]');
        for (var q = 0; q < shifted.length; q++) {
          shifted[q].style.bottom =
            shifted[q].getAttribute('data-semoga-cart-shifted') || '';
          shifted[q].removeAttribute('data-semoga-cart-shifted');
        }
        var marked = document.querySelectorAll(
          '[data-semoga-native-nav], ' +
          '[data-semoga-native-spacer], ' +
          '[data-semoga-native-empty-spacer]');
        for (var i = 0; i < marked.length; i++) {
          marked[i].removeAttribute('data-semoga-native-nav');
          marked[i].removeAttribute('data-semoga-native-spacer');
          marked[i].removeAttribute('data-semoga-native-empty-spacer');
        }
      }

      function send(state) {
        var key = JSON.stringify(state);
        if (key === lastSent) { return; }
        lastSent = key;
        try {
          window.webkit.messageHandlers.bottomBar.postMessage(state);
        } catch (e) { lastSent = ''; }
      }
      function navSignature(nav) {
        var parts = [];
        for (var i = 0; i < nav.itemEls.length; i++) {
          var el = nav.itemEls[i];
          parts.push((el.getAttribute('href') || '') + '|' +
            classNameOf(el) + '|' +
            cleanText(el.textContent).substring(0, 40));
        }
        return parts.join(';;');
      }
      // Pasang CSS penyembunyi navbar SEGERA (skrip ini jalan di
      // documentStart): navbar web tidak pernah sempat terlukis
      // sekali pun, termasuk sebelum detect() pertama dan saat
      // popup dibuka sebelum detak berikutnya.
      installStyle();
      function detect(force) {
        installStyle();
        observeScannerShellClasses();
        // Class scanner-active/infi-native-scanner-active yang
        // tertinggal tidak pernah menggagalkan deteksi nav di
        // bawah; ia hanya dibersihkan bila tidak ada sesi scanner
        // aktif. scannerOpen true hanya saat scanner sungguhan
        // terbuka, dan saat itulah kapsul boleh sembunyi.
        var scannerOpen = reconcileScannerShellClasses(force);
        // Nav persis webapp menang atas tebakan login: login/PIN
        // tidak merender nav.mobile-bottom-nav, sedangkan dashboard
        // bisa punya field password tersembunyi (modal) yang di
        // v1.1.31 membuat navbar native tidak pernah tampil.
        var nav = findExactBottomNav();
        var html = document.documentElement;
        if (nav && navIntentionallyHidden(nav.container)) {
          nav = null;
        }
        if (!nav) {
          currentNav = null;
          currentItemEls = [];
          lastNavSignature = '';
          lastBuiltItems = [];
          clearMarks();
          html.classList.remove('semoga-native-bottom-bar');
          // Halaman tanpa navbar tetap perlu class keyboard
          // (v1.1.36): padding bawah halaman dinolkan selama
          // keyboard terbuka supaya tidak ada area putih kosong
          // di atas keyboard. Kapsul tetap tidak tampil
          // (hasNav false); keyboardOpen dilaporkan apa adanya.
          var keyboardNoNav = keyboardIsOpen();
          if (keyboardNoNav) {
            html.classList.add('semoga-keyboard-open');
          } else {
            html.classList.remove('semoga-keyboard-open');
          }
          send({ hasNav: false, items: [], authPage: isAuthPage(),
                 keyboardOpen: keyboardNoNav,
                 scannerOpen: scannerOpen });
          return;
        }
        var signature = navSignature(nav);
        var unchanged = !force && signature === lastNavSignature &&
          currentNav === nav.container &&
          nav.container.hasAttribute('data-semoga-native-nav');
        currentNav = nav.container;
        currentItemEls = nav.itemEls;
        html.classList.add('semoga-native-bottom-bar');
        if (!unchanged) {
          clearMarks();
          // Tandai SEMUA nav.mobile-bottom-nav, bukan hanya yang
          // dipilih: duplikat hasil render ulang/popup tidak
          // boleh tampil berdampingan dengan kapsul native.
          var allNavs = document.querySelectorAll(
            'nav.mobile-bottom-nav');
          for (var ni = 0; ni < allNavs.length; ni++) {
            allNavs[ni].setAttribute('data-semoga-native-nav', '1');
          }
          nav.container.setAttribute('data-semoga-native-nav', '1');
          markSpacers();
          protectBottomBars();
          lastNavSignature = signature;
          lastBuiltItems = buildItems(nav.itemEls);
        }
        var keyboard = keyboardIsOpen();
        if (keyboard) {
          html.classList.add('semoga-keyboard-open');
        } else {
          html.classList.remove('semoga-keyboard-open');
        }
        send({ hasNav: true, items: lastBuiltItems, authPage: false,
               keyboardOpen: keyboard, scannerOpen: scannerOpen });
      }
      function scheduleDetect(delay, force) {
        // Throttle, bukan debounce: mutasi beruntun tidak boleh
        // menunda deteksi tanpa batas (starvation).
        if (scanTimer) { return; }
        scanTimer = setTimeout(function () {
          scanTimer = null;
          detect(force);
        }, delay || 60);
      }

      // Ketukan menu navbar native diteruskan ke tautan navbar web
      // yang sebenarnya menurut indeks + href menu yang digambar
      // native, jadi navigasi/handler webapp tetap bekerja untuk
      // role apa pun. Bila DOM sudah berubah, menu dicari dari
      // href-nya; cadangan terakhir navigasi ke href itu sendiri.
      window.__semogaBottomBarTap = function (index, href) {
        var nav = findBottomNav();
        var itemEls = nav ? nav.itemEls : currentItemEls;
        var exactNav = !!(nav && nav.exact);
        var el = itemEls[index] || null;
        if (el && href && !exactNav) {
          var wanted = '';
          try {
            wanted = normalizePath(
              new URL(href, window.location.href).pathname);
          } catch (e) {}
          if (wanted && linkPath(el) && linkPath(el) !== wanted) {
            el = null;
            for (var i = 0; i < itemEls.length; i++) {
              if (linkPath(itemEls[i]) === wanted) {
                el = itemEls[i];
                break;
              }
            }
          }
        }
        window.__semogaSuppressScanTapUntil = Date.now() + 500;
        if (el) {
          // Klik item aslinya selalu: handler webapp yang bekerja,
          // termasuk Dropship (data-nav="dropship") yang membuka
          // popup, bukan navigasi langsung.
          el.click();
          return;
        }
        if (href) {
          try {
            var target = new URL(href, window.location.href);
            if (target.origin === window.location.origin) {
              window.location.href = target.href;
            }
          } catch (e) {}
        }
      };

      function refreshFocus() {
        editableFocused = isEditable(document.activeElement);
        detect();
      }
      function refreshViewport() {
        var vv = window.visualViewport;
        if (!vv) { return; }
        var height = vv.height || 0;
        if (!height) { return; }
        editableFocused = isEditable(document.activeElement);
        if (!editableFocused) {
          if (height > baselineHeight) { baselineHeight = height; }
          keyboardOpen = false;
        } else {
          keyboardOpen = baselineHeight - height > 120;
        }
        detect();
      }
      document.addEventListener('focusin', function (event) {
        if (blurTimer) { clearTimeout(blurTimer); blurTimer = null; }
        if (isEditable(event.target)) {
          editableFocused = true;
          focusAt = Date.now();
          detect();
        }
      }, true);
      document.addEventListener('focusout', function () {
        if (blurTimer) { clearTimeout(blurTimer); }
        blurTimer = setTimeout(function () {
          blurTimer = null;
          refreshFocus();
        }, 140);
      }, true);
      if (window.visualViewport) {
        baselineHeight = window.visualViewport.height || 0;
        window.visualViewport.addEventListener(
          'resize', refreshViewport);
        window.visualViewport.addEventListener(
          'scroll', refreshViewport);
      }
      window.addEventListener('orientationchange', function () {
        baselineHeight = 0;
        setTimeout(refreshViewport, 250);
      });


      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', function () {
          scheduleDetect(0);
        });
      } else {
        scheduleDetect(0);
      }
      window.addEventListener('load', function () {
        scheduleDetect(0);
      });
      window.addEventListener('popstate', function () {
        scheduleDetect(0);
      });
      try {
        var push = history.pushState;
        var replace = history.replaceState;
        history.pushState = function () {
          var r = push.apply(this, arguments);
          scheduleDetect(0);
          return r;
        };
        history.replaceState = function () {
          var r = replace.apply(this, arguments);
          scheduleDetect(0);
          return r;
        };
      } catch (e) {}
      // Navbar yang dirender ulang webapp (termasuk ganti role)
      // ikut terbaca; hanya childList yang diamati supaya tanda
      // kita sendiri (atribut) tidak memicu putaran.
      // Detak penyembuh: keadaan fokus/keyboard yang macet
      // (elemen hilang via PJAX, bfcache, baseline viewport) pulih
      // sendiri paling lambat 1 detik.
      setInterval(function () {
        if (!document.hidden) { detect(); }
      }, 2500);
      window.addEventListener('pageshow', function () {
        lastSent = '';
        scheduleDetect(0);
      });
      try {
        var observer = new MutationObserver(function (mutations) {
          // Optimisasi v1.1.38: hanya mutasi yang menyangkut
          // navbar/cart yang memicu deteksi penuh; mutasi lain
          // (heartbeat POS, tabel, timer) diabaikan. Detak 1
          // detik tetap jadi penyembuh cadangan.
          for (var i = 0; i < mutations.length; i++) {
            var m = mutations[i];
            var t = m.target;
            if (currentNav && t && currentNav.contains &&
                currentNav.contains(t)) {
              scheduleDetect(60, true);
              return;
            }
            var nodes = [];
            var a;
            for (a = 0; a < m.addedNodes.length; a++) {
              nodes.push(m.addedNodes[a]);
            }
            for (a = 0; a < m.removedNodes.length; a++) {
              nodes.push(m.removedNodes[a]);
            }
            for (var j = 0; j < nodes.length; j++) {
              var node = nodes[j];
              if (node.nodeType !== 1) { continue; }
              var ncls = classNameOf(node);
              if (ncls.indexOf('mobile-bottom-nav') >= 0 ||
                  ncls.indexOf('cart') >= 0 ||
                  ncls.indexOf('checkout') >= 0 ||
                  (node.querySelector && node.querySelector(
                    'nav.mobile-bottom-nav'))) {
                scheduleDetect(60, true);
                return;
              }
            }
          }
          if (currentNav && !document.documentElement
                .contains(currentNav)) {
            scheduleDetect(60, true);
          }
        });
        observer.observe(document.documentElement, {
          childList: true, subtree: true
        });
      } catch (e) {}
    })();
    """

    /// Prefetch ringan halaman menu bawah (Home/Absen/Scan/Dropship/Resi)
    /// dan dashboard saat browser idle, supaya pindah menu terasa lebih
    /// cepat (v1.1.3). Hanya GET halaman yang memang ditautkan webapp,
    /// satu origin, dibatasi jumlahnya, dan tidak pernah menyentuh
    /// tautan aksi (logout, hapus, dsb). Bila WKWebView mengabaikan
    /// rel=prefetch, skrip ini tidak berpengaruh apa-apa.
    /// Cache + prefetch ngebut, data tetap fresh (v1.1.44).
    /// Aset statis (CSS/JS/gambar/font) stale-while-revalidate
    /// lewat Cache Storage: tampil seketika dari cache, versi
    /// baru diunduh di latar belakang untuk kunjungan berikut.
    /// HTML halaman menu navbar diprefetch saat idle dan saat
    /// menu disentuh (pointerdown), tapi navigasi sungguhan
    /// selalu memuat dari server mengikuti header cache-nya —
    /// data transaksi/stok/harga tidak pernah disajikan basi
    /// sebagai final.
    private static let prefetchScript = """
    (function () {
      if (window.__semogaPrefetchInstalled) { return; }
      window.__semogaPrefetchInstalled = true;
      // Prefetch hemat (v1.1.57). Cara lama (v1.1.44) justru
      // memperlambat: tiap halaman selesai dimuat, ia
      // me-fetch ulang sampai 60 aset statis (CSS/JS/gambar)
      // untuk Cache Storage yang tidak pernah dipakai
      // WKWebView menyajikan halaman, plus fetch HTML penuh
      // sampai 8 halaman menu navbar. Semua itu berebut
      // koneksi/CPU/server PHP dengan ketukan menu berikutnya
      // — persis yang membuat pindah menu terasa kalah ngebut
      // dari PWA. Sekarang tidak ada fetch latar belakang:
      // hanya <link rel=prefetch> (prioritas terendah, browser
      // yang mengatur, dibatalkan sendiri bila navigasi
      // sungguhan jalan) untuk halaman menu navbar saat idle
      // dan tautan yang disentuh, plus preconnect ke origin
      // lintas-domain yang sudah dipakai halaman ini supaya
      // halaman berikutnya tidak membayar DNS/TLS lagi.
      // Navigasi sungguhan selalu memuat dari server
      // mengikuti header cache-nya: data tetap fresh.
      var BLOCKED = ['logout', 'keluar', 'delete', 'hapus',
                     'sign-out', 'signout'];
      var warmed = {};
      function warmPage(href) {
        if (!href || warmed[href]) { return; }
        if (href.indexOf(window.location.origin) !== 0) { return; }
        if (href === window.location.href) { return; }
        var path = href.toLowerCase();
        for (var b = 0; b < BLOCKED.length; b++) {
          if (path.indexOf(BLOCKED[b]) !== -1) { return; }
        }
        warmed[href] = true;
        try {
          var link = document.createElement('link');
          link.rel = 'prefetch';
          link.as = 'document';
          link.href = href;
          document.head.appendChild(link);
        } catch (e) {}
      }
      function preconnectOrigins() {
        try {
          var seen = {};
          var entries = performance.getEntriesByType
            ? performance.getEntriesByType('resource') : [];
          for (var i = 0; i < entries.length; i++) {
            var origin = '';
            try {
              origin = new URL(entries[i].name).origin;
            } catch (e) {}
            if (!origin || origin === window.location.origin ||
                seen[origin]) { continue; }
            seen[origin] = true;
            var link = document.createElement('link');
            link.rel = 'preconnect';
            link.href = origin;
            link.crossOrigin = 'anonymous';
            document.head.appendChild(link);
          }
        } catch (e) {}
      }
      var ran = false;
      function run() {
        if (ran) { return; }
        ran = true;
        preconnectOrigins();
        var links = document.querySelectorAll(
          'nav.mobile-bottom-nav a[href]');
        for (var i = 0; i < links.length && i < 8; i++) {
          warmPage(links[i].href || '');
        }
      }
      // Sentuh tautan = niat pindah: prefetch halaman itu
      // seketika (prioritas rendah, tanpa fetch duplikat yang
      // berebut dengan navigasi sungguhannya).
      document.addEventListener('pointerdown', function (e) {
        var a = e.target && e.target.closest
          ? e.target.closest('a[href]') : null;
        if (a) { warmPage(a.href || ''); }
      }, true);
      function schedule() {
        if (window.requestIdleCallback) {
          window.requestIdleCallback(run, { timeout: 2000 });
        } else {
          setTimeout(run, 1000);
        }
      }
      if (document.readyState === 'complete') { schedule(); }
      else { window.addEventListener('load', schedule); }
    })();
    """



    /// Polyfill passkey/WebAuthn native Face ID (v1.1.27).
    /// Webapp sudah punya toggle "Login Biometrik" yang memakai
    /// navigator.credentials.create/get, tetapi WKWebView menolaknya
    /// ("The request is not allowed by the user agent or the
    /// platform...") dan toggle macet di "Memproses aktivasi
    /// biometrik...". Skrip ini mengambil alih create/get beropsi
    /// publicKey dan meneruskannya ke authenticator native
    /// (NativePasskeyAuthenticator: kunci ES256 Secure
    /// Enclave/Keychain dilindungi Face ID), lalu mengembalikan
    /// PublicKeyCredential yang bentuknya sama seperti browser.
    /// Promise selalu selesai — sukses atau reject NotAllowedError —
    /// supaya toggle webapp tidak pernah menggantung. Tidak ada UI
    /// biometrik kedua; toggle webapp yang sudah ada yang bekerja.
    private static let passkeyBridgeScript = """
    (function () {
      if (window.__semogaPasskeyInstalled) { return; }
      window.__semogaPasskeyInstalled = true;

      var pending = {};
      var nextId = 1;

      function b64urlFromBuffer(buffer) {
        var bytes = new Uint8Array(buffer);
        var binary = '';
        for (var i = 0; i < bytes.length; i++) {
          binary += String.fromCharCode(bytes[i]);
        }
        return btoa(binary).replace(/[+]/g, '-').replace(/[/]/g, '_')
          .replace(/=+$/, '');
      }
      function bufferFromB64url(text) {
        var b64 = String(text || '').replace(/-/g, '+').replace(/_/g, '/');
        while (b64.length % 4) { b64 += '='; }
        var binary = atob(b64);
        var bytes = new Uint8Array(binary.length);
        for (var i = 0; i < binary.length; i++) { bytes[i] = binary.charCodeAt(i); }
        return bytes.buffer;
      }
      function bufferOf(value) {
        if (!value) { return null; }
        if (value instanceof ArrayBuffer) { return value; }
        if (ArrayBuffer.isView(value)) {
          return value.buffer.slice(value.byteOffset,
            value.byteOffset + value.byteLength);
        }
        return null;
      }
      function domError(name, message) {
        try { return new DOMException(message, name); }
        catch (e) {
          var err = new Error(message);
          err.name = name;
          return err;
        }
      }
      function callNative(action, payload, timeoutMs) {
        return new Promise(function (resolve, reject) {
          var id = nextId++;
          var timer = setTimeout(function () {
            if (pending[id]) {
              delete pending[id];
              reject(domError('NotAllowedError',
                'Permintaan biometrik melewati batas waktu.'));
            }
          }, timeoutMs || 120000);
          pending[id] = {
            resolve: function (value) { clearTimeout(timer); resolve(value); },
            reject: function (error) { clearTimeout(timer); reject(error); }
          };
          payload.action = action;
          payload.id = id;
          try {
            window.webkit.messageHandlers.passkey.postMessage(payload);
          } catch (e) {
            delete pending[id];
            clearTimeout(timer);
            reject(domError('NotAllowedError',
              'Bridge biometrik native tidak tersedia.'));
          }
        });
      }
      window.__semogaPasskeyResolve = function (id, value) {
        var entry = pending[id];
        if (!entry) { return; }
        delete pending[id];
        entry.resolve(value);
      };
      window.__semogaPasskeyReject = function (id, name, message) {
        var entry = pending[id];
        if (!entry) { return; }
        delete pending[id];
        entry.reject(domError(name || 'NotAllowedError', message || 'Gagal.'));
      };

      function makeCredential(result, response) {
        var credential = Object.create(window.PublicKeyCredential.prototype);
        Object.defineProperties(credential, {
          id: { value: result.credentialId, enumerable: true },
          rawId: { value: bufferFromB64url(result.credentialId), enumerable: true },
          type: { value: 'public-key', enumerable: true },
          authenticatorAttachment: { value: 'platform', enumerable: true },
          response: { value: response, enumerable: true }
        });
        credential.getClientExtensionResults = function () { return {}; };
        credential.toJSON = function () {
          var json = {
            id: credential.id,
            rawId: credential.id,
            type: credential.type,
            authenticatorAttachment: 'platform',
            clientExtensionResults: {},
            response: {}
          };
          Object.keys(response).forEach(function (key) {
            var value = response[key];
            if (value instanceof ArrayBuffer) {
              json.response[key] = b64urlFromBuffer(value);
            } else if (value !== null && value !== undefined &&
                       typeof value !== 'function') {
              json.response[key] = value;
            }
          });
          return json;
        };
        return credential;
      }

      function createCredential(publicKey) {
        if (!publicKey || !publicKey.challenge) {
          return Promise.reject(domError('NotSupportedError',
            'Opsi passkey tidak lengkap.'));
        }
        var challenge = b64urlFromBuffer(bufferOf(publicKey.challenge));
        var clientDataJSON = JSON.stringify({
          type: 'webauthn.create',
          challenge: challenge,
          origin: window.location.origin,
          crossOrigin: false
        });
        var algorithms = (publicKey.pubKeyCredParams || []).map(function (p) {
          return p.alg;
        });
        var excludeIds = (publicKey.excludeCredentials || []).map(function (c) {
          return b64urlFromBuffer(bufferOf(c.id));
        });
        var user = publicKey.user || {};
        return callNative('create', {
          challenge: challenge,
          clientDataJSON: clientDataJSON,
          rp: { id: (publicKey.rp && publicKey.rp.id) || window.location.hostname,
                name: (publicKey.rp && publicKey.rp.name) || '' },
          user: { id: user.id ? b64urlFromBuffer(bufferOf(user.id)) : null,
                  name: user.name || '',
                  displayName: user.displayName || '' },
          algorithms: algorithms,
          excludeCredentialIds: excludeIds,
          attestation: publicKey.attestation || 'none'
        }, publicKey.timeout).then(function (result) {
          var response = {
            clientDataJSON: bufferFromB64url(result.clientDataJSON),
            attestationObject: bufferFromB64url(result.attestationObject)
          };
          response.getTransports = function () { return ['internal']; };
          response.getAuthenticatorData = function () {
            return bufferFromB64url(result.authenticatorData);
          };
          response.getPublicKey = function () {
            return bufferFromB64url(result.publicKeySPKI);
          };
          response.getPublicKeyAlgorithm = function () { return -7; };
          return makeCredential(result, response);
        });
      }

      function getCredential(publicKey) {
        if (!publicKey || !publicKey.challenge) {
          return Promise.reject(domError('NotSupportedError',
            'Opsi passkey tidak lengkap.'));
        }
        var challenge = b64urlFromBuffer(bufferOf(publicKey.challenge));
        var clientDataJSON = JSON.stringify({
          type: 'webauthn.get',
          challenge: challenge,
          origin: window.location.origin,
          crossOrigin: false
        });
        var allowIds = (publicKey.allowCredentials || []).map(function (c) {
          return b64urlFromBuffer(bufferOf(c.id));
        });
        return callNative('get', {
          challenge: challenge,
          clientDataJSON: clientDataJSON,
          rpId: publicKey.rpId || window.location.hostname,
          allowCredentialIds: allowIds,
          userVerification: publicKey.userVerification || 'preferred'
        }, publicKey.timeout).then(function (result) {
          var response = {
            clientDataJSON: bufferFromB64url(result.clientDataJSON),
            authenticatorData: bufferFromB64url(result.authenticatorData),
            signature: bufferFromB64url(result.signature),
            userHandle: result.userHandle ?
              bufferFromB64url(result.userHandle) : null
          };
          return makeCredential(result, response);
        });
      }

      if (!window.PublicKeyCredential) {
        window.PublicKeyCredential = function PublicKeyCredential() {};
      }
      window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable =
        function () { return Promise.resolve(true); };
      window.PublicKeyCredential.isConditionalMediationAvailable =
        function () { return Promise.resolve(false); };

      if (!navigator.credentials) {
        try {
          Object.defineProperty(navigator, 'credentials', {
            value: {}, configurable: true
          });
        } catch (e) {}
      }
      var originalCreate = navigator.credentials &&
        navigator.credentials.create ?
        navigator.credentials.create.bind(navigator.credentials) : null;
      var originalGet = navigator.credentials && navigator.credentials.get ?
        navigator.credentials.get.bind(navigator.credentials) : null;

      navigator.credentials.create = function (options) {
        if (options && options.publicKey) {
          // Selalu native: jalur bawaan WKWebView yang gagal dengan
          // "request is not allowed..." tidak pernah dicoba, dan promise
          // ini selalu selesai (sukses atau reject) supaya toggle
          // webapp tidak macet di "Memproses aktivasi biometrik...".
          return createCredential(options.publicKey);
        }
        if (originalCreate) { return originalCreate(options); }
        return Promise.reject(domError('NotSupportedError',
          'Jenis kredensial ini tidak didukung.'));
      };
      navigator.credentials.get = function (options) {
        if (options && options.publicKey) {
          if (options.mediation === 'conditional') {
            // Autofill kondisional tidak didukung; jawab null seperti
            // browser tanpa passkey supaya form login tetap normal.
            return Promise.resolve(null);
          }
          return getCredential(options.publicKey);
        }
        if (originalGet) { return originalGet(options); }
        return Promise.reject(domError('NotSupportedError',
          'Jenis kredensial ini tidak didukung.'));
      };
    })();
    """

    /// Peta native Apple Maps (v1.1.28, MapLibre v1.1.40).
    /// Webapp memakai dua mesin peta: MapLibre GL v4 di
    /// Kunjungan (kontainer #sales-map di #map-view-container,
    /// instance salesMap = new maplibregl.Map, marker DOM
    /// .customer-map-marker/.user-location-marker, rute GeoJSON
    /// source "route" layer "route-line", tombol HTML
    /// #map-route-calc-btn "Rute Kunjungan") dan Leaflet di
    /// trip kurir (#liveMap, #trip-map) serta modul lain
    /// (.leaflet-container, iframe embed OpenStreetMap). Skrip
    /// ini mendeteksi keduanya, menyembunyikan tile/canvas
    /// web-nya, lalu mengirim posisi/ukuran, pusat, zoom,
    /// marker, dan polyline/polygon/circle ke
    /// NativeMapOverlayManager yang menaruh MKMapView persis di
    /// tempat yang sama. Instance ditangkap saat window.L /
    /// window.maplibregl dimuat; bila dibundel lokal, Leaflet
    /// dibaca dari tile/ikon DOM dan MapLibre dari global
    /// salesMap. Tombol HTML di atas peta (Rute Kunjungan)
    /// dikirim sebagai lubang (holes) supaya overlay native
    /// tidak menutupinya dan tetap bisa diklik; kontrol
    /// zoom/lokasi bawaan Leaflet/MapLibre disembunyikan.
    /// Overlay dipotong di atas kapsul navbar bawah native
    /// (cadangan 92px) supaya peta/kontrol tidak bertabrakan
    /// navbar. Ketuk/geser/zoom di peta native kembali sebagai
    /// klik/move Leaflet/MapLibre, jadi handler webapp (pilih
    /// lokasi, isi koordinat, klik marker) tetap yang bekerja.
    /// Thumbnail peta yang sudah terbakar di canvas/foto
    /// watermark dropship tidak disentuh.
    private static let nativeMapBridgeScript = """
    (function () {
      if (window.__semogaNativeMapInstalled) { return; }
      window.__semogaNativeMapInstalled = true;

      var entries = {};
      var sequence = 0;
      var scheduled = false;
      // Instance marker MapLibre yang tertangkap saat dibuat
      // webapp (koordinat persis dari getLngLat, bukan tebakan
      // posisi DOM).
      var capturedMarkers = [];
      // Ruang kapsul navbar bawah native: tinggi kapsul 64pt +
      // 14pt dari tepi bawah + celah 8pt, jadi tepi bawah peta
      // berhenti rapi 8pt di atas kapsul (v1.1.45).
      var BOTTOM_NAV_RESERVE = 86;

      function post(message) {
        try {
          window.webkit.messageHandlers.nativeMap.postMessage(message);
        } catch (e) {}
      }

      function isNumber(value) {
        return typeof value === 'number' && isFinite(value);
      }

      function validLatLng(lat, lng) {
        return isNumber(lat) && isNumber(lng) &&
          lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180;
      }

      function normalizeLatLng(value) {
        if (!value) { return null; }
        var lat;
        var lng;
        if (Array.isArray(value)) {
          lat = Number(value[0]);
          lng = Number(value[1]);
        } else {
          lat = Number(value.lat);
          lng = Number(value.lng != null ? value.lng : value.lon);
        }
        return validLatLng(lat, lng) ? { lat: lat, lng: lng } : null;
      }

      function stripHTML(value) {
        if (value == null) { return ''; }
        var text = String(value);
        try {
          var holder = document.createElement('div');
          holder.innerHTML = text;
          text = holder.textContent || holder.innerText || '';
        } catch (e) {}
        return text.replace(/\\s+/g, ' ').trim().slice(0, 120);
      }

      function ensureStyle() {
        if (document.getElementById('semoga-native-map-style')) { return; }
        var style = document.createElement('style');
        style.id = 'semoga-native-map-style';
        style.textContent =
          '.semoga-native-map .leaflet-tile-pane,' +
          '.semoga-native-map .leaflet-tile,' +
          '.semoga-native-map .maplibregl-canvas ' +
          '{ opacity: 0 !important; }' +
          // Kontrol zoom/kompas/lokasi/attribution bawaan mesin
          // peta web disembunyikan: zoom/geser lewat peta native,
          // attribution dari MapKit. Tombol HTML webapp sendiri
          // (mis. #map-route-calc-btn) BUKAN kontrol bawaan dan
          // tetap tampil lewat lubang overlay (holes).
          '.semoga-native-map .maplibregl-ctrl-group,' +
          '.semoga-native-map .maplibregl-ctrl-attrib,' +
          '.semoga-native-map .leaflet-control-zoom,' +
          '.semoga-native-map .leaflet-control-attribution ' +
          '{ display: none !important; }' +
          '.semoga-native-map { background: transparent !important; }';
        (document.head || document.documentElement).appendChild(style);
      }

      function flattenLatLngs(value, output) {
        if (!value) { return; }
        var single = normalizeLatLng(value);
        if (single) {
          if (output.length < 1000) { output.push(single); }
          return;
        }
        if (Array.isArray(value)) {
          for (var i = 0; i < value.length; i++) {
            flattenLatLngs(value[i], output);
          }
        }
      }

      function collectLayers(map) {
        var markers = [];
        var paths = [];
        if (!map || typeof map.eachLayer !== 'function') {
          return { markers: markers, paths: paths };
        }
        function visit(layer) {
          if (!layer || markers.length >= 200 && paths.length >= 50) { return; }
          try {
            if (typeof layer.eachLayer === 'function' &&
                typeof layer.getLatLng !== 'function' &&
                typeof layer.getLatLngs !== 'function') {
              layer.eachLayer(visit);
              return;
            }
            if (typeof layer.getLatLng === 'function') {
              var point = normalizeLatLng(layer.getLatLng());
              if (!point) { return; }
              if (typeof layer.getRadius === 'function' &&
                  isNumber(Number(layer.getRadius()))) {
                if (paths.length < 50) {
                  paths.push({
                    type: 'circle',
                    center: point,
                    radius: Number(layer.getRadius())
                  });
                }
              } else if (markers.length < 200) {
                var title = '';
                if (layer.options && layer.options.title) {
                  title = stripHTML(layer.options.title);
                }
                if (!title && typeof layer.getPopup === 'function') {
                  var popup = layer.getPopup();
                  if (popup && typeof popup.getContent === 'function') {
                    title = stripHTML(popup.getContent());
                  }
                }
                if (!title && typeof layer.getTooltip === 'function') {
                  var tooltip = layer.getTooltip();
                  if (tooltip && typeof tooltip.getContent === 'function') {
                    title = stripHTML(tooltip.getContent());
                  }
                }
                markers.push({ lat: point.lat, lng: point.lng, title: title });
              }
              return;
            }
            if (typeof layer.getLatLngs === 'function' && paths.length < 50) {
              var points = [];
              flattenLatLngs(layer.getLatLngs(), points);
              if (points.length >= 2) {
                paths.push({
                  type: layer.options && layer.options.fill ? 'polygon' : 'polyline',
                  points: points
                });
              }
            }
          } catch (e) {}
        }
        try { map.eachLayer(visit); } catch (e) {}
        return { markers: markers, paths: paths };
      }


      // Koordinat GeoJSON urutannya [lng, lat], kebalikan Leaflet.
      function normalizeGeoJSONCoord(value) {
        if (!Array.isArray(value) || value.length < 2) { return null; }
        return validLatLng(Number(value[1]), Number(value[0]))
          ? { lat: Number(value[1]), lng: Number(value[0]) } : null;
      }

      function flattenGeoJSONCoords(value, output) {
        if (!value) { return; }
        var single = normalizeGeoJSONCoord(value);
        if (single) {
          if (output.length < 1000) { output.push(single); }
          return;
        }
        if (Array.isArray(value)) {
          for (var i = 0; i < value.length; i++) {
            flattenGeoJSONCoords(value[i], output);
          }
        }
      }

      function geoJSONPaths(data, paths, color) {
        if (!data || typeof data !== 'object' || paths.length >= 50) {
          return;
        }
        if (data.type === 'FeatureCollection' &&
            Array.isArray(data.features)) {
          for (var i = 0; i < data.features.length; i++) {
            geoJSONPaths(data.features[i], paths, color);
          }
          return;
        }
        if (data.type === 'Feature') {
          geoJSONPaths(data.geometry, paths, color);
          return;
        }
        var coords = data.coordinates;
        if (!coords) { return; }
        if (data.type === 'LineString' || data.type === 'Polygon') {
          var points = [];
          flattenGeoJSONCoords(coords, points);
          if (points.length >= 2) {
            paths.push({
              type: data.type === 'Polygon' ? 'polygon' : 'polyline',
              points: points,
              color: color || ''
            });
          }
        } else if (data.type === 'MultiLineString' ||
                   data.type === 'MultiPolygon') {
          for (var j = 0; j < coords.length && paths.length < 50; j++) {
            var part = [];
            flattenGeoJSONCoords(coords[j], part);
            if (part.length >= 2) {
              paths.push({
                type: data.type === 'MultiPolygon'
                  ? 'polygon' : 'polyline',
                points: part,
                color: color || ''
              });
            }
          }
        }
      }

      function markerKindOf(el) {
        var cls = (el && el.className &&
          el.className.toString()) || '';
        // Class penanda bisa di elemen dalam marker, bukan di
        // pembungkus .maplibregl-marker-nya (v1.1.45).
        if (el && el.querySelector) {
          if (el.querySelector('.user-location-marker')) {
            return 'user';
          }
          if (el.querySelector('.customer-map-marker')) {
            return 'customer';
          }
        }
        if (cls.indexOf('user-location') >= 0) { return 'user'; }
        if (cls.indexOf('customer') >= 0) { return 'customer'; }
        return '';
      }

      function markerTitleOf(el) {
        if (!el) { return ''; }
        var title = el.getAttribute && (el.getAttribute('data-name') ||
          el.getAttribute('data-title') || el.getAttribute('title') ||
          el.getAttribute('aria-label'));
        if (!title && el.querySelector) {
          var label = el.querySelector(
            '.marker-label, .customer-name, .map-marker-label, span');
          if (label) { title = label.textContent; }
        }
        if (!title) { title = el.textContent; }
        return stripHTML(title || '');
      }

      // Marker + rute MapLibre (Kunjungan): marker pelanggan DOM
      // .customer-map-marker, lokasi pengguna
      // .user-location-marker, rute GeoJSON source "route"
      // (layer "route-line"). Koordinat marker diambil dari
      // instance maplibregl.Marker tertangkap bila ada, selain
      // itu diproyeksikan dari posisi DOM terhadap pusat/zoom.
      function collectMapLibre(entry, center, zoomLeaflet) {
        var el = entry.el;
        var map = entry.map;
        var markers = [];
        var paths = [];
        var seenEls = [];
        var rect = el.getBoundingClientRect();
        var centerWorld = latLngToWorld(center, zoomLeaflet);
        function pushMarker(point, title, kind) {
          if (!point || markers.length >= 200) { return; }
          for (var i = 0; i < markers.length; i++) {
            if (Math.abs(markers[i].lat - point.lat) < 0.000001 &&
                Math.abs(markers[i].lng - point.lng) < 0.000001 &&
                markers[i].kind === (kind || '')) {
              return;
            }
          }
          markers.push({
            lat: point.lat, lng: point.lng,
            title: title || '', kind: kind || ''
          });
        }
        // Instance marker dari global webapp (salesMarkers per
        // id pelanggan, userLocationMarker) sebagai jaring
        // pengaman bila tangkapan konstruktor terlewat karena
        // MapLibre dimuat sebelum bridge (v1.1.45).
        var globalMarkers = [];
        try {
          var stores = [window.salesMarkers, window.customerMarkers,
                        window.mapMarkers];
          stores.forEach(function (store) {
            if (!store) { return; }
            var values = Array.isArray(store) ? store
              : Object.keys(store).map(function (key) {
                  return store[key];
                });
            values.forEach(function (value) {
              if (value && typeof value.getLngLat === 'function') {
                globalMarkers.push(value);
              }
            });
          });
          if (window.userLocationMarker &&
              typeof window.userLocationMarker.getLngLat ===
                'function') {
            globalMarkers.push(window.userLocationMarker);
          }
        } catch (e) {}
        globalMarkers.forEach(function (marker) {
          var known = capturedMarkers.some(function (captured) {
            return captured.marker === marker;
          });
          if (!known) {
            capturedMarkers.push({ marker: marker, element: null });
          }
        });
        for (var i = 0; i < capturedMarkers.length; i++) {
          var captured = capturedMarkers[i];
          var markerEl = captured.element;
          if (!markerEl && captured.marker &&
              typeof captured.marker.getElement === 'function') {
            try { markerEl = captured.marker.getElement(); } catch (e) {}
            captured.element = markerEl;
          }
          if (!markerEl || !el.contains(markerEl)) { continue; }
          seenEls.push(markerEl);
          var lngLat = null;
          try {
            lngLat = captured.marker.getLngLat &&
              captured.marker.getLngLat();
          } catch (e) {}
          pushMarker(normalizeLatLng(lngLat),
            markerTitleOf(markerEl), markerKindOf(markerEl));
        }
        var domMarkers = el.querySelectorAll(
          '.customer-map-marker, .user-location-marker, ' +
          '.maplibregl-marker');
        for (var j = 0; j < domMarkers.length; j++) {
          var domEl = domMarkers[j];
          var wrapper = domEl.closest
            ? domEl.closest('.maplibregl-marker') : null;
          if (seenEls.indexOf(domEl) >= 0 ||
              (wrapper && seenEls.indexOf(wrapper) >= 0)) {
            continue;
          }
          if (wrapper) { seenEls.push(wrapper); }
          seenEls.push(domEl);
          var markerRect = domEl.getBoundingClientRect();
          if (!markerRect.width && !markerRect.height) { continue; }
          // Jangkar marker MapLibre bawaan di tengah elemen;
          // marker pelanggan webapp labelnya di bawah pin, jadi
          // titik pin kira-kira di tengah-atas elemen.
          var dx = markerRect.left + markerRect.width / 2 -
            (rect.left + rect.width / 2);
          var dy = markerRect.top + markerRect.height / 2 -
            (rect.top + rect.height / 2);
          pushMarker(
            worldToLatLng(centerWorld.x + dx, centerWorld.y + dy,
              zoomLeaflet),
            markerTitleOf(domEl), markerKindOf(domEl));
        }
        // Rute: source GeoJSON dari style (source "route") dan
        // dari getSource langsung; warna dari layer route-line.
        var routeColor = '';
        try {
          var style = map && typeof map.getStyle === 'function'
            ? map.getStyle() : null;
          if (style && Array.isArray(style.layers)) {
            for (var k = 0; k < style.layers.length; k++) {
              var layer = style.layers[k];
              if (layer && layer.id === 'route-line' && layer.paint &&
                  typeof layer.paint['line-color'] === 'string') {
                routeColor = layer.paint['line-color'];
              }
            }
          }
          if (style && style.sources) {
            Object.keys(style.sources).forEach(function (name) {
              var source = style.sources[name];
              if (source && source.type === 'geojson' &&
                  source.data && typeof source.data === 'object') {
                geoJSONPaths(source.data, paths,
                  name === 'route' ? routeColor : '');
              }
            });
          }
        } catch (e) {}
        if (!paths.length && map &&
            typeof map.getSource === 'function') {
          try {
            var routeSource = map.getSource('route');
            var data = routeSource &&
              (routeSource._data ||
               (routeSource._options && routeSource._options.data));
            if (data && typeof data === 'object') {
              geoJSONPaths(data, paths, routeColor);
            }
          } catch (e) {}
        }
        return { markers: markers, paths: paths };
      }

      // Lubang overlay: tombol HTML webapp di atas peta (mis.
      // #map-route-calc-btn "Rute Kunjungan" kanan atas) dan
      // popup peta harus tetap terlihat dan bisa diklik, jadi
      // rect-nya dikirim ke native untuk dilubangi dari overlay
      // MKMapView. Kontrol bawaan Leaflet/MapLibre tidak masuk
      // (disembunyikan CSS), marker tidak masuk (digambar
      // native, ketukannya diteruskan ke elemen marker).
      function collectHoles(entry, rect, clipRect) {
        var el = entry.el;
        var holes = [];
        var candidates = [];
        var routeBtn = document.getElementById('map-route-calc-btn');
        if (routeBtn) { candidates.push(routeBtn); }
        var scopes = [el];
        var parent = el.parentElement;
        if (parent) { scopes.push(parent); }
        var wrap = document.getElementById('map-view-container');
        if (wrap && scopes.indexOf(wrap) < 0) { scopes.push(wrap); }
        scopes.forEach(function (scope) {
          if (!scope.querySelectorAll) { return; }
          var found = scope.querySelectorAll(
            'button, a[href], input, select, [role="button"], ' +
            '.maplibregl-popup, .leaflet-popup');
          for (var i = 0; i < found.length; i++) {
            if (candidates.indexOf(found[i]) < 0) {
              candidates.push(found[i]);
            }
          }
        });
        candidates.forEach(function (node) {
          if (holes.length >= 12) { return; }
          if (node.closest && node.closest(
                '.maplibregl-ctrl-group, .maplibregl-ctrl-attrib, ' +
                '.leaflet-control, .customer-map-marker, ' +
                '.user-location-marker, .maplibregl-marker, ' +
                '.leaflet-marker-icon, nav.mobile-bottom-nav')) {
            return;
          }
          var r = node.getBoundingClientRect();
          if (r.width < 24 || r.height < 20) { return; }
          if (r.width > rect.width * 0.85 &&
              r.height > rect.height * 0.5) { return; }
          var x = Math.max(r.left, clipRect.x);
          var y = Math.max(r.top, clipRect.y);
          var right = Math.min(r.right, clipRect.x + clipRect.width);
          var bottom = Math.min(r.bottom, clipRect.y + clipRect.height);
          if (right - x < 20 || bottom - y < 16) { return; }
          // Hanya yang benar-benar menimpa area peta.
          if (r.right <= rect.left || r.left >= rect.right ||
              r.bottom <= rect.top || r.top >= rect.bottom) {
            return;
          }
          var style = null;
          try { style = window.getComputedStyle(node); } catch (e) {}
          if (style && (style.display === 'none' ||
              style.visibility === 'hidden' ||
              Number(style.opacity) === 0)) {
            return;
          }
          holes.push({
            x: x, y: y,
            width: right - x, height: bottom - y,
            borderRadius: style
              ? (parseFloat(style.borderTopLeftRadius) || 0) : 0
          });
        });
        return holes;
      }

      // Cadangan ruang kapsul navbar bawah native di bawah
      // viewport. Kapsul hanya ada di halaman ber-navbar
      // (nav.mobile-bottom-nav yang memang ditampilkan);
      // halaman yang sengaja menyembunyikan navbar dan keadaan
      // keyboard terbuka (kapsul sembunyi) tidak dicadangkan.
      function bottomNavReserve() {
        if (document.documentElement.classList.contains(
              'semoga-keyboard-open')) {
          return 0;
        }
        var navs = document.querySelectorAll('nav.mobile-bottom-nav');
        for (var i = 0; i < navs.length; i++) {
          if (!navs[i].querySelector('.mobile-nav-item')) { continue; }
          if (navs[i].hasAttribute('data-semoga-native-nav')) {
            return BOTTOM_NAV_RESERVE;
          }
          var roots = [document.documentElement, document.body];
          var scannerClass = false;
          roots.forEach(function (root) {
            if (root && (root.classList.contains('scanner-active') ||
                root.classList.contains(
                  'infi-native-scanner-active'))) {
              scannerClass = true;
            }
          });
          if (scannerClass) { return BOTTOM_NAV_RESERVE; }
          var style = null;
          try { style = window.getComputedStyle(navs[i]); } catch (e) {}
          if (style && (style.display === 'none' ||
              style.visibility === 'hidden' ||
              parseFloat(style.opacity) === 0)) {
            continue;
          }
          return BOTTOM_NAV_RESERVE;
        }
        return 0;
      }

      function worldToLatLng(px, py, zoom) {
        var scale = 256 * Math.pow(2, zoom);
        var lng = px / scale * 360 - 180;
        var n = Math.PI - 2 * Math.PI * py / scale;
        var lat = 180 / Math.PI * Math.atan(
          0.5 * (Math.exp(n) - Math.exp(-n)));
        return validLatLng(lat, lng) ? { lat: lat, lng: lng } : null;
      }

      function latLngToWorld(point, zoom) {
        var scale = 256 * Math.pow(2, zoom);
        var sin = Math.sin(point.lat * Math.PI / 180);
        sin = Math.max(-0.9999, Math.min(0.9999, sin));
        return {
          x: (point.lng + 180) / 360 * scale,
          y: (0.5 - Math.log((1 + sin) / (1 - sin)) / (4 * Math.PI)) * scale
        };
      }

      // Cadangan bila instance Leaflet tidak tertangkap (mis. Leaflet
      // dibundel lokal, bukan window.L): pusat/zoom dibaca dari tile
      // OSM yang sedang tampil, marker dari posisi ikonnya.
      function deriveFromTiles(el, rect) {
        var tiles = el.querySelectorAll('.leaflet-tile, img[src*="tile"]');
        for (var i = 0; i < tiles.length; i++) {
          var src = tiles[i].src || tiles[i].getAttribute('src') || '';
          var match = src.match(/\\/(\\d{1,2})\\/(\\d+)\\/(\\d+)(?:@2x)?\\.(?:png|jpe?g|webp)/i);
          if (!match) { continue; }
          var zoom = Number(match[1]);
          var tileX = Number(match[2]);
          var tileY = Number(match[3]);
          var tileRect = tiles[i].getBoundingClientRect();
          if (!tileRect.width || !tileRect.height) { continue; }
          var scaleX = 256 / tileRect.width;
          var scaleY = 256 / tileRect.height;
          var centerPx = tileX * 256 +
            (rect.width / 2 - (tileRect.left - rect.left)) * scaleX;
          var centerPy = tileY * 256 +
            (rect.height / 2 - (tileRect.top - rect.top)) * scaleY;
          var center = worldToLatLng(centerPx, centerPy, zoom);
          if (!center) { continue; }
          var markers = [];
          var icons = el.querySelectorAll('.leaflet-marker-icon');
          for (var j = 0; j < icons.length && markers.length < 200; j++) {
            var iconRect = icons[j].getBoundingClientRect();
            if (!iconRect.width && !iconRect.height) { continue; }
            // Titik jangkar ikon marker Leaflet ada di tengah-bawah.
            var dx = iconRect.left + iconRect.width / 2 -
              (rect.left + rect.width / 2);
            var dy = iconRect.bottom - (rect.top + rect.height / 2);
            var marker = worldToLatLng(centerPx + dx, centerPy + dy, zoom);
            if (marker) {
              markers.push({
                lat: marker.lat,
                lng: marker.lng,
                title: stripHTML(icons[j].getAttribute('title') || '')
              });
            }
          }
          return { center: center, zoom: zoom, markers: markers, paths: [] };
        }
        return null;
      }

      function deriveFromOSMIframe(el) {
        var src = el.src || el.getAttribute('src') || '';
        if (src.indexOf('openstreetmap') === -1) { return null; }
        try {
          var url = new URL(src, window.location.href);
          var marker = (url.searchParams.get('marker') || '').split(',');
          var center = normalizeLatLng([Number(marker[0]), Number(marker[1])]);
          var bbox = (url.searchParams.get('bbox') || '').split(',').map(Number);
          var zoom = 15;
          if (bbox.length === 4 && bbox.every(isNumber) && bbox[2] > bbox[0]) {
            if (!center) {
              center = normalizeLatLng([(bbox[1] + bbox[3]) / 2,
                (bbox[0] + bbox[2]) / 2]);
            }
            var rect = el.getBoundingClientRect();
            zoom = Math.log2(360 / (bbox[2] - bbox[0]) *
              Math.max(rect.width, 1) / 256);
            zoom = Math.max(2, Math.min(19, zoom));
          }
          if (!center) { return null; }
          return {
            center: center,
            zoom: zoom,
            markers: marker.length === 2 ? [{
              lat: center.lat, lng: center.lng, title: ''
            }] : [],
            paths: []
          };
        } catch (e) {
          return null;
        }
      }

      function visibleState(el, rect) {
        var style = window.getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden' ||
            Number(style.opacity) === 0 || rect.width < 40 || rect.height < 40) {
          return null;
        }
        var viewportWidth = window.innerWidth;
        var viewportHeight = window.innerHeight;
        var clip = {
          x: Math.max(rect.left, 0),
          y: Math.max(rect.top, 0),
          right: Math.min(rect.right, viewportWidth),
          bottom: Math.min(rect.bottom, viewportHeight)
        };
        if (clip.right - clip.x < 40 || clip.bottom - clip.y < 40) {
          return null;
        }
        // Tabrakan navbar (v1.1.40): overlay dipotong di atas
        // kapsul navbar bawah native, supaya peta dan kontrol
        // bawahnya tidak tertutup kapsul. Kapsul native bukan
        // elemen DOM, jadi elementFromPoint di bawah tidak bisa
        // melihatnya; cadangan ruangnya dihitung dari ada
        // tidaknya navbar web di halaman ini.
        var reserve = bottomNavReserve();
        if (reserve > 0) {
          clip.bottom = Math.min(clip.bottom,
            viewportHeight - reserve);
        }
        if (clip.right - clip.x < 40 || clip.bottom - clip.y < 40) {
          return null;
        }
        // Elemen tetap yang menutupi peta (header/navigasi bawah/modal):
        // titik tengah tertutup berarti peta sedang di belakang modal,
        // sembunyikan overlay. Bilah lebar di tepi atas/bawah memotong
        // area klip supaya overlay tidak menutupi navigasi webapp.
        var points = [
          [rect.left + rect.width / 2, rect.top + rect.height / 2],
          [rect.left + rect.width / 2, rect.top + 6],
          [rect.left + rect.width / 2, rect.bottom - 6],
          [rect.left + 6, rect.top + rect.height / 2],
          [rect.right - 6, rect.top + rect.height / 2]
        ];
        for (var i = 0; i < points.length; i++) {
          var x = points[i][0];
          var y = points[i][1];
          if (x < 0 || y < 0 || x >= viewportWidth || y >= viewportHeight) {
            continue;
          }
          var top = document.elementFromPoint(x, y);
          if (!top || top === el || el.contains(top)) { continue; }
          if (i === 0) { return null; }
          var cover = top.getBoundingClientRect();
          if (cover.width >= rect.width * 0.5) {
            if (cover.top > rect.top && cover.top < clip.bottom &&
                y > rect.top + rect.height / 2) {
              clip.bottom = Math.min(clip.bottom, cover.top);
            }
            if (cover.bottom < rect.bottom && cover.bottom > clip.y &&
                y < rect.top + rect.height / 2) {
              clip.y = Math.max(clip.y, cover.bottom);
            }
          }
        }
        if (clip.right - clip.x < 40 || clip.bottom - clip.y < 40) {
          return null;
        }
        return {
          clipRect: {
            x: clip.x,
            y: clip.y,
            width: clip.right - clip.x,
            height: clip.bottom - clip.y
          },
          borderRadius: parseFloat(style.borderTopLeftRadius) || 0,
          // Sudut hanya membulat bila tepi klip berimpit tepi
          // peta asli; tepi bawah yang dipotong di atas navbar
          // lurus rapi, bukan membulat melayang (v1.1.45).
          corners: {
            top: clip.y <= rect.top + 1,
            bottom: clip.bottom >= rect.bottom - 1,
            left: clip.x <= rect.left + 1,
            right: clip.right >= rect.right - 1
          }
        };
      }

      function isDarkPage() {
        // Pilihan manual webapp menang (v1.1.43): peta native
        // tidak gelap saat pengguna memakai mode light.
        try {
          var stored = String(
            window.localStorage.getItem('themeMode') ||
            window.localStorage.getItem('theme') ||
            window.localStorage.getItem('theme_mode') || '')
            .toLowerCase();
          if (stored === 'light' || stored === 'terang') {
            return false;
          }
          if (stored === 'dark' || stored === 'gelap') {
            return true;
          }
        } catch (e) {}
        var root = document.documentElement;
        var body = document.body;
        var marker = ((root && root.className) || '') + ' ' +
          ((body && body.className) || '') + ' ' +
          ((root && root.getAttribute('data-theme')) || '') + ' ' +
          ((body && body.getAttribute('data-theme')) || '');
        if (/dark|gelap/i.test(marker)) { return true; }
        if (/light|terang/i.test(marker)) { return false; }
        return !!(window.matchMedia &&
          window.matchMedia('(prefers-color-scheme: dark)').matches);
      }

      function syncEntry(entry, force) {
        var el = entry.el;
        if (!el || !document.documentElement.contains(el)) {
          post({ action: 'remove', id: entry.id });
          delete entries[entry.id];
          return;
        }
        var rect = el.getBoundingClientRect();
        var visible = visibleState(el, rect);
        if (!visible) {
          if (entry.lastVisible) {
            entry.lastVisible = false;
            entry.lastSent = '';
            post({ action: 'remove', id: entry.id });
          }
          return;
        }
        var state = null;
        if (entry.map && typeof entry.map.getCenter === 'function') {
          var center = normalizeLatLng(entry.map.getCenter());
          var zoom = Number(entry.map.getZoom());
          if (center && isNumber(zoom)) {
            if (entry.kind === 'maplibre') {
              // Zoom MapLibre berbasis tile 512px, Leaflet/native
              // 256px: skala yang sama adalah zoom Leaflet =
              // zoom MapLibre + 1.
              var zoomLeaflet = zoom + 1;
              var ml = collectMapLibre(entry, center, zoomLeaflet);
              state = {
                center: center,
                zoom: zoomLeaflet,
                markers: ml.markers,
                paths: ml.paths
              };
            } else {
              var layers = collectLayers(entry.map);
              state = {
                center: center,
                zoom: zoom,
                markers: layers.markers,
                paths: layers.paths
              };
            }
          }
        }
        if (!state && el.tagName === 'IFRAME') {
          state = deriveFromOSMIframe(el);
        }
        if (!state) {
          state = deriveFromTiles(el, rect);
        }
        if (!state) {
          if (entry.lastVisible) {
            entry.lastVisible = false;
            entry.lastSent = '';
            post({ action: 'remove', id: entry.id });
          }
          return;
        }
        el.classList.add('semoga-native-map');
        entry.lastCenter = state.center;
        entry.lastZoom = state.zoom;
        var message = {
          action: 'upsert',
          id: entry.id,
          rect: {
            x: rect.left, y: rect.top,
            width: rect.width, height: rect.height
          },
          clipRect: visible.clipRect,
          borderRadius: visible.borderRadius,
          corners: visible.corners,
          center: state.center,
          zoom: state.zoom,
          markers: state.markers,
          paths: state.paths,
          holes: collectHoles(entry, rect, visible.clipRect),
          dark: isDarkPage()
        };
        var serialized = JSON.stringify(message);
        if (!force && serialized === entry.lastSent) { return; }
        entry.lastSent = serialized;
        entry.lastVisible = true;
        post(message);
      }

      function syncAll(force) {
        discover();
        Object.keys(entries).forEach(function (id) {
          syncEntry(entries[id], force);
        });
      }

      function scheduleSync() {
        if (scheduled) { return; }
        scheduled = true;
        var run = function () {
          scheduled = false;
          syncAll(false);
        };
        if (window.requestAnimationFrame) {
          window.requestAnimationFrame(run);
        } else {
          setTimeout(run, 16);
        }
      }

      function register(el, map, kind) {
        if (!el || el.nodeType !== 1) { return null; }
        ensureStyle();
        var id = el.getAttribute('data-semoga-native-map-id');
        if (!id) {
          sequence += 1;
          id = 'map-' + sequence;
          el.setAttribute('data-semoga-native-map-id', id);
        }
        var entry = entries[id];
        if (!entry) {
          entry = {
            id: id,
            el: el,
            map: map || null,
            kind: kind || '',
            lastCenter: null,
            lastZoom: 15,
            lastSent: '',
            lastVisible: false,
            suppressUntil: 0
          };
          entries[id] = entry;
        }
        if (kind && !entry.kind) { entry.kind = kind; }
        if (map && entry.map !== map) {
          entry.map = map;
          if (kind) { entry.kind = kind; }
          entry.lastSent = '';
          if (typeof map.on === 'function') {
            if (entry.kind === 'maplibre') {
              ['moveend', 'zoomend', 'resize', 'load',
               'sourcedata', 'styledata'].forEach(function (name) {
                try { map.on(name, scheduleSync); } catch (e) {}
              });
            } else {
              map.on('moveend zoomend layeradd layerremove resize',
                scheduleSync);
            }
          }
        }
        return entry;
      }

      function discover() {
        var containers = document.querySelectorAll('.leaflet-container');
        for (var i = 0; i < containers.length; i++) {
          register(containers[i], null, 'leaflet');
        }
        // MapLibre Kunjungan: #sales-map (.maplibregl-map sesudah
        // instance dibuat). Instance global salesMap dipakai
        // bila tangkapan konstruktor terlewat (mis. PJAX).
        var mlContainers = document.querySelectorAll(
          '.maplibregl-map, #sales-map');
        for (var m = 0; m < mlContainers.length; m++) {
          var mlMap = null;
          try {
            if (window.salesMap &&
                typeof window.salesMap.getContainer === 'function' &&
                window.salesMap.getContainer() === mlContainers[m]) {
              mlMap = window.salesMap;
            }
          } catch (e) {}
          register(mlContainers[m], mlMap, 'maplibre');
        }
        // Trip kurir Leaflet: #liveMap, #trip-map (biasanya sudah
        // .leaflet-container, ini jaring pengaman sebelum init).
        var tripContainers = document.querySelectorAll(
          '#liveMap, #trip-map');
        for (var t = 0; t < tripContainers.length; t++) {
          register(tripContainers[t], null, 'leaflet');
        }
        var frames = document.querySelectorAll(
          'iframe[src*="openstreetmap"]');
        for (var j = 0; j < frames.length; j++) {
          register(frames[j], null, 'iframe');
        }
      }

      function wrapLeaflet(L) {
        if (!L || typeof L.map !== 'function' || L.__semogaNativeMapWrapped) {
          return L;
        }
        try {
          Object.defineProperty(L, '__semogaNativeMapWrapped', {
            value: true, configurable: true
          });
        } catch (e) {
          L.__semogaNativeMapWrapped = true;
        }
        var originalMap = L.map;
        L.map = function () {
          var map = originalMap.apply(this, arguments);
          try {
            var target = arguments[0];
            var el = typeof target === 'string'
              ? document.getElementById(target) : target;
            if (!el && map && typeof map.getContainer === 'function') {
              el = map.getContainer();
            }
            if (el) {
              register(el, map, 'leaflet');
              setTimeout(scheduleSync, 0);
              setTimeout(scheduleSync, 300);
            }
          } catch (e) {}
          return map;
        };
        return L;
      }

      // Tangkap Leaflet saat dimuat webapp, sebelum peta pertama dibuat,
      // supaya instance-nya (pusat/zoom/marker/polyline) bisa disinkron
      // persis. Bila Leaflet dibundel lokal, jalur cadangan tile/marker
      // DOM di deriveFromTiles yang bekerja.
      var currentL = window.L;
      if (currentL) { wrapLeaflet(currentL); }
      try {
        Object.defineProperty(window, 'L', {
          configurable: true,
          enumerable: true,
          get: function () { return currentL; },
          set: function (value) { currentL = wrapLeaflet(value); }
        });
      } catch (e) {}

      function wrapMapLibre(gl) {
        if (!gl || typeof gl.Map !== 'function' ||
            gl.__semogaNativeMapWrapped) {
          return gl;
        }
        try {
          Object.defineProperty(gl, '__semogaNativeMapWrapped', {
            value: true, configurable: true
          });
        } catch (e) {
          gl.__semogaNativeMapWrapped = true;
        }
        var OriginalMap = gl.Map;
        function WrappedMap(options) {
          var map = new OriginalMap(options);
          try {
            var el = typeof map.getContainer === 'function'
              ? map.getContainer() : null;
            if (!el && options && options.container) {
              el = typeof options.container === 'string'
                ? document.getElementById(options.container)
                : options.container;
            }
            if (el) {
              register(el, map, 'maplibre');
              setTimeout(scheduleSync, 0);
              setTimeout(scheduleSync, 300);
              setTimeout(scheduleSync, 1000);
            }
          } catch (e) {}
          return map;
        }
        WrappedMap.prototype = OriginalMap.prototype;
        Object.keys(OriginalMap).forEach(function (key) {
          WrappedMap[key] = OriginalMap[key];
        });
        gl.Map = WrappedMap;
        if (typeof gl.Marker === 'function') {
          var OriginalMarker = gl.Marker;
          function WrappedMarker(options) {
            var marker = new OriginalMarker(options);
            try {
              var element = typeof marker.getElement === 'function'
                ? marker.getElement()
                : (options && options.element) || null;
              capturedMarkers.push({ marker: marker, element: element });
              if (capturedMarkers.length > 500) {
                capturedMarkers.splice(0,
                  capturedMarkers.length - 500);
              }
              setTimeout(scheduleSync, 0);
            } catch (e) {}
            return marker;
          }
          WrappedMarker.prototype = OriginalMarker.prototype;
          Object.keys(OriginalMarker).forEach(function (key) {
            WrappedMarker[key] = OriginalMarker[key];
          });
          gl.Marker = WrappedMarker;
        }
        return gl;
      }

      // Tangkap MapLibre saat dimuat webapp, sebelum salesMap
      // dibuat, sama seperti Leaflet di atas.
      var currentGL = window.maplibregl;
      if (currentGL) { wrapMapLibre(currentGL); }
      try {
        Object.defineProperty(window, 'maplibregl', {
          configurable: true,
          enumerable: true,
          get: function () { return currentGL; },
          set: function (value) { currentGL = wrapMapLibre(value); }
        });
      } catch (e) {}

      // Peristiwa dari peta native: ketukan (pilih lokasi) dan geser/zoom.
      // Diteruskan ke Leaflet sebagai klik/move webapp sendiri, jadi
      // handler webapp (isi koordinat, pindah marker) tetap yang bekerja.
      window.__semogaNativeMapEvent = function (id, type, lat, lng, zoom) {
        var entry = entries[id];
        if (!entry || !validLatLng(Number(lat), Number(lng))) { return; }
        entry.suppressUntil = Date.now() + 900;
        var point = { lat: Number(lat), lng: Number(lng) };
        try {
          if (entry.map && entry.kind === 'maplibre') {
            if (type === 'tap') {
              // Ketukan tepat di marker pelanggan: klik elemen
              // marker aslinya supaya handler webapp (buka detail
              // toko/popup) tetap yang bekerja.
              var tappedMarker = null;
              if (entry.lastCenter) {
                var mapRect = entry.el.getBoundingClientRect();
                var cWorld = latLngToWorld(entry.lastCenter,
                  entry.lastZoom || 15);
                var pWorld = latLngToWorld(point,
                  entry.lastZoom || 15);
                var tapX = mapRect.left + mapRect.width / 2 +
                  (pWorld.x - cWorld.x);
                var tapY = mapRect.top + mapRect.height / 2 +
                  (pWorld.y - cWorld.y);
                var markerEls = entry.el.querySelectorAll(
                  '.customer-map-marker, .user-location-marker, ' +
                  '.maplibregl-marker');
                for (var mi = 0; mi < markerEls.length; mi++) {
                  var mr = markerEls[mi].getBoundingClientRect();
                  if (tapX >= mr.left - 8 && tapX <= mr.right + 8 &&
                      tapY >= mr.top - 8 && tapY <= mr.bottom + 8) {
                    tappedMarker = markerEls[mi];
                    break;
                  }
                }
              }
              if (tappedMarker) {
                tappedMarker.dispatchEvent(new MouseEvent('click', {
                  bubbles: true, cancelable: true
                }));
              } else if (typeof entry.map.fire === 'function') {
                var pointPx = null;
                try {
                  pointPx = typeof entry.map.project === 'function'
                    ? entry.map.project([point.lng, point.lat]) : null;
                } catch (e) {}
                entry.map.fire('click', {
                  lngLat: { lng: point.lng, lat: point.lat },
                  point: pointPx,
                  originalEvent: null
                });
              }
            } else if (type === 'region' &&
                       typeof entry.map.jumpTo === 'function') {
              // Zoom native (basis 256px) kembali ke zoom
              // MapLibre (basis 512px): kurang 1.
              entry.map.jumpTo({
                center: [point.lng, point.lat],
                zoom: isNumber(Number(zoom))
                  ? Number(zoom) - 1 : entry.map.getZoom()
              });
            }
          } else if (entry.map) {
            var latlng = window.L && typeof window.L.latLng === 'function'
              ? window.L.latLng(point.lat, point.lng) : point;
            if (type === 'tap' && typeof entry.map.fire === 'function') {
              var containerPoint = null;
              var layerPoint = null;
              if (typeof entry.map.latLngToContainerPoint === 'function') {
                containerPoint = entry.map.latLngToContainerPoint(latlng);
              }
              if (typeof entry.map.latLngToLayerPoint === 'function') {
                layerPoint = entry.map.latLngToLayerPoint(latlng);
              }
              entry.map.fire('click', {
                latlng: latlng,
                layerPoint: layerPoint,
                containerPoint: containerPoint,
                originalEvent: null
              });
            } else if (type === 'region' &&
                       typeof entry.map.setView === 'function') {
              entry.map.setView([point.lat, point.lng],
                isNumber(Number(zoom)) ? Number(zoom) : entry.map.getZoom(),
                { animate: false });
            }
          } else if (type === 'tap') {
            // Tanpa instance Leaflet: kirim klik DOM pada titik proyeksi
            // supaya handler klik kontainer webapp tetap menerima.
            var rect = entry.el.getBoundingClientRect();
            var derived = deriveFromTiles(entry.el, rect) ||
              deriveFromOSMIframe(entry.el);
            var clientX = rect.left + rect.width / 2;
            var clientY = rect.top + rect.height / 2;
            if (derived) {
              var centerWorld = latLngToWorld(derived.center, derived.zoom);
              var pointWorld = latLngToWorld(point, derived.zoom);
              clientX += pointWorld.x - centerWorld.x;
              clientY += pointWorld.y - centerWorld.y;
            }
            entry.el.dispatchEvent(new MouseEvent('click', {
              bubbles: true,
              cancelable: true,
              clientX: clientX,
              clientY: clientY
            }));
          }
          entry.el.dispatchEvent(new CustomEvent('semoga-native-map', {
            bubbles: true,
            detail: { type: type, lat: point.lat, lng: point.lng, zoom: zoom }
          }));
        } catch (e) {}
        setTimeout(scheduleSync, 50);
      };

      // Kontrak eksplisit bila webapp mau memanggil sendiri.
      window.InfiNativeMap = {
        refresh: function () { syncAll(true); },
        remove: function () {
          Object.keys(entries).forEach(function (id) {
            post({ action: 'remove', id: id });
            delete entries[id];
          });
        }
      };

      window.addEventListener('scroll', scheduleSync, true);
      window.addEventListener('resize', scheduleSync);
      window.addEventListener('orientationchange', scheduleSync);
      document.addEventListener('visibilitychange', scheduleSync);
      if (window.MutationObserver && document.documentElement) {
        var observer = new MutationObserver(function (mutations) {
          // Halaman tanpa peta (POS dsb) tidak dibebani: hanya bereaksi
          // bila peta sudah terdaftar atau node peta baru muncul.
          if (Object.keys(entries).length) {
            // Hanya mutasi di dalam kontainer peta atau node
            // modal/backdrop (visibilitas) yang relevan; gerak
            // peta sendiri tertangkap peristiwa Leaflet + scroll.
            for (var k = 0; k < mutations.length; k++) {
              var mt = mutations[k].target;
              if (mt && mt.closest &&
                  mt.closest('.leaflet-container, .maplibregl-map, #sales-map')) {
                scheduleSync();
                return;
              }
              var added2 = mutations[k].addedNodes;
              for (var q = 0; q < added2.length; q++) {
                var an = added2[q];
                if (an.nodeType === 1 &&
                    /modal|backdrop|dialog/i.test(
                      (an.className &&
                       an.className.toString()) || '')) {
                  scheduleSync();
                  return;
                }
              }
            }
            return;
          }
          for (var i = 0; i < mutations.length; i++) {
            var added = mutations[i].addedNodes;
            for (var j = 0; j < added.length; j++) {
              var node = added[j];
              if (node.nodeType === 1 &&
                  (node.classList.contains('leaflet-container') ||
                   node.classList.contains('maplibregl-map') ||
                   node.id === 'sales-map' ||
                   (node.querySelector &&
                    node.querySelector('.leaflet-container, .maplibregl-map, #sales-map, #liveMap, #trip-map, iframe[src*="openstreetmap"]')))) {
                scheduleSync();
                return;
              }
            }
          }
        });
        observer.observe(document.documentElement, {
          childList: true, subtree: true
        });
      }
      // Instance yang dibuat sebelum skrip penuh tiba dicatat
      // stub peta (v1.1.57); daftarkan sekarang supaya pusat/
      // zoom/marker-nya persis seperti tangkapan langsung.
      try {
        var pendingMaps = window.__semogaMapPending;
        if (pendingMaps) {
          (pendingMaps.maps || []).forEach(function (item) {
            register(item.el, item.map, item.kind);
          });
          (pendingMaps.markers || []).forEach(function (item) {
            capturedMarkers.push(item);
          });
          window.__semogaMapPending = null;
        }
      } catch (e) {}
      setInterval(function () {
        // Halaman tanpa peta tidak dipindai berkala sama
        // sekali (v1.1.57; sebelumnya querySelector kontainer
        // tetap jalan tiap 700ms di semua halaman). Mutasi
        // node peta baru tertangkap observer di atas, dan
        // stub peta memuat skrip ini begitu kontainer muncul.
        if (document.hidden) { return; }
        if (!Object.keys(entries).length) { return; }
        syncAll(false);
      }, 700);
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', scheduleSync);
      } else {
        scheduleSync();
      }
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate,
                             WKDownloadDelegate, WKScriptMessageHandler,
                             CLLocationManagerDelegate {
        weak var webView: WKWebView?
        var loadedURL: URL?
        /// Halaman ini yang sedang tampil (v1.1.59 keep-alive
        /// ala Shisen): hanya halaman aktif yang boleh
        /// memunculkan scanner/kamera/picker/dialog/peta dan
        /// melaporkan keadaan ke chrome native. Halaman menu
        /// lain dipertahankan hidup di latar belakang.
        var isActivePage = true
        /// Kapan halaman ini terakhir selesai dimuat, untuk
        /// memutuskan refresh latar belakang saat ditampilkan
        /// lagi supaya data tetap fresh.
        private(set) var lastFinishedAt: Date?
        /// Hook pool: halaman selesai/gagal dimuat (antrean
        /// prewarm menu, tukar halaman pending, dsb).
        var onPageFinished: ((Bool) -> Void)?
        var isPresentingNative: Bool {
            scannerPresented || photoCameraPresented
        }
        private let onLoadFailure: (Error) -> Void
        private let onLoadSuccess: () -> Void
        private let onThemeColor: (Bool, UIColor?, UIColor?, String?) -> Void
        private let onHeaderState: (NativeHeaderState) -> Void
        private let onBottomBarState: (NativeBottomBarState) -> Void
        /// Tema terakhir yang dilaporkan bridge (v1.1.41), untuk
        /// membersihkan backdrop modal halaman lama saat navigasi
        /// tanpa mengubah mode terang/gelap yang sedang tampil.
        private var lastThemeDark = false
        private var lastThemePreference: String?
        private var lastHeaderColor: UIColor?

        // MARK: Transisi halaman (snapshot crossfade)
        /// Overlay snapshot halaman sebelumnya selama halaman baru dimuat,
        /// supaya tidak ada flash putih/lompatan seperti di browser.
        private var snapshotOverlay: UIView?
        private var snapshotTimeout: DispatchWorkItem?
        private(set) var hasLoadedPage = false
        private var shouldSnapshotNextNavigation = false
        /// Snapshot khusus reload/tarik refresh (v1.1.49): ditahan
        /// sampai halaman baru benar-benar tampil, bukan dilepas
        /// saat commit seperti pindah menu. Tanpa ini webview
        /// kosong putih selama reload (laporan pengguna), karena
        /// sejak v1.1.46 reload sengaja tanpa snapshot supaya
        /// header tidak kedip — kedipnya sekarang dicegah laporan
        /// tema yang dibekukan selama tarikan + snapshot hanya
        /// menutupi area webview, header/navbar native di atasnya
        /// tidak ikut tertutup maupun berubah.
        private var snapshotIsReload = false
        private var snapshotShownAt: Date?
        private var snapshotSpinner: UIView?
        private var snapshotReadyPoll: DispatchWorkItem?

        // MARK: Scanner native
        private var scannerPresented = false
        /// Generator denyutan ketukan tombol scan. Ditahan sebagai
        /// properti dan disiapkan (prepare) supaya denyutannya
        /// benar-benar terasa; generator sesaat yang langsung
        /// dilepas sering tidak sempat berdenyut.
        private let scanTapHaptic = UIImpactFeedbackGenerator(style: .medium)
        private weak var presentedScanner: NativeScannerViewController?

        // MARK: Kamera foto native
        private var photoCameraPresented = false
        /// Kamera foto yang dipanaskan saat form Data Dropship
        /// tampil (v1.1.51), siap ditampilkan seketika.
        private var warmedPhotoCamera: NativePhotoCameraViewController?
        /// Kamera foto yang sedang tampil; callback hanya
        /// diterima dari kamera ini, callback basi sesi lama
        /// tidak boleh membersihkan sesi baru (v1.1.56).
        private weak var presentedPhotoCamera:
            NativePhotoCameraViewController?

        // MARK: Passkey/WebAuthn native Face ID (v1.1.27)
        private let passkeyAuthenticator = NativePasskeyAuthenticator()

        // MARK: Peta native Apple Maps (v1.1.28)
        private let nativeMapManager = NativeMapOverlayManager()

        // MARK: Printer Bluetooth native (v1.1.23)
        private lazy var bluetoothBridge: BluetoothPrinterBridge = {
            let bridge = BluetoothPrinterBridge()
            bridge.evaluateJS = { [weak self] script in
                DispatchQueue.main.async {
                    self?.webView?.evaluateJavaScript(
                        script, completionHandler: nil)
                }
            }
            bridge.presenter = { [weak self] in
                self?.topViewController()
            }
            return bridge
        }()

        // MARK: Geolocation native
        /// Satu permintaan getCurrentPosition yang sedang menunggu fix.
        private struct GeoRequest {
            let highAccuracy: Bool
            /// Batas waktu webapp (detik sejak permintaan masuk);
            /// penantian fix akurat tidak boleh melewatinya.
            let timeoutSeconds: TimeInterval
            let startedAt = Date()
            /// Fix terbaik sejauh ini (akurasi horizontal terkecil, segar).
            var best: CLLocation?
        }
        private lazy var locationManager: CLLocationManager = {
            let manager = CLLocationManager()
            manager.delegate = self
            // Presisi penuh selalu: watermark dropship/kunjungan butuh
            // koordinat setepat GPS, bukan perkiraan 100 meter.
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = kCLDistanceFilterNone
            manager.pausesLocationUpdatesAutomatically = false
            return manager
        }()
        /// Fix terakhir yang valid, hanya dipakai bila masih sangat segar
        /// DAN akurat; selain itu permintaan menunggu fix baru.
        private var cachedLocation: CLLocation?
        /// Permintaan getCurrentPosition yang menunggu, per id.
        private var pendingOneShots: [Int: GeoRequest] = [:]
        /// Id watchPosition yang aktif.
        private var watchIds: Set<Int> = []
        /// Timer timeout per id permintaan.
        private var timeoutTimers: [Int: Timer] = [:]
        /// Timer "cukup menunggu perbaikan" per id: sesudah fix pertama
        /// yang belum cukup akurat, beri waktu singkat mencari fix lebih
        /// baik, lalu jawab dengan fix terbaik yang ada.
        private var settleTimers: [Int: Timer] = [:]

        init(onLoadFailure: @escaping (Error) -> Void,
             onLoadSuccess: @escaping () -> Void,
             onThemeColor: @escaping (Bool, UIColor?, UIColor?, String?) -> Void,
             onHeaderState: @escaping (NativeHeaderState) -> Void,
             onBottomBarState: @escaping (NativeBottomBarState) -> Void) {
            self.onLoadFailure = onLoadFailure
            self.onLoadSuccess = onLoadSuccess
            self.onThemeColor = onThemeColor
            self.onHeaderState = onHeaderState
            self.onBottomBarState = onBottomBarState
        }

        /// Halaman menu disembunyikan (pindah tab): hentikan
        /// kerja latar yang boros/berbahaya — watch GPS dan
        /// overlay peta native tidak boleh jalan di halaman
        /// yang tidak tampil. Keadaan halaman (scroll, form,
        /// popup) sendiri dipertahankan apa adanya.
        func suspendBackgroundWork() {
            nativeMapManager.clearAll()
            resetGeolocationState()
            // Ringan (v1.1.60): kamera hangat halaman yang
            // disembunyikan dibuang (sesi AVCapture tidak
            // boleh hidup di latar) dan overlay snapshot
            // dibersihkan, supaya RAM/CPU halaman latar
            // benar-benar lepas.
            if let warmed = warmedPhotoCamera {
                warmedPhotoCamera = nil
                warmed.discardPrewarm()
            }
            removeSnapshotOverlay(animated: false)
        }

        /// Tandai halaman basi (login/logout di halaman
        /// lain): refresh latar belakang wajib jalan saat
        /// halaman ini ditampilkan lagi.
        func markStale() {
            lastFinishedAt = nil
        }

        /// Refresh data lunak (v1.1.61) berhasil tanpa muat
        /// ulang rangka: halaman dianggap fresh lagi.
        func markRefreshed() {
            lastFinishedAt = Date()
        }

        /// Reload khusus refresh data latar (v1.1.61) tidak
        /// boleh ditahan snapshot: rangka tampil dari cache
        /// halaman yang sama dan data fresh melukis
        /// progresif, bukan menunggu didFinish + poll.
        private var suppressNextReloadSnapshot = false
        func reloadForDataRefresh() {
            suppressNextReloadSnapshot = true
            removeSnapshotOverlay(animated: false)
            webView?.reload()
        }

        /// Muat ulang akar menu di webview ini (pengguna
        /// mengetuk menu yang halamannya sudah bergeser ke
        /// detail). Tanpa snapshot penahan (v1.1.61):
        /// konten akar melukis progresif seketika mengikuti
        /// ketukan, snapshot lama membuat konten terasa
        /// tertinggal dari pill navbar.
        func loadMenuRoot(_ url: URL) {
            shouldSnapshotNextNavigation = false
            removeSnapshotOverlay(animated: false)
            webView?.load(URLRequest(url: url))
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
            // Halaman menu yang dipertahankan hidup di latar
            // belakang tidak boleh membuka aplikasi luar.
            if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
                if isActivePage { UIApplication.shared.open(url) }
                decisionHandler(.cancel)
                return
            }

            // Link wa.me / api.whatsapp.com -> buka WhatsApp, jangan di dalam webview.
            if let host = url.host?.lowercased(),
               host == "wa.me" || host.hasSuffix(".whatsapp.com") || host == "whatsapp.com" {
                if isActivePage { UIApplication.shared.open(url) }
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
                case .linkActivated, .formSubmitted, .formResubmitted:
                    shouldSnapshotNextNavigation = true
                    snapshotIsReload = false
                    // Navigasi biasa mengambil alih overlay reload
                    // yang mungkin masih tampil: spinner refresh
                    // tidak boleh tertinggal di transisi menu.
                    snapshotSpinner?.removeFromSuperview()
                    snapshotSpinner = nil
                case .reload:
                    // Reload/tarik refresh (v1.1.49): snapshot
                    // diambil SEKARANG, sebelum navigasi dimulai,
                    // selagi halaman lama (termasuk indikator
                    // refresh webapp) masih tampil utuh. Menunggu
                    // didStartProvisionalNavigation berisiko
                    // menangkap halaman yang sudah dikosongkan
                    // webview. Overlay ditahan sampai halaman baru
                    // siap tampil (lihat didFinish), jadi tidak ada
                    // putih kosong dan tidak ada kedip header:
                    // header/navbar native berada di luar area
                    // snapshot dan laporan tema dibekukan selama
                    // tarikan (v1.1.46).
                    shouldSnapshotNextNavigation = false
                    if suppressNextReloadSnapshot {
                        suppressNextReloadSnapshot = false
                        removeSnapshotOverlay(animated: false)
                    } else {
                        showSnapshotOverlay(of: webView,
                                            isReload: true)
                    }
                default:
                    break
                }
            }

            // Petunjuk URL untuk menyembunyikan header native lebih awal
            // saat menuju halaman mobile khusus/login, supaya tidak
            // sempat tampil di atas halaman yang header-nya sendiri.
            // Deteksi DOM bridge header tetap yang memutuskan akhir;
            // ini hanya mendahului supaya transisinya tidak berkedip.
            if navigationAction.targetFrame?.isMainFrame == true {
                let path = url.path.lowercased()
                // scanout/mobile_scan tidak lagi disembunyikan
                // lebih awal (v1.1.50): header native sebelumnya
                // dipertahankan lalu judul/aksi berganti fade ke
                // header mobile native halaman tujuan, tanpa
                // kedip hilang-muncul.
                if path.contains("login") || path.contains("/auth")
                    || path.contains("/pin") || path.contains("pin_lock")
                    || path.contains("lockscreen") {
                    var state = NativeHeaderState()
                    state.layout = .login
                    onHeaderState(state)
                    // Login/PIN tidak punya navbar bawah: sembunyikan
                    // kapsul native lebih awal, jangan menunggu
                    // deteksi DOM halaman tujuan (v1.1.30).
                    onBottomBarState(NativeBottomBarState())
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
            // Backdrop modal halaman lama tidak boleh tertinggal
            // menggelapkan strip halaman baru (v1.1.41, laporan
            // strip Dropship abu gelap): halaman baru melaporkan
            // backdrop-nya sendiri bila modal memang terbuka.
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.onThemeColor(self.lastThemeDark, nil,
                                  self.lastHeaderColor,
                                  self.lastThemePreference)
            }
            // Peta halaman lama tidak boleh tertinggal di halaman baru.
            nativeMapManager.clearAll()
            // Lepas overlay snapshot secepat mungkin (v1.1.5): crossfade
            // dimulai 0,08 detik setelah commit dengan fade 0,12 detik,
            // supaya halaman baru terasa muncul nyaris seketika. Latar
            // webview sudah sewarna palette tema, jadi tidak ada flash
            // putih. didFinish tetap mem-fade bila datang lebih dulu.
            // Kecuali reload (v1.1.49): commit bukan tanda halaman
            // baru sudah tampil — sesudah commit pun webview bisa
            // masih kosong putih menunggu render/data, persis
            // laporan pengguna. Snapshot reload ditahan sampai
            // didFinish + pemeriksaan kesiapan konten.
            if snapshotOverlay != nil, !snapshotIsReload {
                // Konten seketika (v1.1.61): snapshot dilepas
                // tepat di commit, tanpa poll readyState.
                // Poll v1.1.58 menahan konten lama sampai
                // dokumen interactive sehingga konten terasa
                // tertinggal dari pill navbar yang sudah
                // berpindah; header web sudah disembunyikan
                // bridge sejak documentStart, jadi tidak ada
                // kedip header yang perlu ditunggu.
                fadeOutSnapshotOverlay()
            }
        }

        func webView(_ webView: WKWebView,
                     didStartProvisionalNavigation navigation: WKNavigation!) {
            // Overlay reload sudah dipasang di decidePolicyFor
            // sebelum halaman lama dikosongkan; jangan tangkap
            // ulang di sini, yang tertangkap bisa halaman kosong.
            if snapshotOverlay != nil, snapshotIsReload {
                shouldSnapshotNextNavigation = false
                return
            }
            guard shouldSnapshotNextNavigation else { return }
            shouldSnapshotNextNavigation = false
            showSnapshotOverlay(of: webView, isReload: false)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasLoadedPage = true
            lastFinishedAt = Date()
            onPageFinished?(true)
            if snapshotOverlay != nil, snapshotIsReload {
                // Halaman baru selesai dimuat, tapi belum tentu
                // sudah ter-render/berisi (data bisa menyusul
                // lewat AJAX): periksa kesiapan konten dulu,
                // baru lepas snapshot halus (v1.1.49).
                pollReloadSnapshotReady(attempt: 0, readyStreak: 0)
            } else {
                fadeOutSnapshotOverlay()
            }
            onLoadSuccess()
        }

        /// Kesiapan halaman tujuan pindah menu (v1.1.58):
        /// snapshot halaman lama baru memudar bila dokumen
        /// sudah interactive/complete (header bridge sudah
        /// memutuskan layout di DOMContentLoaded, jadi header
        /// web tidak sempat berkedip di bawah header native).
        private func pollMenuSnapshotReady(attempt: Int) {
            guard snapshotOverlay != nil, !snapshotIsReload else {
                return
            }
            guard let webView = webView else {
                fadeOutSnapshotOverlay()
                return
            }
            webView.evaluateJavaScript(
                "document.readyState") { [weak self] result, _ in
                guard let self = self,
                      self.snapshotOverlay != nil,
                      !self.snapshotIsReload else { return }
                let ready = (result as? String) != "loading"
                if ready || attempt >= 18 {
                    self.fadeOutSnapshotOverlay()
                    return
                }
                let poll = DispatchWorkItem { [weak self] in
                    self?.pollMenuSnapshotReady(
                        attempt: attempt + 1)
                }
                self.snapshotReadyPoll = poll
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.05, execute: poll)
            }
        }

        /// Pemeriksaan kesiapan halaman sesudah reload (v1.1.49):
        /// snapshot halaman lama baru dilepas bila dokumen selesai
        /// dimuat DAN isinya benar-benar tampil (teks terlihat
        /// cukup), dua kali berturut-turut supaya render pertama
        /// sempat terlukis. Halaman kosong yang hanya berisi
        /// tombol melayang (mis. "AI") belum dianggap siap.
        /// Batas percobaan memastikan snapshot tidak menggantung
        /// di halaman yang memang minim teks.
        private func pollReloadSnapshotReady(attempt: Int,
                                             readyStreak: Int) {
            guard snapshotOverlay != nil, snapshotIsReload else { return }
            guard let webView = webView else {
                fadeOutSnapshotOverlay()
                return
            }
            let script = """
            (function () {
              var text = (document.body && document.body.innerText || '')
                .replace(/\\s+/g, ' ').trim();
              return document.readyState + '|' + text.length;
            })()
            """
            webView.evaluateJavaScript(script) { [weak self] result, _ in
                guard let self = self,
                      self.snapshotOverlay != nil,
                      self.snapshotIsReload else { return }
                var ready = false
                if let value = result as? String {
                    let parts = value.split(separator: "|")
                    if parts.count == 2,
                       parts[0] != "loading",
                       let textLength = Int(parts[1]) {
                        ready = textLength >= 20
                    }
                }
                let streak = ready ? readyStreak + 1 : 0
                // Konten seketika (v1.1.61): cukup dokumen
                // interactive + teks tampil, sekali cek.
                // Menunggu complete + dua streak v1.1.49
                // menahan konten fresh di belakang snapshot
                // lama berdetik-detik.
                if streak >= 1 || attempt >= 40 {
                    self.releaseReloadSnapshot()
                    return
                }
                let poll = DispatchWorkItem { [weak self] in
                    self?.pollReloadSnapshotReady(
                        attempt: attempt + 1, readyStreak: streak)
                }
                self.snapshotReadyPoll = poll
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.05, execute: poll)
            }
        }

        /// Lepas snapshot reload dengan fade halus; bila refresh
        /// selesai sangat cepat, tahan sebentar (total tampil
        /// minimal 0,35 detik) supaya tidak berkedip sekejap.
        private func releaseReloadSnapshot() {
            // Tanpa tahan minimum (v1.1.61): konten fresh
            // tampil begitu siap, tidak ditahan 0,35 detik.
            let wait: TimeInterval = 0
            if wait <= 0 {
                fadeOutSnapshotOverlay()
                return
            }
            let release = DispatchWorkItem { [weak self] in
                self?.fadeOutSnapshotOverlay()
            }
            snapshotReadyPoll = release
            DispatchQueue.main.asyncAfter(
                deadline: .now() + wait, execute: release)
        }

        // MARK: Snapshot crossfade antar halaman

        private func showSnapshotOverlay(of webView: WKWebView,
                                         isReload: Bool) {
            // Snapshot halaman latar tidak boleh menutupi
            // halaman yang sedang tampil (v1.1.59).
            guard isActivePage else { return }
            removeSnapshotOverlay(animated: false)
            guard let snapshot = webView.snapshotView(afterScreenUpdates: false),
                  let superview = webView.superview else { return }
            snapshot.frame = webView.frame
            snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Overlay tidak boleh memblokir sentuhan.
            snapshot.isUserInteractionEnabled = false
            superview.addSubview(snapshot)
            snapshotOverlay = snapshot
            snapshotIsReload = isReload
            snapshotShownAt = Date()
            if isReload {
                // Indikator refresh tetap terlihat bergerak:
                // indikator webapp ikut tertangkap di snapshot
                // (diam), jadi spinner native kecil di tengah atas
                // meneruskannya selama halaman baru dimuat.
                let pill = UIView(frame: CGRect(
                    x: snapshot.bounds.midX - 22, y: 14,
                    width: 44, height: 44))
                pill.autoresizingMask = [.flexibleLeftMargin,
                                         .flexibleRightMargin]
                pill.backgroundColor = lastThemeDark
                    ? UIColor.black.withAlphaComponent(0.55)
                    : UIColor.white.withAlphaComponent(0.92)
                pill.layer.cornerRadius = 22
                pill.layer.shadowColor = UIColor.black.cgColor
                pill.layer.shadowOpacity = 0.12
                pill.layer.shadowRadius = 6
                pill.layer.shadowOffset = CGSize(width: 0, height: 2)
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.color = lastThemeDark
                    ? .white : UIColor.systemGray
                spinner.center = CGPoint(x: 22, y: 22)
                spinner.startAnimating()
                pill.addSubview(spinner)
                snapshot.addSubview(pill)
                snapshotSpinner = pill
            }
            // Pengaman: overlay pindah menu tidak pernah
            // menggantung lebih dari 0,9 detik. Overlay reload
            // ditahan sampai halaman baru siap, jadi pengamannya
            // 10 detik — cukup untuk server lambat, tetap tidak
            // menggantung selamanya bila navigasi macet.
            let timeout = DispatchWorkItem { [weak self] in
                self?.fadeOutSnapshotOverlay()
            }
            snapshotTimeout = timeout
            DispatchQueue.main.asyncAfter(
                deadline: .now() + (isReload ? 10 : 0.9),
                execute: timeout)
        }

        private func fadeOutSnapshotOverlay() {
            snapshotTimeout?.cancel()
            snapshotTimeout = nil
            snapshotReadyPoll?.cancel()
            snapshotReadyPoll = nil
            guard let overlay = snapshotOverlay else {
                snapshotIsReload = false
                snapshotShownAt = nil
                snapshotSpinner = nil
                return
            }
            // Reload dilepas lebih halus (0,28 detik) daripada
            // pindah menu (0,12 detik): halaman yang sama muncul
            // kembali, bukan halaman lain yang menggantikan.
            let duration = snapshotIsReload ? 0.28 : 0.10
            snapshotOverlay = nil
            snapshotIsReload = false
            snapshotShownAt = nil
            snapshotSpinner = nil
            UIView.animate(withDuration: duration,
                           delay: 0,
                           options: [.curveEaseOut],
                           animations: {
                overlay.alpha = 0
            }, completion: { _ in
                overlay.removeFromSuperview()
            })
        }

        private func removeSnapshotOverlay(animated: Bool) {
            snapshotTimeout?.cancel()
            snapshotTimeout = nil
            snapshotReadyPoll?.cancel()
            snapshotReadyPoll = nil
            snapshotOverlay?.removeFromSuperview()
            snapshotOverlay = nil
            snapshotIsReload = false
            snapshotShownAt = nil
            snapshotSpinner = nil
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            // Navigasi gagal: overlay langsung dibuang supaya layar error tampil.
            removeSnapshotOverlay(animated: false)
            onPageFinished?(false)
            reportFailure(error)
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!,
                     withError error: Error) {
            removeSnapshotOverlay(animated: false)
            onPageFinished?(false)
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
            // Halaman latar tidak boleh menavigasi dirinya diam-diam.
            if isActivePage, let url = navigationAction.request.url {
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
            // Kamera/mikrofon hanya untuk halaman yang tampil:
            // halaman menu latar (mis. scanout yang di-prewarm)
            // tidak boleh menyalakan kamera diam-diam.
            decisionHandler(isActivePage ? .grant : .deny)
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
            guard isActivePage, let top = topViewController() else {
                fallback()
                return
            }
            top.present(alert, animated: true)
        }

        // MARK: - Scanner native & warna tema: pesan dari JS

        /// Denyutan singkat saat tombol scan diketuk (v1.1.18),
        /// sama di semua modul scanner termasuk POS.
        private func playScanTapHaptic() {
            guard isActivePage else { return }
            scanTapHaptic.prepare()
            scanTapHaptic.impactOccurred()
        }

        private func handleScannerMessage() {
            // Halaman latar (prewarm menu scan) yang auto-start
            // scanner dijawab batal, tidak memunculkan kamera
            // di atas halaman yang sedang dipakai (v1.1.59).
            guard isActivePage else {
                evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
                return
            }
            // Scanner sudah tampil: panggilan berikutnya bergabung ke
            // sesi yang sama di bridge JS, jadi di sini cukup abaikan.
            // Dulu keadaan ini memanggil __semogaScanCancel yang
            // me-reject semua promise dan memicu webapp retry membuka
            // kamera lagi — penyebab scanner tampil dua kali.
            if scannerPresented {
                // Scanner benar-benar masih tampil: bergabung ke sesi
                // yang sama. Tapi bila flag nyangkut (presentasi
                // sebelumnya gagal/dismiss tanpa callback), reset
                // supaya buka-ulang tidak diabaikan selamanya —
                // penantian getUserMedia yang menggantung itulah yang
                // membuat webapp menampilkan error kamera.
                if let current = presentedScanner,
                   current.view.window != nil || current.isBeingPresented {
                    // Akui ke bridge JS supaya watchdog-nya tidak
                    // mengira presentasi gagal (v1.1.19).
                    evaluateScannerJS("window.__semogaScannerPresented && window.__semogaScannerPresented();")
                    return
                }
                scannerPresented = false
                presentedScanner = nil
            }
            let scanner = NativeScannerViewController()
            // Full-screen sungguhan, diset SEBELUM present. Menyetelnya
            // di viewDidLoad terlambat (presentasi sudah ditentukan
            // sebagai sheet) sehingga UI kamera tidak memenuhi layar.
            scanner.modalPresentationStyle = .fullScreen
            scanner.onResult = { [weak self] value in
                guard let self = self else { return }
                self.scannerPresented = false
                self.presentedScanner = nil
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
                self.presentedScanner = nil
                self.evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
            }
            scannerPresented = true
            presentedScanner = scanner
            presentScanner(scanner, attempt: 0)
        }

        /// Presentasi scanner tanpa animasi (v1.1.3), dengan retry
        /// singkat bila view controller teratas sedang transisi
        /// (mis. scanner/kamera sebelumnya baru dismiss saat
        /// pengguna membuka scanner lagi dengan cepat). Bila
        /// presentasi tetap tidak terjadi, flag direset dan
        /// penantian getUserMedia dijawab batal — tidak menggantung.
        private func presentScanner(_ scanner: NativeScannerViewController,
                                    attempt: Int) {
            guard presentedScanner === scanner else { return }
            guard let top = topViewController() else {
                if attempt < 30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.presentScanner(scanner, attempt: attempt + 1)
                    }
                } else {
                    scannerPresented = false
                    presentedScanner = nil
                    evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
                }
                return
            }
            if top === scanner { return }
            if top.isBeingDismissed || top.isBeingPresented ||
                top.transitionCoordinator != nil {
                if attempt < 30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.presentScanner(scanner, attempt: attempt + 1)
                    }
                    return
                }
            }
            top.present(scanner, animated: false)
            // Verifikasi benar-benar tampil; present() yang gagal
            // diam-diam (transisi lain berjalan) dicoba lagi.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self = self, self.presentedScanner === scanner else { return }
                if scanner.view.window != nil || scanner.isBeingPresented {
                    self.evaluateScannerJS("window.__semogaScannerPresented && window.__semogaScannerPresented();")
                } else if scanner.view.window == nil && !scanner.isBeingPresented {
                    if attempt < 30 {
                        self.presentScanner(scanner, attempt: attempt + 1)
                    } else {
                        self.scannerPresented = false
                        self.presentedScanner = nil
                        self.evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
                    }
                }
            }
        }

        private func handlePhotoCameraMessage(_ body: [String: Any]) {
            // Jalur kontrak dropship (v1.1.8): hasil/batal diteruskan
            // ke promise takePhoto() webapp, bukan ke bridge
            // getUserMedia. Promise itu harus selalu selesai, jadi
            // keadaan terhalang pun dijawab batal, tidak digantung.
            let isDropship = (body["dropship"] as? NSNumber)?.boolValue ?? false
            let cancelJS = isDropship
                ? "window.__semogaDropshipPhotoCancel && window.__semogaDropshipPhotoCancel();"
                : "window.__semogaPhotoCancel && window.__semogaPhotoCancel();"
            // Kamera foto sudah tampil (atau scanner sedang tampil):
            // panggilan berikutnya bergabung ke sesi yang sama di
            // bridge JS, jadi di sini cukup abaikan. Khusus dropship,
            // promise-nya dijawab batal supaya webapp tidak menunggu
            // selamanya (bridge JS-nya sendiri sudah mendedupe
            // panggilan selama satu promise berjalan).
            // Prewarm (v1.1.51): form Data Dropship tampil, sesi
            // kamera dikonfigurasi + dijalankan lebih dulu di
            // latar belakang supaya ketukan Kamera menampilkan
            // layar seketika. Tidak ada promise yang dijawab di
            // jalur ini; kamera hangat dibuang bila tidak dipakai
            // dalam 60 detik atau sesi lain mengambil alih.
            if (body["action"] as? String) == "prewarm" {
                guard isActivePage,
                      !photoCameraPresented, !scannerPresented
                else { return }
                let warmed = warmedPhotoCamera
                    ?? NativePhotoCameraViewController()
                warmed.prepareForReuse(
                    facing: body["facing"] as? String ?? "environment")
                warmed.modalPresentationStyle = .fullScreen
                warmedPhotoCamera = warmed
                warmed.prewarmSession()
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                    [weak self, weak warmed] in
                    guard let self = self, let warmed = warmed,
                          self.warmedPhotoCamera === warmed else {
                        return
                    }
                    self.warmedPhotoCamera = nil
                    warmed.discardPrewarm()
                }
                return
            }
            guard isActivePage else {
                evaluateScannerJS(cancelJS)
                return
            }
            // Flag nyangkut (presentasi sebelumnya gagal/dismiss
            // tanpa callback) tidak boleh mengunci kamera
            // selamanya: bila kamera yang tercatat sudah tidak
            // tampil, reset dan lanjutkan buka baru (v1.1.56).
            if photoCameraPresented {
                if let current = presentedPhotoCamera,
                   current.viewIfLoaded?.window != nil ||
                    current.isBeingPresented {
                    if isDropship { evaluateScannerJS(cancelJS) }
                    return
                }
                photoCameraPresented = false
                presentedPhotoCamera = nil
            }
            guard !scannerPresented else {
                if isDropship { evaluateScannerJS(cancelJS) }
                return
            }
            guard let top = topViewController(),
                  !top.isBeingDismissed, !top.isBeingPresented,
                  top.transitionCoordinator == nil else {
                // Presenter sedang transisi (kamera/scanner baru
                // dismiss): jawab batal supaya promise webapp
                // tidak menggantung, pengguna ketuk lagi.
                evaluateScannerJS(cancelJS)
                return
            }
            photoCameraPresented = true
            // Pakai kamera yang sudah dipanaskan bila ada: sesi
            // sudah berjalan, presentasi tanpa jeda konfigurasi.
            let requestedFacing =
                body["facing"] as? String ?? "environment"
            let camera = warmedPhotoCamera
                ?? NativePhotoCameraViewController()
            warmedPhotoCamera = nil
            camera.prepareForReuse(facing: requestedFacing)
            // Full-screen sungguhan, diset sebelum present (v1.1.2).
            camera.modalPresentationStyle = .fullScreen
            camera.onPhoto = { [weak self, weak camera] dataURL in
                guard let self = self,
                      self.presentedPhotoCamera === camera else {
                    return
                }
                self.photoCameraPresented = false
                self.presentedPhotoCamera = nil
                // Sesi yang sudah dikonfigurasi dipakai lagi
                // untuk buka berikutnya (v1.1.55).
                self.warmedPhotoCamera = camera
                guard let data = try? JSONSerialization.data(withJSONObject: [dataURL]),
                      let jsonArray = String(data: data, encoding: .utf8) else {
                    if isDropship { self.evaluateScannerJS(cancelJS) }
                    return
                }
                let literal = String(jsonArray.dropFirst().dropLast())
                if isDropship {
                    self.evaluateScannerJS("window.__semogaDropshipPhotoResult && window.__semogaDropshipPhotoResult(\(literal));")
                } else {
                    self.evaluateScannerJS("window.__semogaPhotoResult && window.__semogaPhotoResult(\(literal));")
                }
            }
            camera.onCancel = { [weak self, weak camera] in
                guard let self = self,
                      self.presentedPhotoCamera === camera else {
                    return
                }
                self.photoCameraPresented = false
                self.presentedPhotoCamera = nil
                self.warmedPhotoCamera = camera
                self.evaluateScannerJS(cancelJS)
            }
            presentedPhotoCamera = camera
            // Tanpa animasi, sama seperti scanner (v1.1.3).
            top.present(camera, animated: false)
            // Verifikasi benar-benar tampil; present() yang
            // gagal diam-diam (transisi lain berjalan) tidak
            // boleh meninggalkan flag + promise menggantung.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                [weak self, weak camera] in
                guard let self = self, let camera = camera,
                      self.presentedPhotoCamera === camera else {
                    return
                }
                if camera.viewIfLoaded?.window == nil,
                   !camera.isBeingPresented {
                    self.photoCameraPresented = false
                    self.presentedPhotoCamera = nil
                    self.warmedPhotoCamera = camera
                    self.evaluateScannerJS(cancelJS)
                }
            }
        }

        private func evaluateScannerJS(_ script: String) {
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(script, completionHandler: nil)
            }
        }

        /// Pesan polyfill passkey (v1.1.27). Origin diambil dari
        /// frame pengirim, bukan dari JS, dan setiap permintaan
        /// selalu dijawab resolve/reject supaya toggle "Login
        /// Biometrik" webapp tidak macet di "Memproses aktivasi".
        private func handlePasskeyMessage(_ message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let action = body["action"] as? String,
                  let id = (body["id"] as? NSNumber)?.intValue else { return }
            guard isActivePage else {
                rejectPasskey(id: id, name: "NotAllowedError",
                              message: "Halaman tidak aktif.")
                return
            }
            let requestURL = message.frameInfo.request.url
            let origin: String
            if let url = requestURL, let scheme = url.scheme,
               let host = url.host {
                origin = url.port.map { "\(scheme)://\(host):\($0)" }
                    ?? "\(scheme)://\(host)"
            } else {
                origin = ""
            }
            let completion: (Result<[String: Any],
                NativePasskeyAuthenticator.PasskeyError>) -> Void =
            { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let value):
                    guard let data = try? JSONSerialization.data(
                        withJSONObject: value),
                        let json = String(data: data, encoding: .utf8)
                    else {
                        self.rejectPasskey(id: id, name: "UnknownError",
                                           message: "Hasil passkey tidak bisa dibaca.")
                        return
                    }
                    self.evaluateScannerJS(
                        "window.__semogaPasskeyResolve && window.__semogaPasskeyResolve(\(id), \(json));")
                case .failure(let error):
                    self.rejectPasskey(id: id, name: error.domName,
                                       message: error.message)
                }
            }
            switch action {
            case "create":
                passkeyAuthenticator.create(
                    options: body, origin: origin, completion: completion)
            case "get":
                passkeyAuthenticator.get(
                    options: body, origin: origin, completion: completion)
            default:
                rejectPasskey(id: id, name: "NotSupportedError",
                              message: "Permintaan passkey tidak dikenal.")
            }
        }

        private func rejectPasskey(id: Int, name: String, message: String) {
            guard let data = try? JSONSerialization.data(
                withJSONObject: [name, message]),
                let json = String(data: data, encoding: .utf8) else { return }
            let literals = String(json.dropFirst().dropLast())
            evaluateScannerJS(
                "window.__semogaPasskeyReject && window.__semogaPasskeyReject(\(id), \(literals));")
        }

        private func handleHeaderMessage(_ body: [String: Any]) {
            var state = NativeHeaderState()
            if let layoutRaw = body["layout"] as? String,
               let layout = NativeHeaderState.Layout(rawValue: layoutRaw) {
                state.layout = layout
            }
            if let title = body["title"] as? String, !title.isEmpty {
                state.title = title
            }
            if let avatar = body["avatarURL"] as? String, !avatar.isEmpty {
                state.avatarURL = URL(string: avatar)
            }
            if let name = body["userName"] as? String, !name.isEmpty {
                state.userName = name
            }
            state.bellHasIndicator = (body["bellDot"] as? NSNumber)?.boolValue ?? false
            state.pageTitle = (body["pageTitle"] as? String) ?? ""
            state.pageSubtitle = (body["pageSubtitle"] as? String) ?? ""
            state.leadingAction = (body["leadingAction"] as? String) ?? ""
            state.leadingActionId =
                (body["leadingActionId"] as? String) ?? ""
            // Aksi kanan header mobile (v1.1.50), parse manual
            // NSArray/NSDictionary seperti navbar bawah.
            if let rawActions = body["trailingActions"] as? NSArray {
                state.trailingActions = rawActions.compactMap { element in
                    guard let raw = element as? NSDictionary,
                          let id = raw["id"] as? String,
                          let icon = raw["icon"] as? String,
                          !id.isEmpty, !icon.isEmpty else { return nil }
                    return NativeHeaderAction(
                        id: id, icon: icon,
                        label: (raw["label"] as? String) ?? icon,
                        badge: (raw["badge"] as? NSNumber)?.boolValue
                            ?? false)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.onHeaderState(state)
            }
        }

        private func handleBottomBarMessage(_ body: [String: Any]) {
            var state = NativeBottomBarState()
            state.hasNav = (body["hasNav"] as? NSNumber)?.boolValue ?? false
            let authPage = (body["authPage"] as? NSNumber)?.boolValue
                ?? false
            // Daftar menu persis yang dirender webapp untuk role
            // yang sedang login (v1.1.31). Parse manual lewat
            // NSArray/NSDictionary: cast bersarang
            // [[String: Any]] atas body WKScriptMessage tidak
            // diandalkan — bila cast itu gagal, items kosong dan
            // kapsul tidak tampil padahal navbar web sudah
            // disembunyikan JS (dugaan v1.1.32).
            var parsed: [NativeBottomBarItem] = []
            if let rawItems = body["items"] as? NSArray {
                for (offset, element) in rawItems.enumerated() {
                    guard let raw = element as? NSDictionary,
                          let label = raw["label"] as? String,
                          !label.isEmpty else { continue }
                    let icon = (raw["icon"] as? String) ?? ""
                    parsed.append(NativeBottomBarItem(
                        index: (raw["index"] as? NSNumber)?.intValue
                            ?? offset,
                        label: label,
                        href: (raw["href"] as? String) ?? "",
                        icon: icon.isEmpty ? "square.grid.2x2" : icon,
                        activeIcon: (raw["activeIcon"] as? String) ?? "",
                        active: (raw["active"] as? NSNumber)?
                            .boolValue ?? false,
                        badge: (raw["badge"] as? String) ?? "",
                        dataNav: (raw["dataNav"] as? String) ?? ""))
                }
            }
            // v1.1.35: tidak ada fallback menu terakhir. Kapsul
            // hanya bila JS melaporkan nav.mobile-bottom-nav yang
            // memang ditampilkan halaman ini.
            if authPage || parsed.isEmpty {
                state.hasNav = false
                state.items = []
            } else {
                state.items = parsed
                state.hasNav = true
            }
            state.keyboardOpen =
                (body["keyboardOpen"] as? NSNumber)?.boolValue ?? false
            state.scannerOpen =
                (body["scannerOpen"] as? NSNumber)?.boolValue ?? false
            DispatchQueue.main.async { [weak self] in
                self?.onBottomBarState(state)
            }
        }

        private func handleThemeMessage(_ body: [String: Any]) {
            guard let dark = (body["dark"] as? NSNumber)?.boolValue else { return }
            // Backdrop modal terbuka (v1.1.37): warna rgba apa adanya
            // dari bridge tema; ContentView mencampurnya di atas
            // warna strip palette. Modal tutup: nil, strip kembali
            // ke warna header/tema halaman.
            var backdrop: UIColor?
            if let raw = body["backdrop"] as? [String: Any],
               let r = (raw["r"] as? NSNumber)?.doubleValue,
               let g = (raw["g"] as? NSNumber)?.doubleValue,
               let b = (raw["b"] as? NSNumber)?.doubleValue,
               let a = (raw["a"] as? NSNumber)?.doubleValue,
               a > 0 {
                backdrop = UIColor(
                    red: CGFloat(min(max(r, 0), 255)) / 255,
                    green: CGFloat(min(max(g, 0), 255)) / 255,
                    blue: CGFloat(min(max(b, 0), 255)) / 255,
                    alpha: CGFloat(min(max(a, 0), 1)))
            }
            // Warna header halaman terukur (v1.1.41): strip atas
            // sama persis warna header halaman, bukan palette
            // tebakan layout.
            var header: UIColor?
            if let raw = body["header"] as? [String: Any],
               let r = (raw["r"] as? NSNumber)?.doubleValue,
               let g = (raw["g"] as? NSNumber)?.doubleValue,
               let b = (raw["b"] as? NSNumber)?.doubleValue {
                header = UIColor(
                    red: CGFloat(min(max(r, 0), 255)) / 255,
                    green: CGFloat(min(max(g, 0), 255)) / 255,
                    blue: CGFloat(min(max(b, 0), 255)) / 255,
                    alpha: 1)
            }
            let preference = body["preference"] as? String
            let validPreference = ["light", "dark", "auto"]
                .contains(preference ?? "") ? preference : nil
            lastThemeDark = dark
            lastThemePreference = validPreference
            if let header = header { lastHeaderColor = header }
            DispatchQueue.main.async { [weak self] in
                self?.onThemeColor(dark, backdrop, header,
                                   validPreference)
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
                         message: "File tersimpan di folder WMS pada aplikasi Files.",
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
            // Pemuatan malas bridge berat (v1.1.57, scanner
            // v1.1.58): stub meminta skrip penuhnya disuntik
            // sekali, lalu panggilan aslinya diteruskan stub
            // ke sana. Harus diperiksa SEBELUM handler scanner
            // di bawah, kalau tidak permintaan muat scanner
            // terbaca sebagai perintah membuka scanner.
            if (message.body as? [String: Any])?["action"]
                as? String == "__load" {
                let script: String?
                switch message.name {
                case "bluetooth": script = WebView.bluetoothBridgeScript
                case "passkey": script = WebView.passkeyBridgeScript
                case "nativeMap": script = WebView.nativeMapBridgeScript
                case "scanner": script = WebView.scannerBridgeScript
                default: script = nil
                }
                if let script = script {
                    webView?.evaluateJavaScript(script) {
                        [weak self] _, _ in
                        self?.webView?.evaluateJavaScript(
                            "window.__semogaLazyReady_\(message.name) && " +
                            "window.__semogaLazyReady_\(message.name)();",
                            completionHandler: nil)
                    }
                }
                return
            }
            if message.name == "scanner" {
                let action = (message.body as? [String: Any])?["action"] as? String
                if action == "haptic" {
                    playScanTapHaptic()
                } else {
                    handleScannerMessage()
                }
                return
            }
            if message.name == "nativeMap" {
                // Overlay peta halaman latar tidak boleh
                // menutupi halaman aktif; peta disinkron ulang
                // bridge-nya begitu halaman ini ditampilkan.
                guard isActivePage else {
                    nativeMapManager.clearAll()
                    return
                }
                nativeMapManager.webView = webView
                nativeMapManager.handle(
                    body: message.body as? [String: Any] ?? [:])
                return
            }
            if message.name == "passkey" {
                handlePasskeyMessage(message)
                return
            }
            if message.name == "bluetooth" {
                // Pemilih printer hanya dari halaman aktif;
                // aksi lain (sambung/cetak printer tersimpan)
                // tetap diteruskan ke bridge halaman ini.
                let btBody = message.body as? [String: Any] ?? [:]
                if !isActivePage,
                   (btBody["action"] as? String) == "requestDevice",
                   let btId = (btBody["id"] as? NSNumber)?.intValue {
                    evaluateScannerJS(
                        "window.__semogaBtReject && " +
                        "window.__semogaBtReject(\(btId), " +
                        "{name:'NotAllowedError'," +
                        "message:'Halaman tidak aktif.'});")
                    return
                }
                bluetoothBridge.handle(
                    body: message.body as? [String: Any] ?? [:])
                return
            }
            if message.name == "photoCamera" {
                handlePhotoCameraMessage(message.body as? [String: Any] ?? [:])
                return
            }
            if message.name == "header" {
                if let body = message.body as? [String: Any] {
                    handleHeaderMessage(body)
                }
                return
            }
            if message.name == "bottomBar" {
                if let body = message.body as? [String: Any] {
                    handleBottomBarMessage(body)
                }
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

            if !isActivePage && hasLoadedPage {
                rejectGeolocation(id: id, code: 2,
                                  message: "Halaman tidak aktif.")
                return
            }
            switch action {
            case "getCurrentPosition":
                handleGetCurrentPosition(id: id, options: options)
            case "watchPosition":
                handleWatchPosition(id: id, options: options)
            case "clearWatch":
                watchIds.remove(id)
                cancelTimeout(id: id)
                cancelSettle(id: id)
                stopLocationUpdatesIfIdle()
            default:
                break
            }
        }

        /// Ambang akurasi (meter) untuk langsung menerima sebuah fix.
        /// enableHighAccuracy menuntut fix GPS yang rapat; tanpa itu pun
        /// tetap jauh lebih ketat dari perkiraan kasar lama.
        private func acceptableAccuracy(highAccuracy: Bool) -> CLLocationDistance {
            highAccuracy ? 20 : 35
        }

        private func isUsable(_ location: CLLocation) -> Bool {
            location.horizontalAccuracy >= 0
                && CLLocationCoordinate2DIsValid(location.coordinate)
        }

        /// Cache hanya boleh menjawab seketika bila umurnya di dalam
        /// maximumAge webapp (tanpa maximumAge: maks 5 detik) DAN
        /// akurasinya memenuhi ambang. Cache basi/kasar tidak pernah
        /// dikembalikan sebagai hasil akhir.
        private func freshAccurateCache(options: [String: Any],
                                        highAccuracy: Bool) -> CLLocation? {
            guard let cached = cachedLocation, isUsable(cached) else { return nil }
            let age = Date().timeIntervalSince(cached.timestamp)
            let maximumAge = (options["maximumAge"] as? NSNumber)
                .map { $0.doubleValue / 1000.0 } ?? 5
            guard age <= maximumAge,
                  cached.horizontalAccuracy <= acceptableAccuracy(highAccuracy: highAccuracy)
            else { return nil }
            return cached
        }

        private func handleGetCurrentPosition(id: Int, options: [String: Any]) {
            let highAccuracy =
                (options["enableHighAccuracy"] as? NSNumber)?.boolValue == true
            if let cached = freshAccurateCache(options: options,
                                               highAccuracy: highAccuracy) {
                resolveGeolocation(id: id, location: cached)
                return
            }
            let timeoutSeconds = (options["timeout"] as? NSNumber)
                .map { max($0.doubleValue / 1000.0, 0) } ?? 20
            pendingOneShots[id] = GeoRequest(highAccuracy: highAccuracy,
                                             timeoutSeconds: timeoutSeconds,
                                             best: nil)
            scheduleTimeout(id: id, options: options)
            ensureLocationAuthorizationAndStart()
        }

        private func handleWatchPosition(id: Int, options: [String: Any]) {
            watchIds.insert(id)
            scheduleTimeout(id: id, options: options)
            // Hanya kirim cache yang segar+akurat; posisi kasar pertama
            // tidak dikirim, pembaruan segar menyusul dari GPS.
            let highAccuracy =
                (options["enableHighAccuracy"] as? NSNumber)?.boolValue == true
            if let cached = freshAccurateCache(options: options,
                                               highAccuracy: highAccuracy) {
                resolveGeolocation(id: id, location: cached)
            }
            ensureLocationAuthorizationAndStart()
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
                                     message: "Izin lokasi ditolak. Aktifkan di Pengaturan iPhone > WMS > Lokasi.")
            case .authorizedWhenInUse, .authorizedAlways:
                requestTemporaryFullAccuracyIfNeeded()
                startLocationUpdates()
            @unknown default:
                startLocationUpdates()
            }
        }

        /// Bila pengguna mematikan Precise Location untuk aplikasi
        /// ini, iOS hanya memberi fix kasar (bisa meleset
        /// berkilometer — watermark kemarin menunjukkan Kebonsari
        /// Wetan padahal pengguna di Kedopok). Minta presisi penuh
        /// sementara dengan purpose key dari Info.plist supaya iOS
        /// menawarkan/mengizinkan fix GPS rapat untuk permintaan
        /// ini. Tanpa kunci itu di Info.plist panggilan ini tidak
        /// berpengaruh, jadi keduanya harus selalu berpasangan.
        private func requestTemporaryFullAccuracyIfNeeded() {
            guard locationManager.accuracyAuthorization == .reducedAccuracy
            else { return }
            locationManager.requestTemporaryFullAccuracyAuthorization(
                withPurposeKey: "WatermarkLokasiPresisi")
        }

        private func startLocationUpdates() {
            locationManager.desiredAccuracy = kCLLocationAccuracyBest
            locationManager.distanceFilter = kCLDistanceFilterNone
            locationManager.startUpdatingLocation()
        }

        private func stopLocationUpdatesIfIdle() {
            if watchIds.isEmpty && pendingOneShots.isEmpty {
                locationManager.stopUpdatingLocation()
            }
        }

        private func resetGeolocationState() {
            pendingOneShots.removeAll()
            watchIds.removeAll()
            timeoutTimers.values.forEach { $0.invalidate() }
            timeoutTimers.removeAll()
            settleTimers.values.forEach { $0.invalidate() }
            settleTimers.removeAll()
            locationManager.stopUpdatingLocation()
            // cachedLocation sengaja dipertahankan antar halaman, tetapi
            // hanya dipakai lagi bila masih segar dan akurat.
        }

        private func cancelSettle(id: Int) {
            settleTimers[id]?.invalidate()
            settleTimers[id] = nil
        }

        /// Selesaikan permintaan sekali-jalan dengan fix terbaiknya.
        private func finishOneShot(id: Int) {
            guard let request = pendingOneShots.removeValue(forKey: id) else { return }
            cancelTimeout(id: id)
            cancelSettle(id: id)
            if let best = request.best {
                resolveGeolocation(id: id, location: best)
            } else {
                rejectGeolocation(id: id, code: 3,
                                  message: "Waktu permintaan lokasi habis.")
            }
            stopLocationUpdatesIfIdle()
        }

        // MARK: Timeout permintaan lokasi

        private func scheduleTimeout(id: Int, options: [String: Any]) {
            cancelTimeout(id: id)
            // Hormati options.timeout (ms) dari webapp; tanpa itu pakai
            // 20 detik supaya callback tidak menggantung selamanya.
            let timeoutMs = (options["timeout"] as? NSNumber)?.doubleValue
            let seconds = timeoutMs.map { $0 / 1000.0 } ?? 20
            guard seconds > 0 else {
                // timeout 0 menurut spesifikasi: hanya boleh menjawab dari
                // cache, dan cache di sini sudah diperiksa segar+akurat di
                // handleGetCurrentPosition, jadi ini timeout standar.
                if pendingOneShots[id] != nil {
                    finishOneShot(id: id)
                }
                return
            }
            timeoutTimers[id] = Timer.scheduledTimer(withTimeInterval: seconds,
                                                     repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.timeoutTimers[id] = nil
                if self.pendingOneShots[id] != nil {
                    // Fix akurat tidak datang dalam timeout: jawab fix
                    // terbaik yang ada, error hanya bila tidak ada sama sekali.
                    self.finishOneShot(id: id)
                } else if self.watchIds.contains(id), self.cachedLocation == nil {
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
            guard !pendingOneShots.isEmpty || !watchIds.isEmpty else { return }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                requestTemporaryFullAccuracyIfNeeded()
                startLocationUpdates()
            case .denied, .restricted:
                rejectAllGeolocation(code: 1,
                                     message: "Izin lokasi ditolak. Aktifkan di Pengaturan iPhone > WMS > Lokasi.")
            case .notDetermined:
                break
            @unknown default:
                break
            }
        }

        func locationManager(_ manager: CLLocationManager,
                             didUpdateLocations locations: [CLLocation]) {
            // Buang fix tidak valid/basi (timestamp lama dari cache sistem).
            let fresh = locations.filter {
                isUsable($0) && Date().timeIntervalSince($0.timestamp) < 30
            }
            guard let location = fresh.min(by: {
                $0.horizontalAccuracy < $1.horizontalAccuracy
            }) else { return }
            if let cached = cachedLocation,
               cached.timestamp > location.timestamp,
               cached.horizontalAccuracy <= location.horizontalAccuracy {
                // Cache lama lebih baru dan lebih akurat: pertahankan.
            } else {
                cachedLocation = location
            }

            // Permintaan sekali-jalan: simpan fix terbaik; jawab seketika
            // bila sudah cukup akurat, selain itu tunggu perbaikan
            // singkat (maks 5 detik sejak fix pertama) sebelum menjawab
            // dengan yang terbaik.
            for id in Array(pendingOneShots.keys) {
                guard var request = pendingOneShots[id] else { continue }
                if request.best == nil
                    || location.horizontalAccuracy < request.best!.horizontalAccuracy {
                    request.best = location
                    pendingOneShots[id] = request
                }
                if location.horizontalAccuracy
                    <= acceptableAccuracy(highAccuracy: request.highAccuracy) {
                    finishOneShot(id: id)
                } else if settleTimers[id] == nil {
                    // Sabar menunggu fix GPS rapat: sampai 10 detik
                    // sejak fix pertama (fix jaringan kasar > 100 m
                    // tidak pernah dijawab lebih dulu selama masih
                    // ada waktu), tetapi tidak melewati timeout
                    // webapp. Sesudah itu jawab fix terbaik.
                    let remaining = request.timeoutSeconds
                        - Date().timeIntervalSince(request.startedAt)
                    let settle = min(10, max(remaining, 0))
                    if settle <= 0 {
                        finishOneShot(id: id)
                    } else {
                        settleTimers[id] = Timer.scheduledTimer(
                            withTimeInterval: settle,
                            repeats: false) { [weak self] _ in
                            self?.settleTimers[id] = nil
                            self?.finishOneShot(id: id)
                        }
                    }
                }
            }
            // Watch menerima setiap fix segar yang valid.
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
                                     message: "Izin lokasi ditolak. Aktifkan di Pengaturan iPhone > WMS > Lokasi.")
                return
            }
            // Error sementara (mis. lokasi belum diketahui): jangan
            // langsung menyerah — fix segar biasanya menyusul. Permintaan
            // tetap menunggu sampai settle/timeout menjawab fix terbaik
            // atau error standar. Watch tetap berjalan.
        }

        // MARK: Mengirim hasil ke JS

        private func rejectAllGeolocation(code: Int, message: String) {
            let ids = Array(pendingOneShots.keys) + Array(watchIds)
            pendingOneShots.removeAll()
            watchIds.removeAll()
            for id in ids {
                cancelTimeout(id: id)
                cancelSettle(id: id)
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

// MARK: - Pool keep-alive ala Shisen (v1.1.59)
//
// Shisen ngebut karena tab SwiftUI-nya dipertahankan hidup:
// pindah tab menukar view yang sudah jadi, data menyusul
// async. Cara yang sama diterapkan ke wrapper ini atas
// permintaan pengguna (arah keep-alive pernah ditolak
// 2026-12-22 karena kedip; kali ini dibuat tanpa kedip):
//
// - Satu WKWebView per menu navbar role yang sedang login,
//   dipertahankan hidup di hierarki (opacity 0, tidak
//   menerima sentuhan) dengan frame yang sama persis, jadi
//   menukar halaman aktif tidak memicu layout/repaint dan
//   tidak ada putih/kedip. Scroll, form, popup, dan riwayat
//   back tiap menu tetap utuh seperti tab Shisen.
// - Menu lain di-prewarm satu per satu saat idle sesudah
//   halaman pertama selesai, jadi ketukan pertama pun
//   seketika. Menu scanner tidak di-prewarm (auto-start
//   kamera) dan menu ber-data-nav (popup Dropship) tetap
//   memakai klik web aslinya.
// - Sesudah halaman ditampilkan, data di-refresh di latar
//   belakang bila sudah basi (>15 detik): reload ditutupi
//   snapshot halaman yang sama (mekanisme v1.1.49), jadi
//   yang terlihat tetap konten lama lalu berganti fresh
//   tanpa putih. Refresh dilewati bila ada modal/form
//   terisi/keyboard, dan di halaman POS/scan yang datanya
//   sudah live (heartbeat/scanner).
// - Hanya halaman aktif yang boleh memunculkan scanner,
//   kamera, picker printer, Face ID, dialog, dan overlay
//   peta; halaman latar yang auto-start kamera dijawab
//   batal dan watch GPS-nya dihentikan saat disembunyikan.
// - Header/navbar/tema tiap halaman di-cache dan dipulihkan
//   seketika saat halaman itu ditampilkan lagi, jadi chrome
//   native diam dan tidak berkedip menunggu deteksi DOM.
// - Batas 6 rangka menu (LRU dibuang), peringatan memori
//   membuang semua halaman latar, login/logout membuat
//   halaman latar basi, ganti server mereset pool.

/// Satu halaman menu yang dipertahankan hidup.
final class PooledWebPage: Identifiable {
    let id = UUID()
    /// Kunci menu (path ternormalisasi) atau "main" untuk
    /// halaman awal sebelum menu navbar dikenal.
    var menuKey: String
    /// URL akar menu ini.
    var rootURL: URL
    /// Path akhir sesudah redirect muat pertama (akar
    /// sebenarnya, mis. dashboard kasir).
    var finalRootPath: String?
    let coordinator: WebView.Coordinator
    let webView: WKWebView
    var lastActivatedAt = Date()
    /// Halaman baru dibuat dari ketukan menu dan menunggu
    /// selesai dimuat sebelum ditukar tampil (halaman lama
    /// tetap terlihat, tidak ada putih).
    var pendingShow = false
    // Cache chrome halaman ini.
    var cachedHeader: NativeHeaderState?
    var cachedBottomBar: NativeBottomBarState?
    var cachedThemeDark = false
    var cachedBackdrop: UIColor?
    var cachedHeaderColor: UIColor?
    var cachedThemePreference: String?
    var hasCachedTheme = false

    init(menuKey: String, rootURL: URL,
         coordinator: WebView.Coordinator, webView: WKWebView) {
        self.menuKey = menuKey
        self.rootURL = rootURL
        self.coordinator = coordinator
        self.webView = webView
    }

    var currentPath: String {
        WebPagePool.normalizedPath(webView.url?.path ?? "")
    }

    var isAtRoot: Bool {
        let root = finalRootPath
            ?? WebPagePool.normalizedPath(rootURL.path)
        return currentPath == root
    }
}

final class WebPagePool: ObservableObject {
    @Published private(set) var pages: [PooledWebPage] = []
    @Published private(set) var activeID: UUID?

    // Callback chrome ke ContentView (diisi sekali).
    var onLoadFailure: (Error) -> Void = { _ in }
    var onLoadSuccess: () -> Void = {}
    var onThemeColor: (Bool, UIColor?, UIColor?, String?) -> Void =
        { _, _, _, _ in }
    var onHeaderState: (NativeHeaderState) -> Void = { _ in }
    var onBottomBarState: (NativeBottomBarState) -> Void = { _ in }
    /// Webview aktif berganti: pegangan header native ikut.
    var onActiveWebViewChanged: (WKWebView?) -> Void = { _ in }

    private var serverURL: URL?
    private var themeColor: UIColor = .white
    private var interfaceIsDark = false
    private var menuItems: [NativeBottomBarItem] = []
    private var prewarmQueue: [NativeBottomBarItem] = []
    private var prewarmWork: DispatchWorkItem?
    private var prewarmingID: UUID?
    private var pendingTimeout: DispatchWorkItem?
    /// Rangka menu di-cache (v1.1.61, arahan pengguna):
    /// shell tiap menu navbar dipertahankan hidup (maks 6,
    /// halaman latar isHidden sungguhan v1.1.60 sehingga
    /// tidak render/timer), pindah menu tinggal tukar
    /// rangka yang sudah jadi; yang diambil fresh hanya
    /// datanya di latar belakang.
    private let maxPages = 6
    private let staleAfter: TimeInterval = 120

    init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { [weak self] _ in
            // Tekanan memori: buang semua halaman latar,
            // halaman aktif tidak disentuh.
            self?.evictHiddenPages(keepMostRecent: false)
        }
    }

    var activePage: PooledWebPage? {
        pages.first { $0.id == activeID }
    }

    static func normalizedPath(_ path: String) -> String {
        var p = path.lowercased()
        if p.hasPrefix("/index.php") {
            p = String(p.dropFirst("/index.php".count))
        }
        if p.count > 1 && p.hasSuffix("/") {
            p = String(p.dropLast())
        }
        if p.isEmpty || p == "/" || p == "/home" {
            return "/dashboard"
        }
        return p
    }

    // MARK: Mulai / reset

    func start(url: URL, themeColor: UIColor,
               interfaceIsDark: Bool) {
        self.themeColor = themeColor
        self.interfaceIsDark = interfaceIsDark
        if serverURL == url && !pages.isEmpty { return }
        reset(url: url)
    }

    func reset(url: URL) {
        prewarmWork?.cancel()
        prewarmWork = nil
        pendingTimeout?.cancel()
        pendingTimeout = nil
        prewarmQueue = []
        prewarmingID = nil
        menuItems = []
        for page in pages {
            page.webView.stopLoading()
            page.coordinator.suspendBackgroundWork()
        }
        pages = []
        activeID = nil
        serverURL = url
        let page = makePage(menuKey: "main", rootURL: url,
                            active: true)
        pages = [page]
        activeID = page.id
        onActiveWebViewChanged(page.webView)
        page.webView.load(URLRequest(url: url))
    }

    func updateAppearance(themeColor: UIColor,
                          interfaceIsDark: Bool) {
        self.themeColor = themeColor
        self.interfaceIsDark = interfaceIsDark
    }

    private func makePage(menuKey: String, rootURL: URL,
                          active: Bool) -> PooledWebPage {
        // Coordinator dibuat dulu dengan callback yang
        // menangkap kunci halaman lewat kotak referensi,
        // karena halaman dan coordinator saling menunjuk.
        final class Box { weak var page: PooledWebPage? }
        let box = Box()
        let coordinator = WebView.Coordinator(
            onLoadFailure: { [weak self] error in
                guard let self = self, let page = box.page else {
                    return
                }
                self.handleLoadFailure(page: page, error: error)
            },
            onLoadSuccess: { [weak self] in
                guard let self = self, let page = box.page,
                      page.id == self.activeID else { return }
                self.onLoadSuccess()
            },
            onThemeColor: { [weak self] dark, backdrop, header,
                             preference in
                guard let self = self, let page = box.page else {
                    return
                }
                page.cachedThemeDark = dark
                page.cachedBackdrop = backdrop
                if let header = header {
                    page.cachedHeaderColor = header
                }
                page.cachedThemePreference = preference
                page.hasCachedTheme = true
                if page.id == self.activeID {
                    self.onThemeColor(dark, backdrop, header,
                                      preference)
                }
            },
            onHeaderState: { [weak self] state in
                guard let self = self, let page = box.page else {
                    return
                }
                page.cachedHeader = state
                if state.layout == .login {
                    // Login/logout: halaman latar lain basi,
                    // wajib refresh saat ditampilkan lagi.
                    for other in self.pages where other.id != page.id {
                        other.coordinator.markStale()
                    }
                }
                if page.id == self.activeID {
                    self.onHeaderState(state)
                }
            },
            onBottomBarState: { [weak self] state in
                guard let self = self, let page = box.page else {
                    return
                }
                page.cachedBottomBar = state
                if state.hasNav && !state.items.isEmpty {
                    self.learnMenuItems(state.items, from: page)
                }
                if page.id == self.activeID {
                    self.onBottomBarState(state)
                }
            })
        coordinator.isActivePage = active
        let webView = WebView.makeConfiguredWebView(
            coordinator: coordinator,
            themeColor: themeColor,
            interfaceIsDark: interfaceIsDark)
        let page = PooledWebPage(menuKey: menuKey,
                                 rootURL: rootURL,
                                 coordinator: coordinator,
                                 webView: webView)
        box.page = page
        coordinator.onPageFinished = { [weak self, weak page]
            success in
            guard let self = self, let page = page else { return }
            self.handlePageFinished(page: page, success: success)
        }
        return page
    }

    // MARK: Belajar menu + prewarm

    private func learnMenuItems(_ items: [NativeBottomBarItem],
                                from page: PooledWebPage) {
        menuItems = items
        // Halaman awal/aktif yang ternyata akar salah satu
        // menu mengambil kunci menu itu.
        if page.menuKey == "main" || page.id == activeID {
            if let match = items.first(where: {
                Self.normalizedPath(URL(string: $0.href)?.path ?? "")
                    == page.currentPath
            }) {
                page.menuKey = Self.normalizedPath(
                    URL(string: match.href)?.path ?? "")
                page.rootURL = URL(string: match.href) ?? page.rootURL
                page.finalRootPath = page.currentPath
            }
        }
        schedulePrewarm()
    }

    private func schedulePrewarm() {
        // Cache rangka (v1.1.61): rangka menu lain dimuat
        // SATU PER SATU saat idle dan dipertahankan hidup
        // tersembunyi (isHidden), supaya ketukan menu
        // berikutnya menukar rangka yang sudah jadi
        // seketika — tidak muat rangka lagi tiap pindah.
        // Beda dari v1.1.59 yang berat: halaman latar
        // sekarang isHidden sungguhan (render/rAF berhenti,
        // timer di-throttle), prewarm berhenti total saat
        // pengguna mengetuk menu (lihat activate), dan
        // hanya jalan saat halaman aktif sudah selesai
        // dimuat serta tidak menampilkan scanner/kamera.
        guard prewarmWork == nil, prewarmingID == nil,
              !pages.contains(where: { $0.pendingShow }),
              let active = activePage,
              active.coordinator.hasLoadedPage,
              !active.webView.isLoading,
              !active.coordinator.isPresentingNative else {
            return
        }
        let wanted = menuItems.filter { item in
            guard item.dataNav.isEmpty,
                  let url = URL(string: item.href),
                  url.scheme == "http" || url.scheme == "https",
                  url.host == (activePage?.webView.url?.host
                               ?? serverURL?.host) else {
                return false
            }
            let key = Self.normalizedPath(url.path)
            // Menu scanner tidak di-prewarm: halamannya
            // auto-start kamera, ketukan pertamanya memakai
            // jalur pending (halaman lama tetap tampil).
            if key.contains("scanout") || key.contains("mobile_scan") {
                return false
            }
            return !pages.contains { $0.menuKey == key }
        }
        guard !wanted.isEmpty else { return }
        prewarmQueue = wanted
        let work = DispatchWorkItem { [weak self] in
            self?.prewarmNext()
        }
        prewarmWork = work
        // Idle singkat (v1.1.62): segera siapkan rangka menu
        // lain saat halaman aktif selesai muat, dan tetap
        // langsung dibatalkan bila pengguna mengetuk menu.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5,
                                      execute: work)
    }

    private func prewarmNext() {
        prewarmWork = nil
        guard prewarmingID == nil,
              !pages.contains(where: { $0.pendingShow }),
              let active = activePage,
              !active.webView.isLoading,
              !active.coordinator.isPresentingNative,
              pages.count < maxPages,
              !prewarmQueue.isEmpty else {
            if !prewarmQueue.isEmpty { schedulePrewarmRetry() }
            return
        }
        let item = prewarmQueue.removeFirst()
        guard let url = URL(string: item.href) else {
            prewarmNext()
            return
        }
        let key = Self.normalizedPath(url.path)
        guard !pages.contains(where: { $0.menuKey == key }) else {
            prewarmNext()
            return
        }
        let page = makePage(menuKey: key, rootURL: url,
                            active: false)
        pages.append(page)
        prewarmingID = page.id
        page.webView.load(URLRequest(url: url))
    }

    private func schedulePrewarmRetry() {
        guard prewarmWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.prewarmNext()
        }
        prewarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4,
                                      execute: work)
    }

    private func handlePageFinished(page: PooledWebPage,
                                    success: Bool) {
        if page.finalRootPath == nil && success {
            page.finalRootPath = page.currentPath
        }
        if prewarmingID == page.id {
            prewarmingID = nil
            page.coordinator.suspendBackgroundWork()
            if !success {
                // Prewarm gagal: buang, ketukan menu nanti
                // mencoba lagi lewat jalur pending.
                pages.removeAll { $0.id == page.id }
            }
            if !prewarmQueue.isEmpty {
                schedulePrewarmRetry()
            }
            return
        }
        if page.pendingShow {
            page.pendingShow = false
            pendingTimeout?.cancel()
            pendingTimeout = nil
            switchTo(page, refreshIfStale: false)
            if !success {
                // Halaman tujuan gagal: tampilkan supaya layar
                // error + Coba Lagi bekerja seperti biasa.
                // (Pesan error diteruskan handleLoadFailure.)
            }
            return
        }
        if page.id == activeID {
            schedulePrewarm()
        }
    }

    private func handleLoadFailure(page: PooledWebPage,
                                   error: Error) {
        if page.id == activeID || page.pendingShow {
            onLoadFailure(error)
        }
    }

    // MARK: Ketukan menu navbar

    /// Tangani ketukan menu lewat pool. Mengembalikan false
    /// bila ketukan harus diteruskan ke klik web aslinya
    /// (menu popup ber-data-nav, href tidak valid, atau
    /// menu yang sedang aktif di akarnya — perilaku web
    /// seperti reload/scroll dipertahankan).
    func activate(item: NativeBottomBarItem) -> Bool {
        guard item.dataNav.isEmpty,
              let url = URL(string: item.href),
              url.scheme == "http" || url.scheme == "https",
              url.host == (activePage?.webView.url?.host
                           ?? serverURL?.host) else {
            return false
        }
        let key = Self.normalizedPath(url.path)
        // Ketukan pengguna menang atas cache rangka latar:
        // prewarm menu lain yang sedang jalan dibatalkan
        // supaya tidak berebut koneksi/CPU dengan konten
        // menu yang diketuk (v1.1.61). Rangka menu tujuan
        // sendiri dipertahankan dan langsung ditukar.
        prewarmWork?.cancel()
        prewarmWork = nil
        prewarmQueue = []
        if let warmingID = prewarmingID,
           let warming = pages.first(where: { $0.id == warmingID }),
           warming.menuKey != key {
            prewarmingID = nil
            remove(warming)
        }
        for page in pages where page.pendingShow {
            page.pendingShow = false
            page.coordinator.isActivePage = false
        }
        pendingTimeout?.cancel()
        pendingTimeout = nil

        if let existing = pages.first(where: { $0.menuKey == key }) {
            if existing.id == activeID {
                if existing.isAtRoot {
                    // Perilaku native iOS (v1.1.63): mengetuk tab aktif
                    // saat halaman sudah digulir ke bawah akan menggulir
                    // mulus kembali ke atas tanpa muat ulang web.
                    let scroll = existing.webView.scrollView
                    if scroll.contentOffset.y > 10 {
                        scroll.setContentOffset(.zero, animated: true)
                        return true
                    }
                    return false
                }
                // Menu yang sama tapi halaman sudah bergeser
                // ke detail: kembali ke akar menu.
                existing.coordinator.loadMenuRoot(existing.rootURL)
                return true
            }
            // Rangka tujuan mungkin masih di-cache di latar
            // (prewarm belum selesai): tukar SEKETIKA juga,
            // konten melukis progresif di tempatnya, tidak
            // menunggu didFinish (v1.1.61).
            if prewarmingID == existing.id {
                prewarmingID = nil
            }
            switchTo(existing, refreshIfStale: true)
            if !existing.isAtRoot && !existing.webView.isLoading {
                existing.coordinator.loadMenuRoot(existing.rootURL)
            }
            return true
        }

        // Halaman aktif ternyata sudah di akar menu ini
        // (navigasi lewat tautan): ambil kuncinya, tanpa tukar.
        if let active = activePage, active.currentPath == key {
            active.menuKey = key
            active.rootURL = url
            active.finalRootPath = key
            return false
        }

        // Menu belum punya rangka ter-cache: buat halamannya
        // dan tukar SEKETIKA mengikuti ketukan (v1.1.61),
        // sama cepatnya dengan pill navbar. Jalur pending
        // lama menunggu didFinish (semua aset+data selesai)
        // sebelum konten diganti — itulah delay parah yang
        // dilaporkan: pill sudah pindah, konten tertinggal
        // di menu lama. Sekarang rangka tujuan melukis
        // progresif dari cache aset begitu HTML tiba, lalu
        // rangka itu dipertahankan di pool untuk ketukan
        // berikutnya.
        evictIfNeeded()
        let page = makePage(menuKey: key, rootURL: url,
                            active: true)
        pages.append(page)
        switchTo(page, refreshIfStale: false)
        page.webView.load(URLRequest(url: url))
        return true
    }

    private func switchTo(_ page: PooledWebPage,
                          refreshIfStale: Bool) {
        for other in pages where other.id != page.id {
            if other.coordinator.isActivePage {
                other.coordinator.isActivePage = false
                other.coordinator.suspendBackgroundWork()
            }
        }
        page.coordinator.isActivePage = true
        page.lastActivatedAt = Date()
        activeID = page.id
        onActiveWebViewChanged(page.webView)
        // Chrome dipulihkan dari cache halaman ini seketika:
        // header/navbar/tema tidak menunggu deteksi DOM.
        if page.hasCachedTheme {
            onThemeColor(page.cachedThemeDark,
                         page.cachedBackdrop,
                         page.cachedHeaderColor,
                         page.cachedThemePreference)
        }
        if let header = page.cachedHeader {
            onHeaderState(header)
        }
        if let bar = page.cachedBottomBar {
            var restored = bar
            restored.keyboardOpen = false
            restored.scannerOpen = false
            onBottomBarState(restored)
        } else if !menuItems.isEmpty {
            // Belum ada cache navbar: gambar menu yang dikenal
            // dengan menu ini aktif, bridge halaman menyusul.
            var items = menuItems
            for i in items.indices {
                let itemKey = Self.normalizedPath(
                    URL(string: items[i].href)?.path ?? "")
                items[i] = NativeBottomBarItem(
                    index: items[i].index, label: items[i].label,
                    href: items[i].href, icon: items[i].icon,
                    activeIcon: items[i].activeIcon,
                    active: itemKey == page.menuKey,
                    badge: items[i].badge,
                    dataNav: items[i].dataNav)
            }
            onBottomBarState(NativeBottomBarState(
                hasNav: true, items: items,
                keyboardOpen: false, scannerOpen: false))
        }
        onLoadSuccess()
        // Rangka menu tidak dibuang karena umur (v1.1.61):
        // eviksi >90 detik v1.1.60 membuat menu yang lama
        // tidak dibuka harus muat rangka lagi dari nol.
        // Yang membuang rangka hanya batas pool (LRU) dan
        // peringatan memori.
        evictIfNeeded()
        if refreshIfStale {
            scheduleBackgroundRefresh(page)
        }
        schedulePrewarm()
    }

    /// Rangka dari cache, data fresh (v1.1.61): halaman
    /// yang ditampilkan lagi sesudah basi menampilkan
    /// rangkanya seketika, lalu datanya di-refresh di
    /// latar belakang — hook data webapp bila ada, reload
    /// tanpa snapshot penahan bila tidak — kecuali ada
    /// modal/form terisi atau halaman live POS/scan.
    private func scheduleBackgroundRefresh(_ page: PooledWebPage) {
        let finished = page.coordinator.lastFinishedAt
        guard finished == nil ||
              Date().timeIntervalSince(finished!) > staleAfter,
              !page.webView.isLoading,
              !page.coordinator.isPresentingNative else {
            return
        }
        let path = page.currentPath
        if path.contains("/pos") || path.contains("scanout")
            || path.contains("mobile_scan") {
            return
        }
        // Tanpa jeda tampil (v1.1.61): rangka sudah tampil
        // seketika, data fresh menyusul di latar belakang
        // dan tidak menghalangi.
        DispatchQueue.main.async { [weak self, weak page] in
            guard let self = self, let page = page,
                  page.id == self.activeID,
                  !page.webView.isLoading,
                  !page.coordinator.isPresentingNative else {
                return
            }
            let guardScript = """
            (function () {
              var modal = document.querySelector(
                '.modal.show, .modal.in, dialog[open], ' +
                '[aria-modal="true"]');
              if (modal) { return 'modal'; }
              var ae = document.activeElement;
              if (ae && /INPUT|TEXTAREA|SELECT/.test(ae.tagName)) {
                return 'focus';
              }
              var fields = document.querySelectorAll(
                'input[type="text"], input[type="number"], ' +
                'input[type="password"], input[type="tel"], ' +
                'textarea');
              for (var i = 0; i < fields.length; i++) {
                if (fields[i].value &&
                    fields[i].value.trim() !== '' &&
                    fields[i].offsetParent !== null) {
                  return 'form';
                }
              }
              // Data saja yang fresh (v1.1.61): bila webapp
              // menyediakan hook refresh data, pakai itu —
              // rangka/CSS/layout tidak dimuat ulang sama
              // sekali. Event semoga:refresh-data juga
              // disiarkan untuk halaman yang mendengarnya.
              try {
                document.dispatchEvent(new CustomEvent(
                  'semoga:refresh-data'));
              } catch (e) {}
              var hooks = ['refreshData', 'reloadData',
                'loadData', 'fetchData', 'updateData',
                'refreshPageData'];
              for (var h = 0; h < hooks.length; h++) {
                if (typeof window[hooks[h]] === 'function') {
                  try { window[hooks[h]](); } catch (e) {}
                  return 'soft';
                }
              }
              return 'ok';
            })()
            """
            page.webView.evaluateJavaScript(guardScript) {
                [weak page] result, _ in
                guard let page = page,
                      !page.webView.isLoading else { return }
                if (result as? String) == "soft" {
                    page.coordinator.markRefreshed()
                    return
                }
                guard (result as? String) == "ok" else { return }
                // Anti-kedip & ngebut seperti PWA (v1.1.62):
                // JANGAN memaksa webView.reload() otomatis saat
                // pindah tab untuk halaman yang masih valid —
                // full reload tiap 30 dtk menyebabkan halaman dan
                // header berkedip serta membuang kecepatan pool.
                // Hanya reload penuh bila halaman memang ditandai
                // basi eksplisit (login/logout -> lastFinishedAt == nil).
                if page.coordinator.lastFinishedAt == nil {
                    page.coordinator.reloadForDataRefresh()
                } else {
                    page.coordinator.markRefreshed()
                }
            }
        }
    }

    // MARK: Eviksi

    private func evictIfNeeded() {
        while pages.count > maxPages {
            guard let victim = pages
                .filter({ $0.id != activeID && !$0.pendingShow
                          && $0.id != prewarmingID })
                .min(by: { $0.lastActivatedAt < $1.lastActivatedAt })
            else { return }
            remove(victim)
        }
    }

    private func evictHiddenPages(keepMostRecent: Bool) {
        let hidden = pages.filter { $0.id != activeID }
            .sorted { $0.lastActivatedAt > $1.lastActivatedAt }
        for (index, page) in hidden.enumerated() {
            if keepMostRecent && index == 0 { continue }
            remove(page)
        }
    }

    private func remove(_ page: PooledWebPage) {
        page.webView.stopLoading()
        page.coordinator.suspendBackgroundWork()
        pages.removeAll { $0.id == page.id }
    }
}

/// Representable satu halaman pool: webview yang sama
/// dipertahankan SwiftUI selama halaman hidup di pool.
struct PooledWebPageView: UIViewRepresentable {
    let page: PooledWebPage
    var themeColor: UIColor
    var interfaceIsDark: Bool
    var isActive: Bool

    func makeUIView(context: Context) -> WKWebView {
        page.webView.isHidden = !isActive
        return page.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // Ringan (v1.1.60): halaman latar disembunyikan
        // sungguhan (isHidden), bukan opacity 0. Opacity 0
        // tetap di-composite GPU dan document.hidden tetap
        // false, jadi heartbeat/observer/interval semua
        // halaman latar terus jalan — itu yang membuat
        // aplikasi terasa berat/makan RAM. isHidden membuat
        // WebKit menandai halaman hidden: render berhenti,
        // rAF berhenti, timer di-throttle, guard
        // document.hidden di bridge bekerja. Menukar menu
        // tinggal unhide halaman yang sudah jadi: seketika,
        // tanpa muat ulang.
        if uiView.isHidden == isActive {
            uiView.isHidden = !isActive
        }
        WebView.applyThemeColor(themeColor, to: uiView)
        WebView.applyInterfaceStyle(interfaceIsDark, to: uiView)
    }
}
