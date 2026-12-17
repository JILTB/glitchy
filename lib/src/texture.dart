import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// The picture the glitch is cut from, plus its segment boundaries.
///
/// For text the texture is white and the color is applied per sprite via
/// [BlendMode.modulate]. For a widget snapshot the texture has its own
/// colors and is drawn with white (no change); the RGB ghosts multiply it by
/// cyan and red. The ghosts lie under the main picture, so on an opaque widget
/// they only show at its edges and in the gaps.
class GlitchTexture {
  GlitchTexture({
    required this.image,
    required this.width,
    required this.height,
    required this.columns,
    required this.dpr,
    required this.origin,
    required this.lineTop,
    required this.lineHeight,
    required this.size,
    required this.amplitude,
    this.rtl = false,
    this.pixelLeft = 0,
    this.pixelTop = -1,
    this.symbolsTop = -1,
    this.symbols,
  });

  /// The picture in the top-left corner; next to it, when needed, copies for
  /// the pixelate and scramble modes.
  final ui.Image image;

  /// The picture with its margins, in texture pixels.
  final int width;
  final int height;

  /// Segment boundaries along X in texture pixels, left to right on screen:
  /// segment i occupies [columns[i], columns[i + 1]).
  final List<int> columns;

  /// Texture pixels per logical pixel.
  final double dpr;

  /// Top-left corner of the texture relative to the widget, in logical
  /// pixels. Negative when the picture has margins (italics, shadows and
  /// diacritics of text); they are painted outside the widget bounds.
  final Offset origin;

  /// The text line (for a widget: the whole picture) inside the texture: top
  /// and height, in texture pixels. Roll and VHS run along it.
  final int lineTop;
  final int lineHeight;

  /// Widget size in logical pixels (without margins).
  final Size size;

  /// Scale of the shifts in logical pixels: the strongest tear moves a band
  /// by about 0.6 × amplitude. For text: the line height.
  final double amplitude;

  /// Right-to-left: the wave and the decoding run right to left.
  final bool rtl;

  /// Mosaic copy of the picture (pixelate mode): its top-left corner in the
  /// texture; [pixelTop] is -1 if absent. Same layout as the picture, only
  /// in coarse blocks.
  final int pixelLeft;
  final int pixelTop;

  /// Where the scramble symbols live: row [symbolsTop] of the texture
  /// corresponds to row 0 of the picture; -1 if absent.
  final int symbolsTop;

  /// Scramble symbols: 4 numbers per symbol — left, top, right, bottom.
  final Int32List? symbols;

  /// Where each segment has non-transparent pixels, in texture pixels:
  /// 4 numbers per segment — left, top, right, bottom. null — not computed
  /// yet (see [scanInk]); then the whole segment cell is drawn.
  Int32List? ink;

  bool _disposed = false;
  bool get disposed => _disposed;

  int get segments => columns.length - 1;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }
}

/// Longest texture side: any phone GPU can handle it.
const maxTextureSide = 4096;

/// Headroom for rounding up.
const _limit = maxTextureSide - 4;

/// [line] shrunk [block] times with averaging. Stretched back without
/// smoothing it becomes a mosaic.
ui.Image _shrink(ui.Image line, int w, int h, int block) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    line,
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Rect.fromLTWH(0, 0, w / block, h / block),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    return picture.toImageSync((w / block).ceil(), (h / block).ceil());
  } finally {
    picture.dispose();
  }
}

/// Draws the mosaic made by [_shrink] into the [w] × [h] cell at [left],
/// [top].
void _drawMosaic(
  Canvas canvas,
  ui.Image small,
  int left,
  int top,
  int w,
  int h,
  int block,
) {
  canvas
    ..save()
    ..clipRect(
      Rect.fromLTWH(
        left.toDouble(),
        top.toDouble(),
        w.toDouble(),
        h.toDouble(),
      ),
    )
    ..drawImageRect(
      small,
      Rect.fromLTWH(0, 0, small.width.toDouble(), small.height.toDouble()),
      Rect.fromLTWH(
        left.toDouble(),
        top.toDouble(),
        (small.width * block).toDouble(),
        (small.height * block).toDouble(),
      ),
      Paint()..filterQuality = FilterQuality.none,
    )
    ..restore();
}

