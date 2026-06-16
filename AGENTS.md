# AGENTS.md

Quick-start guidance for AI agents working in the RoRo (Smart Rollator) codebase.

## Project Overview

Flutter multi-platform app (Android, iOS, macOS, Windows, Linux, Web) with Firebase backend for monitoring smart rollators in healthcare/rehabilitation. UI is in Indonesian.

**Firebase Project ID**: `roro-90c6b`

## Critical Architecture Quirks

### Part Files (Not Standard Imports)

The codebase uses Flutter's `part` directive heavily. All pages are `part of` `lib/main.dart`:

```dart
// lib/main.dart
library roro_main;
part 'pages/dashboard_page.dart';
part 'pages/tracker_page.dart';
// etc.
```

**Impact**:
- When adding imports, they MUST go in `lib/main.dart`, not in individual page files
- Page files cannot have their own `import` statements
- All pages share the same namespace
- Read `lib/main.dart` first to understand the library structure

### Hardcoded IDs

- Dashboard document: `"albert"` (in Firestore `dashboard/albert`)
- SOS document ID: `_kSosDocumentId` constant (defined in main.dart)
- These are not configurable - they're hardcoded throughout the app

## Developer Commands

### Flutter App

```bash
# Run app (dev mode)
flutter run

# Run on specific device
flutter run -d <device-id>

# Build for platform
flutter build apk           # Android
flutter build ios           # iOS
flutter build web           # Web
flutter build windows       # Windows

# Test
flutter test                # Run all tests
flutter test test/rollator_policy_test.dart  # Single test file

# Analyze (lint)
flutter analyze

# Get dependencies
flutter pub get
```

### Firebase Functions

```bash
# From functions/ directory
npm --prefix functions run lint    # Lint (runs before deploy)
npm --prefix functions run serve   # Local emulator
npm --prefix functions run deploy  # Deploy to Firebase
npm --prefix functions run logs    # View logs

# Firebase CLI
firebase deploy --only functions   # Deploy functions only
firebase deploy --only firestore:rules  # Deploy Firestore rules only
```

## Repository Pattern

The app uses abstract repositories with two implementations:

- **Demo**: For development/testing without Firebase (e.g., `DemoDistanceRepository`)
- **Firebase**: For production (e.g., `FirebaseDistanceRepository`)

When main.dart doesn't pass explicit repositories, it falls back to Demo implementations.

## MQTT Real-Time Events

**Added in 2024**: Real-time events (gas, SOS, IMU status) now use MQTT instead of Firestore for instant updates.

**Broker**: HiveMQ Cloud (TLS required)
- Host: `746434cf770c4a868dc6863ed27b6d0a.s1.eu.hivemq.cloud`
- Port: `8883` (mobile/desktop), `8884` (WebSocket for web)
- Auth: `username: robotrollator`, `password: Roro12345`

**Architecture**:
- **MQTT**: Real-time event notifications (gas button, SOS, IMU status changes) - instant push via persistent connection
- **Firestore**: Historical data, statistics, audit logs (`gasHistory`, `sosHistory`, `imuHistory`) - queryable storage

**Topics** (replace `<rollatorId>` with actual rollator document ID):
- `rollators/<rollatorId>/gas` - Gas button press/release (JSON: `{"gas": bool}`)
- `rollators/<rollatorId>/sos` - SOS active/clear (JSON: `{"sos": bool}`)
- `rollators/<rollatorId>/imu` - IMU status (JSON: `{"connected": bool, "status": "jalan"|"diam", "walking": bool, ...}`)
- `rollators/<rollatorId>/status` - Device online/offline (Last Will, JSON: `{"online": bool}`)

**Implementation**:
- `RollatorMqttClient` in `lib/data/rollator_mqtt_client.dart` handles connection and message parsing
- `FirebaseRollatorRepository` uses MQTT streams when available, falls back to Firestore if MQTT unavailable
- MQTT client initialized in `main()` with hardcoded rollator ID (`471grmOw38iBx5v5m9uC`)
- Messages are retained (QoS 0), so app receives last known state immediately on connect

