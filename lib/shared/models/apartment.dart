import 'member_permissions.dart';

class Apartment {
  const Apartment({
    required this.id,
    required this.name,
    this.description,
    this.inviteCode,
    this.inviteCodeUpdatedAt,
    this.inviteCodeRevokedAt,
    this.ownerId,
    this.membersCanShareInvite = false,
    required this.createdBy,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String? description;
  final String? inviteCode;
  final DateTime? inviteCodeUpdatedAt;
  final DateTime? inviteCodeRevokedAt;

  /// The main administrator. Null only on databases before migration 009.
  final String? ownerId;

  /// Whether ordinary members may share the invitation link.
  final bool membersCanShareInvite;
  final String createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get hasActiveInviteCode => inviteCode != null && inviteCode!.isNotEmpty;

  /// The main administrator (falls back to the creator on old databases).
  bool isOwner(String? userId) =>
      userId != null && (ownerId ?? createdBy) == userId;

  static DateTime? _date(Object? v) =>
      v is String ? DateTime.tryParse(v) : null;

  factory Apartment.fromJson(Map<String, dynamic> json) {
    final rawCode = json['invite_code'] as String?;
    return Apartment(
      id: json['id'] as String,
      name: json['name'] as String,
      description: json['description'] as String?,
      inviteCode:
          rawCode != null && rawCode.trim().isNotEmpty ? rawCode.trim() : null,
      inviteCodeUpdatedAt: _date(json['invite_code_updated_at']),
      inviteCodeRevokedAt: _date(json['invite_code_revoked_at']),
      ownerId: json['owner_id'] as String?,
      membersCanShareInvite: json['members_can_share_invite'] == true,
      createdBy: (json['created_by'] as String?) ?? '',
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
    );
  }

  Apartment copyWith({
    String? id,
    String? name,
    String? description,
    String? inviteCode,
    bool clearInviteCode = false,
    DateTime? inviteCodeUpdatedAt,
    DateTime? inviteCodeRevokedAt,
    String? ownerId,
    bool? membersCanShareInvite,
    String? createdBy,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Apartment(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      inviteCode: clearInviteCode ? null : (inviteCode ?? this.inviteCode),
      inviteCodeUpdatedAt: inviteCodeUpdatedAt ?? this.inviteCodeUpdatedAt,
      inviteCodeRevokedAt: inviteCodeRevokedAt ?? this.inviteCodeRevokedAt,
      ownerId: ownerId ?? this.ownerId,
      membersCanShareInvite:
          membersCanShareInvite ?? this.membersCanShareInvite,
      createdBy: createdBy ?? this.createdBy,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'invite_code': inviteCode,
        'invite_code_updated_at': inviteCodeUpdatedAt?.toIso8601String(),
        'invite_code_revoked_at': inviteCodeRevokedAt?.toIso8601String(),
        'owner_id': ownerId,
        'members_can_share_invite': membersCanShareInvite,
        'created_by': createdBy,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };
}

class UserProfileSummary {
  const UserProfileSummary({
    required this.id,
    required this.name,
    this.avatarUrl,
    this.email,
  });

  final String id;
  final String name;
  final String? avatarUrl;
  final String? email;

  factory UserProfileSummary.fromJson(Map<String, dynamic> json) {
    return UserProfileSummary(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? '',
      avatarUrl: json['avatar_url'] as String?,
      email: json['email'] as String?,
    );
  }

  UserProfileSummary copyWith({
    String? id,
    String? name,
    String? avatarUrl,
    String? email,
  }) {
    return UserProfileSummary(
      id: id ?? this.id,
      name: name ?? this.name,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      email: email ?? this.email,
    );
  }
}

class ApartmentMember {
  const ApartmentMember({
    required this.id,
    required this.apartmentId,
    required this.userId,
    required this.role,
    required this.joinedAt,
    this.historyFrom,
    this.profile,
  });

  final String id;
  final String apartmentId;
  final String userId;
  final String role;
  final DateTime joinedAt;

  /// First moment of apartment history this member can see. Null means
  /// "everything" (members from before migration 009).
  final DateTime? historyFrom;

  bool get isAdmin => role == 'admin';

  /// Whether this member can see something created at [time].
  bool canSee(DateTime time) =>
      historyFrom == null || !time.isBefore(historyFrom!);
  final UserProfileSummary? profile;

  factory ApartmentMember.fromJson(Map<String, dynamic> json) {
    UserProfileSummary? profile;
    final profileData = json['profiles'];
    if (profileData != null && profileData is Map<String, dynamic>) {
      profile = UserProfileSummary.fromJson(profileData);
    }
    return ApartmentMember(
      id: json['id'] as String,
      apartmentId: json['apartment_id'] as String,
      userId: json['user_id'] as String,
      role: (json['role'] as String?) ?? 'member',
      joinedAt: DateTime.parse(json['joined_at'] as String),
      historyFrom: json['history_from'] is String
          ? DateTime.tryParse(json['history_from'] as String)
          : null,
      profile: profile,
    );
  }

  ApartmentMember copyWith({
    String? id,
    String? apartmentId,
    String? userId,
    String? role,
    DateTime? joinedAt,
    UserProfileSummary? profile,
  }) {
    return ApartmentMember(
      id: id ?? this.id,
      apartmentId: apartmentId ?? this.apartmentId,
      userId: userId ?? this.userId,
      role: role ?? this.role,
      joinedAt: joinedAt ?? this.joinedAt,
      historyFrom: historyFrom,
      profile: profile ?? this.profile,
    );
  }
}

/// The invitation code as the current user may see it (migration 009).
class InviteInfo {
  const InviteInfo({
    this.code,
    required this.active,
    this.updatedAt,
    this.revokedAt,
    required this.membersCanShare,
    required this.canManage,
    required this.canShare,
  });

  /// Null when the code is revoked or the user may not share it.
  final String? code;
  final bool active;
  final DateTime? updatedAt;
  final DateTime? revokedAt;
  final bool membersCanShare;
  final bool canManage;
  final bool canShare;

  factory InviteInfo.fromJson(Map<String, dynamic> json) {
    DateTime? d(Object? v) => v is String ? DateTime.tryParse(v) : null;
    final code = json['code'] as String?;
    return InviteInfo(
      code: code != null && code.trim().isNotEmpty ? code.trim() : null,
      active: json['active'] == true,
      updatedAt: d(json['updated_at']),
      revokedAt: d(json['revoked_at']),
      membersCanShare: json['members_can_share'] == true,
      canManage: json['can_manage'] == true,
      canShare: json['can_share'] == true,
    );
  }

  /// Built from an apartment row on databases without get_invite_info().
  factory InviteInfo.fromApartment(Apartment a, {required bool isAdmin}) =>
      InviteInfo(
        code: isAdmin ? a.inviteCode : null,
        active: a.hasActiveInviteCode,
        updatedAt: a.inviteCodeUpdatedAt,
        revokedAt: a.inviteCodeRevokedAt,
        membersCanShare: false,
        canManage: isAdmin,
        canShare: isAdmin && a.hasActiveInviteCode,
      );
}

/// What someone sees before confirming they want to join.
class InvitePreview {
  const InvitePreview({
    required this.apartmentName,
    required this.memberCount,
    required this.alreadyMember,
    required this.inOtherApartment,
  });

  final String apartmentName;
  final int memberCount;
  final bool alreadyMember;
  final bool inOtherApartment;

  factory InvitePreview.fromJson(Map<String, dynamic> json) => InvitePreview(
        apartmentName: (json['apartment_name'] as String?) ?? 'Apartment',
        memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
        alreadyMember: json['already_member'] == true,
        inOtherApartment: json['in_other_apartment'] == true,
      );
}

/// One line of apartment history (migration 009).
class ApartmentActivity {
  const ApartmentActivity({
    required this.id,
    required this.action,
    this.actorId,
    this.targetUserId,
    this.details,
    required this.createdAt,
  });

  final String id;
  final String action;
  final String? actorId;
  final String? targetUserId;
  final Map<String, dynamic>? details;
  final DateTime createdAt;

  factory ApartmentActivity.fromJson(Map<String, dynamic> json) =>
      ApartmentActivity(
        id: json['id'] as String,
        action: json['action'] as String,
        actorId: json['actor_id'] as String?,
        targetUserId: json['target_user_id'] as String?,
        details: json['details'] is Map
            ? Map<String, dynamic>.from(json['details'] as Map)
            : null,
        createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
      );

  /// A sentence such as "Ada made Bob an admin".
  String describe(String Function(String? userId) name) {
    final actor = name(actorId);
    final target = name(targetUserId);
    switch (action) {
      case 'member_joined':
        return '$target joined the apartment';
      case 'member_left':
        return '$target left the apartment';
      case 'member_removed':
        return '$actor removed $target';
      case 'admin_promoted':
        return '$actor made $target an admin';
      case 'admin_demoted':
        return '$actor made $target a regular member';
      case 'ownership_transferred':
        return actorId == null
            ? '$target became main admin'
            : '$actor made $target the main admin';
      case 'invite_regenerated':
        return '$actor created a new invitation code';
      case 'invite_revoked':
        return '$actor revoked the invitation code';
      case 'invite_sharing_changed':
        return details?['members_can_share'] == true
            ? '$actor let members share the invitation'
            : '$actor limited invitation sharing to admins';
      case 'member_permissions_changed':
        final changes = <String>[
          for (final p in MemberPermission.values)
            if (details?[p.column] is bool)
              '${details![p.column] == true ? 'allowed' : 'stopped'} members: ${p.label.toLowerCase()}',
        ];
        return changes.isEmpty
            ? '$actor changed member permissions'
            : '$actor ${changes.join('; ')}';
      case 'message_deleted_by_admin':
        return "$actor deleted a message from $target";
      case 'attachment_deleted_by_admin':
        return "$actor deleted an attachment from $target";
      default:
        return action.replaceAll('_', ' ');
    }
  }
}
