import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'atlas.dart';
import 'controller.dart';
import 'driver.dart';
import 'mode.dart';
import 'texture.dart';

/// Glitches any widget.
///
/// ```dart
/// GlitchEffect(
///   controller: glitch, // glitch.active.value = true starts it
///   child: const ProfileCard(),
/// )
/// ```
///
/// At rest the child is painted as usual: no snapshot, no extra cost. When
/// the glitch starts, the child is captured into an image once; the glitch
/// is cut from that image until it calms down. So while glitching, changes
/// and animations inside the child are not visible: it "freezes". The child
/// keeps its layout, hit testing and semantics all the time.
///
/// The glitch moves parts of the picture outside the widget bounds, like a
/// shadow; wrap it in [ClipRect] to keep it inside. What the child paints
/// outside its own bounds (e.g. shadows) is not captured.
///
/// Children containing platform views (maps, web views, native video) can't
/// be captured; they are shown without the effect.
///
/// Without a [controller] the child glitches all the time in
/// [GlitchMode.noise].
///
/// If "Reduce Motion" (iOS) or "Remove animations" (Android) is on in the
/// accessibility settings, there is no glitch.
class GlitchEffect extends StatefulWidget {
  /// Wraps [child] in a glitch driven by [controller].
  const GlitchEffect({
    super.key,
    required this.child,
    this.controller,
    this.segments,
    this.amplitude,
    this.maxFps = 24,
  });

  /// The widget to glitch. It stays interactive and keeps its semantics;
  /// the glitch only changes how it is painted.
  final Widget child;

  /// Mode and on/off switch of the glitch. null: an internal controller
  /// that glitches all the time in [GlitchMode.noise].
  final GlitchController? controller;

  /// Into how many vertical columns the child is cut for the per-segment
  /// modes (wave, randomSegments, dropout, scramble, pixelate). null: about
  /// one column per 40 logical pixels of width, from 1 to 24.
  final int? segments;

  /// Scale of the shifts in logical pixels: the strongest tear moves a band
  /// by about 0.6 × amplitude. null: the child's height, at most 72.
  final double? amplitude;

  /// Frame rate cap for the smooth modes (wave, roll, ramp-up and fade-out).
  /// Random jerks run 12 times a second regardless of it; pauses and rest
  /// aren't drawn at all.
  final double maxFps;

  @override
  State<GlitchEffect> createState() => _GlitchEffectState();
}

/// Snapshots up to this many pixels have their transparent margins trimmed
/// (see [scanInk]); bigger ones are drawn whole.
const _maxScanPixels = 2500000;

class _GlitchEffectState extends GlitchState<GlitchEffect> {
  _RenderGlitchEffect? _render;

  /// The child as it was when the glitch started.
  ui.Image? _snapshot;
  Size? _snapshotSize;
  double? _snapshotDpr;
  double _snapshotRatio = 1;

  /// The child can't be captured (platform view): no effect.
  bool _unsupported = false;

  GlitchTexture? _texture;
  Object? _textureKey;
  GlitchAtlas? _atlas;
  double? _atlasBandPx;
  Timer? _inkTimer;

  @override
  GlitchController? controllerOf(GlitchEffect widget) => widget.controller;

  @override
  double maxFpsOf(GlitchEffect widget) => widget.maxFps;

  @override
  GlitchAtlas? get atlas => _atlas;

  @override
  void initState() {
    super.initState();
    controller.bandPx.addListener(_markNeedsPaint);
  }

  @override
  void didUpdateWidget(GlitchEffect oldWidget) {
    final GlitchController before = controller;
    super.didUpdateWidget(oldWidget);
    final GlitchEffect old = oldWidget;
    if (before != controller) {
      before.bandPx.removeListener(_markNeedsPaint);
      controller.bandPx.addListener(_markNeedsPaint);
    }
    if (old.segments != widget.segments || old.amplitude != widget.amplitude) {
      _markNeedsPaint();
    }
  }

  void _markNeedsPaint() => _render?.markNeedsPaint();

  @override
  void repaint() => _markNeedsPaint();

  @override
  void needAtlas() => _markNeedsPaint(); // the snapshot is taken in paint

  @override
  void didChangeMode() => _markNeedsPaint(); // may need other copies

  @override
  void didRest() => _markNeedsPaint(); // paint the child itself again

