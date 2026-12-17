import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'mode.dart';
import 'texture.dart';

// ---------------------------------------------------------------------------
// Effect time
// ---------------------------------------------------------------------------

/// Effect time and strength. Independent of the frame rate: the [advance]
/// step can be anything.
class GlitchClock {
  /// Overall time (for randomness).
  double time = 0;

  /// Time since the start of the mode cycle.
  double phase = 0;

  /// Effect strength 0..1.
  double envelope = 0;

  /// Ramps up fast, fades out more slowly.
  void advance(double dt, {required bool loading}) {
    time += dt;
    phase += dt;
    final target = loading ? 1.0 : 0.0;
    final rate = loading ? 14.0 : 4.0;
    envelope += (target - envelope) * (1 - math.exp(-dt * rate));
    // Snap to exact 1 and 0: then the picture is still and needs no frames.
    if (loading && envelope > 0.995) envelope = 1;
    if (!loading && envelope < 0.01) envelope = 0;
  }

  /// In how many seconds to wake up for the next frame; null — don't wake
  /// up. [next] comes from [GlitchAtlas.nextChange].
  static double? wakeDelay(double? next, double maxFps) {
    if (next == null) return null;
    // Set the timer a bit early: the frame lands on the next vsync anyway.
    const slack = 0.004;
    final gap = math.max(0.0, 1 / maxFps.clamp(1.0, 240.0) - slack);
    // On a jerk boundary — slightly after it, so the frame is already new.
    return next <= 0 ? gap : math.max(next + 0.001, gap);
  }
}

// ---------------------------------------------------------------------------
// Atlas: sprites for drawRawAtlas
// ---------------------------------------------------------------------------

class GlitchAtlas {
  GlitchAtlas(this.texture, {required int color, double bandPx = 2})
    : _color = color,
      _dpr = texture.dpr,
      segments = texture.segments,
      bandPx = _validBand(bandPx, texture.height) {
    final h = texture.height.toDouble();
    bands = (h / this.bandPx).ceil();
    cells = segments * bands;
    _ox = texture.origin.dx;
    _oy = texture.origin.dy;

    _bandTop = Float64List(bands);
    _bandBottom = Float64List(bands);
    for (int b = 0; b < bands; b++) {
      final top = b * this.bandPx;
      _bandTop[b] = top;
      _bandBottom[b] = math.min(top + this.bandPx, h);
    }
    _segmentAmp = Float64List(segments);
    _bandAmp = Float64List(bands)..fillRange(0, bands, 1.0);
    // Segments 0..segments-1 and the whole picture (_line, see update).
    final segs = segments + 1;
    _activeRoll = Float64List(segs);
    _splitR = Float64List(segs);
    _shiftN = Float64List(segs * bands);
    _shift = Float64List(segs * bands);
    _split = Float64List(segs * bands);
    _mainColor = Int32List(segs * bands);
    _cyanColor = Int32List(segs * bands);
    _redColor = Int32List(segs * bands);
    _calm = Uint8List(segs);
    _ink = Int32List(segs * 4);
    _b0 = Int32List(segs);
    _b1 = Int32List(segs);

    _pick = Int32List(segments);

    // Worst case: every band of every segment in all three layers; plus
    // headroom for per-segment modes and echo copies with very thick bands.
    final int capacity = 3 * cells + 3 * segments + 8;
    _xf = Float32List(capacity * 4);
    _rects = Float32List(capacity * 4);
    _colors = Int32List(capacity);
    for (int s = 0; s < capacity; s++) {
      _xf[s * 4] = 1 / _dpr; // scos; ssin = 0, no rotation
    }
    applyInk();
  }

  final GlitchTexture texture;

  /// Band height in texture pixels (= screen pixels).
  final double bandPx;
  final int segments;

  /// Index of the "whole line" segment.
  int get _line => segments;
  late final int bands;
  late final int cells;
  final double _dpr;
  late final double _ox;
  late final double _oy;

  static const _ghostCyan = 0xFF00FFFF;
  static const _ghostRed = 0xFFFF0040;

  /// ARGB, e.g. 0xFFFFFFFF. Changing the color does not rebuild the atlas.
  int get color => _color;
  int _color;
  set color(int value) {
    if (value == _color) return;
    _color = value;
    _shadeA = double.nan; // reset the shade cache
  }

