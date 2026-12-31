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

    // Geometri & warna kapsul persis CSS web (mobile-app.css + code_css.php):
    // tinggi 68, radius 34 (Capsule), margin samping 14, bawah 16, padding dalam 10.
    private let capsuleHeight: CGFloat = 68
    private let pillHeight: CGFloat = 58
    private let itemSpacing: CGFloat = 2

    private var capsuleColor: Color {
        isDark
            ? Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255)
            : .white
    }

    private var borderColor: Color {
        isDark
            ? Color(red: 0x94 / 255, green: 0xA3 / 255, blue: 0xB8 / 255).opacity(0.16)
            : Color(red: 0x0F / 255, green: 0x17 / 255, blue: 0x2A / 255).opacity(0.06)
    }

    private var inactiveColor: Color {
        isDark
            ? Color(red: 0x94 / 255, green: 0xA3 / 255, blue: 0xB8 / 255)
            : Color(red: 0x64 / 255, green: 0x74 / 255, blue: 0x8B / 255)
    }

    private var activeColor: Color {
        isDark
            ? Color(red: 0x60 / 255, green: 0xA5 / 255, blue: 0xFA / 255)
            : Color(red: 0x19 / 255, green: 0x77 / 255, blue: 0xF2 / 255)
    }

    private var activePillColor: Color {
        isDark
            ? Color(red: 0x19 / 255, green: 0x77 / 255,
                    blue: 0xF2 / 255).opacity(0.24)
            : Color(red: 0xE4 / 255, green: 0xEF / 255, blue: 0xFF / 255)
    }

    /// Ukuran ikon/label menyesuaikan persis web (25pt ikon, 13pt label untuk <=5 menu).
    private var iconSize: CGFloat {
        switch state.items.count {
        case ...5: return 25
        case 6: return 22
        default: return 20
        }
    }

    private var labelSize: CGFloat {
        let longest = state.items.map { $0.label.count }.max() ?? 0
        if state.items.count >= 7 || longest > 12 { return 11.5 }
        if state.items.count >= 6 || longest > 9 { return 12 }
        return 12.5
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
                    .padding(.horizontal, 10)
                }
            } else {
                HStack(spacing: itemSpacing) {
                    ForEach(state.items) { item in
                        itemView(item)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .frame(height: capsuleHeight)
        .background(
            Capsule(style: .continuous)
                .fill(capsuleColor)
                .shadow(color: isDark
                        ? Color.black.opacity(0.35)
                        : Color(red: 0x0F / 255, green: 0x17 / 255, blue: 0x2A / 255).opacity(0.08),
                        radius: isDark ? 12 : 28, x: 0, y: isDark ? -2 : 8)
                .shadow(color: isDark
                        ? Color.clear
                        : Color(red: 0x0F / 255, green: 0x17 / 255, blue: 0x2A / 255).opacity(0.04),
                        radius: 8, x: 0, y: 2)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 16)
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
                    isDark: isDark,
                    size: iconSize)
                    .frame(width: 56, height: 32)
                    .background {
                        if isActive(item) {
                            Capsule(style: .continuous)
                                .fill(activePillColor)
                                .matchedGeometryEffect(id: "activePill",
                                                       in: pillNamespace)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if !item.badge.isEmpty {
                            Text(item.badge)
                                .font(.wmsFont(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.red))
                                .offset(x: -6, y: 1)
                        }
                    }
                Text(item.label)
                    .font(.wmsFont(size: labelSize,
                                   weight: isActive(item) ? .bold : .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .allowsTightening(true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(isActive(item) ? activeColor : inactiveColor)
            .frame(maxWidth: .infinity)
            .frame(height: pillHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.badge.isEmpty
                            ? item.label
                            : "\(item.label), \(item.badge)")
        .accessibilityAddTraits(isActive(item) ? [.isSelected] : [])
    }
}

/// Ikon vektor native SwiftUI yang menyamai persis ikon SOLID TWO-TONE
/// BRImo-style di navbar web (`dashboard_duotone_icons.php` mode default).
private struct WebMatchedNavIcon: View {
    let item: NativeBottomBarItem
    let isActive: Bool
    let isDark: Bool
    let size: CGFloat

    private var primary: Color {
        if isActive {
            return isDark
                ? Color(red: 0x60 / 255, green: 0xA5 / 255, blue: 0xFA / 255)
                : Color(red: 0x0D / 255, green: 0x52 / 255, blue: 0xC9 / 255)
        }
        return isDark
            ? Color.white.opacity(0.68)
            : Color(red: 0x5F / 255, green: 0x6F / 255, blue: 0x85 / 255)
    }

    private var accent: Color {
        if isActive {
            return isDark
                ? Color(red: 0x93 / 255, green: 0xC5 / 255, blue: 0xFD / 255)
                : Color(red: 0x8E / 255, green: 0xC5 / 255, blue: 0xFF / 255)
        }
        return isDark
            ? Color.white.opacity(0.28)
            : Color(red: 0xA8 / 255, green: 0xB5 / 255, blue: 0xC7 / 255)
    }

    private var cut: Color {
        isDark
            ? Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255)
            : .white
    }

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
        if label.contains("profil") || label.contains("profile") || label.contains("akun") || href.contains("users/profile") {
            return "profile"
        }
        if label.contains("penawaran") || href.contains("quotation") {
            return "quotation"
        }
        if label.contains("kunjungan") || label.contains("visit") || href.contains("sales_visits") {
            return "visits"
        }
        if label.contains("barang") || label.contains("item") || href.contains("customer_item_check") {
            return "items"
        }
        if label == "pos" || label.contains("kasir") || href.hasSuffix("/pos") || href.contains("/pos?") {
            return "pos"
        }
        if label.contains("penjualan") || label.contains("jual") || href.hasSuffix("/sales") || href.contains("/sales?") {
            return "sales"
        }
        if label.contains("tagihan") || label.contains("piutang") || href.contains("customer_due") {
            return "tagihan"
        }
        if label.contains("rekap") || href.contains("shopee_rekap") {
            return "rekap"
        }
        return ""
    }

    var body: some View {
        switch kind {
        case "home":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let house = Path { p in
                    p.move(to: CGPoint(x: 12 * s, y: 3 * s))
                    p.addLine(to: CGPoint(x: 3 * s, y: 10.2 * s))
                    p.addLine(to: CGPoint(x: 3 * s, y: 19.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 4.5 * s, y: 21 * s), control: CGPoint(x: 3 * s, y: 21 * s))
                    p.addLine(to: CGPoint(x: 19.5 * s, y: 21 * s))
                    p.addQuadCurve(to: CGPoint(x: 21 * s, y: 19.5 * s), control: CGPoint(x: 21 * s, y: 21 * s))
                    p.addLine(to: CGPoint(x: 21 * s, y: 10.2 * s))
                    p.closeSubpath()
                }
                let door = Path { p in
                    p.move(to: CGPoint(x: 9.5 * s, y: 21 * s))
                    p.addLine(to: CGPoint(x: 9.5 * s, y: 14.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 11 * s, y: 13 * s), control: CGPoint(x: 9.5 * s, y: 13 * s))
                    p.addLine(to: CGPoint(x: 13 * s, y: 13 * s))
                    p.addQuadCurve(to: CGPoint(x: 14.5 * s, y: 14.5 * s), control: CGPoint(x: 14.5 * s, y: 13 * s))
                    p.addLine(to: CGPoint(x: 14.5 * s, y: 21 * s))
                    p.closeSubpath()
                }
                ctx.fill(house, with: .color(primary))
                ctx.fill(door, with: .color(accent))
            }
            .frame(width: size + 2, height: size + 2)
        case "absen":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let outer = Path(ellipseIn: CGRect(x: 3 * s, y: 3 * s, width: 18 * s, height: 18 * s))
                let rightHalf = Path { p in
                    p.move(to: CGPoint(x: 12 * s, y: 3 * s))
                    p.addArc(center: CGPoint(x: 12 * s, y: 12 * s), radius: 9 * s, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                    p.closeSubpath()
                }
                let inner = Path(ellipseIn: CGRect(x: 6 * s, y: 6 * s, width: 12 * s, height: 12 * s))
                let hand = Path { p in
                    p.move(to: CGPoint(x: 12 * s, y: 8 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 12 * s))
                    p.addLine(to: CGPoint(x: 15 * s, y: 13.8 * s))
                }
                ctx.fill(outer, with: .color(accent))
                ctx.fill(rightHalf, with: .color(primary))
                ctx.fill(inner, with: .color(primary))
                ctx.stroke(hand, with: .color(cut), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round, lineJoin: .round))
            }
            .frame(width: size + 2, height: size + 2)
        case "scan":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let innerSq = Path(roundedRect: CGRect(x: 6.5 * s, y: 6.5 * s, width: 11 * s, height: 11 * s), cornerRadius: 2.5 * s)
                let corners = Path { p in
                    p.move(to: CGPoint(x: 3.5 * s, y: 8.5 * s))
                    p.addLine(to: CGPoint(x: 3.5 * s, y: 6 * s))
                    p.addQuadCurve(to: CGPoint(x: 6 * s, y: 3.5 * s), control: CGPoint(x: 3.5 * s, y: 3.5 * s))
                    p.addLine(to: CGPoint(x: 8.5 * s, y: 3.5 * s))

                    p.move(to: CGPoint(x: 15.5 * s, y: 3.5 * s))
                    p.addLine(to: CGPoint(x: 18 * s, y: 3.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 20.5 * s, y: 6 * s), control: CGPoint(x: 20.5 * s, y: 3.5 * s))
                    p.addLine(to: CGPoint(x: 20.5 * s, y: 8.5 * s))

                    p.move(to: CGPoint(x: 20.5 * s, y: 15.5 * s))
                    p.addLine(to: CGPoint(x: 20.5 * s, y: 18 * s))
                    p.addQuadCurve(to: CGPoint(x: 18 * s, y: 20.5 * s), control: CGPoint(x: 20.5 * s, y: 20.5 * s))
                    p.addLine(to: CGPoint(x: 15.5 * s, y: 20.5 * s))

                    p.move(to: CGPoint(x: 8.5 * s, y: 20.5 * s))
                    p.addLine(to: CGPoint(x: 6 * s, y: 20.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 3.5 * s, y: 18 * s), control: CGPoint(x: 3.5 * s, y: 20.5 * s))
                    p.addLine(to: CGPoint(x: 3.5 * s, y: 15.5 * s))
                }
                let bar = Path(roundedRect: CGRect(x: 5.5 * s, y: 11 * s, width: 13 * s, height: 2 * s), cornerRadius: 1.0 * s)
                ctx.fill(innerSq, with: .color(accent))
                ctx.stroke(corners, with: .color(primary), style: StrokeStyle(lineWidth: 2.3 * s, lineCap: .round))
                ctx.fill(bar, with: .color(primary))
            }
            .frame(width: size + 2, height: size + 2)
        case "camera":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let body = Path { p in
                    p.move(to: CGPoint(x: 4 * s, y: 8.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 6.5 * s, y: 6 * s), control: CGPoint(x: 4 * s, y: 6 * s))
                    p.addLine(to: CGPoint(x: 8.2 * s, y: 6 * s))
                    p.addLine(to: CGPoint(x: 9.6 * s, y: 4 * s))
                    p.addLine(to: CGPoint(x: 14.4 * s, y: 4 * s))
                    p.addLine(to: CGPoint(x: 15.8 * s, y: 6 * s))
                    p.addLine(to: CGPoint(x: 17.5 * s, y: 6 * s))
                    p.addQuadCurve(to: CGPoint(x: 20 * s, y: 8.5 * s), control: CGPoint(x: 20 * s, y: 6 * s))
                    p.addLine(to: CGPoint(x: 20 * s, y: 17.5 * s))
                    p.addQuadCurve(to: CGPoint(x: 17.5 * s, y: 20 * s), control: CGPoint(x: 20 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 6.5 * s, y: 20 * s))
                    p.addQuadCurve(to: CGPoint(x: 4 * s, y: 17.5 * s), control: CGPoint(x: 4 * s, y: 20 * s))
                    p.closeSubpath()
                }
                let outerLens = Path(ellipseIn: CGRect(x: 8 * s, y: 9 * s, width: 8 * s, height: 8 * s))
                let innerLens = Path(ellipseIn: CGRect(x: 10.2 * s, y: 11.2 * s, width: 3.6 * s, height: 3.6 * s))
                let dot = Path(ellipseIn: CGRect(x: 16 * s, y: 8 * s, width: 2 * s, height: 2 * s))
                ctx.fill(body, with: .color(primary))
                ctx.fill(outerLens, with: .color(accent))
                ctx.fill(innerLens, with: .color(primary))
                ctx.fill(dot, with: .color(accent))
            }
            .frame(width: size + 2, height: size + 2)
        case "resi":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let topPaper = Path(roundedRect: CGRect(x: 6.5 * s, y: 3.5 * s, width: 11 * s, height: 5.5 * s), cornerRadius: 1.2 * s)
                let body = Path(roundedRect: CGRect(x: 3 * s, y: 8 * s, width: 18 * s, height: 9 * s), cornerRadius: 2.8 * s)
                let botPaper = Path(roundedRect: CGRect(x: 6.5 * s, y: 13.5 * s, width: 11 * s, height: 7 * s), cornerRadius: 1.5 * s)
                let slit = Path(roundedRect: CGRect(x: 8.5 * s, y: 16 * s, width: 7 * s, height: 1.6 * s), cornerRadius: 0.8 * s)
                ctx.fill(topPaper, with: .color(accent))
                ctx.fill(body, with: .color(primary))
                ctx.fill(botPaper, with: .color(accent))
                ctx.fill(slit, with: .color(primary))
            }
            .frame(width: size + 2, height: size + 2)
        case "profile":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let outer = Path(ellipseIn: CGRect(x: 2.5 * s, y: 2.5 * s, width: 19 * s, height: 19 * s))
                let head = Path(ellipseIn: CGRect(x: 8.7 * s, y: 6.1 * s, width: 6.6 * s, height: 6.6 * s))
                let shoulders = Path { p in
                    p.move(to: CGPoint(x: 6.4 * s, y: 18.2 * s))
                    p.addCurve(to: CGPoint(x: 12 * s, y: 14 * s), control1: CGPoint(x: 7.4 * s, y: 15.3 * s), control2: CGPoint(x: 9.5 * s, y: 14 * s))
                    p.addCurve(to: CGPoint(x: 17.6 * s, y: 18.2 * s), control1: CGPoint(x: 14.5 * s, y: 14 * s), control2: CGPoint(x: 16.6 * s, y: 15.3 * s))
                    p.addCurve(to: CGPoint(x: 12 * s, y: 20.4 * s), control1: CGPoint(x: 16.1 * s, y: 19.6 * s), control2: CGPoint(x: 14.2 * s, y: 20.4 * s))
                    p.addCurve(to: CGPoint(x: 6.4 * s, y: 18.2 * s), control1: CGPoint(x: 9.8 * s, y: 20.4 * s), control2: CGPoint(x: 7.9 * s, y: 19.6 * s))
                    p.closeSubpath()
                }
                ctx.fill(outer, with: .color(accent))
                ctx.fill(head, with: .color(primary))
                ctx.fill(shoulders, with: .color(primary))
            }
            .frame(width: size + 2, height: size + 2)
        case "items":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let topFace = Path { p in
                    p.move(to: CGPoint(x: 12 * s, y: 3 * s))
                    p.addLine(to: CGPoint(x: 20.2 * s, y: 7.5 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 12 * s))
                    p.addLine(to: CGPoint(x: 3.8 * s, y: 7.5 * s))
                    p.closeSubpath()
                }
                let leftFace = Path { p in
                    p.move(to: CGPoint(x: 3.8 * s, y: 7.5 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 12 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 21 * s))
                    p.addLine(to: CGPoint(x: 3.8 * s, y: 16.5 * s))
                    p.closeSubpath()
                }
                let rightFace = Path { p in
                    p.move(to: CGPoint(x: 20.2 * s, y: 7.5 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 12 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 21 * s))
                    p.addLine(to: CGPoint(x: 20.2 * s, y: 16.5 * s))
                    p.closeSubpath()
                }
                ctx.fill(topFace, with: .color(accent))
                ctx.fill(leftFace, with: .color(primary))
                ctx.fill(rightFace, with: .color(primary.opacity(0.78)))
            }
            .frame(width: size + 2, height: size + 2)
        case "visits":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let pin = Path { p in
                    p.move(to: CGPoint(x: 12 * s, y: 21.2 * s))
                    p.addCurve(to: CGPoint(x: 19 * s, y: 9.8 * s), control1: CGPoint(x: 12 * s, y: 21.2 * s), control2: CGPoint(x: 19 * s, y: 15.2 * s))
                    p.addCurve(to: CGPoint(x: 12 * s, y: 2.8 * s), control1: CGPoint(x: 19 * s, y: 5.93 * s), control2: CGPoint(x: 15.87 * s, y: 2.8 * s))
                    p.addCurve(to: CGPoint(x: 5 * s, y: 9.8 * s), control1: CGPoint(x: 8.13 * s, y: 2.8 * s), control2: CGPoint(x: 5 * s, y: 5.93 * s))
                    p.addCurve(to: CGPoint(x: 12 * s, y: 21.2 * s), control1: CGPoint(x: 5 * s, y: 15.2 * s), control2: CGPoint(x: 12 * s, y: 21.2 * s))
                    p.closeSubpath()
                }
                let hole = Path(ellipseIn: CGRect(x: 8.6 * s, y: 6.4 * s, width: 6.8 * s, height: 6.8 * s))
                ctx.fill(pin, with: .color(primary))
                ctx.fill(hole, with: .color(accent))
            }
            .frame(width: size + 2, height: size + 2)
        case "pos":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let body = Path(roundedRect: CGRect(x: 4.5 * s, y: 3 * s, width: 15 * s, height: 18 * s), cornerRadius: 3.2 * s)
                let screen = Path(roundedRect: CGRect(x: 7.5 * s, y: 6 * s, width: 9 * s, height: 4 * s), cornerRadius: 1.2 * s)
                ctx.fill(body, with: .color(primary))
                ctx.fill(screen, with: .color(accent))
                let cols: [CGFloat] = [8.5, 12.0, 15.5]
                let rows: [CGFloat] = [13.2, 16.8]
                for r in rows {
                    for (idx, c) in cols.enumerated() {
                        let dot = Path(ellipseIn: CGRect(x: (c - 1.25) * s, y: (r - 1.25) * s, width: 2.5 * s, height: 2.5 * s))
                        ctx.fill(dot, with: .color(idx == 2 ? accent : cut))
                    }
                }
            }
            .frame(width: size + 2, height: size + 2)
        case "sales":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let receipt = Path { p in
                    p.move(to: CGPoint(x: 5 * s, y: 5.2 * s))
                    p.addQuadCurve(to: CGPoint(x: 7 * s, y: 3 * s), control: CGPoint(x: 5 * s, y: 3 * s))
                    p.addLine(to: CGPoint(x: 17 * s, y: 3 * s))
                    p.addQuadCurve(to: CGPoint(x: 19 * s, y: 5.2 * s), control: CGPoint(x: 19 * s, y: 3 * s))
                    p.addLine(to: CGPoint(x: 19 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 16.2 * s, y: 18.2 * s))
                    p.addLine(to: CGPoint(x: 13.5 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 12 * s, y: 18.8 * s))
                    p.addLine(to: CGPoint(x: 10.5 * s, y: 20 * s))
                    p.addLine(to: CGPoint(x: 7.8 * s, y: 18.2 * s))
                    p.addLine(to: CGPoint(x: 5 * s, y: 20 * s))
                    p.closeSubpath()
                }
                let l1 = Path(roundedRect: CGRect(x: 8 * s, y: 7.5 * s, width: 8 * s, height: 2 * s), cornerRadius: 1 * s)
                let l2 = Path(roundedRect: CGRect(x: 8 * s, y: 11.5 * s, width: 5.5 * s, height: 2 * s), cornerRadius: 1 * s)
                let l3 = Path(roundedRect: CGRect(x: 8 * s, y: 15 * s, width: 3.5 * s, height: 1.8 * s), cornerRadius: 0.9 * s)
                ctx.fill(receipt, with: .color(primary))
                ctx.fill(l1, with: .color(accent))
                ctx.fill(l2, with: .color(cut))
                ctx.fill(l3, with: .color(accent))
            }
            .frame(width: size + 2, height: size + 2)
        case "quotation":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let doc = Path(roundedRect: CGRect(x: 5 * s, y: 3.5 * s, width: 14 * s, height: 17 * s), cornerRadius: 2.5 * s)
                let l1 = Path(roundedRect: CGRect(x: 8.5 * s, y: 7.5 * s, width: 7 * s, height: 2 * s), cornerRadius: 1 * s)
                let l2 = Path(roundedRect: CGRect(x: 8.5 * s, y: 11.5 * s, width: 7 * s, height: 2 * s), cornerRadius: 1 * s)
                let l3 = Path(roundedRect: CGRect(x: 8.5 * s, y: 15.5 * s, width: 4.5 * s, height: 2 * s), cornerRadius: 1 * s)
                ctx.fill(doc, with: .color(primary))
                ctx.fill(l1, with: .color(accent))
                ctx.fill(l2, with: .color(cut))
                ctx.fill(l3, with: .color(accent))
            }
            .frame(width: size + 2, height: size + 2)
        case "tagihan":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let doc = Path(roundedRect: CGRect(x: 4.5 * s, y: 3 * s, width: 13.5 * s, height: 17.5 * s), cornerRadius: 2.6 * s)
                let header = Path(roundedRect: CGRect(x: 7.2 * s, y: 6.2 * s, width: 8 * s, height: 2.2 * s), cornerRadius: 1 * s)
                let line1 = Path(roundedRect: CGRect(x: 7.2 * s, y: 10.6 * s, width: 6.2 * s, height: 1.9 * s), cornerRadius: 0.9 * s)
                let line2 = Path(roundedRect: CGRect(x: 7.2 * s, y: 14.4 * s, width: 4.4 * s, height: 1.9 * s), cornerRadius: 0.9 * s)
                let badgeBg = Path(ellipseIn: CGRect(x: 13.2 * s, y: 13.2 * s, width: 7.8 * s, height: 7.8 * s))
                let badgeCheck = Path { p in
                    p.move(to: CGPoint(x: 15.4 * s, y: 17.1 * s))
                    p.addLine(to: CGPoint(x: 16.7 * s, y: 18.4 * s))
                    p.addLine(to: CGPoint(x: 19.0 * s, y: 15.8 * s))
                }
                ctx.fill(doc, with: .color(primary))
                ctx.fill(header, with: .color(accent))
                ctx.fill(line1, with: .color(cut))
                ctx.fill(line2, with: .color(cut))
                ctx.fill(badgeBg, with: .color(accent))
                ctx.stroke(badgeCheck, with: .color(primary), style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round, lineJoin: .round))
            }
            .frame(width: size + 2, height: size + 2)
        case "rekap":
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height) / 24.0
                let board = Path(roundedRect: CGRect(x: 4 * s, y: 4 * s, width: 16 * s, height: 17 * s), cornerRadius: 3 * s)
                let clip = Path(roundedRect: CGRect(x: 7 * s, y: 2.2 * s, width: 10 * s, height: 4 * s), cornerRadius: 1.5 * s)
                let l1 = Path(roundedRect: CGRect(x: 7.5 * s, y: 9 * s, width: 9 * s, height: 2 * s), cornerRadius: 1 * s)
                let l2 = Path(roundedRect: CGRect(x: 7.5 * s, y: 13 * s, width: 6 * s, height: 2 * s), cornerRadius: 1 * s)
                let dot = Path(ellipseIn: CGRect(x: 14.4 * s, y: 12.6 * s, width: 2.8 * s, height: 2.8 * s))
                ctx.fill(board, with: .color(accent))
                ctx.fill(clip, with: .color(primary))
                ctx.fill(l1, with: .color(primary))
                ctx.fill(l2, with: .color(primary))
                ctx.fill(dot, with: .color(primary))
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

extension Font {
    /// Font aplikasi mengikuti font sistem web (Manrope), dengan fallback aman ke SF Pro.
    static func wmsFont(size: CGFloat, weight: Font.Weight = .medium) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black:
            name = "Manrope-Bold"
        case .semibold:
            name = "Manrope-SemiBold"
        default:
            name = "Manrope-Medium"
        }
        if UIFont(name: name, size: size) != nil {
            return .custom(name, size: size)
        }
        return .system(size: size, weight: weight)
    }
}
