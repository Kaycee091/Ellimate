class AppConstants {
  AppConstants._();

  static const String appName = 'ElliMate';
  static const String appTagline = 'Live together. Communicate better.';

  /// Fallback only; the About page reads the installed version.
  static const String appVersion = '1.0.0';

  /// Name under the launcher icon (Android label / iOS display name).
  static const String launcherName = 'Ellimate';

  static const String supportEmail = 'support.ellimate@gmail.com';
  static const String androidPackage = 'com.ellimate.ellimate';

  /// Custom scheme the app still accepts (ellimate://join?code=…), e.g.
  /// from older invitations. Never shared: most apps do not make it clickable.
  static const String inviteLinkScheme = 'ellimate';

  /// Domain for clickable invitation links (https://HOST/join?code=…).
  /// Empty until a domain serves the App Links / Universal Links files;
  /// invitations then carry only the code. See web_link/README.md.
  static const String inviteLinkHost =
      String.fromEnvironment('INVITE_LINK_HOST');

  // Supabase
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://zkrhigrtyyxfqkpqblfh.supabase.co',
  );
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_aWX85k0EGe0AsbhkaqymIw_BjvhkHMA',
  );

  // Storage buckets
  static const String profileImagesBucket = 'profile-images';
  static const String chatAttachmentsBucket = 'chat-attachments';
  static const String expenseReceiptsBucket = 'expense-receipts';

  // Invitation codes: 8 characters since migration 009 (older ones have 6)
  static const int inviteCodeLength = 8;

  // Chat pagination
  static const int chatPageSize = 50;
  static const int updatesPageSize = 20;

  // Laundry slot duration (hours)
  static const int laundrySlotDurationHours = 1;

  // Time slots (24-hour format start hours)
  static const List<int> laundryTimeSlots = [
    6,
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    14,
    15,
    16,
    17,
    18,
    19,
    20,
    21,
    22,
  ];

  // Notification channels
  static const String chatNotificationChannelId = 'chat_channel';
  static const String laundryNotificationChannelId = 'laundry_channel';
  static const String updateNotificationChannelId = 'update_channel';
  static const String choresNotificationChannelId = 'chores_channel';
  static const String expensesNotificationChannelId = 'expenses_channel';
  static const String pollsNotificationChannelId = 'polls_channel';
  static const String membershipNotificationChannelId = 'membership_channel';
  static const String meetingsNotificationChannelId = 'meetings_channel';
  /// Rings (res/raw/meeting_ring) when a meeting you can join starts.
  static const String meetingStartNotificationChannelId = 'meeting_start_channel';

  // Error messages
  static const String genericError = 'Something went wrong. Please try again.';
  static const String networkError =
      'Unable to connect. Please check your internet connection.';
  static const String sessionExpiredError =
      'Your session has expired. Please log in again.';
}
