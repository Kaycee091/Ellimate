import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/errors/app_exception.dart';

/// What a support request is about. [value] is what the server accepts
/// (supabase/migrations/018_support_requests.sql).
enum SupportCategory {
  problem('problem', 'Something is not working'),
  account('account', 'My account or sign-in'),
  apartment('apartment', 'My apartment or roommates'),
  feedback('feedback', 'Idea or feedback'),
  other('other', 'Something else');

  const SupportCategory(this.value, this.label);
  final String value;
  final String label;

  static SupportCategory fromValue(String? v) =>
      values.firstWhere((c) => c.value == v, orElse: () => other);
}

/// Server-side limits, mirrored so the form can explain them up front.
const supportSubjectMin = 3;
const supportSubjectMax = 120;
const supportMessageMin = 10;
const supportMessageMax = 4000;

/// One of the signed-in user's own requests (never includes admin notes).
class SupportRequestSummary {
  const SupportRequestSummary({
    required this.id,
    required this.createdAt,
    required this.category,
    required this.subject,
    required this.message,
    required this.status,
    this.closedAt,
  });

  final String id;
  final DateTime createdAt;
  final SupportCategory category;
  final String subject;
  final String message;
  final String status; // open | in_progress | closed
  final DateTime? closedAt;

  factory SupportRequestSummary.fromJson(Map<String, dynamic> j) =>
      SupportRequestSummary(
        id: j['id'] as String,
        createdAt: DateTime.parse(j['created_at'] as String).toLocal(),
        category: SupportCategory.fromValue(j['category'] as String?),
        subject: (j['subject'] as String?) ?? '',
        message: (j['message'] as String?) ?? '',
        status: (j['status'] as String?) ?? 'open',
        closedAt: j['closed_at'] == null
            ? null
            : DateTime.parse(j['closed_at'] as String).toLocal(),
      );

  String get statusLabel => supportStatusLabel(status);
}

String supportStatusLabel(String status) => switch (status) {
      'in_progress' => 'In progress',
      'closed' => 'Closed',
      _ => 'Received',
    };

/// Turns a server error from the support functions into a sentence.
String supportErrorMessage(Object error) {
  final msg = error.toString();
  if (msg.contains('too_many_requests')) {
    return "You've sent several requests recently. Please wait a little, or email us.";
  }
  if (msg.contains('invalid_subject')) {
    return 'Please write a short subject ($supportSubjectMin–$supportSubjectMax characters).';
  }
  if (msg.contains('invalid_message')) {
    return 'Please describe the issue in $supportMessageMin–$supportMessageMax characters.';
  }
  if (msg.contains('invalid_category')) return 'Please choose what your request is about.';
  if (msg.contains('not_signed_in')) return 'Please sign in again.';
  return friendlyError(error);
}

class SupportRepository {
  SupportRepository(this._supabase);

  final SupabaseClient _supabase;

  Future<void> submit({
    required SupportCategory category,
    required String subject,
    required String message,
    String? appVersion,
  }) async {
    try {
      await _supabase.rpc('submit_support_request', params: {
        'p_category': category.value,
        'p_subject': subject.trim(),
        'p_message': message.trim(),
        'p_app_version': appVersion,
      });
    } catch (e) {
      throw AppException(message: supportErrorMessage(e), originalError: e);
    }
  }

  Future<List<SupportRequestSummary>> myRequests({int limit = 20}) async {
    try {
      final data = await _supabase
          .rpc('my_support_requests', params: {'p_limit': limit});
      return (data as List? ?? const [])
          .map((e) => SupportRequestSummary.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      throw AppException(message: supportErrorMessage(e), originalError: e);
    }
  }
}
