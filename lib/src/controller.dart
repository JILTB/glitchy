import 'dart:async';

import 'package:flutter/foundation.dart';

import 'mode.dart';

/// Settings of a glitch, shared by any number of [GlitchText] and
/// `GlitchEffect` widgets.
///
/// Every setting is a [ValueNotifier]: changing it repaints the glitch
/// without rebuilding any widget.
///
/// ```dart
/// final glitch = GlitchController(mode: GlitchMode.vhs);
/// ...
/// GlitchEffect(controller: glitch, child: const MyCard());
/// ...
/// glitch.active.value = true;  // start glitching
/// glitch.active.value = false; // calm down smoothly
/// glitch.pulse();              // a short glitch, e.g. on tap
/// ```
class GlitchController {
  /// Creates a controller. The glitch is at rest until [active] becomes
  /// true (or [pulse] is called).
  GlitchController({
    GlitchMode mode = GlitchMode.noise,
    bool active = false,
    double bandPx = 2,
  }) : mode = ValueNotifier(mode),
       active = ValueNotifier(active),
       bandPx = ValueNotifier(bandPx);

  /// What the glitch looks like.
  final ValueNotifier<GlitchMode> mode;

  /// true: glitching. false: calming down smoothly, then at rest. At rest
  /// nothing is animated and no frames are requested.
  final ValueNotifier<bool> active;

  /// Height of a tear band in physical (screen) pixels. Values below 1
  /// count as 1.
  final ValueNotifier<double> bandPx;

  Timer? _pulse;

  /// Glitches for [duration], then calms down.
  ///
  /// Setting [active] to false ends the pulse early. The pulse always ends
  /// with [active] = false, even if it was true before.
  void pulse([Duration duration = const Duration(milliseconds: 600)]) {
    _cancelPulse();
    active.value = true;
    active.addListener(_cancelPulse);
    _pulse = Timer(duration, () {
      _cancelPulse();
      active.value = false;
    });
  }

  void _cancelPulse() {
    if (_pulse == null) return;
    _pulse!.cancel();
    _pulse = null;
    active.removeListener(_cancelPulse);
  }

  /// Releases the notifiers and cancels a running [pulse]. Call it from
  /// the owner's `State.dispose`; widgets using the controller must not
  /// outlive it.
  void dispose() {
    _cancelPulse();
    mode.dispose();
    active.dispose();
    bandPx.dispose();
  }
}
