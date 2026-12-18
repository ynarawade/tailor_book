import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../bloc/background_restore_cubit.dart';
import '../bloc/background_restore_state.dart';
import '../core/theme/atelier_theme.dart';

/// Compact banner shown above the `HomeScreen` search bar while restored
/// photos download in the background.
class RestoreProgressBanner extends StatelessWidget {
  /// Creates a [RestoreProgressBanner].
  const RestoreProgressBanner({super.key});

  @override
  Widget build(BuildContext context) {
    BackgroundRestoreCubit? cubit;
    try {
      cubit = context.read<BackgroundRestoreCubit>();
    } catch (_) {
      return const SizedBox.shrink();
    }

    return BlocBuilder<BackgroundRestoreCubit, BackgroundRestoreState>(
      bloc: cubit,
      builder: (context, state) {
        if (!state.isRestoring) {
          return const SizedBox.shrink();
        }
        final colorScheme = Theme.of(context).colorScheme;
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colorScheme.outline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Restoring backup',
                  style: AtelierTheme.textFont(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: state.progressFraction,
                  color: AtelierTheme.brandPrimary,
                  backgroundColor: colorScheme.outline,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(999),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
