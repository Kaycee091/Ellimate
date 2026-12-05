import 'package:flutter/material.dart';

/// Built-in poll categories (the database stores [key]). Admins can add
/// their own categories; those use [PollCategory.custom].
enum PollCategory {
  apartmentDecisions(
      'apartment_decisions', 'Apartment decisions', Icons.home_work_outlined),
  cleaningChores('cleaning_chores', 'Cleaning and chores',
      Icons.cleaning_services_outlined),
  sharedExpenses('shared_expenses', 'Shared expenses',
      Icons.account_balance_wallet_outlined),
  purchases('purchases', 'Purchases', Icons.shopping_bag_outlined),
  maintenance('maintenance', 'Maintenance', Icons.build_outlined),
  laundry('laundry', 'Laundry', Icons.local_laundry_service_outlined),
  apartmentRules('apartment_rules', 'Apartment rules', Icons.gavel_outlined),
  meetingsEvents(
      'meetings_events', 'Meetings and events', Icons.event_outlined),
  generalSuggestions('general_suggestions', 'General suggestions',
      Icons.lightbulb_outline_rounded),
  other('other', 'Other', Icons.more_horiz_rounded),
  custom('custom', 'Custom', Icons.label_outline_rounded);

  const PollCategory(this.key, this.label, this.icon);
  final String key;
  final String label;
  final IconData icon;

  static PollCategory fromKey(String? key) => PollCategory.values
      .firstWhere((c) => c.key == key, orElse: () => PollCategory.other);

  /// The categories offered in the form (custom ones are listed separately).
  static List<PollCategory> get builtIn =>
      values.where((c) => c != PollCategory.custom).toList();
}

enum PollStatus {
  draft,
  active,
  closed;

  static PollStatus fromKey(String? key) => PollStatus.values
      .firstWhere((s) => s.name == key, orElse: () => PollStatus.draft);
}

/// Who can see the results before the poll closes. Admins always can.
enum ResultsVisibility {
  always('always', 'Always', 'Members see results at any time'),
  afterVote('after_vote', 'After voting', 'Members see results once they vote'),
  afterClose('after_close', 'When the poll closes',
      'Results stay hidden until voting ends');

  const ResultsVisibility(this.key, this.label, this.description);
  final String key;
  final String label;
  final String description;

  static ResultsVisibility fromKey(String? key) => values
      .firstWhere((v) => v.key == key, orElse: () => ResultsVisibility.always);
}

class PollCustomCategory {
  const PollCustomCategory({required this.id, required this.name});
  final String id;
  final String name;

  factory PollCustomCategory.fromJson(Map<String, dynamic> json) =>
      PollCustomCategory(
        id: json['id'] as String,
        name: json['name'] as String,
      );
}

class PollOption {
  const PollOption(
      {required this.id, required this.label, required this.position});
  final String id;
  final String label;
  final int position;

  factory PollOption.fromJson(Map<String, dynamic> json) => PollOption(
        id: json['id'] as String,
        label: json['label'] as String,
        position: (json['position'] as num?)?.toInt() ?? 0,
      );
}

class Poll {
  const Poll({
    required this.id,
    required this.apartmentId,
    required this.title,
    this.description,
    required this.category,
    this.customCategoryId,
    this.customCategoryName,
    required this.isAnonymous,
    required this.allowVoteChange,
    required this.resultsVisibility,
    required this.status,
    this.expiresAt,
    this.activatedAt,
    this.closedAt,
    required this.totalVotes,
    this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.options = const [],
  });

  final String id;
  final String apartmentId;
  final String title;
  final String? description;
  final PollCategory category;
  final String? customCategoryId;
  final String? customCategoryName;
  final bool isAnonymous;
  final bool allowVoteChange;
  final ResultsVisibility resultsVisibility;
  final PollStatus status;
  final DateTime? expiresAt;
  final DateTime? activatedAt;
  final DateTime? closedAt;
  final int totalVotes;
  final String? createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<PollOption> options;

  String get categoryLabel => category == PollCategory.custom
      ? (customCategoryName ?? 'Other')
      : category.label;

  IconData get categoryIcon => category.icon;

  /// Active but past its expiry: the server closes it on the next check,
  /// so the app already treats it as closed. [now] should be server time.
  bool isExpired(DateTime now) => expiresAt != null && !expiresAt!.isAfter(now);

  bool isOpen(DateTime now) => status == PollStatus.active && !isExpired(now);
  bool isClosed(DateTime now) =>
      status == PollStatus.closed ||
      (status == PollStatus.active && isExpired(now));

  static DateTime? _date(Object? v) =>
      v is String ? DateTime.tryParse(v) : null;

