import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'atlas.dart';
import 'controller.dart';

/// Frame scheduling shared by the glitch widgets.
///
/// How it spares the phone:
/// - a frame is drawn only when the picture changes: random jerks 12 times a
///   second, smooth modes (wave, roll, ramp-up, fade-out) no more often than
///   maxFps; no frames at all during pauses and at rest;
/// - "Reduce motion" in the accessibility settings turns the glitch off;
/// - an invisible widget (Offstage, scrolled out of a list, under an opaque
///   route, TickerMode off, app in background) requests no frames.
abstract class GlitchState<T extends StatefulWidget> extends State<T>
    with SingleTickerProviderStateMixin<T> {
  // The ticker doesn't spin all the time: one frame, then stop; a timer
  // wakes it for the next one. A Ticker rather than a bare scheduleFrame, to
  // respect TickerMode.
  late final Ticker _ticker = createTicker(_onTick);
  final GlitchClock clock = GlitchClock();
  Timer? _wake;
  Duration? _lastFrame;

  // Visibility: how many repaints were requested and up to which one was
  // painted. Not painted means the widget isn't visible; we sleep until the
  // next paint.
  int _shown = 0;
  int _painted = 0;
  bool _hidden = false;

  /// "Reduce motion" in the accessibility settings.
  bool _reduceMotion = false;

  GlitchController? _own;
  late GlitchController _controller;

  /// The controller given to the widget, or null.
  GlitchController? controllerOf(T widget);

  /// Frame rate cap for the smooth modes.
  double maxFpsOf(T widget);

  /// The current atlas, or null if there is nothing to animate yet.
  GlitchAtlas? get atlas;

  /// The atlas changed: repaint (no rebuild).
  void repaint();

  /// Glitch is wanted but there is no atlas yet.
  void needAtlas() {}

  /// The effect calmed down completely and no more frames are coming.
  void didRest() {}

  /// The mode changed.
  void didChangeMode() {}

  GlitchController get controller => _controller;

  /// Whether we glitch: active, and the user hasn't asked to reduce motion.
  bool get active => _controller.active.value && !_reduceMotion;

  /// Glitching or still calming down.
  bool get glitching => active || clock.envelope > 0;

  @override
  void initState() {
    super.initState();
    _controller =
        controllerOf(widget) ?? (_own = GlitchController(active: true));
    clock.envelope = _controller.active.value ? 1 : 0;
    _subscribe(_controller);
  }

  void _subscribe(GlitchController c) {
    c.active.addListener(_onActiveChanged);
    c.mode.addListener(_onModeChanged);
  }

  void _unsubscribe(GlitchController c) {
    c.active.removeListener(_onActiveChanged);
    c.mode.removeListener(_onModeChanged);
  }

  @override
  void didUpdateWidget(T oldWidget) {
    super.didUpdateWidget(oldWidget);
    final T old = oldWidget;
    final GlitchController? given = controllerOf(widget);
    if (given != controllerOf(old) && (given ?? _own) != _controller) {
      _unsubscribe(_controller);
      if (given != null) {
        _own?.dispose();
        _own = null;
      }
      _controller = given ?? (_own = GlitchController(active: true));
      _subscribe(_controller);
      _onActiveChanged();
      didChangeMode();
    }
    if (maxFpsOf(old) != maxFpsOf(widget)) kick();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce == _reduceMotion) return;
    _reduceMotion = reduce;
    // Calm right away: a fade-out is motion too.
    if (reduce) clock.envelope = 0;
    _onActiveChanged();
  }

  void _onActiveChanged() {
    if (active && clock.envelope == 0) {
      clock.phase = 0; // restart the mode cycle
    }
    kick();
  }

  void _onModeChanged() {
    clock.phase = 0;
    didChangeMode();
    kick();
  }

  /// Recompute the picture on the next frame.
  void kick() {
    _wake?.cancel();
    _wake = null;
    if (_hidden || _ticker.isActive) return;
    if (atlas == null) {
      if (glitching) needAtlas();
      return;
    }
    _ticker.start();
  }

  /// A new atlas: computes its picture for this very frame and starts the
  /// animation if needed. [deferKick]: called from paint, start after it.
  void atlasReady(GlitchAtlas atlas, {bool deferKick = false}) {
    atlas.update(
      time: clock.time,
      phase: clock.phase,
      envelope: clock.envelope,
      mode: _controller.mode.value,
    );
    _shown++; // new picture → repaint
    if (!glitching) return;
    if (!deferKick) {
      kick();
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) kick();
    });
  }

  void _onTick(Duration _) {
    _ticker.stop(); // one frame; the next one comes from the timer
    final atlas = this.atlas;
    if (atlas == null) {
      _lastFrame = null;
      return;
    }
    if (_painted != _shown) {
      // The previous frame was never painted: the widget isn't visible.
      // Sleep until the next paint.
      _hidden = true;
      _lastFrame = null;
      return;
    }

    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    final last = _lastFrame;
    _lastFrame = now;
    final bool loading = active;
    final mode = _controller.mode.value;
    clock.advance(
      last == null ? 0 : (now - last).inMicroseconds / 1e6,
      loading: loading,
    );
    final changed = atlas.update(
      time: clock.time,
      phase: clock.phase,
      envelope: clock.envelope,
      mode: mode,
    );
    if (changed) {
      _shown++;
      repaint();
    }

    final delay = GlitchClock.wakeDelay(
      atlas.nextChange(
        time: clock.time,
        phase: clock.phase,
        envelope: clock.envelope,
        loading: loading,
        mode: mode,
      ),
      maxFpsOf(widget),
    );
    if (delay == null) {
      _lastFrame = null; // at rest: no timers, no frames
      if (!glitching) didRest();
      return;
    }
    _wake = Timer(Duration(microseconds: (delay * 1e6).round()), kick);
  }

  /// Call after every paint of the glitch (or of what replaces it).
  void painted() {
    _painted = _shown;
    if (!_hidden) return;
    _hidden = false;
    // Visible again: resume after the frame (not from paint itself).
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) kick();
    });
  }

  @override
  void dispose() {
    _wake?.cancel();
    _unsubscribe(_controller);
    _own?.dispose();
    _ticker.dispose();
    super.dispose();
  }
}
