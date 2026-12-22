import Foundation
import Combine

/// Menyimpan alamat server webapp. Default server online infiapp,
/// bisa diganti ke alamat XAMPP lokal (mis. http://192.168.1.10)
/// kapan saja dari layar pengaturan, tanpa build ulang.
final class AppSettings: ObservableObject {
    static let defaultServerURL = "https://app.infiapp.my.id"

    @Published var serverURLString: String {
        didSet {
            UserDefaults.standard.set(serverURLString, forKey: "serverURL")
        }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: "serverURL")
        self.serverURLString = (saved?.isEmpty == false) ? saved! : Self.defaultServerURL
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
