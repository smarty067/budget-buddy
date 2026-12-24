import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../app/theme/design_tokens.dart';
import '../../../core/providers/auth_provider.dart';
import '../../../core/providers/currency_provider.dart';
import '../../../core/providers/data_providers.dart';
import '../../../core/services/budget_service.dart';
import '../../../core/services/category_service.dart';
import '../../../core/services/transaction_service.dart';

/// Bottom sheet to add money to an existing savings goal and optionally
/// deduct it from the main Home Total Balance by recording a savings transaction.
class AddGoalMoneySheet extends ConsumerStatefulWidget {
  final Map<String, dynamic> goal;

  const AddGoalMoneySheet({
    super.key,
    required this.goal,
  });

  @override
  ConsumerState<AddGoalMoneySheet> createState() => _AddGoalMoneySheetState();
}

class _AddGoalMoneySheetState extends ConsumerState<AddGoalMoneySheet> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  bool _deductFromBalance = true;
  bool _isSaving = false;

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  double get _currentAmount =>
      (widget.goal['current_amount'] as num?)?.toDouble() ?? 0.0;

  double get _targetAmount =>
      (widget.goal['target_amount'] as num?)?.toDouble() ?? 0.0;

  double get _remaining =>
      (_targetAmount - _currentAmount).clamp(0.0, double.infinity);

  String get _goalTitle => (widget.goal['title'] as String?) ?? 'Savings Goal';

  String get _goalId => widget.goal['id'] as String;

  Future<Map<String, String>> _resolveSavingsCategory({
    required bool isGuest,
  }) async {
    final categories = await CategoryService.getAll(isGuest: isGuest);

    // 1. Prefer an existing "Savings" category
    for (final cat in categories) {
      final name = (cat['name'] as String? ?? '').toLowerCase();
      final id = cat['id'] as String?;
      if (name == 'savings' && id != null && id.isNotEmpty) {
        return {'id': id, 'name': cat['name'] as String};
      }
    }

    // 2. Otherwise create a "Savings" category so cloud FK (UUID) is valid
    try {
      final created = await CategoryService.create(
        name: 'Savings',
        icon: 'savings',
        isGuest: isGuest,
      );
      return {
        'id': created['id'] as String,
        'name': (created['name'] as String?) ?? 'Savings',
      };
    } catch (_) {
      // 3. Fallback to "Other" or first existing category
      for (final cat in categories) {
        final name = (cat['name'] as String? ?? '').toLowerCase();
        final id = cat['id'] as String?;
        if (name == 'other' && id != null && id.isNotEmpty) {
          return {'id': id, 'name': cat['name'] as String};
        }
      }
      if (categories.isNotEmpty) {
        final first = categories.first;
        return {
          'id': first['id'] as String,
          'name': (first['name'] as String?) ?? 'Savings',
        };
      }
      rethrow;
    }
  }

  Future<void> _submit(double availableBalance) async {
    if (!_formKey.currentState!.validate()) return;

    final amount = double.tryParse(_amountController.text.trim());
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a valid amount greater than 0')),
      );
      return;
    }

    final isGuest = ref.read(isGuestProvider);
    final currencySymbol = ref.read(currencySymbolProvider);

    setState(() => _isSaving = true);

    try {
      // 1. If deducting from Home Balance, create the expense transaction first
      if (_deductFromBalance) {
        final cat = await _resolveSavingsCategory(isGuest: isGuest);
        await TransactionService.create(
          categoryId: cat['id']!,
          categoryName: cat['name'],
          type: 'expense',
          amount: amount,
          note: 'Saved to goal: $_goalTitle',
          isGuest: isGuest,
        );
      }

      // 2. Update the savings goal's saved amount
      final newTotal = _currentAmount + amount;
      await BudgetService.updateGoalAmount(
        id: _goalId,
        currentAmount: newTotal,
        isGuest: isGuest,
      );

      // 3. Refresh all dependent providers so Home Balance and Goals update immediately
      ref.invalidate(savingsGoalsProvider);
      ref.invalidate(monthlyTotalsProvider);
      ref.invalidate(transactionsProvider);
      ref.invalidate(budgetsProvider);
      ref.invalidate(categoriesProvider);

      if (mounted) {
        Navigator.pop(context);
        final msg = _deductFromBalance
            ? 'Added $currencySymbol${amount.toStringAsFixed(0)} to $_goalTitle (deducted from Home Balance)'
            : 'Added $currencySymbol${amount.toStringAsFixed(0)} to $_goalTitle';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: AppColors.accentGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to add money to goal: $e'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currencySymbol = ref.watch(currencySymbolProvider);
    final totalsAsync = ref.watch(monthlyTotalsProvider);
    final totals = totalsAsync.valueOrNull;
    final availableBalance =
        (totals?['income'] ?? 0.0) - (totals?['expense'] ?? 0.0);

    final quickAmounts = <double>[
      if (_remaining > 0) _remaining,
      500,
      1000,
      2000,
      5000,
    ];
    final enteredAmount = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final exceedsBalance = _deductFromBalance &&
        totals != null &&
        enteredAmount > 0 &&
        enteredAmount > availableBalance;

    return Container(
      padding: EdgeInsets.only(
        top: AppSpacing.xl,
        left: AppSpacing.lg,
        right: AppSpacing.lg,
        bottom: MediaQuery.of(context).viewInsets.bottom + AppSpacing.xl,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(AppRadius.xxl),
          topRight: Radius.circular(AppRadius.xxl),
        ),
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Pull Bar
              Center(
                child: Container(
                  width: 48,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outlineVariant,
                    borderRadius: AppRadius.smAll,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),

              // Header
              Text(
                'Add Money to Goal',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$_goalTitle · Saved $currencySymbol${_currentAmount.toStringAsFixed(0)} of $currencySymbol${_targetAmount.toStringAsFixed(0)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface.withAlpha(153),
                ),
              ),
              const SizedBox(height: AppSpacing.md),

              // Available Home Balance pill
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withAlpha(110),
                  borderRadius: AppRadius.mdAll,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.account_balance_wallet_rounded,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          'Home Balance',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      totalsAsync.isLoading
                          ? '...'
                          : '$currencySymbol${availableBalance.toStringAsFixed(2)}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: availableBalance < 0
                            ? theme.colorScheme.error
                            : theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),

              // Amount Input
              TextFormField(
                controller: _amountController,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Amount to Add',
                  hintText: '0.00',
                  prefixText: '$currencySymbol ',
                  prefixIcon: const Icon(Icons.savings_outlined),
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Amount is required';
                  }
                  final parsed = double.tryParse(value.trim());
                  if (parsed == null || parsed <= 0) {
                    return 'Enter a valid amount greater than 0';
                  }
                  return null;
                },
              ),
              const SizedBox(height: AppSpacing.md),

              // Quick amount chips
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: quickAmounts.map((amt) {
                  final isRem = amt == _remaining && _remaining > 0;
                  final label = isRem
                      ? 'Remaining ($currencySymbol${amt.toStringAsFixed(0)})'
                      : '+$currencySymbol${amt.toStringAsFixed(0)}';
                  return ActionChip(
                    label: Text(label),
                    onPressed: () {
                      _amountController.text = amt.toStringAsFixed(0);
                      setState(() {});
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: AppSpacing.md),

              // Deduct from Home Balance toggle
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Deduct from Home Balance',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                subtitle: Text(
                  _deductFromBalance
                      ? 'Records a Savings expense so your Home page balance updates'
                      : 'Only increases goal progress without changing Home Balance',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withAlpha(153),
                  ),
                ),
                value: _deductFromBalance,
                activeTrackColor: theme.colorScheme.primary,
                onChanged: (val) => setState(() => _deductFromBalance = val),
              ),

              if (exceedsBalance) ...[
                const SizedBox(height: AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer.withAlpha(140),
                    borderRadius: AppRadius.mdAll,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          'This amount is more than your current monthly Home Balance. Proceeding will make it negative.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: AppSpacing.xl),

              // Save Button
              SizedBox(
                height: 54,
                child: ElevatedButton.icon(
                  onPressed: _isSaving ? null : () => _submit(availableBalance),
                  icon: _isSaving
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.add_rounded),
                  label: Text(
                    _isSaving ? 'Adding...' : 'Add to Savings Goal',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.xlAll,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