/// Finds the rectangle of non-transparent pixels of each segment and stores
/// it in [GlitchTexture.ink]. Reads the texture back from the GPU, so it is
/// asynchronous and runs once per texture.
Future<void> scanInk(GlitchTexture t) async {
  final data = await t.image.toByteData();
  if (data == null || t.disposed) return;
  // rawRgba with premultiplied alpha: a transparent pixel is exactly 0.
  final px = data.buffer.asUint32List(
    data.offsetInBytes,
    data.lengthInBytes ~/ 4,
  );
  final int stride = t.image.width; // copies may make the image wider
  final int h = t.height;
  final ink = Int32List(t.segments * 4);
  for (int i = 0; i < t.segments; i++) {
    final x0 = t.columns[i];
    final x1 = t.columns[i + 1];
    int left = x1, top = h, right = x0, bottom = 0;
    for (int y = 0; y < h; y++) {
      final row = y * stride;
      int x = x0;
      while (x < x1 && px[row + x] == 0) {
        x++;
      }
      if (x == x1) continue; // empty row
      if (top == h) top = y;
      bottom = y + 1;
      if (x < left) left = x;
      int r = x1 - 1;
      while (r >= right && px[row + r] == 0) {
        r--;
      }
      if (r >= right) right = r + 1;
    }
    if (top == h) left = right = top = bottom = x0; // empty segment
    ink
      ..[i * 4] = left
      ..[i * 4 + 1] = top
      ..[i * 4 + 2] = right
      ..[i * 4 + 3] = bottom;
  }
  t.ink = ink;
}

// ---------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------

/// White copy of the style: the color is applied later via modulate. If the
/// style has a foreground, color can't be set (assert), so we recolor the
/// paint.
TextStyle _whiteStyle(TextStyle style) {
  const white = Color(0xFFFFFFFF);
  final fg = style.foreground;
  if (fg == null) return style.copyWith(color: white);
  return style.copyWith(
    foreground: Paint()
      ..color = white
      ..style = fg.style
      ..strokeWidth = fg.strokeWidth
      ..strokeJoin = fg.strokeJoin
      ..strokeCap = fg.strokeCap
      ..strokeMiterLimit = fg.strokeMiterLimit,
  );
}

