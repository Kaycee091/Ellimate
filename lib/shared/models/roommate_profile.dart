/// A roommate's profile as permitted apartment members may see it
/// (returned by the `get_roommate_profile` RPC).
class RoommateProfile {
  const RoommateProfile({
    required this.id,
    required this.name,
    required this.email,
    this.avatarUrl,
    this.phone,
    this.bio,
    this.memberSince,
    required this.role,
    required this.joinedAt,
    required this.apartmentName,
    required this.choresPending,
    required this.choresCompleted,
  });

  final String id;
  final String name;
  final String email;
  final String? avatarUrl;
  final String? phone;
  final String? bio;
  final DateTime? memberSince;
  final String role;
  final DateTime joinedAt;
  final String apartmentName;
  final int choresPending;
  final int choresCompleted;

  bool get isAdmin => role == 'admin';

  static DateTime? _date(Object? v) =>
      v is String ? DateTime.tryParse(v) : null;

  factory RoommateProfile.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(Object? v) =>
        v is String && v.trim().isNotEmpty ? v.trim() : null;
    return RoommateProfile(
      id: json['id'] as String,
      name: nonEmpty(json['name']) ?? 'Roommate',
      email: (json['email'] as String?) ?? '',
      avatarUrl: nonEmpty(json['avatar_url']),
      phone: nonEmpty(json['phone']),
      bio: nonEmpty(json['bio']),
      memberSince: _date(json['member_since']),
      role: (json['role'] as String?) ?? 'member',
      joinedAt: _date(json['joined_at']) ?? DateTime.now(),
      apartmentName: (json['apartment_name'] as String?) ?? '',
      choresPending: (json['chores_pending'] as num?)?.toInt() ?? 0,
      choresCompleted: (json['chores_completed'] as num?)?.toInt() ?? 0,
    );
  }
}
