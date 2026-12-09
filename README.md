<div align="center">

# 🦿 RoRo — Smart Rollator

**Melangkah lebih aman, pulih lebih cepat.**

Aplikasi pemantauan *rollator* pintar untuk pasien rehabilitasi dan lansia —
menghubungkan kemandirian pasien dengan ketenangan pikiran keluarga.

[![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-3.10-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![Firebase](https://img.shields.io/badge/Firebase-Firestore%20%7C%20Auth%20%7C%20FCM-FFCA28?logo=firebase&logoColor=black)](https://firebase.google.com)
[![MQTT](https://img.shields.io/badge/MQTT-HiveMQ%20Cloud-660066?logo=mqtt&logoColor=white)](https://www.hivemq.com)
[![ESP32](https://img.shields.io/badge/Hardware-ESP32-E7352C?logo=espressif&logoColor=white)](https://www.espressif.com)
[![Platforms](https://img.shields.io/badge/platform-Android%20%7C%20iOS%20%7C%20Web%20%7C%20Desktop-6E6E6E)](#-menjalankan-aplikasi)

[Fitur](#-fitur-utama) •
[Arsitektur](#%EF%B8%8F-arsitektur) •
[Memulai](#-menjalankan-aplikasi) •
[Struktur Proyek](#-struktur-proyek) •
[Cloud Functions](#%EF%B8%8F-firebase-cloud-functions)

</div>

---

## 💡 Tentang RoRo

Langkah pertama menuju kesembuhan sering kali menjadi yang paling berat. Pasien butuh
mobilitas, sementara keluarga tidak bisa mengawasi 24 jam.

**RoRo** adalah sistem *rollator* (alat bantu jalan) pintar berbasis **ESP32 + sensor IMU**
yang terhubung ke aplikasi Flutter. Aplikasi ini memantau aktivitas berjalan pasien secara
*real-time*, memotivasi lewat target harian, dan mengirim peringatan **SOS instan** ke
keluarga ketika terjadi keadaan darurat.

## ✨ Fitur Utama

| | Fitur | Deskripsi |
|---|---|---|
| 📡 | **Status Real-time** | Status IMU (*Diam* / *Sedang Berjalan*), *motion score*, *pitch*, dan *roll* diperbarui instan via MQTT. |
| 📊 | **Dashboard Aktivitas** | Jarak tempuh, waktu berjalan per hari, dan riwayat sesi jalan pasien. |
| 🔥 | **Daily Streak** | Sistem *streak* harian yang mengubah setiap langkah kecil menjadi pencapaian yang memotivasi. |
| 🚨 | **SOS Darurat** | Tombol SOS di gagang rollator langsung memicu getaran & layar peringatan merah di aplikasi keluarga. |
| 💬 | **Hubungi Keluarga** | Kontak darurat tersimpan dengan akses cepat via WhatsApp / telepon. |
| 🔳 | **Pairing via QR** | Scan QR Code pada rollator untuk menautkan akun (maks. 2 akun per rollator). |
| 📶 | **Provisioning Firmware** | Konfigurasi WiFi ESP32 langsung dari aplikasi. |
| 📚 | **Edukasi** | Materi edukasi seputar rehabilitasi dan penggunaan rollator. |
| 🔔 | **Push Notification** | Notifikasi keselamatan via Firebase Cloud Messaging. |

## 🏗️ Arsitektur

```mermaid
flowchart LR
    subgraph Rollator["🦿 Rollator"]
        ESP[ESP32 + IMU<br/>+ Tombol SOS/Gas]
    end

    subgraph Cloud["☁️ Cloud"]
        MQTT[(HiveMQ Cloud<br/>MQTT Broker)]
        FS[(Cloud Firestore)]
        FN[Cloud Functions]
        FCM[Firebase Cloud<br/>Messaging]
    end

    subgraph App["📱 Aplikasi RoRo (Flutter)"]
        UI[Dashboard • Tracker<br/>Alerts • Profile]
    end

    ESP -- "event real-time<br/>(gas, sos, imu, status)" --> MQTT
    ESP -- "riwayat & statistik" --> FS
    MQTT -- "push instan" --> UI
    FS <-- "query historis" --> UI
    FN -- "reset harian (00:00 WIB)" --> FS
    FN --> FCM --> UI
    UI -. "provisioning WiFi (HTTP)" .-> ESP
```

**Dua jalur data:**

- **MQTT** → notifikasi *real-time* (tombol gas, SOS, status IMU, online/offline) lewat koneksi persisten. Pesan bersifat *retained*, jadi aplikasi langsung menerima status terakhir saat terhubung.
- **Firestore** → data historis, statistik, dan audit log (`gasHistory`, `sosHistory`, `imuHistory`). Juga menjadi *fallback* ketika MQTT tidak tersedia.

<details>
<summary><b>📨 Topik MQTT</b></summary>

| Topik | Payload | Keterangan |
|---|---|---|
| `rollators/<rollatorId>/gas` | `{"gas": bool}` | Tombol gas ditekan / dilepas |
| `rollators/<rollatorId>/sos` | `{"sos": bool}` | SOS aktif / dihentikan |
| `rollators/<rollatorId>/imu` | `{"connected": bool, "status": "jalan"\|"diam", "walking": bool, ...}` | Status sensor IMU |
| `rollators/<rollatorId>/status` | `{"online": bool}` | Online/offline (Last Will) |

</details>

## 🧰 Tech Stack

- **Frontend:** Flutter (Material, font *Manrope* via `google_fonts`)
- **Backend:** Firebase Auth, Cloud Firestore, Cloud Functions (Node.js 24), FCM
- **Real-time:** MQTT over TLS (`mqtt_client`) ke HiveMQ Cloud
- **Hardware:** ESP32 dengan sensor IMU, tombol SOS & gas
- **Lainnya:** `mobile_scanner` & `qr_flutter` (pairing QR), `shared_preferences` (sesi), `vibration`, `url_launcher`

## 🚀 Menjalankan Aplikasi

### Prasyarat

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `^3.10.4`)
- [Firebase CLI](https://firebase.google.com/docs/cli) (untuk deploy rules & functions)
- Node.js 24 (untuk Cloud Functions)

### Instalasi

```bash
# 1. Clone repositori
git clone https://github.com/Nadhifbasyara/RoRo.git
cd RoRo

# 2. Install dependensi
flutter pub get

# 3. Jalankan aplikasi
flutter run                 # atau: flutter run -d <device-id>
```

> 💡 **Mode Demo:** jika repository Firebase tidak di-*pass* di `main.dart`, aplikasi otomatis
> memakai implementasi *Demo* (data tiruan), sehingga UI bisa dicoba tanpa backend.

### Build

```bash
flutter build apk       # Android
flutter build ios       # iOS
flutter build web       # Web
flutter build windows   # Windows
```

## 📁 Struktur Proyek

```
RoRo/
├── lib/
│   ├── main.dart                  # Entry point + library utama (semua page adalah `part of`)
│   ├── firebase_options.dart
│   ├── data/                      # Repository, klien MQTT & firmware, session store
│   │   ├── rollator_repository.dart
│   │   ├── distance_repository.dart
│   │   ├── rollator_mqtt_client.dart
│   │   ├── rollator_firmware_client.dart
│   │   ├── rollator_policy.dart
│   │   ├── rollator_session_store.dart
│   │   └── emergency_contact_store.dart
│   └── pages/                     # Halaman UI
│       ├── login_page.dart
│       ├── dashboard_page.dart
│       ├── tracker_page.dart
│       ├── alerts_page.dart
│       ├── session_history_page.dart
│       ├── education_page.dart
│       ├── firmware_provisioning_page.dart
│       └── profile_page.dart
├── functions/                     # Firebase Cloud Functions (Node.js)
├── test/                          # Unit & widget test
├── firestore.rules                # Aturan keamanan Firestore
└── firebase.json
```

> ⚠️ Semua halaman di `lib/pages/` menggunakan direktif `part of '../main.dart'`.
> Tambahkan `import` baru **di `lib/main.dart`**, bukan di file halaman.

## ☁️ Firebase Cloud Functions

| Function | Trigger | Fungsi |
|---|---|---|
| `sendSafetyNotification` | Dokumen baru di `safety_notification_tests` | Kirim notifikasi FCM |
| `resetDailyWalkStatus` | Cron `0 17 * * *` UTC (00:00 WIB) | Reset `hasWalkedToday` di semua rollator |
| `resetDailyDashboardStatus` | Cron `0 17 * * *` UTC (00:00 WIB) | Reset status harian dashboard |

```bash
npm --prefix functions run lint     # Lint
npm --prefix functions run serve    # Emulator lokal
firebase deploy --only functions    # Deploy functions
firebase deploy --only firestore:rules
```

## 🔐 Keamanan Data

Aturan Firestore (`firestore.rules`) memastikan:

- Hanya pengguna terautentikasi yang dapat mengakses data.
- Satu rollator dapat ditautkan ke **maksimal 2 akun**.
- Penautan bersifat *append-only* — pengguna hanya bisa menambahkan dirinya sendiri, tidak bisa menghapus akun lain.

## 🧪 Testing

```bash
flutter test                                   # Semua test
flutter test test/rollator_policy_test.dart    # Satu file test
flutter analyze                                # Lint
```

---

<div align="center">

Dibuat dengan ❤️ untuk pasien rehabilitasi dan keluarga yang mendampingi mereka.

**RoRo** — *Karena setiap langkah sangatlah berharga.*

</div>
