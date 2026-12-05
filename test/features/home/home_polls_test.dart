import 'package:ellimate/features/home/presentation/home_polls_section.dart';
import 'package:ellimate/shared/models/poll.dart';
import 'package:flutter_test/flutter_test.dart';

Poll _poll(String id, String status,
        {String? expires, String created = '2026-12-01T10:00:00Z'}) =>
    Poll.fromJson({
      'id': id,
      'apartment_id': 'a1',
      'title': 'Poll $id',
      'category': 'other',
      'status': status,
      'expires_at': expires,
      'created_at': created,
      'poll_options': const [],
    });

void main() {
  final now = DateTime.utc(2026, 12, 5, 12);

  test('Home shows only open polls that have not expired', () {
    final polls = [
      _poll('draft', 'draft'),
      _poll('closed', 'closed'),
      _poll('expired', 'active', expires: '2026-12-05T11:59:00Z'),
      _poll('ends-now', 'active', expires: '2026-12-05T12:00:00Z'),
      _poll('open', 'active', expires: '2026-12-06T09:00:00Z'),
      _poll('no-end', 'active'),
    ];
    expect(openPollsForHome(polls, now).map((p) => p.id), ['open', 'no-end']);
  });

  test('soonest deadline first, polls without a deadline last (newest first)',
      () {
    final polls = [
      _poll('later', 'active', expires: '2026-12-09T09:00:00Z'),
      _poll('old-open', 'active', created: '2026-11-01T10:00:00Z'),
      _poll('soon', 'active', expires: '2026-12-05T13:00:00Z'),
      _poll('new-open', 'active', created: '2026-12-04T10:00:00Z'),
    ];
    expect(openPollsForHome(polls, now).map((p) => p.id),
        ['soon', 'later', 'new-open', 'old-open']);
  });

  test('a poll disappears from Home once its time is up', () {
    final p = _poll('p', 'active', expires: '2026-12-05T12:30:00Z');
    expect(openPollsForHome([p], now), hasLength(1));
    expect(openPollsForHome([p], DateTime.utc(2026, 12, 5, 12, 30)), isEmpty);
  });
}
