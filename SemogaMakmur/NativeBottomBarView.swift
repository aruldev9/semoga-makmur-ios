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

    /// Desain persis navbar web (mobile-app.css): kapsul putih
    /// radius 30; mode gelap navy #0F1D3A.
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
                    HStack(spacing: 0) {
                        ForEach(state.items) { item in
                            itemView(item).frame(width: 68)
                        }
                    }
                    .padding(.horizontal, 8)
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(state.items) { item in
                        itemView(item)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(height: 62)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(capsuleColor)
                .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.14),
                        radius: 16, x: 0, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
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
    }

    private func itemView(_ item: NativeBottomBarItem) -> some View {
        Button {
            onTap(item)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.active
                      ? (item.activeIcon.isEmpty ? item.icon
                                                 : item.activeIcon)
                      : item.icon)
                    .font(.system(size: iconSize,
                                  weight: item.active ? .semibold
                                                      : .regular))
                    .frame(height: 28)
                    .overlay(alignment: .topTrailing) {
                        if !item.badge.isEmpty {
                            Text(item.badge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.red))
                                .offset(x: 12, y: -6)
                        }
                    }
                Text(item.label)
                    .font(.system(size: labelSize,
                                  weight: item.active ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
            }
            .foregroundColor(item.active ? activeColor : inactiveColor)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background {
                // Pill aktif besar membulat memenuhi tinggi kapsul
                // (oval lebar di belakang ikon+label, gaya Shisen
                // pengguna v1.1.38), berpindah mulus antar menu.
                if item.active {
                    Capsule(style: .continuous)
                        .fill(activePillColor)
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
        .accessibilityAddTraits(item.active ? [.isSelected] : [])
    }
}
