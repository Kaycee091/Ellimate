/// What ordinary members may do in an apartment (migration 012). Admins can
/// always do all of it; the database enforces every rule, the app only
/// hides what would be refused.
enum MemberPermission {
  manageRoles(
    'manage_roles',
    'Manage roles',
    'Make other roommates admins or regular members. The main admin cannot be changed.',
  ),
  createPolls(
    'create_polls',
    'Create polls',
    'Create polls and manage the ones they created.',
  ),
  createExpenses(
    'create_expenses',
    'Create shared expenses',
    'Add bills and edit the ones they created. Admins still verify payments.',
  ),
  manageChores(
    'manage_chores',
    'Create and assign chores',
    'Add chores, assign them and edit the ones they created.',
  ),
  postUpdates(
    'post_updates',
    'Post apartment updates',
    'Post announcements and edit the ones they posted.',
  ),
  startCalls(
    'start_calls',
    'Start voice and video calls',
    'Start or schedule meetings. Everyone invited can always join.',
  );

  const MemberPermission(this.column, this.label, this.description);

  /// Column in apartment_member_permissions.
  final String column;
  final String label;
  final String description;

  /// Value when the apartment has no saved settings (today's behaviour).
  bool get defaultValue => this == MemberPermission.startCalls;
}

class MemberPermissions {
  const MemberPermissions(this._values);

  /// Used when the settings cannot be loaded (e.g. migration 012 not
  /// applied yet): admin-only creation, meetings open to everyone.
  static final defaults = MemberPermissions(
      {for (final p in MemberPermission.values) p: p.defaultValue});

  final Map<MemberPermission, bool> _values;

  bool allows(MemberPermission p) => _values[p] ?? p.defaultValue;

  /// Admins may always; members when the permission is on.
  bool may(MemberPermission p, {required bool isAdmin}) => isAdmin || allows(p);

  /// Changing an existing item: admins always; members only their own,
  /// and only while the permission is on.
  bool mayChange(MemberPermission p,
          {required bool isAdmin, required String? me, required String? createdBy}) =>
      isAdmin || (me != null && createdBy == me && allows(p));

  MemberPermissions copyWith(MemberPermission p, bool value) =>
      MemberPermissions({..._values, p: value});

  factory MemberPermissions.fromJson(Map<String, dynamic> j) => MemberPermissions({
        for (final p in MemberPermission.values)
          p: j[p.column] is bool ? j[p.column] as bool : p.defaultValue,
      });

  @override
  bool operator ==(Object other) =>
      other is MemberPermissions &&
      MemberPermission.values.every((p) => allows(p) == other.allows(p));

  @override
  int get hashCode =>
      Object.hashAll(MemberPermission.values.map((p) => allows(p)));
}
