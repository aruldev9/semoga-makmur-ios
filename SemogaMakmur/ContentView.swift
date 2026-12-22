import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var settings = AppSettings()
    @State private var showSettings = false
    @State private var loadError: String?
    /// Diubah untuk memaksa webview memuat ulang alamat yang sama (tombol Coba Lagi).
    @State private var reloadToken = UUID()
    /// Warna tema halaman webapp (dilaporkan bridge theme-color).
    /// Strip status bar dan latar di belakang webview dicat warna ini
    /// supaya menyatu dengan webapp, tanpa garis pemisah hitam vs navy.
    @State private var themeColor: UIColor?
    /// Keadaan header halaman saat ini (layout utama/mobile/login),
    /// dilaporkan bridge header. Dipertahankan selama navigasi sampai
    /// halaman baru terdeteksi, supaya header native tidak berkedip
    /// muncul-hilang saat pindah halaman layout utama.
    @State private var headerState = NativeHeaderState()
    @StateObject private var webController = WebViewController()
    @Environment(\.colorScheme) private var systemColorScheme

    /// Warna latar efektif. Sebelum halaman termuat: navy gelap mengikuti
    /// dashboard bila sistem gelap, putih bila terang.
    private var effectiveThemeColor: UIColor {
        if let themeColor = themeColor { return themeColor }
        return systemColorScheme == .dark
            ? UIColor(red: 10 / 255, green: 25 / 255, blue: 48 / 255, alpha: 1)
            : .white
    }

    /// Warna strip status bar: bila header native tampil, samakan dengan
    /// warna header web sebenarnya (mis. slate #1E293B di mode gelap)
    /// supaya strip + header native menyatu; selain itu warna tema halaman.
    private var stripColor: UIColor {
        if headerState.showsNativeHeader, let headerColor = headerState.headerColor {
            return headerColor
        }
        return effectiveThemeColor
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
                            themeColor: effectiveThemeColor,
                            onThemeColor: { color in
                                themeColor = color
                            },
                            onHeaderState: { state in
                                headerState = state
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
                        .ignoresSafeArea(.container, edges: [.bottom, .leading, .trailing])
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
