# glitchy

Glitch effects for any Flutter widget and for text: tears, VHS, RGB ghosts,
scramble, pixelate and more.

[![Live demo](https://img.shields.io/badge/demo-live-ff6ad5)](https://jiltb.github.io/glitchy/)

**▶ Try it in the browser: https://jiltb.github.io/glitchy/**

- **Any widget**: wrap it in `GlitchEffect`.
- **Text by letters**: `GlitchText` knows where each letter is.
- **No shaders.** The picture is cut into sprites and drawn with one
  `drawRawAtlas` call.
- **Few frames.** Random jerks run 12 times a second, smooth modes at up to
  `maxFps` (24 by default). At rest or off screen no frames are requested.
- **Accessible.** The effect is off when the system asks to reduce motion.

## Usage

```dart
import 'package:glitchy/glitchy.dart';

final glitch = GlitchController(mode: GlitchMode.vhs);

GlitchEffect(
  controller: glitch,
  child: const ProfileCard(),
);

GlitchText(
  'LOADING',
  controller: glitch,
  style: const TextStyle(fontSize: 48, fontWeight: FontWeight.w900),
);

glitch.active.value = true;  // start
glitch.active.value = false; // calm down smoothly
glitch.pulse();              // a short glitch, e.g. on tap
glitch.mode.value = GlitchMode.pixelate;
```

One controller can drive any number of widgets. Call `glitch.dispose()` when
you are done. Without a controller the widget glitches all the time.

## Modes

A *segment* is a letter in `GlitchText` and a vertical column in
`GlitchEffect` (set their number with `segments`).

| Mode | Effect |
| --- | --- |
| `noise` | The whole picture tears at once |
| `wave` | The glitch runs across the segments |
| `waveThenAll` | A wave, then everything, then a pause |
| `randomSegments` | Random segments flare up |
| `roll` | A band rolls from top to bottom |
| `bursts` | Short bursts with pauses |
| `vhs` | The picture drifts along a sine wave |
| `interlace` | Even and odd lines move apart |
| `jitter` | The whole picture jerks |
| `echo` | Translucent copies trail behind |
| `dropout` | Segments vanish or lose color channels |
| `scramble` | Letters become random symbols; widget columns are shuffled |
| `pixelate` | Pieces turn into a mosaic |

## Limitations of `GlitchEffect`

- The child is captured once, when the glitch starts. Until it calms down,
  changes and animations inside the child are not visible. Taps still work.
- Platform views (maps, web views) can't be captured: such children are shown
  without the effect.
- Shadows and anything else painted outside the child's bounds disappear
  during the glitch. Add padding inside `GlitchEffect` to keep them.
- The glitch itself may go outside the bounds. Wrap it in `ClipRect` to
  prevent that.

`GlitchText` is single-line and shrinks to fit the available space.

## Demo

- Live: https://jiltb.github.io/glitchy/ (all modes, text and widgets)
- Source: [`example/lib/main.dart`](example/lib/main.dart)

## Releasing

1. Bump `version:` in `pubspec.yaml` and add a `CHANGELOG.md` entry.
2. Commit, then push a tag with the same version: `git tag v1.0.1 && git push origin main v1.0.1`.
3. The *Publish to pub.dev* workflow tests the package and publishes it.
