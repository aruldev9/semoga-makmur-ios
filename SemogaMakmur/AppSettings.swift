import Foundation
import Combine

/// Menyimpan alamat server webapp. Default server online infiapp,
/// bisa diganti ke alamat XAMPP lokal (mis. http://192.168.1.10).
///
/// Pengaturan alamat hanya ditampilkan saat aplikasi pertama kali
/// dibuka. Setelah disimpan, tombol pengaturan disembunyikan;
/// jalan keluar tersembunyi: tekan lama 3 detik di pojok kiri atas,
/// atau tombol "Ubah Alamat Server" di layar error.
final class AppSettings: ObservableObject {
    static let defaultServerURL = "https://app.infiapp.my.id"

    private static let serverURLKey = "serverURL"
    private static let configuredKey = "serverConfigured"

    @Published var serverURLString: String {
        didSet {
            UserDefaults.standard.set(serverURLString, forKey: Self.serverURLKey)
        }
    }

    /// True bila alamat server sudah pernah diatur. Selama false,
    /// aplikasi menampilkan layar pengaturan pertama kali dan belum
    /// membuka webapp.
    @Published private(set) var hasConfiguredServer: Bool

    init() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: Self.serverURLKey)
        let hasSavedAddress = (saved?.isEmpty == false)
        self.serverURLString = hasSavedAddress ? saved! : Self.defaultServerURL

        // Migrasi pengguna lama: alamat yang sudah pernah disimpan
        // eksplisit di versi sebelumnya (saat masih ada tombol gerigi)
        // dianggap sudah diatur, jadi tidak diminta atur ulang.
        if defaults.bool(forKey: Self.configuredKey) || hasSavedAddress {
            self.hasConfiguredServer = true
            defaults.set(true, forKey: Self.configuredKey)
        } else {
            self.hasConfiguredServer = false
        }
    }

    /// Tandai alamat server sudah diatur (dipanggil saat pengguna
    /// menyimpan dari layar pengaturan pertama kali maupun berikutnya).
    func markConfigured() {
        hasConfiguredServer = true
        UserDefaults.standard.set(true, forKey: Self.configuredKey)
    }

    /// URL yang sudah dinormalisasi: tanpa spasi, dan bila pengguna
    /// mengetik tanpa skema (mis. "192.168.1.10"), ditambah http://
    /// karena server lokal XAMPP umumnya http.
    var serverURL: URL? {
        var text = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = Self.defaultServerURL }
        if !text.contains("://") {
            text = "http://" + text
        }
        return URL(string: text)
    }
}
