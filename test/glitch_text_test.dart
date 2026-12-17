import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitchy/glitchy.dart';
import 'package:glitchy/src/atlas.dart';
import 'package:glitchy/src/texture.dart';

/// How many frames were actually drawn (persistent callback: every frame).
int _frames = 0;

const _style = TextStyle(
  fontSize: 56,
  fontWeight: FontWeight.w900,
  letterSpacing: 4,
);

Widget _host(
  GlitchController c, {
  String text = 'LOADING',
  double width = 600,
  TextStyle style = _style,
  Widget Function(Widget child)? wrap,
}) {
  Widget child = GlitchText(text, controller: c, style: style);
  if (wrap != null) child = wrap(child);
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          child: Center(child: child),
        ),
      ),
    ),
  );
}

/// Frames during [total] on a [hz] Hz screen. In tests a frame is drawn only
/// when requested, so this is exactly the number of frames the widget asked
/// for. The old code asked for a frame on every vsync: 120 per second.
Future<int> _framesDuring(
  WidgetTester tester,
  Duration total, {
  double hz = 120,
}) async {
  _frames = 0;
  final step = Duration(microseconds: (1e6 / hz).round());
  for (Duration t = Duration.zero; t < total; t += step) {
    await tester.pump(step);
  }
  return _frames;
}

