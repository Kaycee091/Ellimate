import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/features/settings/data/support_repository.dart';
import 'package:ellimate/features/settings/presentation/support_request_screen.dart';
import 'package:ellimate/core/errors/app_exception.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _FakeSupport implements SupportRepository {
  final sent = <Map<String, Object?>>[];
  final stored = <SupportRequestSummary>[];
  Object? failWith;

  @override
  Future<void> submit({
    required SupportCategory category,
    required String subject,
    required String message,
    String? appVersion,
  }) async {
    if (failWith != null) throw failWith!;
    sent.add({'category': category, 'subject': subject, 'message': message, 'version': appVersion});
    stored.insert(
      0,
      SupportRequestSummary(
        id: 'r${stored.length}',
        createdAt: DateTime(2026, 12, 6, 10, 30),
        category: category,
        subject: subject.trim(),
        message: message.trim(),
        status: 'open',
      ),
    );
  }

  @override
  Future<List<SupportRequestSummary>> myRequests({int limit = 20}) async =>
      List.of(stored);
}

Future<void> _tall(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 3000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

Widget _wrap(_FakeSupport fake) => ProviderScope(
      overrides: [supportRepositoryProvider.overrideWithValue(fake)],
      child: const MaterialApp(home: SupportRequestScreen()),
    );

void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'ElliMate',
      packageName: 'com.ellimate.app',
      version: '1.0.0',
      buildNumber: '6',
      buildSignature: '',
    );
  });

  test('server errors become plain sentences', () {
    expect(supportErrorMessage(Exception('P0001: too_many_requests')),
        contains('several requests'));
    expect(supportErrorMessage(Exception('invalid_message')), contains('describe'));
    expect(supportErrorMessage(Exception('account_suspended')), accountSuspendedMessage);
    expect(SupportCategory.fromValue('weird'), SupportCategory.other);
    expect(supportStatusLabel('in_progress'), 'In progress');
    expect(supportStatusLabel('open'), 'Received');
  });

  test('summary parses the server shape', () {
    final r = SupportRequestSummary.fromJson({
      'id': 'x',
      'created_at': '2026-12-06T09:00:00Z',
      'category': 'apartment',
      'subject': 'Hi',
      'message': 'Long enough message',
      'status': 'closed',
      'closed_at': '2026-12-06T10:00:00Z',
    });
    expect(r.category, SupportCategory.apartment);
    expect(r.statusLabel, 'Closed');
    expect(r.closedAt, isNotNull);
  });

  testWidgets('validates, sends with category and version, lists the request',
      (tester) async {
    final fake = _FakeSupport();
    await _tall(tester);
    await tester.pumpWidget(_wrap(fake));
    await tester.pumpAndSettle();
    expect(find.textContaining('No requests yet'), findsOneWidget);

    // Empty form is refused on the device.
    await tester.ensureVisible(find.byKey(const ValueKey('support-send')));
    await tester.tap(find.byKey(const ValueKey('support-send')));
    await tester.pumpAndSettle();
    expect(find.text('Please write a short subject.'), findsOneWidget);
    expect(fake.sent, isEmpty);

    await tester.tap(find.byKey(const ValueKey('support-category-account')));
    await tester.enterText(find.byKey(const ValueKey('support-subject')), 'Cannot sign in');
    await tester.enterText(find.byKey(const ValueKey('support-message')),
        'The code email never arrives on my phone.');
    await tester.ensureVisible(find.byKey(const ValueKey('support-send')));
    await tester.tap(find.byKey(const ValueKey('support-send')));
    await tester.pumpAndSettle();

    expect(fake.sent, hasLength(1));
    expect(fake.sent.single['category'], SupportCategory.account);
    expect(fake.sent.single['version'], '1.0.0+6');
    expect(find.textContaining('Request sent'), findsOneWidget);
    expect(find.text('Cannot sign in'), findsOneWidget); // in "Your requests"
    expect(find.text('Received'), findsOneWidget);
    // Form cleared for the next request.
    final subject = tester.widget<TextFormField>(find.byKey(const ValueKey('support-subject')));
    expect(subject.controller!.text, isEmpty);
  });

  testWidgets('a server refusal is shown and nothing is cleared', (tester) async {
    final fake = _FakeSupport()
      ..failWith = AppException(message: supportErrorMessage('too_many_requests'));
    await _tall(tester);
    await tester.pumpWidget(_wrap(fake));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('support-subject')), 'Again');
    await tester.enterText(find.byKey(const ValueKey('support-message')), 'Another long message here.');
    await tester.ensureVisible(find.byKey(const ValueKey('support-send')));
    await tester.tap(find.byKey(const ValueKey('support-send')));
    await tester.pumpAndSettle();
    expect(find.textContaining('several requests'), findsOneWidget);
    final subject = tester.widget<TextFormField>(find.byKey(const ValueKey('support-subject')));
    expect(subject.controller!.text, 'Again');
  });
}
