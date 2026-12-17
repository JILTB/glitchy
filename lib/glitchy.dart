/// Glitch effects for any widget and for text: tears, VHS, RGB split,
/// scramble, pixelate and more.
///
/// No shaders and no setState: the picture is cut into sprites and drawn
/// with a single `drawRawAtlas` call; frames are requested only when the
/// picture changes, and none at rest.
library;

export 'src/controller.dart' show GlitchController;
export 'src/glitch_effect.dart' show GlitchEffect;
export 'src/glitch_text.dart' show GlitchText;
export 'src/mode.dart' show GlitchMode;
