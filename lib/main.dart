library roro_main;

import 'dart:math';
import 'dart:typed_data';
import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'data/distance_repository.dart';
import 'data/rollator_firmware_client.dart';
import 'data/rollator_repository.dart';
import 'data/rollator_session_store.dart';
import 'data/emergency_contact_store.dart';
import 'firebase_options.dart';
import 'package:vibration/vibration.dart';
import 'package:url_launcher/url_launcher.dart';

part 'pages/dashboard_page.dart';
part 'pages/firmware_provisioning_page.dart';
part 'pages/login_page.dart';
part 'pages/tracker_page.dart';
part 'pages/profile_page.dart';
part 'pages/alerts_page.dart';
part 'pages/session_history_page.dart';
part 'pages/education_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(
    MyApp(
      distanceRepository: FirebaseDistanceRepository(),
      rollatorRepository: FirebaseRollatorRepository(),
    ),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, this.distanceRepository, this.rollatorRepository});

  final DistanceRepository? distanceRepository;
  final RollatorRepository? rollatorRepository;

  @override
  Widget build(BuildContext context) {
    final baseTheme = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFFB91C1C),
        brightness: Brightness.light,
      ),
      scaffoldBackgroundColor: const Color(0xFFF6F8FC),
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'RoRo Dashboard',
      theme: baseTheme.copyWith(
        textTheme: GoogleFonts.manropeTextTheme(baseTheme.textTheme),
      ),
      home: SessionGate(
        distanceRepository:
            distanceRepository ?? const DemoDistanceRepository(),
        rollatorRepository:
            rollatorRepository ?? const DemoRollatorRepository(),
      ),
    );
  }
}

class SessionGate extends StatefulWidget {
  const SessionGate({
    super.key,
    required this.distanceRepository,
    required this.rollatorRepository,
  });

  final DistanceRepository distanceRepository;
  final RollatorRepository rollatorRepository;

  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  late final Future<bool> _hasSessionFuture = _loadSession();

  Future<bool> _loadSession() async {
    return RollatorSessionStore.hasActiveSession();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _hasSessionFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final shouldOpenDashboard = snapshot.data == true;
        if (shouldOpenDashboard) {
          return DashboardPage(
            distanceRepository: widget.distanceRepository,
            rollatorRepository: widget.rollatorRepository,
          );
        }

        return LoginPage(
          distanceRepository: widget.distanceRepository,
          rollatorRepository: widget.rollatorRepository,
        );
      },
    );
  }
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.distanceRepository,
    required this.rollatorRepository,
  });

  final DistanceRepository distanceRepository;
  final RollatorRepository rollatorRepository;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int _selectedIndex = 0;

  void _handleTabSelected(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final pages = [
      DashboardHome(
        distanceRepository: widget.distanceRepository,
        rollatorRepository: widget.rollatorRepository,
        colorScheme: colorScheme,
      ),
      TrackerPage(
        distanceRepository: widget.distanceRepository,
        rollatorRepository: widget.rollatorRepository,
        colorScheme: colorScheme,
      ),
      AlertsPage(colorScheme: colorScheme, rollatorRepository: widget.rollatorRepository),
      EducationPage(colorScheme: colorScheme),
      ProfilePage(
        colorScheme: colorScheme,
        rollatorRepository: widget.rollatorRepository,
        onSignOut: () async {
          final navigator = Navigator.of(context);
          final activeRollatorCode =
              await RollatorSessionStore.loadRollatorCode();
          if (activeRollatorCode != null) {
            try {
              await widget.rollatorRepository.unlinkCurrentUserFromRollator(
                activeRollatorCode,
              );
            } catch (_) {
              // Keep sign-out resilient even if unlink fails.
            }
          }
          await RollatorSessionStore.clear();
          await FirebaseAuth.instance.signOut();
          if (!mounted) {
            return;
          }
          navigator.pushAndRemoveUntil(
            MaterialPageRoute(
              builder: (_) => LoginPage(
                distanceRepository: widget.distanceRepository,
                rollatorRepository: widget.rollatorRepository,
              ),
            ),
            (_) => false,
          );
        },
        onReconfigureWifi: () async {
          final messenger = ScaffoldMessenger.of(context);
          final navigator = Navigator.of(context);
          final activeRollatorCode =
              await RollatorSessionStore.loadRollatorCode();
          if (!mounted) {
            return;
          }

          if (activeRollatorCode == null) {
            messenger.showSnackBar(
              const SnackBar(
                content: Text(
                  'Tidak ada rollator aktif. Scan QR dulu dari halaman login.',
                ),
              ),
            );
            return;
          }

          navigator.push(
            MaterialPageRoute(
              builder: (_) => FirmwareProvisioningPage(
                rollatorRepository: widget.rollatorRepository,
                initialRollatorCode: activeRollatorCode,
              ),
            ),
          );
        },
      ),
    ];

    return Scaffold(
      body: IndexedStack(index: _selectedIndex, children: pages),
      bottomNavigationBar: _BottomNavBar(
        selectedIndex: _selectedIndex,
        onTabSelected: _handleTabSelected,
      ),
    );
  }
}

class _DistanceMetricCard extends StatelessWidget {
  const _DistanceMetricCard({required this.distanceRepository});

