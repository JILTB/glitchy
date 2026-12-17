import 'dart:async';

import 'package:flutter/material.dart';
import 'package:glitchy/glitchy.dart';

void main() => runApp(const GlitchDemoApp());

class GlitchDemoApp extends StatelessWidget {
  const GlitchDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      home: const GlitchDemoPage(),
    );
  }
}

class GlitchDemoPage extends StatefulWidget {
  const GlitchDemoPage({super.key});

  @override
  State<GlitchDemoPage> createState() => _GlitchDemoPageState();
}

class _GlitchDemoPageState extends State<GlitchDemoPage> {
  static const _loadDuration = Duration(seconds: 3);
  static const _palette = [
    Color(0xFFFFFFFF),
    Color(0xFF7CF7FF),
    Color(0xFFFFE066),
    Color(0xFFFF6AD5),
  ];
  static const _labels = {
    GlitchMode.noise: 'Noise',
    GlitchMode.wave: 'Wave',
    GlitchMode.waveThenAll: 'Wave → all',
    GlitchMode.randomSegments: 'Random',
    GlitchMode.roll: 'Roll',
    GlitchMode.bursts: 'Bursts',
    GlitchMode.vhs: 'VHS',
    GlitchMode.interlace: 'Interlace',
    GlitchMode.jitter: 'Jitter',
    GlitchMode.echo: 'Echo',
    GlitchMode.dropout: 'Dropout',
    GlitchMode.scramble: 'Scramble',
    GlitchMode.pixelate: 'Pixelate',
  };

  /// One controller drives every glitch on the screen.
  final _glitch = GlitchController(active: true);
  final _text = ValueNotifier<String>('LOADING');
  final _color = ValueNotifier<Color>(_palette.first);
  final _simLoading = ValueNotifier<bool>(false);
  final _hold = ValueNotifier<bool>(false);
  late final _textController = TextEditingController(text: _text.value);
  late final _loadingInputs = Listenable.merge([_simLoading, _hold]);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _loadingInputs.addListener(_syncActive);
    _simulateLoad(); // glitch right at startup
  }

  void _syncActive() => _glitch.active.value = _simLoading.value || _hold.value;

  void _simulateLoad() {
    _timer?.cancel();
    _simLoading.value = true;
    _timer = Timer(_loadDuration, () => _simLoading.value = false);
  }

  void _selectMode(GlitchMode mode) {
    _glitch.mode.value = mode;
    if (!_hold.value) _simulateLoad(); // show the mode right away
  }

  @override
  void dispose() {
    _timer?.cancel();
    _loadingInputs.removeListener(_syncActive);
    _simLoading.dispose();
    _hold.dispose();
    _text.dispose();
    _color.dispose();
    _textController.dispose();
    _glitch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B10),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  // Text, cut into letters.
                  Center(
                    child: ListenableBuilder(
                      listenable: Listenable.merge([_text, _color]),
                      builder: (context, _) => GlitchText(
                        _text.value,
                        controller: _glitch,
                        style: TextStyle(
                          fontSize: 56,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 4,
                          color: _color.value,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                  // Any widget.
                  GlitchEffect(
                    controller: _glitch,
                    child: const _ProfileCard(),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      GlitchEffect(
                        controller: _glitch,
                        child: const FlutterLogo(size: 72),
                      ),
                      GlitchEffect(
                        controller: _glitch,
                        child: FilledButton.icon(
                          onPressed: _simulateLoad,
                          icon: const Icon(Icons.bolt),
                          label: const Text('Glitch'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            _controls(),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<GlitchMode>(
            valueListenable: _glitch.mode,
            builder: (context, mode, _) => Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.center,
              children: [
                for (final m in GlitchMode.values)
                  ChoiceChip(
                    label: Text(_labels[m]!),
                    selected: m == mode,
                    onSelected: (_) => _selectMode(m),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _textController,
            maxLength: 24,
            decoration: const InputDecoration(
              labelText: 'Text',
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => _text.value = v,
          ),
          Row(
            children: [
              FilledButton(
                onPressed: _simulateLoad,
                child: const Text('Glitch'),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Always',
                  textAlign: TextAlign.end,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _hold,
                builder: (context, hold, _) =>
                    Switch(value: hold, onChanged: (v) => _hold.value = v),
              ),
            ],
          ),
          ValueListenableBuilder<double>(
            valueListenable: _glitch.bandPx,
            builder: (context, bandPx, _) => Row(
              children: [
                Text('Band: ${bandPx.toInt()} px'),
                Expanded(
                  child: Slider(
                    value: bandPx,
                    min: 1,
                    max: 8,
                    divisions: 7,
                    onChanged: (v) => _glitch.bandPx.value = v,
                  ),
                ),
              ],
            ),
          ),
          ValueListenableBuilder<Color>(
            valueListenable: _color,
            builder: (context, selected, _) => Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final c in _palette)
                  GestureDetector(
                    onTap: () => _color.value = c,
                    child: Container(
                      margin: const EdgeInsets.all(6),
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: c == selected
                              ? Colors.blueAccent
                              : Colors.transparent,
                          width: 3,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard();

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFF1C1C28),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [Color(0xFFFF6AD5), Color(0xFF7CF7FF)],
                ),
              ),
              child: const Icon(Icons.person, size: 32),
            ),
            const SizedBox(width: 16),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Any widget',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 4),
                  Text('Wrap it in GlitchEffect and it glitches too.'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
