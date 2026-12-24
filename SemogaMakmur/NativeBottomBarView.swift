import SwiftUI
import UIKit

/// Keadaan navbar bawah halaman webapp saat ini, dilaporkan bridge
/// JS "bottomBar" di WebView.swift (v1.1.30).
///
/// Navbar bawah webapp (Home/Absen/Scan/Dropship/Resi) diganti
/// navbar native ini: kapsul melayang membulat meniru cara Shisen
/// iOS pengguna (floatingRoundedBottomBar dibungkus
/// VStack { Spacer(); ... }.ignoresSafeArea(edges: .bottom),
/// rapat 14pt dari tepi fisik bawah mengikuti lengkungan layar),
/// tetapi desainnya desain web — kapsul putih, ikon + label abu,
/// menu aktif biru. Navbar web disembunyikan bridge dan padding
/// bawah halaman disesuaikan supaya konten tidak tertutup.
///
/// - hasNav: halaman ini punya navbar bawah webapp. Login/PIN/
///   pengaturan server tidak punya, jadi navbar native tidak tampil.
/// - activeLabel: menu aktif menurut URL/halaman saat ini.
/// - keyboardOpen: form/keyboard terbuka -> navbar sembunyi
///   (menggantikan perilaku v1.1.29), muncul lagi sesudahnya.
/// - scrollHidden: sedang scroll ke bawah -> auto-hide; scroll ke
///   atas atau berhenti -> muncul lagi.
struct NativeBottomBarState: Equatable {
    var hasNav: Bool = false
    var activeLabel: String = ""
    var keyboardOpen: Bool = false
    var scrollHidden: Bool = false

    var isVisible: Bool {
        hasNav && !keyboardOpen && !scrollHidden
    }
}

/// Satu menu navbar bawah: label persis seperti webapp, ikon SF
/// Symbols yang paling mirip ikon web-nya.
struct NativeBottomBarItem: Identifiable {
    let label: String
    let icon: String
    let activeIcon: String

    var id: String { label }

    static let all: [NativeBottomBarItem] = [
        NativeBottomBarItem(label: "Home", icon: "house",
                            activeIcon: "house.fill"),
        NativeBottomBarItem(label: "Absen", icon: "clock",
                            activeIcon: "clock.fill"),
        NativeBottomBarItem(label: "Scan", icon: "barcode.viewfinder",
                            activeIcon: "barcode.viewfinder"),
        NativeBottomBarItem(label: "Dropship", icon: "camera",
                            activeIcon: "camera.fill"),
        NativeBottomBarItem(label: "Resi", icon: "printer",
                            activeIcon: "printer.fill")
    ]
}

/// Kapsul navbar bawah native. Ketukan menu diteruskan ke tautan
/// navbar web yang sebenarnya lewat bridge, jadi navigasi webapp
/// (termasuk Scan ke /scanout) tetap yang bekerja.
struct NativeBottomBarView: View {
    let state: NativeBottomBarState
    /// Mode gelap halaman webapp (bridge tema); kapsul mengikuti
    /// tema halaman seperti navbar web.
    let isDark: Bool
    var onTap: (String) -> Void

    /// Kapsul putih di mode terang seperti navbar web; mode gelap
    /// navy #0F1D3A (navbar bawah halaman mobile webapp, v1.1.4).
    private var capsuleColor: Color {
        isDark
            ? Color(red: 0x0F / 255, green: 0x1D / 255, blue: 0x3A / 255)
            : .white
    }

    private var inactiveColor: Color {
        isDark
            ? Color.white.opacity(0.65)
            : Color(red: 100 / 255, green: 116 / 255, blue: 139 / 255)
    }

    /// Biru aktif yang sama dengan indikator menu bawah web
    /// (v1.1.4, #2f7bff).
    private var activeColor: Color {
        Color(red: 0x2F / 255, green: 0x7B / 255, blue: 0xFF / 255)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NativeBottomBarItem.all) { item in
                itemView(item)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 62)
        .background(
            Capsule(style: .continuous)
                .fill(capsuleColor)
                .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.14),
                        radius: 16, x: 0, y: 6)
        )
        .overlay(
            Capsule(style: .continuous)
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
    }

    private func itemView(_ item: NativeBottomBarItem) -> some View {
        let isActive = state.activeLabel
            .caseInsensitiveCompare(item.label) == .orderedSame
        return Button {
            onTap(item.label)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: isActive ? item.activeIcon : item.icon)
                    .font(.system(size: 21, weight: isActive ? .semibold : .regular))
                Text(item.label)
                    .font(.system(size: 11,
                                  weight: isActive ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundColor(isActive ? activeColor : inactiveColor)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}
