import SwiftUI
import UIKit

/// Keadaan navbar bawah halaman webapp saat ini, dilaporkan bridge
/// JS "bottomBar" di WebView.swift (v1.1.30, dinamis v1.1.31,
/// selector persis + desain web v1.1.32).
///
/// Navbar bawah webapp diganti navbar native ini: kapsul melayang
/// membulat meniru cara Shisen iOS pengguna
/// (floatingRoundedBottomBar dibungkus
/// VStack { Spacer(); ... }.ignoresSafeArea(edges: .bottom),
/// rapat 14pt dari tepi fisik bawah mengikuti lengkungan layar),
/// tetapi desainnya desain web — kapsul putih, ikon + label abu,
/// menu aktif biru. Navbar web disembunyikan bridge dan padding
/// bawah halaman disesuaikan supaya konten tidak tertutup.
///
/// Menunya TIDAK tetap: webapp punya banyak navbar, beda role
/// beda menu yang tampil. Bridge membaca menu yang benar-benar
/// dirender webapp untuk role yang sedang login (label, tautan,
/// urutan, aktif, ikon, badge) dan kapsul menggambar persis
/// daftar itu, berapa pun jumlahnya. Ganti role/halaman dengan
/// navbar berbeda, kapsul ikut berubah.
///
/// - hasNav: halaman ini punya navbar bawah webapp. Login/PIN/
///   pengaturan server tidak punya, jadi navbar native tidak tampil.
/// - items: menu navbar web saat ini, urutan persis DOM webapp.
/// - keyboardOpen: form/keyboard terbuka -> navbar sembunyi
///   (menggantikan perilaku v1.1.29), muncul lagi sesudahnya.
/// Kapsul tetap tampil saat scroll ke bawah/atas (auto-hide
/// scroll dimatikan v1.1.39 atas permintaan pengguna).
/// - scannerOpen: scanner native/web benar-benar terbuka ->
///   kapsul sembunyi; sesudah tutup/X kapsul wajib kembali.
///   Class webapp scanner-active yang tertinggal tanpa sesi
///   aktif tidak pernah mengisi ini (bridge membersihkannya,
///   v1.1.34).
struct NativeBottomBarState: Equatable {
    var hasNav: Bool = false
    var items: [NativeBottomBarItem] = []
    var keyboardOpen: Bool = false
    var scannerOpen: Bool = false

    var isVisible: Bool {
        hasNav && !items.isEmpty && !keyboardOpen && !scannerOpen
    }
}

/// Satu menu navbar bawah persis seperti dirender webapp untuk
/// role yang sedang login: label dan tautan apa adanya, ikon SF
/// Symbol hasil pemetaan bridge dari class ikon webapp/label
/// (generik bila tidak dikenal — menu tidak pernah hilang).
struct NativeBottomBarItem: Identifiable, Equatable {
    let index: Int
    let label: String
    let href: String
    let icon: String
    let activeIcon: String
    let active: Bool
    let badge: String
    /// Atribut data-nav item web (v1.1.59): menu ber-data-nav
    /// (mis. Dropship) handler-nya membuka popup, jadi
    /// ketukannya tetap diteruskan ke klik web aslinya dan
    /// tidak dibypass pool keep-alive.
    var dataNav: String = ""

    var id: String { "\(index)-\(href)-\(label)" }
}