  // Geometry.
  late final Float64List _bandTop;
  late final Float64List _bandBottom;
  late final Int32List _ink; // left, top, right, bottom per segment
  late final Int32List _b0; // bands with pixels: [_b0, _b1)
  late final Int32List _b1;
  double _inkYMin = double.infinity; // along the line height: 0 top, 1 bottom
  double _inkYMax = double.negativeInfinity;

  // Effect strength.
  late final Float64List _segmentAmp;
  late final Float64List _bandAmp;
  bool _bandsFlat = true;
  int _segmentsTick = -1;

  // Randomness changes 12 times a second, not every frame.
  late final Float64List _activeRoll;
  late final Float64List _splitR;
  late final Float64List _shiftN;
  int _rndTick = -1;
  bool _rndCoherent = false;
  double _rndThreshold = 0;

  // Frame data per "segment × band" cell.
  late final Float64List _shift;
  late final Float64List _split;
  late final Int32List _mainColor;
  late final Int32List _cyanColor;
  late final Int32List _redColor;
  late final Uint8List _calm; // 1 — segment without the effect
  late final Int32List _pick; // scramble: symbol index, -1 = the segment itself
  bool _glitching = false;

  // Scanline shades for the last a.
  double _shadeA = double.nan;
  int _shadeMain = 0;
  int _shadeCyan = 0;
  int _shadeRed = 0;

  // What goes into drawRawAtlas.
  late final Float32List _xf;
  late final Float32List _rects;
  late final Int32List _colors;
  int _count = 0;
  int _w = 0;
  bool _dirty = false;

  // Texture pixel = screen pixel, no smoothing.
  final Paint _paint = Paint()..filterQuality = FilterQuality.none;

  /// How many sprites are drawn now.
  int get spriteCount => _count;

  static double _validBand(double v, int height) {
    if (v.isNaN) return 2;
    return v.clamp(1.0, math.max(1.0, height.toDouble()));
  }

  /// Middle of band [b] along the line height: 0 is the top, 1 the bottom.
  double _bandY(int b) =>
      ((b + 0.5) * bandPx - texture.lineTop) / math.max(1, texture.lineHeight);

  /// Picks up [GlitchTexture.ink] (after [scanInk]): from then on only rows
  /// and columns with pixels are drawn.
  void applyInk() {
    final src = texture.ink;
    final h = texture.height;
    _inkYMin = double.infinity;
    _inkYMax = double.negativeInfinity;
    int ul = texture.width, ut = h, ur = 0, ub = 0; // whole line
    for (int i = 0; i < segments; i++) {
      int l = texture.columns[i], t = 0, r = texture.columns[i + 1], b = h;
      if (src != null) {
        l = src[i * 4];
        t = src[i * 4 + 1];
        r = src[i * 4 + 2];
        b = src[i * 4 + 3];
      }
      if (_setInk(i, l, t, r, b)) {
        ul = math.min(ul, l);
        ut = math.min(ut, t);
        ur = math.max(ur, r);
        ub = math.max(ub, b);
        _inkYMin = math.min(_inkYMin, _bandY(_b0[i]));
        _inkYMax = math.max(_inkYMax, _bandY(_b1[i] - 1));
      }
    }
    _setInk(_line, ul, ut, ur, ub);
    _rndTick = -1; // the band range may have changed
  }

  /// Rectangle with the pixels of segment [s]. false — empty (a space, a transparent column).
  bool _setInk(int s, int l, int t, int r, int b) {
    final empty = r <= l || b <= t;
    if (empty) l = r = t = b = 0;
    _ink
      ..[s * 4] = l
      ..[s * 4 + 1] = t
      ..[s * 4 + 2] = r
      ..[s * 4 + 3] = b;
    _b0[s] = (t / bandPx).floor();
    _b1[s] = empty ? _b0[s] : math.min(bands, (b / bandPx).ceil());
    return !empty;
  }

  /// Rounding to a physical pixel — no blur and no gaps.
  double _px(double v) => (v * _dpr).roundToDouble() / _dpr;

