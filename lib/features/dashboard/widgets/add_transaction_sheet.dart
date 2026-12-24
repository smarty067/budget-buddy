import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../app/theme/design_tokens.dart';
import '../../../app/constants/app_constants.dart';
import '../../../core/models/ml_predictions.dart';
import '../../../core/providers/auth_provider.dart';
import '../../../core/providers/currency_provider.dart';
import '../../../core/providers/data_providers.dart';
import '../../../core/providers/ml_provider.dart';
import '../../../core/services/transaction_service.dart';
import '../../../services/neural_network_service.dart';

/// Modal bottom sheet to add a new transaction (Income or Expense).
class AddTransactionSheet extends ConsumerStatefulWidget {
  final String initialType; // 'expense' or 'income'

  const AddTransactionSheet({
    super.key,
    this.initialType = 'expense',
  });

  @override
  ConsumerState<AddTransactionSheet> createState() => _AddTransactionSheetState();
}

class _AddTransactionSheetState extends ConsumerState<AddTransactionSheet> {
  final _formKey = GlobalKey<FormState>();
  late String _type;
  final _amountController = TextEditingController();
  final _noteController = TextEditingController();
  String? _selectedCategoryId;
  String? _selectedCategoryName;
  DateTime _selectedDate = DateTime.now();
  bool _isSaving = false;