/// Kapsul navbar bawah native. Ketukan menu diteruskan ke tautan
/// navbar web yang sebenarnya lewat bridge, jadi navigasi webapp
/// tetap yang bekerja untuk role apa pun.
struct NativeBottomBarView: View {
    let state: NativeBottomBarState
    /// Mode gelap halaman webapp (bridge tema); kapsul mengikuti
    /// tema halaman seperti navbar web.
    let isDark: Bool
    var onTap: (NativeBottomBarItem) -> Void
    /// Pill aktif besar ala Shisen (v1.1.38): satu pill yang
    /// berpindah antar menu dengan matchedGeometryEffect.
    @Namespace private var pillNamespace
    /// Pill optimistis (v1.1.57): pill berpindah SEGERA saat
    /// menu diketuk, tidak menunggu halaman tujuan selesai
    /// dimuat dan bridge melaporkan menu aktif barunya —
    /// jeda itulah yang membuat pindah menu terasa lambat
    /// dibanding PWA walau halamannya sendiri cepat. Keadaan
    /// webapp tetap yang memutuskan akhir: begitu laporan
    /// menu aktif cocok, optimisme dilepas; bila dalam
    /// 6 detik tidak cocok (mis. Dropship membuka popup,
    /// bukan pindah halaman), pill kembali ke menu aktif
    /// menurut webapp.
    @State private var optimisticIndex: Int?
    @State private var optimisticToken = 0

    private func isActive(_ item: NativeBottomBarItem) -> Bool {
        if let optimisticIndex = optimisticIndex {
            return item.index == optimisticIndex
        }
        return item.active
    }

    // Geometri & warna kapsul persis navbar web (v1.1.74):
    // putih bersih (light) / navy #0F1D3A (dark), teks/ikon
    // #5F6F85 nonaktif & #1977F2 aktif dengan pill #E4EFFF.
    private let capsuleHeight: CGFloat = 64
    private let pillHeight: CGFloat = 50
    private let pillInset: CGFloat = 7
    private let itemSpacing: CGFloat = 2