  final DistanceRepository distanceRepository;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: distanceRepository.watchDistanceTodayMeters(),
      initialData: 1240,
      builder: (context, snapshot) {
        final meters = snapshot.data ?? 0;
        return _MetricCard(
          icon: Icons.route_rounded,
          accent: const Color(0xFFEF4444),
          title: 'DISTANCE TODAY',
          value: _formatThousands(meters),
          suffix: 'Meters',
        );
      },
    );
  }
}

class _WalkingTimeMetricCard extends StatelessWidget {
  const _WalkingTimeMetricCard({required this.rollatorRepository});

  final RollatorRepository rollatorRepository;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: rollatorRepository.watchWalkingTimeMinutesToday(_kSosDocumentId),
      initialData: 0,
      builder: (context, snapshot) {
        final minutes = snapshot.data ?? 0;
        final h = minutes ~/ 60;
        final m = minutes % 60;
        final value = h > 0 ? '${h}j ${m}m' : '$m';
        final suffix = h > 0 ? 'hari ini' : 'menit hari ini';
        return _MetricCard(
          icon: Icons.timer_rounded,
          accent: const Color(0xFFF87171),
          title: 'WALKING TIME / DAY',
          value: value,
          suffix: suffix,
        );
      },
    );
  }
}

class _ImuStatusCard extends StatelessWidget {
  const _ImuStatusCard({required this.rollatorRepository});

