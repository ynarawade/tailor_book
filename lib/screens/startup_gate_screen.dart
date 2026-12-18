import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../bloc/background_restore_cubit.dart';
import '../bloc/customer_bloc.dart';
import '../bloc/customer_event.dart';
import '../bloc/onboarding_cubit.dart';
import '../bloc/onboarding_state.dart';
import '../core/theme/atelier_theme.dart';
import '../database/database_helper.dart';
import '../models/restore_types.dart';
import '../services/backup_composition_root.dart';
import '../services/backup_scheduler.dart';
import '../services/onboarding_status_repository.dart';
import '../services/restore_engine.dart';
import 'home_screen.dart';

/// Entry gate that offers Google Sign-In & Drive restore on a fresh/empty
/// installation before entering [HomeScreen].
class StartupGateScreen extends StatefulWidget {
  /// Optional [OnboardingCubit] override for testing.
  final OnboardingCubit? onboardingCubit;

  /// Creates a [StartupGateScreen].
  const StartupGateScreen({super.key, this.onboardingCubit});

  @override
  State<StartupGateScreen> createState() => _StartupGateScreenState();
}

class _StartupGateScreenState extends State<StartupGateScreen> {
  late final OnboardingCubit _cubit;
  late final bool _ownsCubit;

  @override
  void initState() {
    super.initState();
    if (widget.onboardingCubit != null) {
      _cubit = widget.onboardingCubit!;
      _ownsCubit = false;
    } else {
      final composition = createBackupComposition();
      final scheduler = BackupScheduler(
        workmanager: PluginWorkmanagerClient(),
        settingsRepository: composition.settingsRepository,
        changeTracker: composition.changeTracker,
        logger: composition.logger,
      );
      _cubit = OnboardingCubit(
        database: SqfliteRestoreDatabaseAccess(DatabaseHelper()),
        onboardingStatus: SharedPreferencesOnboardingStatusRepository(),
        authService: composition.authService,
        restoreEngine: composition.restoreEngine,
        settingsRepository: composition.settingsRepository,
        scheduler: scheduler,
        notificationService: composition.notificationService,
        logger: composition.logger,
        onClose: composition.dispose,
      )..checkStartup();
      _ownsCubit = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final status = _cubit.state.status;
      if (status == OnboardingStatus.readyForHome ||
          status == OnboardingStatus.restoreCompleted) {
        _triggerPendingPhotoRestore();
      }
    });
  }

  void _triggerPendingPhotoRestore() {
    try {
      context.read<BackgroundRestoreCubit>().resumeIfPending();
    } catch (_) {
      // BackgroundRestoreCubit may not be mounted in isolated widget tests.
    }
  }

  @override
  void dispose() {
    if (_ownsCubit) {
      _cubit.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider<OnboardingCubit>.value(
      value: _cubit,
      child: BlocConsumer<OnboardingCubit, OnboardingState>(
        listenWhen: (prev, curr) =>
            prev.status != curr.status &&
            (curr.status == OnboardingStatus.restoreCompleted ||
                curr.status == OnboardingStatus.readyForHome),
        listener: (context, state) {
          if (state.status == OnboardingStatus.restoreCompleted) {
            try {
              context.read<CustomerBloc>().add(LoadCustomers());
            } catch (_) {
              // CustomerBloc may not be mounted in isolated widget tests.
            }
          }
          _triggerPendingPhotoRestore();
        },
        builder: (context, state) {
          if (state.status == OnboardingStatus.readyForHome ||
              state.status == OnboardingStatus.restoreCompleted) {
            return const HomeScreen();
          }
          return _WelcomeRestoreView(state: state);
        },
      ),
    );
  }
}

class _WelcomeRestoreView extends StatelessWidget {
  const _WelcomeRestoreView({required this.state});

  final OnboardingState state;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cubit = context.read<OnboardingCubit>();