  /// The atlas to paint instead of the child, or null to paint the child.
  /// Called from paint.
  GlitchAtlas? _atlasFor(_RenderGlitchEffect render) {
    final Size size = render.size;
    if (!glitching || _unsupported || size.isEmpty) {
      _release();
      return null;
    }
    final double dpr = render.devicePixelRatio;
    if (_snapshot == null || size != _snapshotSize || dpr != _snapshotDpr) {
      _release();
      final double ratio = snapshotRatio(size, dpr);
      final ui.Image? image;
      try {
        image = render.capture(ratio);
      } catch (error, stack) {
        _report(error, stack, 'while capturing the child');
        _unsupported = true;
        return null;
      }
      if (image == null) {
        _unsupported = true; // a platform view
        return null;
      }
      _snapshot = image;
      _snapshotSize = size;
      _snapshotDpr = dpr;
      _snapshotRatio = ratio;
    }

    final GlitchMode mode = controller.mode.value;
    final bool pixels = mode == GlitchMode.pixelate;
    final bool shuffle = mode == GlitchMode.scramble;
    final int segments =
        widget.segments ?? (size.width / 40).round().clamp(1, 24);
    final double amplitude = widget.amplitude ?? math.min(size.height, 72.0);
    final bool rtl = render.textDirection == TextDirection.rtl;
    final key = (_snapshot, segments, amplitude, rtl, pixels, shuffle);
    if (key != _textureKey) {
      _textureKey = key;
      GlitchTexture? texture;
      try {
        texture = imageTexture(
          image: _snapshot!.clone(),
          pixelRatio: _snapshotRatio,
          segments: segments,
          amplitude: amplitude,
          rtl: rtl,
          pixels: pixels,
          shuffle: shuffle,
        );
      } catch (error, stack) {
        _report(error, stack, 'while building the glitch texture');
      }
      _setTexture(texture);
    }

    final GlitchTexture? texture = _texture;
    if (texture == null) return null;
    final double bandPx = controller.bandPx.value;
    if (_atlas?.texture != texture || bandPx != _atlasBandPx) {
      _atlasBandPx = bandPx;
      final atlas = GlitchAtlas(texture, color: 0xFFFFFFFF, bandPx: bandPx);
      _atlas = atlas;
      atlasReady(atlas, deferKick: true);
    }
    return _atlas;
  }

  void _report(Object error, StackTrace stack, String context) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'glitchy',
        context: ErrorDescription(context),
      ),
    );
  }

  void _setTexture(GlitchTexture? texture) {
    final GlitchTexture? old = _texture;
    _texture = texture;
    _atlas = null;
    if (old != null) {
      // Free the old one after the frame, when nothing paints it anymore.
      SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _inkTimer?.cancel();
    if (texture != null && texture.width * texture.height <= _maxScanPixels) {
      _inkTimer = Timer(
        const Duration(milliseconds: 50),
        () => _scanInk(texture),
      );
    }
  }

  Future<void> _scanInk(GlitchTexture texture) async {
    try {
      await scanInk(texture);
    } catch (_) {
      return; // failed — draw whole columns, that's all
    }
    if (!mounted || texture != _texture || texture.ink == null) return;
    final atlas = _atlas;
    if (atlas == null || atlas.texture != texture) return;
    atlas.applyInk();
    kick(); // recompute the sprites without the transparent parts
  }

  /// Back to painting the child: drops the snapshot, texture and atlas.
  void _release() {
    final ui.Image? snapshot = _snapshot;
    _snapshot = null;
    _snapshotSize = null;
    _snapshotDpr = null;
    if (snapshot != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => snapshot.dispose());
    }
    _textureKey = null;
    if (_texture != null) _setTexture(null);
    _atlas = null;
  }

  @override
  void dispose() {
    controller.bandPx.removeListener(_markNeedsPaint);
    _inkTimer?.cancel();
    _snapshot?.dispose();
    _texture?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _GlitchEffectRender(
      state: this,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      child: widget.child,
    );
  }
}

class _GlitchEffectRender extends SingleChildRenderObjectWidget {
  const _GlitchEffectRender({
    required this.state,
    required this.devicePixelRatio,
    required this.textDirection,
    super.child,
  });

  final _GlitchEffectState state;
  final double devicePixelRatio;
  final TextDirection textDirection;

  @override
  _RenderGlitchEffect createRenderObject(BuildContext context) {
    final render = _RenderGlitchEffect(state, devicePixelRatio, textDirection);
    state._render = render;
    return render;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderGlitchEffect renderObject,
  ) {
    state._render = renderObject;
    renderObject
      ..state = state
      ..devicePixelRatio = devicePixelRatio
      ..textDirection = textDirection;
  }

  @override
  void didUnmountRenderObject(_RenderGlitchEffect renderObject) {
    if (state._render == renderObject) state._render = null;
  }
}

class _RenderGlitchEffect extends RenderProxyBox {
  _RenderGlitchEffect(this.state, this._devicePixelRatio, this._textDirection);

  _GlitchEffectState state;

  double get devicePixelRatio => _devicePixelRatio;
  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  TextDirection get textDirection => _textDirection;
  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsPaint();
  }

  // The glitch repaints often: keep it away from the rest of the screen.
  @override
  bool get isRepaintBoundary => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final GlitchAtlas? atlas = child == null ? null : state._atlasFor(this);
    if (atlas == null) {
      super.paint(context, offset);
    } else {
      final Canvas canvas = context.canvas;
      canvas
        ..save()
        ..translate(offset.dx, offset.dy);
      atlas.paint(canvas);
      canvas.restore();
    }
    state.painted();
  }

  /// Paints the child into an image, [pixelRatio] pixels per logical pixel.
  /// null if the child can't be captured (it contains a platform view).
  ui.Image? capture(double pixelRatio) {
    final OffsetLayer layer = OffsetLayer();
    try {
      final _CaptureContext context = _CaptureContext(
        layer,
        Offset.zero & size,
      );
      super.paint(context, Offset.zero);
      context.finish();
      if (!layer.supportsRasterization()) return null;
      return layer.toImageSync(Offset.zero & size, pixelRatio: pixelRatio);
    } finally {
      layer.dispose();
    }
  }
}

/// A painting context for an off-screen layer.
class _CaptureContext extends PaintingContext {
  _CaptureContext(super.containerLayer, super.estimatedBounds);

  void finish() => stopRecordingIfNeeded();
}