  /// Recomputes the sprites. [time] — overall time (for randomness),
  /// [phase] — time since the start of the mode cycle, [envelope] — effect
  /// strength 0..1. Returns true if the picture changed and needs a repaint.
  bool update({
    required double time,
    required double phase,
    required double envelope,
    required GlitchMode mode,
  }) {
    final bool coherent = _computeAmps(mode, phase, time);
    final int tick = (time * GlitchTiming.jerkHz).floor();
    _w = 0;
    _dirty = false;
    switch (mode) {
      case GlitchMode.jitter:
        _glitching = _jitter(envelope, tick);
      case GlitchMode.echo:
        _glitching = _echo(envelope, tick);
      case GlitchMode.dropout:
        _glitching = _dropout(envelope, tick);
      case GlitchMode.scramble:
        _glitching = _scramble(envelope, tick);
      case GlitchMode.pixelate:
        _glitching = _pixelate(envelope, tick);
      default:
        _glitching = _bands(mode, coherent, envelope, tick, phase);
    }
    if (_w != _count) {
      _count = _w;
      _dirty = true;
    }
    return _dirty;
  }

  /// Scale of the shifts in logical pixels (for text: the line height).
  double get _hLine => texture.amplitude;

  /// Band-based modes: tears, waves, scanlines, RGB ghosts.
  bool _bands(
    GlitchMode mode,
    bool coherent,
    double envelope,
    int tick,
    double phase,
  ) {
    final double shiftScale = 1.2 * _hLine;
    final double splitScale = 0.15 * _hLine;

    // coherent: all segments share the same randomness and strength, the tear
    // runs through the whole line. Then the whole line is one segment: one
    // sprite per band across all segments instead of one per segment.
    final int first = coherent ? _line : 0;
    final int end = coherent ? _line + 1 : segments;
    bool glitching = false;
    for (int s = first; s < end; s++) {
      final double la = envelope * _segmentAmp[coherent ? 0 : s];
      if (_frameSegment(
        s,
        la,
        tick,
        coherent,
        shiftScale,
        splitScale,
        mode,
        phase,
      )) {
        glitching = true;
      }
    }

    // Layers in order: cyan ghost, red ghost, main (on top).
    if (glitching) {
      for (int s = first; s < end; s++) {
        if (_calm[s] == 0) _emitRuns(s, 0);
      }
      for (int s = first; s < end; s++) {
        if (_calm[s] == 0) _emitRuns(s, 1);
      }
    }
    int merged = -1;
    for (int s = first; s < end; s++) {
      if (_calm[s] == 0) {
        _emitRuns(s, 2);
        merged = -1;
      } else {
        merged = _emitCalm(s, merged);
      }
    }
    return glitching;
  }

  /// Shifts and colors of the bands of segment [s] for this frame. Returns
  /// true if the segment glitches; otherwise it is drawn as one calm sprite.
  bool _frameSegment(
    int s,
    double la,
    int tick,
    bool coherent,
    double shiftScale,
    double splitScale,
    GlitchMode mode,
    double phase,
  ) {
    final b0 = _b0[s];
    final b1 = _b1[s];
    if (la <= 0 || b1 <= b0) {
      _calm[s] = 1;
      return false;
    }
    final bool vhs = mode == GlitchMode.vhs;
    final bool comb = mode == GlitchMode.interlace;
    final double hLine = shiftScale / 1.2;
    // Interlace needs more affected blocks than the tears do.
    if (!vhs) _ensureRandom(tick, coherent, comb ? 0.4 : 0.7);
    final active = vhs || _activeRoll[s] < 0.4 + 0.6 * la;
    final splitR = _splitR[s];
    final row = s * bands;
    bool touched = false;
    for (int b = b0; b < b1; b++) {
      final cell = row + b;
      final a = la * _bandAmp[b];
      if (a <= 0) {
        _shift[cell] = 0;
        _split[cell] = 0;
        _mainColor[cell] = _color;
        continue;
      }
      touched = true;
      if (vhs) {
        // VHS tracking: the line drifts along a sine, ripples run over it.
        final double y = _bandY(b);
        final double wave =
            math.sin(2 * math.pi * (y * 1.3 - phase / GlitchTiming.vhsPeriod)) +
            0.35 * math.sin(2 * math.pi * (y * 4.7 + phase * 1.9));
        _shift[cell] = _px(0.06 * hLine * a * wave);
        _split[cell] = _px(0.6 * splitScale * a);
      } else if (comb) {
        // Interlace: within a block even bands go left, odd ones go right.
        final double d = active
            ? _px(_shiftN[cell].abs() * 0.4 * hLine * a)
            : 0.0;
        _shift[cell] = b.isOdd ? d : -d;
        _split[cell] = 0;
      } else {
        _shift[cell] = active ? _px(_shiftN[cell] * shiftScale * a) : 0.0;
        _split[cell] = active ? _px(splitScale * splitR * a) : 0.0;
      }
      if (b.isOdd && !comb) {
        // scanlines
        if (a != _shadeA) _shadeFor(a);
        _mainColor[cell] = _shadeMain;
        _cyanColor[cell] = _shadeCyan;
        _redColor[cell] = _shadeRed;
      } else {
        _mainColor[cell] = _color;
        _cyanColor[cell] = _ghostCyan;
        _redColor[cell] = _ghostRed;
      }
    }
    _calm[s] = touched ? 0 : 1;
    return touched;
  }