    if (state.status == OnboardingStatus.checking) {
      return Scaffold(
        backgroundColor: colorScheme.surface,
        body: const Center(
          child: CircularProgressIndicator(
            color: AtelierTheme.brandPrimary,
            strokeWidth: 2,
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/images/empty_atelier.png',
                    height: 170,
                    width: 170,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      height: 120,
                      width: 120,
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Icon(
                        LucideIcons.cloud,
                        color: AtelierTheme.brandPrimary,
                        size: 40,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  'Welcome to Atelier',
                  textAlign: TextAlign.center,
                  style: AtelierTheme.displayFont(
                    fontSize: 34,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Sign in with Google to restore an existing backup, or continue offline to start fresh.',
                  textAlign: TextAlign.center,
                  style: AtelierTheme.textFont(
                    fontSize: 14,
                    color: Colors.grey.shade500,
                  ),
                ),
                const SizedBox(height: 28),
                if (state.errorMessage != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colorScheme.error.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: colorScheme.error.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      state.errorMessage!,
                      style: AtelierTheme.textFont(
                        fontSize: 13,
                        color: colorScheme.error,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                _buildStageBody(context, cubit),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStageBody(BuildContext context, OnboardingCubit cubit) {
    final colorScheme = Theme.of(context).colorScheme;

    return switch (state.status) {
      OnboardingStatus.checking => const SizedBox.shrink(),
      OnboardingStatus.readyForHome ||
      OnboardingStatus.restoreCompleted =>
        const SizedBox.shrink(),
      OnboardingStatus.promptSignIn => Column(
          children: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: cubit.signInAndCheckBackup,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AtelierTheme.brandPrimary,
                  foregroundColor: Colors.black,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(LucideIcons.cloud, size: 18),
                label: Text(
                  'Sign in with Google',
                  style: AtelierTheme.textFont(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: Colors.black,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: cubit.skip,
              child: Text(
                'Skip & start fresh',
                style: AtelierTheme.textFont(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface.withValues(alpha: 0.75),
                ),
              ),
            ),
          ],
        ),
      OnboardingStatus.checkingBackup => Column(
          children: [
            const CircularProgressIndicator(
              color: AtelierTheme.brandPrimary,
              strokeWidth: 2,
            ),
            const SizedBox(height: 16),
            Text(
              state.statusMessage ??
                  'Checking Google Drive for an existing backup…',
              textAlign: TextAlign.center,
              style: AtelierTheme.textFont(
                fontSize: 14,
                color: colorScheme.onSurface,
              ),
            ),
          ],
        ),
      OnboardingStatus.backupFound => _BackupFoundCard(
          email: state.googleEmail,
          metadata: state.backupMetadata!,
          onRestore: cubit.restoreBackup,
          onSkip: cubit.skip,
        ),
      OnboardingStatus.noBackupFound => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainer,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colorScheme.outline),
          ),
          child: Column(
            children: [
              const Icon(
                LucideIcons.circle_check,
                color: AtelierTheme.brandPrimary,
                size: 28,
              ),
              const SizedBox(height: 12),
              Text(
                'Connected ${state.googleEmail ?? 'Google Account'}',
                textAlign: TextAlign.center,
                style: AtelierTheme.textFont(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'No previous Drive backup was found. You can enable automatic backups anytime in Settings.',
                textAlign: TextAlign.center,
                style: AtelierTheme.textFont(
                  fontSize: 13,
                  color: Colors.grey.shade500,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: cubit.skip,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AtelierTheme.brandPrimary,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Continue to Atelier',
                    style: AtelierTheme.textFont(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.black,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      OnboardingStatus.restoring => Column(
          children: [
            LinearProgressIndicator(
              value: _progressFraction(state.imageProgress),
              color: AtelierTheme.brandPrimary,
              backgroundColor: colorScheme.outline,
              minHeight: 4,
              borderRadius: BorderRadius.circular(999),
            ),
            const SizedBox(height: 14),
            Text(
              state.statusMessage ?? 'Restoring backup…',
              textAlign: TextAlign.center,
              style: AtelierTheme.textFont(
                fontSize: 14,
                color: colorScheme.onSurface,
              ),
            ),
          ],
        ),
      OnboardingStatus.imageDownloadFailed => const SizedBox.shrink(),
    };
  }

  double? _progressFraction(RestoreImageProgress? progress) {
    if (progress == null || progress.totalImages <= 0) return null;
    return progress.completedImages / progress.totalImages;
  }
}

class _BackupFoundCard extends StatelessWidget {
  const _BackupFoundCard({
    required this.email,
    required this.metadata,
    required this.onRestore,
    required this.onSkip,
  });

  final String? email;
  final RemoteBackupMetadata metadata;
  final VoidCallback onRestore;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                LucideIcons.cloud_download,
                color: AtelierTheme.brandPrimary,
                size: 20,
              ),
              const SizedBox(width: 10),
              Text(
                'Backup Found',
                style: AtelierTheme.displayFont(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
            ],
          ),
          if (email != null) ...[
            const SizedBox(height: 4),
            Text(
              email!,
              style: AtelierTheme.textFont(
                fontSize: 12,
                color: Colors.grey.shade500,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Text(
            'Clients: ${metadata.customerCount}  •  Photos: ${metadata.imageCount}',
            style: AtelierTheme.textFont(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Backed up ${_formatDate(metadata.exportedAt)}',
            style: AtelierTheme.textFont(
              fontSize: 13,
              color: Colors.grey.shade500,
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: onRestore,
              style: ElevatedButton.styleFrom(
                backgroundColor: AtelierTheme.brandPrimary,
                foregroundColor: Colors.black,
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                'Restore Backup',
                style: AtelierTheme.textFont(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Colors.black,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: onSkip,
              child: Text(
                'Skip & start fresh',
                style: AtelierTheme.textFont(
                  fontSize: 13,
                  color: colorScheme.onSurface.withValues(alpha: 0.75),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime d) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${d.day.toString().padLeft(2, '0')} ${months[d.month]} ${d.year} '
        'at ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
}
