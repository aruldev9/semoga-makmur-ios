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
    /// Warna backdrop modal/popup webapp yang sedang terbuka
    /// (v1.1.37), dilaporkan bridge tema. Strip status bar (dan
    /// header native) dicampur warna ini di atas palette halaman
    /// supaya area atas ikut digelapkan backdrop seperti halaman
    /// di belakang modal; nil saat tidak ada modal, strip kembali
    /// ke warna header/tema halaman.
    @State private var modalBackdrop: UIColor?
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
        if headerState.layout == .login {
            base = UIColor(red: 0x01 / 255, green: 0x68 / 255, blue: 0xCF / 255, alpha: 1)
        } else if pageThemePreference == "light" {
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
        // Modal terbuka (v1.1.37): campur backdrop di atas warna
        // dasar, persis seperti backdrop web menggelapkan halaman
        // di belakang modal. Ikon status bar mengikuti luminansi
        // hasil campuran lewat themeColorScheme di bawah.
        guard let backdrop = modalBackdrop else { return base }
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        base.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        backdrop.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        let a = min(max(fa, 0), 1)
        return UIColor(red: fr * a + br * (1 - a),
                       green: fg * a + bg * (1 - a),
                       blue: fb * a + bb * (1 - a),
                       alpha: 1)
    }

    /// Skema warna mengikuti luminansi tema webapp: tema gelap membuat
    /// ikon status bar terang (light content), tema terang sebaliknya.
    /// Mengatur environment colorScheme di root adalah cara SwiftUI
    /// mengendalikan gaya status bar tanpa UIViewController tambahan.
    private var themeColorScheme: ColorScheme {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        stripColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance < 0.5 ? .dark : .light
    }

    var body: some View {
        ZStack {
            // Latar netral full-screen, termasuk area status bar/notch di atas
            // webview, supaya tidak ada garis/kontras aneh dan ikon status bar
            // tetap terbaca di mode terang maupun gelap.
            if headerState.layout == .login {
                VStack(spacing: 0) {
                    Color(red: 0x01 / 255, green: 0x68 / 255, blue: 0xCF / 255)
                    (isDark
                        ? Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255)
                        : Color.white)
                }
                .ignoresSafeArea()
            } else {
                Color(stripColor)
                    .ignoresSafeArea()
            }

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

                    WebView(url: url,
                            onLoadFailure: { error in
                                loadError = error.localizedDescription
                            },
                            onLoadSuccess: {
                                loadError = nil
                            },
                            themeColor: headerState.layout == .login ? .clear : stripColor,
                            interfaceIsDark: webInterfaceIsDark,
                            onThemeColor: { dark, backdrop, header,
                                            preference in
                                // Strip mengikuti backdrop popup
                                // BARENGAN (v1.1.51): alpha backdrop
                                // sudah disampel rapat dari fade web
                                // itu sendiri, jadi diterapkan
                                // seketika tanpa animasi SwiftUI.
                                // Animasi 0,28 detik v1.1.50 justru
                                // membuat strip selalu tertinggal
                                // dan transisi putih ke pudar
                                // terlihat terpisah dari backdrop.
                                withAnimation(nil) {
                                    if pageThemePreference != preference {
                                        pageThemePreference = preference
                                    }
                                    if pageIsDark != dark {
                                        pageIsDark = dark
                                    }
                                    if modalBackdrop != backdrop {
                                        modalBackdrop = backdrop
                                    }
                                    if let header = header,
                                       pageHeaderColor != header {
                                        pageHeaderColor = header
                                    }
                                }
                            },
                            onHeaderState: { state in
                                headerState = state
                            },
                            onBottomBarState: { state in
                                bottomBarState = state
                            },
                            controller: webController)
                        .id(reloadToken)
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
                                webController.bottomBarTap(item)
                            })
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    // Kapsul sembunyi saat keyboard atau scanner terbuka;
                    // saat popup web terbuka, navbar tetap tampil seperti PWA
                    // dan tinggi popup disesuaikan oleh CSS di WebView.swift.
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    // v1.1.102: navbar diam di tempat tanpa animasi geser naik-turun
                    // agar saat buka/tutup kamera scanner terlihat mulus seperti biasa.
                    .opacity(bottomBarState.isVisible ? 1 : 0)
                    .allowsHitTesting(bottomBarState.isVisible)
                }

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

                Section(header: Text("Tentang Aplikasi")) {
                    HStack {
                        Text("Versi Aplikasi iOS")
                        Spacer()
                        let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "-"
                        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
                        Text("v\(ver) (Build \(build))")
                            .foregroundColor(.secondary)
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
