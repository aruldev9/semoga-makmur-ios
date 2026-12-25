# WMS iOS

Aplikasi iOS cangkang (wrapper) untuk webapp CodeIgniter Semoga Makmur.
Isinya hanya WKWebView full-screen yang membuka webapp yang sudah ada
**apa adanya** — UI tidak dibangun ulang sama sekali, kode webapp tidak
disentuh. Semua modul (POS, penjualan, pembelian, laporan, pajak, dsb)
tampil persis seperti di browser.

- Swift + SwiftUI, iOS 17+, tanpa dependensi eksternal.
- Bundle ID: `id.semogamakmur.app`, nama aplikasi: **WMS** (sebelumnya Semoga Makmur; bundle ID tetap `id.semogamakmur.app` supaya sesi login tidak hilang).
- Cookie/sesi login tersimpan persisten, jadi tidak login ulang tiap buka.
- Link WhatsApp (`wa.me`), `tel:`, dan `mailto:` dibuka di aplikasi luar.
- Geser dari tepi kiri untuk kembali (seperti Safari).
- Pull-to-refresh sengaja tidak ada, supaya tidak mengganggu POS.
- File unduhan (laporan dsb) tersimpan dan terlihat di aplikasi Files,
  folder "WMS".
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
4. Buka aplikasi **WMS**, login seperti biasa.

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
  NativeBottomBarView.swift     Navbar bawah native kapsul melayang (menu dinamis per role dari DOM webapp)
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

## Perbaikan v1.1.7

- **Modul CCTV Video Packing tidak blank hitam lagi.** Tombol "CCTV
  Video Packing (Kamera Full & Scanner)" di header `/scanout`
  membuka modal "Video Packing" (kamera video kontinu gaya CCTV,
  scanner resi bawaan di kamera yang sama, rekaman mulai otomatis
  saat resi terdeteksi, unggah ke Telegram). Karena halamannya
  `/scanout`, bridge sebelumnya memperlakukannya sebagai konteks
  scanner dan menyembunyikan/membelokkan kameranya. Sekarang
  konteks CCTV dikecualikan total dari scanner native, kamera foto
  native, dan penyembunyian modal: `getUserMedia` diteruskan ke
  implementasi asli webview, jadi video kontinu, scanner resi
  bawaan, dan rekaman otomatis webapp berjalan apa adanya. Setelah
  modal CCTV ditutup, tombol Scan Resi di halaman yang sama tetap
  memakai scanner barcode native.
- **Foto dropship/kunjungan masuk lewat handler jepret webapp.**
  Webapp punya sistem watermark yang digambar handler jepretnya
  sendiri, jadi injeksi data URL langsung (v1.1.6) bisa melewati
  watermark dan preview. Sekarang hasil jepretan kamera foto
  native dimasukkan lewat handler jepret webapp: bila
  `canvas.captureStream` didukung, foto native menjadi stream yang
  dipasang ke elemen video modal dan tombol jepret webapp diklik
  setelah frame pertama tampil; bila tidak (WKWebView umumnya
  tidak mendukung `captureStream`, dan blob video pendek dari foto
  tidak bisa dibuat tanpa `captureStream`/`MediaRecorder` canvas),
  foto native disubstitusikan saat handler menggambar elemen video
  ke canvas (`drawImage(video)`), sehingga watermark, preview, dan
  input tersembunyi webapp berjalan persis seperti jepretan
  kameranya sendiri. Tombol jepret lingkaran ikon-saja di
  kunjungan/dropship dikenali dari posisinya di dekat elemen video.
  Bila handler tidak menghasilkan apa-apa yang teramati, jalur
  terakhir tetap injeksi data URL ke input yang terdeteksi plus
  preview foto di dalam form; nama input tidak ditebak untuk
  dibuat sendiri karena server belum tentu menerimanya. Batal
  kamera tetap kembali bersih tanpa blank hitam, modal kamera web
  tidak terlihat selama kamera native, dan scanner tetap khusus
  modul scanner.

## Perbaikan v1.1.8

- **Foto dropship lewat kontrak kamera native resmi webapp.**
  Di 1.1.7 foto dropship masih bug di perangkat: habis jepret
  modal kamera web tampil hitam, preview dan tombol Simpan/Batal
  tidak keluar. Ternyata webapp sudah punya kontrak kamera native
  untuk APK Android-nya (`theme/js/mobile-sidebar-dropship.js`):
  bila `window.InfiNativeDropshipCamera.isAvailable()` benar,
  `goToCameraStep()` tidak membuka kamera web sama sekali,
  melainkan memanggil `takePhoto()` dan hasilnya (`{ webPath }`)
  diteruskan ke `handleGlobalTakePhoto(nativeImage)` yang
  menggambar watermark (jam, tanggal, toko/koly, keterangan,
  alamat, GPS, peta), menampilkan preview, dan tombol
  Simpan/Batal webapp sendiri. Sekarang aplikasi iOS menyediakan
  kontrak itu: `takePhoto()` membuka kamera foto native
  full-screen yang sama, hasil jepretan (data URL JPEG, orientasi
  dibenarkan, sisi terpanjang maks 1920 px) menyelesaikan promise
  sebagai `webPath`, dan batal kamera menolak promise dengan
  pesan "User cancelled" supaya webapp diam saja kembali ke form
  Data Dropship. Tombol "Ambil Ulang" webapp (`gdRetakePhoto`,
  yang membuka kamera web langsung tanpa cek bridge) dibelokkan
  ke jalur native yang sama. Modal kamera web tidak pernah
  dibuka untuk dropship, jadi tidak ada lagi blank hitam.
  Modul foto lain (kunjungan/salesman) tetap lewat bridge
  `getUserMedia` yang lama, scanner tetap khusus modul scanner,
  dan pengecualian CCTV Video Packing tetap berlaku.

## Perbaikan v1.1.9

- **Layar hasil foto native ber-watermark.** Sesudah jepret kamera
  foto native (dropship/kunjungan), foto tampil full-screen
  seketika dengan watermark dirender native meniru webapp: jam
  besar, tanggal + hari, nama lokasi (reverse geocode), koordinat
  + nama pengguna, dan thumbnail peta kecil (MapKit snapshot,
  async — gagal/lambat menampilkan placeholder rapi dan tidak
  memblokir tombol). Tombol native **Ambil Ulang** (kembali ke
  kamera native langsung), **Simpan** (crossfade mulus ke preview
  webapp), dan **close (X)** di pojok atas (menutup bersih ke
  form, promise dibatalkan "User cancelled", sesi berikutnya
  normal). Watermark native hanya tampilan preview: foto yang
  diserahkan ke webapp tetap mentah karena webapp menggambar
  watermark-nya sendiri, jadi hasil simpan tidak dobel.
- **Ambil Ulang webapp selalu merespons.** `gdRetakePhoto`
  dibungkus lewat perangkap setter (definisi ulang langsung
  terbungkus, tanpa celah interval) dan menunggu
  `gdTakeNativePhoto` bila belum siap, bukan jatuh ke kamera web.
- **Popup hasil foto punya close + auto-close.** Bridge menyuntik
  tombol X di pojok popup preview webapp (tidak dobel bila webapp
  sudah punya close) dan menutup popup/modal dropship bersih
  (backdrop hilang, scroll pulih) saat menu bawah diketuk atau
  halaman berpindah. Scanner dan CCTV Video Packing tidak
  disentuh.

## Perbaikan v1.1.10

- **Force close saat ambil gambar diperbaiki.** Penyebabnya:
  `requestLocation()` untuk watermark preview dipanggil sebelum
  delegate `CLLocationManager` terpasang, sehingga iOS melempar
  exception "Delegate must respond to
  locationManager:didUpdateLocations:". Sekarang delegate dipasang
  di `viewDidLoad` (jauh sebelum request apa pun) dan lengkap:
  `didUpdateLocations`, `didFailWithError`, dan
  `locationManagerDidChangeAuthorization`. Izin lokasi ditolak,
  lokasi kosong, atau geocode gagal tidak pernah crash dan tidak
  memblokir Ambil Ulang/Simpan/close — watermark jam/tanggal tetap
  tampil, label lokasi dikosongkan.
- **Jalur jepret -> preview anti-crash.** Foto diproses di antrean
  latar lewat thumbnail ImageIO (data URL tetap maks 1920 px JPEG
  0,85 seperti sebelumnya; preview native maks 1080 px) tanpa
  mendekode resolusi sensor utuh, dimensi tangkapan dibatasi
  2560 px, dan semua sentuhan UI di main queue. Snapshot peta
  MapKit dan reverse geocode disimpan kuat sampai selesai,
  callback ke main queue, timeout 8 detik, dibatalkan saat
  close/Ambil Ulang/Simpan, dan hasil basi dari jepretan lama
  diabaikan. Jepret berulang (Ambil Ulang -> jepret lagi), Simpan,
  dan close tidak menyisakan sesi menggantung.

## Perbaikan v1.1.11

- **Live watermark native dihapus dari layar hasil foto.**
  Preview native sesudah jepret sekarang sederhana dan aman:
  foto full-screen tampil seketika, tombol **Ambil Ulang**,
  **Simpan**, dan **close (X)**, transisi mulus tanpa kedip.
  Tidak ada lagi request lokasi, reverse geocode, thumbnail peta
  MapKit, atau label jam/tanggal/lokasi/koordinat di preview
  native — jalur crash watermark v1.1.9/1.1.10 hilang seluruhnya.
  Watermark tetap digambar webapp seperti v1.1.8 dari foto mentah
  yang diserahkan lewat kontrak `InfiNativeDropshipCamera`, jadi
  hasil simpan tidak berubah. Anti-crash v1.1.10 lain tetap:
  pemrosesan foto di antrean latar/downsample, UI di main queue,
  jepret berulang dan Ambil Ulang anti-race, close + auto-close
  popup, scanner hanya modul scanner, CCTV Video Packing
  dikecualikan. Geolocation bridge webapp tidak disentuh.

## Perbaikan v1.1.12

- **Crash jepret `maxPhotoDimensions` diperbaiki.** Batas 2560 px
  hasil hitungan sendiri (skala dari dimensi output) di v1.1.10
  melempar exception "maxPhotoDimensions must match one of the
  supportedMaxPhotoDimensions of the video device's active format"
  saat `capturePhoto`. Sekarang dimensi tangkapan hanya dipilih
  dari `activeFormat.supportedMaxPhotoDimensions` perangkat aktif:
  yang terbesar dengan sisi terpanjang <= 2560 px, atau yang
  terkecil bila semua pilihan lebih besar, dan tidak diset sama
  sekali (default iOS) bila daftarnya kosong. Pilihan itu dipasang
  ke output saat konfigurasi sesi dan sesudah ganti kamera
  depan/belakang; settings jepret hanya diisi bila persis sama
  dengan output. Flash juga hanya diset bila mode yang diminta
  (on/auto) benar-benar ada di `supportedFlashModes`, codec
  dibiarkan default JPEG, dan API high-resolution lama yang
  deprecated tidak dipakai lagi. Preview polos tanpa live
  watermark, foto mentah ke webapp, dan
  Ambil Ulang/Simpan/close tidak berubah.

## Perbaikan v1.1.13

- **Presisi GPS diperbaiki.** Penyebab lokasi tidak presisi di versi
  lama: bridge geolocation memakai `kCLLocationAccuracyHundredMeters`
  sebagai akurasi default (hanya naik ke Best bila webapp mengirim
  `enableHighAccuracy`), cache lokasi sampai 10 detik langsung
  dikembalikan tanpa memeriksa akurasinya, dan fix pertama dari
  sistem — yang sering masih kasar — langsung menjawab permintaan.
  Sekarang `desiredAccuracy` selalu `kCLLocationAccuracyBest` dengan
  `distanceFilter` none, cache hanya menjawab seketika bila umurnya
  di dalam `maximumAge` webapp (tanpa itu maks 5 detik) DAN
  akurasinya <= 25 m (high accuracy) / <= 50 m, fix basi dari cache
  sistem dibuang, dan permintaan sekali-jalan menunggu fix yang
  cukup akurat (maks 5 detik perbaikan sejak fix pertama, lalu
  menjawab fix terbaik). Timeout menjawab fix terbaik yang ada,
  error standar hanya bila tidak ada lokasi sama sekali atau izin
  ditolak. `coords.accuracy`, altitude, heading, speed, dan
  timestamp dilaporkan jujur dari fix sebenarnya; watchPosition
  menerima setiap fix segar dan berhenti bersih saat clearWatch.
  Kamera/scanner/CCTV/preview polos tidak berubah.

## Perbaikan v1.1.14

- **Tombol close (X) popup hasil foto pindah ke pojok kanan atas.**
  Di v1.1.9-v1.1.13 X suntikan di-anchor ke container modal
  pertama yang cocok saat naik dari tombol Ambil Ulang, dan di
  perangkat yang kena container footer tombolnya, jadi X jatuh
  menimpa tombol Ambil Ulang di bawah popup. Sekarang X di-anchor
  ke baris judul "Hasil Foto" di atas popup (area judul diberi
  ruang kanan dan tinggi minimum supaya tidak menimpa teks/foto),
  tetap 40 pt dan mudah diketuk, tidak dobel bila webapp punya
  close sendiri, dan penempatannya diperiksa ulang berkala —
  X lama yang salah tempat dipindah, bukan ditambah.
