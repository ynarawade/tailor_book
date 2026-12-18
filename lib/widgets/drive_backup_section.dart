import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../bloc/backup_cubit.dart';
import '../bloc/backup_state.dart';
import '../core/theme/atelier_theme.dart';
import '../models/backup_engine_types.dart';
import '../models/backup_settings.dart';
import 'tb_avatar.dart';
import 'tb_snackbar.dart';

/// Google Drive automatic backup settings and manual trigger section.
///
/// Pure presentation widget: all state transitions and side effects live in
/// [BackupCubit].
class DriveBackupSection extends StatelessWidget {
  /// Creates a [DriveBackupSection].
  const DriveBackupSection({super.key});

  Future<void> _handleSignOut(BuildContext context, BackupCubit cubit) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  color: AtelierTheme.brandPrimary,
                  strokeWidth: 2.5,
                ),
              ),
              const SizedBox(width: 16),
              Text(
                'Signing out…',
                style: AtelierTheme.textFont(
                  fontSize: 15,
                  color: Theme.of(dialogContext).colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    try {
      await cubit.signOut();
    } finally {
      if (navigator.mounted) navigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<BackupCubit, BackupState>(
      listenWhen: (previous, current) =>
          previous.feedback != current.feedback && current.feedback != null,
      listener: (context, state) {
        final feedback = state.feedback;
        if (feedback == null) return;
        switch (feedback.type) {
          case BackupFeedbackType.success:
            TbSnackbar.success(context, feedback.message);
          case BackupFeedbackType.info:
            TbSnackbar.info(context, feedback.message);
          case BackupFeedbackType.error:
            TbSnackbar.error(context, feedback.message);
        }
      },
      builder: (context, state) {
        final colorScheme = Theme.of(context).colorScheme;
        final cubit = context.read<BackupCubit>();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'GOOGLE DRIVE BACKUP',
              style: AtelierTheme.textFont(
                fontSize: 11,
                letterSpacing: 2.0,
                fontWeight: FontWeight.bold,
                color: Colors.grey.shade500,
              ),
            ),
            const SizedBox(height: 12),
            if (state.authRequired) ...[
              _AuthRequiredBanner(
                message: state.settings.lastError ??
                    'Google Drive authorization expired.',
                isBusy: state.isSigningIn,
                onSignInAgain: cubit.signIn,
              ),
              const SizedBox(height: 12),
            ],
            Container(
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainer,
                border: Border.all(color: colorScheme.outline),
                borderRadius: BorderRadius.circular(16),
              ),
              child: state.isLoading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: CircularProgressIndicator(
                          color: AtelierTheme.brandPrimary,
                          strokeWidth: 2,
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        _GoogleAccountRow(
                          email: state.settings.googleAccountEmail,
                          photoUrl: state.settings.googleAccountPhotoUrl,
                          isBusy: state.isSigningIn || state.isBackingUp,
                          onSignIn: cubit.signIn,
                          onSignOut: () => _handleSignOut(context, cubit),
                        ),
                        Divider(height: 1, color: colorScheme.outline),
                        _FrequencySelectorRow(
                          frequency: state.settings.frequency,
                          enabled: !state.isBackingUp,
                          onChanged: cubit.setFrequency,
                        ),
                        Divider(height: 1, color: colorScheme.outline),
                        _WifiOnlyRow(
                          wifiOnly: state.settings.wifiOnly,
                          enabled: !state.isBackingUp,
                          onChanged: cubit.setWifiOnly,
                        ),
                        Divider(height: 1, color: colorScheme.outline),
                        _BackupActionArea(
                          lastBackupAt: state.settings.lastBackupAt,
                          lastError: state.authRequired
                              ? null
                              : state.settings.lastError,
                          isBackingUp: state.isBackingUp,
                          progress: state.progress,
                          onBackupNow: cubit.backupNow,
                        ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _AuthRequiredBanner extends StatelessWidget {
  const _AuthRequiredBanner({
    required this.message,
    required this.isBusy,
    required this.onSignInAgain,
  });

  final String message;
  final bool isBusy;
  final VoidCallback onSignInAgain;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.triangle_alert, size: 18, color: colorScheme.error),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Drive authorization needed',
                  style: AtelierTheme.textFont(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: AtelierTheme.textFont(
                    fontSize: 12,
                    color: colorScheme.onSurface.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: isBusy ? null : onSignInAgain,
            child: Text(
              'Sign in again',
              style: AtelierTheme.textFont(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: AtelierTheme.brandPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GoogleAccountRow extends StatelessWidget {
  const _GoogleAccountRow({
    required this.email,
    required this.photoUrl,
    required this.isBusy,
    required this.onSignIn,
    required this.onSignOut,
  });

  final String? email;
  final String? photoUrl;
  final bool isBusy;
  final VoidCallback onSignIn;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isSignedIn = email != null && email!.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          if (isSignedIn)
            _GoogleAccountAvatar(email: email!, photoUrl: photoUrl)
          else
            Icon(
              LucideIcons.cloud,
              size: 20,
              color: colorScheme.onSurface.withValues(alpha: 0.75),
            ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Google Account',
                  style: AtelierTheme.textFont(
                    fontSize: 15,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  isSignedIn ? email! : 'Not signed in',
                  overflow: TextOverflow.ellipsis,
                  style: AtelierTheme.textFont(
                    fontSize: 12,
                    color: Colors.grey.shade500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isSignedIn)
            OutlinedButton(
              onPressed: isBusy ? null : onSignOut,
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: colorScheme.outline),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
              ),
              child: Text(
                'Sign out',
                style: AtelierTheme.textFont(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
            )
          else
            ElevatedButton(
              onPressed: isBusy ? null : onSignIn,
              style: ElevatedButton.styleFrom(
                backgroundColor: AtelierTheme.brandPrimary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
              ),
              child: Text(
                'Sign in',
                style: AtelierTheme.textFont(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _GoogleAccountAvatar extends StatelessWidget {
  const _GoogleAccountAvatar({
    required this.email,
    required this.photoUrl,
  });

  final String email;
  final String? photoUrl;

  @override
  Widget build(BuildContext context) {
    final trimmedUrl = photoUrl?.trim();
    if (trimmedUrl == null || trimmedUrl.isEmpty) {
      return TbAvatar(name: email, radius: 16);
    }

    return ClipOval(
      child: Image.network(
        trimmedUrl,
        width: 32,
        height: 32,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => TbAvatar(name: email, radius: 16),
      ),
    );
  }
}

class _FrequencySelectorRow extends StatelessWidget {
  const _FrequencySelectorRow({
    required this.frequency,
    required this.enabled,
    required this.onChanged,
  });

  final BackupFrequency frequency;
  final bool enabled;
  final ValueChanged<BackupFrequency> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Auto backup schedule',
            style: AtelierTheme.textFont(
              fontSize: 14,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<BackupFrequency>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: BackupFrequency.off,
                  label: Text('Off'),
                ),
                ButtonSegment(
                  value: BackupFrequency.daily,
                  label: Text('Daily'),
                ),
                ButtonSegment(
                  value: BackupFrequency.weekly,
                  label: Text('Weekly'),
                ),
              ],
              selected: {frequency},
              onSelectionChanged: enabled
                  ? (selection) => onChanged(selection.first)
                  : null,
              style: ButtonStyle(
                textStyle: WidgetStatePropertyAll(
                  AtelierTheme.textFont(fontSize: 13),
                ),
                backgroundColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.selected)) {
                    return AtelierTheme.brandPrimary;
                  }
                  return Colors.transparent;
                }),
                foregroundColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.selected)) {
                    return Colors.white;
                  }
                  return colorScheme.onSurface;
                }),
                side: WidgetStatePropertyAll(
                  BorderSide(color: colorScheme.outline),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WifiOnlyRow extends StatelessWidget {
  const _WifiOnlyRow({
    required this.wifiOnly,
    required this.enabled,
    required this.onChanged,
  });

  final bool wifiOnly;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(
            LucideIcons.wifi,
            size: 18,
            color: colorScheme.onSurface.withValues(alpha: 0.75),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Wi-Fi only',
                  style: AtelierTheme.textFont(
                    fontSize: 15,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Back up only on unmetered Wi-Fi networks',
                  style: AtelierTheme.textFont(
                    fontSize: 12,
                    color: Colors.grey.shade500,
                  ),
                ),
              ],
            ),
          ),
          Switch.adaptive(
            value: wifiOnly,
            activeTrackColor: AtelierTheme.brandPrimary,
            onChanged: enabled ? onChanged : null,
          ),
        ],
      ),
    );
  }
}

class _BackupActionArea extends StatelessWidget {
  const _BackupActionArea({
    required this.lastBackupAt,
    required this.lastError,
    required this.isBackingUp,
    required this.progress,
    required this.onBackupNow,
  });

  final DateTime? lastBackupAt;
  final String? lastError;
  final bool isBackingUp;
  final BackupProgress? progress;
  final VoidCallback onBackupNow;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.clock,
                size: 15,
                color: Colors.grey.shade500,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Last backup: ${_formatTimestamp(lastBackupAt)}',
                  style: AtelierTheme.textFont(
                    fontSize: 12,
                    color: Colors.grey.shade500,
                  ),
                ),
              ),
            ],
          ),
          if (lastError != null && lastError!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              lastError!,
              style: AtelierTheme.textFont(
                fontSize: 12,
                color: colorScheme.error,
              ),
            ),
          ],
          if (isBackingUp) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: progress?.fraction,
              color: AtelierTheme.brandPrimary,
              backgroundColor: colorScheme.outline,
              minHeight: 4,
              borderRadius: BorderRadius.circular(999),
            ),
            const SizedBox(height: 6),
            Text(
              _progressLabel(progress),
              style: AtelierTheme.textFont(
                fontSize: 12,
                color: colorScheme.onSurface.withValues(alpha: 0.75),
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: isBackingUp ? null : onBackupNow,
              style: ElevatedButton.styleFrom(
                backgroundColor: AtelierTheme.brandPrimary,
                foregroundColor: Colors.white,
                disabledBackgroundColor:
                    AtelierTheme.brandPrimary.withValues(alpha: 0.45),
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: isBackingUp
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(LucideIcons.cloud_upload, size: 18),
              label: Text(
                isBackingUp ? 'Backing up…' : 'Back up now',
                style: AtelierTheme.textFont(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatTimestamp(DateTime? timestamp) {
    if (timestamp == null) return 'Never';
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
    final day = timestamp.day.toString().padLeft(2, '0');
    final month = months[timestamp.month];
    final hour = timestamp.hour.toString().padLeft(2, '0');
    final minute = timestamp.minute.toString().padLeft(2, '0');
    return '$day $month ${timestamp.year} at $hour:$minute';
  }

  String _progressLabel(BackupProgress? progress) {
    if (progress == null) return 'Preparing backup…';
    return switch (progress.stage) {
      BackupStage.checkingChanges => 'Checking for local changes…',
      BackupStage.uploadingImages =>
        'Uploading photos (${progress.completedItems}/${progress.totalItems})…',
      BackupStage.uploadingSnapshot => 'Uploading backup snapshot…',
      BackupStage.cleaningOrphans =>
        'Cleaning removed files (${progress.completedItems}/${progress.totalItems})…',
      BackupStage.completed => 'Backup complete',
      BackupStage.failed => 'Backup failed',
    };
  }
}