  factory Poll.fromJson(Map<String, dynamic> json) {
    final opts = json['poll_options'];
    final custom = json['poll_categories'];
    return Poll(
      id: json['id'] as String,
      apartmentId: json['apartment_id'] as String,
      title: json['title'] as String,
      description: json['description'] as String?,
      category: PollCategory.fromKey(json['category'] as String?),
      customCategoryId: json['custom_category_id'] as String?,
      customCategoryName: custom is Map ? custom['name'] as String? : null,
      isAnonymous: json['is_anonymous'] == true,
      allowVoteChange: json['allow_vote_change'] != false,
      resultsVisibility:
          ResultsVisibility.fromKey(json['results_visibility'] as String?),
      status: PollStatus.fromKey(json['status'] as String?),
      expiresAt: _date(json['expires_at']),
      activatedAt: _date(json['activated_at']),
      closedAt: _date(json['closed_at']),
      totalVotes: (json['total_votes'] as num?)?.toInt() ?? 0,
      createdBy: json['created_by'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: _date(json['updated_at']) ??
          DateTime.parse(json['created_at'] as String),
      options: opts is List
          ? (opts
              .map((o) =>
                  PollOption.fromJson(Map<String, dynamic>.from(o as Map)))
              .toList()
            ..sort((a, b) => a.position.compareTo(b.position)))
          : const [],
    );
  }

  /// A copy with a newer version of the poll row (from Realtime), keeping
  /// the options and category name that the row does not carry.
  Poll mergeRow(Map<String, dynamic> row) {
    final p = Poll.fromJson(row);
    return Poll(
      id: p.id,
      apartmentId: p.apartmentId,
      title: p.title,
      description: p.description,
      category: p.category,
      customCategoryId: p.customCategoryId,
      customCategoryName:
          p.customCategoryId == customCategoryId ? customCategoryName : null,
      isAnonymous: p.isAnonymous,
      allowVoteChange: p.allowVoteChange,
      resultsVisibility: p.resultsVisibility,
      status: p.status,
      expiresAt: p.expiresAt,
      activatedAt: p.activatedAt,
      closedAt: p.closedAt,
      totalVotes: p.totalVotes,
      createdBy: p.createdBy,
      createdAt: p.createdAt,
      updatedAt: p.updatedAt,
      options: options,
    );
  }
}

class PollVoter {
  const PollVoter({required this.userId, required this.name, this.avatarUrl});
  final String userId;
  final String name;
  final String? avatarUrl;

  factory PollVoter.fromJson(Map<String, dynamic> json) => PollVoter(
        userId: json['user_id'] as String,
        name: (json['name'] as String?) ?? 'Roommate',
        avatarUrl: json['avatar_url'] as String?,
      );
}

class PollOptionResult {
  const PollOptionResult({
    required this.id,
    required this.label,
    required this.position,
    this.votes,
    this.voters,
  });

  final String id;
  final String label;
  final int position;

  /// Null when the results are hidden from this member.
  final int? votes;

  /// Null for anonymous polls or hidden results.
  final List<PollVoter>? voters;

  factory PollOptionResult.fromJson(Map<String, dynamic> json) {
    final voters = json['voters'];
    return PollOptionResult(
      id: json['id'] as String,
      label: json['label'] as String,
      position: (json['position'] as num?)?.toInt() ?? 0,
      votes: (json['votes'] as num?)?.toInt(),
      voters: voters is List
          ? voters
              .map((v) =>
                  PollVoter.fromJson(Map<String, dynamic>.from(v as Map)))
              .toList()
          : null,
    );
  }
}

class PollResults {
  const PollResults({
    required this.pollId,
    required this.totalVotes,
    this.myOptionId,
    required this.resultsVisible,
    required this.serverTime,
    required this.options,
  });

  final String pollId;
  final int totalVotes;
  final String? myOptionId;
  final bool resultsVisible;
  final DateTime serverTime;
  final List<PollOptionResult> options;

  bool get hasVoted => myOptionId != null;

  /// Share of the votes for an option, 0–1.
  double share(PollOptionResult o) =>
      totalVotes == 0 || o.votes == null ? 0 : o.votes! / totalVotes;

  /// Options with the most votes (several when tied; none without votes).
  Set<String> get leaders {
    if (!resultsVisible || totalVotes == 0) return const {};
    final top =
        options.map((o) => o.votes ?? 0).fold(0, (a, b) => a > b ? a : b);
    if (top == 0) return const {};
    return {
      for (final o in options)
        if ((o.votes ?? 0) == top) o.id
    };
  }

  factory PollResults.fromJson(Map<String, dynamic> json) {
    final opts = (json['options'] as List? ?? const [])
        .map((o) =>
            PollOptionResult.fromJson(Map<String, dynamic>.from(o as Map)))
        .toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    return PollResults(
      pollId: json['poll_id'] as String,
      totalVotes: (json['total_votes'] as num?)?.toInt() ?? 0,
      myOptionId: json['my_option_id'] as String?,
      resultsVisible: json['results_visible'] == true,
      serverTime:
          DateTime.tryParse('${json['server_time']}') ?? DateTime.now().toUtc(),
      options: opts,
    );
  }
}