    private var capsuleColor: Color {
        isDark
            ? Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255)
            : .white
    }

    private var inactiveColor: Color {
        isDark
            ? Color.white.opacity(0.68)
            : Color(red: 0x5F / 255, green: 0x6F / 255, blue: 0x85 / 255)
    }

    private var activeColor: Color {
        isDark
            ? Color(red: 0x60 / 255, green: 0xA5 / 255, blue: 0xFA / 255)
            : Color(red: 0x19 / 255, green: 0x77 / 255, blue: 0xF2 / 255)
    }

    private var activePillColor: Color {
        isDark
            ? Color(red: 0x19 / 255, green: 0x77 / 255,
                    blue: 0xF2 / 255).opacity(0.26)
            : Color(red: 0xE4 / 255, green: 0xEF / 255, blue: 0xFF / 255)
    }

    /// Ukuran ikon/label menyesuaikan jumlah menu dan label
    /// terpanjang role itu, supaya label tidak terpotong.
    private var iconSize: CGFloat {
        switch state.items.count {
        case ...5: return 21
        case 6: return 20
        default: return 18
        }
    }

    private var labelSize: CGFloat {
        let longest = state.items.map { $0.label.count }.max() ?? 0
        if state.items.count >= 7 || longest > 11 { return 9 }
        if state.items.count >= 6 || longest > 8 { return 10 }
        return 11
    }

    var body: some View {
        Group {
            if state.items.count > 7 {
                // Menu sangat banyak: kapsul bisa digeser mendatar,
                // tiap menu lebar tetap supaya label utuh terbaca.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: itemSpacing) {
                        ForEach(state.items) { item in
                            itemView(item).frame(width: 72)
                        }
                    }
                    // Inset tepi kapsul 7 = padding 5 + inset
                    // pill 2 di dalam item terluar.
                    .padding(.horizontal, pillInset - 2)
                }
            } else {
                HStack(spacing: itemSpacing) {
                    ForEach(state.items) { item in
                        itemView(item)
                    }
                }
                .padding(.horizontal, pillInset - 2)
            }
        }
        .frame(height: capsuleHeight)
        .background(
            Capsule(style: .continuous)
                .fill(capsuleColor)
                .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.12),
                        radius: 16, x: 0, y: 6)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                    lineWidth: 0.75)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .animation(.spring(response: 0.30, dampingFraction: 0.80),
                   value: state.items)
        .onChange(of: state.items) { items in
            // Laporan webapp sudah cocok dengan ketukan:
            // optimisme selesai, keadaan asli yang tampil.
            if let optimisticIndex = optimisticIndex,
               items.contains(where: {
                   $0.index == optimisticIndex && $0.active
               }) {
                self.optimisticIndex = nil
            }
        }
    }

    private func itemView(_ item: NativeBottomBarItem) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            optimisticToken += 1
            let token = optimisticToken
            withAnimation(
                .spring(response: 0.28, dampingFraction: 0.82)) {
                optimisticIndex = item.index
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                if optimisticToken == token {
                    withAnimation(
                        .spring(response: 0.28,
                                dampingFraction: 0.82)) {
                        optimisticIndex = nil
                    }
                }
            }
            onTap(item)
        } label: {
            // Ikon (24) + jarak 2 + label (13) = 39, tepat di
            // tengah pill 50 dengan ruang sama atas dan bawah.
            VStack(spacing: 2) {
                WebMatchedNavIcon(
                    item: item,
                    isActive: isActive(item),
                    color: isActive(item) ? activeColor : inactiveColor,
                    size: iconSize)
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if !item.badge.isEmpty {
                            Text(item.badge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.red))
                                .offset(x: 11, y: -5)
                        }
                    }
                Text(item.label)
                    .font(.system(size: labelSize,
                                  weight: isActive(item) ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .frame(height: 13)
            }
            .foregroundColor(isActive(item) ? activeColor : inactiveColor)
            .frame(maxWidth: .infinity)
            .frame(height: pillHeight)
            .background {
                // Pill aktif oval memanjang mengikuti lebar item
                // (v1.1.38, geometri dirapikan v1.1.42): tinggi
                // 50 di kapsul 64 (inset 7 atas-bawah), inset 2
                // di dalam item sehingga inset tepi kapsul 7 dan
                // jarak antar pill 6. Radius 20 (di bawah
                // setengah tinggi) supaya oval memanjang, bukan
                // lingkaran; selisihnya dengan radius kapsul 26
                // sama dengan inset, jadi sudutnya konsentris.
                // Berpindah mulus antar menu.
                if isActive(item) {
                    Capsule(style: .continuous)
                        .fill(activePillColor)
                        .padding(.horizontal, 2)
                        .matchedGeometryEffect(id: "activePill",
                                               in: pillNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.badge.isEmpty
                            ? item.label
                            : "\(item.label), \(item.badge)")
        .accessibilityAddTraits(isActive(item) ? [.isSelected] : [])
    }
}

/// Ikon vektor native SwiftUI yang menyamai persis ikon SVG duotone
/// di navbar web (`dashboard_duotone_icons.php`), dengan fallback
/// SF Symbols monochrome untuk menu lain.
private struct WebMatchedNavIcon: View {
    let item: NativeBottomBarItem
    let isActive: Bool
    let color: Color
    let size: CGFloat

    private var kind: String {
        let label = item.label.lowercased()
        let href = item.href.lowercased()
        if label.contains("home") || label.contains("beranda") || label.contains("dashboard") || href.contains("dashboard") {
            return "home"
        }
        if label.contains("absen") || label.contains("presensi") || href.contains("attendance") {
            return "absen"
        }
        if label.contains("scan") || label.contains("pindai") || href.contains("scanout") {
            return "scan"
        }
        if label.contains("dropship") || label.contains("kamera") || label.contains("foto") || href.contains("dropship") {
            return "camera"
        }
        if label.contains("resi") || label.contains("cetak") || label.contains("print") || href.contains("shopee_resi") {
            return "resi"
        }
        if label.contains("barang") || label.contains("item") || label.contains("produk") || href.contains("item_check") {
            return "barang"
        }
        if label.contains("pos") || label.contains("kasir") || href.contains("/pos") {
            return "pos"
        }
        if label.contains("po") || label.contains("pesan") || href.contains("quotation") {
            return "po"
        }
        if label.contains("kunjungan") || label.contains("visit") || href.contains("sales_visits") {
            return "visits"
        }
        return ""
    }

    var body: some View {
        switch kind {
        case "home":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let house = Path { p in
                    p.move(to: CGPoint(x: 3 * s, y: 10.5 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 3 * s))
                    p.addLine(to: CGPoint(x: 21 * s, y: 10.5 * s))
                    p.addLine(to: CGPoint(x: 21 * s, y: 19.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 19.5 * s, y: 21 * s), control: CGPoint(x: 21 * s, y: 21 * s))
                    p.addLine(to: CGPoint(x: 4.5 * s, y: 21 * s))
                    p.addQuadCurve(to: CGPoint(x: 3 * s, y: 19.5 * s), control: CGPoint(x: 3 * s, y: 21 * s))
                    p.closeSubpath()
                }
                let door = Path(roundedRect: CGRect(x: 9.5 * s, y: 13 * s, width: 5 * s, height: 8 * s), cornerRadius: 1.4 * s)
                let strokeStyle = StrokeStyle(lineWidth: 1.95 * s, lineCap: .round, lineJoin: .round)
                ctx.fill(house, with: .color(color.opacity(isActive ? 0.28 : 0.14)))
                ctx.stroke(house, with: .color(color), style: strokeStyle)
                ctx.fill(door, with: .color(color.opacity(isActive ? 0.35 : 0.16)))
                ctx.stroke(door, with: .color(color), style: strokeStyle)
            }
            .frame(width: size + 2, height: size + 2)
        case "absen":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let circle = Path(ellipseIn: CGRect(x: 3 * s, y: 3 * s, width: 18 * s, height: 18 * s))
                let hand = Path { p in
                    p.move(to: CGPoint(x: 12 * s, y: 7.5 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 12 * s))
                    p.addLine(to: CGPoint(x: 15 * s, y: 14 * s))
                }
                let strokeStyle = StrokeStyle(lineWidth: 1.95 * s, lineCap: .round, lineJoin: .round)
                ctx.fill(circle, with: .color(color.opacity(isActive ? 0.26 : 0.14)))
                ctx.stroke(circle, with: .color(color), style: strokeStyle)
                ctx.stroke(hand, with: .color(color), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round, lineJoin: .round))
            }
            .frame(width: size + 2, height: size + 2)
        case "scan":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let corners = Path { p in
                    p.move(to: CGPoint(x: 4 * s, y: 8.5 * s))
                    p.addLine(to: CGPoint(x: 4 * s, y: 6 * s))
                    p.addQuadCurve(to: CGPoint(x: 6 * s, y: 4 * s), control: CGPoint(x: 4 * s, y: 4 * s))
                    p.addLine(to: CGPoint(x: 8.5 * s, y: 4 * s))

                    p.move(to: CGPoint(x: 15.5 * s, y: 4 * s))
                    p.addLine(to: CGPoint(x: 18 * s, y: 4 * s))
                    p.addQuadCurve(to: CGPoint(x: 20 * s, y: 6 * s), control: CGPoint(x: 20 * s, y: 4 * s))
                    p.addLine(to: CGPoint(x: 20 * s, y: 8.5 * s))

                    p.move(to: CGPoint(x: 20 * s, y: 15.5 * s))
                    p.addLine(to: CGPoint(x: 20 * s, y: 18 * s))
                    p.addQuadCurve(to: CGPoint(x: 18 * s, y: 20 * s), control: CGPoint(x: 20 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 15.5 * s, y: 20 * s))

                    p.move(to: CGPoint(x: 8.5 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 6 * s, y: 20 * s))
                    p.addQuadCurve(to: CGPoint(x: 4 * s, y: 18 * s), control: CGPoint(x: 4 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 4 * s, y: 15.5 * s))

                    p.move(to: CGPoint(x: 5.5 * s, y: 12 * s))
                    p.addLine(to: CGPoint(x: 18.5 * s, y: 12 * s))
                }
                ctx.stroke(corners, with: .color(color), style: StrokeStyle(lineWidth: 2.05 * s, lineCap: .round, lineJoin: .round))
                let rects = [
                    CGRect(x: 7.5 * s, y: 7.5 * s, width: 3 * s, height: 2.2 * s),
                    CGRect(x: 13.5 * s, y: 7.5 * s, width: 3 * s, height: 2.2 * s),
                    CGRect(x: 7.5 * s, y: 14.3 * s, width: 3 * s, height: 2.2 * s),
                    CGRect(x: 13.5 * s, y: 14.3 * s, width: 3 * s, height: 2.2 * s)
                ]
                for rect in rects {
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 0.6 * s), with: .color(color))
                }
            }
            .frame(width: size + 2, height: size + 2)
        case "camera":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let body = Path { p in
                    p.move(to: CGPoint(x: 4 * s, y: 8.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 6 * s, y: 6.5 * s), control: CGPoint(x: 4 * s, y: 6.5 * s))
                    p.addLine(to: CGPoint(x: 8 * s, y: 6.5 * s))
                    p.addLine(to: CGPoint(x: 9.5 * s, y: 4.5 * s))
                    p.addLine(to: CGPoint(x: 14.5 * s, y: 4.5 * s))
                    p.addLine(to: CGPoint(x: 16 * s, y: 6.5 * s))
                    p.addLine(to: CGPoint(x: 18 * s, y: 6.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 20 * s, y: 8.5 * s), control: CGPoint(x: 20 * s, y: 6.5 * s))
                    p.addLine(to: CGPoint(x: 20 * s, y: 18 * s))
                    p.addQuadCurve(to: CGPoint(x: 18 * s, y: 20 * s), control: CGPoint(x: 20 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 6 * s, y: 20 * s))
                    p.addQuadCurve(to: CGPoint(x: 4 * s, y: 18 * s), control: CGPoint(x: 4 * s, y: 20 * s))
                    p.closeSubpath()
                }
                let lens = Path(ellipseIn: CGRect(x: 8.8 * s, y: 9.8 * s, width: 6.4 * s, height: 6.4 * s))
                let strokeStyle = StrokeStyle(lineWidth: 1.95 * s, lineCap: .round, lineJoin: .round)
                ctx.fill(body, with: .color(color.opacity(isActive ? 0.26 : 0.14)))
                ctx.stroke(body, with: .color(color), style: strokeStyle)
                ctx.fill(lens, with: .color(color.opacity(isActive ? 0.28 : 0.14)))
                ctx.stroke(lens, with: .color(color), style: strokeStyle)
            }
            .frame(width: size + 2, height: size + 2)
        case "resi":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let body = Path(roundedRect: CGRect(x: 3 * s, y: 8.3 * s, width: 18 * s, height: 8.5 * s), cornerRadius: 2.0 * s)
                let topPaper = Path(roundedRect: CGRect(x: 7 * s, y: 3.5 * s, width: 10 * s, height: 4.8 * s), cornerRadius: 1.0 * s)
                let botPaper = Path(roundedRect: CGRect(x: 7 * s, y: 13.5 * s, width: 10 * s, height: 7 * s), cornerRadius: 1.4 * s)
                let dot = Path(ellipseIn: CGRect(x: 16.5 * s, y: 10.2 * s, width: 2 * s, height: 2 * s))
                let strokeStyle = StrokeStyle(lineWidth: 1.9 * s, lineCap: .round, lineJoin: .round)
                ctx.fill(body, with: .color(color.opacity(isActive ? 0.22 : 0.12)))
                ctx.stroke(body, with: .color(color), style: strokeStyle)
                ctx.stroke(topPaper, with: .color(color), style: strokeStyle)
                ctx.fill(botPaper, with: .color(color.opacity(isActive ? 0.26 : 0.12)))
                ctx.stroke(botPaper, with: .color(color), style: strokeStyle)
                ctx.fill(dot, with: .color(color))
            }
            .frame(width: size + 2, height: size + 2)
        default:
            Image(systemName: isActive
                  ? (item.activeIcon.isEmpty ? item.icon : item.activeIcon)
                  : item.icon)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: size, weight: isActive ? .semibold : .medium))
        }
    }
}
