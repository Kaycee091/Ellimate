import 'package:flutter/material.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../models/currency.dart';

/// Bottom sheet listing every ISO 4217 currency: common ones first, then
/// all of them A–Z, with search by code, name, symbol or country.
Future<String?> showCurrencyPicker(BuildContext context, String selected) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.cardSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _CurrencySheet(selected: selected),
  );
}

/// Read-only field that opens the picker.
class CurrencyField extends StatelessWidget {
  const CurrencyField({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = Currency.of(value);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: enabled
          ? () async {
              final picked = await showCurrencyPicker(context, value);
              if (picked != null) onChanged(picked);
            }
          : null,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: 'Currency',
          enabled: enabled,
          suffixIcon: const Icon(Icons.arrow_drop_down_rounded),
        ),
        child: Row(
          children: [
            Text(c.flag, style: const TextStyle(fontSize: 18)),
            const SizedBox(width: 6),
            Text(c.code, style: AppTypography.bodySemiBold),
          ],
        ),
      ),
    );
  }
}

class _CurrencySheet extends StatefulWidget {
  const _CurrencySheet({required this.selected});
  final String selected;

  @override
  State<_CurrencySheet> createState() => _CurrencySheetState();
}

class _CurrencySheetState extends State<_CurrencySheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final searching = _query.trim().isNotEmpty;
    final all = Currency.all.where((c) => c.matches(_query)).toList();
    final common = searching ? const <Currency>[] : Currency.common;

    Widget tile(Currency c) {
      final selected = c.code == widget.selected;
      return ListTile(
        key: ValueKey('currency-${c.code}'),
        leading: Text(c.flag, style: const TextStyle(fontSize: 26)),
        title: Text('${c.name} (${c.code})', style: AppTypography.bodySemiBold),
        subtitle: Text(
          [
            if (c.countryLabel.isNotEmpty) c.countryLabel,
            c.symbol,
            if (c.decimals != 2)
              c.decimals == 0 ? 'no decimals' : '${c.decimals} decimals',
          ].join(' · '),
          style: AppTypography.small,
        ),
        trailing: selected
            ? const Icon(Icons.check_rounded, color: AppColors.primaryCoral)
            : null,
        onTap: () => Navigator.pop(context, c.code),
      );
    }

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (_, controller) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: TextField(
              autofocus: false,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: 'Search currency or country',
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: ListView(
              controller: controller,
              children: [
                if (common.isNotEmpty) ...[
                  _header('Common currencies'),
                  for (final c in common) tile(c),
                  _header('All currencies (A–Z)'),
                ],
                for (final c in all) tile(c),
                if (all.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('No currency matches "$_query".',
                        textAlign: TextAlign.center,
                        style: AppTypography.small),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: Text(text,
            style: AppTypography.caption.copyWith(
                fontWeight: FontWeight.w700, color: AppColors.secondaryText)),
      );
}
