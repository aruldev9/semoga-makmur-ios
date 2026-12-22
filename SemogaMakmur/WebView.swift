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
/// Tab menu bawah webapp. Satu WKWebView dipertahankan hidup per tab
/// (keep-alive, v1.2.0): mengetuk menu bawah menukar webview yang
/// tampil secara instan tanpa memuat ulang dari jaringan, persis tab
/// aplikasi native. Mengunduh semua halaman HTML tidak bisa dilakukan
/// (data live, sesi, CSRF, per pengguna), jadi rasa instannya
/// diwujudkan dengan webview yang tetap hidup + pemanasan tab di latar
/// belakang + cache persisten bawaan WKWebView.
enum SemogaTab: String, CaseIterable {
    case home
    case absen
    case scan
    case dropship
    case resi

    /// Ambang kesegaran: kembali ke tab yang halamannya lebih tua dari
    /// ini memicu penyegaran di latar belakang (bila halaman tidak
    /// sibuk). Scanout lebih ketat karena antrean sortir berubah cepat.
    var staleAfter: TimeInterval {
        self == .scan ? 30 : 60
    }
}

/// Pengelola webview per tab menu bawah.
///
/// - Maksimal 5 webview (satu per tab menu); halaman non-tab (detail,
///   POS, profil, dashboard dari logo, dsb) berjalan di webview tab
///   aktif saat itu, seperti sebelumnya. Tidak ada webview tambahan
///   untuk halaman non-tab, jadi batas memorinya jelas.
/// - Ketukan menu bawah dicegat bridge JS "tabs" dan dikirim ke sini;
///   tab yang sudah termuat ditampilkan seketika, tab yang belum
///   pernah dibuka dimuat saat pertama diketuk.
/// - Setelah halaman pertama termuat dan menu bawah terdeteksi,
///   tab lain dipanaskan satu per satu di latar belakang (jeda antar
///   tab, berhenti sebentar bila pengguna baru berinteraksi atau
///   scanner aktif) supaya ketukan pertama pun instan. Pemanasan
///   hanya GET halaman tab, tidak memicu aksi apa pun.
/// - Kesegaran data: kembali ke tab TIDAK reload penuh. Bila halaman
///   sudah lebih tua dari ambang tab-nya dan tidak sibuk (tidak ada
///   modal terbuka, form terisi/fokus, atau sesi scanner), halaman
///   disegarkan di latar belakang di balik snapshot tampilan lama.
///   Risiko yang diterima: data bisa basi sampai ambang itu (60 detik,
///   scanout 30 detik) demi kecepatan; halaman yang sedang diisi
///   pengguna tidak pernah di-reload paksa.
/// - Keadaan header/tema/error disimpan per tab; yang diterbitkan ke
///   SwiftUI hanya milik tab aktif, jadi pemanasan tab lain tidak
///   mengotori tampilan tab yang sedang dilihat.
final class TabWebViewManager: ObservableObject {
    @Published private(set) var activeTab: SemogaTab = .home
    @Published private(set) var headerState = NativeHeaderState()
    @Published private(set) var themeColor: UIColor?
    @Published private(set) var loadError: String?

    private final class Slot {
        let tab: SemogaTab
        let coordinator: Coordinator
        let webView: WKWebView
        var rootURL: URL
        var lastLoadedAt: Date?
        var headerState = NativeHeaderState()
        var themeColor: UIColor?
        var loadError: String?
        var hasLoaded = false

        init(tab: SemogaTab, coordinator: Coordinator,
             webView: WKWebView, rootURL: URL) {
            self.tab = tab
            self.coordinator = coordinator
            self.webView = webView
            self.rootURL = rootURL
        }
    }

    private var slots: [SemogaTab: Slot] = [:]
    private var serverURL: URL?
    /// URL tab hasil deteksi bridge JS dari menu bawah webapp.
    private var discoveredURLs: [SemogaTab: URL] = [:]
    private weak var container: UIView?
    private var warmingStarted = false
    private var warmWorkItem: DispatchWorkItem?
    private var lastUserActionAt = Date.distantPast
    /// Warna tema terakhir untuk webview yang baru dibuat.
    private var fallbackThemeColor: UIColor = .white
    /// Warna tema terakhir yang pernah dilaporkan halaman mana pun.
    /// Dipertahankan saat pindah ke tab yang belum melaporkan warna
    /// (mis. baru pertama dibuka): dulu publishActiveState menimpa
    /// themeColor dengan nil sehingga strip/latar reset ke fallback
    /// putih/navy sesaat lalu berubah lagi — sumber kedip (v1.2.1).
    private var lastKnownThemeColor: UIColor?
    /// Snapshot tab sebelumnya yang menutupi tab yang baru pertama
    /// dibuka sampai halamannya siap tampil, supaya tidak ada layar
    /// kosong sewarna latar yang berkedip di antaranya.
    private var pendingTabSnapshot: UIView?
    private var pendingTabSnapshotTimeout: DispatchWorkItem?
    private var pendingTabSnapshotTab: SemogaTab?

    // MARK: Siklus hidup

    /// Mulai (atau mulai ulang bila alamat server berubah). Dipanggil
    /// dari representable setiap update; murah bila tidak ada perubahan.
    func startIfNeeded(serverURL: URL, themeColor: UIColor) {
        fallbackThemeColor = themeColor
        if self.serverURL == serverURL, slots[.home] != nil {
            return
        }
        reset(serverURL: serverURL)
    }

    /// Buang semua webview tab dan mulai dari tab Home. Dipakai saat
    /// alamat server diganti dari layar pengaturan.
    func reset(serverURL: URL) {
        removePendingTabSnapshot()
        warmWorkItem?.cancel()
        warmWorkItem = nil
        warmingStarted = false
        discoveredURLs.removeAll()
        for slot in slots.values {
            slot.webView.stopLoading()
            // Putus handler pesan supaya coordinator bisa dilepas.
            slot.webView.configuration.userContentController
                .removeAllScriptMessageHandlers()
            slot.webView.removeFromSuperview()
        }
        slots.removeAll()
        self.serverURL = serverURL
        activeTab = .home
        headerState = NativeHeaderState()
        loadError = nil
        let home = makeSlot(tab: .home, rootURL: serverURL)
        load(home, url: serverURL)
        publishActiveState()
    }

    /// Tombol Coba Lagi di layar error: muat ulang tab aktif saja.
    func retryActive() {
        guard let slot = slots[activeTab] else { return }
        slot.loadError = nil
        publishActiveState()
        slot.webView.reload()
    }

    /// Ketukan header native diteruskan ke webview tab aktif.
    func headerTap(_ action: String) {
        lastUserActionAt = Date()
        let script = "window.__semogaHeaderTap && window.__semogaHeaderTap('\(action)');"
        DispatchQueue.main.async { [weak self] in
            self?.slots[self?.activeTab ?? .home]?.webView
                .evaluateJavaScript(script, completionHandler: nil)
        }
    }

    // MARK: Pemasangan ke hierarki view

    /// Pasang semua webview tab ke container; yang tidak aktif
    /// disembunyikan tapi tetap hidup (halaman, scroll, dan keadaan
    /// JS-nya utuh). Dipanggil representable tiap update SwiftUI.
    func attach(to container: UIView, themeColor: UIColor) {
        self.container = container
        fallbackThemeColor = themeColor
        for slot in slots.values {
            if slot.webView.superview !== container {
                slot.webView.frame = container.bounds
                slot.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(slot.webView)
            }
            slot.webView.isHidden = slot.tab != activeTab
            applyThemeColor(slot.themeColor ?? themeColor, to: slot.webView)
        }
        // Naikkan webview aktif hanya bila webview tab lain menutupinya,
        // dan TIDAK PERNAH menembus overlay snapshot transisi: dulu
        // bringSubviewToFront di sini mengangkat webview aktif ke atas
        // snapshot setiap update SwiftUI (header/tema berubah), jadi
        // halaman baru yang belum ter-paint berkedip menembus snapshot
        // (v1.2.1). Sisipkan di bawah snapshot bila ada.
        if let active = slots[activeTab],
           let topWebView = container.subviews.last(where: { $0 is WKWebView }),
           topWebView !== active.webView {
            if let snapshot = active.coordinator.transitionSnapshotView,
               snapshot.superview === container {
                container.insertSubview(active.webView, belowSubview: snapshot)
            } else if let snapshot = pendingTabSnapshot,
                      snapshot.superview === container {
                container.insertSubview(active.webView, belowSubview: snapshot)
            } else {
                container.bringSubviewToFront(active.webView)
            }
        }
        if let snapshot = pendingTabSnapshot, snapshot.superview === container {
            container.bringSubviewToFront(snapshot)
        }
    }

    // MARK: Pindah tab

