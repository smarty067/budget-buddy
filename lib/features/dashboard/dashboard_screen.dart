import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../app/theme/design_tokens.dart';
import '../../core/models/ml_predictions.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/providers/currency_provider.dart';
import '../../core/providers/data_providers.dart';
import '../../core/providers/dashboard_tab_provider.dart';
import '../../core/providers/ml_provider.dart';
import '../../services/neural_network_service.dart';
import '../../shared/widgets/glass_card.dart';
import '../../shared/widgets/ml_status_card.dart';
import 'widgets/add_transaction_sheet.dart';

/// Dashboard home screen with dynamic balance display, quick actions, and recent activity.
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  IconData _getIconData(String? iconName) {
    switch (iconName) {
      case 'restaurant':
        return Icons.restaurant;
      case 'directions_car':
        return Icons.directions_car;
      case 'receipt_long':
        return Icons.receipt_long;
      case 'shopping_bag':
        return Icons.shopping_bag;
      case 'movie':
        return Icons.movie;
      case 'medical_services':
        return Icons.medical_services;
      case 'school':
        return Icons.school;
      default:
        return Icons.more_horiz;
    }
  }

  void _showAddTransaction(BuildContext context, String type) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AddTransactionSheet(initialType: type),
    );
  }

  void _showAnomalyReviewDialog(
    BuildContext context,
    TransactionAnomalyItem item,
    String currencySymbol,
  ) {
    final tx = item.transaction;
    final pred = item.prediction;
    final amount = ((tx['amount'] as num?) ?? 0).toStringAsFixed(0);
    final catName =
        (tx['categories']?['name'] ?? tx['category_name'] ?? 'Expense')
            .toString();
    final note = (tx['note'] as String?)?.trim();
    final score = pred.anomalyScore;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.insights_rounded, color: Colors.amber),
            SizedBox(width: 8),
            Expanded(child: Text('Unusual Spending Detected')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Our ML model flagged this transaction as unusual compared to typical patterns (this does not necessarily mean fraud).',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Text('Category: $catName',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('Amount: $currencySymbol$amount'),
            if (note != null && note.isNotEmpty) Text('Note: $note'),
            if (score != null)
              Text('Anomaly Score: ${score.toStringAsFixed(3)}'),
            if (pred.reason != null && pred.reason!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Model Note: ${pred.reason}'),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              NeuralNetworkService.submitFeedback(
                feedbackType: 'anomaly_review',
                predictedLabel: 'unusual',
                correctedLabel: 'expected_spend',
                predictionLogId: item.predictionLogId,
                transactionId: tx['id']?.toString(),
                amount: (tx['amount'] as num?)?.toDouble(),
                location: note ?? catName,
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Marked as expected spend. Thanks!')),
              );
            },
            child: const Text('Expected Spend'),
          ),
          TextButton(
            onPressed: () {
              NeuralNetworkService.submitFeedback(
                feedbackType: 'anomaly_review',
                predictedLabel: 'unusual',
                correctedLabel: 'confirmed_unusual',
                predictionLogId: item.predictionLogId,
                transactionId: tx['id']?.toString(),
                amount: (tx['amount'] as num?)?.toDouble(),
                location: note ?? catName,
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Feedback recorded for AI model.')),
              );
            },
            child: const Text('Confirm Unusual'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final isGuest = ref.watch(isGuestProvider);
    final userAsync = ref.watch(authUserProvider);
    final totalsAsync = ref.watch(monthlyTotalsProvider);
    final transactionsAsync = ref.watch(transactionsProvider);
    final budgetsAsync = ref.watch(budgetsProvider);
    final insightsAsync = ref.watch(aiFinancialInsightsStateProvider);
    final anomaliesAsync = ref.watch(recentAnomaliesProvider);
    final currencySymbol = ref.watch(currencySymbolProvider);

    // Get display name
    final displayName = isGuest
        ? 'Guest User'
        : (userAsync.valueOrNull?.userMetadata?['full_name'] as String? ?? 'User');

    // Get Greeting
    final hour = DateTime.now().hour;
    final greeting = hour < 12
        ? 'Good Morning'
        : hour < 17
            ? 'Good Afternoon'
            : 'Good Evening';

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            NeuralNetworkService.clearCache();
            ref.invalidate(monthlyTotalsProvider);
            ref.invalidate(transactionsProvider);
            ref.invalidate(budgetsProvider);
            ref.invalidate(expenseForecastProvider);
            ref.invalidate(recentAnomaliesProvider);
            ref.invalidate(aiFinancialInsightsStateProvider);
          },
          color: theme.colorScheme.primary,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Header ──
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$greeting 👋',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurface.withAlpha(153),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          displayName,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    GestureDetector(
                      onTap: () {
                        // Navigate to Profile/Settings tab (index 4 in DashboardShell)
                        ref.read(dashboardTabProvider.notifier).state = 4;
                      },
                      child: CircleAvatar(
                        radius: 22,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          isGuest ? Icons.person_outline_rounded : Icons.person_rounded,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ).animate().fadeIn(duration: 400.ms),

                const SizedBox(height: AppSpacing.xl),

                // ── Balance Card ──
                totalsAsync.when(
                  data: (totals) {
                    final income = totals['income'] ?? 0.0;
                    final expense = totals['expense'] ?? 0.0;
                    final balance = income - expense;

                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(AppSpacing.xl),
                      decoration: BoxDecoration(
                        gradient: isDark
                            ? AppColors.darkPrimaryGradient
                            : AppColors.primaryGradient,
                        borderRadius: AppRadius.xxlAll,
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.primaryLight.withAlpha(64),
                            blurRadius: 32,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          Text(
                            'Total Balance',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.white.withAlpha(204),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            '$currencySymbol${balance.toStringAsFixed(2)}',
                            style: theme.textTheme.displayMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.lg),
                          // Income / Expense Row
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              _BalanceStat(
                                icon: Icons.arrow_downward_rounded,
                                label: 'Income',
                                amount: '$currencySymbol${income.toStringAsFixed(0)}',
                                iconColor: const Color(0xFF6FFBBE),
                              ),
                              Container(
                                width: 1,
                                height: 40,
                                color: Colors.white.withAlpha(51),
                              ),
                              _BalanceStat(
                                icon: Icons.arrow_upward_rounded,
                                label: 'Expense',
                                amount: '$currencySymbol${expense.toStringAsFixed(0)}',
                                iconColor: const Color(0xFFFFB4AB),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                  loading: () => Container(
                    height: 180,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest.withAlpha(77),
                      borderRadius: AppRadius.xxlAll,
                    ),
                    child: const Center(child: CircularProgressIndicator()),
                  ),
                  error: (err, _) => Container(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer.withAlpha(77),
                      borderRadius: AppRadius.xxlAll,
                    ),
                    child: Text('Error loading balances: $err'),
                  ),
                )
                    .animate()
                    .fadeIn(delay: 200.ms, duration: 500.ms)
                    .slideY(begin: 0.1, end: 0, delay: 200.ms, duration: 500.ms),

                const SizedBox(height: AppSpacing.xl),

                // ── Quick Actions ──
                Text(
                  'Quick Actions',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: _QuickActionCard(
                        icon: Icons.remove_circle_outline_rounded,
                        label: 'Expense',
                        color: theme.colorScheme.error,
                        bgColor: theme.colorScheme.errorContainer.withAlpha(77),
                        onTap: () => _showAddTransaction(context, 'expense'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: _QuickActionCard(
                        icon: Icons.add_circle_outline_rounded,
                        label: 'Income',
                        color: context.colors.gainGreen,
                        bgColor: context.colors.chipBackground,
                        onTap: () => _showAddTransaction(context, 'income'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: _QuickActionCard(
                        icon: Icons.calculate_outlined,
                        label: 'Loan / EMI',
                        color: context.colors.accentMint,
                        bgColor: context.colors.chipBackground,
                        onTap: () => context.push('/emi-calculator'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: _QuickActionCard(
                        icon: Icons.pie_chart_outline_rounded,
                        label: 'Wealth Hub',
                        color: theme.colorScheme.tertiary,
                        bgColor: theme.colorScheme.tertiaryContainer.withAlpha(77),
                        onTap: () => context.push('/investments'),
                      ),
                    ),
                  ],
                ).animate().fadeIn(delay: 400.ms, duration: 400.ms),

                const SizedBox(height: AppSpacing.xl),

                // ── Budget Progress Card ──
                budgetsAsync.when(
                  data: (budgets) {
                    if (budgets.isEmpty) return const SizedBox.shrink();

                    // Find overall budget or default to first category budget
                    final overallBudget = budgets.firstWhere(
                      (b) => b['category_id'] == null,
                      orElse: () => budgets.first,
                    );
                    final double budgetAmount = (overallBudget['amount'] as num).toDouble();

                    // Calculate total spent from totals provider
                    final totalSpent = totalsAsync.valueOrNull?['expense'] ?? 0.0;
                    final ratio = budgetAmount > 0 ? (totalSpent / budgetAmount).clamp(0.0, 1.0) : 0.0;

                    return _BudgetProgressCard(
                      theme: theme,
                      isDark: isDark,
                      spent: totalSpent,
                      budget: budgetAmount,
                      ratio: ratio,
                      currencySymbol: currencySymbol,
                    );
                  },
                  loading: () => const SizedBox.shrink(),
                  error: (_, _) => const SizedBox.shrink(),
                ).animate().fadeIn(delay: 500.ms, duration: 400.ms),

                const SizedBox(height: AppSpacing.xl),

                // ── AI Financial Insights & Anomaly Alerts ──
                if (!isGuest) ...[
                  _AiInsightsSection(
                    insightsAsync: insightsAsync,
                    onRetry: () {
                      NeuralNetworkService.clearCache();
                      ref.invalidate(expenseForecastProvider);
                      ref.invalidate(recentAnomaliesProvider);
                      ref.invalidate(aiFinancialInsightsStateProvider);
                    },
                  ).animate().fadeIn(delay: 550.ms, duration: 400.ms),
                  const SizedBox(height: AppSpacing.xl),
                ],

                // ── Recent Activity ──
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Recent Activity',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        // Switch to wallet/budgets tab (index 3)
                        ref.read(dashboardTabProvider.notifier).state = 3;
                      },
                      child: const Text('See All'),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),

                transactionsAsync.when(
                  data: (transactions) {
                    if (transactions.isEmpty) {
                      return Container(
                        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
                        width: double.infinity,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.wallet_giftcard_rounded,
                              size: 48,
                              color: theme.colorScheme.onSurface.withAlpha(77),
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text(
                              'No transactions yet',
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: theme.colorScheme.onSurface.withAlpha(128),
                              ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              'Add your first expense or income above!',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface.withAlpha(102),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return Column(
                      children: transactions
                          .take(5)
                          .toList()
                          .asMap()
                          .entries
                          .map((entry) {
                        final t = entry.value;
                        final isExpense = t['type'] == 'expense';
                        final amount = (t['amount'] as num).toDouble();
                        final dateStr = t['transaction_date'] as String;

                        // Resolve category details
                        final catName = t['categories']?['name'] ?? t['category_name'] ?? 'Other';
                        final catIcon = t['categories']?['icon'] ?? 'more_horiz';
                        final txId = t['id']?.toString();
                        final anomalyMatch = anomaliesAsync.valueOrNull
                            ?.cast<TransactionAnomalyItem?>()
                            .firstWhere(
                              (a) => a?.transaction['id']?.toString() == txId,
                              orElse: () => null,
                            );

                        return InkWell(
                          onTap: anomalyMatch != null
                              ? () => _showAnomalyReviewDialog(
                                    context,
                                    anomalyMatch,
                                    currencySymbol,
                                  )
                              : null,
                          borderRadius: AppRadius.xlAll,
                          child: Container(
                            margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                            padding: const EdgeInsets.all(AppSpacing.lg),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surface,
                              borderRadius: AppRadius.xlAll,
                              border: Border.all(
                                color: anomalyMatch != null
                                    ? Colors.amber.withAlpha(140)
                                    : theme.colorScheme.outlineVariant.withAlpha(77),
                              ),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: (isExpense
                                            ? theme.colorScheme.errorContainer
                                            : AppColors.accentGreen)
                                        .withAlpha(51),
                                    borderRadius: AppRadius.lgAll,
                                  ),
                                  child: Icon(
                                    _getIconData(catIcon),
                                    color: isExpense
                                        ? theme.colorScheme.error
                                        : AppColors.accentGreen,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.md),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              catName,
                                              style: theme.textTheme.titleSmall,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          if (anomalyMatch != null) ...[
                                            const SizedBox(width: AppSpacing.xs),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: Colors.amber.withAlpha(38),
                                                borderRadius: AppRadius.smAll,
                                              ),
                                              child: Text(
                                                'Unusual',
                                                style: theme.textTheme.labelSmall?.copyWith(
                                                  color: Colors.amber.shade300,
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      Text(
                                        dateStr,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: theme.colorScheme.onSurface.withAlpha(128),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Text(
                                  '${isExpense ? "-" : "+"}$currencySymbol${amount.toStringAsFixed(0)}',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: isExpense
                                        ? theme.colorScheme.error
                                        : AppColors.accentGreen,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ).animate().fadeIn(
                              delay: Duration(milliseconds: 600 + entry.key * 80),
                              duration: 300.ms,
                            );
                      }).toList(),
                    );
                  },
                  loading: () => const Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 40.0),
                      child: CircularProgressIndicator(),
                    ),
                  ),
                  error: (err, _) => Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40.0),
                      child: Text('Error loading transactions: $err'),
                    ),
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

// ── Helper Widgets ──

class _BalanceStat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String amount;
  final Color iconColor;

  const _BalanceStat({
    required this.icon,
    required this.label,
    required this.amount,
    required this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: iconColor.withAlpha(51),
            borderRadius: AppRadius.smAll,
          ),
          child: Icon(icon, color: iconColor, size: 18),
        ),
        const SizedBox(width: AppSpacing.sm),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Colors.white.withAlpha(179),
                  ),
            ),
            Text(
              amount,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ],
    );
  }
}

class _QuickActionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Color bgColor;
  final VoidCallback onTap;

  const _QuickActionCard({
    required this.icon,
    required this.label,
    required this.color,
    required this.bgColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.xlAll,
      child: Container(
        padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.lg,
          horizontal: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: AppRadius.xlAll,
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 28),
            const SizedBox(height: AppSpacing.sm),
            Text(
              label,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
                fontSize: 10,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BudgetProgressCard extends StatelessWidget {
  final ThemeData theme;
  final bool isDark;
  final double spent;
  final double budget;
  final double ratio;
  final String currencySymbol;

  const _BudgetProgressCard({
    required this.theme,
    required this.isDark,
    required this.spent,
    required this.budget,
    required this.ratio,
    required this.currencySymbol,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: AppRadius.xlAll,
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withAlpha(77),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Overall Budget',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accentGreen.withAlpha(38),
                  borderRadius: AppRadius.smAll,
                ),
                child: Text(
                  '${(ratio * 100).toInt()}% used',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: AppColors.accentGreen,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ClipRRect(
            borderRadius: AppRadius.smAll,
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 10,
              backgroundColor: theme.colorScheme.outline.withAlpha(38),
              valueColor: AlwaysStoppedAnimation<Color>(
                ratio > 0.8
                    ? theme.colorScheme.error
                    : AppColors.accentGreen,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '$currencySymbol${spent.toStringAsFixed(0)} spent',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withAlpha(153),
                    ),
                  ),
                  Text(
                    '$currencySymbol${budget.toStringAsFixed(0)} budget',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withAlpha(153),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
  }
}

class _AiInsightsSection extends StatelessWidget {
  final AsyncValue<AiInsightsState> insightsAsync;
  final VoidCallback onRetry;

  const _AiInsightsSection({
    required this.insightsAsync,
    required this.onRetry,
  });

  String _formatUpdated(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '${local.day}/${local.month} $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return GlassCard(
      borderRadius: AppRadius.xl,
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                size: 18,
                color: Colors.deepPurpleAccent.shade100,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'AI Financial Insights',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.deepPurple.withAlpha(45),
                  borderRadius: AppRadius.smAll,
                ),
                child: Text(
                  'ML Analyzed',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: Colors.deepPurpleAccent.shade100,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          insightsAsync.when(
            data: (state) {
              final insights = state.insights;
              if (insights.isEmpty) {
                return Text(
                  'Record more expenses to unlock personalized ML spending forecasts and anomaly checks.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withAlpha(153),
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (state.isStale) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amber.withAlpha(32),
                        borderRadius: AppRadius.mdAll,
                        border: Border.all(color: Colors.amber.withAlpha(90)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            size: 16,
                            color: Colors.amber.shade300,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Expanded(
                            child: Text(
                              state.errorMessage != null
                                  ? 'Saved${state.updatedAt != null ? " (${_formatUpdated(state.updatedAt!)})" : ""}: ${state.errorMessage}'
                                  : 'Showing saved insights${state.updatedAt != null ? " from ${_formatUpdated(state.updatedAt!)}" : ""}.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 11,
                                color: Colors.amber.shade200,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: onRetry,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Retry', style: TextStyle(fontSize: 11)),
                          ),
                        ],
                      ),
                    ),
                  ] else if (state.updatedAt != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                      child: Text(
                        'Updated ${_formatUpdated(state.updatedAt!)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 10,
                          color: theme.colorScheme.onSurface.withAlpha(128),
                        ),
                      ),
                    ),
                  ],
                  ...insights.take(3).map((insight) {
                    final color = insight.severity == InsightSeverity.warning
                        ? Colors.amber.shade300
                        : insight.severity == InsightSeverity.positive
                            ? AppColors.accentGreen
                            : Colors.deepPurpleAccent.shade100;
                    final icon = insight.severity == InsightSeverity.warning
                        ? Icons.warning_amber_rounded
                        : insight.severity == InsightSeverity.positive
                            ? Icons.check_circle_outline_rounded
                            : Icons.insights_rounded;

                    return Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(icon, size: 18, color: color),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  insight.title,
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  insight.message,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurface
                                        .withAlpha(179),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              );
            },
            loading: () => Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Analyzing spending with Neural Network...',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withAlpha(153),
                    ),
                  ),
                ),
              ],
            ),
            error: (err, _) => MlStatusErrorCard(
              error: err,
              defaultTitle: 'AI Insights Unavailable',
              onRetry: onRetry,
            ),
          ),
        ],
      ),
    );
  }
}
