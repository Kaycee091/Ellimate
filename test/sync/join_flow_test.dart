import 'package:ellimate/core/services/providers.dart';
import 'package:ellimate/features/apartment/data/apartment_repository.dart';
import 'package:ellimate/features/apartment/domain/apartment_entry.dart';
import 'package:ellimate/features/auth/domain/auth_providers.dart';
import 'package:ellimate/features/home/presentation/main_shell.dart';
import 'package:ellimate/features/laundry/presentation/laundry_screen.dart';
import 'package:ellimate/shared/models/apartment.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The server side of joining, as the app sees it: the membership exists
/// once [join] ran. Reads take a moment, like the network.
class _FakeApartmentRepository implements ApartmentRepository {
  Apartment? apartment;
  ApartmentMember? member;
  int apartmentReads = 0;
  bool failReads = false;

  void join(Apartment a, String userId) {
    apartment = a;
    member = ApartmentMember(
      id: 'member-1',
      apartmentId: a.id,
      userId: userId,
      role: 'member',
      joinedAt: DateTime.utc(2026, 12, 5),
    );
  }

  @override
  Future<Apartment?> fetchCurrentApartment(String userId) async {
    apartmentReads++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (failReads) throw Exception('offline');
    return apartment;
  }

  @override
  Future<ApartmentMember?> fetchCurrentMembership(String userId) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (failReads) throw Exception('offline');
    return member;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Apartment _apartment(String id) => Apartment(
      id: id,
      name: 'Sunrise Flat',
      createdBy: 'owner',
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  const userId = 'new-user';
  late _FakeApartmentRepository repo;
  late ProviderContainer c;

  setUp(() {
    repo = _FakeApartmentRepository();
    c = ProviderContainer(overrides: [
      currentUserIdProvider.overrideWithValue(userId),
      apartmentRepositoryProvider.overrideWithValue(repo),
      // Home also shows laundry; keep it off the network here.
      laundryBookingsProvider.overrideWith((ref) async => const []),
    ]);
    addTearDown(c.dispose);
    // MainShell watches the apartment all the time.
    c.listen(currentApartmentProvider, (_, __) {}, fireImmediately: true);
    c.listen(currentMembershipProvider, (_, __) {}, fireImmediately: true);
  });

  group('shouldLeaveForSetup (MainShell)', () {
    test('confirmed "no apartment" leaves for setup', () {
      expect(
        shouldLeaveForSetup(
            userId: userId, apartment: const AsyncData<Apartment?>(null)),
        isTrue,
      );
    });

    test('never while loading, refreshing, failing, or signed out', () {
      expect(
          shouldLeaveForSetup(
              userId: userId, apartment: const AsyncLoading<Apartment?>()),
          isFalse);
      // What Riverpod holds right after the join invalidated the apartment:
      // the stale "no apartment", still loading.
      final refreshing = const AsyncLoading<Apartment?>()
          .copyWithPrevious(const AsyncData<Apartment?>(null));
      expect(refreshing, isA<AsyncData<Apartment?>>());
      expect(refreshing.isLoading, isTrue);
      expect(shouldLeaveForSetup(userId: userId, apartment: refreshing),
          isFalse);
      expect(
          shouldLeaveForSetup(
              userId: userId,
              apartment: AsyncError<Apartment?>('offline', StackTrace.empty)),
          isFalse);
      expect(
          shouldLeaveForSetup(
              userId: null, apartment: const AsyncData<Apartment?>(null)),
          isFalse);
      expect(
          shouldLeaveForSetup(
              userId: userId,
              apartment: AsyncData<Apartment?>(_apartment('a'))),
          isFalse);
    });
  });

  group('joining opens the new apartment immediately', () {
    test('new account: no apartment -> joined apartment, no bounce', () async {
      expect(await c.read(currentApartmentProvider.future), isNull);

      // The join RPC succeeded on the server.
      repo.join(_apartment('apt-1'), userId);
      final seen = <AsyncValue<Apartment?>>[];
      c.listen(currentApartmentProvider, (_, next) => seen.add(next));

      final entered = await enterNewApartmentWithContainer(c);

      expect(entered?.id, 'apt-1');
      expect(c.read(currentApartmentProvider).value?.id, 'apt-1');
      expect(c.read(currentMembershipProvider).value?.apartmentId, 'apt-1');
      // At no point did the shell see a confirmed "no apartment".
      for (final s in seen) {
        expect(shouldLeaveForSetup(userId: userId, apartment: s), isFalse,
            reason: '$s');
      }
    });

    test('existing apartment data is replaced, not mixed', () async {
      repo.join(_apartment('old'), userId);
      expect((await c.read(currentApartmentProvider.future))?.id, 'old');

      // Left the old apartment, joined another one.
      repo.join(_apartment('new'), userId);
      final entered = await enterNewApartmentWithContainer(c);
      expect(entered?.id, 'new');
      expect(c.read(currentApartmentProvider).value?.id, 'new');
    });

    test('network lost right after joining: Home shows retry, no crash',
        () async {
      repo.join(_apartment('apt-1'), userId);
      repo.failReads = true;
      final entered = await enterNewApartmentWithContainer(c);
      expect(entered, isNull);
      expect(
          shouldLeaveForSetup(
              userId: userId, apartment: c.read(currentApartmentProvider)),
          isFalse);
    });

    test('every apartment-scoped cache is reloaded', () async {
      final invalidated = <ProviderOrFamily>[];
      await enterNewApartment(invalidated.add, () async => _apartment('x'));
      expect(invalidated, containsAll(<ProviderOrFamily>[
        currentApartmentProvider,
        currentMembershipProvider,
        currentProfileProvider,
        memberPermissionsProvider,
        laundryBookingsProvider,
      ]));
      expect(invalidated.length, greaterThanOrEqualTo(14));
    });
  });
}

/// [enterNewApartmentWith] for a [ProviderContainer] (same steps).
Future<Apartment?> enterNewApartmentWithContainer(ProviderContainer c) =>
    enterNewApartment(c.invalidate, () async {
      final results = await Future.wait([
        c.read(currentApartmentProvider.future),
        c.read(currentMembershipProvider.future),
      ]);
      return results.first as Apartment?;
    });
