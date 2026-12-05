part 'currency_data.dart';

/// A country that uses a currency, with its ISO 3166 code (for the flag).
class CurrencyCountry {
  const CurrencyCountry(this.code, this.name);

  final String code;
  final String name;

  /// Flag emoji built from the two-letter code ("EU" gives the EU flag).
  String get flag => String.fromCharCodes(
      code.toUpperCase().codeUnits.map((c) => 0x1F1E6 + c - 0x41));
}

/// An ISO 4217 currency. [decimals] is its number of minor-unit digits
/// (0 for JPY, 2 for NGN, 3 for KWD); amounts are never converted.
class Currency {
  const Currency(this.code, this.name, this.symbol, this.decimals,
      [this.countries = const []]);

  final String code;
  final String name;
  final String symbol;
  final int decimals;
  final List<CurrencyCountry> countries;

  String get flag => countries.isEmpty ? '💱' : countries.first.flag;

  /// "Nigeria", "Eurozone, Germany, France +11"
  String get countryLabel {
    if (countries.isEmpty) return '';
    if (countries.length <= 3) return countries.map((c) => c.name).join(', ');
    return '${countries.take(3).map((c) => c.name).join(', ')} +${countries.length - 3}';
  }

  /// Shown first in the picker.
  static const commonCodes = [
    'NGN',
    'USD',
    'EUR',
    'GBP',
    'GHS',
    'ZAR',
    'KES',
    'CAD',
    'JPY',
    'INR',
    'CNY',
    'AUD',
    'XOF',
    'XAF',
    'EGP',
    'AED',
  ];

  static final Map<String, Currency> _byCode = {
    for (final c in _isoCurrencies) c.code: c,
  };

  /// Every active ISO 4217 currency, A–Z by code.
  static List<Currency> get all => _isoCurrencies;

  static List<Currency> get common => [
        for (final c in commonCodes)
          if (_byCode[c] != null) _byCode[c]!
      ];

  /// Any code, including one not in the list (kept as is, two decimals).
  static Currency of(String code) =>
      _byCode[code] ?? Currency(code, code, code, 2);

  static bool isKnown(String code) => _byCode.containsKey(code);

  static int decimalsOf(String code) => of(code).decimals;

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return code.toLowerCase().contains(q) ||
        name.toLowerCase().contains(q) ||
        symbol.toLowerCase() == q ||
        countries.any((c) => c.name.toLowerCase().contains(q));
  }
}