    private func switchTab(_ tab: SemogaTab, href: URL?) {
        lastUserActionAt = Date()
        if let href = href {
            discoveredURLs[tab] = href
        }
        if tab == activeTab {
            // Ketuk tab yang sedang aktif: kembali ke atas halaman,
            // perilaku tab native pada umumnya. Tidak reload.
            slots[tab]?.webView.evaluateJavaScript(
                "window.scrollTo({top: 0, behavior: 'smooth'});",
                completionHandler: nil)
            return
        }
        let previousSlot = slots[activeTab]
        previousSlot?.coordinator.cancelTransition()
        if pendingTabSnapshotTab != tab {
            removePendingTabSnapshot()
        }
        if let slot = slots[tab] {
            // Sudah pernah dimuat: tukar seketika tanpa animasi/fade
            // apa pun (perilaku tab native). Keadaan header/tema tab
            // tujuan diterbitkan SEBELUM activeTab berubah supaya
            // SwiftUI merender sekali, bukan dua kali berurutan.
            if !slot.hasLoaded, slot.loadError != nil {
                slot.loadError = nil
                load(slot, url: slot.rootURL)
            }
            publishState(of: slot)
            activeTab = tab
            refreshIfStale(slot)
        } else if let url = href ?? discoveredURLs[tab] ?? defaultURL(for: tab) {
            // Pertama kali dibuka: muat sekarang, ditutup snapshot
            // tab sebelumnya sampai halaman siap tampil. Dulu tab
            // lama langsung disembunyikan dan yang tampil layar
            // kosong sewarna latar — kedip polos (v1.2.1).
            activeTab = tab
            let slot = makeSlot(tab: tab, rootURL: url)
            if let previousSlot = previousSlot {
                showPendingTabSnapshot(from: previousSlot.webView, for: tab)
            }
            load(slot, url: url)
            publishActiveState()
        }
    }

    private func showPendingTabSnapshot(from webView: WKWebView, for tab: SemogaTab) {
        removePendingTabSnapshot()
        guard let container = container,
              let snapshot = webView.snapshotView(afterScreenUpdates: false)
        else { return }
        snapshot.frame = webView.frame
        snapshot.autoresizingMask = []
        snapshot.isUserInteractionEnabled = false
        container.addSubview(snapshot)
        pendingTabSnapshot = snapshot
        pendingTabSnapshotTab = tab
        let timeout = DispatchWorkItem { [weak self] in
            self?.removePendingTabSnapshot()
        }
        pendingTabSnapshotTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: timeout)
    }

    private func removePendingTabSnapshot() {
        pendingTabSnapshotTimeout?.cancel()
        pendingTabSnapshotTimeout = nil
        pendingTabSnapshot?.removeFromSuperview()
        pendingTabSnapshot = nil
        pendingTabSnapshotTab = nil
    }

    /// Sinyal siap-tampil dari bridge JS tab yang baru pertama dibuka:
    /// snapshot penutup dilepas seketika, tanpa fade.
    private func handlePageReady(tab: SemogaTab) {
        if pendingTabSnapshotTab == tab {
            removePendingTabSnapshot()
        }
    }

    private func refreshIfStale(_ slot: Slot) {
        guard slot.hasLoaded, let last = slot.lastLoadedAt,
              Date().timeIntervalSince(last) > slot.tab.staleAfter else {
            return
        }
        // Jangan reload halaman yang sedang dipakai: modal terbuka,
        // form terisi/fokus, atau sesi scanner aktif.
        slot.webView.evaluateJavaScript(
            "window.__semogaTabBusy ? window.__semogaTabBusy() : false"
        ) { [weak self, weak slot] result, _ in
            guard let self = self, let slot = slot,
                  self.activeTab == slot.tab else { return }
            let busy = (result as? NSNumber)?.boolValue ?? false
            if !busy {
                slot.coordinator.refreshWithSnapshot()
            }
        }
    }

    // MARK: Pemanasan tab di latar belakang

    private func handleDiscoveredURLs(_ urls: [SemogaTab: URL]) {
        var changed = false
        for (tab, url) in urls where discoveredURLs[tab] != url {
            discoveredURLs[tab] = url
            changed = true
        }
        if changed {
            scheduleWarming()
        }
    }

    /// Panaskan tab yang belum termuat satu per satu: mulai 3 detik
    /// setelah menu bawah terdeteksi, satu tab per 2 detik. Berhenti
    /// sebentar (jadwal ulang) bila pengguna baru saja berinteraksi,
    /// scanner sedang tampil, aplikasi tidak aktif, atau tab aktif
    /// masih di halaman login. Hanya GET halaman tab.
    private func scheduleWarming() {
        guard serverURL != nil else { return }
        if warmingStarted {
            // URL tab baru terdeteksi belakangan: lanjutkan pemanasan.
            scheduleWarmStep(after: 2)
            return
        }
        warmingStarted = true
        scheduleWarmStep(after: 3)
    }

    private func scheduleWarmStep(after delay: TimeInterval) {
        warmWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.warmNextTab()
        }
        warmWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func warmNextTab() {
        guard serverURL != nil else { return }
        let pending = SemogaTab.allCases.filter {
            slots[$0] == nil && (discoveredURLs[$0] ?? defaultURL(for: $0)) != nil
        }
        guard let next = pending.first else { return }
        let scannerActive = slots.values.contains { $0.coordinator.scannerPresented }
        let recentlyUsed = Date().timeIntervalSince(lastUserActionAt) < 2
        let onLogin = slots[activeTab]?.headerState.layout == .login
        if scannerActive || recentlyUsed || onLogin ||
            UIApplication.shared.applicationState != .active {
            scheduleWarmStep(after: 2)
            return
        }
        if let url = discoveredURLs[next] ?? defaultURL(for: next) {
            let slot = makeSlot(tab: next, rootURL: url)
            load(slot, url: url)
        }
        scheduleWarmStep(after: 2)
    }

    /// URL bawaan yang diketahui pasti; tab lain menunggu deteksi
    /// menu bawah dari bridge JS (jalurnya tidak ditebak).
    private func defaultURL(for tab: SemogaTab) -> URL? {
        guard let serverURL = serverURL else { return nil }
        switch tab {
        case .home:
            return serverURL
        case .scan:
            return serverURL.appendingPathComponent("scanout")
        case .absen, .dropship, .resi:
            return nil
        }
    }

    // MARK: Pembuatan webview

    private func makeSlot(tab: SemogaTab, rootURL: URL) -> Slot {
        let coordinator = Coordinator(
            onLoadFailure: { [weak self] error in
                self?.handleLoadFailure(tab: tab, error: error)
            },
            onLoadSuccess: { [weak self] in
                self?.handleLoadSuccess(tab: tab)
            },
            onThemeColor: { [weak self] color in
                self?.handleThemeColor(tab: tab, color: color)
            },
            onHeaderState: { [weak self] state in
                self?.handleHeaderState(tab: tab, state: state)
            },
            onTabTap: { [weak self] tappedTab, href in
                DispatchQueue.main.async {
                    self?.switchTab(tappedTab, href: href)
                }
            },
            onTabLinks: { [weak self] urls in
                DispatchQueue.main.async {
                    self?.handleDiscoveredURLs(urls)
                }
            },
            isActive: { [weak self] in
                self?.activeTab == tab
            },
            onPageReady: { [weak self] in
                self?.handlePageReady(tab: tab)
            })
        let webView = Self.makeWebView(coordinator: coordinator,
                                       themeColor: fallbackThemeColor)
        coordinator.webView = webView
        let slot = Slot(tab: tab, coordinator: coordinator,
                        webView: webView, rootURL: rootURL)
        slots[tab] = slot
        if let container = container {
            webView.frame = container.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.isHidden = tab != activeTab
            container.addSubview(webView)
        }
        return slot
    }

    private func load(_ slot: Slot, url: URL) {
        // Cache persisten bawaan WKWebView (websiteDataStore default)
        // dipakai apa adanya dan tidak pernah dibersihkan; policy
        // protokol menghormati header cache server untuk aset statis.
        // WKWebView tidak menyediakan pengaturan cache per subresource
        // (returnCacheDataElseLoad hanya untuk request utama), jadi
        // tidak ada cache paksa yang diklaim di sini.
        var request = URLRequest(url: url)
        request.cachePolicy = .useProtocolCachePolicy
        slot.webView.load(request)
    }

    private static func makeWebView(coordinator: Coordinator,
                                    themeColor: UIColor) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Cookie, sesi login, dan cache persisten antar buka-tutup
        // aplikasi, dibagi semua webview tab.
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

        let userContentController = WKUserContentController()
        userContentController.add(coordinator, name: "geolocation")
        userContentController.add(coordinator, name: "scanner")
        userContentController.add(coordinator, name: "theme")
        userContentController.add(coordinator, name: "header")
        userContentController.add(coordinator, name: "tabs")
        userContentController.add(coordinator, name: "pageReady")
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.geolocationBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.viewportGuardScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge scanner native: getUserMedia video dialihkan ke scanner
        // AVFoundation native (lihat scannerBridgeScript).
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.scannerBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge warna tema: strip status bar mengikuti tema webapp.
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.themeBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge header native: deteksi layout halaman, sembunyikan
        // header web di layout utama, laporkan avatar/titik lonceng.
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.headerBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge tab menu bawah: cegat ketukan tab, deteksi URL tab
        // untuk pemanasan, dan penanda halaman sibuk untuk penyegaran.
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.tabBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge modal gelap: modal web mengikuti tema gelap webapp.
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.darkModalBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // Bridge siap-tampil: memberi tahu native setelah paint
        // pertama halaman selesai, untuk melepas snapshot transisi.
        userContentController.addUserScript(WKUserScript(
            source: WebViewScripts.pageReadyBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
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
        return webView
    }

    private static func applyThemeColor(_ color: UIColor, to webView: WKWebView) {
        webView.isOpaque = true
        webView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    private func applyThemeColor(_ color: UIColor, to webView: WKWebView) {
        Self.applyThemeColor(color, to: webView)
    }

    // MARK: Laporan dari coordinator per tab

    private func handleLoadSuccess(tab: SemogaTab) {
        guard let slot = slots[tab] else { return }
        slot.hasLoaded = true
        slot.lastLoadedAt = Date()
        slot.loadError = nil
        if pendingTabSnapshotTab == tab {
            removePendingTabSnapshot()
        }
        if tab == activeTab {
            publishActiveState()
        }
    }

    private func handleLoadFailure(tab: SemogaTab, error: Error) {
        guard let slot = slots[tab] else { return }
        if pendingTabSnapshotTab == tab {
            removePendingTabSnapshot()
        }
        slot.loadError = error.localizedDescription
        // Kegagalan tab latar (pemanasan) tidak menampilkan layar
        // error; tab itu dimuat ulang saat diketuk.
        if tab == activeTab {
            publishActiveState()
        }
    }

    private func handleThemeColor(tab: SemogaTab, color: UIColor) {
        guard let slot = slots[tab] else { return }
        slot.themeColor = color
        lastKnownThemeColor = color
        applyThemeColor(color, to: slot.webView)
        if tab == activeTab {
            themeColor = color
        }
    }

    private func handleHeaderState(tab: SemogaTab, state: NativeHeaderState) {
        guard let slot = slots[tab] else { return }
        // Gabungkan, jangan timpa utuh (v1.2.1): petunjuk URL dan
        // laporan awal bridge membawa keadaan kosong (avatar/nama/
        // warna header nil) yang dulu membuat header native berkedip
        // kehilangan avatar dan berubah warna di tengah navigasi.
        // Bidang yang tidak dilaporkan dipertahankan dari keadaan
        // sebelumnya; layout selalu mengikuti laporan terbaru.
        var merged = slot.headerState
        merged.layout = state.layout
        if state.title != NativeHeaderState().title || merged.title.isEmpty {
            merged.title = state.title
        }
        if let avatarURL = state.avatarURL { merged.avatarURL = avatarURL }
        if let userName = state.userName { merged.userName = userName }
        if let headerColor = state.headerColor { merged.headerColor = headerColor }
        merged.bellHasIndicator = state.bellHasIndicator
        slot.headerState = merged
        if tab == activeTab {
            headerState = merged
        }
    }

    private func publishActiveState() {
        guard let slot = slots[activeTab] else { return }
        publishState(of: slot)
    }

    private func publishState(of slot: Slot) {
        headerState = slot.headerState
        // Jangan reset warna ke fallback saat tab tujuan belum
        // melaporkan warnanya: pertahankan warna terakhir sampai
        // halaman baru melaporkan warnanya sendiri (v1.2.1).
        if let color = slot.themeColor {
            themeColor = color
            lastKnownThemeColor = color
        } else if themeColor == nil {
            themeColor = lastKnownThemeColor
        }
        loadError = slot.loadError
    }
}

/// Container SwiftUI untuk webview tab yang dipertahankan hidup.
/// Semua webview tab berada di hierarki yang sama; yang tidak aktif
/// disembunyikan (isHidden) supaya halaman dan keadaan JS-nya utuh
/// dan pindah tab seketika.
struct TabWebViewContainer: UIViewRepresentable {
    let manager: TabWebViewManager
    let serverURL: URL
    var themeColor: UIColor

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = themeColor
        manager.startIfNeeded(serverURL: serverURL, themeColor: themeColor)
        manager.attach(to: container, themeColor: themeColor)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.backgroundColor = themeColor
        manager.startIfNeeded(serverURL: serverURL, themeColor: themeColor)
        manager.attach(to: uiView, themeColor: themeColor)
    }
}