  /// Bands of segment [i] in one layer (0 — cyan ghost, 1 — red ghost,
  /// 2 — main): transparent ones are skipped, neighbours with the same shift
  /// and color are merged into one sprite.
  void _emitRuns(int i, int layer) {
    final k = i * 4;
    final left = _ink[k].toDouble();
    final inkTop = _ink[k + 1].toDouble();
    final right = _ink[k + 2].toDouble();
    final inkBottom = _ink[k + 3].toDouble();
    final row = i * bands;
    final b1 = _b1[i];
    int start = -1;
    double runX = 0.0;
    int runC = 0;
    for (int b = _b0[i]; b <= b1; b++) {
      bool visible = false;
      double x = 0.0;
      int c = 0;
      if (b < b1) {
        final cell = row + b;
        if (layer == 2) {
          visible = true;
          x = _shift[cell];
          c = _mainColor[cell];
        } else {
          final split = _split[cell];
          if (split != 0) {
            visible = true;
            x = layer == 0 ? _shift[cell] + split : _shift[cell] - split;
            c = layer == 0 ? _cyanColor[cell] : _redColor[cell];
          }
        }
        if (visible && start >= 0 && x == runX && c == runC) continue;
      }
      if (start >= 0) {
        final top = math.max(_bandTop[start], inkTop);
        final bottom = math.min(_bandBottom[b - 1], inkBottom);
        if (top < bottom) _put(left, top, right, bottom, runX, runC);
        start = -1;
      }
      if (visible) {
        start = b;
        runX = x;
        runC = c;
      }
    }
  }

  /// A calm segment is one sprite; neighbouring calm segments merge into one.
  /// Returns the sprite the next segment can be merged into.
  int _emitCalm(int i, int merged) {
    final k = i * 4;
    final l = _ink[k], t = _ink[k + 1], r = _ink[k + 2], b = _ink[k + 3];
    final empty = r <= l;
    if (merged >= 0) {
      if (!empty) {
        final s = merged * 4;
        _setF(_rects, s + 2, r.toDouble());
        if (t < _rects[s + 1]) {
          _setF(_rects, s + 1, t.toDouble());
          _setF(_xf, s + 3, t / _dpr + _oy);
        }
        if (b > _rects[s + 3]) _setF(_rects, s + 3, b.toDouble());
      }
      return merged;
    }
    if (empty) return -1;
    final s = _w;
    _put(l.toDouble(), t.toDouble(), r.toDouble(), b.toDouble(), 0, _color);
    return s;
  }

  /// Sprite: texture rectangle [l, t, r, b] → on screen, shifted by [dx],
  /// [dy] from its place in the line.
  void _put(
    double l,
    double t,
    double r,
    double b,
    double dx,
    int color, [
    double dy = 0,
  ]) => _sprite(l, t, r, b, l / _dpr + _ox + dx, t / _dpr + _oy + dy, color);

  /// Sprite: texture rectangle [l, t, r, b] → top-left corner [x], [y] in
  /// the widget's logical pixels. We write over the previous frame and
  /// compare along the way: this tells whether the picture changed without
  /// a second buffer.
  void _sprite(
    double l,
    double t,
    double r,
    double b,
    double x,
    double y,
    int color,
  ) {
    if (_w >= _colors.length) return;
    final int s = _w * 4;
    _setF(_rects, s, l);
    _setF(_rects, s + 1, t);
    _setF(_rects, s + 2, r);
    _setF(_rects, s + 3, b);
    _setF(_xf, s + 2, x);
    _setF(_xf, s + 3, y);
    final int old = _colors[_w];
    _colors[_w] = color;
    if (_colors[_w] != old) _dirty = true;
    _w++;
  }

