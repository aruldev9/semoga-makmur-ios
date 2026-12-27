import SwiftUI
import UIKit

/// Keadaan header halaman webapp saat ini, dilaporkan bridge JS
/// "header" di WebView.swift.
///
/// - main: halaman layout utama (dashboard dll) yang punya header atas
///   AdminLTE (brand + lonceng + avatar). Header web disembunyikan dan
///   diganti header native ini, jadi tidak kedip saat pindah halaman.
/// - mobile: halaman mobile khusus (scanout, picking mobile_scan, dsb)
///   yang punya header sendiri berisi tombol aksi halaman itu. Header
///   native disembunyikan, header web tampil apa adanya.
/// - login: halaman login, tidak ada header apa pun.
/// - unknown: belum terdeteksi (halaman pertama sedang dimuat).
/// Satu tombol aksi header mobile yang diganti native
/// (v1.1.50): ikon SF Symbol hasil pemetaan bridge JS dari
/// ikon web, ketukan diteruskan ke elemen web aslinya.
struct NativeHeaderAction: Equatable, Identifiable {
    var id: String
    var icon: String
    var label: String
    var badge: Bool = false
}

struct NativeHeaderState: Equatable {
    enum Layout: String, Equatable {
        case unknown
        case main
        /// Header mobile sederhana (judul + kembali/menu +
        /// aksi ikon yang dikenali) diganti native (v1.1.50).
        case mobileNative
        case mobile
        case login
    }

    var layout: Layout = .unknown
    var title: String = "SEMOGA MAKMUR PART"
    var subtitle: String = "WMS • Enterprise Resource Planning"
    var avatarURL: URL?
    var userName: String?
    var bellHasIndicator: Bool = false
    /// Judul/subjudul halaman mobile (layout mobileNative).
    var pageTitle: String = ""
    var pageSubtitle: String = ""
    /// Aksi kiri header mobile: "back"/"menu"/"" (tanpa aksi).
    var leadingAction: String = ""
    var leadingActionId: String = ""
    /// Aksi kanan header mobile (bell/avatar/plus/dll).
    var trailingActions: [NativeHeaderAction] = []

    var showsNativeHeader: Bool {
        layout == .main || layout == .mobileNative
    }

    var avatarInitial: String {
        let name = (userName ?? "").trimmingCharacters(in: .whitespaces)
        if let first = name.first { return String(first).uppercased() }
        return "S"
    }
}

/// Header native pengganti header web di halaman layout utama.
/// Diam di tempat saat navigasi (inilah inti anti-kedipnya); yang
/// berganti hanya webview di bawahnya. Ketukan lonceng/avatar/logo
/// diteruskan ke elemen web yang bersangkutan lewat bridge, jadi
/// dropdown notifikasi dan menu profil webapp tetap berfungsi.
struct NativeHeaderView: View {
    let state: NativeHeaderState
    /// Warna latar dari palette tetap aplikasi (v1.1.4): putih di mode
    /// terang, slate #1E293B di mode gelap layout utama.
    let backgroundColor: UIColor
    var onTapBrand: () -> Void
    var onTapBell: () -> Void
    var onTapAvatar: () -> Void
    /// Ketukan aksi header mobile diteruskan ke elemen web
    /// aslinya menurut id aksi dari bridge JS (v1.1.50).
    var onTapAction: (String) -> Void = { _ in }