/// The laid-out line. Its size is needed before rendering: to fit into the
/// available space, the texture is drawn at the final scale right away.
TextPainter layoutGlitchText(
  String text,
  TextStyle style,
  TextScaler textScaler,
  TextDirection textDirection,
) {
  return TextPainter(
    text: TextSpan(text: text, style: _whiteStyle(style)),
    textDirection: textDirection,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();
}

/// Scale (at most 1) at which the line fits into [constraints].
double fitScale(TextPainter painter, BoxConstraints constraints) {
  double fit = 1.0;
  if (constraints.hasBoundedWidth && painter.width > constraints.maxWidth) {
    fit = constraints.maxWidth / painter.width;
  }
  if (constraints.hasBoundedHeight && painter.height > constraints.maxHeight) {
    fit = math.min(fit, constraints.maxHeight / painter.height);
  }
  return math.max(0, fit);
}

/// Symbols for the scramble mode.
const _scrambleSymbols = '!<>/[]{}=+*?#%&@';

/// Renders the line in white: [dpr] × [fit] texture pixels per logical font
/// pixel, i.e. texture pixel = screen pixel.
/// [pixels] and [symbols] add copies below the line for the pixelate and
/// scramble modes — only while those modes are on.
GlitchTexture renderTextTexture({
  required TextPainter painter,
  required String text,
  required TextStyle style,
  required double dpr,
  required double fit,
  required TextScaler textScaler,
  required TextDirection textDirection,
  bool pixels = false,
  bool symbols = false,
}) {
  // Margins: italic and bold glyphs stick out past the letter width,
  // diacritics past the line height, shadows in every direction. Empty
  // margins are not drawn (see scanInk).
  final fontSize = textScaler.scale(style.fontSize ?? 14);
  double shadow = 0.0;
  for (final s in style.shadows ?? const <Shadow>[]) {
    final reach =
        s.blurRadius * 2 + math.max(s.offset.dx.abs(), s.offset.dy.abs());
    shadow = math.max(shadow, reach);
  }
  final italic = style.fontStyle == FontStyle.italic;
  final padX = fontSize * (italic ? 0.25 : 0.1) + shadow;
  final padY = fontSize * 0.15 + shadow;

  // Scramble symbols — same style, one by one, so we know their bounds.
  final List<TextPainter> symbolPainters = [
    if (symbols)
      for (final String ch in _scrambleSymbols.characters)
        layoutGlitchText(ch, style, textScaler, TextDirection.ltr),
  ];
  double stripWidth = padX;
  for (final TextPainter sp in symbolPainters) {
    stripWidth += sp.width + padX;
  }

  try {
    // A texture too large for the GPU: render the text smaller instead.
    final int copies = 1 + (pixels ? 1 : 0) + (symbols ? 1 : 0);
    double scale = dpr * fit;
    final double longest =
        math.max(
          math.max(painter.width + 2 * padX, stripWidth),
          (painter.height + 2 * padY) * copies,
        ) *
        scale;
    if (longest > _limit) scale *= _limit / longest;

    final padXpx = (padX * scale).ceil();
    final padYpx = (padY * scale).ceil();
    final lineH = (painter.height * scale).ceil();
    final w = math.max(1, (painter.width * scale).ceil() + 2 * padXpx);
    final h = math.max(1, lineH + 2 * padYpx);

    // Letter (grapheme) boundaries by on-screen position: correct for RTL too.
    final lefts = <double>[];
    int offset = 0;
    for (final ch in text.characters) {
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + ch.length),
      );
      offset += ch.length;
      if (boxes.isEmpty) continue;
      double left = boxes.first.left;
      for (final box in boxes) {
        left = math.min(left, box.left);
      }
      lefts.add(left);
    }
    lefts.sort();
    final columns = <int>[0];
    for (int i = 1; i < lefts.length; i++) {
      final x = padXpx + (lefts[i] * scale).round();
      columns.add(x.clamp(columns.last, w));
    }
    columns.add(w);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..translate(padXpx.toDouble(), padYpx.toDouble())
      ..scale(scale);
    painter.paint(canvas, Offset.zero);
    final picture = recorder.endRecording();
    final ui.Image line;
    try {
      // Synchronous: no await and no races between keystrokes.
      line = picture.toImageSync(w, h);
    } finally {
      picture.dispose();
    }

    GlitchTexture make(
      ui.Image image, {
      int pixelTop = -1,
      int symbolsTop = -1,
      Int32List? rects,
    }) => GlitchTexture(
      image: image,
      width: w,
      height: h,
      columns: columns,
      dpr: dpr,
      origin: Offset(-padXpx / dpr, -padYpx / dpr),
      lineTop: padYpx,
      lineHeight: lineH,
      size: Size(painter.width * scale / dpr, painter.height * scale / dpr),
      amplitude: lineH / dpr,
      rtl: textDirection == TextDirection.rtl,
      pixelTop: pixelTop,
      symbolsTop: symbolsTop,
      symbols: rects,
    );
    if (!pixels && !symbols) return make(line);

    // Copies below the line: built once when the mode turns on, then free.
    int imageW = w;
    int imageH = h;
    int pixelTop = -1;
    int symbolsTop = -1;
    Int32List? rects;
    ui.Image? small;
    final int block = math.max(3, (lineH / 9).round());
    if (pixels) {
      pixelTop = imageH;
      imageH += h;
      small = _shrink(line, w, h, block);
    }
    if (symbols) {
      symbolsTop = imageH;
      imageH += h;
      rects = Int32List(symbolPainters.length * 4);
      int x = padXpx;
      for (int k = 0; k < symbolPainters.length; k++) {
        final int sw = (symbolPainters[k].width * scale).ceil();
        rects
          ..[k * 4] = x
          ..[k * 4 + 1] = symbolsTop
          ..[k * 4 + 2] = x + sw
          ..[k * 4 + 3] = symbolsTop + h;
        x += sw + padXpx;
      }
      imageW = math.max(imageW, x);
    }

    final ui.PictureRecorder recorder2 = ui.PictureRecorder();
    final Canvas all = Canvas(recorder2)..drawImage(line, Offset.zero, Paint());
    if (small != null) _drawMosaic(all, small, 0, pixelTop, w, h, block);
    for (int k = 0; k < symbolPainters.length; k++) {
      all
        ..save()
        ..translate(rects![k * 4].toDouble(), (symbolsTop + padYpx).toDouble())
        ..scale(scale);
      symbolPainters[k].paint(all, Offset.zero);
      all.restore();
    }
    final ui.Picture combined = recorder2.endRecording();
    try {
      return make(
        combined.toImageSync(imageW, imageH),
        pixelTop: pixelTop,
        symbolsTop: symbolsTop,
        rects: rects,
      );
    } finally {
      // The picture keeps its own references to these images.
      combined.dispose();
      line.dispose();
      small?.dispose();
    }
  } finally {
    for (final TextPainter sp in symbolPainters) {
      sp.dispose();
    }
  }
}

