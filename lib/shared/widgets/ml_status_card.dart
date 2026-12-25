import 'package:flutter/material.dart';
import '../../app/theme/design_tokens.dart';
import '../../services/neural_network_service.dart';

/// Shared non-blocking status/error card for ML Insights and Forecast panels.
class MlStatusErrorCard extends StatelessWidget {
  final Object error;
  final String defaultTitle;
  final VoidCallback onRetry;

  const MlStatusErrorCard({
    super.key,
    required this.error,
    required this.defaultTitle,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final code = error is NeuralNetworkException
        ? (error as NeuralNetworkException).code
        : 'error';

    final String headline;
    final IconData icon;
    if (code == 'render_auth' || code == 'not_configured') {
      headline = 'AI Engine Credential Issue';
      icon = Icons.key_off_rounded;
    } else if (code == 'offline') {
      headline = 'Unable to Connect';
      icon = Icons.cloud_off_rounded;
    } else if (code == 'timeout') {
      headline = 'AI Engine Waking Up';
      icon = Icons.schedule_rounded;
    } else if (code == 'unauthorized') {
      headline = 'Session Refresh Needed';
      icon = Icons.lock_clock_outlined;
    } else {
      headline = defaultTitle;
      icon = Icons.info_outline_rounded;
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withAlpha(90),
        borderRadius: AppRadius.lgAll,
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withAlpha(90),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: Colors.amber.shade300),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  headline,
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            error.toString(),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withAlpha(179),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 6,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
