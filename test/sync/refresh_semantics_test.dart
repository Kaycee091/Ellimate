import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('invalidate keeps the stale value as AsyncData while reloading', () async {
    String? apartment; // null = not in an apartment yet
    final p = FutureProvider<String?>((ref) async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return apartment;
    });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(p, (_, __) {});
    await c.read(p.future);
    apartment = 'apt-1'; // the join succeeded on the server
    c.invalidate(p);
    final s = c.read(p);
    // This is what MainShell saw: AsyncData(null) -> bounced to setup.
    expect(s is AsyncData, isTrue);
    expect(s.value, isNull);
    expect(s.isLoading, isTrue);
    expect(await c.read(p.future), 'apt-1');
  });
}
