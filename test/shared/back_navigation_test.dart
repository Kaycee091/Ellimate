import 'package:ellimate/shared/widgets/back_navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

Widget _page(String name) => Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(
          title: Text(name),
          leading: IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => goBackOrHome(context),
          ),
        ),
      ),
    );

GoRouter _router(String initial) => GoRouter(
      initialLocation: initial,
      routes: [
        GoRoute(path: '/home', builder: (_, __) => _page('Home')),
        GoRoute(path: '/profile', builder: (_, __) => _page('Profile')),
        GoRoute(path: '/settings', builder: (_, __) => _page('Settings')),
      ],
    );

void main() {
  testWidgets('Back from Settings opened with go() (nothing to pop) goes Home',
      (tester) async {
    final router = _router('/settings');
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    expect(find.text('Settings'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
  });

  testWidgets('Back from a pushed Settings returns to the previous page',
      (tester) async {
    final router = _router('/profile');
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.push('/settings');
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Profile'), findsOneWidget);
  });
}