- **GPS diperkuat lagi.** Watermark masih menunjukkan Kebonsari
  Wetan (7.77489°S, 113.22301°E) padahal pengguna di Kedopok —
  selisih ±1,7 km, ciri fix kasar/reduced accuracy. Sekarang
  bridge meminta temporary full accuracy authorization
  (`requestTemporaryFullAccuracyAuthorization`, purpose key
  `WatermarkLokasiPresisi` + `NSLocationTemporaryUsageDescriptionDictionary`
  di Info.plist) setiap permintaan lokasi saat Precise Location
  aplikasi dimatikan, ambang fix rapat diperketat ke <= 20 m
  (high accuracy) / <= 35 m, dan permintaan sekali-jalan sabar
  menunggu fix akurat sampai 10 detik sejak fix pertama — fix
  jaringan kasar > 100 m tidak dijawab lebih dulu selama masih
  ada waktu — tanpa melewati timeout webapp, lalu menjawab fix
  terbaik yang ada.
- **Catatan jujur:** di dalam ruangan sinyal GPS bisa tetap
  kasar walau semua ini menyala, dan Precise Location harus
  menyala di Pengaturan iPhone > WMS > Lokasi supaya
  koordinat watermark benar-benar rapat. Perilaku lain (kamera,
  scanner, CCTV, preview polos, auto-close popup) tidak berubah.
- **Selfie absensi memakai kamera foto native.** Modul "Selfie
  Keberangkatan" sempat menampilkan modal kamera web hitam.
  Konteks selfie/absensi (halaman attendance/absen/presensi,
  modal berjudul Selfie/Keberangkatan/Kepulangan, atau tombol
  selfie yang baru diketuk) sekarang ditegaskan sebagai konteks
  foto native — bukan scanner — dengan kamera depan sebagai
  default, modal web disembunyikan sejak tombol diketuk, hasil
  foto masuk lewat jalur handler/injeksi yang sama seperti modul
  foto lain, dan batal bersih tanpa blank hitam. Scanner, CCTV
  Video Packing, dropship, dan kunjungan tidak berubah.
- **Scanner bisa dibuka lagi berulang kali sesudah scan berhasil.**
  Bug-nya (dilaporkan di Daftar Barang: barang tampil, buka scanner
  lagi muncul toast "Kamera barcode tidak dapat dibuka."): jendela
  suppress 2 detik sesudah hasil menolak getUserMedia buka-ulang
  cepat dengan AbortError, reject sesudah injeksi hasil memicu
  toast error kamera web, cleanup sesi lama bisa menyentuh sesi
  baru, modal yang dipaksa display:none tidak dibersihkan saat
  dipakai ulang, flag presentasi native bisa nyangkut, dan sesi
  AVCapture lama belum berhenti saat scanner berikutnya tampil.
  Sekarang ketukan tombol scan eksplisit (termasuk tombol ikon
  barcode di samping pencarian Daftar Barang) selalu membersihkan
  suppress, pemicu ulang otomatis tidak lagi di-reject, toast
  error kamera disapu pada jalur hasil/batal/buka-ulang, cleanup
  dijaga generasi sesi, presentasi native di-retry dan diverifikasi
  tampil, dan sesi kamera dihentikan tuntas sebelum dismiss.
  Konteks scanner mencakup Daftar Barang dan modul drawer
  berkomponen Scanner Barcode yang sama (Wave Picking, Tugas
  Packing, Susun & Pindah Rak); absensi selfie, Trip Kurir selfie,
  kunjungan, dan dropship tetap kamera foto native; CCTV Video
  Packing dan WhatsApp Scan QR tetap kamera web asli.

## Perbaikan v1.1.15

- **Scanner Daftar Barang tidak macet lagi sesudah ditutup (X).**
  Laporan: buka scanner, klik X, klik ikon scanner lagi lama
  merespons seperti macet, terutama di Daftar Barang; di POS aman.
  Penyebabnya bertumpuk di jalur batal: (1) cleanup batal menunggu
  250 ms + cek tiap 200 ms sampai 5x (~1,05 detik) sebelum class
  sesi dilepas, dan modal Daftar Barang yang handler tutupnya
  tidak bekerja dianggap "masih terbuka" terus, jadi selama itu
  CSS blanket + observer/interval sapuan masih aktif; (2) jendela
  suppress 1,5 detik sesudah batal menelan buka-ulang bila tombol
  ikon-saja di samping pencarian tidak terdeteksi sebagai tombol
  scan; (3) sapuan MutationObserver subtree tanpa batas di halaman
  ber-DOM besar membuat ketukan terasa berat; (4) dismiss native
  menunggu `stopRunning` sinkron di main thread.
  Sekarang batal membersihkan modal web + backdrop + scroll +
  class sesi + observer/interval SEKETIKA (penjaga ringan 150 ms
  menyapu modal/toast error dari handler reject, berhenti saat
  sesi baru mulai), suppress batal dipersingkat ke 600 ms dan
  ketukan pengguna sesudah sesi selesai selalu dianggap
  buka-ulang eksplisit yang tidak ditelan suppress, deteksi
  tombol ikon-saja di samping pencarian diperluas, sapuan
  observer dibatasi maks tiap 100 ms, dan sesi kamera berhenti
  async tanpa memblokir dismiss/callback. POS, scanout, dan
  picking tetap memakai jalur yang sama dan aman.
  Perbandingan mobile: POS (/pos) tidak punya modal scanner web
  (hanya textbox barcode, hasil native langsung ditulis ke sana),
  sedangkan Daftar Barang (/customer_item_check/mobile) membuka
  modal web "Scanner Barcode" — path itu sekarang eksplisit
  konteks scanner, modal web tidak pernah menguasai kamera
  (native mengambil alih sejak ketukan "Scan Barcode"), dan klik
  programatik bridge (tutup modal/OK) tidak lagi tercatat sebagai
  ketukan pengguna yang bisa meloloskan pemicu ulang otomatis.

## Perbaikan v1.1.16

- **Fix scanner macet diratakan ke semua modul scanner.** Audit
  jalur scanner memastikan perbaikan v1.1.15 (cleanup batal X
  seketika, suppress tidak menelan buka-ulang eksplisit, dismiss
  native tidak menunggu stop kamera, sapuan observer dibatasi
  maks tiap 100 ms) memang generik — satu bridge untuk scanout,
  picking/mobile_scan, Daftar Barang, Wave Picking, Tugas
  Packing, Susun & Pindah Rak, POS, dan modul lain berkomponen
  modal "Scanner Barcode"/"Scanner Scan Out" (deteksi modal +
  tombol Scan, bukan hanya daftar path). Satu celah generik
  ditemukan dan diperbaiki: cleanup tertunda sesudah hasil scan
  (700/1100 ms) menangkap generasi sesi saat timer-nya jalan,
  jadi membuka scanner lagi dengan cepat membuat cleanup lama
  mengklik tombol X modal sesi baru dan menutup modal webnya di
  tengah sesi. Sekarang generasi ditangkap saat cleanup
  dijadwalkan; bila sesi sudah berganti/aktif lagi, cleanup lama
  berhenti total tanpa menyentuh apa pun. Sapuan tertunda awal
  sesi dijaga generasi yang sama. CCTV Video Packing dan
  WhatsApp Scan QR tetap kamera web asli, modul foto/selfie
  tetap kamera foto native.

## Perbaikan v1.1.17

- **Judul modal scanner per modul dikenali generik.** Ternyata
  modal scanner di Daftar Barang berjudul "Scanner Daftar
  Barang", bukan "Scanner Barcode"/"Scanner Scan Out" yang
  selama ini dideteksi — judul yang tidak dikenal membuat modal
  webnya tidak tertandai sembunyi/tertutup bersih dan native
  scanner terasa nyangkut. Menu lain kemungkinan memakai pola
  yang sama, jadi deteksinya sekarang generik untuk semua menu:
  judul "Scanner <nama modul>" apa pun (mis. Scanner Daftar
  Barang, Scanner Wave Picking, Scanner Tugas Packing, Scanner
  Susun Rak) dianggap modal scanner, termasuk modal custom
  overlay fixed tanpa class modal/scanner. Siklus Daftar Barang
  dan menu scanner lain — buka, hasil/batal X, buka lagi —
  selalu memakai scanner native dan tidak nyangkut. Dua
  pengecualian tetap kamera web asli: CCTV Video Packing (frasa
  "Scanner otomatis merekam" di modalnya bukan judul scanner)
  dan WhatsApp Scan QR. Modul foto/selfie tetap kamera foto
  native.

## Perbaikan v1.1.18

- **Denyutan scanner sama di semua modul, termasuk POS.** Di POS
  tombol scan berlabel "Scan Barang" tidak cocok pola deteksi
  tombol scan lama, jadi ketukannya tidak tercatat dan tidak ada
  denyutan, sedangkan di Daftar Barang ada. Sekarang label
  mengandung kata "scan" apa pun dihitung tombol scan, dan setiap
  ketukan tombol scan di modul mana pun memberi denyutan singkat
  yang sama. Denyutan hasil scan berhasil juga dibuat konsisten:
  generator-nya ditahan dan disiapkan sejak layar scanner tampil,
  bukan dibuat sesaat lalu dilepas (di jalur cepat seperti POS
  denyutannya sering tidak sempat terasa).
- **Buka-ulang sesudah X secepat POS.** Di modul bermodal web
  (Daftar Barang dll), sesudah scanner ditutup X komponen scanner
  webapp bisa masih menunggu track kameranya berhenti sebelum
  membuka lagi, jadi ketukan pertama terasa lambat. Sekarang
  ketukan tombol scan membuka scanner native langsung bila webapp
  tidak memanggil kamera dalam 300 ms (panggilan webapp yang
  menyusul bergabung ke sesi yang sama), dan penjaga cleanup
  batal berhenti begitu ada ketukan scan baru supaya tidak
  menyembunyikan modal sesi berikutnya.

## Perbaikan v1.1.19

- **Buka-ulang scanner sesudah X tidak lagi delay/macet di modul
  bermodal web.** Audit kode menemukan penahannya: modal/backdrop
  scanner yang dipaksa `display:none !important` saat cleanup
  kehilangan tandanya, sehingga tidak pernah dipulihkan — handler
  buka scanner webapp macet karena modalnya tidak bisa ditampilkan
  lagi dan kamera tidak pernah dipanggil. Sekarang elemen
  paksa-sembunyi ditandai dan dipulihkan sebelum handler webapp
  membuka modal lagi, wrapper overlay fixed pembungkus modal
  dinetralkan total saat X, dan ketukan yang tertelan sisa overlay
  tak terlihat diselamatkan (tombol scan di bawah titik ketuk
  dicari dan overlay di atasnya dibersihkan).
- **Ketukan tombol scan membuka scanner native seketika**, tanpa
  menunggu webapp memanggil kamera (fallback 300 ms v1.1.18
  diganti). Klik tetap diteruskan ke webapp supaya modalnya
  terbuka tersembunyi sebagai jalur injeksi hasil. Flag sesi yang
  nyangkut direset bila ketukan sampai ke webview, dan presentasi
  native diakui balik ke bridge supaya sesi tidak menggantung.
  Cleanup modal web juga berjalan sebelum scanner native dismiss,
  jadi halaman sudah bersih saat scanner tertutup.

## Perbaikan v1.1.20

- **Tombol header tidak lagi kadang membuka kamera.** Di menu
  Susun Rak buka-ulang scanner sudah ngebut, tapi ketukan tombol
  di header kadang membuka scanner. Penyebabnya di deteksi
  ketukan: heuristik ikon-saja menganggap tombol ikon apa pun di
  halaman scanner sebagai tombol scan (tombol kembali/menu di
  header mobile ikut), penyelamatan ketukan tertelan overlay
  mencari tombol scan di bawah titik ketuk walau yang diketuk
  tombol header yang sah, dan ketukan header native yang
  diteruskan programatik tidak ditandai. Sekarang chrome
  header/nav/drawer/sidebar/navigasi bawah dikenali dari struktur
  (termasuk header mobile fixed/sticky), di header hanya tombol
  scan eksplisit berlabel pendek yang membuka native, link
  navigasi ke halaman lain tidak dihitung tombol scan,
  penyelamatan overlay hanya berjalan bila ketukan tidak mengenai
  elemen interaktif yang sah, dan klik programatik header ditandai
  supaya tidak diperlakukan sebagai ketukan scan. Buka-ulang
  scanner sesudah X tetap seketika seperti v1.1.19.
- **Header Susun Rak & Stock Opname tidak kedip saat scanner
  dibuka** (Daftar Barang sudah oke). Header mobile dua menu itu
  memuat tombol scan, sehingga sapuan penyembunyi modal scanner
  ikut menandai header/wrapper-nya sebagai overlay scanner dan
  cleanup memaksanya `display:none` — header kedip/error dan
  ketukan header bisa jatuh ke tombol scan di bawahnya. Sekarang
  chrome header/nav dikenali struktural dan dikecualikan total
  dari penandaan/blanket/paksa-sembunyi sesi scanner, wrapper
  yang memuat header tidak ditandai, dan Stock Opname masuk pola
  halaman scanner. Buka-ulang tetap seketika.

## Perbaikan v1.1.21

