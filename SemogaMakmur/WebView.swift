import SwiftUI
import WebKit
import UIKit

/// Cangkang WKWebView full-screen. UI webapp CodeIgniter ditampilkan
/// apa adanya — tidak ada yang dibangun ulang di sisi native.
struct WebView: UIViewRepresentable {
    let url: URL
    /// Dipanggil saat halaman utama gagal dimuat (server mati, alamat salah, dsb).
    var onLoadFailure: (Error) -> Void
    /// Dipanggil saat halaman berhasil dimuat, untuk menyembunyikan layar error.
    var onLoadSuccess: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoadFailure: onLoadFailure, onLoadSuccess: onLoadSuccess)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Cookie & sesi login persisten antar buka-tutup aplikasi.
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Izinkan video inline (kalau webapp memakainya) tanpa memaksa fullscreen.
        config.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // Geser dari tepi kiri untuk kembali, seperti Safari.
        webView.allowsBackForwardNavigationGestures = true
        // User agent dibiarkan default WKWebView supaya tampilan mobile
        // webapp persis sama seperti di browser.
        // Pull-to-refresh sengaja TIDAK diaktifkan: mengganggu POS.
        context.coordinator.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // Muat ulang hanya bila alamat server berubah (dari layar pengaturan).
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            uiView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        weak var webView: WKWebView?
        var loadedURL: URL?
        private let onLoadFailure: (Error) -> Void
        private let onLoadSuccess: () -> Void

        init(onLoadFailure: @escaping (Error) -> Void,
             onLoadSuccess: @escaping () -> Void) {
            self.onLoadFailure = onLoadFailure
            self.onLoadSuccess = onLoadSuccess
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoadSuccess()
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            reportFailure(error)
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!,
                     withError error: Error) {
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

        private func present(_ alert: UIAlertController, fallback: @escaping () -> Void) {
            guard let root = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })?.rootViewController else {
                fallback()
                return
            }
            var top = root
            while let presented = top.presentedViewController {
                top = presented
            }
            top.present(alert, animated: true)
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
    }
}