  // ---- Whole-picture and per-segment modes ------------------------------------

  /// Segment [s] (a letter / column or the whole picture) as one sprite
  /// with an offset.
  void _emitWhole(int s, double dx, double dy, int color) {
    final int k = s * 4;
    final int l = _ink[k], t = _ink[k + 1], r = _ink[k + 2], b = _ink[k + 3];
    if (r <= l) return;
    _put(l.toDouble(), t.toDouble(), r.toDouble(), b.toDouble(), dx, color, dy);
  }

  /// All segments calm (neighbours merged into one sprite).
  void _emitAllCalm() {
    int merged = -1;
    for (int i = 0; i < segments; i++) {
      merged = _emitCalm(i, merged);
    }
  }

  bool _isEmpty(int i) => _ink[i * 4 + 2] <= _ink[i * 4];

  /// Randomness of segment [i] (or of the picture when i = -1) for jerk [tick].
  static math.Random _rnd(int tick, int i, int salt) =>
      math.Random(tick * 7919 + (i + 1) * 104729 + salt);

  /// Jitter: the whole line jumps, the RGB ghosts split apart.
  bool _jitter(double la, int tick) {
    final math.Random rnd = _rnd(tick, -1, 11);
    if (la <= 0 || rnd.nextDouble() > 0.35 + 0.5 * la) {
      _emitCalm(_line, -1); // holds still between jerks
      return false;
    }
    final double h = _hLine;
    final double dx = _px((rnd.nextDouble() - 0.5) * 0.3 * h * la);
    final double dy = _px((rnd.nextDouble() - 0.5) * 0.14 * h * la);
    final double split = _px((0.03 + 0.1 * rnd.nextDouble()) * h * la);
    if (split != 0) {
      _emitWhole(_line, dx + split, dy, _ghostCyan);
      _emitWhole(_line, dx - split, dy, _ghostRed);
    }
    _emitWhole(_line, dx, dy, _color);
    return true;
  }

  /// Echo: three translucent copies to one side, farther ones paler.
  bool _echo(double la, int tick) {
    final math.Random rnd = _rnd(tick, -1, 23);
    final double h = _hLine;
    final double dir = rnd.nextBool() ? 1.0 : -1.0;
    final double step = _px(dir * (0.06 + 0.12 * rnd.nextDouble()) * h * la);
    final double dy = rnd.nextDouble() < 0.3
        ? _px((rnd.nextDouble() - 0.5) * 0.08 * h * la)
        : 0.0;
    if (la <= 0 || rnd.nextDouble() > 0.3 + 0.6 * la || step == 0) {
      _emitCalm(_line, -1);
      return false;
    }
    for (int j = 3; j >= 1; j--) {
      final double alpha = la * 0.55 * math.pow(0.5, j - 1);
      _emitWhole(_line, step * j, dy * j, _withAlpha(_color, alpha));
    }
    _emitWhole(_line, 0, 0, _color);
    return true;
  }

  /// Channel dropout: a segment vanishes, keeps a single channel, or its
  /// channels split without the main color; now and then the whole line
  /// blinks.
  bool _dropout(double la, int tick) {
    if (la <= 0) {
      _emitAllCalm();
      return false;
    }
    if (_rnd(tick, -1, 31).nextDouble() < 0.05 * la) return true; // blink
    final double split = _px(0.07 * _hLine * la);
    bool any = false;
    int merged = -1;
    for (int i = 0; i < segments; i++) {
      final double r = _rnd(tick, i, 31).nextDouble();
      if (_isEmpty(i) || r >= 0.45 * la) {
        merged = _emitCalm(i, merged);
        continue;
      }
      merged = -1;
      any = true;
      if (r < 0.12 * la) continue; // vanished
      if (r < 0.24 * la) {
        _emitWhole(i, -split, 0, _ghostCyan);
      } else if (r < 0.36 * la) {
        _emitWhole(i, split, 0, _ghostRed);
      } else {
        _emitWhole(i, split, 0, _ghostCyan);
        _emitWhole(i, -split, 0, _ghostRed);
      }
    }
    return any;
  }