- **Audit semua menu scanner lain** (Daftar Barang sudah oke,
  Susun Rak & Stock Opname difix v1.1.20): scanout, picking,
  Wave Picking, Tugas Packing, penerimaan, retur, transfer, POS,
  dan modul "Scanner <nama modul>" lain diperiksa untuk bug
  kelas yang sama — header kedip saat scanner dibuka, ketukan
  header membuka kamera, buka-ulang sesudah X lambat. Jalur
  generiknya (judul modal "Scanner <modul>", tombol scan
  eksplisit membuka native seketika, pemulihan paksa-sembunyi
  sebelum handler webapp, pengecualian chrome) sudah mencakup
  semua menu; yang masih bisa kena dan diperbaiki:
  header dua baris sampai ~200px dan varian class
  top-bar/tab-bar/bottom-bar/mobile-nav/nav-bottom kini dikenali
  chrome (sebelumnya hanya bilah atas ≤140px dan class tertentu,
  jadi header modul lain bisa ikut tertandai sembunyi/kedip dan
  tombol ikonnya membuka kamera); bilah bawah navigasi dikenali
  juga dari struktur (fixed di bawah berisi tautan scanout + menu
  lain) walau item "Scan"-nya button, bukan anchor; tombol
  riwayat/hasil/rekap/laporan scan dan cetak/label barcode tidak
  lagi dianggap tombol scan; ikon aksi lain (edit/hapus/filter/
  cetak/lonceng/menu/dll) di halaman scanner tidak membuka
  kamera; placeholder textbox manual varian modul lain
  ("Ketik kode barang", "Masukkan barcode", "Scan / ketik",
  "Ketik SKU", "Ketik no. resi") dikenali tanpa peka huruf
  besar/kecil supaya hasil scan tetap terinjeksi. CCTV Video
  Packing dan WhatsApp Scan QR tetap kamera asli, modul
  foto/selfie tetap kamera foto native, buka-ulang sesudah X
  tetap seketika.

## Perbaikan v1.1.22

- **Regresi modal scanner web tampil lagi** (screenshot pengguna
  2026-12-23 09.03 WIB: modal "Scanner Daftar Barang" tampil
  dengan "Menghubungkan kamera...", native tidak membuka).
  Penyebabnya pengecualian chrome v1.1.20/1.1.21: modal scanner
  custom memuat header/top-bar sendiri (judul + ikon ganti
  kamera + X), dan header di dalam modal itu ikut dianggap
  chrome halaman — `containsChrome(modal)` true sehingga
  penandaan/paksa-sembunyi modal custom ditolak, `overlayOf`
  berhenti sebelum akar modal, dan header modal ditandai
  `semoga-chrome-exempt` (visible !important) yang mengalahkan
  penyembunyian modal. Sekarang header di dalam modal scanner
  bukan chrome halaman: akar modal scanner dikenali
  (judul "Scanner <modul>"/textbox manual + modal/overlay/fixed),
  `containsChrome` hanya menghitung chrome halaman,
  `chromeAncestor` berhenti di dalam modal, tanda chrome-exempt
  di dalam modal dicabut, dan CSS `semoga-scanner-hidden`
  mengalahkan pengecualian chrome di dalam modal. Header
  halaman Susun Rak/Stock Opname tetap dilindungi dari kedip
  dan ketukan header tetap tidak membuka kamera.
- Tombol scan ikon-saja berclass/berikon barcode di toolbar
  pencarian sticky (terbaca chrome struktural) kembali membuka
  native seketika; ikon kembali/menu/lonceng/avatar tetap
  normal.
- `getUserMedia` yang bergabung ke sesi aktif kini tetap
  memulai sesi visual penyembunyi modal, dan sesi lama yang
  tidak terkonfirmasi tampil direset — modal web tidak lagi
  menunggu kamera selamanya.

## Perbaikan v1.1.23

- **Printer Bluetooth thermal dari iOS**: WKWebView tidak punya
  Web Bluetooth, jadi `navigator.bluetooth` dipolyfill
  (`bluetoothBridgeScript` di WebView.swift) dan diteruskan ke
  bridge CoreBluetooth native baru
  (`SemogaMakmur/NativeBluetoothPrinter.swift`). Yang ditiru:
  `requestDevice` (filter `services`/`name`/`namePrefix`/
  `acceptAllDevices`, `optionalServices` — diteruskan generik,
  tidak menghardcode UUID printer tertentu; service umum
  18F0/FF00/49535343… semua lewat filter webapp),
  `getDevices` (perangkat terakhir tersimpan, supaya tombol
  Sambungkan di Pengaturan Printer Kasir cepat menyambung ulang
  RPP02N), `gatt.connect`/`disconnect`,
  `getPrimaryService(s)`, `getCharacteristic(s)`, `readValue`,
  `writeValue`/`writeValueWithResponse`/
  `writeValueWithoutResponse` (data dipotong per MTU, maks
  200 byte per potongan), `startNotifications`/
  `stopNotifications`, event `gattserverdisconnected` dan
  `characteristicvaluechanged`. Pemilih perangkat native
  sederhana: daftar perangkat BLE terdekat (nama + sinyal RSSI),
  Batal membatalkan dengan `NotFoundError` seperti Web Bluetooth.
  Izin `NSBluetoothAlwaysUsageDescription` ditambahkan di
  project.yml; prompt izin muncul saat Bluetooth pertama dipakai.
- **Batasan iOS**: hanya Bluetooth Low Energy (BLE) yang bisa
  diakses aplikasi iOS. Printer Bluetooth Classic (SPP) tidak
  bisa dipakai dari iOS — printer harus mendukung BLE
  (RPP02N dan printer thermal ESC/POS BLE umum mendukungnya).
  Identifier perangkat di iOS adalah UUID per-aplikasi, bukan
  MAC address, jadi perangkat tersimpan di webapp dari Android/
  Chrome mungkin perlu dipilih ulang sekali lewat Ganti Printer.
- **Tombol printer POS tidak lagi membuka kamera**: membuka
  Pengaturan Printer Kasir ketika diklik malah membuka kamera.
  Tombol/ikon printer, pengaturan printer, dan Bluetooth kini
  disaring eksplisit dari deteksi tombol scan (label/title/
  class/ikon `fa-print`) dan ketukannya tidak diubah
  penyelamatan overlay menjadi ketukan scan. Tombol
  "Scan Barang" tetap membuka scanner native + denyutan.
  Perilaku scanner/kamera/header lain tidak diubah.

## Perbaikan v1.1.24

- **Build gagal v1.1.23 diperbaiki**: skrip polyfill
  Bluetooth (`bluetoothBridgeScript` di WebView.swift)
  indentasinya kurang dari delimiter penutup string multilini
  Swift (`insufficient indentation of line in multi-line
  string literal`). Seluruh isi string digeser 4 spasi;
  logika JS tidak berubah (Swift memotong indentasi
  delimiter penutup). Semua string multilini lain diaudit:
  tidak ada yang indentasinya kurang.

## Perbaikan v1.1.25

- **Beep POS tidak lagi memunculkan pemutar suara di notch**:
  suara pendek webapp (beep scan/transaksi) lewat elemen
  `<audio>` membuat kartu Now Playing judul halaman
  ("Pusat Penjualan") + kontrol play/±10 detik muncul di
  notch/Dynamic Island dan tertinggal sesudah beep selesai.
  Suara tetap bunyi, tampilannya yang dihilangkan:
  `quietAudioBridgeScript` (WebView.swift, disuntikkan sebelum
  scanner bridge) memasang `navigator.audioSession.type =
  "ambient"` (Audio Session API, Safari 16.4+) — tipe sesi
  untuk efek/beep yang tidak mengklaim slot Now Playing —
  dan menetralkan `navigator.mediaSession` (metadata null,
  handler kosong, `playbackState` "none", setter dijaga).
  Sisi native: `AVAudioSession` kategori ambient +
  `mixWithOthers`, `MPNowPlayingInfoCenter` dibersihkan,
  perintah remote `MPRemoteCommandCenter` dimatikan.
- **Mikrofon/CCTV tidak diganggu**: tipe ambient bersifat
  output-saja dan bisa membuat capture mikrofon ditolak,
  jadi `getUserMedia` yang meminta audio (CCTV Video
  Packing) beralih ke `play-and-record` selama track
  mikrofon hidup dan kembali ambient sesudah track
  berhenti/berakhir. Video pratinjau CCTV (`srcObject`)
  tidak disentuh.
- **Konsekuensi ambient**: beep tunduk saklar senyap
  iPhone, sama seperti bunyi efek aplikasi lain; dengan
  saklar senyap aktif beep tidak terdengar.

## Perbaikan v1.1.26

- **Nama aplikasi jadi WMS**: `CFBundleDisplayName` diganti
  "WMS" (nama di home screen & Pengaturan iPhone). Bundle ID
  tetap `id.semogamakmur.app` dan ikon tetap, jadi sesi login
  dan izin yang sudah diberikan tidak hilang; ini pembaruan
  aplikasi yang sama, bukan aplikasi baru.
- **Skala login/PIN sama seperti PWA**: di wrapper, webview
  menghormati safe area atas sehingga tinggi viewport login/PIN
  terpotong ~59pt di iPhone 15 dibanding PWA full-screen;
  kartu login/PIN yang dirancang 100vh jadi terasa lebih
  lebar/zoom dan rasio layarnya mengecil. Sekarang layout
  login/PIN mandiri full-screen (mengabaikan safe area atas
  juga), meta viewport dinormalisasi ke
  `width=device-width, initial-scale=1, viewport-fit=cover`
  (direktif lain webapp dipertahankan), `pageZoom` dipasang
  persis 1, dan mode konten selalu mobile. Halaman lain
  (header native, scanner, printer) tidak berubah.

## Perbaikan v1.1.27

