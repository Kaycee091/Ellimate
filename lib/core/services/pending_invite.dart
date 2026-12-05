import 'package:shared_preferences/shared_preferences.dart';

/// An invitation code that arrived through a link (ellimate://join?code=…)
/// and waits until the user is signed in and confirms the join. Kept on the
/// device so it survives registering, verifying the email and logging in.
/// Joining never happens automatically: the join screen always asks first.
class PendingInvite {
  PendingInvite._();

  static const _key = 'pending_invite_code';
  static String? _code;

  static String? get code => _code;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _code = prefs.getString(_key);
    } catch (_) {
      _code = null;
    }
  }

  static Future<void> set(String? code) async {
    final clean = code == null ? null : normalize(code);
    _code = (clean == null || clean.isEmpty) ? null : clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_code == null) {
        await prefs.remove(_key);
      } else {
        await prefs.setString(_key, _code!);
      }
    } catch (_) {
      // Memory copy still works for this session.
    }
  }

  static Future<void> clear() => set(null);

  /// Extracts a code from what the user pasted: the bare code, a link
  /// (ellimate://join?code=ABCD2345) or a whole invitation message.
  static String normalize(String input) {
    final text = input.trim();
    final fromLink = RegExp(r'[?&]code=([A-Za-z0-9]+)').firstMatch(text);
    if (fromLink != null) return fromLink.group(1)!.toUpperCase();
    final labelled =
        RegExp(r'code[:\s]+([A-Za-z0-9]{4,12})\b', caseSensitive: false)
            .firstMatch(text);
    if (labelled != null) return labelled.group(1)!.toUpperCase();
    return text.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
  }
}
