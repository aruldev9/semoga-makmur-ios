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
    /// Keadaan header halaman saat ini (layout utama/mobile/login),
    /// dilaporkan bridge header. Dipertahankan selama navigasi sampai
    /// halaman baru terdeteksi, supaya header native tidak berkedip
    /// muncul-hilang saat pindah halaman layout utama.
    @State private var headerState = NativeHeaderState()
    /// Keadaan navbar bawah halaman saat ini (punya navbar web
    /// atau tidak, daftar menu role yang sedang login, keyboard,
    /// auto-hide scroll), dilaporkan bridge navbar bawah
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
        pageIsDark ?? (systemColorScheme == .dark)
    }

    /// Warna strip status bar + header native + latar webview:
    /// terang = putih #FFFFFF; gelap layout utama = slate #1E293B
    /// (header utama webapp); gelap halaman mobile/login = navy
    /// #0F1D3A (header halaman mobile webapp).
    private var stripColor: UIColor {
        guard isDark else { return .white }
        return headerState.showsNativeHeader
            ? UIColor(red: 0x1E / 255, green: 0x29 / 255, blue: 0x3B / 255, alpha: 1)
            : UIColor(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255, alpha: 1)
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
                            onTapAvatar: { webController.headerTap("avatar") })
                    }

                    WebView(url: url,
                            onLoadFailure: { error in
                                loadError = error.localizedDescription
                            },
                            onLoadSuccess: {
                                loadError = nil
                            },
                            themeColor: stripColor,
                            onThemeColor: { dark in
                                if pageIsDark != dark { pageIsDark = dark }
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
                }

                // Navbar bawah native (v1.1.30, dinamis v1.1.31),
                // cara Shisen iOS: kapsul melayang membulat
                // dibungkus VStack { Spacer(); ... }
                // .ignoresSafeArea(edges: .bottom) sehingga kapsul
                // turun rapat 14pt dari tepi fisik bawah mengikuti
                // lengkungan layar, desainnya desain web, menunya
                // persis navbar role yang sedang login (beda role
                // beda menu). Hanya tampil di halaman yang webapp-nya
                // punya navbar bawah; auto-hide saat scroll ke
                // bawah dan sembunyi saat keyboard/form terbuka,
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
                    .offset(y: bottomBarState.isVisible ? 0 : 110)
                    .opacity(bottomBarState.isVisible ? 1 : 0)
                    .allowsHitTesting(bottomBarState.isVisible)
                    .animation(.easeInOut(duration: 0.25),
                               value: bottomBarState.isVisible)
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