  final RollatorRepository rollatorRepository;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ImuData>(
      stream: rollatorRepository.watchImuData(_kSosDocumentId),
      initialData: ImuData.offline(),
      builder: (context, snapshot) {
        final imu = snapshot.data ?? ImuData.offline();
        
        // Determine status color and text
        final Color statusColor;
        final String statusText;
        final IconData statusIcon;
        
        if (!imu.connected) {
          statusColor = const Color(0xFFEF4444); // Red
          statusText = 'Sensor Offline';
          statusIcon = Icons.sensors_off_rounded;
        } else if (imu.berjalan) {
          statusColor = const Color(0xFF10B981); // Green
          statusText = 'Sedang Berjalan';
          statusIcon = Icons.directions_walk_rounded;
        } else {
          statusColor = const Color(0xFF9CA3AF); // Gray
          statusText = 'Diam';
          statusIcon = Icons.accessibility_new_rounded;
        }

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.04),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      statusIcon,
                      color: statusColor,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'STATUS IMU',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey.shade500,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          statusText,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: statusColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (imu.connected && imu.berjalan) ...[
                const SizedBox(height: 16),
                const Divider(height: 1),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _ImuMetricItem(
                        label: 'Motion Score',
                        value: imu.motionScore?.toStringAsFixed(2) ?? '-',
                        icon: Icons.speed_rounded,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _ImuMetricItem(
                        label: 'Pitch',
                        value: imu.pitch != null ? '${imu.pitch!.toStringAsFixed(1)}°' : '-',
                        icon: Icons.straighten_rounded,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _ImuMetricItem(
                        label: 'Roll',
                        value: imu.roll != null ? '${imu.roll!.toStringAsFixed(1)}°' : '-',
                        icon: Icons.rotate_90_degrees_ccw_rounded,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ImuMetricItem extends StatelessWidget {
  const _ImuMetricItem({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: Colors.grey.shade600),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w500,
                color: Colors.grey.shade600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: Color(0xFF1F2937),
          ),
        ),
      ],
    );
  }
}

class _FireStreakCard extends StatefulWidget {
  const _FireStreakCard({required this.distanceRepository});

  final DistanceRepository distanceRepository;

  @override
  State<_FireStreakCard> createState() => _FireStreakCardState();
}

class _FireStreakCardState extends State<_FireStreakCard> {
  Timer? _midnightTimer;

  @override
  void initState() {
    super.initState();
    _scheduleMidnightReset();
  }

  // Jadwalkan timer yang jalan tepat saat tengah malam lokal.
  // Saat timer jalan, reset hasWalkedToday di Firestore lalu
  // jadwalkan ulang untuk malam berikutnya.
  void _scheduleMidnightReset() {
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day + 1);
    final duration = midnight.difference(now);

    _midnightTimer = Timer(duration, () async {
      await _resetWalkedToday();
      if (mounted) _scheduleMidnightReset();
    });
  }

  Future<void> _resetWalkedToday() async {
    try {
      await FirebaseFirestore.instance
          .collection('dashboard')
          .doc('albert')
          .set({'hasWalkedToday': false}, SetOptions(merge: true));
      debugPrint('_FireStreakCard: hasWalkedToday di-reset (tengah malam).');
    } catch (e) {
      debugPrint('_FireStreakCard: gagal reset — $e');
    }
  }

  @override
  void dispose() {
    _midnightTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<bool>(
      stream: widget.distanceRepository.watchHasWalkedToday(),
      initialData: true,
      builder: (context, walkedSnapshot) {
        final hasWalkedToday = walkedSnapshot.data ?? false;
        return StreamBuilder<int>(
          stream: widget.distanceRepository.watchWalkStreakDays(),
          initialData: hasWalkedToday ? 1 : 0,
          builder: (_, streakSnapshot) {
            final streakDays = streakSnapshot.data ?? 0;
            final background = hasWalkedToday
                ? const [Color(0xFFEF4444), Color(0xFFF97316)]
                : const [Color(0xFF9CA3AF), Color(0xFF6B7280)];
            final title = hasWalkedToday
                ? 'Streak Aman Hari Ini'
                : 'Streak Hampir Putus';
            final subtitle = hasWalkedToday
                ? 'Pasien sudah jalan, streak tetap lanjut.'
                : 'Belum ada jalan hari ini, ayo jaga streak.';
            final buttonLabel = hasWalkedToday
                ? 'Sudah Ditandai'
                : 'Saya Sudah Jalan';

            return Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: background,
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: background.first.withOpacity(0.35),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Row(
                children: [
                  TweenAnimationBuilder<double>(
                    duration: const Duration(milliseconds: 1600),
                    tween: Tween(begin: 0.92, end: 1.08),
                    curve: Curves.easeInOut,
                    builder: (context, value, child) {
                      return Transform.scale(scale: value, child: child);
                    },
                    child: Container(
                      height: 50,
                      width: 50,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.local_fire_department_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'FIRE STREAK',
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: Colors.white.withOpacity(0.95),
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.0,
                              ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '$streakDays Hari',
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.6,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          title,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Colors.white.withOpacity(0.92),
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 36,
                          child: FilledButton.icon(
                            onPressed: hasWalkedToday
                                ? null
                                : () async {
                                    try {
                                      await widget.distanceRepository
                                          .markWalkedToday();
                                      if (!context.mounted) {
                                        return;
                                      }
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                            'Mantap, jalan hari ini sudah ditandai.',
                                          ),
                                        ),
                                      );
                                    } catch (_) {
                                      if (!context.mounted) {
                                        return;
                                      }
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                            'Gagal menandai jalan hari ini. Coba lagi.',
                                          ),
                                        ),
                                      );
                                    }
                                  },
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: hasWalkedToday
                                  ? const Color(0xFF6B7280)
                                  : const Color(0xFFDC2626),
                              disabledBackgroundColor: Colors.white.withOpacity(
                                0.85,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              textStyle: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(fontWeight: FontWeight.w900),
                            ),
                            icon: Icon(
                              hasWalkedToday
                                  ? Icons.check_circle_rounded
                                  : Icons.touch_app_rounded,
                              size: 18,
                            ),
                            label: Text(buttonLabel),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

String _formatThousands(int value) {
  return value.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (match) => ',',
  );
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Row(
          children: [
            Container(
              height: 30,
              width: 30,
              decoration: BoxDecoration(
                color: colorScheme.primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.spa_rounded,
                color: colorScheme.primary,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'RoRo',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PatientCard extends StatelessWidget {
  const _PatientCard({required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(26),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                height: 58,
                width: 58,
                decoration: BoxDecoration(
                  color: const Color(0xFF151A28),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: const Icon(
                  Icons.monitor_heart_rounded,
                  color: Colors.white,
                  size: 28,
                ),
              ),
              Positioned(
                right: -2,
                bottom: -2,
                child: Container(
                  height: 16,
                  width: 16,
                  decoration: BoxDecoration(
                    color: const Color(0xFF17B26A),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Albert's RoRo",
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      Icons.memory_rounded,
                      color: colorScheme.primary,
                      size: 16,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'ESP32: Online',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: const Color(0xFF4B5563),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions();

  @override
  Widget build(BuildContext context) {
    return const _ActionButton(
      label: 'Emergency SOS',
      icon: Icons.warning_amber_rounded,
      background: Color(0xFFDC2626),
      foreground: Colors.white,
      borderColor: Color(0xFFDC2626),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.icon,
    required this.background,
    required this.foreground,
    required this.borderColor,
  });

  final String label;
  final IconData icon;
  final Color background;
  final Color foreground;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 58,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
        boxShadow: [
          if (background != Colors.white)
            BoxShadow(
              color: const Color(0xFFDC2626).withOpacity(0.25),
              blurRadius: 18,
              offset: const Offset(0, 10),
            ),
        ],
      ),
      child: Center(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: foreground, size: 20),
            const SizedBox(width: 10),
            Text(
              label,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: foreground,
                fontWeight: FontWeight.w800,
                height: 1.05,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.icon,
    required this.accent,
    required this.title,
    required this.value,
    required this.suffix,
    this.badgeText,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String value;
  final String suffix;
  final String? badgeText;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFD),
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.035),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 38,
                width: 38,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: accent, size: 20),
              ),
              if (badgeText != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE9FBF3),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badgeText!,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: const Color(0xFF17B26A),
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            title,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: const Color(0xFF4B5563),
              letterSpacing: 1.4,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value,
                style: Theme.of(context).textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1.2,
                  color: const Color(0xFF0F172A),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Text(
                  suffix,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: const Color(0xFF64748B),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OperatingModeCard extends StatelessWidget {
  const _OperatingModeCard({
    required this.distanceRepository,
    required this.rollatorRepository,
  });

  final DistanceRepository distanceRepository;
  final RollatorRepository rollatorRepository;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: distanceRepository.watchOperatingMode(),
      initialData: 'assist',
      builder: (_, modeSnapshot) {
        final selectedMode = _normalizeOperatingMode(modeSnapshot.data);
        return StreamBuilder<bool>(
          stream: rollatorRepository.watchGas(_kSosDocumentId),
          initialData: false,
          builder: (_, gasSnapshot) {
            final isMoving = gasSnapshot.data ?? false;
            return StreamBuilder<ImuData>(
              stream: rollatorRepository.watchImuData(_kSosDocumentId),
              initialData: ImuData.offline(),
              builder: (_, imuSnapshot) {
                final imu = imuSnapshot.data ?? ImuData.offline();
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.05),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.settings_input_component_rounded, color: Color(0xFFDC2626), size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Current Operating Mode',
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                          // Tombol riwayat gas
                          InkWell(
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => _GasHistoryPage(rollatorRepository: rollatorRepository),
                              ),
                            ),
                            borderRadius: BorderRadius.circular(10),
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.history_rounded, size: 16, color: Color(0xFFDC2626)),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Riwayat',
                                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                      color: const Color(0xFFDC2626),
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      // Gas status indicator
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: isMoving ? const Color(0xFFECFDF5) : const Color(0xFFF3F4F6),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isMoving ? const Color(0xFF6EE7B7) : const Color(0xFFE5E7EB),
                          ),
                        ),
                        child: Row(
                          children: [
                            AnimatedRotation(
                              turns: isMoving ? 1 : 0,
                              duration: const Duration(seconds: 1),
                              child: Icon(
                                Icons.motion_photos_on_rounded,
                                color: isMoving ? const Color(0xFF059669) : const Color(0xFF9CA3AF),
                                size: 24,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isMoving ? 'SEDANG BERGERAK' : 'BERHENTI',
                                    style: TextStyle(
                                      color: isMoving ? const Color(0xFF059669) : const Color(0xFF6B7280),
                                      fontWeight: FontWeight.w900,
                                      fontSize: 13,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                  Text(
                                    isMoving ? 'Gas aktif — rollator sedang digunakan' : 'Gas tidak aktif',
                                    style: TextStyle(
                                      color: isMoving ? const Color(0xFF059669).withOpacity(0.7) : const Color(0xFF9CA3AF),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isMoving) _PulseDot(),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      // IMU status indicator
                      _ImuStatusIndicator(imu: imu),
                      const SizedBox(height: 14),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

String _normalizeOperatingMode(String? value) {
  switch (value?.trim().toLowerCase()) {
    case 'assist':
    case 'brake':
    case 'idle':
      return value!.trim().toLowerCase();
    default:
      return 'assist';
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.title,
    required this.icon,
    this.selected = false,
  });

  final String title;
  final IconData icon;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final background = selected
        ? const Color(0xFFFFE4E6)
        : const Color(0xFFF3F5F8);
    final textColor = selected
        ? const Color(0xFFB91C1C)
        : const Color(0xFF374151);
    final dotColor = selected
        ? const Color(0xFFFC8181)
        : const Color(0xFF8A95A6);

    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(icon, color: textColor, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: textColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Container(
            height: 10,
            width: 10,
            decoration: BoxDecoration(
              color: dotColor,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ],
      ),
    );
  }
}

class _PulseDot extends StatefulWidget {
  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  late final Animation<double> _scale = Tween(begin: 0.7, end: 1.3).animate(
    CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _scale,
      child: Container(
        width: 12,
        height: 12,
        decoration: const BoxDecoration(
          color: Color(0xFF10B981),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

class _ImuStatusIndicator extends StatefulWidget {
  const _ImuStatusIndicator({required this.imu});

  final ImuData imu;

  @override
  State<_ImuStatusIndicator> createState() => _ImuStatusIndicatorState();
}

class _ImuStatusIndicatorState extends State<_ImuStatusIndicator> {
  Timer? _staleTimer;
  bool _stale = false;

  @override
  void initState() {
    super.initState();
    _scheduleStaleCheck();
  }

  @override
  void didUpdateWidget(_ImuStatusIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Reset stale setiap kali data IMU baru tiba
    if (oldWidget.imu.updatedAtMs != widget.imu.updatedAtMs) {
      _stale = false;
      _staleTimer?.cancel();
      _scheduleStaleCheck();
    }
  }

  void _scheduleStaleCheck() {
    if (!widget.imu.connected) return;
    _staleTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _stale = true);
    });
  }

  @override
  void dispose() {
    _staleTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final imu = widget.imu;

    // imu_connected: false → warning, bukan error. Ini bukan crash state.
    if (!imu.connected) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFBEB),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFFCD34D)),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706), size: 22),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'SENSOR TIDAK TERHUBUNG',
                    style: TextStyle(
                      color: Color(0xFF92400E),
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                      letterSpacing: 0.4,
                    ),
                  ),
                  Text(
                    'Sensor IMU (MPU6050) disconnect — cek kabel I2C',
                    style: TextStyle(color: Color(0xFFD97706), fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // Sensor hang: terhubung tapi tidak ada update >3 detik
    if (_stale) {
      return AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF7ED),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFFDBA74)),
        ),
        child: const Row(
          children: [
            Icon(Icons.sensors_off_rounded, color: Color(0xFFEA580C), size: 22),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'IMU — TIDAK MERESPONS',
                    style: TextStyle(
                      color: Color(0xFFC2410C),
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                      letterSpacing: 0.4,
                    ),
                  ),
                  Text(
                    'Sensor terhubung tapi tidak ada data >3 detik',
                    style: TextStyle(color: Color(0xFFEA580C), fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // Normal states: jalan / diam
    final Color bgColor;
    final Color borderColor;
    final Color iconColor;
    final Color textColor;
    final Color subTextColor;
    final IconData icon;
    final String label;
    final String sublabel;

    switch (imu.status) {
      case ImuStatus.jalan:
        bgColor = const Color(0xFFEFF6FF);
        borderColor = const Color(0xFF93C5FD);
        iconColor = const Color(0xFF2563EB);
        textColor = const Color(0xFF1E40AF);
        subTextColor = const Color(0xFF3B82F6);
        icon = Icons.directions_walk_rounded;
        label = 'IMU — JALAN';
        // imu_motion_score hanya dikirim saat state change; nilai realtime
        // tersedia via HTTP GET /api/imu/status
        sublabel = imu.motionScore != null
            ? 'Motion score: ${imu.motionScore!.toStringAsFixed(2)}'
            : 'Sensor aktif — gerak terdeteksi';
      case ImuStatus.diam:
        bgColor = const Color(0xFFF9FAFB);
        borderColor = const Color(0xFFE5E7EB);
        iconColor = const Color(0xFF9CA3AF);
        textColor = const Color(0xFF6B7280);
        subTextColor = const Color(0xFF9CA3AF);
        icon = Icons.accessibility_new_rounded;
        label = 'IMU — DIAM';
        sublabel = 'Sensor aktif — tidak ada gerakan';
      case ImuStatus.offline:
        // Connected tapi status belum diketahui (data transisi)
        bgColor = const Color(0xFFF9FAFB);
        borderColor = const Color(0xFFE5E7EB);
        iconColor = const Color(0xFF9CA3AF);
        textColor = const Color(0xFF6B7280);
        subTextColor = const Color(0xFF9CA3AF);
        icon = Icons.sensors_rounded;
        label = 'IMU — MENUNGGU DATA';
        sublabel = 'Menunggu status dari sensor...';
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: textColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    letterSpacing: 0.4,
                  ),
                ),
                Text(
                  sublabel,
                  style: TextStyle(
                    color: subTextColor,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          // Pulse dot hanya saat berjalan
          if (imu.status == ImuStatus.jalan) _PulseDot(),
        ],
      ),
    );
  }
}

class _GasHistoryPage extends StatelessWidget {
  const _GasHistoryPage({required this.rollatorRepository});

  final RollatorRepository rollatorRepository;

  String _formatTimestamp(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final mo = dt.month.toString().padLeft(2, '0');
    return '$h:$m:$s — $d/$mo/${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F9FF),
      appBar: AppBar(
        title: const Text('Riwayat Gas', style: TextStyle(fontWeight: FontWeight.w900)),
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF111827),
        elevation: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: const Color(0xFFE5E7EB)),
        ),
      ),
      body: StreamBuilder<List<GasHistoryEntry>>(
        stream: rollatorRepository.watchGasHistory(_kSosDocumentId),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          final entries = snapshot.data ?? [];
          if (entries.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.history_toggle_off_rounded, size: 64, color: Colors.grey.shade300),
                  const SizedBox(height: 16),
                  Text(
                    'Belum ada riwayat gas',
                    style: TextStyle(color: Colors.grey.shade500, fontWeight: FontWeight.w700, fontSize: 16),
                  ),
                ],
              ),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            itemCount: entries.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final entry = entries[index];
              final isMoving = entry.status;
              final timeStr = entry.timestamp != null
                  ? _formatTimestamp(entry.timestamp!)
                  : 'Waktu tidak tersedia';
              return Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: isMoving ? const Color(0xFFECFDF5) : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isMoving ? const Color(0xFF6EE7B7) : const Color(0xFFE5E7EB),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.03),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      height: 40,
                      width: 40,
                      decoration: BoxDecoration(
                        color: isMoving
                            ? const Color(0xFF10B981).withOpacity(0.12)
                            : const Color(0xFF9CA3AF).withOpacity(0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        isMoving ? Icons.directions_walk_rounded : Icons.pause_circle_rounded,
                        color: isMoving ? const Color(0xFF059669) : const Color(0xFF9CA3AF),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isMoving ? 'Mulai Bergerak' : 'Berhenti Bergerak',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              color: isMoving ? const Color(0xFF059669) : const Color(0xFF374151),
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            timeStr,
                            style: const TextStyle(
                              color: Color(0xFF6B7280),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _TrackingCard extends StatelessWidget {
  const _TrackingCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 260,
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF1D1F27),
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 24,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned.fill(child: CustomPaint(painter: _WorldMapPainter())),
          Positioned(
            top: 18,
            right: 18,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(
                    Icons.location_on_rounded,
                    color: Colors.white,
                    size: 14,
                  ),
                  SizedBox(width: 6),
                  Text(
                    'Live Tracking',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 16,
            bottom: 18,
            right: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'RECENT ACTIVITY',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Colors.white.withOpacity(0.85),
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.6,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Living Room -> Kitchen',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    shadows: [
                      Shadow(
                        color: Colors.black.withOpacity(0.45),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.center,
                  child: Text(
                    'MOVEMENT HISTORY',
                    style: Theme.of(context).textTheme.displaySmall?.copyWith(
                      color: Colors.white.withOpacity(0.15),
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.8,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WorldMapPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final backgroundPaint = Paint()..color = const Color(0xFF23242C);
    canvas.drawRect(Offset.zero & size, backgroundPaint);

    final mapPaint = Paint()..color = const Color(0xFF6B6F78).withOpacity(0.48);
    final highlightPaint = Paint()
      ..color = const Color(0xFF7E837C).withOpacity(0.55);

    void drawOval(
      double left,
      double top,
      double width,
      double height, {
      bool highlight = false,
    }) {
      final paint = highlight ? highlightPaint : mapPaint;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, width, height),
          const Radius.circular(20),
        ),
        paint,
      );
    }

    drawOval(
      size.width * 0.05,
      size.height * 0.22,
      size.width * 0.18,
      size.height * 0.22,
    );
    drawOval(
      size.width * 0.15,
      size.height * 0.18,
      size.width * 0.14,
      size.height * 0.18,
      highlight: true,
    );
    drawOval(
      size.width * 0.32,
      size.height * 0.25,
      size.width * 0.1,
      size.height * 0.12,
    );
    drawOval(
      size.width * 0.47,
      size.height * 0.18,
      size.width * 0.22,
      size.height * 0.18,
      highlight: true,
    );
    drawOval(
      size.width * 0.68,
      size.height * 0.18,
      size.width * 0.18,
      size.height * 0.22,
    );
    drawOval(
      size.width * 0.83,
      size.height * 0.30,
      size.width * 0.07,
      size.height * 0.12,
      highlight: true,
    );
    drawOval(
      size.width * 0.08,
      size.height * 0.58,
      size.width * 0.16,
      size.height * 0.2,
      highlight: true,
    );
    drawOval(
      size.width * 0.27,
      size.height * 0.62,
      size.width * 0.14,
      size.height * 0.18,
    );
    drawOval(
      size.width * 0.52,
      size.height * 0.56,
      size.width * 0.12,
      size.height * 0.16,
      highlight: true,
    );
    drawOval(
      size.width * 0.74,
      size.height * 0.56,
      size.width * 0.16,
      size.height * 0.2,
    );

    final dotsPaint = Paint()
      ..color = const Color(0xFFE0A35B).withOpacity(0.65);
    final points = <Offset>[
      Offset(size.width * 0.24, size.height * 0.38),
      Offset(size.width * 0.41, size.height * 0.42),
      Offset(size.width * 0.55, size.height * 0.48),
      Offset(size.width * 0.72, size.height * 0.35),
      Offset(size.width * 0.83, size.height * 0.55),
    ];
    for (final point in points) {
      canvas.drawCircle(point, 2.2, dotsPaint);
    }

    final linePaint = Paint()
      ..color = const Color(0xFFF1D6A3).withOpacity(0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;

    final path = Path()
      ..moveTo(size.width * 0.18, size.height * 0.44)
      ..quadraticBezierTo(
        size.width * 0.4,
        size.height * 0.3,
        size.width * 0.63,
        size.height * 0.5,
      )
      ..quadraticBezierTo(
        size.width * 0.72,
        size.height * 0.58,
        size.width * 0.84,
        size.height * 0.42,
      );
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _FindMyDeviceCard extends StatelessWidget {
  const _FindMyDeviceCard();

  Future<void> _launchFindMyDevice(BuildContext context) async {
    // URL Android App Link untuk Google Find My Device.
    // Jika aplikasi terinstall di Android 12+, ini OTOMATIS membuka aplikasinya.
    // Jika belum terinstall, buka browser / Play Store.
    final uri = Uri.parse('https://www.google.com/android/find');
    
    // Fallback URL jika Anda pakai aplikasi spesifik "FindHub" dari store
    // final findHubUri = Uri.parse('https://play.google.com/store/search?q=Find+Hub');

    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Tidak dapat membuka aplikasi pelacak.')),
          );
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Gagal membuka aplikasi.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                height: 48,
                width: 48,
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.location_searching_rounded, color: Color(0xFF2563EB), size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Lacak MiTag',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFF111827),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Sambungan via Find Hub',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: const Color(0xFF6B7280),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            'Rollator dilengkapi MiTag Tracker pihak ketiga. Anda bisa melacak posisi akuratnya lewat jaringan global Google Find Hub / Find My Device.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: const Color(0xFF4B5563),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              onPressed: () => _launchFindMyDevice(context),
              icon: const Icon(Icons.travel_explore_rounded, size: 20),
              label: const Text(
                'BUKA FIND HUB',
                style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 0.5),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF2563EB),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomNavBar extends StatelessWidget {
  const _BottomNavBar({
    required this.selectedIndex,
    required this.onTabSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onTabSelected;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: const Color(0xFFE7ECF5)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.12),
              blurRadius: 22,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Row(
          children: [
            _NavItem(
              icon: Icons.dashboard_rounded,
              label: 'Dashboard',
              selected: selectedIndex == 0,
              onTap: () => onTabSelected(0),
            ),
            _NavItem(
              icon: Icons.show_chart_rounded,
              label: 'Tracker',
              selected: selectedIndex == 1,
              onTap: () => onTabSelected(1),
            ),
            _NavItem(
              icon: Icons.notifications_rounded,
              label: 'Alerts',
              selected: selectedIndex == 2,
              onTap: () => onTabSelected(2),
            ),
            _NavItem(
              icon: Icons.menu_book_rounded,
              label: 'Edukasi',
              selected: selectedIndex == 3,
              onTap: () => onTabSelected(3),
            ),
            _NavItem(
              icon: Icons.person_rounded,
              label: 'Profile',
              selected: selectedIndex == 4,
              onTap: () => onTabSelected(4),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final color = selected ? const Color(0xFFDC2626) : const Color(0xFF9CA3AF);
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFFFFF1F2) : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(height: 4),
              Text(
                label.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.2,
                  fontSize: 9,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackerDailyTargetCard extends StatefulWidget {
  const _TrackerDailyTargetCard({required this.rollatorRepository});

  final RollatorRepository rollatorRepository;

  @override
  State<_TrackerDailyTargetCard> createState() => _TrackerDailyTargetCardState();
}

class _TrackerDailyTargetCardState extends State<_TrackerDailyTargetCard> {
  int? _localGoalOverride;
  // Fallback goal jika belum diset. Nanti bisa dipindah ke database user profile.
  static const int _defaultGoalMinutes = 30;

  Future<void> _openEditGoalDialog(BuildContext context, int currentGoal) async {
    final result = await showDialog<int>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => _EditGoalDialog(currentGoal: currentGoal),
    );

    if (result != null && result > 0 && mounted) {
      setState(() {
        _localGoalOverride = result;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: widget.rollatorRepository.watchWalkingTimeMinutesToday(_kSosDocumentId),
      initialData: 0,
      builder: (_, achievementSnapshot) {
        final achievement = achievementSnapshot.data ?? 0;

        final safeGoal = (_localGoalOverride ?? _defaultGoalMinutes).clamp(1, 999999);
        final progress = (achievement / safeGoal).clamp(0.0, 1.0);
        final percentage = (progress * 100).round();

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.04),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    "Today's Target",
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF111827),
                    ),
                  ),
                  InkWell(
                    onTap: () => _openEditGoalDialog(context, safeGoal),
                    borderRadius: BorderRadius.circular(8),
                    child: const Padding(
                      padding: EdgeInsets.all(6),
                      child: Icon(
                        Icons.edit_rounded,
                        size: 18,
                        color: Color(0xFF7C4DFF),
                      ),
                    ),
                  ),
                ],
              ),
                  const SizedBox(height: 18),
                  Center(
                    child: SizedBox(
                      height: 220,
                      width: 220,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          CustomPaint(
                            size: const Size(220, 220),
                            painter: _DonutProgressPainter(
                              progress: progress,
                              backgroundColor: const Color(0xFFE0E0E0),
                              foregroundColor: const Color(0xFF7C4DFF),
                              strokeWidth: 24,
                            ),
                          ),
                          Text(
                            '$percentage%',
                            style: Theme.of(context).textTheme.displayMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: const Color(0xFF1F1B2E),
                                  fontSize: 45,
                                  height: 1,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Achievement',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      Text(
                        '${_formatThousands(achievement)} menit',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Daily Goal',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      Text(
                        '${_formatThousands(safeGoal)} menit',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
      },
    );
  }
}

class _EditGoalDialog extends StatefulWidget {
  const _EditGoalDialog({required this.currentGoal});

  final int currentGoal;

  @override
  State<_EditGoalDialog> createState() => _EditGoalDialogState();
}

class _EditGoalDialogState extends State<_EditGoalDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.currentGoal.toString());

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(
        children: [
          Container(
            height: 38,
            width: 38,
            decoration: BoxDecoration(
              color: const Color(0xFFEDE9FE),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.flag_rounded, color: Color(0xFF7C4DFF), size: 20),
          ),
          const SizedBox(width: 12),
          const Text(
            'Edit Daily Goal',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Set a new daily walking time target in minutes.',
            style: TextStyle(color: Color(0xFF6B7280), fontSize: 14),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            keyboardType: TextInputType.number,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Daily Goal (minutes)',
              hintText: 'e.g. 30',
              suffixText: 'min',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFF7C4DFF), width: 2),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel', style: TextStyle(color: Color(0xFF6B7280))),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF7C4DFF),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onPressed: () {
            final parsed = int.tryParse(_controller.text.trim());
            Navigator.of(context).pop(parsed);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _DonutProgressPainter extends CustomPainter {
  const _DonutProgressPainter({
    required this.progress,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.strokeWidth,
  });

  final double progress;
  final Color backgroundColor;
  final Color foregroundColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final backgroundPaint = Paint()
      ..color = backgroundColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    final foregroundPaint = Paint()
      ..color = foregroundColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(rect, 0, 2 * pi, false, backgroundPaint);

    const startAngle = -pi / 2;
    final sweepAngle = 2 * pi * progress;
    canvas.drawArc(rect, startAngle, sweepAngle, false, foregroundPaint);
  }

  @override
  bool shouldRepaint(covariant _DonutProgressPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.foregroundColor != foregroundColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}

class _TrackerRehabScoreCard extends StatelessWidget {
  const _TrackerRehabScoreCard({required this.rollatorRepository});

  final RollatorRepository rollatorRepository;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ImuHistoryEntry>>(
      stream: rollatorRepository.watchImuHistory(_kSosDocumentId),
      builder: (context, snapshot) {
        final history = snapshot.data ?? [];
        
        // Ambil awal minggu ini (Senin)
        final now = DateTime.now();
        final startOfWeek = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
        
        // Kumpulkan data (1 = Senin, ..., 7 = Minggu)
        final List<double?> dailyScores = List.filled(7, null);
        final List<int> countScores = List.filled(7, 0);
        
        for (final entry in history) {
          final t = entry.timestamp;
          if (t == null) continue;
          
          if (t.isAfter(startOfWeek.subtract(const Duration(milliseconds: 1))) && 
              entry.motionScore != null && entry.motionScore! > 0) {
            final dayIndex = t.weekday - 1; // 0 = Senin, 6 = Minggu
            dailyScores[dayIndex] = (dailyScores[dayIndex] ?? 0) + entry.motionScore!;
            countScores[dayIndex]++;
          }
        }
        
        // Rata-rata per hari (0..1 scale, di mana 1.0 paling stabil = score tinggi)
        final List<double?> avgScores = List.generate(7, (i) {
          if (countScores[i] == 0) return null;
          return (dailyScores[i]! / countScores[i]).clamp(0.0, 1.0);
        });

        // Current weekday untuk highlight hari ini (0..6)
        final todayIndex = now.weekday - 1;

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.04),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Rehab Score',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF111827),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Based on gait stability & speed',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: const Color(0xFF4B5563),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Container(
                        height: 10,
                        width: 10,
                        decoration: const BoxDecoration(
                          color: Color(0xFFDC2626),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'CURRENT\nWEEK',
                        textAlign: TextAlign.left,
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: const Color(0xFF111827),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Divider(height: 1),
              const SizedBox(height: 44),
              SizedBox(
                height: 140,
                child: CustomPaint(
                  painter: _SimpleLineChartPainter(avgScores),
                  child: const SizedBox.expand(),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _DayLabel(label: 'MON', isToday: todayIndex == 0),
                  _DayLabel(label: 'TUE', isToday: todayIndex == 1),
                  _DayLabel(label: 'WED', isToday: todayIndex == 2),
                  _DayLabel(label: 'THU', isToday: todayIndex == 3),
                  _DayLabel(label: 'FRI', isToday: todayIndex == 4),
                  _DayLabel(label: 'SAT', isToday: todayIndex == 5),
                  _DayLabel(label: 'SUN', isToday: todayIndex == 6),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DayLabel extends StatelessWidget {
  const _DayLabel({required this.label, required this.isToday});
  final String label;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        color: isToday ? const Color(0xFFDC2626) : const Color(0xFF4B5563),
        fontWeight: isToday ? FontWeight.w900 : FontWeight.w500,
      ),
    );
  }
}

class _SimpleLineChartPainter extends CustomPainter {
  const _SimpleLineChartPainter(this.scores);
  final List<double?> scores;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = const Color(0xFFE5E7EB)
      ..strokeWidth = 1;

    for (var i = 0; i < 3; i++) {
      final y = size.height * (0.25 + i * 0.32);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // Jika tidak ada data sama sekali, jangan gambar garis
    if (!scores.any((e) => e != null)) return;

    final linePaint = Paint()
      ..color = const Color(0xFFDC2626)
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final pointPaint = Paint()..color = const Color(0xFFDC2626);
    
    // Hitung posisi x untuk 7 titik (Senin..Minggu)
    final points = <Offset>[];
    for (int i = 0; i < 7; i++) {
      if (scores[i] != null) {
        // x: 0..width
        final x = size.width * (i / 6);
        // y: invert score (1.0 = atas = y=0, 0.0 = bawah = y=height)
        // Berikan padding atas/bawah agar tidak nempel di ujung kotak
        final paddingY = size.height * 0.1;
        final drawHeight = size.height - (paddingY * 2);
        final y = paddingY + drawHeight * (1.0 - scores[i]!);
        points.add(Offset(x, y));
      }
    }

    if (points.isNotEmpty) {
      // Gambar path antar titik
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (int i = 1; i < points.length; i++) {
        // Simple straight line untuk grafik yang dynamic (Bezier agak kompleks jika jarak x bervariasi karena null point)
        path.lineTo(points[i].dx, points[i].dy);
      }
      canvas.drawPath(path, linePaint);

      // Gambar bulat di tiap titik
      for (final point in points) {
        canvas.drawCircle(point, 4.5, pointPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SimpleLineChartPainter oldDelegate) => true; // re-paint kalau skor ganti
}

class _TrackerSessionHistoryCard extends StatelessWidget {
  const _TrackerSessionHistoryCard({required this.rollatorRepository});

  final RollatorRepository rollatorRepository;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Session History',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: const Color(0xFF111827),
                  ),
                ),
                InkWell(
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SessionHistoryPage(
                          rollatorRepository: rollatorRepository,
                        ),
                      ),
                    );
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Text(
                      'View All',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: const Color(0xFFDC2626),
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          StreamBuilder<List<ImuHistoryEntry>>(
            stream: rollatorRepository.watchImuHistory(_kSosDocumentId),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                );
              }

              final history = snapshot.data ?? [];
              final sessions = _calculateSessions(history).take(3).toList();

              if (sessions.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Text(
                      'Belum ada sesi berjalan',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: const Color(0xFF9CA3AF),
                      ),
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  for (int i = 0; i < sessions.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    _SessionRow(
                      title: 'Sesi Berjalan',
                      duration: sessions[i].durationLabel,
                      date: sessions[i].dateLabel,
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.title,
    required this.duration,
    required this.date,
  });

  final String title;
  final String duration;
  final String date;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Row(
        children: [
          Container(
            height: 48,
            width: 48,
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1F2),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.directions_walk_rounded,
              color: Color(0xFFDC2626),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF111827),
                            ),
                      ),
                    ),
                    Text(
                      duration,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFF111827),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: Color(0xFFCBD5E1),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(
                      date,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: const Color(0xFF4B5563),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'DURATION',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: const Color(0xFF9CA3AF),
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SimpleComingSoonPage extends StatelessWidget {
  const _SimpleComingSoonPage({required this.title, required this.description});

  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF7F9FF), Color(0xFFF2F4F8)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.construction_rounded,
                  size: 54,
                  color: Color(0xFFDC2626),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    color: const Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  description,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: const Color(0xFF4B5563),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
