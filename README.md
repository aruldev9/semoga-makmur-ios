# Semoga Makmur iOS

Aplikasi iOS cangkang (wrapper) untuk webapp CodeIgniter Semoga Makmur.
Isinya hanya WKWebView full-screen yang membuka webapp yang sudah ada
**apa adanya** — UI tidak dibangun ulang sama sekali, kode webapp tidak
disentuh. Semua modul (POS, penjualan, pembelian, laporan, pajak, dsb)
tampil persis seperti di browser.

- Swift + SwiftUI, iOS 17+, tanpa dependensi eksternal.
- Bundle ID: `id.semogamakmur.app`, nama aplikasi: **Semoga Makmur**.
- Cookie/sesi login tersimpan persisten, jadi tidak login ulang tiap buka.
- Link WhatsApp (`wa.me`), `tel:`, dan `mailto:` dibuka di aplikasi luar.
- Geser dari tepi kiri untuk kembali (seperti Safari).
- Pull-to-refresh sengaja tidak ada, supaya tidak mengganggu POS.
- File unduhan (laporan dsb) tersimpan dan terlihat di aplikasi Files,
  folder "Semoga Makmur".
- Izin kamera dan jaringan lokal sudah disiapkan (scan barcode dari
  webapp dan akses server XAMPP di WiFi toko).

## Alamat server

