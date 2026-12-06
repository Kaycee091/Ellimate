import 'package:ellimate/core/services/volume_boost.dart';
import 'package:ellimate/shared/widgets/volume_boost_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('levels', () {
    test('default is High: louder than normal out of the box', () {
      expect(VolumeBoost.defaultBoost, VolumeBoost.high);
      expect(VolumeBoost.high.playbackGainDb, greaterThan(0));
    });

    test('gains rise with the level and stay in safe ranges', () {
      final v = VolumeBoost.values;
      for (var i = 1; i < v.length; i++) {
        expect(v[i].playbackGainDb, greaterThan(v[i - 1].playbackGainDb));
      }
      expect(VolumeBoost.normal.playbackGainDb, 0);
      expect(VolumeBoost.max.playbackGainDb, lessThanOrEqualTo(12));
    });

    test('next cycles Normal → High → Max → Normal', () {
      expect(VolumeBoost.normal.next, VolumeBoost.high);
      expect(VolumeBoost.high.next, VolumeBoost.max);
      expect(VolumeBoost.max.next, VolumeBoost.normal);
    });

    test('unknown saved value falls back to the default', () {
      expect(VolumeBoost.fromName('max'), VolumeBoost.max);
      expect(VolumeBoost.fromName('nonsense'), VolumeBoost.defaultBoost);
      expect(VolumeBoost.fromName(null), VolumeBoost.defaultBoost);
    });
  });

  group('setting', () {
    test('is saved on the phone and read back next time', () async {
      SharedPreferences.setMockInitialValues({});
      final c1 = ProviderContainer();
      expect(c1.read(volumeBoostProvider), VolumeBoost.high);
      await c1.read(volumeBoostProvider.notifier).set(VolumeBoost.max);
      c1.dispose();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(volumeBoostPrefKey), 'max');

      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      c2.read(volumeBoostProvider);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(c2.read(volumeBoostProvider), VolumeBoost.max);
    });
  });

  group('controls', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('voice-note chip cycles the level', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: Center(child: VolumeBoostChip(color: Colors.black))),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('High'), findsOneWidget);
      await tester.tap(find.byType(VolumeBoostChip));
      await tester.pumpAndSettle();
      expect(find.text('Max'), findsOneWidget);
      expect(container.read(volumeBoostProvider), VolumeBoost.max);
      await tester.tap(find.byType(VolumeBoostChip));
      await tester.pumpAndSettle();
      expect(find.text('Normal'), findsOneWidget);
    });
  });
}