- **Toggle Login Biometrik webapp bekerja dengan Face ID native**:
  webapp sudah punya menu Profil & Pengaturan > Keamanan Biometrik >
  toggle "Login Biometrik" berbasis passkey/WebAuthn, tetapi di
  wrapper gagal ("Failed to register passkey: The request is not
  allowed by the user agent or the platform...") dan toggle macet
  di "Memproses aktivasi biometrik...". Sekarang
  `navigator.credentials.create/get` beropsi publicKey diambil alih
  polyfill bridge ke authenticator native: pasangan kunci ES256
  (P-256) dibuat di Secure Enclave bila tersedia (cadangan
  Keychain), kunci privat dilindungi `SecAccessControl`
  biometryCurrentSet + hanya-perangkat-ini, attestation format
  "none", assertion login ditandatangani sesudah Face ID/Touch ID
  berhasil. Tidak ada UI biometrik kedua dan tidak ada kata
  sandi/PIN yang disimpan aplikasi — yang disimpan hanya kunci
  privat passkey di Keychain/Secure Enclave dan metadata
  non-rahasia (credential id, rpId, user handle, kunci publik,
  sign count).
- **Toggle tidak macet**: setiap permintaan create/get selalu
  selesai — sukses, atau reject `NotAllowedError`/
  `InvalidStateError`/`NotSupportedError` dengan pesan jelas
  (biometrik belum terdaftar, dibatalkan, passkey sudah ada, belum
  ada passkey di perangkat) — termasuk batas waktu dari opsi
  webapp. `PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable`
  menjawab true; mediasi kondisional (autofill) dijawab null
  supaya form login tetap normal.
- **Cara pakai**: aktifkan toggle Login Biometrik di Profil &
  Pengaturan seperti biasa, setujui prompt Face ID; login
  berikutnya memakai tombol biometrik webapp. Mematikan lewat
  toggle webapp yang sama. Mengganti wajah/sidik jari terdaftar
  membuat kunci lama tidak valid — aktifkan ulang toggle-nya.
- **Batasan**: server webapp harus menerima attestation "none"
  dan algoritma ES256 (-7) — format passkey platform standar;
  bila server menuntut attestation "packed"/direct atau algoritma
  lain, aktivasi ditolak server dan perlu penyesuaian di sisi
  webapp. Passkey terikat rpId/origin server saat aktivasi, jadi
  ganti alamat server berarti aktivasi ulang.

## Perbaikan v1.1.28

- **Peta native Apple Maps (MapKit)**: webapp memakai peta
  OpenStreetMap/Leaflet di beberapa modul (kunjungan, trip kurir,
  dan lainnya). Sekarang kontainer `.leaflet-container` (dan iframe
  embed OpenStreetMap) terdeteksi generik di modul mana pun, tile
  OSM-nya disembunyikan, dan `MKMapView` native ditaruh persis di
  posisi/ukuran kontainer yang sama — UI webapp tidak berubah,
  hanya petanya yang jadi Apple Maps. Pusat, zoom, marker, serta
  polyline/polygon/circle disinkron dari Leaflet (instance-nya
  ditangkap saat `window.L` dimuat; bila Leaflet dibundel lokal,
  pusat/zoom/marker dibaca dari tile dan ikon marker DOM).
- **Interaksi dua arah**: geser/pinch zoom dan ketuk di peta native
  dikembalikan ke webapp sebagai peristiwa klik/move Leaflet, jadi
  handler webapp (pilih lokasi, isi koordinat, pindah marker)
  tetap yang bekerja. Overlay dipotong area yang terlihat
  (viewport/navigasi bawah), disembunyikan saat tertutup modal,
  dan dibuang saat pindah halaman. Mode gelap halaman diikuti.
- **Batasan**: kontrol zoom/attribution Leaflet tertutup peta
  native (zoom lewat pinch; attribution Apple tampil dari
  MapKit). Thumbnail peta yang sudah terbakar di canvas/foto
  watermark dropship tidak diganti karena bukan kontainer peta
  hidup. Lokasi pengguna tidak ditampilkan otomatis supaya tidak
  memicu prompt lokasi; marker posisi dari webapp tetap digambar.
  Scanner, kamera foto, printer Bluetooth, Face ID, header, dan
  viewport tidak diubah.

## Perbaikan v1.1.29

- **Navbar bawah sembunyi saat form/keyboard terbuka**: di trip
  kurir dan modul form lain, keyboard iOS terbuka tetapi navbar
  Home/Absen/Scan/Dropship/Resi tetap tampil melayang di tengah
  dan padding bawah untuk navbar membuat halaman jadi panjang
  dengan ruang kosong besar. Sekarang generik semua modul: fokus
  input/textarea/select/contenteditable atau visualViewport yang
  menyusut karena keyboard menyembunyikan navbar bawah dan
  meniadakan padding/spacer bawahnya sementara; blur dan
  keyboard tutup mengembalikan navbar dan padding persis seperti
  semula. Tanpa form yang fokus tidak ada yang diubah. Scanner,
  kamera foto, printer Bluetooth, Face ID, peta, header, dan
  viewport tidak diubah.

## Perbaikan v1.1.30

- **Navbar bawah native**: navbar bawah webapp
  Home/Absen/Scan/Dropship/Resi sekarang digambar **native**
  meniru cara Shisen iOS — kapsul melayang membulat dibungkus
  `VStack { Spacer(); ... }.ignoresSafeArea(edges: .bottom)`,
  rapat 14pt dari tepi fisik bawah mengikuti lengkungan layar
  iPhone, auto-hide saat scroll ke bawah dan muncul lagi saat
  scroll ke atas/berhenti. Desainnya tetap desain web: kapsul
  putih (navy di mode gelap mengikuti tema halaman), ikon +
  label abu, menu aktif biru; ikon SF Symbols yang paling mirip
  ikon web (house, clock, barcode.viewfinder, camera, printer).
- Navbar native hanya tampil di halaman yang webapp-nya punya
  navbar bawah (bukan login/PIN/pengaturan server); navbar web
  disembunyikan dan padding bawah halaman disamakan ke ruang
  kapsul native supaya konten tidak tertutup dan halaman tidak
  memanjang. Navbar web yang sedang disembunyikan webapp
  sendiri (keluhan dashboard: navbar malah hilang) tetap
  terdeteksi dari strukturnya.
- Ketuk menu menjalankan navigasi webapp yang sebenarnya (klik
  tautan navbar web dari DOM, termasuk Scan membuka /scanout);
  status aktif sinkron dari URL/halaman saat ini.
- Sembunyi saat keyboard/form terbuka dan muncul lagi
  sesudahnya, menggantikan perilaku v1.1.29. Scanner, kamera
  foto, printer Bluetooth, Face ID, peta, header, dan viewport
  tidak diubah.

## Perbaikan v1.1.31

- **Navbar bawah native dinamis per role**: webapp punya banyak
  navbar — beda role beda menu yang tampil — jadi menu kapsul
  native tidak lagi tetap Home/Absen/Scan/Dropship/Resi. Bridge
  membaca navbar yang benar-benar dirender webapp untuk role yang
  sedang login dari struktur DOM: label, tautan, urutan, status
  aktif, dan badge apa adanya, berapa pun jumlah menunya. Ikon
  dipetakan dari class ikon webapp (FontAwesome/Bootstrap/
  Lucide/Material) atau kata label ke SF Symbol terdekat; ikon
  yang tidak dikenal memakai ikon generik, menu tidak pernah
  hilang. Layout kapsul menyesuaikan jumlah menu dan label
  terpanjang supaya label tidak terpotong (menu sangat banyak
  bisa digeser mendatar). Ganti role atau halaman dengan navbar
  berbeda, kapsul ikut berubah.
- Tetap seperti v1.1.30: kapsul melayang rapat 14pt dari tepi
  fisik bawah cara Shisen, desain web, hanya di halaman
  ber-navbar (login/PIN tanpa navbar), navbar web disembunyikan
  dan padding bawah disesuaikan, ketuk menu mengklik tautan
  navbar web yang sebenarnya, auto-hide saat scroll dan sembunyi
  saat keyboard/form terbuka. Scanner, kamera foto, printer
  Bluetooth, Face ID, peta, header, dan viewport tidak diubah.

## Perbaikan v1.1.32

- **Navbar bawah native tidak muncul di dashboard (v1.1.31)
  diperbaiki dengan selector persis webapp**: markup asli dari
  repo WMS (`application/views/mobile/sidebar-mobile.php`,
  `theme/css/mobile-app.css`) adalah
  `<nav class="mobile-bottom-nav">` berisi
  `<a class="mobile-nav-item [active] [scan]">`
  `<span class="nav-ico">SVG duotone inline</span><span>Label</span></a>`
  (Dropship ber-`data-nav="dropship"` membuka popup). Bridge
  sekarang mengutamakan selector persis itu tanpa syarat
  skor/posisi/ukuran/jumlah menu; deteksi generik v1.1.31 hanya
  cadangan bila selector persis tidak ada. Penyebab v1.1.31
  gagal pada markup persis ini (dibuktikan jsdom): pengecualian
  leluhur sidebar/drawer/modal/header menolak tautan navbar,
  dan tebakan halaman login menolak halaman apa pun yang punya
  field password di DOM (mis. modal ubah password tersembunyi
  di dashboard); selain itu class `.mobile-nav-item` membuat
  semua ikon terpetakan jadi shippingbox. Sekarang label dibaca
  dari span kedua (bukan `span.nav-ico`), aktif dari class
  `active`, ikon dipetakan dari `data-nav`/href/label, dan
  ketuk menu mengklik item aslinya termasuk popup Dropship.
- **Desain kapsul disamakan dengan web**: kapsul putih radius
  30 (gelap navy `#0F1D3A`), item aktif pill biru muda
  `#E4EFFF` di belakang ikon dengan teks `#1977F2`, nonaktif
  `#5F6F85`; tetap rapat 14pt dari tepi fisik bawah cara
  Shisen, dinamis per role (sales/picker/kasir/basic/admin
  beda menu), login/PIN tanpa navbar, auto-hide saat scroll
  dan sembunyi saat keyboard/form terbuka. Scanner, kamera
  foto, printer Bluetooth, Face ID, peta, header, dan
  viewport tidak diubah.

## Perbaikan v1.1.33

- **Navbar bawah native masih tidak muncul di perangkat
  (v1.1.32 build 131, dashboard + kunjungan)**: audit semua
  gerbang tampil menemukan beberapa yang bisa membuat kapsul
  macet tersembunyi padahal navbar web sudah disembunyikan
  bridge: (1) keadaan fokus editable tidak pernah dibersihkan
  bila elemen form hilang via PJAX tanpa blur; (2) penyusutan
  visualViewport tanpa fokus (header native muncul, safe area,
  baseline dari halaman login full-screen) dianggap keyboard
  terbuka; (3) auto-hide scroll diperpanjang terus oleh event
  scroll kontainer dalam; (4) parse `items` native memakai cast
  bersarang `[[String: Any]]` atas body WKScriptMessage — bila
  gagal, items kosong dan `hasNav` dimatikan. Sekarang: fokus
  dihitung ulang dari `document.activeElement` tiap deteksi,
  keyboard hanya terbuka bila elemen editable benar-benar fokus
  dan viewport menyusut karenanya, auto-hide hanya dari scroll
  dokumen utama dan kedaluwarsa sendiri maks 1,2 detik, parse
  items manual lewat NSArray/NSDictionary, dan detak 1 detik
  menyembuhkan keadaan macet (termasuk bfcache/pageshow).
- **Fallback menu terakhir**: halaman aplikasi mobile yang tidak
  memuat `nav.mobile-bottom-nav` (sebagian halaman kunjungan)
  tetap menampilkan kapsul dari menu terakhir yang diketahui
  role itu (disimpan bridge + native); ketukan menavigasi
  href menu itu. Login/PIN sungguhan (URL auth atau field
  password yang benar-benar terlihat — bukan modal password
  tersembunyi di dashboard) tetap tanpa navbar dan membersihkan
  menu terakhir. Scanner, kamera foto, printer Bluetooth,
  Face ID, peta, header, dan viewport tidak diubah.

## Perbaikan v1.1.34

- **Class `scanner-active` tertinggal menyembunyikan navbar**:
  dari repo WMS, Dashboard dan Kunjungan sama-sama memuat
  `nav.mobile-bottom-nav` tanpa syarat; satu-satunya mekanisme
  shell yang menyembunyikannya adalah class `scanner-active`
  tertinggal di html/body (`mobile-sidebar-main.css`
  `display:none !important`; ditambah JS webapp saat scanner
  kamera dibuka, mis. `comman/code_js.php`,
  `theme/js/mobile-scanner.js`), ditambah
  `infi-native-scanner-active` di `pwa-shell.js`. Bridge navbar
  sekarang mengabaikan kedua class itu untuk deteksi (nav tetap
  dianggap ada) dan membersihkannya bila tidak ada sesi scanner
  native/web yang benar-benar aktif (masa tenggang 1,2 detik
  supaya class yang baru ditambah saat scanner mulai dibuka
  tidak dibuang di tengah pembukaan). Sesi native dibaca dari
  sinyal bridge scanner (`__semogaScannerSessionActive`), sesi
  web dari modal scanner yang benar-benar terlihat. Saat
  scanner benar-benar terbuka kapsul sembunyi; sesudah
  tutup/X kapsul kembali seketika (perubahan class html/body
  memicu deteksi langsung), pembersihan class menyusul.
  Scanner, kamera foto, printer Bluetooth, Face ID, peta,
  header, dan viewport tidak diubah.

## Perbaikan v1.1.35

- **Tab kategori POS terdeteksi sebagai navbar**: di menu POS
  tab kategori barang (Semua, AKI, ASLI, BAN, CAIRAN) ikut
  terdeteksi deteksi generik dan kapsul native menutupi bilah
  keranjang. Koreksi pengguna: tidak semua menu menampilkan
  navbar. Sekarang kapsul native **hanya** dari
  `nav.mobile-bottom-nav` persis yang memang ditampilkan
  halaman itu — deteksi generik dan fallback menu terakhir
  (v1.1.33) dihapus, di JS maupun native. Halaman tanpa navbar
  tetap tanpa kapsul, dan halaman yang sengaja menyembunyikan
  navbar (mis. purchase-add, purchase-invoice, sales-payment:
  `.mobile-bottom-nav { display:none !important }`) dihormati.
  Pengecualian hanya class `scanner-active`/
  `infi-native-scanner-active` tertinggal: sesudah scanner
  tutup kapsul kembali di halaman ber-navbar. Di POS kapsul
  hanya tampil bila POS memang menampilkan
  `nav.mobile-bottom-nav`, tab kategori tetap web seperti
  semula, dan bilah keranjang/checkout fixed yang masuk zona
  kapsul digeser naik ke atas kapsul (dipulihkan saat kapsul
  hilang). Scanner, kamera foto, printer Bluetooth, Face ID,
  peta, header, dan viewport tidak diubah.

## Perbaikan v1.1.36

- **Area putih kosong di atas keyboard**: di Daftar Barang
  dengan keyboard terbuka ada area putih lebar di antara konten
  dan bilah aksesori keyboard (auto-hide navbar sudah oke).
  Penyebabnya penyusutan dobel: SwiftUI ikut mengecilkan frame
  webview setinggi keyboard (safe area keyboard), padahal
  WKWebView sudah menangani keyboard sendiri seperti Safari
  (visual viewport menyusut, input digeser ke atas keyboard).
  Sekarang webview dan kapsul navbar mengabaikan safe area
  keyboard (`.ignoresSafeArea(.keyboard, edges: .bottom)`),
  jadi konten rapat sampai bilah aksesori Done bawaan iOS —
  bilah itu tetap ada untuk menutup keyboard. Ditambah:
  padding bawah halaman untuk navbar dinolkan selama keyboard
  terbuka di halaman apa pun, termasuk halaman tanpa navbar
  (sebelumnya class keyboard hanya dipasang di halaman
  ber-navbar), dan pulih saat keyboard tutup. Auto-hide
  navbar, scanner, kamera foto, printer Bluetooth, Face ID,
  peta, dan header tidak diubah.

## Perbaikan v1.1.37

- **Strip status bar ikut backdrop modal**: saat popup/modal
  webapp terbuka (mis. Pengaturan Printer Kasir di POS), area
  status bar di atas tetap putih terang padahal halaman di
  belakang modal sudah digelapkan backdrop. Sekarang bridge tema
  juga mendeteksi modal/dialog/popup/sheet yang benar-benar
  terbuka dan backdrop yang terlihat di modul mana pun, lalu
  melaporkan warna backdrop-nya (rgba + opacity elemen, termasuk
  wadah modal custom yang sekaligus backdrop-nya). Native
  mencampur warna itu di atas warna strip palette halaman —
  persis seperti backdrop web menggelapkan halaman — dan ikon
  status bar mengikuti luminansi hasil campuran. Modal tutup:
  strip (dan header native) kembali ke warna header/tema
  halaman. Modal scanner/kamera web yang disembunyikan bridge
  native dan sesi scanner/kamera native full-screen tidak
  menggelapkan strip. Header native, navbar bawah, scanner,
  kamera foto, printer Bluetooth, Face ID, peta, dan keyboard
  tidak diubah.

## Perbaikan v1.1.38

- **Pill navbar gaya Shisen**: item aktif navbar bawah native
  sekarang punya latar pill besar membulat memenuhi tinggi
  kapsul (oval lebar di belakang ikon+label aktif, seperti
  navbar Shisen), bukan pill kecil di belakang ikon saja.
  Desainnya tetap desain web WMS: terang kapsul putih, pill
  aktif biru muda #E4EFFF, ikon/teks aktif biru #1977F2; gelap
  kapsul navy #0F1D3A, pill aktif biru lebih terang. Perpindahan
  pill antar menu beranimasi mulus (matchedGeometryEffect +
  spring). Menu tetap dinamis per role.
- **Optimisasi kecepatan** (perilaku tidak berubah): observer
  tema/modal hanya bereaksi pada mutasi yang menyangkut
  tema/modal/backdrop (heartbeat stok/harga POS tidak lagi
  memicu pemindaian modal penuh) dan observasi html/body yang
  dobel dihapus; deteksi navbar memakai tanda tangan menu —
  detak berkala tanpa perubahan melewati kerja berat
  (markSpacers/protectBottomBars/buildItems), pemindaian modal
  scanner di-cache 400ms, observer navbar hanya mutasi
  navbar/cart, dan scheduleDetect jadi throttle (mutasi
  beruntun tidak menunda deteksi tanpa batas); observer header
  awal digabung per frame; prefetch persis menu navbar role
  yang login (bukan daftar label tetap); peta tidak dipindai
  berkala di halaman tanpa peta dan observer peta hanya mutasi
  kontainer peta/modal; pemindaian popup hasil foto dropship
  dilewati bila tidak ada modal terbuka. Scanner, kamera foto,
  printer Bluetooth, Face ID, peta, header, keyboard, dan
  modal tidak diubah perilakunya.

## Perbaikan v1.1.39

- **Auto-hide navbar saat scroll dimatikan**: kapsul navbar
  bawah native sekarang tetap tampil saat scroll ke bawah
  maupun ke atas, atas permintaan pengguna. Seluruh jalur
  `scrollHidden` dihapus dari bridge JS (variabel, listener
  scroll dokumen, timer idle, field pesan) dan dari native
  (state `scrollHidden`, parse handler, syarat tampil).
  Kapsul hanya sembunyi saat keyboard/form terbuka dan saat
  scanner benar-benar terbuka, seperti sebelumnya, dan muncul
  lagi sesudahnya. Scanner, kamera foto, printer Bluetooth,
  Face ID, peta, header, keyboard, dan modal tidak diubah.

## Perbaikan v1.1.40

- **Peta Kunjungan jadi Apple Maps native**: peta kunjungan
  mobile webapp ternyata memakai MapLibre GL v4, bukan Leaflet
  (kontainer `#sales-map` di `#map-view-container`, instance
  `salesMap = new maplibregl.Map(...)`), jadi bridge peta
  v1.1.28 yang hanya kenal Leaflet tidak pernah menggantinya.
  Bridge sekarang mendeteksi MapLibre (`.maplibregl-map` /
  `#sales-map`, instance ditangkap saat `window.maplibregl`
  dimuat, cadangan global `salesMap`) selain Leaflet trip
  kurir (`#liveMap`, `#trip-map`). Pusat/zoom disinkron
  (zoom MapLibre basis tile 512px dikonversi ke basis 256px
  native), marker pelanggan `.customer-map-marker` jadi pin
  merah toko dan lokasi pengguna `.user-location-marker`
  jadi pin biru (koordinat dari instance
  `maplibregl.Marker` tertangkap, cadangan proyeksi DOM),
  garis rute GeoJSON source `route` / layer `route-line`
  digambar dengan warna garis webapp. Ketuk marker pelanggan
  mengklik elemen marker aslinya, ketuk peta diteruskan
  sebagai klik MapLibre (`lngLat`), geser/zoom native
  kembali lewat `jumpTo`.
- **Tombol "Rute Kunjungan" tetap bisa diklik**: tombol HTML
  `#map-route-calc-btn` (dan tombol/popup HTML lain di atas
  peta) dikirim sebagai lubang (holes) overlay — mask
  MKMapView dilubangi di rect tombol dan sentuhannya jatuh
  ke webview. Kontrol zoom/kompas/lokasi/attribution bawaan
  Leaflet/MapLibre disembunyikan (zoom/geser lewat peta
  native, attribution dari MapKit).
- **Peta tidak lagi bertabrakan navbar**: overlay peta
  dipotong di atas kapsul navbar bawah native (cadangan
  92px di halaman ber-navbar; halaman tanpa navbar dan
  keadaan keyboard terbuka tidak dicadangkan), dan
  logo/atribusi MapKit digeser masuk area yang terlihat.
  Scanner, kamera foto, printer Bluetooth, Face ID, header,
  navbar, dan keyboard tidak diubah.

## Perbaikan v1.1.41

- **Halaman terang tidak lagi jadi dark sendiri** (laporan Daftar
  Jual/Detail Penjualan tampil mode dark padahal tema terang):
  webview dipatok ke skema sistem iPhone
  (`overrideUserInterfaceStyle`), jadi `prefers-color-scheme`
  webapp tidak lagi digerakkan deteksi tema native — sebelumnya
  environment colorScheme root (untuk ikon status bar) diwarisi
  webview dan mode otomatis webapp bisa berbalik gelap lalu
  mengunci dirinya. Deteksi gelap/terang bridge tema juga
  sekarang mendahulukan latar halaman terukur; class
  dark/auto-dark yang tertinggal dari halaman/modal sebelumnya
  tidak lagi mengalahkan halaman yang benar-benar terang.
- **Strip atas sama persis warna header halaman** (laporan
  Riwayat Dropship strip abu gelap tidak pas, POS sudah pas):
  bridge tema melaporkan warna header teratas terukur dan strip
  status bar/header native memakainya apa adanya; palette tetap
  hanya cadangan sebelum deteksi pertama.
- **Backdrop hanya modal sungguhan**: deteksi modal diperketat
  ke `.modal.show`/`.modal.in`/`dialog[open]`/
  `[aria-modal="true"]` dan backdrop yang menutupi hampir
  seluruh layar; elemen generik berclass overlay/modal di
  halaman biasa tidak lagi menggelapkan strip. Backdrop halaman
  lama juga dibersihkan saat navigasi commit. Popup POS
  (backdrop sungguhan) tetap menggelapkan strip seperti
  v1.1.37. Scanner, kamera foto, printer Bluetooth, Face ID,
  peta, navbar, dan keyboard tidak diubah.

## Perbaikan v1.1.42

- **Rounded pill navbar dirapikan** (laporan pill aktif terlalu
  bulat/lingkaran dan ujung kapsul terlalu membulat penuh):
  kapsul navbar bawah native sekarang tinggi 64 radius 26 dan
  pill aktif tinggi 50 radius 20 — keduanya di bawah setengah
  tinggi, jadi pill aktif oval memanjang mengikuti lebar item,
  bukan lingkaran, dan ujung kapsul membulat rapi tanpa jadi
  setengah lingkaran. Inset pill dari tepi kapsul seragam 7pt
  di semua sisi (selisih radius kapsul-pill 6, sudut pill
  konsentris dengan sudut kapsul), jarak antar pill 6pt, dan
  ikon+label tepat di tengah pill. Menu tetap dinamis per
  role dan perpindahan pill tetap beranimasi mulus. Scanner,
  kamera foto, printer Bluetooth, Face ID, peta, header,
  keyboard, dan modal tidak diubah.

## Perbaikan v1.1.43

- **Mode light tidak lagi berbalik dark sendiri** (pengguna
  memakai mode light, halaman tiba-tiba jadi gelap): bridge
  tema sekarang membaca preferensi tema pilihan pengguna di
  webapp (`themeMode`/`theme`/`theme_mode` di localStorage,
  cadangan atribut data-theme dan deklarasi color-scheme).
  Pilihan manual light/dark selalu menang: native mematok
  `overrideUserInterfaceStyle` webview mengikuti pilihan itu,
  jadi `prefers-color-scheme` yang dibaca skrip webapp tidak
  pernah melawan mode light, dan deteksi strip/header native
  tidak lagi bisa menggerakkan tema webapp. Mode auto tetap
  mengikuti sistem iPhone. Class `dark-mode`/`light-mode`
  diperlakukan sebagai hasil penerapan tema, bukan pilihan,
  supaya hasil auto tidak mengunci native. Strip atas, navbar
  bawah, dan peta native juga mengikuti preferensi manual
  yang sama. Scanner, kamera foto, printer Bluetooth,
  Face ID, header, keyboard, dan modal tidak diubah.

## Perbaikan v1.1.44

- **Backdrop modal full sampai strip atas**: popup custom gaya
  Tailwind (fixed inset-0 berlatar rgba, mis. Pengaturan
  Printer Kasir POS) sekarang terdeteksi sebagai backdrop,
  jadi strip status bar ikut dipudarkan persis warna
  backdrop, tidak lagi putih di atas halaman yang gelap.
- **UI ganti printer gaya webapp**: pemilih printer Bluetooth
  native jadi kartu putih membulat di latar abu muda, ikon
  printer di kotak biru muda, tombol pill biru "Pilih", dan
  tombol X lingkaran — sama gaya popup POS kita.
- **Tombol X hasil foto dropship selalu keluar dan respon**:
  gerbang modal Bootstrap yang menghalangi penyuntikan X di
  popup custom dicabut, X 48px dengan pointerdown+click,
  dan X yang tersembunyi/tertutup disuntik ulang.
- **Cache ngebut, data tetap fresh**: URLCache diperbesar
  (64MB memori/256MB disk), aset statis
  stale-while-revalidate lewat Cache Storage, halaman menu
  navbar diprefetch saat idle dan saat menu disentuh.
  HTML/data navigasi sungguhan selalu dari server mengikuti
  header cache-nya, jadi transaksi/stok/harga tidak basi.
- **Strip atas persis header di mode gelap**: card/modal-header
  biru terang tidak lagi terbaca sebagai header halaman;
  strip memakai warna header navy/slate yang sebenarnya.

## Perbaikan v1.1.45

- **Blend strip atas konsisten di semua keadaan**: strip
  status bar mengikuti tumpukan elemen yang benar-benar
  menutupi tepi atas viewport. Tanpa popup strip persis
  warna header (Detail Penjualan tidak lagi abu gelap);
  popup apa pun terbuka (Pengaturan Printer Kasir, sheet
  Bagikan Faktur) strip persis warna backdrop-nya; popup
  tutup strip kembali normal seketika. Sheet tertutup
  opacity-0/pointer-events:none tidak lagi terbaca backdrop.
- **Tepi bawah peta rapi di atas navbar**: sudut peta hanya
  membulat di tepi aslinya; tepi bawah yang dipotong di
  atas kapsul navbar lurus dengan garis tepi dan celah 8pt.
- **Marker toko + lokasi pengguna tampil di Apple Maps**:
  koordinat marker MapLibre diaudit — instance dari global
  `salesMarkers`/`userLocationMarker` ikut dibaca, elemen
  marker diperbarui dari `getElement()`, class penanda di
  elemen dalam dikenali, dan pin native diprioritaskan
  tampil.

## Perbaikan v1.1.49

- **Refresh tidak lagi kosong putih**: reload/tarik refresh
  sebelumnya tanpa snapshot (v1.1.46, demi header tidak kedip),
  jadi webview kosong putih selama halaman baru dimuat.
  Sekarang snapshot halaman sebelumnya diambil sebelum reload
  dimulai — indikator refresh webapp ikut tertangkap — dan
  ditahan sampai halaman baru selesai dimuat dan isinya
  benar-benar tampil, lalu dilepas dengan fade halus. Spinner
  native kecil di tengah atas meneruskan indikator refresh
  selama menunggu. Snapshot hanya menutupi area webview dan
  laporan tema tetap dibekukan selama tarikan, jadi header/
  navbar native tidak berkedip. Pengaman 10 detik memastikan
  snapshot tidak menggantung bila navigasi macet; pindah menu
  tetap secepat sebelumnya.

## Perbaikan v1.1.48

- **Keadaan kamera tidak bocor antar sesi**: AVCaptureDevice adalah
  objek bersama, jadi kunci fokus ketuk, zoom, titik
  fokus/exposure, bias exposure, dan rentang fokus kamera foto
  (bukti dropship/sejenis) menempel ke scanner berikutnya dan
  membuatnya blur — begitu juga sebaliknya. Sekarang tiap sesi
  dibuka, diganti kamera, diulang (Ambil Ulang), dan ditutup,
  keadaan perangkat direset eksplisit: zoom kembali 1x,
  fokus/exposure/white-balance continuous di tengah, bias 0,
  rentang fokus sesuai modul (scanner prioritas dekat, foto
  normal), senter mati. Ketuk fokus kamera foto juga kembali
  continuous sesudah 1,2 detik.
- **Tombol zoom 0,5 / 1 / 2 di kamera foto native**: kapsul gaya
  kamera iOS di atas tombol jepret, pilihan aktif lingkaran
  putih. Kamera belakang memakai kamera virtual
  triple/dual-wide/dual supaya lensa 0,5x ultra-wide dan 2x
  benar-benar bisa dipilih; tombol hanya tampil sesuai lensa
  yang tersedia di perangkat (kamera depan satu lensa tanpa
  bar zoom). Cubit zoom tetap bisa, dan tanda pilihan mengikuti
  zoom saat ini.

## Perbaikan v1.1.47

- **Scanner native tidak blur lagi**: fokus/exposure scanner dulu
  tidak disetel sama sekali, jadi bisa mewarisi kunci fokus kamera
  foto dan berburu pelan. Sekarang continuous auto focus + exposure
  di tengah, smooth AF dimatikan (kunci fokus cepat), rentang fokus
  diprioritaskan jarak dekat, kamera virtual triple/dual-wide
  dipakai supaya iPhone bisa fokus makro barcode dekat, ketuk layar
  untuk fokus (indikator kuning) lalu kembali continuous, cubit
  untuk zoom sampai 4x, dan perubahan area subjek memicu fokus
  ulang. Buka-ulang sesudah X tidak berubah.

## Perbaikan v1.1.46

- **Header tidak kedip saat tarik refresh**: selama halaman
  ditarik ke bawah dari posisi atas, laporan tema dibekukan
  (probe tepi atas sedang membaca latar/indikator refresh,
  bukan header sebenarnya), dan reload hasil tarik refresh
  tidak lagi memakai snapshot crossfade di bawah header
  native. Strip/header stabil selama tarikan, refresh tetap
  jalan, laporan tema dilanjutkan sesudah jari lepas.

## Perbaikan v1.1.50

- **Zoom kamera foto 0,5 / 1 / 2 mulus seperti kamera native**:
  rate ramp lama 4 octave/detik membuat perpindahan lensa
  terasa melompat. Sekarang rate dihitung dari jarak zoom
  supaya perpindahan selalu sekitar 0,55 detik, ramp lama
  dibatalkan sebelum ramp/cubit baru, tanda pilihan mengikuti
  target sejak ketukan dan diperbarui selama ramp berjalan
  (KVO videoZoomFactor) dengan fade singkat.
- **Loading refresh tidak dobel**: indikator loading bawaan
  web saat tarik refresh disembunyikan (selector class yang
  lazim + pengenalan elemen indikator custom di tengah atas
  saat tarikan), jadi yang tampil hanya spinner native di
  atas snapshot reload.
- **Fade popup mulus**: alpha backdrop popup disampel selama
  transisi fade web (0–500ms sesudah ketukan/Escape) dan
  perubahan warna strip/header native dianimasikan 0,28
  detik, jadi strip mengikuti pudar backdrop bertahap, tidak
  melompat patah saat popup dibuka/ditutup.
- **Header native konsisten**: header mobile sederhana
  (judul + tombol kembali/menu + aksi ikon yang dikenali
  seperti bell/avatar/plus/cari/scan) sekarang diganti header
  native dengan desain sama persis web, ketukan diteruskan ke
  elemen web aslinya; header kompleks (POS, input cari, pill
  teks, ikon tak dikenal) tetap header web. Transisi judul/
  aksi antar halaman fade 0,25 detik dan warna header/strip
  beranimasi, tidak kedip atau ganti warna patah.
- **Layout Ganti Printer rapi**: kartu perangkat sekarang
  subview dengan constraint (margin 16pt dari tepi layar,
  jarak antar kartu konsisten 10pt), pill Pilih di dalam
  kartu kanan dengan margin 16pt, dan label nama/sinyal
  tidak pernah menabrak pill. Dulu kartu dibuat menggeser
  frame contentView sehingga melebar keluar layar dan pill
  accessory berada di luar kartu.

## Perbaikan v1.1.51

- **Navbar tidak dobel lagi**: navbar web
  (`nav.mobile-bottom-nav`) sekarang selalu tersembunyi oleh
  CSS menyeluruh yang dipasang sejak documentStart, sebelum
  lukisan pertama. Dulu hanya nav yang sempat ditandai
  deteksi yang disembunyikan, jadi duplikat hasil render
  ulang atau nav yang muncul lagi saat popup/modal dibuka
  (mis. Data Dropship) tampil berdampingan dengan kapsul
  native. Deteksi halaman yang sengaja tanpa navbar tetap
  bekerja lewat pengukuran probe sinkron, dan semua nav
  ditandai, bukan hanya yang dipilih.
- **Tombol Kamera dropship seketika**: begitu form Data
  Dropship tampil, sesi kamera native dipanaskan lebih dulu
  di latar belakang (konfigurasi + startRunning), jadi
  ketukan Kamera tinggal menampilkan preview yang sudah
  hidup tanpa jeda. Kamera hangat yang tidak dipakai dibuang
  sesudah 60 detik dan perangkat dikembalikan netral;
  prompt izin tidak pernah muncul hanya karena form dibuka.
  Sampel fade strip juga tidak lagi berjalan pada ketukan
  Kamera/Ambil Ulang.
- **Fade strip barengan backdrop**: laporan tema kini
  tepi-depan seketika (dulu menunggu timer 30ms), sampel
  transisi dirapatkan sejak frame pertama, ambang alpha
  awal diturunkan, dan strip native menerapkan alpha
  backdrop seketika tanpa animasi 0,28 detik yang membuat
  strip selalu tertinggal. Transisi putih ke pudar tidak
  lagi terlihat terpisah dari backdrop popup.

## Perbaikan v1.1.52

- **Daftar Ganti Printer hanya menampilkan printer**: dulu semua
  perangkat Bluetooth LE di sekitar ikut tampil (MacBook,
  gimbal, perangkat tanpa nama, dan lain-lain) karena webapp
  meminta `acceptAllDevices`. Sekarang pemilih hanya
  menampilkan perangkat yang mengiklankan service printer
  thermal BLE yang dikenal (18F0, FF00, FFE0, FFF0, AE30,
  ISSC `49535343…`, Nordic UART `6E400001…`) atau service
  non-generik dari filter webapp, yang namanya dikenal sebagai
  printer (mis. RPP02N, POS-58, XP-…, MTP-…), yang cocok
  dengan filter nama eksplisit webapp, dan printer tersimpan.
  Service standar generik (rentang 18xx seperti baterai 180F)
  tidak dihitung sebagai bukti printer. Pemindaian tetap tanpa
  filter service CoreBluetooth supaya printer yang tidak
  mengiklankan UUID service-nya (termasuk RPP02N) tetap
  ketemu dari namanya. Printer tersimpan tidak berubah:
  tombol Sambungkan tetap menyambung ulang seperti sebelumnya.

## Perbaikan v1.1.53

- **Transisi sheet/popup mulus**: sheet Bagikan Faktur dan
  popup lain tidak lagi patah-patah saat dibuka/ditutup.
  Penyebabnya sampel alpha backdrop lama berjalan tiap
  16ms dan tiap sampel memindai penuh (probe elemen tepi
  atas, opacity banyak elemen, warna header) di main
  thread yang sama dengan animasi transform/opacity
  sheet web, ditambah pemindaian tombol dropship di
  tengah animasi. Sekarang selama transisi alpha backdrop
  dibaca per frame dari elemen backdrop ter-cache saja
  (tanpa layout/probe/pindai header), dikuantisasi 0,01,
  mutasi style transform sheet tidak memicu pemindaian,
  backdrop + kartu sheet dinaikkan ke layer kompositor
  (`will-change`) selama transisi lalu dilepas, dan
  pemindaian dropship ditunda sampai animasi selesai.
  Strip atas tetap memudar barengan backdrop, dan satu
  pemindaian penuh sesudah transisi merekonsiliasi
  keadaan akhir.

## Perbaikan v1.1.54

- **Pudar full sampai strip jam saat sheet terbuka**: sheet
  Bagikan Faktur backdrop blur+pudarnya menutupi halaman,
  tapi strip status bar/jam tetap putih. Penyebabnya deteksi
  backdrop melewatkan lapisan sheet ini: backdrop
  click-through (`pointer-events: none`, klik ditangani
  wadahnya) tidak muncul di probe `elementsFromPoint` dan
  ditolak syarat menerima sentuhan, probe yang melihat
  header opak lalu berhenti tanpa memeriksa detektor lain,
  dan warna pudar yang digambar lewat gradient/
  pseudo-element `::before`/`::after`/`backdrop-filter`
  tidak terbaca dari `backgroundColor` wadah transparan.
  Sekarang `pointer-events` tidak lagi jadi syarat backdrop
  (lapisan tertutup dibedakan dari opacity efektif/
  visibility), probe header opak tidak menghentikan
  detektor class/wadah, anak absolute inset-0 di dalam
  wadah fixed transparan ikut diperiksa, dan warna backdrop
  dibaca dari background, gradient, pseudo-element, dan
  lapisan blur full-screen.
- **Transisi warna strip rapi seirama fade web**: cache
  backdrop basi dari popup lama tidak lagi mengunci jalur
  cepat transisi ke backdrop null (yang membuat strip baru
  berubah sesudah transisi selesai, lompat/delay nampak);
  backdrop baru dicari paling rapat 32ms sampai ketemu lalu
  alpha-nya disampel per frame dan dikuantisasi 0,005.
  Warna strip tetap hasil campuran persis backdrop di atas
  warna header halaman, berubah bertahap barengan fade
  backdrop, dan rekonsiliasi berkala 2 detik memastikan
  sheet yang dibuka tanpa ketukan yang terbaca tetap
  membuat strip menyatu.

## Perbaikan v1.1.55

- **Cara lain pudar strip: lapisan overlay native**: sampling
  warna/alpha backdrop dari JS per frame (v1.1.37–1.1.54)
  dibuang karena di perangkat tetap terasa patah/delay —
  JS, bridge, dan render SwiftUI selalu tertinggal dari fade
  web. Sekarang bridge tema hanya melaporkan popup
  BUKA/TUTUP beserta warna dan alpha target backdrop sekali
  per perubahan keadaan (deteksi pada 16/90/380ms sesudah
  ketukan, ketukan Tutup/Batal/X/backdrop dan Escape
  langsung melaporkan tutup), lalu lapisan hitam tembus
  pandang native di atas strip status bar + header native
  dianimasikan SwiftUI sendiri (easeInOut 0,30 detik masuk,
  0,28 detik keluar) seirama fade popup web, mulus 60fps.
  Warna strip dasar tidak lagi diganti per frame; ikon
  status bar mengikuti luminansi sesudah overlay.
- **Kamera foto native ringan**: preset sesi `.photo`
  (preview resolusi sensor penuh) diganti `.high` 1080p
  seperti scanner dengan preview dibatasi 30fps; hasil
  jepret tetap maks 2560px dari daftar resmi perangkat
  (hasil akhir maks 1920px). KVO `videoZoomFactor` yang
  menganimasikan tombol zoom tiap perubahan faktor selama
  ramp/cubit dibuang — tanda pilihan hanya beranimasi bila
  pilihan berganti, ramp preset 0,35 detik, cubit
  diterapkan paling rapat tiap 16ms. Sesi dikonfigurasi
  sekali lalu dipakai ulang antar buka (buka berikutnya
  hanya `startRunning`), preview layer dibuat sekali,
  reset perangkat berjalan di antrean sesi bukan main
  thread, prewarm mulai sejak `pointerdown` tombol
  Kamera/selfie dan hanya memeriksa node DOM yang baru
  muncul (bukan menyapu semua tombol tiap mutasi).

## Perbaikan v1.1.56

- **Cancel kamera foto tidak nyangkut**: penyebabnya sesi
  kamera yang dipakai ulang (v1.1.55) — `viewDidLoad` hanya
  jalan sekali sedangkan sesi dihentikan tiap cancel/simpan,
  jadi buka berikutnya menampilkan frame beku; gesture
  ketuk/cubit di view induk juga bisa membatalkan sentuhan
  tombol X, dan callback digantungkan pada completion
  dismiss. Sekarang sesi yang sudah dikonfigurasi dijalankan
  lagi di `viewWillAppear`, gesture tidak membatalkan
  sentuhan tombol, X selalu paling atas, dan semua jalur
  selesai (cancel kamera, X hasil foto, Simpan, foto tanpa
  preview) lewat satu `finishSession` idempoten: dismiss
  seketika tanpa menunggu animasi/sesi berhenti, callback
  cancel/foto diserahkan tepat sekali ke webapp, dan
  watchdog mengulang dismiss lewat presenter bila dismiss
  pertama gagal. Kamera hangat/prewarm yang sedang tampil
  tidak boleh dibuang timer atau direset prewarm terlambat;
  di sisi bridge, callback hanya diterima dari kamera yang
  sedang tampil dan flag presentasi basi direset supaya
  buka-ulang tidak terkunci.

## Perbaikan v1.1.57

- **Pindah menu lebih ngebut, mengejar rasa PWA**: audit jalur
  pindah halaman menemukan tiga beban yang tidak perlu.
  (1) Prefetch lama justru memperlambat: tiap halaman selesai
  dimuat ia me-fetch ulang sampai 60 aset statis untuk Cache
  Storage yang tidak dipakai WKWebView menyajikan halaman,
  plus fetch HTML penuh sampai 8 halaman menu — semua berebut
  koneksi/CPU/server dengan ketukan menu berikutnya. Sekarang
  tidak ada fetch latar belakang; hanya `rel=prefetch`
  prioritas terendah untuk menu navbar saat idle/tautan yang
  disentuh dan `preconnect` ke origin lintas-domain yang
  sudah dipakai halaman. Navigasi sungguhan tetap dari server,
  data tetap fresh. (2) Bridge Bluetooth, passkey, dan peta
  native (±71 KB JS) dulu di-parse di setiap halaman pada
  documentStart; sekarang hanya stub kecil yang menjaga
  permukaan API-nya, skrip penuh disuntik sekali saat
  benar-benar dibutuhkan (printer POS, toggle biometrik,
  halaman berpeta — instance peta yang terlanjur dibuat
  dicatat stub dan didaftarkan skrip penuh). (3) Kerja
  berkala diringankan: pemindaian tombol hasil foto dropship
  tidak lagi menyapu semua tombol tiap detik, interval
  tema/navbar/peta berhenti saat halaman tersembunyi, dan
  halaman tanpa peta tidak dipindai kontainernya berkala.
- **Rasa instan**: pill navbar berpindah segera saat menu
  diketuk (optimistis, keadaan webapp tetap memutuskan akhir
  dan pill kembali sendiri bila ketukan ternyata membuka
  popup), dan snapshot halaman lama mulai memudar tepat saat
  halaman baru commit, tanpa jeda tahan 0,08 detik.

## Perbaikan v1.1.58

- **Header tidak berkedip lagi tiap pindah menu**: penyebabnya
  animasi fade header native (judul/aksi/warna, v1.1.50) yang
  berjalan di setiap pergantian state header — dan state itu
  memang berganti di setiap halaman, jadi header terlihat
  berkedip. Semua animasi/transisi header dicabut, header
  diam stabil dan isinya berganti seketika. State header/
  navbar yang sama tidak lagi memicu render ulang, dan warna
  strip terukur yang nyaris sama antar halaman (putih
  nyaris-putih, navy nyaris-sama) dipatok ke palette tetap
  supaya strip tidak berubah warna tiap menu. Snapshot
  halaman lama juga tidak lagi memudar tepat di commit
  (membuka halaman belum ter-render, header web sempat
  terlihat lalu diganti native); sekarang ditahan sampai
  dokumen interactive/complete lalu memudar cepat.
- **Pindah menu lebih ngebut**: bridge scanner native
  (±108 KB, terbesar dari semua bridge) dulu di-parse di
  setiap halaman pada documentStart; sekarang stub kecil
  menjaga `getUserMedia` — panggilan video pertama
  memuat skrip penuh lalu meneruskannya, ketukan tombol
  scan/kamera dan halaman bertombol scan memuatnya lebih
  awal saat idle. Deteksi header dini tidak lagi memindai
  header/brand/semua tautan tiap frame selama parse, layout
  mobile/login yang sudah diputuskan tidak dideteksi ulang,
  dan detak berkala tema/navbar diperjarang (2→5 detik,
  1→2,5 detik; peristiwa popup/keyboard/scanner tetap
  seketika lewat observer/ketukan).

## Perbaikan v1.1.59

- **Kecepatan cara Shisen (keep-alive tab)**: Shisen ngebut
  karena tab SwiftUI-nya dipertahankan hidup — pindah tab
  menukar view yang sudah jadi, data menyusul async. Cara
  yang sama sekarang dipakai wrapper ini atas permintaan
  pengguna (arah keep-alive pernah ditolak 2026-12-22
  karena kedip; kali ini dibuat tanpa kedip/putih). Satu
  WKWebView per menu navbar role yang sedang login
  dipertahankan hidup di tumpukan dengan frame yang sama
  persis (yang aktif opacity 1, sisanya opacity 0 tanpa
  sentuhan), jadi pindah menu menukar halaman yang sudah
  jadi seketika tanpa muat ulang, layout, atau repaint —
  scroll, form, popup, dan riwayat back tiap menu utuh
  seperti tab Shisen. Menu lain di-prewarm satu per satu
  saat idle sesudah halaman pertama selesai, jadi ketukan
  pertama pun seketika; menu scanner tidak di-prewarm
  (halamannya auto-start kamera, ketukan pertamanya
  memakai jalur pending: halaman lama tetap tampil sampai
  halaman tujuan selesai, lalu tukar), dan menu popup
  ber-`data-nav` (Dropship) tetap memakai klik web
  aslinya. Header/navbar/tema tiap halaman di-cache dan
  dipulihkan seketika saat menu ditukar, jadi chrome
  native diam dan tidak berkedip menunggu deteksi DOM.
- **Data tetap fresh**: halaman yang ditampilkan lagi
  sesudah basi (>15 detik) di-refresh di latar belakang
  sesudah tampil — reload ditutupi snapshot halaman yang
  sama, jadi yang terlihat konten lama lalu berganti
  fresh tanpa putih. Refresh dilewati bila ada modal,
  form terisi, atau keyboard, dan di halaman POS/scan
  yang datanya sudah live (heartbeat/scanner). Menu yang
  halamannya sudah bergeser ke detail kembali ke akar
  menu saat diketuk, login/logout membuat halaman latar
  basi, ganti server/Coba Lagi mereset pool, batas
  6 halaman (LRU dibuang), dan peringatan memori
  membuang semua halaman latar.
- **Halaman latar tidak boleh mengganggu**: hanya halaman
  aktif yang boleh memunculkan scanner, kamera foto,
  pemilih printer, Face ID, dialog JS, overlay Apple
  Maps, dan membuka aplikasi luar; halaman latar yang
  auto-start kamera dijawab batal, izin media ditolak,
  dan watch GPS-nya dihentikan saat disembunyikan.
  Scanner/kamera/printer/peta/popup halaman aktif tidak
  berubah perilakunya.

## Perbaikan v1.1.60

- **Ringan seperti Shisen**: v1.1.59 terasa lemot dan makan
  RAM besar karena sampai 6 WKWebView hidup sekaligus,
  semuanya di-prewarm sesudah login, dan halaman latar
  hanya opacity 0 — tetap di-composite GPU dan
  `document.hidden` tetap false, jadi heartbeat, observer,
  dan interval semua halaman latar terus jalan. Sekarang:
  pool dibatasi maks 3 halaman, prewarm semua menu
  dimatikan (menu belum pernah dibuka memakai jalur
  pending, halaman lama tetap tampil), halaman latar
  disembunyikan sungguhan (`isHidden`) sehingga WebKit
  menghentikan render/rAF dan men-throttle timer-nya,
  halaman latar tidak dipakai >90 detik dibuang agresif,
  kamera hangat + snapshot halaman yang disembunyikan
  dibersihkan, interval bridge dropship berhenti saat
  halaman hidden, dan cache HTTP diperkecil
  (16 MB memori / 128 MB disk). Bolak-balik menu terakhir
  tetap tukar seketika tanpa muat ulang, data tetap
  di-refresh di latar belakang sesudah tampil, dan
  scanner/kamera/printer/peta/popup halaman aktif tidak
  berubah.
- **Kamera dropship jernih sekelas PWA**: preset sesi
  kembali `.photo` (preset `.high` v1.1.55 membatasi
  dimensi foto format aktif ke resolusi video, hasil
  buram), dimensi tangkapan terbesar resmi perangkat
  maks 4032 px (12 MP), prioritas kualitas jepret
  `.quality`, fokus+eksposur dikunci dan ditunggu selesai
  menyesuaikan (maks 0,7 detik) sebelum jepret, hasil
  akhir maks 2560 px JPEG 0,92 (bukan 1920 px/0,85)
  supaya tetap jernih sesudah watermark webapp. Preview
  tetap ringan: cap 30fps, sesi pakai ulang, tanpa KVO
  zoom.

## Perbaikan v1.1.61

- **Rangka di-cache, data saja yang fresh** (arahan
  pengguna): pill navbar sudah ngebut berpindah tetapi
  konten tertinggal delay parah. Penyebabnya menu yang
  belum pernah dibuka menunggu `didFinish` (semua
  aset+data selesai) sebelum konten diganti, rangka menu
  dibuang sesudah 90 detik tidak dipakai (v1.1.60)
  sehingga harus muat rangka lagi dari nol, snapshot
  menahan konten lama sampai dokumen interactive, dan
  refresh latar me-reload seluruh halaman di belakang
  snapshot sampai complete. Sekarang rangka tiap menu
  navbar di-cache hidup di pool (maks 6, dimuat satu per
  satu saat idle, halaman latar `isHidden` sungguhan
  sehingga tidak render/timer, prewarm menu lain
  dibatalkan begitu pengguna mengetuk menu), ketukan menu
  menukar konten SEKETIKA mengikuti pill — rangka
  ter-cache langsung tampil, rangka yang masih dimuat
  melukis progresif di tempatnya — snapshot dilepas tepat
  di commit tanpa poll, dan data halaman basi di-refresh
  di latar belakang sesudah rangka tampil: hook refresh
  data webapp (`refreshData`/`loadData`/sejenisnya atau
  event `semoga:refresh-data`) bila ada sehingga rangka
  tidak dimuat ulang sama sekali, reload tanpa snapshot
  penahan bila tidak ada. Modal/form terisi dan halaman
  live POS/scan tetap tidak di-refresh paksa,
  scanner/kamera/printer/peta/popup tidak berubah.

## Perbaikan v1.1.68

- **Hasil kamera jernih lagi sekelas PWA di semua zoom
  0,5/1/2**: sesudah zoom diperbaiki hasil jadi buram.
  Penyebabnya tiga: (1) zoom 1x dipasang persis di titik
  peralihan lensa kamera virtual sehingga bisa tetap memakai
  ultra-wide yang di-crop digital 2x — sekarang 1x dipasang
  sedikit di atas titik peralihan supaya lensa utama wide
  yang dipakai; (2) dimensi jepret dibatasi 2560 px lalu
  hasil akhir diperkecil 1920 px JPEG 0,85 — sekarang
  tangkapan resmi terbesar maks 4032 px (12 MP), hasil akhir
  maks 2560 px JPEG 0,92, prioritas kualitas `.quality`;
  (3) jepret langsung saat fokus masih berburu sesudah ganti
  zoom/lensa — sekarang ramp zoom diselesaikan ke target dan
  fokus+eksposur dikunci ditunggu selesai menyesuaikan
  (maks 0,8 detik) sebelum jepret, smooth AF dimatikan
  supaya fokus cepat menetap. Basis disinkronkan dari push
  pengguna v1.1.67.

## Perbaikan v1.1.69

- **Build error v1.1.68 diperbaiki**: kunci eksposur
  sebelum jepret memakai case `.autoExposure` yang tidak
  ada di `AVCaptureDevice.ExposureMode` (baris 732-733
  NativePhotoCameraView.swift) — diganti case valid
  `.autoExpose` (eksposur otomatis sekali lalu terkunci,
  sama seperti jalur ketuk fokus scanner), ditunggu
  selesai menyesuaikan lewat `isAdjustingExposure`
  sebelum jepret. Enum AVCapture lain di file kamera dan
  scanner diaudit: `.autoFocus`/`.continuousAutoFocus`,
  `.continuousAutoExposure`, `.continuousAutoWhiteBalance`,
  `.quality`, flash `.on`/`.auto`, preset `.photo`/`.high`,
  orientasi `.portrait` semuanya case valid.

## Perbaikan v1.1.70

- **Hasil kamera dropship masih buram ditelusuri ke rantai
  penyerahan foto**: foto yang diserahkan memang dari
  AVCapturePhotoOutput, tetapi sebelum sampai webapp
  tangkapan 4032 px diperkecil thumbnail ImageIO ke
  2560 px (filter thumbnail lunak) lalu di-encode ulang
  JPEG 0,92; canvas watermark webapp 1440x2560 kemudian
  mengambil crop tengah pas 1440 px lebar 1:1 dan encode
  lagi 0,9 — tiga kali kehilangan, tanpa supersampling,
  jadi hasil akhir lunak dibanding PWA. Sekarang
  tangkapan diserahkan pada resolusi penuhnya: JPEG asli
  apa adanya bila sudah tegak, atau dirender tegak pada
  ukuran piksel asli (maks sisi 4032) JPEG 0,95 sekali
  bila orientasi EXIF miring; canvas men-downscale
  potongan 2268 px ke 1440 px sehingga jernih. Preview
  native tetap thumbnail 1080 px.
- **Fokus shutter disamakan PWA**: kunci one-shot
  `.autoFocus`/`.autoExpose` tepat saat shutter
  (v1.1.68) dicabut — mengganti mode memicu AF berburu
  ulang dan `isAdjustingFocus` bisa masih false sesaat
  sebelum hunt mulai, sehingga jepret terjadi di tengah
  perburuan. Sekarang fokus continuous yang sudah
  menetap yang dijepret (seperti getUserMedia PWA);
  penyesuaian yang sedang berjalan sesudah ganti
  zoom/lensa tetap ditunggu menetap (maks 1,2 detik,
  jeda minimum 0,25 detik sesudah ramp zoom selesai).
  Stabilisasi gambar diam diaktifkan bila didukung,
  untuk jepret malam/dalam ruangan.

## Perbaikan v1.1.71

- **Respon scanner/kamera dikebutkan, fokus sesudah hasil**:
  delay parah sesudah scan berhasil dan sesudah ambil gambar
  ditelusuri ke jalur hasil, bukan deteksinya. Scanner:
  callback deteksi pindah dari main ke antrean khusus,
  callback ke webapp + dismiss jalan sebelum bunyi/getaran,
  evaluasi JS hasil sinkron di main (tidak antre runloop),
  cleanup modal/observer/sapuan sesudah injeksi berhasil
  seketika (dulu sesi visual hidup 700-1100 ms berebut main
  thread dengan halaman hasil), reject promise 450->60 ms,
  reset perangkat saat dismiss async di antrean sesi.
  Kamera: preview hasil jepret tampil dulu seketika tanpa
  fade, data resolusi penuh diproses menyusul di latar
  belakang (Simpan yang diketuk lebih dulu diantrekan,
  kejernihan v1.1.70 tidak berubah), Simpan/X/Ambil Ulang
  tanpa animasi dengan callback sebelum dismiss, penyerahan
  data URL tanpa salinan JSON multi-MB, jeda tetap jalur
  foto getUserMedia dipangkas, penantian fokus shutter
  diperapat (polling 16 ms, batas 0,6 detik; fokus menetap
  jepret seketika).
- **Buka seketika + tombol merespons saat disentuh**:
  scanner sekarang ikut dipanaskan sejak pointerdown tombol
  scan (seperti kamera foto sejak form tampil, prewarm
  dropship 350->50 ms), preview layer kedua kamera
  terpasang sejak viewDidLoad sebelum konfigurasi sesi
  selesai. Semua tombol scanner/kamera (X, shutter, zoom
  0,5/1/2, senter, ganti kamera, Ambil Ulang, Simpan)
  bereaksi pada touch-down, dan gesture ketuk-fokus/cubit
  tidak lagi menahan atau membatalkan sentuhan tombol.

## Perbaikan v1.1.72

- **Error build invalid escape sequence diperbaiki**:
  regex `/\s+/g` di bridge prewarm pointerdown
  (WebView.swift baris 3448) tertulis dengan backslash
  tunggal di dalam string multilini Swift, sehingga
  compiler menolaknya. Sekarang ditulis `\\s` di
  sumber Swift supaya JS yang dihasilkan tetap
  `/\s+/g`. Escape tunggal `\"` yang tidak perlu di
  selector viewport juga dihilangkan. Audit seluruh
  string multilini di semua file Swift: backslash
  tunggal tersisa 0, jadi error kelas ini tidak
  muncul lagi di bridge JS lain.

## Perbaikan v1.1.89

- **Overlay feedback Scan Out / Sortir Pengiriman tampil di
  kamera native**: cara lama hanya membaca dua ID tebakan
  (`#scannerFeedback.visible`, `#statusToast`) sehingga
  feedback duplikat/tidak ditemukan webapp tidak pernah
  sampai ke kamera. Sekarang hasil dibaca dari respons AJAX
  webapp (fetch/XHR, JSON status/message), elemen
  feedback/toast/alert apa pun yang baru muncul/berubah
  dibanding baseline sebelum injeksi, dan elemen berteks
  frasa hasil (duplikat, tidak ditemukan, berhasil, dll.)
  — dipantau poll 100 ms + MutationObserver sampai 8 detik
  sesudah injeksi. Notifikasinya tampil langsung sebagai
  overlay kartu besar di tengah kamera seperti modul
  webapp-nya (hijau berhasil, kuning duplikat, merah tidak
  ditemukan), denyutan mengikuti hasil.
- **Continuous hanya modul yang butuh**: POS tambah barang,
  Scan Out, dan Sortir Pengiriman scan beruntun tanpa
  keluar kamera (keluar hanya lewat X), seperti scanner
  pada umumnya. Modul scanner lain sekali scan langsung
  keluar seperti semula. Konteks continuous ditentukan
  bridge JS dari path/judul halaman.

## Perbaikan v1.1.90

- **Teks overlay feedback scanner bersih dari HTML mentah**:
  overlay duplikat/tidak ditemukan sudah tampil di kamera
  native, tetapi detailnya menampilkan tag mentah dari
  pesan webapp, mis. `⚠️ <b>No. pesanan tidak
  ditemukan.</b><br><span style='font-size:0.85rem;'>…`.
  Sekarang teks dibersihkan dua lapis sebelum tampil:
  bridge JS (`cleanFeedbackText` di WebView.swift) men-decode
  entity HTML lalu men-strip semua tag (`<br>`/penutup blok
  jadi spasi) pada jalur respons AJAX, elemen DOM, dan
  pengiriman ke native; native (`cleanFeedbackText` di
  NativeScannerView.swift) membersihkan lagi judul/detail
  di `showFeedback` sebagai penjaga terakhir, termasuk
  untuk jembatan eksplisit dari kode web. Simbol
  peringatan/centang di awal pesan juga dibuang karena
  ikon overlay sudah menunjukkannya. Hasilnya overlay
  menampilkan teks bersih, mis. "No. pesanan tidak
  ditemukan. Cek kembali kode pesanan…".

## Perbaikan v1.1.91

- **Overlay feedback tidak lagi dobel dan selalu tampil
  setiap hasil scan**: judul dan detail yang sama persis
  (mis. "Tidak Ditemukan" tampil dua kali dari jembatan
  web) sekarang cukup tampil sekali sebagai judul; detail
  yang lebih informatif tetap ditampilkan dan pengulangan
  judul di awal detail dibuang. Dedupe ini jalan dua lapis:
  bridge JS (`dedupeFeedbackDetail` di WebView.swift) dan
  native (`dedupeFeedbackDetail` di NativeScannerView.swift)
  sebagai penjaga terakhir.
- **Setiap barcode yang dibaca langsung dicek dan
  feedback-nya tampil saat itu juga**: kode yang sama hanya
  ditahan selama masih terus di depan kamera; begitu sempat
  hilang lalu dibaca lagi, itu scan baru yang langsung
  dicek (jeda telan 2 detik lama dibuang). Jembatan
  eksplisit `window.InfiNativeScannerFeedback` kini
  didefinisikan native di documentStart tanpa anti-dobel
  berbasis waktu — setiap hasil yang dikirim web langsung
  tampil, termasuk hasil sama beruntun, dan deteksi
  otomatis tidak mengirim overlay kedua untuk scan yang
  sama. Hasil sama beruntun yang toast webapp-nya tampil
  lagi persis seperti sebelumnya juga tidak lagi tertelan
  baseline: sesudah jeda singkat tanpa hasil AJAX/jembatan,
  elemen feedback spesifik itu ditampilkan lagi sebagai
  overlay. Overlay selalu mengulang pop-nya dari awal pada
  setiap hasil (juga saat hasil sebelumnya masih tampil),
  dan timer sembunyi hasil lama tidak bisa menyembunyikan
  overlay hasil yang lebih baru. Anti-dobel native hanya
  menahan kejadian sama yang terkirim dua jalur sekaligus
  dalam 0,25 detik.

## Perbaikan v1.1.92

- **Feedback scanner cepat dan muncul setiap scan, tidak
  lagi bergantian** (sebelumnya: scan pertama notif keluar,
  scan kedua hanya suara tick, scan ketiga notif lagi).
  Penyebabnya berlapis: helper jembatan di kode web bisa
  menimpa `window.InfiNativeScannerFeedback` native dengan
  versi ber-anti-dobel waktu sehingga hasil beruntun
  tertelan; fallback toast tak berubah baru dilaporkan
  sesudah 900 ms sehingga scan berikutnya yang datang lebih
  cepat me-reset jendela pantau; dan pindaian feedback
  memindai semua div/span/p halaman tiap poll 100 ms
  (termasuk sebelum injeksi) sehingga feedback terasa
  lambat. Sekarang versi native jembatan tidak bisa
  ditimpa helper web (getter selalu mengembalikan versi
  tanpa anti-dobel), baseline dan poll awal hanya memindai
  elemen feedback spesifik (pindaian generik menyusul
  sesudah 300 ms), poll diperapat 33 ms dengan throttle
  16 ms, fallback hasil sama beruntun dilaporkan sesudah
  220 ms, jeda antar-scan native diperapat, dan anti-dobel
  overlay native hanya 0,1 detik untuk kiriman dua jalur
  sekaligus.
- **Layar tidak sleep selama kamera ready**: idle timer
  dimatikan saat kamera scanner maupun kamera foto tampil
  (`viewWillAppear`) dan dihidupkan lagi sesudah kamera
  ditutup (`viewWillDisappear`), jadi HP yang dipakai
  sebagai scanner tetap standby menyala selama kamera siap.

## Perbaikan v1.1.93

- **Feedback scan berulang barcode sama jauh lebih cepat.**
  Sebelumnya barcode sama baru dianggap scan baru sesudah
  sempat hilang dari kamera 0,35 detik, jeda antar-scan
  0,15 detik, dan fallback toast tak berubah menunggu
  220 ms. Sekarang barcode sama yang sempat keluar frame
  0,08 detik lalu masuk lagi langsung scan baru seketika
  (frame kosong dilacak; cadangan gap bacaan 0,18 detik),
  jeda antar-scan 0,06 detik, poll feedback 16 ms dengan
  throttle 8 ms, fallback hasil sama sesudah 120 ms, dan
  overlay tampil penuh seketika. Barcode sama yang masih
  diam terus di depan kamera tetap satu scan.
- **Suara feedback beda per hasil, bunyi setiap scan**:
  berhasil dua nada naik, duplikat dua nada sama, tidak
  ditemukan dua nada rendah turun (disintesis native,
  kategori ambient sehingga tidak ada kartu Now Playing
  dan mengikuti saklar senyap). Sebelumnya overlay hasil
  hanya berdenyut tanpa suara, jadi tidak ditemukan tidak
  terdengar; sekarang termasuk barcode sama berulang.

## Perbaikan v1.1.94

- **Feedback hasil scan tidak dobel lagi.** Sebelumnya
  hasil scan continuous tampil dua kali: overlay native
  merah/hijau/kuning di kamera dan toast web yang sama
  (mis. toast cokelat POS "Barang dengan barcode ...
  tidak ditemukan") yang masih terlihat di halaman
  sesudah kamera ditutup. Sekarang selama sesi scanner
  native toast web disembunyikan, dan toast hasil scan
  continuous ditandai untuk tetap diredam sesudah kamera
  ditutup sampai masa tampilnya lewat — yang tampil hanya
  overlay native di kamera. Penandaan hanya hidup untuk
  hasil scan continuous/overlay native, jadi toast lain
  (termasuk feedback modul scanner sekali-scan) tetap
  tampil normal, dan di PWA/browser toast web tidak
  berubah sama sekali. Teks toast tetap terbaca deteksi
  feedback (visibility, bukan display:none), jadi
  kecepatan dan keandalan overlay hasil scan berulang
  tidak berubah.

## Perbaikan v1.1.95

- **Apple Maps native dihilangkan, peta kembali ke peta
  web aslinya.** Atas permintaan pengguna, overlay
  `MKMapView` (v1.1.28 Leaflet/OpenStreetMap, v1.1.40
  MapLibre/MapTiler Kunjungan) dicabut seluruhnya: file
  `NativeMapOverlay.swift` dihapus, bridge JS peta native
  tidak lagi disuntikkan, dan handler pesan `nativeMap`
  dilepas. Modul kunjungan, trip kurir, dan modul peta
  lain sekarang menampilkan peta webapp apa adanya —
  Leaflet/OpenStreetMap dan MapLibre/MapTiler persis
  seperti di PWA/browser, termasuk marker, rute, tombol
  "Rute Kunjungan", serta kontrol zoom/lokasi bawaannya.
  Tidak ada lagi tile/canvas web yang disembunyikan atau
  sentuhan peta yang diteruskan lewat native. Fitur lain
  (scanner, kamera foto, navbar, header, printer,
  Face ID, geolocation) tidak berubah; thumbnail peta
  watermark dropship juga tetap seperti sebelumnya.

## Perbaikan v1.1.96

- **Overlay feedback palsu "Berhasil / Tersimpan"
  dihilangkan.** Sebelumnya toast lama halaman (mis.
  "Tersimpan" ber-class warning) bisa tampil sebagai
  overlay oranye berjudul "Berhasil" di kamera padahal
  tidak ada scan berhasil: fallback toast tak berubah
  sesudah 120 ms memperlakukan toast spesifik lama
  sebagai hasil scan berulang, elemen generik berfrasa
  hasil tidak ada di baseline sehingga teks statis
  terlihat baru, dan respons AJAX tak terkait yang
  selesai selama jendela pantau ikut terbaca. Sekarang
  deteksi feedback otomatis hanya dari hasil scan yang
  baru saja terjadi: teks DOM harus frasa kuat khas scan
  (duplikat, tidak ditemukan, ditambahkan, tersortir,
  barcode/resi/pesanan/keranjang) atau memuat nilai
  barcode yang baru di-scan; toast tak berubah hanya
  diterima bila memuat nilai itu; respons AJAX hanya
  dari request yang dimulai sesudah injeksi scan ini,
  dan pesan generiknya hanya bila request memuat nilai
  barcode. Warna/judul overlay diambil dari teks hasil
  itu sendiri, bukan class elemen. Hasil scan sebenarnya
  tetap tampil lewat jembatan eksplisit web, AJAX
  berkorelasi, dan elemen feedback yang baru/berubah —
  termasuk barcode sama berulang.

## Perbaikan v1.1.97

- **Audit pesan dobel feedback scanner: satu scan tepat
  satu pesan.** Dulu satu hasil scan bisa tampil berkali:
  jembatan eksplisit web menembus anti-dobel, jadi bila
  deteksi AJAX/DOM menang balapan lalu jembatan menyusul
  (atau jembatan dipanggil dua tempat di kode web),
  overlay + suara tampil dua kali; toast web hasil scan
  yang baru muncul belakangan (AJAX lambat) lolos redaman
  dan tampil lagi sesudah kamera ditutup; dan panggilan
  jembatan di luar sesi continuous tetap meredam toast web
  padahal overlay tidak tampil. Sekarang tiap scan
  continuous membuka tepat satu slot feedback yang hanya
  bisa diisi sekali oleh jalur mana pun (jembatan/AJAX/
  DOM), scan berikutnya membuka slot baru sehingga hasil
  sama beruntun tetap tampil tiap scan; jembatan eksplisit
  hanya diterima saat kamera continuous (POS, Scan Out,
  Sortir Pengiriman) terbuka, di modul sekali-scan hasil
  tampil sebagai toast web saja; toast hasil scan yang
  muncul belakangan ditangkap observer dan tetap diredam
  sampai masa tampilnya lewat; frasa kuat deteksi
  dipersempit (kata barcode/resi/keranjang saja bukan
  bukti hasil scan) dan teks kuat statis halaman dicatat
  di baseline, jadi tidak ada overlay palsu/dobel dan
  toast web tidak dobel dengan overlay.