/// Skrip yang disuntikkan ke setiap webview tab.
enum WebViewScripts {

    /// Menggantikan navigator.geolocation dengan bridge ke CLLocationManager
    /// native lewat WKScriptMessageHandler "geolocation". Callback disimpan
    /// per id; native memanggil __semogaGeoResolve/__semogaGeoReject.
    /// Bila webapp tidak memakai geolocation, skrip ini tidak berpengaruh
    /// apa-apa selain mengganti objek navigator.geolocation.
    static let geolocationBridgeScript = """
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
    static let viewportGuardScript = """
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
    static let scannerBridgeScript = """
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
      var suppressUntil = 0;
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
          'body.semoga-native-scanning [id*="scanner" i] ' + hide;
        (document.head || document.documentElement).appendChild(style);
      }
      // Pasang sedini mungkin supaya CSS siap sebelum modal dibuat.
      installScannerHideStyle();

      var SCANNER_TEXTS = ['Scanner Scan Out', 'Scanner Barcode',
        'Aktifkan Kamera', 'Izinkan & Mulai Scanner',
        'Kamera tidak dapat dibuka', 'Kamera Nonaktif'];
      var MANUAL_PLACEHOLDERS = ['Ketik nomor resi', 'Ketik barcode'];

      function hasScannerText(el) {
        var text = (el && el.textContent) || '';
        for (var i = 0; i < SCANNER_TEXTS.length; i++) {
          if (text.indexOf(SCANNER_TEXTS[i]) !== -1) { return true; }
        }
        return false;
      }
      function manualInputIn(root) {
        if (!root || !root.querySelectorAll) { return null; }
        var inputs = root.querySelectorAll('input');
        for (var i = 0; i < inputs.length; i++) {
          var ph = inputs[i].getAttribute('placeholder') || '';
          for (var j = 0; j < MANUAL_PLACEHOLDERS.length; j++) {
            if (ph.indexOf(MANUAL_PLACEHOLDERS[j]) !== -1) { return inputs[i]; }
          }
        }
        return null;
      }
      function isChromeElement(el) {
        // Navigasi bawah, header, drawer/sidebar tidak boleh ditandai
        // sembunyi: bukan modal scanner.
        var cls = (el.className && String(el.className).toLowerCase()) || '';
        return cls.indexOf('bottom-nav') !== -1 ||
               cls.indexOf('main-header') !== -1 ||
               cls.indexOf('main-sidebar') !== -1 ||
               cls.indexOf('sidebar') !== -1 ||
               cls.indexOf('drawer') !== -1 ||
               cls.indexOf('navbar') !== -1;
      }
      // Naik dari elemen berciri scanner ke container overlay-nya:
      // .modal/[role=dialog], atau leluhur fixed ber-z-index tinggi,
      // atau anak langsung body. Ini yang gagal di deteksi lama bila
      // container modalnya custom.
      function overlayOf(el) {
        if (!el) { return null; }
        var node = el;
        var best = null;
        while (node && node !== document.body && node !== document.documentElement) {
          if (node.classList && (node.classList.contains('modal') ||
              node.getAttribute('role') === 'dialog')) {
            return node;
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
        if (el && el.classList && !el.classList.contains('semoga-scanner-hidden')) {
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
        var candidates = document.querySelectorAll(
          '.modal, [role="dialog"], [class*="scanner" i], [id*="scanner" i], ' +
          '[class*="scan-modal" i], [id*="scan-modal" i], video');
        var i, el;
        for (i = 0; i < candidates.length; i++) {
          el = candidates[i];
          if (isChromeElement(el)) { continue; }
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
            if (isChromeElement(el)) { continue; }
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
          if (byVideo && hasScannerText(byVideo)) { return byVideo; }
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
            b.click();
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

      // --- Siklus visual sesi ---
      function beginVisualSession() {
        installScannerHideStyle();
        if (cleanupTimer) { clearTimeout(cleanupTimer); cleanupTimer = null; }
        visualSession = true;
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
              if (visualSession) { sweepScannerOverlays(); }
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
        [0, 50, 150, 300, 600].forEach(function (delay) {
          setTimeout(function () {
            if (visualSession) { sweepScannerOverlays(); }
          }, delay);
        });
      }
      function endVisualSession() {
        visualSession = false;
        if (sweepTimer) { clearInterval(sweepTimer); sweepTimer = null; }
        if (modalObserver) { modalObserver.disconnect(); modalObserver = null; }
        document.documentElement.classList.remove('semoga-native-scanning');
        if (document.body) {
          document.body.classList.remove('semoga-native-scanning');
        }
        // Lepas tanda sembunyi hanya dari modal yang sudah tertutup.
        // Modal yang terpaksa tetap terbuka (handler tutup webapp tidak
        // bekerja) dibiarkan bertanda sembunyi + pointer-events none
        // supaya tidak pernah muncul menutupi halaman; sesi berikutnya
        // memakainya lagi sebagai jalur injeksi.
        var tagged = document.querySelectorAll('.semoga-scanner-hidden');
        for (var i = 0; i < tagged.length; i++) {
          if (!modalStillOpen(tagged[i])) {
            tagged[i].classList.remove('semoga-scanner-hidden');
          }
        }
      }
      // Setelah hasil/batal: tutup modal web, tunggu benar-benar
      // tertutup, BARU bersihkan class sesi — supaya modal error tidak
      // berkedip muncul di antara penutupan scanner native dan modal
      // web tertutup (gejala di screenshot fatchur).
      function closeModalThenEndSession() {
        var modal = findScannerModal();
        if (modal && modalStillOpen(modal)) {
          clickCloseButton(modal);
        }
        var attempts = 0;
        function check() {
          attempts++;
          var current = findScannerModal();
          if (!current || !modalStillOpen(current)) {
            endVisualSession();
            return;
          }
          if (attempts === 3) { clickCloseButton(current); }
          if (attempts >= 8) {
            // Handler tutup webapp tidak bekerja: modal dibiarkan
            // bertanda sembunyi (tidak terlihat, tidak mengganjal
            // sentuhan) dan class sesi tetap dibersihkan.
            tagHidden(current);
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
          if (ok) { ok.click(); } else { pressEnter(manual); }
          return true;
        }
        // Fallback: textbox readonly "Arahkan pemindai..." (picking) atau
        // input pencarian barcode.
        var inputs = document.querySelectorAll('input');
        for (var i = 0; i < inputs.length; i++) {
          var ph = inputs[i].getAttribute('placeholder') || '';
          if (ph.indexOf('Arahkan pemindai') !== -1 ||
              ph.toLowerCase().indexOf('barcode') !== -1) {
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

      window.__semogaScanResult = function (value) {
        // Tutup sesi + mulai jendela abaikan SEBELUM injeksi: handler OK
        // webapp bisa langsung mencoba membuka kamera lagi secara
        // sinkron, dan percobaan itu harus tertahan jendela ini.
        sessionActive = false;
        suppressUntil = Date.now() + 2000;
        var sessionPending = pending; pending = [];
        var done = injectResult(value);
        if (!done) {
          setTimeout(function () { injectResult(value); }, 300);
        }
        // Reject SETELAH injeksi + klik OK berjalan, hanya promise sesi
        // ini. Class sesi visual tetap aktif selama penolakan ini,
        // supaya modal yang berubah jadi keadaan error akibat reject
        // tetap tersembunyi.
        setTimeout(function () {
          rejectList(sessionPending, 'AbortError', 'Scanner native selesai, stream web tidak dipakai.');
        }, done ? 450 : 800);
        // Beri handler OK waktu menutup modalnya sendiri, lalu pastikan
        // tertutup sebelum class sesi dibersihkan.
        setTimeout(closeModalThenEndSession, done ? 700 : 1100);
      };
      window.__semogaScanCancel = function () {
        sessionActive = false;
        suppressUntil = Date.now() + 1500;
        rejectAll('NotAllowedError', 'Scanner native ditutup pengguna.');
        // Batal: modal web ditutup sekalian dan class sesi dibersihkan
        // hanya setelah modal benar-benar tertutup/terpaksa disembunyikan.
        closeModalThenEndSession();
      };

      // Sembunyikan modal sedini mungkin: saat tombol scan diketuk
      // (capture, sebelum modal dibuat). Label dicocokkan longgar
      // karena tombol bisa memuat ikon + teks.
      document.addEventListener('click', function (event) {
        var el = event.target && event.target.closest
          ? event.target.closest('button, a, [role="button"]') : null;
        if (!el) { return; }
        var label = (el.textContent || '').replace(/\\s+/g, ' ').trim().toLowerCase();
        var clsId = ((el.className && String(el.className)) + ' ' +
                     (el.id || '')).toLowerCase();
        if (label.indexOf('scan resi') !== -1 ||
            label === 'scanner' || label === 'buka scanner' ||
            label.indexOf('mulai scanner') !== -1 ||
            (label.indexOf('scan') !== -1 && clsId.indexOf('scan') !== -1)) {
          beginVisualSession();
        }
      }, true);

      navigator.mediaDevices.getUserMedia = function (constraints) {
        var wantsVideo = !!(constraints && constraints.video);
        if (!wantsVideo) {
          if (original) { return original(constraints); }
          return Promise.reject(makeError('NotSupportedError', 'getUserMedia tidak tersedia.'));
        }
        // Modal scanner web tidak boleh terlihat sama sekali:
        // sembunyikan berlapis sekarang juga, sebelum scanner native
        // tampil (presentasi native tanpa animasi, latar hitam opak).
        beginVisualSession();
        if (sessionActive) {
          return new Promise(function (resolve, reject) {
            pending.push({ resolve: resolve, reject: reject });
          });
        }
        if (Date.now() < suppressUntil) {
          return Promise.reject(makeError('AbortError',
            'Scanner native baru selesai, pemicu ulang diabaikan.'));
        }
        sessionActive = true;
        return new Promise(function (resolve, reject) {
          pending.push({ resolve: resolve, reject: reject });
          try {
            window.webkit.messageHandlers.scanner.postMessage({ action: 'open' });
          } catch (e) {
            sessionActive = false;
            rejectAll('AbortError', 'Bridge scanner native tidak tersedia.');
            closeModalThenEndSession();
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
    static let themeBridgeScript = """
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
        // Warna latar halaman SEBENARNYA didahulukan (v1.2.1).
        // Dulu meta theme-color menang: webapp memasangnya statis
        // putih, jadi strip status bar putih terus di halaman mode
        // gelap navy (scanout). Meta hanya cadangan terakhir bila
        // latar body/html transparan. Di halaman layout utama strip
        // memakai warna header native, jadi latar body yang agak
        // berbeda dari header tidak menggeser strip di sana.
        return backgroundOf(document.body) ||
          backgroundOf(document.documentElement) ||
          backgroundOf(document.querySelector('header, nav, .navbar, .app-header')) ||
          metaThemeColor();
      }
      var sendTimer = null;
      function send() {
        // Gabungkan ledakan mutasi jadi satu pembacaan warna (v1.1.3).
        if (sendTimer) { return; }
        sendTimer = setTimeout(function () {
          sendTimer = null;
          sendNow();
        }, 120);
      }
      function sendNow() {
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
            // Tanpa subtree (v1.1.3): meta theme-color anak langsung head.
            observer.observe(document.head, { childList: true, attributes: true, attributeFilter: ['content'] });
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
      window.addEventListener('load', function () {
        send();
        // Kelas tema gelap kadang dipasang skrip webapp sesudah
        // load; baca ulang sekali lagi supaya strip tidak tertinggal
        // putih. Dedupe lastSent membuat ini murah bila sama.
        setTimeout(send, 600);
      });
    })();
    """

    /// Bridge modal gelap (v1.2.1). Modal webapp (termasuk modal
    /// custom seperti "Antrean Upload Video") tampil kartu putih
    /// terang dengan latar blur pudar walau halaman mode gelap navy
    /// — terlihat seperti bukan aplikasi native. Skrip ini hanya
    /// mengubah WARNA modal mengikuti tema gelap webapp (latar
    /// navy/slate sekeluarga dashboard, teks terang, tombol sekunder
    /// dan input gelap, backdrop gelap tanpa blur); tata letak dan
    /// isi modal tidak disentuh, mode terang dibiarkan persis
    /// aslinya.
    ///
    /// Selector: .modal-content / [role=dialog] / [aria-modal] /
    /// .swal2-popup untuk modal baku, ditambah penandaan JS untuk
    /// modal custom: elemen fixed anak langsung body yang memuat
    /// kartu berlatar terang berisi judul/tombol ditandai
    /// semoga-dark-card, wadah overlay-nya semoga-dark-backdrop.
    /// Risiko: elemen fixed terang lain yang mirip modal (mis.
    /// panel melayang) ikut digelapkan selama mode gelap — hanya
    /// warnanya, dan hanya bila berlatar terang mencolok. Modal
    /// scanner dikecualikan eksplisit (berisi video/teks scanner
    /// atau sudah ditandai semoga-scanner-hidden) dan CSS di sini
    /// tidak mengatur visibility/opacity/display, jadi aturan
    /// penyembunyi scanner tetap menang.
    static let darkModalBridgeScript = """
    (function () {
      if (window.__semogaDarkModalsInstalled) { return; }
      window.__semogaDarkModalsInstalled = true;

      var css = [
        'html.semoga-dark-modals .modal-content, ' +
        'html.semoga-dark-modals [role="dialog"], ' +
        'html.semoga-dark-modals [aria-modal="true"], ' +
        'html.semoga-dark-modals .swal2-popup, ' +
        'html.semoga-dark-modals .semoga-dark-card ' +
        '{ background-color: #0f1d3a !important; color: #e2e8f0 !important; ' +
        'border-color: rgba(255,255,255,0.08) !important; }',
        'html.semoga-dark-modals .modal-header, ' +
        'html.semoga-dark-modals .modal-footer ' +
        '{ background-color: transparent !important; ' +
        'border-color: rgba(255,255,255,0.08) !important; }',
        'html.semoga-dark-modals .modal-content h1, ' +
        'html.semoga-dark-modals .modal-content h2, ' +
        'html.semoga-dark-modals .modal-content h3, ' +
        'html.semoga-dark-modals .modal-content h4, ' +
        'html.semoga-dark-modals .modal-content h5, ' +
        'html.semoga-dark-modals .modal-content h6, ' +
        'html.semoga-dark-modals .modal-content p, ' +
        'html.semoga-dark-modals .modal-content label, ' +
        'html.semoga-dark-modals .modal-content td, ' +
        'html.semoga-dark-modals .modal-content th, ' +
        'html.semoga-dark-modals .modal-content li, ' +
        'html.semoga-dark-modals [role="dialog"] h1, ' +
        'html.semoga-dark-modals [role="dialog"] h2, ' +
        'html.semoga-dark-modals [role="dialog"] h3, ' +
        'html.semoga-dark-modals [role="dialog"] p, ' +
        'html.semoga-dark-modals [role="dialog"] label, ' +
        'html.semoga-dark-modals .semoga-dark-card h1, ' +
        'html.semoga-dark-modals .semoga-dark-card h2, ' +
        'html.semoga-dark-modals .semoga-dark-card h3, ' +
        'html.semoga-dark-modals .semoga-dark-card h4, ' +
        'html.semoga-dark-modals .semoga-dark-card p, ' +
        'html.semoga-dark-modals .semoga-dark-card label, ' +
        'html.semoga-dark-modals .semoga-dark-card td, ' +
        'html.semoga-dark-modals .semoga-dark-card th, ' +
        'html.semoga-dark-modals .semoga-dark-card li ' +
        '{ color: #e2e8f0 !important; }',
        'html.semoga-dark-modals .modal-content .text-muted, ' +
        'html.semoga-dark-modals .semoga-dark-card .text-muted ' +
        '{ color: #94a3b8 !important; }',
        'html.semoga-dark-modals .modal-content .btn-secondary, ' +
        'html.semoga-dark-modals .modal-content .btn-light, ' +
        'html.semoga-dark-modals .modal-content .btn-default, ' +
        'html.semoga-dark-modals .semoga-dark-card .btn-secondary, ' +
        'html.semoga-dark-modals .semoga-dark-card .btn-light, ' +
        'html.semoga-dark-modals .semoga-dark-card .btn-default ' +
        '{ background-color: #1e293b !important; color: #e2e8f0 !important; ' +
        'border-color: rgba(255,255,255,0.12) !important; }',
        'html.semoga-dark-modals .modal-content input, ' +
        'html.semoga-dark-modals .modal-content textarea, ' +
        'html.semoga-dark-modals .modal-content select, ' +
        'html.semoga-dark-modals .semoga-dark-card input, ' +
        'html.semoga-dark-modals .semoga-dark-card textarea, ' +
        'html.semoga-dark-modals .semoga-dark-card select ' +
        '{ background-color: #08152f !important; color: #e2e8f0 !important; ' +
        'border-color: rgba(255,255,255,0.14) !important; }',
        'html.semoga-dark-modals .modal-backdrop, ' +
        'html.semoga-dark-modals .semoga-dark-backdrop ' +
        '{ background-color: rgba(2,6,23,0.72) !important; ' +
        'backdrop-filter: none !important; -webkit-backdrop-filter: none !important; }',
        'html.semoga-dark-modals .modal, ' +
        'html.semoga-dark-modals [role="dialog"] ' +
        '{ backdrop-filter: none !important; -webkit-backdrop-filter: none !important; }'
      ].join('\\n');

      function installStyle() {
        if (document.getElementById('semoga-dark-modal-style')) { return; }
        var style = document.createElement('style');
        style.id = 'semoga-dark-modal-style';
        style.textContent = css;
        (document.head || document.documentElement).appendChild(style);
      }
      installStyle();

      function parseRGB(text) {
        var m = String(text || '').match(/rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*(?:,\\s*([0-9.]+)\\s*)?\\)/);
        if (!m) { return null; }
        var alpha = m[4] === undefined ? 1 : parseFloat(m[4]);
        if (alpha < 0.5) { return null; }
        return { r: +m[1], g: +m[2], b: +m[3] };
      }
      function luminance(c) {
        return c ? (0.299 * c.r + 0.587 * c.g + 0.114 * c.b) / 255 : null;
      }
      function bodyLuminance() {
        if (!document.body || !window.getComputedStyle) { return null; }
        return luminance(parseRGB(getComputedStyle(document.body).backgroundColor));
      }
      function explicitTheme() {
        var nodes = [document.documentElement, document.body];
        for (var i = 0; i < nodes.length; i++) {
          var el = nodes[i];
          if (!el) { continue; }
          var attr = (el.getAttribute('data-theme') ||
                      el.getAttribute('data-bs-theme') || '').toLowerCase();
          if (attr === 'dark') { return 'dark'; }
          if (attr === 'light') { return 'light'; }
          var cls = ' ' + String(el.className || '').toLowerCase() + ' ';
          if (cls.indexOf(' dark ') !== -1 ||
              cls.indexOf(' dark-mode ') !== -1 ||
              cls.indexOf(' theme-dark ') !== -1) { return 'dark'; }
          if (cls.indexOf(' light ') !== -1 ||
              cls.indexOf(' light-mode ') !== -1 ||
              cls.indexOf(' theme-light ') !== -1) { return 'light'; }
        }
        return null;
      }
      function isDark() {
        var lum = bodyLuminance();
        // Latar body yang jelas gelap adalah bukti terkuat, apa pun
        // class/meta-nya (kasus scanout navy).
        if (lum !== null && lum < 0.3) { return true; }
        var explicit = explicitTheme();
        if (explicit === 'dark') { return true; }
        if (explicit === 'light') { return false; }
        if (lum !== null && lum > 0.7) { return false; }
        try {
          return !!(window.matchMedia &&
            window.matchMedia('(prefers-color-scheme: dark)').matches &&
            (lum === null || lum < 0.5));
        } catch (e) { return false; }
      }

      var SCANNER_TEXTS = ['Scanner Scan Out', 'Scanner Barcode',
        'Aktifkan Kamera', 'Izinkan & Mulai Scanner'];
      function isScannerEl(el) {
        if (!el) { return false; }
        if (el.classList && el.classList.contains('semoga-scanner-hidden')) {
          return true;
        }
        if (el.querySelector && el.querySelector('video')) { return true; }
        var text = el.textContent || '';
        for (var i = 0; i < SCANNER_TEXTS.length; i++) {
          if (text.indexOf(SCANNER_TEXTS[i]) !== -1) { return true; }
        }
        return false;
      }

      // Tandai kartu modal custom: wadah fixed anak langsung body
      // (overlay) yang memuat kartu berlatar terang berisi judul
      // atau tombol. Hanya dipanggil selama mode gelap.
      function tagCustomModals() {
        if (!document.body || !window.getComputedStyle) { return; }
        var vw = window.innerWidth || 0;
        var children = document.body.children;
        for (var i = 0; i < children.length; i++) {
          var overlay = children[i];
          if (!overlay || overlay.tagName === 'SCRIPT' ||
              overlay.tagName === 'STYLE') { continue; }
          var style;
          try { style = getComputedStyle(overlay); } catch (e) { continue; }
          if (style.position !== 'fixed') { continue; }
          var z = parseInt(style.zIndex, 10);
          if (!isNaN(z) && z < 50) { continue; }
          if (style.display === 'none' || style.visibility === 'hidden') {
            continue;
          }
          if (isScannerEl(overlay)) { continue; }
          // Navigasi bawah/header/drawer bukan modal.
          var clsId = (String(overlay.className || '') + ' ' +
                       (overlay.id || '')).toLowerCase();
          if (clsId.indexOf('bottom-nav') !== -1 ||
              clsId.indexOf('main-header') !== -1 ||
              clsId.indexOf('main-sidebar') !== -1 ||
              clsId.indexOf('drawer') !== -1) { continue; }
          var cards = overlay.querySelectorAll('div, section, article');
          var taggedAny = false;
          for (var j = 0; j < cards.length; j++) {
            var card = cards[j];
            var cs;
            try { cs = getComputedStyle(card); } catch (e) { continue; }
            var lum = luminance(parseRGB(cs.backgroundColor));
            if (lum === null || lum < 0.85) { continue; }
            var rect = card.getBoundingClientRect
              ? card.getBoundingClientRect() : null;
            var width = rect ? rect.width : 0;
            var height = rect ? rect.height : 0;
            if (width < 200 || height < 80) { continue; }
            if (vw > 0 && width > vw - 8 && height > (window.innerHeight || 0) - 8) {
              continue;
            }
            if (!card.querySelector('h1, h2, h3, h4, h5, h6, button')) {
              continue;
            }
            if (isScannerEl(card)) { continue; }
            card.classList.add('semoga-dark-card');
            taggedAny = true;
          }
          if (taggedAny) {
            overlay.classList.add('semoga-dark-backdrop');
          }
        }
      }

      var scanTimer = null;
      function scheduleScan() {
        // Debounce: halaman berat (POS/tabel) bermutasi terus;
        // pemindaian modal tidak boleh jalan per mutasi.
        if (scanTimer) { return; }
        scanTimer = setTimeout(function () {
          scanTimer = null;
          apply();
        }, 200);
      }
      function apply() {
        installStyle();
        var dark = isDark();
        document.documentElement.classList.toggle('semoga-dark-modals', dark);
        if (dark) { tagCustomModals(); }
        return dark;
      }
      // Diekspos untuk tes dan pemanggilan manual bila perlu.
      window.__semogaDarkModals = { apply: apply, isDark: isDark,
                                    tagCustomModals: tagCustomModals };

      function start() {
        apply();
        try {
          var observer = new MutationObserver(scheduleScan);
          observer.observe(document.documentElement,
            { attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'data-bs-theme'] });
          if (document.body) {
            observer.observe(document.body,
              { attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'data-bs-theme'],
                childList: true, subtree: true });
          }
        } catch (e) {}
        try {
          var mq = window.matchMedia('(prefers-color-scheme: dark)');
          if (mq.addEventListener) { mq.addEventListener('change', apply); }
        } catch (e) {}
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
      } else {
        start();
      }
      window.addEventListener('load', apply);
    })();
    """

    /// Bridge header native (v1.1.0). Mendeteksi jenis layout halaman:
    /// layout utama (header AdminLTE berisi brand + lonceng + avatar)
    /// header web-nya disembunyikan dan diganti header native yang diam
    /// saat navigasi; halaman mobile khusus (scanout/picking) dan login
    /// dibiarkan apa adanya. Ketukan header native diteruskan lewat
    /// window.__semogaHeaderTap ke elemen web yang sama, jadi dropdown
    /// notifikasi/profil tetap bekerja.
    static let headerBridgeScript = """
    (function () {
      if (window.__semogaHeaderInstalled) { return; }
      window.__semogaHeaderInstalled = true;
      var lastSent = '';
      var decided = false;
      var cachedHeader = null;
      var cachedBrand = null;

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
        'html.semoga-header-pending .main-header, html.semoga-header-pending .brand-link { visibility: hidden !important; }',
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
      // Selama belum diputuskan, header AdminLTE disembunyikan sesaat
      // (visibility saja) supaya tidak berkedip di bawah header native.
      // Keputusan diambil begitu header terdeteksi atau DOMContentLoaded;
      // pengaman waktu di bawah memastikan class ini tidak pernah menetap.
      document.documentElement.classList.add('semoga-header-pending');
      setTimeout(function () {
        document.documentElement.classList.remove('semoga-header-pending');
      }, 1500);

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
      function parseColor(text) {
        if (!text) { return null; }
        var m = String(text).match(/rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*(?:,\\s*([0-9.]+)\\s*)?\\)/);
        if (!m) { return null; }
        var alpha = m[4] === undefined ? 1 : parseFloat(m[4]);
        if (alpha < 0.5) { return null; }
        return { r: +m[1], g: +m[2], b: +m[3] };
      }
      function headerColorOf(el) {
        var node = el;
        while (node && node !== document.body) {
          if (window.getComputedStyle) {
            var color = parseColor(getComputedStyle(node).backgroundColor);
            if (color) { return color; }
          }
          node = node.parentElement;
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

      function applyLayout(layout, header) {
        var html = document.documentElement;
        html.classList.remove('semoga-header-pending');
        if (layout === 'main' && header) {
          html.classList.remove('semoga-web-header');
          html.classList.add('semoga-native-header');
          header.classList.add('semoga-hidden-web-header');
          // Brand link di luar sidebar (tampil di kiri atas pada layout
          // utama) ikut disembunyikan; brand di dalam sidebar/drawer
          // dibiarkan supaya drawer tetap utuh.
          var brand = findBrandLink();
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
        var header = findMainHeader();
        var bell = header ? findBell(header) : null;
        var avatarImg = header ? findAvatarImg(header) : null;
        var brand = findBrandLink();
        var layout = null;

        if (header && (bell || avatarImg || brand)) {
          layout = 'main';
        } else if (!final) {
          // DOM belum lengkap: jangan putuskan mobile/login terlalu dini,
          // header utama bisa saja belum ter-parse.
          return;
        } else if (document.querySelector('input[type="password"]')) {
          layout = 'login';
        } else {
          // Halaman mobile khusus (scanout/picking/dengan navigasi bawah)
          // dan halaman tak dikenal: header web tampil apa adanya.
          layout = 'mobile';
        }

        decided = true;
        applyLayout(layout, header);

        var title = 'SEMOGA MAKMUR PART';
        var brandText = textOf(brand);
        if (brandText && brandText.length < 60) { title = brandText.toUpperCase(); }

        send({
          layout: layout,
          title: title,
          avatarURL: avatarImg ? (avatarImg.currentSrc || avatarImg.src || '') : '',
          userName: header ? userNameOf(header, avatarImg) : '',
          bellDot: bellHasIndicator(bell),
          headerColor: header ? headerColorOf(header) : null
        });
        return layout;
      }

      // Ketukan dari header native diteruskan ke elemen web yang sama,
      // jadi dropdown notifikasi/profil webapp tetap yang bekerja.
      window.__semogaHeaderTap = function (action) {
        var header = findMainHeader() || document;
        var el = null;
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
        if (el) { el.click(); }
      };

      // Deteksi dini saat DOM masih di-parse: begitu header utama muncul,
      // langsung sembunyikan supaya tidak berkedip di bawah header native.
      var earlyObserver = null;
      try {
        earlyObserver = new MutationObserver(function () {
          if (!decided) { detect(false); }
          if (decided && earlyObserver) { earlyObserver.disconnect(); }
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

    /// Bridge siap-tampil (v1.2.1). Mengirim sinyal "pageReady" ke
    /// native setelah paint pertama halaman benar-benar selesai:
    /// DOMContentLoaded, lalu dua requestAnimationFrame (frame
    /// pertama ter-render), lalu font selesai dimuat (dibatasi
    /// 300 ms supaya font lambat tidak menahan transisi), lalu satu
    /// rAF lagi. Native menahan snapshot halaman lama tetap diam
    /// dan opak sampai sinyal ini tiba, lalu menukarnya seketika
    /// tanpa crossfade — crossfade dua halaman berbeda dan pelepasan
    /// sebelum paint pertama adalah sumber kesan kedip-kedip.
    /// Sinyal dikirim sekali per dokumen; native mengabaikannya
    /// bila tidak ada transisi yang menunggu.
    static let pageReadyBridgeScript = """
    (function () {
      if (window.__semogaPageReadyInstalled) { return; }
      window.__semogaPageReadyInstalled = true;
      var sent = false;
      function post() {
        if (sent) { return; }
        sent = true;
        try {
          window.webkit.messageHandlers.pageReady.postMessage({ action: 'ready' });
        } catch (e) {}
      }
      function afterPaint() {
        requestAnimationFrame(function () {
          requestAnimationFrame(function () {
            var fonts = (document.fonts && document.fonts.ready)
              ? document.fonts.ready : null;
            if (!fonts || !fonts.then) { post(); return; }
            var done = false;
            function finish() {
              if (done) { return; }
              done = true;
              requestAnimationFrame(post);
            }
            fonts.then(finish, finish);
            setTimeout(finish, 300);
          });
        });
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', afterPaint);
      } else {
        afterPaint();
      }
    })();
    """

    /// Bridge tab menu bawah (v1.2.0). Menu bawah webapp (Home, Absen,
    /// Scan, Dropship, Resi) dicegat di sini: ketukan tidak memuat
    /// ulang halaman, melainkan dikirim ke native yang menukar
    /// webview tab yang dipertahankan hidup, persis tab native.
    /// Skrip ini juga melaporkan URL kelima tab (untuk pemanasan tab
    /// di latar belakang) dan menyediakan __semogaTabBusy supaya
    /// penyegaran latar belakang tidak menimpa halaman yang sedang
    /// dipakai (modal terbuka, form terisi/fokus, sesi scanner).
    /// Menggantikan rel=prefetch v1.1.3 yang dukungannya di WKWebView
    /// diragukan; pemanasan webview sungguhan yang bekerja sekarang.
    static let tabBridgeScript = """
    (function () {
      if (window.__semogaTabsInstalled) { return; }
      window.__semogaTabsInstalled = true;
      var TABS = { home: 'home', absen: 'absen', scan: 'scan',
                   dropship: 'dropship', resi: 'resi' };
      var BLOCKED = ['logout', 'keluar', 'delete', 'hapus',
                     'sign-out', 'signout'];
      var lastDiscovery = '';

      function labelOf(el) {
        return ((el && el.textContent) || '')
          .replace(/\\s+/g, ' ').trim().toLowerCase();
      }
      function tabOfLabel(label) {
        for (var key in TABS) {
          if (label === key || label.indexOf(key + ' ') === 0) {
            return TABS[key];
          }
        }
        return null;
      }
      function isBlocked(href) {
        var lower = href.toLowerCase();
        for (var i = 0; i < BLOCKED.length; i++) {
          if (lower.indexOf(BLOCKED[i]) !== -1) { return true; }
        }
        return false;
      }
      // Tautan dianggap menu bawah bila leluhurnya berciri navigasi
      // bawah, atau posisinya menempel di dasar viewport. Syarat ini
      // yang membedakan menu bawah dari tautan biasa berlabel sama
      // (mis. tombol "Scan Resi" atau link "Home" di drawer), yang
      // TIDAK boleh dicegat.
      function isBottomNavLink(a) {
        var node = a;
        while (node && node !== document.body) {
          var clsId = ((node.className && String(node.className)) + ' ' +
                       (node.id || '')).toLowerCase();
          if (clsId.indexOf('bottom-nav') !== -1 ||
              clsId.indexOf('bottomnav') !== -1 ||
              clsId.indexOf('nav-bottom') !== -1 ||
              clsId.indexOf('mobile-nav') !== -1 ||
              clsId.indexOf('tab-bar') !== -1 ||
              clsId.indexOf('tabbar') !== -1) {
            return true;
          }
          node = node.parentElement;
        }
        try {
          var rect = a.getBoundingClientRect();
          var vh = window.innerHeight || 0;
          if (vh > 0 && rect.height > 0 &&
              rect.bottom >= vh - 100 && rect.top > vh * 0.72) {
            return true;
          }
        } catch (e) {}
        return false;
      }
      function tabLinkInfo(a) {
        if (!a || !a.href) { return null; }
        if (a.href.indexOf(window.location.origin) !== 0) { return null; }
        if (isBlocked(a.href)) { return null; }
        var tab = tabOfLabel(labelOf(a));
        if (!tab) { return null; }
        if (!isBottomNavLink(a)) { return null; }
        return { tab: tab, href: a.href };
      }
      function post(msg) {
        try { window.webkit.messageHandlers.tabs.postMessage(msg); }
        catch (e) {}
      }

      document.addEventListener('click', function (event) {
        var a = event.target && event.target.closest
          ? event.target.closest('a[href]') : null;
        var info = tabLinkInfo(a);
        if (!info) { return; }
        event.preventDefault();
        event.stopPropagation();
        post({ action: 'tap', tab: info.tab, href: info.href });
      }, true);

      // Laporkan URL kelima tab untuk pemanasan di latar belakang.
      // Hanya tautan menu bawah yang dihitung; didedupe per halaman.
      function discover() {
        var links = {};
        var anchors = document.querySelectorAll('a[href]');
        for (var i = 0; i < anchors.length; i++) {
          var info = tabLinkInfo(anchors[i]);
          if (info && !links[info.tab]) {
            links[info.tab] = info.href;
          }
        }
        var key = JSON.stringify(links);
        if (key === lastDiscovery || key === '{}') { return; }
        lastDiscovery = key;
        post({ action: 'discover', links: links });
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', discover);
      } else {
        discover();
      }
      window.addEventListener('load', discover);
      setTimeout(discover, 1500);

      // Halaman sibuk = jangan disegarkan di latar belakang.
      window.__semogaTabBusy = function () {
        try {
          if (document.documentElement.classList
                .contains('semoga-native-scanning')) { return true; }
          var overlays = document.querySelectorAll(
            '.modal.show, .modal.in, .modal.open, [role="dialog"]');
          for (var i = 0; i < overlays.length; i++) {
            var style = window.getComputedStyle
              ? getComputedStyle(overlays[i]) : null;
            if (style && style.display !== 'none' &&
                style.visibility !== 'hidden') { return true; }
          }
          var active = document.activeElement;
          if (active && (active.tagName === 'INPUT' ||
                         active.tagName === 'TEXTAREA' ||
                         active.tagName === 'SELECT')) {
            return true;
          }
          var fields = document.querySelectorAll('input, textarea');
          for (var j = 0; j < fields.length; j++) {
            var f = fields[j];
            var type = (f.getAttribute('type') || 'text').toLowerCase();
            if (type === 'hidden' || type === 'checkbox' ||
                type === 'radio' || type === 'submit' ||
                type === 'button' || type === 'file') { continue; }
            if (f.value && f.value !== f.defaultValue) { return true; }
          }
        } catch (e) {}
        return false;
      };
    })();
    """
}

final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate,
                             WKDownloadDelegate, WKScriptMessageHandler,
                             CLLocationManagerDelegate {
        weak var webView: WKWebView?
        var loadedURL: URL?
        private let onLoadFailure: (Error) -> Void
        private let onLoadSuccess: () -> Void
        private let onThemeColor: (UIColor) -> Void
        private let onHeaderState: (NativeHeaderState) -> Void
        private let onTabTap: (SemogaTab, URL?) -> Void
        private let onTabLinks: ([SemogaTab: URL]) -> Void
        /// True bila webview ini tab yang sedang tampil. Snapshot,
        /// petunjuk header dari URL, dan scanner hanya untuk tab aktif;
        /// tab latar yang dipanaskan tidak boleh mengotori tampilan.
        private let isActive: () -> Bool
        private let onPageReady: () -> Void

        // MARK: Transisi halaman (snapshot diam, tukar seketika)
        /// Overlay snapshot halaman sebelumnya selama halaman baru
        /// dimuat. Snapshot diam persis di tempat dan opak sampai
        /// halaman baru benar-benar ter-paint (sinyal pageReady),
        /// lalu dilepas seketika TANPA crossfade (v1.2.1): crossfade
        /// lama (dilepas 0,35 detik setelah commit, fade 0,25 detik)
        /// menampilkan halaman yang belum ter-paint dan mencampur
        /// dua halaman berbeda — itulah kedip-kedipnya. Animasi
        /// geser gaya push iOS tidak dipilih: halaman baru berada di
        /// webview yang sama, jadi menggeser snapshot hanya
        /// memperlihatkan halaman baru yang diam (bukan masuk dari
        /// kanan), dan mentransformasi webview berisiko menggeser
        /// navigasi bawah serta mengganggu sentuhan/gesture back.
        private var snapshotOverlay: UIView?
        /// Dibaca TabWebViewManager supaya attach() tidak mengangkat
        /// webview aktif menembus overlay ini.
        var transitionSnapshotView: UIView? { snapshotOverlay }
        private var snapshotTimeout: DispatchWorkItem?
        private var hasLoadedPage = false
        /// Navigasi saat ini sudah commit; sinyal pageReady hanya
        /// diterima sesudah commit supaya sinyal dokumen lama/rantai
        /// redirect tidak melepas snapshot terlalu dini.
        private var transitionCommitted = false
        /// Keadaan header/tema terbaru yang ditahan selama transisi:
        /// header native dan strip tidak boleh berubah warna/keadaan
        /// di tengah navigasi. Diteruskan sekaligus saat snapshot
        /// dilepas, bersamaan halaman baru tampil.
        private var pendingHeaderState: NativeHeaderState?
        private var pendingThemeColor: UIColor?

        // MARK: Scanner native
        var scannerPresented = false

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
             onThemeColor: @escaping (UIColor) -> Void,
             onHeaderState: @escaping (NativeHeaderState) -> Void,
             onTabTap: @escaping (SemogaTab, URL?) -> Void = { _, _ in },
             onTabLinks: @escaping ([SemogaTab: URL]) -> Void = { _ in },
             isActive: @escaping () -> Bool = { true },
             onPageReady: @escaping () -> Void = {}) {
            self.onLoadFailure = onLoadFailure
            self.onLoadSuccess = onLoadSuccess
            self.onThemeColor = onThemeColor
            self.onHeaderState = onHeaderState
            self.onTabTap = onTabTap
            self.onTabLinks = onTabLinks
            self.isActive = isActive
            self.onPageReady = onPageReady
        }

        /// Segarkan halaman di latar belakang di balik snapshot
        /// tampilan lama (dipakai saat kembali ke tab yang basi).
        func refreshWithSnapshot() {
            guard let webView = webView else { return }
            showSnapshotOverlay(of: webView)
            webView.reload()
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

            // Ambil snapshot halaman lama SEKARANG, sebelum petunjuk
            // URL di bawah mengubah header native (yang mengubah
            // tinggi webview dan me-reflow halaman — dulu snapshot
            // diambil di didStartProvisional sesudah itu, jadi posisi
            // dan isinya sudah bergeser: kedip + lompatan).
            // Back/forward tidak diberi transisi buatan: gesture back
            // WKWebView sudah punya animasi snapshot native sendiri,
            // dan snapshot kita akan bertabrakan dengannya. Iframe
            // dan muat pertama juga tidak di-snapshot.
            if navigationAction.targetFrame?.isMainFrame == true {
                switch navigationAction.navigationType {
                case .backForward:
                    removeSnapshotOverlay()
                case .linkActivated, .formSubmitted, .formResubmitted, .reload:
                    // Navigasi fragmen (#anchor) di halaman yang sama
                    // tidak memuat dokumen baru: tidak ada sinyal
                    // pageReady, snapshot hanya akan membekukan layar.
                    let fragmentOnly = webView.url.map {
                        $0.path == url.path && $0.query == url.query &&
                        $0.host == url.host
                    } ?? false
                    if hasLoadedPage, isActive(), !fragmentOnly,
                       scheme == "http" || scheme == "https" {
                        showSnapshotOverlay(of: webView)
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
            if isActive(), navigationAction.targetFrame?.isMainFrame == true {
                let path = url.path.lowercased()
                // Petunjuk ini ditahan selama snapshot transisi
                // tampil (diteruskan saat snapshot dilepas), jadi
                // header native tidak hilang duluan dan menggeser
                // webview di tengah navigasi.
                if path.contains("scanout") || path.contains("mobile_scan") {
                    var state = NativeHeaderState()
                    state.layout = .mobile
                    bufferOrSendHeaderState(state)
                } else if path.contains("login") || path.contains("/auth") {
                    var state = NativeHeaderState()
                    state.layout = .login
                    bufferOrSendHeaderState(state)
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
            // Halaman baru sudah commit; snapshot tetap diam menutupi
            // sampai sinyal pageReady (paint pertama selesai) tiba.
            // Dulu overlay di-crossfade 0,35 detik setelah commit —
            // sering sebelum halaman ter-paint — sehingga yang tampil
            // halaman polos/animasi load webapp: kedip-kedip.
            transitionCommitted = true
        }

        func webView(_ webView: WKWebView,
                     didStartProvisionalNavigation navigation: WKNavigation!) {
            // Rantai redirect: dokumen berikutnya belum commit, jadi
            // sinyal siap-tampil dokumen perantara tidak boleh
            // melepas snapshot halaman tujuan akhir.
            if snapshotOverlay != nil {
                transitionCommitted = false
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasLoadedPage = true
            // Cadangan bila sinyal pageReady tidak kunjung tiba
            // (mis. halaman tanpa DOMContentLoaded yang teramati):
            // muat penuh selesai berarti halaman sudah ter-paint.
            if snapshotOverlay != nil, transitionCommitted {
                releaseSnapshotOverlay()
            }
            onLoadSuccess()
        }

        /// Sinyal pageReady dari bridge JS: paint pertama halaman
        /// baru selesai. Tukar seketika tanpa fade.
        private func handlePageReadyMessage() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.onPageReady()
                if self.snapshotOverlay != nil, self.transitionCommitted {
                    self.releaseSnapshotOverlay()
                }
            }
        }

        // MARK: Snapshot diam antar halaman

        private func showSnapshotOverlay(of webView: WKWebView) {
            removeSnapshotOverlay()
            guard let snapshot = webView.snapshotView(afterScreenUpdates: false),
                  let superview = webView.superview else { return }
            // Persis menutupi area webview: frame sama, TANPA
            // autoresizing. Dulu flexibleWidth/Height membuat gambar
            // snapshot meregang saat header native muncul/hilang dan
            // tinggi webview berubah — lompatan beberapa piksel yang
            // terasa sebagai kedip.
            snapshot.frame = webView.frame
            snapshot.autoresizingMask = []
            snapshot.alpha = 1
            snapshot.isOpaque = true
            // Overlay tidak boleh memblokir sentuhan.
            snapshot.isUserInteractionEnabled = false
            superview.addSubview(snapshot)
            snapshotOverlay = snapshot
            transitionCommitted = false
            // Pengaman: overlay tidak pernah menggantung lebih dari
            // 2,5 detik, misalnya sinyal pageReady tidak tiba dan
            // commit tidak kunjung datang. Pelepasan pengaman juga
            // seketika, tanpa fade.
            let timeout = DispatchWorkItem { [weak self] in
                self?.releaseSnapshotOverlay()
            }
            snapshotTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: timeout)
        }

        /// Lepas snapshot seketika (tanpa crossfade) dan teruskan
        /// keadaan header/tema yang ditahan selama transisi, supaya
        /// header, strip, dan halaman baru berubah dalam satu frame
        /// yang sama.
        private func releaseSnapshotOverlay() {
            snapshotTimeout?.cancel()
            snapshotTimeout = nil
            snapshotOverlay?.removeFromSuperview()
            snapshotOverlay = nil
            transitionCommitted = false
            if let state = pendingHeaderState {
                pendingHeaderState = nil
                onHeaderState(state)
            }
            if let color = pendingThemeColor {
                pendingThemeColor = nil
                onThemeColor(color)
            }
        }

        private func removeSnapshotOverlay() {
            // Sama seperti release: keadaan yang ditahan diteruskan,
            // bukan dibuang — halaman hasil back/forward dari cache
            // mungkin tidak menjalankan ulang bridge header.
            releaseSnapshotOverlay()
        }

        /// Pindah tab: transisi tab lama tidak boleh menutupi tab
        /// yang baru ditampilkan.
        func cancelTransition() {
            releaseSnapshotOverlay()
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            // Navigasi gagal: overlay langsung dibuang supaya layar error tampil.
            removeSnapshotOverlay()
            reportFailure(error)
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!,
                     withError error: Error) {
            removeSnapshotOverlay()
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

        private func handleTabsMessage(_ body: [String: Any]) {
            guard let action = body["action"] as? String else { return }
            if action == "tap",
               let raw = body["tab"] as? String,
               let tab = SemogaTab(rawValue: raw) {
                let href = (body["href"] as? String).flatMap { URL(string: $0) }
                onTabTap(tab, href)
            } else if action == "discover",
                      let links = body["links"] as? [String: Any] {
                var urls: [SemogaTab: URL] = [:]
                for (key, value) in links {
                    if let tab = SemogaTab(rawValue: key),
                       let text = value as? String,
                       let url = URL(string: text) {
                        urls[tab] = url
                    }
                }
                if !urls.isEmpty {
                    onTabLinks(urls)
                }
            }
        }

        private func handleScannerMessage() {
            // Scanner hanya dari tab yang sedang tampil; tab latar
            // yang dipanaskan tidak boleh memunculkan scanner.
            guard isActive() else { return }
            // Scanner sudah tampil: panggilan berikutnya bergabung ke
            // sesi yang sama di bridge JS, jadi di sini cukup abaikan.
            // Dulu keadaan ini memanggil __semogaScanCancel yang
            // me-reject semua promise dan memicu webapp retry membuka
            // kamera lagi — penyebab scanner tampil dua kali.
            guard !scannerPresented else { return }
            guard let top = topViewController() else {
                // Tidak ada tempat menampilkan: batalkan penantian
                // getUserMedia di halaman.
                evaluateScannerJS("window.__semogaScanCancel && window.__semogaScanCancel();")
                return
            }
            scannerPresented = true
            let scanner = NativeScannerViewController()
            // Full-screen sungguhan, diset SEBELUM present. Menyetelnya
            // di viewDidLoad terlambat (presentasi sudah ditentukan
            // sebagai sheet) sehingga UI kamera tidak memenuhi layar.
            scanner.modalPresentationStyle = .fullScreen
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
            // Tanpa animasi (v1.1.3): animasi geser/fade presentasi
            // memperlihatkan webview (termasuk modal scanner web) di
            // sekeliling scanner selama transisi. Layar scanner berlatar
            // hitam opak dan langsung menutup penuh.
            top.present(scanner, animated: false)
        }

        private func evaluateScannerJS(_ script: String) {
            DispatchQueue.main.async { [weak self] in
                self?.webView?.evaluateJavaScript(script, completionHandler: nil)
            }
        }

        private func bufferOrSendHeaderState(_ state: NativeHeaderState) {
            if snapshotOverlay != nil {
                pendingHeaderState = state
            } else {
                onHeaderState(state)
            }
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
            if let color = body["headerColor"] as? [String: Any],
               let r = (color["r"] as? NSNumber)?.doubleValue,
               let g = (color["g"] as? NSNumber)?.doubleValue,
               let b = (color["b"] as? NSNumber)?.doubleValue {
                state.headerColor = UIColor(red: CGFloat(r) / 255,
                                            green: CGFloat(g) / 255,
                                            blue: CGFloat(b) / 255,
                                            alpha: 1)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Selama snapshot transisi tampil, tahan perubahan
                // header: header native tidak boleh muncul/hilang/
                // berubah warna di tengah navigasi.
                if self.snapshotOverlay != nil {
                    self.pendingHeaderState = state
                } else {
                    self.onHeaderState(state)
                }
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
                guard let self = self else { return }
                // Sama untuk warna tema/strip: pertahankan warna
                // terakhir sampai halaman baru siap tampil.
                if self.snapshotOverlay != nil {
                    self.pendingThemeColor = color
                } else {
                    self.onThemeColor(color)
                }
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
            if message.name == "pageReady" {
                handlePageReadyMessage()
                return
            }
            if message.name == "tabs" {
                if let body = message.body as? [String: Any] {
                    handleTabsMessage(body)
                }
                return
            }
            if message.name == "scanner" {
                handleScannerMessage()
                return
            }
            if message.name == "header" {
                if let body = message.body as? [String: Any] {
                    handleHeaderMessage(body)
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

