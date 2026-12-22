import SwiftUI

struct ContentView: View {
    @StateObject private var settings = AppSettings()
    @State private var showSettings = false
    @State private var loadError: String?
    /// Diubah untuk memaksa webview memuat ulang alamat yang sama (tombol Coba Lagi).
    @State private var reloadToken = UUID()

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // Latar netral full-screen, termasuk area status bar/notch di atas
            // webview, supaya tidak ada garis/kontras aneh dan ikon status bar
            // tetap terbaca di mode terang maupun gelap.
            Color(.systemBackground)
                .ignoresSafeArea()

            if let url = settings.serverURL {
                WebView(url: url,
                        onLoadFailure: { error in
                            loadError = error.localizedDescription
                        },
                        onLoadSuccess: {
                            loadError = nil
                        })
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

            // Tombol pengaturan kecil mengambang di pojok kanan bawah.
            // Sengaja kecil dan tembus pandang supaya tidak mengganggu UI webapp.
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                    .padding(9)
                    .background(Color.black.opacity(0.35))
                    .clipShape(Circle())
            }
            .padding(.trailing, 12)
            .padding(.bottom, 12)
            .accessibilityLabel("Pengaturan alamat server")
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(settings: settings) {
                loadError = nil
                reloadToken = UUID()
            }
        }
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
            }
            .navigationTitle("Pengaturan")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Batal") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Simpan") {
                        settings.serverURLString = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave()
                        dismiss()
                    }
                }
            }
            .onAppear { draft = settings.serverURLString }
        }
    }
}
