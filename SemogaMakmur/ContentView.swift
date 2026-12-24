import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var settings = AppSettings()
    @State private var showSettings = false
    @State private var loadError: String?
    /// Diubah untuk memaksa webview memuat ulang alamat yang sama (tombol Coba Lagi).
    @State private var reloadToken = UUID()
    /// Mode gelap halaman webapp (dilaporkan bridge tema; hanya mode,
    /// bukan warna persis). Warna header/strip diambil dari palette
    /// tetap di bawah supaya stabil dan tidak berubah-ubah di tengah
    /// navigasi (v1.1.4). Nil sebelum halaman pertama terdeteksi:
    /// ikuti mode sistem.
    @State private var pageIsDark: Bool?
    /// Preferensi tema pilihan pengguna di webapp (v1.1.43):
    /// "light"/"dark" manual, "auto" mengikuti sistem, nil
    /// belum diketahui. Native hanya mengikuti pilihan ini.
    @State private var pageThemePreference: String?
    /// Lapisan pudar native di atas strip + header native
    /// (v1.1.55, cara lain sesudah sampling warna backdrop dari
    /// JS v1.1.37-1.1.54 tetap terasa patah): bridge tema hanya
    /// melaporkan popup BUKA/TUTUP beserta warna+alpha target
    /// backdrop sekali per perubahan keadaan, lalu overlay
    /// hitam tembus pandang ini dianimasikan SwiftUI sendiri
    /// 60fps seirama fade popup web. Tidak ada lagi warna
    /// strip yang diganti per frame dari JS.
    @State private var modalOverlayColor = UIColor.black
    @State private var modalOverlayOpacity: Double = 0
    @State private var modalIsOpen = false
    /// Warna header halaman terukur dari bridge tema (v1.1.41).
    /// Strip atas memakai warna persis ini; palette tetap hanya
    /// cadangan sebelum halaman pertama terdeteksi.
    @State private var pageHeaderColor: UIColor?
    /// Keadaan header halaman saat ini (layout utama/mobile/login),
    /// dilaporkan bridge header. Dipertahankan selama navigasi sampai
    /// halaman baru terdeteksi, supaya header native tidak berkedip
    /// muncul-hilang saat pindah halaman layout utama.
    @State private var headerState = NativeHeaderState()
    /// Keadaan navbar bawah halaman saat ini (punya navbar web
    /// atau tidak, daftar menu role yang sedang login, keyboard,
    /// scanner terbuka), dilaporkan bridge navbar bawah
    /// (v1.1.30, dinamis v1.1.31). Dipertahankan
    /// selama navigasi sampai halaman baru terdeteksi supaya
    /// kapsul native tidak berkedip muncul-hilang pindah menu;
    /// menuju login/PIN disembunyikan lebih awal dari petunjuk URL.
    @State private var bottomBarState = NativeBottomBarState()
    @StateObject private var webController = WebViewController()
    /// Pool keep-alive ala Shisen (v1.1.59): satu webview per
    /// menu navbar dipertahankan hidup, pindah menu menukar
    /// halaman yang sudah jadi seketika, data di-refresh di
    /// latar belakang sesudah tampil.
    @StateObject private var pagePool = WebPagePool()
    @Environment(\.colorScheme) private var systemColorScheme

    /// Palette tetap hasil inspeksi webapp (v1.1.4). Aplikasi tidak lagi
    /// mengejar warna persis tiap halaman — itu yang membuat warna
    /// header/strip berubah-ubah dan terasa aneh. Warna hanya berganti
    /// saat mode terang/gelap atau jenis layout benar-benar berganti.
    private var isDark: Bool {
        if pageThemePreference == "light" { return false }
        if pageThemePreference == "dark" { return true }
        return pageIsDark ?? (systemColorScheme == .dark)
    }

    /// Skema yang dilihat webview: manual light/dark dari
    /// webapp selalu menang atas sistem; auto/tidak diketahui
    /// mengikuti sistem iPhone. Inilah satu-satunya jalur
    /// native memengaruhi prefers-color-scheme, dan arahnya
    /// mengikuti pilihan pengguna — mode light tidak bisa
    /// berbalik gelap oleh deteksi strip/header native.
    private var webInterfaceIsDark: Bool {
        if pageThemePreference == "light" { return false }
        if pageThemePreference == "dark" { return true }
        return systemColorScheme == .dark
    }

    /// Warna strip status bar + header native + latar webview:
    /// terang = putih #FFFFFF; gelap layout utama = slate #1E293B
    /// (header utama webapp); gelap halaman mobile/login = navy
    /// #0F1D3A (header halaman mobile webapp).
    /// Warna header terukur hanya dipakai bila masuk akal
    /// untuk mode saat ini (v1.1.44): di mode gelap, biru
    /// terang mencolok dari card/modal-header bukan warna
    /// header halaman (navy/slate gelap) dan ditolak supaya
    /// strip persis header; di mode terang warna gelap/
    /// jenuh juga ditolak.
    private static func isPlausibleHeaderColor(_ color: UIColor,
                                               isDark: Bool) -> Bool {
        var r: CGFloat = 0, g: CGFloat = 0
        var b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        let saturation = max(r, g, b) - min(r, g, b)
        if isDark {
            return luminance < 0.32 && saturation < 0.45
        }
        return luminance > 0.55 && saturation < 0.35
    }

    private var stripColor: UIColor {
        let base: UIColor
        if pageThemePreference == "light" {
            // Mode light manual: strip tidak ikut gelap walau
            // header terukur sempat gelap dari halaman lama.
            if let pageHeaderColor = pageHeaderColor {
                var r: CGFloat = 0, g: CGFloat = 0
                var b: CGFloat = 0, a: CGFloat = 0
                pageHeaderColor.getRed(&r, green: &g, blue: &b,
                                       alpha: &a)
                base = (0.299 * r + 0.587 * g + 0.114 * b) < 0.5
                    ? .white : pageHeaderColor
            } else {
                base = .white
            }
        } else if let pageHeaderColor = pageHeaderColor,
                  Self.isPlausibleHeaderColor(pageHeaderColor,
                                              isDark: isDark) {
            base = pageHeaderColor
        } else if !isDark {
            base = .white
        } else {
            base = headerState.showsNativeHeader
                ? UIColor(red: 0x1E / 255, green: 0x29 / 255, blue: 0x3B / 255, alpha: 1)
                : UIColor(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255, alpha: 1)
        }
        // Snap warna terukur ke palette (v1.1.58): putih
        // nyaris-putih antar halaman (mis. #F8FAFC vs #FFFFFF)
        // dan navy nyaris-sama membuat strip/header terlihat
        // berubah warna tiap pindah menu. Warna dekat palette
        // dipatok persis palette; hanya warna tengah yang
        // benar-benar beda yang dipakai apa adanya.
        var sr: CGFloat = 0, sg: CGFloat = 0
        var sb: CGFloat = 0, sa: CGFloat = 0
        base.getRed(&sr, green: &sg, blue: &sb, alpha: &sa)
        let snappedLuminance = 0.299 * sr + 0.587 * sg + 0.114 * sb
        if !isDark && snappedLuminance > 0.92 {
            return .white
        }
        if isDark && snappedLuminance < 0.16 {
            return headerState.showsNativeHeader
                ? UIColor(red: 0x1E / 255, green: 0x29 / 255,
                          blue: 0x3B / 255, alpha: 1)
                : UIColor(red: 0x0F / 255, green: 0x1D / 255,
                          blue: 0x3A / 255, alpha: 1)
        }
        // Popup terbuka tidak lagi mengubah warna strip ini:
        // pudarnya digambar lapisan overlay native di atas
        // strip+header (v1.1.55), dianimasikan SwiftUI.
        return base
    }

    /// Skema warna mengikuti luminansi tema webapp: tema gelap membuat
    /// ikon status bar terang (light content), tema terang sebaliknya.
    /// Mengatur environment colorScheme di root adalah cara SwiftUI
    /// mengendalikan gaya status bar tanpa UIViewController tambahan.
    private var themeColorScheme: ColorScheme {
        // Ikon status bar mengikuti luminansi strip SESUDAH
        // overlay pudar native (v1.1.55): campuran dihitung
        // hanya untuk memilih ikon terang/gelap, bukan untuk
        // mewarnai strip per frame.
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        stripColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        modalOverlayColor.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        let o = CGFloat(min(max(modalOverlayOpacity, 0), 1))
        let luminance = 0.299 * (fr * o + r * (1 - o)) +
            0.587 * (fg * o + g * (1 - o)) +
            0.114 * (fb * o + b * (1 - o))
        return luminance < 0.5 ? .dark : .light
    }

    var body: some View {
        ZStack {
            // Latar netral full-screen, termasuk area status bar/notch di atas
            // webview, supaya tidak ada garis/kontras aneh dan ikon status bar
            // tetap terbaca di mode terang maupun gelap.
            Color(stripColor)
                .ignoresSafeArea()

            if settings.hasConfiguredServer, let url = settings.serverURL {
                VStack(spacing: 0) {
                    // Header native hanya di halaman layout utama; diam
                    // saat navigasi, yang berganti webview di bawahnya.
                    // Halaman mobile khusus (scanout/picking) dan login
                    // memakai header web-nya sendiri.
                    if headerState.showsNativeHeader && loadError == nil {
                        NativeHeaderView(
                            state: headerState,
                            backgroundColor: stripColor,
                            onTapBrand: { webController.headerTap("brand") },
                            onTapBell: { webController.headerTap("bell") },
                            onTapAvatar: { webController.headerTap("avatar") },
                            onTapAction: { id in
                                webController.headerTap("action:" + id)
                            })
                            .transition(.identity)
                    }

                    // Pool keep-alive (v1.1.59): semua halaman
                    // menu yang sudah dibuka tetap hidup di
                    // tumpukan ini dengan frame yang sama
                    // persis; yang aktif opacity 1, sisanya
                    // opacity 0 tanpa sentuhan. Menukar menu
                    // tidak memicu layout/repaint/muat ulang,
                    // jadi seketika dan tanpa putih/kedip
                    // seperti tab Shisen.
                    ZStack {
                        ForEach(pagePool.pages) { page in
                            PooledWebPageView(
                                page: page,
                                themeColor: stripColor,
                                interfaceIsDark: webInterfaceIsDark,
                                isActive: page.id == pagePool.activeID)
                                .opacity(page.id == pagePool.activeID
                                         ? 1 : 0)
                                .allowsHitTesting(
                                    page.id == pagePool.activeID)
                                .accessibilityHidden(
                                    page.id != pagePool.activeID)
                                .zIndex(page.id == pagePool.activeID
                                        ? 1 : 0)
                                .frame(maxWidth: .infinity,
                                       maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    .animation(nil, value: pagePool.activeID)
                    .onAppear {
                        wirePagePool(url: url)
                    }
                    .onChange(of: webInterfaceIsDark) { dark in
                        pagePool.updateAppearance(
                            themeColor: stripColor,
                            interfaceIsDark: dark)
                    }
                    .onChange(of: reloadToken) { _ in
                        // Coba Lagi / ganti server: pool
                        // direset, halaman awal dimuat ulang.
                        pagePool.updateAppearance(
                            themeColor: stripColor,
                            interfaceIsDark: webInterfaceIsDark)
                        pagePool.reset(url: url)
                    }
                        // Webview menghormati safe area ATAS saja: header webapp
                        // mulai di bawah notch/status bar (webapp ternyata tidak
                        // memakai env(safe-area-inset-top), jadi full-screen
                        // membuat header nabrak notch). Sisi lain tetap
                        // full-screen, dan contentInsetAdjustmentBehavior tetap
                        // .never di WebView.swift, jadi tidak ada inset ganda
                        // yang membuat navbar loncat/kedip.
                        // Pengecualian login/PIN (v1.1.26): halaman itu
                        // full-screen seperti PWA. Di PWA viewport-nya
                        // setinggi layar penuh, sedangkan safe area atas
                        // di wrapper memotong tinggi viewport ~59pt di
                        // iPhone 15, sehingga kartu login/PIN yang
                        // dirancang 100vh terasa lebih lebar/zoom dan
                        // rasio layarnya mengecil. Login/PIN tidak punya
                        // header yang bisa nabrak notch (kontennya
                        // di tengah), jadi aman full-screen.
                        .ignoresSafeArea(.container, edges: headerState.layout == .login
                            ? [.top, .bottom, .leading, .trailing]
                            : [.bottom, .leading, .trailing])
                        // Safe area KEYBOARD juga diabaikan (v1.1.36):
                        // WKWebView sudah menangani keyboard sendiri
                        // (visual viewport menyusut, input digeser ke
                        // atas keyboard) seperti Safari. Bila SwiftUI
                        // ikut mengecilkan frame webview setinggi
                        // keyboard, penyusutannya dobel dan sisanya
                        // tampil sebagai area putih kosong lebar di
                        // antara konten dan bilah aksesori keyboard
                        // (laporan Daftar Barang, keyboard terbuka).
                        // Dengan ini konten rapat sampai bilah
                        // aksesori Done bawaan iOS.
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                }

                // Navbar bawah native (v1.1.30, dinamis v1.1.31),
                // cara Shisen iOS: kapsul melayang membulat
                // dibungkus VStack { Spacer(); ... }
                // .ignoresSafeArea(edges: .bottom) sehingga kapsul
                // turun rapat 14pt dari tepi fisik bawah mengikuti
                // lengkungan layar, desainnya desain web, menunya
                // persis navbar role yang sedang login (beda role
                // beda menu). Hanya tampil di halaman yang webapp-nya
                // punya navbar bawah; tetap tampil saat scroll
                // (auto-hide scroll dimatikan v1.1.39), sembunyi
                // hanya saat keyboard/form atau scanner terbuka,
                // muncul lagi sesudahnya (animasi geser turun).
                if bottomBarState.hasNav && loadError == nil {
                    VStack(spacing: 0) {
                        Spacer()
                        NativeBottomBarView(
                            state: bottomBarState,
                            isDark: isDark,
                            onTap: { item in
                                // Pool keep-alive dulu (tukar
                                // halaman seketika); menu popup
                                // ber-data-nav dan menu aktif
                                // tetap klik web aslinya.
                                if !pagePool.activate(item: item) {
                                    webController.bottomBarTap(item)
                                }
                            })
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    // Kapsul sembunyi saat keyboard terbuka; posisinya
                    // tidak boleh ikut terdorong safe area keyboard
                    // supaya animasi kembali sesudah keyboard tutup
                    // tetap dari tepi bawah layar (v1.1.36).
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .offset(y: bottomBarState.isVisible ? 0 : 110)
                    .opacity(bottomBarState.isVisible ? 1 : 0)
                    .allowsHitTesting(bottomBarState.isVisible)
                    .animation(.easeInOut(duration: 0.25),
                               value: bottomBarState.isVisible)
                }

                // Lapisan pudar native (v1.1.55): menutupi strip
                // status bar + header native saja (area webview
                // sudah dipudarkan backdrop web sendiri), tidak
                // menerima sentuhan. Tingginya safe area atas +
                // 58pt header native bila tampil; halaman
                // login/PIN full-screen tidak punya strip,
                // overlay-nya nol. Opacity dianimasikan SwiftUI
                // dari sinyal buka/tutup popup.
                // Selalu dirender (opacity 0 saat tidak ada popup)
                // supaya animasi fade masuk/keluar SwiftUI punya
                // view yang sama untuk diinterpolasi; view yang
                // baru disisipkan/dihapus akan melompat.
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Color(modalOverlayColor)
                            .opacity(modalOverlayOpacity)
                            .frame(height: headerState.layout == .login
                                ? 0
                                : geo.safeAreaInsets.top +
                                    (headerState.showsNativeHeader &&
                                     loadError == nil ? 58 : 0))
                            .offset(y: -geo.safeAreaInsets.top)
                        Spacer(minLength: 0)
                    }
                }
                .allowsHitTesting(false)

                if let loadError = loadError {
                    errorOverlay(message: loadError)
                }
            } else {
                // Pertama kali dibuka: atur alamat server dulu, setelah
                // disimpan langsung masuk webapp dan layar ini tidak
                // muncul lagi.
                SettingsView(settings: settings, isFirstRun: true) {
                    loadError = nil
                    reloadToken = UUID()
                }
            }
        }
        // Jalan keluar tersembunyi untuk ganti server tanpa build ulang:
        // tekan lama 3 detik di pojok kanan bawah, di atas navigasi
        // bawah webapp. Dulu areanya di pojok kiri atas dan ternyata
        // menutupi tombol back halaman mobile (picking) serta tombol
        // kiri atas konten di halaman utama, jadi tombol-tombol itu
        // tidak merespons. Pojok kanan bawah di atas navigasi bawah
        // adalah area yang jarang berisi tombol webapp. Areanya kecil
        // (44x44) dan tidak terlihat; hanya tap biasa di titik itu
        // yang tertelan, selebihnya UI webapp tidak terganggu.
        .overlay(alignment: .bottomTrailing) {
            if settings.hasConfiguredServer {
                Color.clear
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: 3) {
                        showSettings = true
                    }
                    .accessibilityHidden(true)
                    .offset(x: -8, y: -96)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(settings: settings) {
                loadError = nil
                reloadToken = UUID()
            }
        }
        .environment(\.colorScheme, themeColorScheme)
    }


    /// Sambungkan callback pool ke state chrome dan mulai
    /// halaman pertama (v1.1.59). Isi callback sama persis
    /// dengan jalur webview tunggal sebelumnya; pool hanya
    /// meneruskan laporan halaman yang sedang aktif dan
    /// memulihkan cache chrome saat menu ditukar.
    private func wirePagePool(url: URL) {
        pagePool.onLoadFailure = { error in
            loadError = error.localizedDescription
        }
        pagePool.onLoadSuccess = {
            loadError = nil
        }
        pagePool.onThemeColor = { dark, backdrop, header,
                                  preference in
            if pageThemePreference != preference {
                pageThemePreference = preference
            }
            if pageIsDark != dark {
                pageIsDark = dark
            }
            if let header = header,
               pageHeaderColor != header {
                pageHeaderColor = header
            }
            let open = backdrop != nil
            if open, let backdrop = backdrop {
                var r: CGFloat = 0, g: CGFloat = 0
                var b: CGFloat = 0, a: CGFloat = 0
                backdrop.getRed(&r, green: &g,
                                blue: &b, alpha: &a)
                modalOverlayColor = UIColor(
                    red: r, green: g, blue: b,
                    alpha: 1)
                let target = Double(
                    min(max(a, 0.35), 0.65))
                if !modalIsOpen ||
                    abs(modalOverlayOpacity - target) > 0.01 {
                    withAnimation(
                        .easeInOut(duration: 0.30)) {
                        modalOverlayOpacity = target
                    }
                }
            } else if modalIsOpen ||
                        modalOverlayOpacity > 0 {
                withAnimation(
                    .easeInOut(duration: 0.28)) {
                    modalOverlayOpacity = 0
                }
            }
            modalIsOpen = open
        }
        pagePool.onHeaderState = { state in
            if headerState != state {
                headerState = state
            }
        }
        pagePool.onBottomBarState = { state in
            if bottomBarState != state {
                bottomBarState = state
            }
        }
        pagePool.onActiveWebViewChanged = { webView in
            webController.webView = webView
        }
        pagePool.start(url: url,
                       themeColor: stripColor,
                       interfaceIsDark: webInterfaceIsDark)
        webController.webView = pagePool.activePage?.webView
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text("Tidak bisa membuka server")
                .font(.headline)
            Text(settings.serverURLString)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button("Coba Lagi") {
                loadError = nil
                reloadToken = UUID()
            }
            .buttonStyle(.borderedProminent)

            Button("Ubah Alamat Server") {
                showSettings = true
            }
            .buttonStyle(.bordered)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    /// True saat ditampilkan sebagai layar pertama kali: tanpa tombol
    /// Batal, tombol konfirmasinya "Mulai".
    var isFirstRun = false
    var onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Alamat Server"),
                        footer: Text("Contoh online: https://app.infiapp.my.id\nContoh XAMPP lokal: http://192.168.1.10 (HP dan PC server harus satu jaringan WiFi yang sama).")) {
                    TextField("https://app.infiapp.my.id", text: $draft)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }

                Section {
                    Button("Pakai Server Online (infiapp)") {
                        draft = AppSettings.defaultServerURL
                    }
                }

                if !isFirstRun {
                    Section(footer: Text("Layar ini tersembunyi. Untuk membukanya lagi, tekan lama 3 detik di pojok kanan bawah layar, di atas menu bawah.")) {
                        EmptyView()
                    }
                }
            }
            .navigationTitle(isFirstRun ? "Atur Alamat Server" : "Pengaturan")
            .toolbar {
                if !isFirstRun {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Batal") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isFirstRun ? "Mulai" : "Simpan") {
                        let cleaned = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.serverURLString = cleaned.isEmpty
                            ? AppSettings.defaultServerURL
                            : cleaned
                        settings.markConfigured()
                        onSave()
                        dismiss()
                    }
                }
            }
            .onAppear { draft = settings.serverURLString }
        }
        // Layar pertama kali tidak bisa ditutup dengan geser ke bawah;
        // pengguna harus menekan Mulai.
        .interactiveDismissDisabled(isFirstRun)
    }
}
