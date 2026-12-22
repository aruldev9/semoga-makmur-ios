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
  WebView.swift                 WKWebView + bridge lokasi/scanner/tema/header/menu bawah, transisi halaman
  NativeHeaderView.swift        Header native (logo, lonceng, avatar)
  NativeScannerView.swift       Scanner barcode/QR native (AVFoundation)
  NativePhotoCameraView.swift   Kamera foto native (AVCapturePhotoOutput)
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

## Perapian v1.1.4 (dari basis v1.1.3)

- Basisnya kembali ke v1.1.3 yang kameranya sudah oke; keep-alive
  tab dan transisi snapshot baru v1.2.x tidak dipakai.
- Warna header native, strip status bar/notch, dan latar webview
  memakai palette tetap: putih #FFFFFF di mode terang, slate
  #1E293B di mode gelap layout utama, navy #0F1D3A di mode gelap
  halaman mobile. Aplikasi hanya mendeteksi mode terang/gelap dan
  jenis layout, tidak lagi mengejar warna persis tiap halaman,
  jadi warnanya stabil dan tidak berubah di tengah navigasi.
- Indikator menu bawah mengikuti halaman aktif: tanda aktif
  dikoreksi berdasarkan URL halaman terhadap href menu bawah
  (Home/Absen/Scan/Dropship/Resi), termasuk turunan /scanout.
- Transisi halaman dan cache persisten sama seperti v1.1.3,
  tanpa pemanasan tab dan tanpa overlay transisi baru.

## Perbaikan v1.1.5

- **Blank hitam setelah membatalkan scanner native diperbaiki.**
  Backdrop modal scanner web adalah elemen terpisah yang selama sesi
  hanya disembunyikan CSS class sesi; setelah batal dan class sesi
  dibersihkan, backdrop yang masih di DOM muncul lagi sebagai lapisan
  gelap menutupi halaman. Sekarang modal bandel + backdrop sisa
  dipaksa `display:none` inline sebelum class sesi dilepas, dan scroll
  body dipulihkan, jadi batal selalu kembali bersih ke halaman.
- **Transisi pindah halaman dipercepat** dengan tipe yang sama:
  snapshot dilepas 0,08 detik setelah commit (sebelumnya 0,35) dengan
  fade 0,12 detik (sebelumnya 0,25), pengaman overlay 0,9 detik, dan
  prefetch menu bawah dimulai lebih awal saat idle.

## Perbaikan v1.1.6

- **Scanner barcode native hanya untuk modul scanner.** Sebelumnya
  semua permintaan kamera (`getUserMedia` video) dialihkan ke scanner
  barcode, sehingga modul kamera foto (kunjungan, bukti dropship, dan
  sejenisnya) ikut memunculkan scanner. Sekarang pengalihan hanya
  terjadi dalam konteks scanner terverifikasi: halaman `/scanout`,
  halaman picking scan (`/picking/mobile_scan`, `/picking/scan`),
  modal scanner yang terdeteksi cirinya (judul "Scanner Scan
  Out"/"Scanner Barcode", kolom "Ketik nomor resi"/"Ketik barcode"),
  atau tombol Scan Resi/Scanner/Buka Scanner yang baru diketuk.
- **Di luar konteks scanner, kamera foto native.** Modul kunjungan,
  bukti dropship, salesman, dan kamera foto lainnya membuka layar
  kamera foto native full-screen (AVCapturePhotoOutput, tombol
  jepret besar, ganti kamera depan/belakang, senter, ketuk untuk
  fokus), bukan scanner barcode dan bukan kamera web. Hasil
  jepretan kualitas penuh (sisi terpanjang maks. 1920 px, JPEG)
  dikembalikan ke webapp: lewat stream canvas berisi foto native
  bila `canvas.captureStream` didukung (handler jepret webapp
  berjalan apa adanya), atau injeksi langsung data URL ke input
  tersembunyi/preview foto webapp bila tidak (WKWebView umumnya
  tidak mendukung `captureStream`). Modal/preview kamera web
  disembunyikan selama sesi, jadi pengguna hanya melihat kamera
  native lalu kembali ke form dengan foto terpasang. Membatalkan
  kamera menutup modal kamera web dan membersihkan backdrop
  (tanpa dialog error kamera/blank hitam); kamera tidak tampil
  lagi sendiri tanpa ketukan pengguna, jepret ulang lewat tombol
  jepret/preview. Foto tidak disimpan ke galeri.