  // ML Expense Categorization state
  bool _userManuallySelectedCategory = false;
  bool _isPredictingCategory = false;
  CategoryPrediction? _aiCategoryPrediction;
  String? _aiPredictionLogId;
  String? _aiValidationStatus;
  String? _aiExplanation;
  String? _aiPredictionHint;
  Timer? _predictDebounce;

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
  }

  @override
  void dispose() {
    _predictDebounce?.cancel();
    _amountController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _scheduleCategoryPrediction() {
    _predictDebounce?.cancel();
    if (_type != 'expense') return;
    final amount = double.tryParse(_amountController.text.trim());
    final note = _noteController.text.trim();
    if (amount == null || amount <= 0 || note.length < 2) return;

    _predictDebounce = Timer(const Duration(milliseconds: 650), () {
      _runCategoryPrediction(silent: true);
    });
  }

  Future<void> _runCategoryPrediction({bool silent = false}) async {
    final isGuest = ref.read(isGuestProvider);
    if (isGuest) {
      if (!silent && mounted) {
        setState(() {
          _aiPredictionHint = 'Sign in to use AI category prediction.';
        });
      }
      return;
    }

    final amount = double.tryParse(_amountController.text.trim());
    final note = _noteController.text.trim();
    if (amount == null || amount <= 0 || note.isEmpty) {
      if (!silent && mounted) {
        setState(() {
          _aiPredictionHint = 'Enter amount and a note (e.g. Swiggy) first.';
        });
      }
      return;
    }

    if (!mounted) return;
    setState(() {
      _isPredictingCategory = true;
      _aiPredictionHint = null;
    });

    try {
      late final CategoryPrediction prediction;
      String? logId;
      String? validationStatus;
      String? explanation;

      try {
        final hybrid = await NeuralNetworkService.predictHybrid(
          endpoint: '/predict/category',
          payload: {
            'amount': amount,
            'transaction_type': _type,
            'location': note,
          },
        );
        prediction = CategoryPrediction.fromJson(hybrid.rawPrediction);
        logId = hybrid.predictionLogId;
        validationStatus = hybrid.validation.status;
        explanation =
            hybrid.aiExplanation.isNotEmpty ? hybrid.aiExplanation : null;
      } catch (_) {
        prediction = await NeuralNetworkService.predictCategory(
          amount: amount,
          transactionType: _type,
          location: note,
        );
      }

      if (!mounted) return;
      final categories = ref.read(categoriesProvider).valueOrNull ?? [];
      Map<String, dynamic>? matchedCat;
      final predictedLower = prediction.predictedCategory.toLowerCase();

      for (final cat in categories) {
        final nameLower = (cat['name'] as String? ?? '').toLowerCase();
        if (nameLower == predictedLower ||
            nameLower.contains(predictedLower) ||
            predictedLower.contains(nameLower)) {
          matchedCat = cat;
          break;
        }
      }

      setState(() {
        _aiCategoryPrediction = prediction;
        _aiPredictionLogId = logId;
        _aiValidationStatus = validationStatus;
        _aiExplanation = explanation;
        _isPredictingCategory = false;
        // Never overwrite a category the user manually selected
        if (!_userManuallySelectedCategory && matchedCat != null) {
          _selectedCategoryId = matchedCat['id'] as String?;
          _selectedCategoryName = matchedCat['name'] as String?;
        }
      });
    } on NeuralNetworkException catch (e) {
      if (!mounted) return;
      setState(() {
        _isPredictingCategory = false;
        _aiPredictionHint = silent ? null : e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isPredictingCategory = false;
        _aiPredictionHint =
            silent ? null : 'AI category unavailable; select manually.';
      });
    }
  }

  Future<void> _selectDate(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
                  primary: _type == 'expense'
                      ? Theme.of(context).colorScheme.error
                      : AppColors.accentGreen,
                ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
      });
    }
  }

  Future<void> _saveTransaction() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedCategoryId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a category')),
      );
      return;
    }

    final amount = double.tryParse(_amountController.text);
    if (amount == null || amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a valid amount')),
      );
      return;
    }

    setState(() => _isSaving = true);

    try {
      final isGuest = ref.read(isGuestProvider);
      final savedTx = await TransactionService.create(
        categoryId: _selectedCategoryId!,
        type: _type,
        amount: amount,
        note: _noteController.text.trim().isNotEmpty ? _noteController.text.trim() : null,
        transactionDate: _selectedDate,
        categoryName: _selectedCategoryName,
        isGuest: isGuest,
      );

      // Record continuous-learning feedback if AI predicted a category
      if (!isGuest && _aiCategoryPrediction != null && _selectedCategoryName != null) {
        final predicted = _aiCategoryPrediction!.predictedCategory;
        final isCorrection =
            predicted.toLowerCase() != _selectedCategoryName!.toLowerCase();
        NeuralNetworkService.submitFeedback(
          feedbackType:
              isCorrection ? 'category_correction' : 'category_confirmation',
          predictedLabel: predicted,
          correctedLabel: _selectedCategoryName!,
          predictionLogId: _aiPredictionLogId,
          transactionId: savedTx['id']?.toString(),
          amount: amount,
          location: _noteController.text.trim(),
        );
      }

      // Invalidate the data providers to force reload
      ref.invalidate(transactionsProvider);
      ref.invalidate(monthlyTotalsProvider);
      ref.invalidate(expenseForecastProvider);
      ref.invalidate(recentAnomaliesProvider);
      ref.invalidate(aiFinancialInsightsProvider);

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${_type == 'expense' ? 'Expense' : 'Income'} added successfully!'),
            backgroundColor: _type == 'expense' ? Colors.redAccent : AppColors.accentGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save transaction: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  IconData _getIconData(String iconName) {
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final categoriesAsync = ref.watch(categoriesProvider);
    final currencySymbol = ref.watch(currencySymbolProvider);

    // Accent color: red for expense, green for income
    final accentColor = _type == 'expense' ? theme.colorScheme.error : AppColors.accentGreen;
    final containerBg = _type == 'expense'
        ? theme.colorScheme.errorContainer.withAlpha(26)
        : AppColors.accentGreen.withAlpha(20);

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

              // Title & Type Switcher Toggle
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Add Transaction',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Container(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest.withAlpha(128),
                      borderRadius: AppRadius.xlAll,
                    ),
                    padding: const EdgeInsets.all(4),
                    child: Row(
                      children: [
                        _ToggleButton(
                          label: 'Expense',
                          isActive: _type == 'expense',
                          activeColor: theme.colorScheme.error,
                          onTap: () => setState(() => _type = 'expense'),
                        ),
                        _ToggleButton(
                          label: 'Income',
                          isActive: _type == 'income',
                          activeColor: AppColors.accentGreen,
                          onTap: () => setState(() => _type = 'income'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),

              // Amount Input
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: containerBg,
                  borderRadius: AppRadius.xlAll,
                  border: Border.all(
                    color: accentColor.withAlpha(51),
                    width: 1.5,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      currencySymbol,
                      style: theme.textTheme.displaySmall?.copyWith(
                        color: accentColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: TextFormField(
                        controller: _amountController,
                        onChanged: (_) => _scheduleCategoryPrediction(),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        style: theme.textTheme.displaySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: isDark ? Colors.white : Colors.black,
                        ),
                        decoration: const InputDecoration(
                          hintText: '0.00',
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Enter amount';
                          }
                          if (double.tryParse(value) == null) {
                            return 'Enter numbers only';
                          }
                          return null;
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xl),

              // Category Selector Header + AI Predict button
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Category',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (_type == 'expense')
                    TextButton.icon(
                      onPressed: _isPredictingCategory
                          ? null
                          : () => _runCategoryPrediction(silent: false),
                      icon: _isPredictingCategory
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_awesome_rounded, size: 16),
                      label: Text(
                        _isPredictingCategory ? 'Predicting...' : 'AI Predict',
                        style: const TextStyle(fontSize: 12),
                      ),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.deepPurpleAccent.shade100,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                ],
              ),
              if (_aiCategoryPrediction != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.deepPurple.withAlpha(38),
                    borderRadius: AppRadius.mdAll,
                    border: Border.all(
                      color: Colors.deepPurpleAccent.withAlpha(90),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_rounded,
                        size: 14,
                        color: Colors.deepPurpleAccent.shade100,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _aiCategoryPrediction!.confidence != null
                                  ? 'AI Prediction: ${_aiCategoryPrediction!.predictedCategory} (${(_aiCategoryPrediction!.confidence! * 100).clamp(0, 100).toStringAsFixed(0)}%)'
                                  : 'AI Prediction: ${_aiCategoryPrediction!.predictedCategory}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: Colors.deepPurpleAccent.shade100,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (_aiExplanation != null)
                              Text(
                                _aiValidationStatus != null
                                    ? '[${_aiValidationStatus!.toUpperCase()}] $_aiExplanation'
                                    : _aiExplanation!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 11,
                                  color: theme.colorScheme.onSurface.withAlpha(179),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (_aiPredictionHint != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _aiPredictionHint!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withAlpha(153),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),

              // Category Chips List
              SizedBox(
                height: 52,
                child: categoriesAsync.when(
                  data: (categories) {
                    return ListView.builder(
                      scrollDirection: Axis.horizontal,
                      itemCount: categories.length,
                      itemBuilder: (context, index) {
                        final cat = categories[index];
                        final id = cat['id'] as String;
                        final name = cat['name'] as String;
                        final isSelected = _selectedCategoryId == id;

                        return Padding(
                          padding: const EdgeInsets.only(right: AppSpacing.sm),
                          child: ChoiceChip(
                            label: Row(
                              children: [
                                Icon(
                                  _getIconData(cat['icon'] as String),
                                  size: 16,
                                  color: isSelected
                                      ? Colors.white
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Text(name),
                              ],
                            ),
                            selected: isSelected,
                            selectedColor: accentColor,
                            labelStyle: theme.textTheme.labelMedium?.copyWith(
                              color: isSelected
                                  ? Colors.white
                                  : theme.colorScheme.onSurface,
                              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                            ),
                            onSelected: (selected) {
                              setState(() {
                                _userManuallySelectedCategory = true;
                                _selectedCategoryId = selected ? id : null;
                                _selectedCategoryName = selected ? name : null;
                              });
                            },
                          ),
                        );
                      },
                    );
                  },
                  loading: () => const Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                  error: (err, _) => Text('Error loading categories: $err'),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),

              // Date Selector Button
              InkWell(
                onTap: () => _selectDate(context),
                borderRadius: AppRadius.mdAll,
                child: Container(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.mdAll,
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant.withAlpha(102),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.calendar_today_rounded,
                              size: 20, color: theme.colorScheme.onSurfaceVariant),
                          const SizedBox(width: AppSpacing.md),
                          Text(
                            'Date',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        '${_selectedDate.day}/${_selectedDate.month}/${_selectedDate.year}',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: accentColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),

              // Note Text Field
              TextFormField(
                controller: _noteController,
                onChanged: (_) => _scheduleCategoryPrediction(),
                maxLength: AppConstants.maxNoteLength,
                decoration: const InputDecoration(
                  labelText: 'Note (Optional)',
                  hintText: 'e.g. Dinner with family',
                  prefixIcon: Icon(Icons.description_outlined),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),

              // Save Button
              SizedBox(
                height: 56,
                child: ElevatedButton(
                  onPressed: _isSaving ? null : _saveTransaction,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accentColor,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.xlAll,
                    ),
                  ),
                  child: _isSaving
                      ? const SizedBox(
                          height: 24,
                          width: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Save Transaction',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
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

class _ToggleButton extends StatelessWidget {
  final String label;
  final bool isActive;
  final Color activeColor;
  final VoidCallback onTap;

  const _ToggleButton({
    required this.label,
    required this.isActive,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppAnimation.fast,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
        decoration: BoxDecoration(
          color: isActive ? activeColor : Colors.transparent,
          borderRadius: AppRadius.xlAll,
        ),
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: isActive ? Colors.white : theme.colorScheme.onSurfaceVariant,
            fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