  /// Scramble: segments are replaced with random symbols, new ones 12 times
  /// a second. While the effect fades out, the segments come back in reading
  /// order.
  bool _scramble(double la, int tick) {
    final Int32List? sym = texture.symbols;
    if (la <= 0 || sym == null) {
      _emitAllCalm();
      return false;
    }
    final int nSym = sym.length ~/ 4;
    bool any = false;
    for (int i = 0; i < segments; i++) {
      _pick[i] = -1;
      if (_isEmpty(i)) continue;
      final int order = texture.rtl ? segments - i : i + 1;
      if (order / segments <= 1 - la) continue; // already decoded
      final math.Random rnd = _rnd(tick, i, 47);
      if (rnd.nextDouble() < 0.55) {
        _pick[i] = rnd.nextInt(nSym);
        any = true;
      }
    }
    final double split = _px(0.05 * _hLine * la);
    if (split != 0) {
      // RGB ghosts of the symbols go below all segments.
      for (int i = 0; i < segments; i++) {
        if (_pick[i] < 0) continue;
        _emitSymbol(i, _pick[i], split, _ghostCyan);
        _emitSymbol(i, _pick[i], -split, _ghostRed);
      }
    }
    int merged = -1;
    for (int i = 0; i < segments; i++) {
      if (_pick[i] < 0) {
        merged = _emitCalm(i, merged);
      } else {
        merged = -1;
        _emitSymbol(i, _pick[i], 0, _color);
      }
    }
    return any;
  }

  /// Symbol [k] centered in the cell of segment [i].
  void _emitSymbol(int i, int k, double dx, int color) {
    final Int32List sym = texture.symbols!;
    final int l = sym[k * 4], t = sym[k * 4 + 1];
    final int r = sym[k * 4 + 2], b = sym[k * 4 + 3];
    final int center = (texture.columns[i] + texture.columns[i + 1]) ~/ 2;
    final int left = center - (r - l) ~/ 2;
    _sprite(
      l.toDouble(),
      t.toDouble(),
      r.toDouble(),
      b.toDouble(),
      left / _dpr + _ox + dx,
      (t - texture.symbolsTop) / _dpr + _oy,
      color,
    );
  }

  /// Pixelate: in random segments a vertical slice turns into a mosaic and
  /// sometimes slides sideways.
  bool _pixelate(double la, int tick) {
    final int top = texture.pixelTop;
    if (la <= 0 || top < 0) {
      _emitAllCalm();
      return false;
    }
    final double h = _hLine;
    bool any = false;
    int merged = -1;
    for (int i = 0; i < segments; i++) {
      final math.Random rnd = _rnd(tick, i, 59);
      if (_isEmpty(i) || rnd.nextDouble() >= 0.45 * la) {
        merged = _emitCalm(i, merged);
        continue;
      }
      merged = -1;
      any = true;
      final int k = i * 4;
      final int l = _ink[k], t = _ink[k + 1], r = _ink[k + 2], b = _ink[k + 3];
      final int span = b - t;
      final int len = math.max(
        1,
        (span * (0.3 + 0.7 * rnd.nextDouble())).round(),
      );
      final int y0 = t + ((span - len) * rnd.nextDouble()).round();
      final int y1 = y0 + len;
      final double dx = rnd.nextDouble() < 0.4
          ? _px((rnd.nextDouble() - 0.5) * 0.2 * h * la)
          : 0.0;
      if (t < y0) {
        _put(
          l.toDouble(),
          t.toDouble(),
          r.toDouble(),
          y0.toDouble(),
          0,
          _color,
        );
      }
      // The mosaic spans the whole segment cell: blocks are wider than strokes.
      final int c0 = texture.columns[i], c1 = texture.columns[i + 1];
      final int px0 = texture.pixelLeft;
      _sprite(
        (c0 + px0).toDouble(),
        (y0 + top).toDouble(),
        (c1 + px0).toDouble(),
        (y1 + top).toDouble(),
        c0 / _dpr + _ox + dx,
        y0 / _dpr + _oy,
        _color,
      );
      if (y1 < b) {
        _put(
          l.toDouble(),
          y1.toDouble(),
          r.toDouble(),
          b.toDouble(),
          0,
          _color,
        );
      }
    }
    return any;
  }

  /// Color [argb] with its opacity multiplied by [k].
  static int _withAlpha(int argb, double k) {
    final int a = (((argb >> 24) & 0xFF) * k).round().clamp(0, 255);
    return (a << 24) | (argb & 0xFFFFFF);
  }