    private var isDarkBackground: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        backgroundColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) < 0.5
    }

    private var primaryTextColor: Color {
        isDarkBackground ? .white : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255)
    }

    private var secondaryTextColor: Color {
        isDarkBackground
            ? Color.white.opacity(0.65)
            : Color(red: 100 / 255, green: 116 / 255, blue: 139 / 255)
    }

    var body: some View {
        Group {
            if state.layout == .mobileNative {
                mobileHeader
            } else {
                mainHeader
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .frame(maxWidth: .infinity)
        .background(Color(backgroundColor))
        // Tanpa garis bawah agar header menyatu (seamless blend)
        // dengan latar belakang halaman (v1.1.110).
        // Transisi antar halaman mulus (v1.1.50): judul/aksi
        // berganti dengan fade singkat, warna latar mengikuti
        // animasi strip di ContentView, tidak kedip/patah.
        .animation(.easeInOut(duration: 0.25), value: state)
        .animation(.easeInOut(duration: 0.28), value: backgroundColor)
    }

    private var circleButtonFill: Color {
        isDarkBackground
            ? Color.white.opacity(0.08)
            : Color.white
    }

    private var circleButtonStroke: Color {
        isDarkBackground
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.06)
    }

    private var circleButtonShadow: Color {
        isDarkBackground
            ? Color.black.opacity(0.28)
            : Color.black.opacity(0.06)
    }

    @ViewBuilder
    private func headerCircleButton<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: 38, height: 38)
            .background(
                Circle()
                    .fill(circleButtonFill)
                    .overlay(Circle().stroke(circleButtonStroke, lineWidth: 0.75))
                    .shadow(color: circleButtonShadow, radius: 6, x: 0, y: 2)
            )
            .contentShape(Circle())
    }

    /// Header mobile native: kembali/menu kiri, judul +
    /// subjudul mengikuti web, aksi kanan (bell/avatar/plus/
    /// dll) persis urutan web. Desain sama web: latar strip,
    /// teks utama, garis bawah tipis.
    private static let tapHaptic = UIImpactFeedbackGenerator(style: .light)

    private func triggerTapHaptic() {
        Self.tapHaptic.impactOccurred()
        Self.tapHaptic.prepare()
    }

    private var mobileHeader: some View {
        HStack(spacing: 6) {
            if !state.leadingAction.isEmpty {
                Button {
                    triggerTapHaptic()
                    onTapAction(state.leadingActionId)
                } label: {
                    headerCircleButton {
                        Image(systemName: state.leadingAction == "back"
                              ? "chevron.left" : "line.3.horizontal")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(primaryTextColor)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.leadingAction == "back"
                                    ? "Kembali" : "Menu")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(state.pageTitle.isEmpty ? state.title : state.pageTitle)
                    .font(.wmsFont(size: 17, weight: .bold))
                    .foregroundColor(primaryTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !state.pageSubtitle.isEmpty {
                    Text(state.pageSubtitle)
                        .font(.wmsFont(size: 12, weight: .medium))
                        .foregroundColor(secondaryTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .id(state.pageTitle + "|" + state.pageSubtitle)
            .transition(.opacity)
            Spacer(minLength: 8)
            ForEach(state.trailingActions) { action in
                Button {
                    triggerTapHaptic()
                    onTapAction(action.id)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        if action.icon == "avatar" {
                            avatarView.frame(width: 38, height: 38)
                        } else {
                            headerCircleButton {
                                Image(systemName: action.icon)
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundColor(primaryTextColor)
                            }
                        }
                        if action.badge {
                            Circle()
                                .fill(Color(red: 25 / 255, green: 119 / 255, blue: 242 / 255))
                                .frame(width: 9, height: 9)
                                .overlay(Circle().stroke(circleButtonFill, lineWidth: 1.5))
                                .offset(x: -1, y: 1)
                        }
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.label)
            }
        }
    }

    private var mainHeader: some View {
        HStack(spacing: 10) {
            Button {
                triggerTapHaptic()
                onTapBrand()
            } label: {
                HStack(spacing: 10) {
                    Image("StoreLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 40, height: 40)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.title)
                            .font(.wmsFont(size: 15, weight: .bold))
                            .foregroundColor(primaryTextColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(state.subtitle)
                            .font(.wmsFont(size: 11, weight: .medium))
                            .foregroundColor(secondaryTextColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.title)

            Spacer(minLength: 8)

            Button {
                triggerTapHaptic()
                onTapBell()
            } label: {
                ZStack(alignment: .topTrailing) {
                    headerCircleButton {
                        Image(systemName: "bell")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(primaryTextColor)
                    }
                    if state.bellHasIndicator {
                        Circle()
                            .fill(Color(red: 25 / 255, green: 119 / 255, blue: 242 / 255))
                            .frame(width: 9, height: 9)
                            .overlay(
                                Circle().stroke(circleButtonFill, lineWidth: 1.5)
                            )
                            .offset(x: -1, y: 1)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Notifikasi")

            Button {
                triggerTapHaptic()
                onTapAvatar()
            } label: {
                avatarView
                    .frame(width: 38, height: 38)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Profil")
        }
    }

    @ViewBuilder
    private var avatarView: some View {
        if let avatarURL = state.avatarURL {
            AsyncImage(url: avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    avatarFallback
                }
            }
            .clipShape(Circle())
        } else {
            avatarFallback
        }
    }

    private var avatarFallback: some View {
        ZStack {
            Circle()
                .fill(Color(red: 37 / 255, green: 99 / 255, blue: 235 / 255))
            Text(state.avatarInitial)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
        }
    }
}
