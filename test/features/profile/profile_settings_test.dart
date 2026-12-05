import 'dart:io';

import 'package:ellimate/features/profile/presentation/profile_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final sections = profileSettingsSections(showAppPermissions: true);
  final entries = [for (final s in sections) ...s.entries];

  test('every setting appears once, under a heading', () {
    final labels = entries.map((e) => e.label).toList();
    expect(labels.toSet().length, labels.length, reason: 'duplicate label');
    final routes = entries.map((e) => e.route).whereType<String>().toList();
    expect(routes.toSet().length, routes.length, reason: 'duplicate route');
    final titles = sections.map((s) => s.title).toList();
    expect(titles.toSet().length, titles.length);
    for (final s in sections) {
      expect(s.entries, isNotEmpty, reason: '${s.title} is empty');
    }
  });

  test('nothing from the old settings page was lost', () {
    final routes = entries.map((e) => e.route).toSet();
    expect(
      routes,
      containsAll([
        '/settings/account',
        '/settings/notifications',
        '/settings/privacy',
        '/settings/apartment',
        '/settings/help',
        '/settings/about',
      ]),
    );
    expect(entries.where((e) => e.action == SettingsAction.appPermissions),
        hasLength(1));
  });

  test('no separate "Main settings" page or shortcut remains', () {
    expect(entries.map((e) => e.label), isNot(contains('Main settings')));
    expect(entries.map((e) => e.route), isNot(contains('/settings')));
    expect(
        File('lib/features/settings/presentation/settings_screen.dart')
            .existsSync(),
        isFalse);
    final profile =
        File('lib/features/profile/presentation/profile_screen.dart')
            .readAsStringSync();
    expect(profile, isNot(contains('Main settings')));
    // Help texts point at Profile directly
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is File && f.path.endsWith('.dart')) {
        expect(f.readAsStringSync(), isNot(contains('Main settings')),
            reason: f.path);
      }
    }
  });

  test('every settings route is registered in the router', () {
    final router = File('lib/app/router.dart').readAsStringSync();
    for (final r in entries.map((e) => e.route).whereType<String>()) {
      final child = r.split('/').last;
      expect(router, contains("path: '$child'"), reason: r);
    }
    // /settings itself sends people to Profile
    expect(router, contains("'/settings' ? '/profile'"));
  });

  test('App permissions is hidden where there is no settings screen (web)',
      () {
    final web = profileSettingsSections(showAppPermissions: false);
    expect(
        [for (final s in web) ...s.entries]
            .where((e) => e.action == SettingsAction.appPermissions),
        isEmpty);
  });
}
