import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitchy/glitchy.dart';
import 'package:glitchy/src/atlas.dart';
import 'package:glitchy/src/texture.dart';

/// How many frames were actually drawn (persistent callback: every frame).
int _frames = 0;

/// Counts how often the child itself is painted.
class _CountingPainter extends CustomPainter {
  _CountingPainter(this.counter, {super.repaint});

  final ValueNotifier<int> counter;

  @override
  void paint(Canvas canvas, Size size) {
    counter.value++;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF3366FF),
    );
  }

  @override
  bool shouldRepaint(_CountingPainter old) => false;
}

Widget _host(
  GlitchController? c, {
  ValueNotifier<int>? paints,
  Listenable? childRepaint,
  Size size = const Size(240, 120),
  Widget Function(Widget child)? wrap,
}) {
  Widget child = GlitchEffect(
    controller: c,
    child: SizedBox.fromSize(
      size: size,
      child: CustomPaint(
        painter: _CountingPainter(
          paints ?? ValueNotifier<int>(0),
          repaint: childRepaint,
        ),
      ),
    ),
  );
  if (wrap != null) child = wrap(child);
  return MaterialApp(
    home: Scaffold(body: Center(child: child)),
  );
}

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

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized().addPersistentFrameCallback(
      (_) => _frames++,
    );
  });

  group('GlitchEffect: кадры', () {
    testWidgets('в покое ребёнок рисуется сам, кадров нет', (tester) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      final paints = ValueNotifier<int>(0);
      await tester.pumpWidget(_host(c, paints: paints));
      await tester.pump(const Duration(milliseconds: 100));
      expect(paints.value, 1);
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('шум: ~12 кадров в секунду', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      await _framesDuring(tester, const Duration(milliseconds: 500));
      final frames = await _framesDuring(tester, const Duration(seconds: 2));
      expect(frames, inInclusiveRange(22, 26));
    });

    testWidgets('без контроллера глитчит всегда', (tester) async {
      await tester.pumpWidget(_host(null));
      await _framesDuring(tester, const Duration(milliseconds: 500));
      final frames = await _framesDuring(tester, const Duration(seconds: 1));
      expect(frames, greaterThan(10));
    });

    testWidgets('все режимы: без ошибок и с разумной частотой', (tester) async {
      for (final mode in GlitchMode.values) {
        final c = GlitchController(active: true, mode: mode);
        await tester.pumpWidget(_host(c));
        await _framesDuring(tester, const Duration(milliseconds: 600));
        final frames = await _framesDuring(tester, const Duration(seconds: 2));
        expect(frames, inInclusiveRange(4, 49), reason: mode.name);
        expect(tester.takeException(), isNull, reason: mode.name);
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      }
    });

    testWidgets('смена режима на лету', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      for (final mode in GlitchMode.values) {
        c.mode.value = mode;
        c.bandPx.value = 1 + mode.index % 4;
        await _framesDuring(tester, const Duration(milliseconds: 200));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('после active=false гаснет, засыпает и рисует ребёнка', (
      tester,
    ) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      final paints = ValueNotifier<int>(0);
      await tester.pumpWidget(_host(c, paints: paints));
      await _framesDuring(tester, const Duration(seconds: 1));
      final whileGlitching = paints.value;
      c.active.value = false;
      final fade = await _framesDuring(tester, const Duration(seconds: 2));
      expect(fade, inInclusiveRange(10, 40));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(paints.value, greaterThan(whileGlitching));
    });

    testWidgets('pulse: глитч и затем покой', (tester) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c));
      c.pulse(const Duration(milliseconds: 500));
      expect(c.active.value, isTrue);
      final frames = await _framesDuring(tester, const Duration(seconds: 3));
      expect(frames, greaterThan(5));
      expect(c.active.value, isFalse);
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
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

    testWidgets('«Уменьшить движение»: глитча и кадров нет', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _host(
          c,
          wrap: (child) => Builder(
            builder: (context) => MediaQuery(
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

  group('GlitchEffect: снимок', () {
    testWidgets('снимок снимается один раз, ребёнок «замерзает»', (
      tester,
    ) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      final paints = ValueNotifier<int>(0);
      final childRepaint = ValueNotifier<int>(0);
      addTearDown(childRepaint.dispose);
      await tester.pumpWidget(
        _host(c, paints: paints, childRepaint: childRepaint),
      );
      c.active.value = true;
      await tester.pump();
      final afterCapture = paints.value;
      for (int i = 0; i < 10; i++) {
        childRepaint.value++;
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(paints.value, afterCapture);
      c.active.value = false;
      await _framesDuring(tester, const Duration(seconds: 2));
      expect(paints.value, greaterThan(afterCapture));
    });

    testWidgets('новый размер во время глитча — новый снимок', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      final paints = ValueNotifier<int>(0);
      await tester.pumpWidget(_host(c, paints: paints));
      await _framesDuring(tester, const Duration(milliseconds: 300));
      final before = paints.value;
      await tester.pumpWidget(
        _host(c, paints: paints, size: const Size(300, 80)),
      );
      expect(paints.value, greaterThan(before));
      await _framesDuring(tester, const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });

    testWidgets('во время глитча нажатия и семантика работают', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      int taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: GlitchEffect(
                controller: c,
                child: ElevatedButton(
                  onPressed: () => taps++,
                  child: const Text('Press'),
                ),
              ),
            ),
          ),
        ),
      );
      await _framesDuring(tester, const Duration(milliseconds: 300));
      await tester.tap(find.byType(ElevatedButton));
      expect(taps, 1);
      expect(find.bySemanticsLabel('Press'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('смена контроллера: свой → чужой → свой', (tester) async {
      final c = GlitchController();
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(null));
      await _framesDuring(tester, const Duration(milliseconds: 300));
      await tester.pumpWidget(_host(c)); // not active: calms down
      await _framesDuring(tester, const Duration(seconds: 2));
      expect(await _framesDuring(tester, const Duration(seconds: 1)), 0);
      await tester.pumpWidget(_host(null)); // glitches again
      await _framesDuring(tester, const Duration(milliseconds: 300));
      expect(
        await _framesDuring(tester, const Duration(seconds: 1)),
        greaterThan(10),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('пустой размер не падает', (tester) async {
      final c = GlitchController(active: true);
      addTearDown(c.dispose);
      await tester.pumpWidget(_host(c, size: Size.zero));
      await _framesDuring(tester, const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  });

  group('GlitchEffect: текстура', () {
    ui.Image image(int w, int h) {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..color = const Color(0xFFFF0000),
      );
      final picture = recorder.endRecording();
      addTearDown(picture.dispose);
      return picture.toImageSync(w, h);
    }

    test('колонки равной ширины на всю картинку', () {
      final t = imageTexture(
        image: image(300, 90),
        pixelRatio: 3,
        segments: 4,
        amplitude: 30,
      );
      addTearDown(t.dispose);
      expect(t.columns, [0, 75, 150, 225, 300]);
      expect(t.size, const Size(100, 30));
      expect(t.symbols, isNull);
      expect(t.pixelTop, -1);
    });

    test('мозаика — вдоль короткой стороны', () {
      final wide = imageTexture(
        image: image(300, 90),
        pixelRatio: 3,
        segments: 4,
        amplitude: 30,
        pixels: true,
      );
      addTearDown(wide.dispose);
      expect((wide.pixelLeft, wide.pixelTop), (0, 90));
      expect((wide.image.width, wide.image.height), (300, 180));

      final tall = imageTexture(
        image: image(90, 300),
        pixelRatio: 3,
        segments: 2,
        amplitude: 30,
        pixels: true,
      );
      addTearDown(tall.dispose);
      expect((tall.pixelLeft, tall.pixelTop), (90, 0));
      expect((tall.image.width, tall.image.height), (180, 300));
    });

    test('«Шифр» перемешивает колонки', () {
      final t = imageTexture(
        image: image(300, 90),
        pixelRatio: 3,
        segments: 3,
        amplitude: 30,
        shuffle: true,
      );
      addTearDown(t.dispose);
      expect(t.symbolsTop, 0);
      expect(t.symbols, [0, 0, 100, 90, 100, 0, 200, 90, 200, 0, 300, 90]);
      final atlas = GlitchAtlas(t, color: 0xFFFFFFFF);
      int most = 0;
      for (int k = 0; k < 24; k++) {
        final double time = 1 + k / 12;
        atlas.update(
          time: time,
          phase: time,
          envelope: 1,
          mode: GlitchMode.scramble,
        );
        if (atlas.spriteCount > most) most = atlas.spriteCount;
      }
      expect(most, greaterThan(1));
    });

    test('огромный виджет: текстура не больше 4096', () {
      const size = Size(1500, 3000);
      final double ratio = snapshotRatio(size, 3);
      expect(size.height * ratio, lessThanOrEqualTo(maxTextureSide));
      expect(2 * size.width * ratio, lessThanOrEqualTo(maxTextureSide));
      expect(snapshotRatio(const Size(100, 50), 3), 3);
    });
  });
}