  void _setF(Float32List list, int k, double v) {
    final old = list[k];
    list[k] = v;
    if (list[k] != old) _dirty = true;
  }

  /// Random tear structure: only when the jerk or the mode changes.
  /// A block is shifted if its random number is above [threshold]:
  /// 0.7 — 30% of blocks, 0.4 — 60%.
  void _ensureRandom(int tick, bool coherent, double threshold) {
    if (tick == _rndTick &&
        coherent == _rndCoherent &&
        threshold == _rndThreshold) {
      return;
    }
    _rndTick = tick;
    _rndCoherent = coherent;
    _rndThreshold = threshold;
    if (coherent) {
      _randomRow(_line, tick * 7919, threshold);
      return;
    }
    for (int i = 0; i < segments; i++) {
      _randomRow(i, tick * 7919 + (i + 1) * 104729, threshold);
    }
  }

  void _randomRow(int s, int seed, double threshold) {
    final rnd = math.Random(seed);
    _activeRoll[s] = rnd.nextDouble();
    _splitR[s] = 0.3 + rnd.nextDouble();
    double shiftN = 0.0;
    int nextBreak = 0;
    final row = s * bands;
    for (int b = 0; b < _b1[s]; b++) {
      if (b >= nextBreak) {
        // Blocks of random height: 3..17 bands.
        nextBreak = b + 3 + rnd.nextInt(15);
        shiftN = rnd.nextDouble() > threshold ? rnd.nextDouble() - 0.5 : 0.0;
      }
      _shiftN[row + b] = shiftN;
    }
  }

  void _flatBands() {
    if (_bandsFlat) return;
    _bandAmp.fillRange(0, bands, 1.0);
    _bandsFlat = true;
  }

  /// Fills the effect strength per segment and per band. Returns coherent.
  bool _computeAmps(GlitchMode mode, double t, double time) {
    final n = segments;
    if (mode != GlitchMode.randomSegments) _segmentsTick = -1;

    switch (mode) {
      case GlitchMode.noise:
        _segmentAmp.fillRange(0, n, 1.0);
        _flatBands();
        return true;

      case GlitchMode.wave:
        const step = GlitchTiming.waveStep;
        final period = (n + 2) * step;
        _wave((t % period) / step - 1);
        _flatBands();
        return false;

      case GlitchMode.waveThenAll:
        const step = GlitchTiming.waveStep;
        final sweep = (n + 2) * step;
        final c =
            t % (sweep + GlitchTiming.allDuration + GlitchTiming.allPause);
        _flatBands();
        if (c < sweep) {
          _wave(c / step - 1);
          return false;
        }
        final all = c < sweep + GlitchTiming.allDuration;
        _segmentAmp.fillRange(0, n, all ? 1.0 : 0.0);
        return true;

      case GlitchMode.randomSegments:
        // Overall time: segment changes line up with jerks (no extra frames).
        final tick = (time * GlitchTiming.segmentsHz).floor();
        if (tick != _segmentsTick) {
          _segmentsTick = tick;
          for (int i = 0; i < n; i++) {
            final r = math.Random(tick * 131 + i * 7).nextDouble();
            _segmentAmp[i] = r < 0.3 ? 1.0 : 0.0;
          }
        }
        _flatBands();
        return false;

      case GlitchMode.roll:
        _segmentAmp.fillRange(0, n, 1.0);
        final center = _rollCenter(t);
        for (int b = 0; b < bands; b++) {
          _bandAmp[b] = (1 - (_bandY(b) - center).abs() / 0.2).clamp(0.0, 1.0);
        }
        _bandsFlat = false;
        return true;

      case GlitchMode.bursts:
        final on = (t % GlitchTiming.burstPeriod) < GlitchTiming.burstDuration;
        _segmentAmp.fillRange(0, n, on ? 1.0 : 0.0);
        _flatBands();
        return true;

      // Whole line.
      case GlitchMode.vhs:
      case GlitchMode.interlace:
      case GlitchMode.jitter:
      case GlitchMode.echo:
        _segmentAmp.fillRange(0, n, 1.0);
        _flatBands();
        return true;

      // Per segment.
      case GlitchMode.dropout:
      case GlitchMode.scramble:
      case GlitchMode.pixelate:
        _segmentAmp.fillRange(0, n, 1.0);
        _flatBands();
        return false;
    }
  }