**Key methods**:
- `watchGas()`, `watchSos()`, `watchImuData()`, `watchImuStatus()` - Use MQTT for real-time, Firestore as fallback
- `watchGasHistory()`, `watchSosHistory()`, `watchImuHistory()` - Always use Firestore (historical queries)

## Firebase Functions

Located in `functions/` (not `cloud-functions/` which is empty).

**Key Functions**:
1. `sendSafetyNotification` - FCM notifications on new docs in `safety_notification_tests`
2. `resetDailyWalkStatus` - Scheduled (cron: `0 17 * * *` UTC = midnight WIB) to reset `hasWalkedToday` on all rollators
3. `resetDailyDashboardStatus` - Same schedule, resets `dashboard/albert` document

**Node Version**: 24 (specified in `functions/package.json`)

**Predeploy Hook**: Runs `npm --prefix functions run lint` before deploying (configured in `firebase.json`)

## Firestore Security Rules

Located in `firestore.rules`.

**Key Rules**:
- Rollators: Complex claim logic in `rollatorCreateIsValid()` and `rollatorUpdateIsValid()`
- Users can link themselves to a rollator (max 2 linked accounts)
- Linking is append-only (can't remove other users, only add yourself)
- Dashboard: Read/write if authenticated

**Testing Security Rules**:
```bash
firebase emulators:start --only firestore
# Then run tests against emulator
```

## Testing

Test files in `test/`:
- `rollator_firmware_client_test.dart`
- `rollator_policy_test.dart`
- `rollator_session_store_test.dart`
- `widget_test.dart`

Run individual test:
```bash
flutter test test/rollator_policy_test.dart
```

## Key Dependencies

- `firebase_core`, `firebase_auth`, `cloud_firestore`
- `google_fonts` - Uses **Manrope** font family
- `mobile_scanner` - QR code scanning for rollator pairing
- `qr_flutter` - QR code generation
- `shared_preferences` - Session persistence (used by `RollatorSessionStore`)
- `http` - Direct HTTP calls to rollator firmware

## Common Workflows

### Adding a New Page

1. Create file in `lib/pages/<name>_page.dart`
2. Start file with `part of '../main.dart';` (NO imports in page file)
3. Add `part 'pages/<name>_page.dart';` to `lib/main.dart`
4. Add any required imports to `lib/main.dart`
5. Wire up navigation in dashboard or session gate

### Adding Firebase Queries

1. Check if query belongs in existing repository (`DistanceRepository` or `RollatorRepository`)
2. Add method to abstract interface in `lib/data/<repo>.dart`
3. Implement in both Demo and Firebase classes
4. Demo implementation should return mock streams/futures for UI testing

### Modifying Firestore Rules

1. Edit `firestore.rules`
2. Test with emulator if possible
3. Deploy: `firebase deploy --only firestore:rules`

### Adding a Cloud Function

1. Edit `functions/index.js`
2. Export new function
3. Test locally: `npm --prefix functions run serve`
4. Deploy: `firebase deploy --only functions`

## Gotchas

- **Part files**: Don't try to import in page files. All imports go in main.dart.
- **Indonesian UI**: All user-facing strings are in Indonesian. Don't assume English.
- **Hardcoded IDs**: `"albert"` and `_kSosDocumentId` are baked in. Changing them breaks the app.
- **Timezone**: Firebase Functions run on UTC but schedule midnight WIB resets (17:00 UTC)
- **Empty directories**: `lib/services/` and `cloud-functions/` exist but are unused
- **Session management**: Uses `SharedPreferences` (via `RollatorSessionStore`), not Firebase session APIs
- **Rollator claiming**: Firestore rules enforce that users can only add themselves to `linkedAccountIds`, never remove others

## Firebase Emulator

To run with local Firebase emulator:
```bash
firebase emulators:start
# Then in another terminal:
flutter run
```

Configure app to use emulator by modifying `lib/firebase_options.dart` or main.dart initialization.

## Additional Context

- **script_video_roro.md**: Video script for product demo (informational only)
- **Skills**: `.agents/skills/` contains Firebase-specific skills for agent assistance
- **No CI/CD**: No GitHub Actions or automated workflows currently configured