Size _paintSize(WidgetTester tester) => tester.getSize(
  find.descendant(
    of: find.byType(GlitchText),
    matching: find.byType(CustomPaint),
  ),
);

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized().addPersistentFrameCallback(
      (_) => _frames++,
    );
  });

  group('расписание кадров', () {
    testWidgets('в покое кадров нет', (tester) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      await tester.pump(const Duration(milliseconds: 100));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('шум: ~12 кадров в секунду, а не каждый vsync', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      await _framesDuring(tester, const Duration(milliseconds: 500));
      final frames = await _framesDuring(tester, const Duration(seconds: 2));
      // 12 jerks per second; the old code made 240 frames in 2 s.
      expect(frames, inInclusiveRange(22, 26));
    });

    testWidgets('волна и полоса: не чаще maxFps', (tester) async {
      for (final mode in [GlitchMode.wave, GlitchMode.roll]) {
        final c = GlitchController(active: true, mode: mode);
        await tester.pumpWidget(_host(c));
        await _framesDuring(tester, const Duration(milliseconds: 500));
        final frames = await _framesDuring(tester, const Duration(seconds: 2));
        expect(frames, lessThanOrEqualTo(2 * 24 + 1), reason: mode.name);
        expect(frames, greaterThan(20), reason: mode.name);
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      }
    });

    testWidgets('новые режимы: рывки 12/с, VHS — не чаще maxFps', (
      tester,
    ) async {
      const Map<GlitchMode, (int, int)> expected = {
        GlitchMode.vhs: (30, 49),
        GlitchMode.interlace: (22, 26),
        GlitchMode.jitter: (22, 26),
        GlitchMode.echo: (22, 26),
        GlitchMode.dropout: (22, 26),
        GlitchMode.scramble: (22, 26),
        GlitchMode.pixelate: (22, 26),
      };
      for (final MapEntry<GlitchMode, (int, int)> e in expected.entries) {
        final GlitchController c = GlitchController(active: true, mode: e.key);
        await tester.pumpWidget(_host(c));
        await _framesDuring(tester, const Duration(milliseconds: 600));
        final int frames = await _framesDuring(
          tester,
          const Duration(seconds: 2),
        );
        expect(
          frames,
          inInclusiveRange(e.value.$1, e.value.$2),
          reason: e.key.name,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      }
    });

    testWidgets('вспышки: в паузе кадров нет', (tester) async {
      final c = GlitchController(active: true, mode: GlitchMode.bursts);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      await _framesDuring(tester, const Duration(milliseconds: 500));
      // 2 periods of 1.4 s: a 0.3 s burst × 12 jerks + the end of the burst.
      final frames = await _framesDuring(
        tester,
        const Duration(milliseconds: 2800),
      );
      expect(frames, inInclusiveRange(6, 12));
    });

    testWidgets('после active=false гаснет и засыпает', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      await _framesDuring(tester, const Duration(seconds: 1));
      c.active.value = false;
      final fade = await _framesDuring(tester, const Duration(seconds: 2));
      expect(fade, inInclusiveRange(10, 40)); // ~1.15 s fade-out at 24 fps
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('Offstage: невидимый виджет кадров не просит', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _host(c, wrap: (child) => Offstage(child: child)),
      );
      await _framesDuring(tester, const Duration(milliseconds: 300));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
    });

    testWidgets('Offstage → снова видно: продолжает глитчить', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      final offstage = ValueNotifier(true);
      addTearDown(offstage.dispose);
      await tester.pumpWidget(
        _host(
          c,
          wrap: (child) => ValueListenableBuilder<bool>(
            valueListenable: offstage,
            builder: (_, value, _) => Offstage(offstage: value, child: child),
          ),
        ),
      );
      await _framesDuring(tester, const Duration(milliseconds: 300));
      offstage.value = false;
      final frames = await _framesDuring(tester, const Duration(seconds: 1));
      expect(frames, inInclusiveRange(10, 15));
    });

    testWidgets('«Уменьшить движение»: глитча и кадров нет', (tester) async {
      final GlitchController c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _host(
          c,
          wrap: (Widget child) => Builder(
            builder: (BuildContext context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child,
            ),
          ),
        ),
      );
      await _framesDuring(tester, const Duration(milliseconds: 300));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('«Уменьшить движение» на лету: стоп сразу, потом снова глитч', (
      tester,
    ) async {
      final GlitchController c = GlitchController(active: true);
      addTearDown(c.dispose);
      final ValueNotifier<bool> reduce = ValueNotifier<bool>(false);
      addTearDown(reduce.dispose);
      await tester.pumpWidget(
        _host(
          c,
          wrap: (Widget child) => ValueListenableBuilder<bool>(
            valueListenable: reduce,
            builder: (BuildContext context, bool value, _) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: value),
              child: child,
            ),
          ),
        ),
      );
      await _framesDuring(tester, const Duration(seconds: 1));
      reduce.value = true;
      // One frame with calm text — no fade-out.
      final int stop = await _framesDuring(
        tester,
        const Duration(milliseconds: 300),
      );
      expect(stop, inInclusiveRange(1, 3));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      reduce.value = false;
      final int again = await _framesDuring(tester, const Duration(seconds: 1));
      expect(again, greaterThan(10));
    });

    testWidgets('TickerMode(enabled: false): кадров нет', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _host(c, wrap: (child) => TickerMode(enabled: false, child: child)),
      );
      await _framesDuring(tester, const Duration(milliseconds: 100));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
    });
  });

  group('устойчивость', () {
    testWidgets('bandPx 0, отрицательный и NaN не роняют виджет', (
      tester,
    ) async {
      final c = GlitchController(active: true, bandPx: 0);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      await tester.pump(const Duration(milliseconds: 100));
      for (final v in [-5.0, double.nan, double.infinity, 1.0]) {
        c.bandPx.value = v;
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('стиль с foreground не падает', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _host(
          c,
          style: _style.copyWith(
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets('смена текста, цвета и режима на лету', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      for (final mode in GlitchMode.values) {
        c.mode.value = mode;
        await tester.pumpWidget(
          _host(
            c,
            text: 'ГЛИТЧ ${mode.index}',
            style: _style.copyWith(color: const Color(0xFFFF6AD5)),
          ),
        );
        await _framesDuring(tester, const Duration(milliseconds: 300));
      }
      await tester.pumpWidget(_host(c, text: ''));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });
  });

  group('доступность и раскладка', () {
    testWidgets('VoiceOver/TalkBack читают текст', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = GlitchController();
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      expect(find.bySemanticsLabel('LOADING'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('системный размер шрифта увеличивает текст', (tester) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c, text: 'AB', width: 2000));
      final normal = _paintSize(tester);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: _host(c, text: 'AB', width: 2000),
        ),
      );
      final big = _paintSize(tester);
      expect(big.height, closeTo(normal.height * 2, 1));
    });

    testWidgets('длинный текст вписывается в ширину без FittedBox', (
      tester,
    ) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _host(c, text: 'ABCDEFGHIJKLMNOPQRSTUVWX', width: 300),
      );
      final size = _paintSize(tester);
      expect(size.width, lessThanOrEqualTo(300));
      expect(size.width, greaterThan(280));
    });
  });

  group('текстура и атлас', () {
    GlitchTexture render(
      String text,
      TextDirection dir, {
      double fit = 1,
      bool pixels = false,
      bool symbols = false,
    }) {
      final painter = layoutGlitchText(text, _style, TextScaler.noScaling, dir);
      addTearDown(painter.dispose);
      final t = renderTextTexture(
        painter: painter,
        text: text,
        style: _style,
        dpr: 3,
        fit: fit,
        textScaler: TextScaler.noScaling,
        textDirection: dir,
        pixels: pixels,
        symbols: symbols,
      );
      addTearDown(t.dispose);
      return t;
    }

    test('RTL: у каждой буквы своя ненулевая колонка', () {
      final t = render('שלום', TextDirection.rtl);
      expect(t.segments, 4);
      for (int i = 0; i < t.segments; i++) {
        expect(t.columns[i + 1], greaterThan(t.columns[i]));
      }
    });

    test('поля вокруг строки: тени и курсив не обрезаются', () {
      final t = render('AB', TextDirection.ltr);
      expect(t.origin.dx, lessThan(0));
      expect(t.origin.dy, lessThan(0));
      expect(t.height, greaterThan(t.lineHeight));
    });

    test('в покое весь текст — один спрайт', () {
      final atlas = GlitchAtlas(
        render('LOADING', TextDirection.ltr),
        color: 0xFFFFFFFF,
      );
      atlas.update(time: 1, phase: 1, envelope: 0, mode: GlitchMode.noise);
      expect(atlas.spriteCount, 1);
    });

    test('глитч: прозрачные спрайты не рисуются, полосы склеиваются', () {
      final atlas = GlitchAtlas(
        render('LOADING', TextDirection.ltr),
        color: 0xFFFFFFFF,
      );
      // Old code: always 3 × letters × bands.
      for (final mode in GlitchMode.values) {
        atlas.update(time: 1.03, phase: 0.2, envelope: 1, mode: mode);
        expect(
          atlas.spriteCount,
          lessThan(3 * atlas.cells ~/ 2),
          reason: mode.name,
        );
      }
      // Noise: the whole line is one segment, i.e. at most 3 sprites per band.
      atlas.update(time: 1.03, phase: 0.2, envelope: 1, mode: GlitchMode.noise);
      expect(atlas.spriteCount, lessThanOrEqualTo(3 * atlas.bands));
    });

    test('копии для «Пикселей» и «Шифра» — под строкой, только по запросу', () {
      final GlitchTexture plain = render('LOADING', TextDirection.ltr);
      expect(plain.pixelTop, -1);
      expect(plain.symbols, isNull);
      expect(plain.image.height, plain.height);
      final GlitchTexture both = render(
        'LOADING',
        TextDirection.ltr,
        pixels: true,
        symbols: true,
      );
      expect(both.pixelTop, both.height);
      expect(both.symbolsTop, 2 * both.height);
      expect(both.image.height, 3 * both.height);
      expect(both.symbols!.length, 16 * 4);
      expect(both.columns, plain.columns);
    });

    test('новые режимы: спрайтов мало, картинка меняется по рывкам', () {
      final GlitchAtlas atlas = GlitchAtlas(
        render('LOADING', TextDirection.ltr, pixels: true, symbols: true),
        color: 0xFFFFFFFF,
      );
      const List<GlitchMode> modes = [
        GlitchMode.vhs,
        GlitchMode.interlace,
        GlitchMode.jitter,
        GlitchMode.echo,
        GlitchMode.dropout,
        GlitchMode.scramble,
        GlitchMode.pixelate,
      ];
      for (final GlitchMode mode in modes) {
        int changes = 0;
        for (int k = 0; k < 24; k++) {
          final double t = 1 + k / 12;
          if (atlas.update(time: t, phase: t, envelope: 1, mode: mode)) {
            changes++;
          }
          expect(atlas.spriteCount, lessThan(3 * atlas.cells ~/ 2));
        }
        expect(changes, greaterThan(10), reason: mode.name);
        // At rest: one sprite again.
        atlas.update(time: 9, phase: 9, envelope: 0, mode: mode);
        expect(atlas.spriteCount, 1, reason: mode.name);
      }
    });

    test('«Шифр» при затухании расшифровывается по порядку чтения', () {
      final GlitchAtlas atlas = GlitchAtlas(
        render('LOADING', TextDirection.ltr, symbols: true),
        color: 0xFFFFFFFF,
      );
      int most = 0;
      for (int k = 0; k < 48; k++) {
        final double t = 1 + k / 12;
        atlas.update(time: t, phase: t, envelope: 1, mode: GlitchMode.scramble);
        most = math.max(most, atlas.spriteCount);
        // Strength 0.1: only the last letter may scramble (7/7 > 0.9,
        // 6/7 < 0.9) — the calm letters merge into one sprite, plus the
        // symbol and its two RGB ghosts.
        atlas.update(
          time: t,
          phase: t,
          envelope: 0.1,
          mode: GlitchMode.scramble,
        );
        expect(atlas.spriteCount, lessThanOrEqualTo(4));
      }
      expect(most, greaterThan(6));
    });

    test('nextChange: покой — никогда, шум — следующий рывок', () {
      final atlas = GlitchAtlas(
        render('LOADING', TextDirection.ltr),
        color: 0xFFFFFFFF,
      );
      atlas.update(time: 1, phase: 1, envelope: 0, mode: GlitchMode.noise);
      expect(
        atlas.nextChange(
          time: 1,
          phase: 1,
          envelope: 0,
          loading: false,
          mode: GlitchMode.noise,
        ),
        isNull,
      );
      atlas.update(time: 1.01, phase: 1, envelope: 1, mode: GlitchMode.noise);
      expect(
        atlas.nextChange(
          time: 1.01,
          phase: 1,
          envelope: 1,
          loading: true,
          mode: GlitchMode.noise,
        ),
        closeTo(1 / 12 - 0.01 + (1 - 12 * (1 / 12)), 1e-9),
      );
    });
  });
}
