/// Glitch effect modes.
///
/// Some modes work per *segment*. In [GlitchText] a segment is a letter
/// (grapheme). In `GlitchEffect` it is a vertical column of the child: the
/// child is cut into columns of equal width.
enum GlitchMode {
  /// The whole picture tears at once.
  noise,

  /// The glitch runs across the segments in reading order, in a loop.
  wave,

  /// A wave across the segments, then all of them together, then a pause.
  waveThenAll,

  /// Random segments flare up independently.
  randomSegments,

  /// A horizontal band rolls from top to bottom (VHS).
  roll,

  /// Short strong bursts with pauses.
  bursts,

  /// VHS tracking error: the picture drifts along a sine wave, with RGB
  /// ghosts.
  vhs,

  /// Interlacing: in random blocks even and odd bands move apart.
  interlace,

  /// The whole picture jerks along X and Y with an RGB split.
  jitter,

  /// Translucent copies trail behind the picture.
  echo,

  /// Segments flicker: they vanish or only the cyan / red channel remains.
  dropout,

  /// Text: letters are replaced with random symbols and decode in reading
  /// order while the effect fades out. Other widgets: columns are shuffled.
  scramble,

  /// Pieces of the picture turn into a coarse mosaic (compression
  /// artifacts).
  pixelate,
}

/// Mode timings, in seconds. Shared by the animation and the frame schedule.
abstract final class GlitchTiming {
  /// How many times a second the randomness changes: jerks, not jitter.
  static const jerkHz = 12.0;

  /// randomSegments: how often the set of glitching segments changes.
  static const segmentsHz = 6.0;

  /// wave, waveThenAll: seconds per segment.
  static const waveStep = 0.09;

  /// waveThenAll: all segments together, then a pause.
  static const allDuration = 0.9;
  static const allPause = 0.35;

  /// roll: the band passes over the picture from top to bottom.
  static const rollDuration = 1.2;

  /// bursts: a burst at the start of every period.
  static const burstPeriod = 1.4;
  static const burstDuration = 0.3;

  /// vhs: period of the tracking wave.
  static const vhsPeriod = 1.6;
}
