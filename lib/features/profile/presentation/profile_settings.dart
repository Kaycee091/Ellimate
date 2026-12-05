import 'package:flutter/material.dart';

/// One row of the settings on the Profile page. Either opens a route or,
/// for [SettingsAction.appPermissions], the phone's settings for the app.
class SettingsEntry {
  const SettingsEntry({
    required this.icon,
    required this.label,
    this.route,
    this.action,
    this.subtitle,
  }) : assert((route == null) != (action == null));

  final IconData icon;
  final String label;
  final String? subtitle;
  final String? route;
  final SettingsAction? action;
}

enum SettingsAction { appPermissions }

class SettingsSection {
  const SettingsSection(this.title, this.entries);
  final String title;
  final List<SettingsEntry> entries;
}

/// Every setting, once, grouped under headings. The Profile page is the
/// only place that lists them (there is no separate settings page).
/// [showAppPermissions] is false where the OS has no per-app settings
/// screen to open (web).
List<SettingsSection> profileSettingsSections({
  required bool showAppPermissions,
}) =>
    [
      const SettingsSection('Account', [
        SettingsEntry(
          icon: Icons.person_outline_rounded,
          label: 'Account details',
          subtitle: 'Name, photo, contact details, delete account',
          route: '/settings/account',
        ),
        SettingsEntry(
          icon: Icons.lock_outline_rounded,
          label: 'Privacy & security',
          subtitle: 'App lock, read receipts, privacy policy',
          route: '/settings/privacy',
        ),
      ]),
      SettingsSection('Notifications & permissions', [
        const SettingsEntry(
          icon: Icons.notifications_outlined,
          label: 'Notifications',
          subtitle: 'Push and in-app alerts by category',
          route: '/settings/notifications',
        ),
        if (showAppPermissions)
          const SettingsEntry(
            icon: Icons.tune_rounded,
            label: 'App permissions',
            subtitle: 'Open the phone settings for this app',
            action: SettingsAction.appPermissions,
          ),
      ]),
      const SettingsSection('Apartment', [
        SettingsEntry(
          icon: Icons.apartment_rounded,
          label: 'Apartment settings',
          subtitle: 'Invitation, members, activity',
          route: '/settings/apartment',
        ),
      ]),
      const SettingsSection('Support', [
        SettingsEntry(
          icon: Icons.help_outline_rounded,
          label: 'Help & Support',
          route: '/settings/help',
        ),
        SettingsEntry(
          icon: Icons.info_outline_rounded,
          label: 'About ElliMate',
          route: '/settings/about',
        ),
      ]),
    ];
