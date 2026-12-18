import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'atlas.dart';
import 'controller.dart';
import 'driver.dart';
import 'mode.dart';
import 'texture.dart';

/// Single-line glitch text, cut into letters.
///
/// Unlike wrapping a [Text] in `GlitchEffect`, the glitch here knows the
/// letters: the wave runs letter by letter and [GlitchMode.scramble] replaces
/// letters with random symbols.
///
/// The text is painted in [style]'s color (or the [DefaultTextStyle] color).
///
/// Shrinks itself to the available space, like `FittedBox(fit:
/// BoxFit.scaleDown)`, and renders the texture at that scale right away.
/// Don't wrap it in [FittedBox] or [Transform.scale]: a stretched texture
/// gets blurry and shimmers.
///
/// Without a [controller] the text glitches all the time in
/// [GlitchMode.noise].
///
/// If "Reduce Motion" (iOS) or "Remove animations" (Android) is on in the
/// accessibility settings, there is no glitch: the text stays still.
class GlitchText extends StatefulWidget {
  /// Shows [text] with a glitch driven by [controller].
  const GlitchText(
    this.text, {
    super.key,
    this.controller,
    this.style,
    this.maxFps = 24,
  });

  /// The text to show. It is also the semantics label.
  final String text;

  /// Mode and on/off switch of the glitch. null: an internal controller
  /// that glitches all the time in [GlitchMode.noise].
  final GlitchController? controller;

  /// Merged with the ambient [DefaultTextStyle], like in [Text].
  final TextStyle? style;

  /// Frame rate cap for the smooth modes (wave, roll, ramp-up and fade-out).
  /// Random jerks run 12 times a second regardless of it; pauses and rest
  /// aren't drawn at all. A frame lands on the nearest vsync, so on a 60 Hz
  /// screen 24 becomes 20 frames per second.
  final double maxFps;

  @override
  State<GlitchText> createState() => _GlitchTextState();
}

class _GlitchTextState extends GlitchState<GlitchText> {
  final _repaint = ValueNotifier<int>(0);
  Timer? _inkTimer;

  TextPainter? _painter;
  Object? _painterKey;
  GlitchTexture? _texture;
  Object? _textureKey;
  GlitchAtlas? _atlas;
  double? _atlasBandPx;
  int _color = 0xFFFFFFFF;

  @override
  GlitchController? controllerOf(GlitchText widget) => widget.controller;

  @override
  double maxFpsOf(GlitchText widget) => widget.maxFps;

  @override
  GlitchAtlas? get atlas => _atlas;

  @override
  void repaint() => _repaint.value++;

  /// Keeps the texture and atlas in line with the text, style, screen and
  /// available space. Called from LayoutBuilder.
  GlitchAtlas? _sync(
    BoxConstraints constraints,
    TextStyle style,
    double dpr,
    TextScaler scaler,
    TextDirection dir,
  ) {
    final text = widget.text.isEmpty ? ' ' : widget.text;
    // The color doesn't change the texture: it is applied per sprite.
    final TextStyle shape = style.foreground == null
        ? style.copyWith(color: const Color(0xFFFFFFFF))
        : style;
    final painterKey = (text, shape, scaler, dir);
    if (_painter == null || painterKey != _painterKey) {
      _painter?.dispose();
      _painter = layoutGlitchText(text, style, scaler, dir);
      _painterKey = painterKey;
    }
    final painter = _painter!;
    final fit = fitScale(painter, constraints);
    // Copies below the line — only while the mode that needs them is on.
    final GlitchMode mode = controller.mode.value;
    final bool pixels = mode == GlitchMode.pixelate;
    final bool symbols = mode == GlitchMode.scramble;
    final textureKey = (painterKey, dpr, fit, pixels, symbols);
    if (textureKey != _textureKey) {
      _textureKey = textureKey;
      _setTexture(
        _render(painter, text, style, dpr, fit, scaler, dir, pixels, symbols),
      );
    }

    final texture = _texture;
    if (texture == null) return null;
    final bandPx = controller.bandPx.value;
    if (_atlas?.texture != texture || bandPx != _atlasBandPx) {
      _atlasBandPx = bandPx;
      final atlas = GlitchAtlas(texture, color: _color, bandPx: bandPx);
      _atlas = atlas;
      atlasReady(atlas);
    }
    return _atlas;
  }

  GlitchTexture? _render(
    TextPainter painter,
    String text,
    TextStyle style,
    double dpr,
    double fit,
    TextScaler scaler,
    TextDirection dir,
    bool pixels,
    bool symbols,
  ) {
    try {
      return renderTextTexture(
        painter: painter,
        text: text,
        style: style,
        dpr: dpr,
        fit: fit,
        textScaler: scaler,
        textDirection: dir,
        pixels: pixels,
        symbols: symbols,
      );
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'glitchy',
          context: ErrorDescription('while rendering the glitch texture'),
        ),
      );
      return null; // show plain text; the ticker won't start
    }
  }

  void _setTexture(GlitchTexture? texture) {
    final old = _texture;
    _texture = texture;
    if (texture == null) _atlas = null;
    if (old != null) {
      // Free the old one after the frame, when nothing paints it anymore.
      SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _inkTimer?.cancel();
    if (texture != null) {
      // While typing, read back only the last texture from the GPU.
      _inkTimer = Timer(
        const Duration(milliseconds: 150),
        () => _scanInk(texture),
      );
    }
  }

  Future<void> _scanInk(GlitchTexture texture) async {
    try {
      await scanInk(texture);
    } catch (_) {
      return; // failed — draw whole letter cells, that's all
    }
    if (!mounted || texture != _texture || texture.ink == null) return;
    final atlas = _atlas;
    if (atlas == null || atlas.texture != texture) return;
    atlas.applyInk();
    kick(); // recompute the sprites without the empty rows
  }

  /// Text color for the sprites; a change only recolors them.
  void _setColor(TextStyle style) {
    final Color color =
        style.foreground?.color ?? style.color ?? const Color(0xFFFFFFFF);
    final int argb = color.toARGB32();
    if (argb == _color) return;
    _color = argb;
    final atlas = _atlas;
    if (atlas == null) return;
    atlas.color = argb;
    kick();
  }

  @override
  void dispose() {
    _inkTimer?.cancel();
    _repaint.dispose();
    _painter?.dispose();
    _texture?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle style = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style);
    _setColor(style);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.maybeOf(context) ?? TextDirection.ltr;
    return ListenableBuilder(
      // The mode is a layout input too: pixelate and scramble need copies in
      // the texture.
      listenable: Listenable.merge([controller.bandPx, controller.mode]),
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final atlas = _sync(constraints, style, dpr, scaler, dir);
          if (atlas == null) return _fallback(style);
          return Semantics(
            container: true,
            label: widget.text,
            textDirection: dir,
            child: RepaintBoundary(
              child: CustomPaint(
                size: atlas.texture.size,
                painter: _AtlasPainter(atlas, _repaint, painted),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Couldn't make a texture — plain text, no effect.
  Widget _fallback(TextStyle style) {
    return Text(widget.text, maxLines: 1, softWrap: false, style: style);
  }
}

class _AtlasPainter extends CustomPainter {
  _AtlasPainter(this.atlas, Listenable repaint, this.onPaint)
    : super(repaint: repaint);

  final GlitchAtlas atlas;
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    atlas.paint(canvas);
    onPaint();
  }

  @override
  bool shouldRepaint(_AtlasPainter old) => old.atlas != atlas;
}
