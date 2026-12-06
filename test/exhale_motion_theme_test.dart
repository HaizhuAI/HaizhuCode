import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haizhucode/l10n/app_localizations.dart';
import 'package:haizhucode/ui/app_theme.dart';
import 'package:haizhucode/ui/kit/kit.dart';
import 'package:haizhucode/ui/theme_packs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => KitMotion.loops = false);

  test('Obsidian Halo theme pack builds readable dark and light schemes', () {
    final pack = themePack(ThemePackId.obsidianHalo);
    expect(pack.label, 'Obsidian Halo');
    expect(pack.dark.background, const Color(0xFF07070A));
    expect(pack.light.background, const Color(0xFFE7F0EE));
    expect(AppTheme.dark(pack).colorScheme.brightness, Brightness.dark);
    expect(AppTheme.light(pack).colorScheme.brightness, Brightness.light);
  });

  test('Exhale motion tokens respect edge-light speed cap', () {
    expect(KitMotion.pressQuick, const Duration(milliseconds: 45));
    expect(
      KitMotion.prismBeamLapsPerSecond,
      lessThanOrEqualTo(KitMotion.edgeLightMaxLapsPerSecond),
    );
    expect(KitMotion.beamLap, const Duration(milliseconds: 9500));
    expect(KitMotion.glintSweep, const Duration(milliseconds: 11000));
  });

  test(
    'Obsidian Halo and Rainy Dusk live styles register and paint cleanly',
    () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));

      final halo = kitLiveStyleById('obsidian_halo');
      expect(halo.id, 'obsidian_halo');
      expect(halo.label(en), 'Obsidian halo');
      expect(halo.label(zh), '曜石光晕');

      final rain = kitLiveStyleById('rain_glass');
      expect(rain.id, 'rain_glass');
      expect(rain.label(en), 'Rainy dusk');
      expect(rain.label(zh), '雨夜玻璃');

      for (final brightness in Brightness.values) {
        final theme = brightness == Brightness.dark
            ? AppTheme.dark(themePack(ThemePackId.obsidianHalo))
            : AppTheme.light(themePack(ThemePackId.obsidianHalo));
        final palette = KitLiveBackground.paletteOf(KitTokens.fallback(theme));
        for (final style in [halo, rain]) {
          final memory = KitLiveMemory();
          final recorder = PictureRecorder();
          final canvas = Canvas(recorder);
          style.paint(
            canvas,
            const Size(320, 640),
            KitLiveFrame(
              t: 3.5,
              running: 0.75,
              strength: 1.0,
              palette: palette,
              memory: memory,
            ),
          );
          recorder.endRecording().dispose();
        }
      }
    },
  );

  testWidgets(
    'KitDivider.glint stays static when loops are off and animates when on',
    (tester) async {
      KitMotion.loops = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(themePack(ThemePackId.obsidianHalo)),
          home: const KitEffectsScope(
            effects: KitEffects(motion: KitMotionLevel.full),
            child: Center(child: KitDivider.glint()),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('kit-divider-line')), findsOneWidget);
      expect(find.byKey(const ValueKey('kit-divider-glint')), findsNothing);

      KitMotion.loops = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(themePack(ThemePackId.obsidianHalo)),
          home: const KitEffectsScope(
            effects: KitEffects(motion: KitMotionLevel.full),
            child: Center(child: KitDivider.glint()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('kit-divider-glint')), findsOneWidget);

      // Reduced motion turns the animated glint off immediately.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(themePack(ThemePackId.obsidianHalo)),
          home: const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: KitEffectsScope(
              effects: KitEffects(motion: KitMotionLevel.full),
              child: Center(child: KitDivider.glint()),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('kit-divider-glint')), findsNothing);
    },
  );

  testWidgets(
    'Obsidian Halo and Rainy Dusk keep text readable across 4x4 pixel blocks',
    (tester) async {
      final fails = <String>[];
      for (final packId in [ThemePackId.opencode, ThemePackId.obsidianHalo]) {
        for (final brightness in Brightness.values) {
          final pack = themePack(packId);
          final theme = brightness == Brightness.dark
              ? AppTheme.dark(pack)
              : AppTheme.light(pack);
          final tokens = KitTokens.fallback(theme);
          final roles = tokens.roles;
          final palette = KitLiveBackground.paletteOf(tokens);
          for (final id in ['obsidian_halo', 'rain_glass']) {
            final style = kitLiveStyleById(id);
            final halo = style.wantsTextHalo(palette);
            final memory = KitLiveMemory();
            for (final running in [0.0, 1.0]) {
              for (final t in [1.0, 9.0, 21.0]) {
                final recorder = PictureRecorder();
                final canvas = Canvas(recorder);
                const size = Size(120, 240);
                canvas.drawRect(
                  Offset.zero & size,
                  Paint()..color = roles.ground,
                );
                style.paint(
                  canvas,
                  size,
                  KitLiveFrame(
                    t: t,
                    running: running,
                    strength: style.ceilingFactor,
                    palette: palette,
                    memory: memory,
                  ),
                );
                final pic = recorder.endRecording();
                final bytes = await tester.runAsync(() async {
                  final img = await pic.toImage(120, 240);
                  final data = await img.toByteData();
                  img.dispose();
                  return data!;
                });
                for (final text in [
                  roles.text1,
                  if (!halo) roles.text2,
                  if (!halo) roles.text3,
                ]) {
                  final before = contrastRatio(text, roles.ground);
                  var worst = 100.0;
                  for (var by = 0; by < 240; by += 4) {
                    for (var bx = 0; bx < 120; bx += 4) {
                      var r = 0, g = 0, bl = 0;
                      for (var y = by; y < by + 4; y++) {
                        for (var x = bx; x < bx + 4; x++) {
                          final i = (y * 120 + x) * 4;
                          r += bytes!.getUint8(i);
                          g += bytes.getUint8(i + 1);
                          bl += bytes.getUint8(i + 2);
                        }
                      }
                      final px = Color.fromARGB(
                        255,
                        r ~/ 16,
                        g ~/ 16,
                        bl ~/ 16,
                      );
                      final c = contrastRatio(text, px);
                      if (c < worst) worst = c;
                    }
                  }
                  if (worst < (before >= 4.5 ? 4.5 : before - 0.2)) {
                    fails.add(
                      '$id ${packId.name}/${brightness.name} t=$t run=$running '
                      '${before.toStringAsFixed(2)} -> ${worst.toStringAsFixed(2)}',
                    );
                  }
                }
              }
            }
          }
        }
      }
      expect(fails, isEmpty, reason: fails.join('\n'));
    },
  );

  testWidgets('KitOptionCard.glow renders Prism beam option', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(themePack(ThemePackId.obsidianHalo)),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 240,
            child: KitOptionCard.glow(
              style: KitGlowStyle.prismBeam,
              label: 'Prism beam',
              caption: 'Iridescent border',
              selected: true,
              onPressed: () => tapped = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Prism beam'), findsOneWidget);
    await tester.tap(find.text('Prism beam'));
    expect(tapped, isTrue);
  });
}