  /// Center of the roll band: from -0.3 to 1.3 of the line height.
  static double _rollCenter(double t) {
    const dur = GlitchTiming.rollDuration;
    return (t % dur) / dur * 1.6 - 0.3;
  }

  /// Strength peak at [p] (in segments); covers ~2 neighbouring segments.
  void _wave(double p) {
    final rtl = texture.rtl;
    for (int i = 0; i < segments; i++) {
      final j = rtl ? segments - 1 - i : i;
      _segmentAmp[i] = (1 - (j - p).abs() / 1.2).clamp(0.0, 1.0);
    }
  }

  static double _untilNext(double t, double hz) =>
      ((t * hz).floor() + 1) / hz - t;

  /// In how many seconds the picture changes on its own: 0 — changes
  /// continuously, null — won't change until the inputs change.
  /// Call right after [update] with the same arguments.
  double? nextChange({
    required double time,
    required double phase,
    required double envelope,
    required bool loading,
    required GlitchMode mode,
  }) {
    if (!loading && envelope == 0) return null; // at rest
    if (_inkYMin > _inkYMax) return null; // nothing to draw (spaces)
    // Strength ramping up or fading: everything glitching right now changes.
    final ramping = envelope != (loading ? 1.0 : 0.0);
    if (ramping && _glitching) return 0;

    final jerk = _untilNext(time, GlitchTiming.jerkHz);
    const step = GlitchTiming.waveStep;
    final sweep = (segments + 2) * step;
    // Wave is past the last segment: nothing changes until the sweep ends.
    double waveNext(double c) => c / step - 1 >= segments + 0.2 ? sweep - c : 0;

    switch (mode) {
      case GlitchMode.noise:
        return jerk;

      case GlitchMode.randomSegments:
        // No segment glitches — wait for the next set of segments.
        return _glitching ? jerk : _untilNext(time, GlitchTiming.segmentsHz);

      case GlitchMode.wave:
        return waveNext(phase % sweep);

      case GlitchMode.waveThenAll:
        const all = GlitchTiming.allDuration;
        final cycle = sweep + all + GlitchTiming.allPause;
        final c = phase % cycle;
        if (c < sweep) return waveNext(c);
        if (c < sweep + all) return math.min(jerk, sweep + all - c);
        return cycle - c; // pause

      case GlitchMode.roll:
        const dur = GlitchTiming.rollDuration;
        final c = phase % dur;
        final center = _rollCenter(phase);
        // Band is above or below the segments — wait until it reaches them.
        final enter = _inkYMin - 0.2;
        final enterAt = (enter + 0.3) / 1.6 * dur;
        if (center <= enter) return enterAt - c;
        if (center >= _inkYMax + 0.2) return dur - c + math.max(0.0, enterAt);
        return 0;

      case GlitchMode.bursts:
        const period = GlitchTiming.burstPeriod;
        const burst = GlitchTiming.burstDuration;
        final c = phase % period;
        if (c < burst) return math.min(jerk, burst - c);
        return period - c; // pause

      case GlitchMode.vhs:
        return 0; // the wave flows continuously

      case GlitchMode.interlace:
      case GlitchMode.jitter:
      case GlitchMode.echo:
      case GlitchMode.dropout:
      case GlitchMode.scramble:
      case GlitchMode.pixelate:
        return jerk;
    }
  }

  void _shadeFor(double a) {
    _shadeA = a;
    final k = 1 - 0.3 * a;
    _shadeMain = _shade(_color, k);
    _shadeCyan = _shade(_ghostCyan, k);
    _shadeRed = _shade(_ghostRed, k);
  }

  static int _shade(int argb, double k) {
    final r = (((argb >> 16) & 0xFF) * k).round();
    final g = (((argb >> 8) & 0xFF) * k).round();
    final b = ((argb & 0xFF) * k).round();
    return (argb & 0xFF000000) | (r << 16) | (g << 8) | b;
  }

  void paint(Canvas canvas) {
    final n = _count;
    if (n == 0) return;
    canvas.drawRawAtlas(
      texture.image,
      Float32List.sublistView(_xf, 0, n * 4),
      Float32List.sublistView(_rects, 0, n * 4),
      Int32List.sublistView(_colors, 0, n),
      BlendMode.modulate,
      null,
      _paint,
    );
  }
}
