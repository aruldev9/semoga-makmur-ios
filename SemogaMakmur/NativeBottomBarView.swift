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

    // Geometri kapsul/pill (v1.1.42, koreksi pengguna): pill
    // aktif oval MEMANJANG mengikuti lebar item, bukan lingkaran,
    // dan ujung kapsul tidak membulat penuh. Kapsul tinggi 64
    // radius 26, pill tinggi 50 radius 20 — keduanya di bawah
    // setengah tinggi, selisih radius 6 = inset pill 7 yang sama
    // di semua sisi kapsul, jadi sudut pill tetap konsentris
    // dengan sudut kapsul. Jarak antar pill juga 6pt (spacing
    // item 2 + inset pill 2 di tiap sisi item).
    private let capsuleHeight: CGFloat = 64
    private let capsuleRadius: CGFloat = 26
    private let pillHeight: CGFloat = 50
    private let pillRadius: CGFloat = 20
    private let pillInset: CGFloat = 7
    private let itemSpacing: CGFloat = 2

    /// Desain persis navbar web (mobile-app.css): kapsul putih;
    /// mode gelap navy #0F1D3A.
    private var capsuleColor: Color {
        isDark
            ? Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255)
            : .white
    }

    /// Teks/ikon nonaktif web: #5F6F85.
    private var inactiveColor: Color {
        isDark
            ? Color.white.opacity(0.65)
            : Color(red: 0x5F / 255, green: 0x6F / 255, blue: 0x85 / 255)
    }

    /// Teks/ikon aktif web: #1977F2, dengan pill besar biru muda
    /// #E4EFFF di belakang ikon+label item aktif (gaya Shisen).
    private var activeColor: Color {
        Color(red: 0x19 / 255, green: 0x77 / 255, blue: 0xF2 / 255)
    }

    private var activePillColor: Color {
        isDark
            ? Color(red: 0x19 / 255, green: 0x77 / 255,
                    blue: 0xF2 / 255).opacity(0.28)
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
            // Radius 26 di kapsul 64: ujung membulat rapi tapi
            // tidak membulat penuh seperti setengah lingkaran.
            RoundedRectangle(cornerRadius: capsuleRadius,
                             style: .continuous)
                .fill(capsuleColor)
                .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.14),
                        radius: 16, x: 0, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: capsuleRadius,
                             style: .continuous)
                .stroke(isDark ? Color.white.opacity(0.10)
                               : Color.black.opacity(0.06),
                        lineWidth: 0.5)
        )
        .padding(.horizontal, 16)
        // Rapat 14pt dari tepi fisik bawah layar mengikuti
        // lengkungan layar iPhone (cara Shisen): pembungkusnya di
        // ContentView memakai ignoresSafeArea(edges: .bottom),
        // jadi padding ini dihitung dari tepi fisik, bukan safe area.
        .padding(.bottom, 14)
        .animation(.spring(response: 0.35, dampingFraction: 0.85),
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
                Image(systemName: isActive(item)
                      ? (item.activeIcon.isEmpty ? item.icon
                                                 : item.activeIcon)
                      : item.icon)
                    .font(.system(size: iconSize,
                                  weight: isActive(item) ? .semibold
                                                      : .regular))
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
                    RoundedRectangle(cornerRadius: pillRadius,
                                     style: .continuous)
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