// ---------------------------------------------------------------------------
// Widget snapshot
// ---------------------------------------------------------------------------

/// Texture pixels per logical pixel for a snapshot of a [size] widget: the
/// screen's [dpr], unless the snapshot and its mosaic copy (placed along the
/// shorter side) would not fit into a texture.
double snapshotRatio(Size size, double dpr) {
  final double longest = math.max(size.width, size.height);
  final double shortest = math.min(size.width, size.height);
  double ratio = dpr;
  if (longest * ratio > _limit) ratio = _limit / longest;
  if (2 * shortest * ratio > _limit) ratio = _limit / (2 * shortest);
  return ratio;
}

/// Texture from a widget snapshot. Takes ownership of [image].
///
/// The snapshot is cut into [segments] columns of equal width. [pixels] adds
/// a mosaic copy next to it (pixelate mode); [shuffle] makes the columns the
/// scramble "symbols", so scramble shuffles them.
GlitchTexture imageTexture({
  required ui.Image image,
  required double pixelRatio,
  required int segments,
  required double amplitude,
  bool rtl = false,
  bool pixels = false,
  bool shuffle = false,
}) {
  final int w = image.width;
  final int h = image.height;
  final int n = segments.clamp(1, math.max(1, w));
  final columns = <int>[for (int i = 0; i <= n; i++) (w * i / n).round()];

  Int32List? rects;
  if (shuffle) {
    rects = Int32List(n * 4);
    for (int k = 0; k < n; k++) {
      rects
        ..[k * 4] = columns[k]
        ..[k * 4 + 1] = 0
        ..[k * 4 + 2] = columns[k + 1]
        ..[k * 4 + 3] = h;
    }
  }

  GlitchTexture make(ui.Image img, {int pixelLeft = 0, int pixelTop = -1}) =>
      GlitchTexture(
        image: img,
        width: w,
        height: h,
        columns: columns,
        dpr: pixelRatio,
        origin: Offset.zero,
        lineTop: 0,
        lineHeight: h,
        size: Size(w / pixelRatio, h / pixelRatio),
        amplitude: amplitude,
        rtl: rtl,
        pixelLeft: pixelLeft,
        pixelTop: pixelTop,
        symbolsTop: shuffle ? 0 : -1,
        symbols: rects,
      );
  if (!pixels) return make(image);

  // Mosaic copy along the shorter side, so the texture stays small.
  final bool below = h <= w;
  final int pixelLeft = below ? 0 : w;
  final int pixelTop = below ? h : 0;
  final int block = math.max(3, (amplitude * pixelRatio / 9).round());
  final ui.Image small = _shrink(image, w, h, block);
  final recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder)
    ..drawImage(image, Offset.zero, Paint());
  _drawMosaic(canvas, small, pixelLeft, pixelTop, w, h, block);
  final picture = recorder.endRecording();
  try {
    return make(
      picture.toImageSync(below ? w : 2 * w, below ? 2 * h : h),
      pixelLeft: pixelLeft,
      pixelTop: pixelTop,
    );
  } finally {
    picture.dispose();
    image.dispose();
    small.dispose();
  }
}