Saat aplikasi pertama kali dibuka, aplikasi meminta mengatur alamat
server (default terisi **https://app.infiapp.my.id**). Isi alamatnya
— misalnya server XAMPP lokal di toko `http://192.168.1.10` atau
`http://192.168.1.10/semogamakmur` — lalu ketuk **Mulai**. Setelah
itu aplikasi langsung membuka webapp dan tidak ada tombol pengaturan
lagi. HP dan PC server harus berada di jaringan WiFi yang sama, dan
saat pertama kali mengakses jaringan lokal iOS akan meminta izin —
pilih **Izinkan**.

Untuk mengganti server di kemudian hari tanpa build ulang: **tekan
lama 3 detik di pojok kanan bawah layar** (di atas menu bawah) untuk
membuka layar pengaturan lagi.

Kalau server tidak bisa dibuka, aplikasi menampilkan layar error
dengan tombol **Coba Lagi** dan **Ubah Alamat Server**.

## Cara build (GitHub Actions)

Proyek ini memakai **XcodeGen**: file `.xcodeproj` tidak disimpan,
melainkan dibuat dari `project.yml` oleh workflow di runner macOS.
Cara ini dipilih karena menulis `project.pbxproj` manual sangat rawan
rusak, sedangkan `project.yml` pendek dan mudah diperiksa.

1. Buat repo GitHub baru (mis. `semoga-makmur-ios`), lalu push isi
   folder ini ke branch `main`.
2. Workflow `.github/workflows/ios.yml` otomatis jalan: memasang
   XcodeGen, membuat proyek Xcode, build unsigned, mengemas
   `SemogaMakmur-unsigned.ipa`, mengunggahnya sebagai artifact, dan
   menerbitkannya sebagai **prerelease** bertag unik
   `v<versi>-build.<nomor>` pada tiap push ke `main`.
3. Push tag `v*` (mis. `v1.0.0`) untuk menerbitkan release biasa.
4. Unduh `.ipa` dari halaman Releases atau tab Actions > artifact.

## Cara pasang di iPhone (Sideloadly)

Aplikasi ini tidak naik ke App Store; dipasang sendiri lewat sideload,
sama seperti Shisen.

1. Di Mac, buka **Sideloadly**, sambungkan iPhone dengan kabel
   (atau WiFi bila sudah diatur).
2. Seret `SemogaMakmur-unsigned.ipa` ke Sideloadly, isi Apple ID,
   klik **Start**, masukkan kata sandi/2FA bila diminta.
3. Di iPhone: **Pengaturan > Umum > VPN & Manajemen Perangkat**,
   percayai profil pengembang Apple ID tersebut.
4. Buka aplikasi **Semoga Makmur**, login seperti biasa.

Catatan Apple ID gratis: aplikasi hasil sideload hanya berlaku
**7 hari**, setelah itu harus di-refresh dengan memasang ulang lewat
Sideloadly (data dan sesi login tidak hilang). Apple ID berbayar
(Apple Developer Program) berlaku 1 tahun.

## Struktur

```
project.yml                     Spesifikasi XcodeGen (target, Info.plist, izin)
SemogaMakmur/
  SemogaMakmurApp.swift         Titik masuk aplikasi
  ContentView.swift             Layar utama, header native, layar error
  WebView.swift                 WKWebView per tab menu + bridge lokasi/scanner/tema/header/tab, transisi halaman
  NativeHeaderView.swift        Header native (logo, lonceng, avatar)
  NativeScannerView.swift       Scanner barcode/QR native (AVFoundation)
  AppSettings.swift             Alamat server (UserDefaults)
  Assets.xcassets/              Ikon aplikasi & warna aksen
.github/workflows/ios.yml       Build unsigned .ipa + prerelease otomatis
```

## Scanner, tema, dan transisi (v1.0.4)

- Menekan **Scan Resi**/**Scanner** di webapp membuka scanner barcode/QR
  native iPhone (bukan kamera web); hasil bacaan otomatis masuk ke kolom
  manual modal scanner dan tombol OK ditekan untuk Anda. Modal kamera
  web tidak pernah ditampilkan; menutup scanner native menutup modal
  web sekalian dan mengembalikan Anda bersih ke halaman.
- Warna strip status bar mengikuti warna tema webapp (mode gelap navy,
  mode terang putih), tanpa garis pemisah.
- Pindah halaman memakai snapshot crossfade, tanpa flash putih.

## Header native (v1.1.0)

- Di halaman layout utama (dashboard dll), header atas digambar
  **native** oleh aplikasi — logo toko, nama toko, lonceng notifikasi,
  dan avatar — dan diam di tempat saat pindah halaman, jadi tidak
  kedip-kedip seperti di browser. Header web aslinya disembunyikan.
- Ketuk lonceng/avatar/logo native diteruskan ke webapp, jadi panel
  notifikasi dan menu profil tetap yang bawaan webapp.
- Halaman mobile khusus (Scanout, picking) dan halaman login tetap
  memakai header web-nya sendiri karena isinya tombol aksi halaman itu.
- Warna header native dan strip status bar mengikuti tema webapp
  (putih di mode terang, slate/navy di mode gelap).
- Tekan lama 3 detik untuk ganti server areanya di pojok kanan bawah,
  di atas menu bawah.

## Perbaikan v1.1.3

- Modal scanner web disembunyikan berlapis selama scanner native aktif
  (CSS blanket + penandaan overlay berciri scanner), termasuk keadaan
  error kamera; class sesi dibersihkan hanya setelah modal web
  benar-benar tertutup, jadi tidak ada modal web yang muncul menutupi
  scanner native. Presentasi scanner native tanpa animasi, latar
  hitam opak full-screen.
- Pindah menu lebih cepat: overlay snapshot transisi dilepas sesaat
  setelah halaman baru commit (tidak menunggu muat penuh), observer
  bridge dirampingkan (header hanya mengamati subtree header, scanner
  hanya selama sesi scan), dan halaman menu bawah di-prefetch ringan
  saat idle.

## Pindah halaman instan (v1.2.0)

- Menu bawah (Home, Absen, Scan, Dropship, Resi) kini berperilaku
  seperti tab aplikasi native: satu webview dipertahankan hidup per
  tab, mengetuk menu lain menukar tampilan seketika tanpa memuat
  ulang dari jaringan. Halaman, posisi scroll, dan keadaan tiap tab
  utuh saat kembali.
- Tab yang belum pernah dibuka dipanaskan satu per satu di latar
  belakang setelah aplikasi idle (jeda antar tab), supaya ketukan
  pertama pun instan. Pemanasan hanya membuka halaman tab, tidak
  memicu aksi apa pun.
- Data tidak basi berkepanjangan: kembali ke tab yang halamannya
  sudah lebih tua dari 60 detik (Scanout 30 detik) menyegarkan
  halaman di latar belakang, kecuali halaman sedang dipakai (modal
  terbuka, form terisi, scanner aktif) — yang sedang diisi tidak
  pernah di-reload paksa.
- Mengunduh semua halaman HTML memang tidak bisa (data live, sesi
  login, dan keamanan per pengguna), jadi rasa "full native"-nya
  diwujudkan dengan webview keep-alive + pemanasan + cache persisten
  bawaan WKWebView. Bug webapp tetap cukup difix sekali di server.

## Transisi anti-kedip (v1.2.1)

- Pindah halaman tidak lagi memakai crossfade snapshot. Snapshot
  halaman lama diam persis di tempat dan opak sampai halaman baru
  benar-benar ter-paint (sinyal dari bridge JS setelah
  DOMContentLoaded + dua frame render + font siap), lalu ditukar
  seketika tanpa fade. Crossfade lama dilepas sebelum paint pertama
  dan mencampur dua halaman berbeda — itulah kedip-kedipnya.
- Header native, strip status bar, dan warna latar tidak berubah di
  tengah navigasi: perubahan keadaan header/tema ditahan selama
  transisi dan diteruskan bersamaan halaman baru tampil. Warna tema
  juga tidak reset ke warna cadangan saat pindah tab.
- Pindah tab menu bawah tetap tukar seketika tanpa animasi; tab yang
  baru pertama dibuka ditutup snapshot tab sebelumnya sampai siap,
  bukan layar kosong. Navigasi back/forward tidak diberi transisi
  buatan (gesture back native WKWebView yang bekerja).
- Modal webapp mengikuti mode gelap: kartu modal (termasuk modal
  custom seperti Antrean Upload Video) jadi navy gelap dengan teks
  terang dan backdrop gelap tanpa blur pudar; mode terang tidak
  berubah. Strip status bar mengikuti warna latar halaman
  sebenarnya, bukan meta theme-color statis putih, jadi tidak putih
  lagi di halaman gelap seperti Scanout.
