import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/foot_analysis.dart';
import '../services/pi_camera_api.dart';
import '../theme/app_theme.dart';

/// What the user chose on the result screen; returned to the scan screen.
enum RetakeAction {
  /// Clear the photos and capture again.
  retakeBoth,

  /// Keep the photos so only the one that went wrong is recaptured.
  keepPhotos,
}

class ResultScreen extends StatefulWidget {
  final PiCameraApi api;
  /// Optional backup photo (LED on − LED off).
  final FootPhoto? ledOff;
  final FootPhoto ledOn;
  final FootAnalysis initialResult;

  const ResultScreen({
    super.key,
    required this.api,
    this.ledOff,
    required this.ledOn,
    required this.initialResult,
  });

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  late FootAnalysis _result = widget.initialResult;
  bool _swapping = false;

  /// Re-runs the analysis with heel and toes swapped.
  Future<void> _swapAxis() async {
    setState(() => _swapping = true);
    try {
      final result = await widget.api.analyze(
        ledOff: widget.ledOff,
        ledOn: widget.ledOn,
        age: _result.age,
        flip: !_result.flip,
      );
      if (mounted) setState(() => _result = result);
    } on PiCameraException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _swapping = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('Footprint report')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 720;
            // The Pi swaps the photos back when they were in the wrong slots.
            final off = widget.ledOff;
            final FootPhoto lit;
            final FootPhoto? unlit;
            if (result.swapped && off != null) {
              lit = off;
              unlit = widget.ledOn;
            } else {
              lit = widget.ledOn;
              unlit = off;
            }
            final photoPanels = [
              _Panel(label: 'LED on', bytes: lit.bytes, dark: true),
              if (unlit != null)
                _Panel(label: 'LED off', bytes: unlit.bytes, dark: true),
            ];
            final footprintPanel = _Panel(
              label: 'Analysed footprint',
              bytes: result.footprintImage,
            );
            final panels = [...photoPanels, footprintPanel];
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                if (wide)
                  Row(
                    children: [
                      for (final (i, panel) in panels.indexed) ...[
                        if (i > 0) const SizedBox(width: 10),
                        Expanded(child: panel),
                      ],
                    ],
                  )
                else ...[
                  footprintPanel,
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      for (final (i, panel) in photoPanels.indexed) ...[
                        if (i > 0) const SizedBox(width: 10),
                        Expanded(child: panel),
                      ],
                      if (photoPanels.length == 1) const Spacer(),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                _Summary(result: result),
                const SizedBox(height: 14),
                _Details(result: result),
                const SizedBox(height: 14),
                _Zones(result: result),
                if (result.touchesEdge) ...[
                  const SizedBox(height: 12),
                  const _Note(
                    text:
                        'The footprint touches the edge of the photo, so part of the foot may be cut off. '
                        'Move the foot towards the middle of the glass and retake the photos.',
                    warning: true,
                  ),
                ],
                const SizedBox(height: 12),
                _Note(
                  text: result.toesExcluded
                      ? 'Only the sole is measured: the toes (grey) are cut off at the gap between the ball of the foot and the toes.'
                      : 'No toes were detected, so the whole footprint is measured.',
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      onPressed: () =>
                          Navigator.of(context).pop(RetakeAction.retakeBoth),
                      icon: const Icon(Icons.restart_alt_rounded),
                      label: const Text('Retake photos'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          Navigator.of(context).pop(RetakeAction.keepPhotos),
                      icon: const Icon(Icons.camera_alt_outlined),
                      label: const Text('Recapture one photo'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _swapping ? null : _swapAxis,
                      icon: _swapping
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.swap_vert_rounded),
                      label: const Text('Swap heel / toes'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text(
                      'Show zones on the LED-on photo',
                      style: TextStyle(
                        fontSize: 14,
                        color: AppColors.greenDark,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Image.memory(result.overlayImage),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'This automated result is a screening aid only. It does not replace a '
                  'diagnosis or advice from a healthcare professional.',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final String label;
  final Uint8List bytes;
  final bool dark;

  const _Panel({required this.label, required this.bytes, this.dark = false});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Text(
              label.toUpperCase(),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.muted,
                letterSpacing: 0.5,
              ),
            ),
          ),
          AspectRatio(
            aspectRatio: 4 / 3,
            child: ColoredBox(
              color: dark ? AppColors.preview : Colors.white,
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
          ),
        ],
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  final FootAnalysis result;

  const _Summary({required this.result});

  @override
  Widget build(BuildContext context) {
    final verdict = result.verdict;
    final color = AppColors.verdict(verdict?.code);
    final metric = Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Arch Index',
              style: TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            Text(
              result.archIndex.toStringAsFixed(3),
              key: const Key('arch-index'),
              style: const TextStyle(
                fontSize: 40,
                fontWeight: FontWeight.w800,
                letterSpacing: -1.5,
              ),
            ),
            Text(
              verdict == null
                  ? 'Age references start at 4 years.'
                  : 'Normal for age ${result.age}: '
                        '${verdict.normalLow.toStringAsFixed(3)} – ${verdict.normalHigh.toStringAsFixed(3)}',
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
    final assessment = Card(
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: color, width: 5)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Indicative assessment',
              style: TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Text(
              verdict?.label ?? 'No reference for this age',
              key: const Key('verdict'),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Age ${result.age}',
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 520
          ? IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: metric),
                  const SizedBox(width: 12),
                  Expanded(child: assessment),
                ],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [metric, const SizedBox(height: 12), assessment],
            ),
    );
  }
}

/// Assessment sentence, foot length L (K → J), how the footprint was found.
class _Details extends StatelessWidget {
  final FootAnalysis result;

  const _Details({required this.result});

  @override
  Widget build(BuildContext context) {
    final comment = result.verdict?.comment ?? '';
    final length = result.lengthPx;
    final third = result.thirdPx;
    final ledColor = result.ledColor;
    final mode = result.mode == FootprintMode.color
        ? 'Footprint = LED-coloured area of the LED-on photo (colour found automatically).'
        : 'Footprint = pixels lit by the LED (LED on − LED off): the LED colour alone '
              'could not be separated.';
    const style = TextStyle(color: AppColors.muted, fontSize: 13, height: 1.45);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'AI = B ÷ (A + B + C)',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            if (comment.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(comment, key: const Key('comment'), style: style),
            ],
            if (length != null && third != null) ...[
              const SizedBox(height: 8),
              Text(
                'Foot length L = K → J = ${length.toStringAsFixed(0)} px, split into 3 equal '
                'parts of ${third.toStringAsFixed(0)} px: A (heel), B (midfoot), C (forefoot).',
                key: const Key('length'),
                style: style,
              ),
            ],
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (ledColor != null) ...[
                  Container(
                    key: const Key('led-color'),
                    width: 12,
                    height: 12,
                    margin: const EdgeInsets.only(top: 3, right: 8),
                    decoration: BoxDecoration(
                      color: ledColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.line),
                    ),
                  ),
                ],
                Expanded(child: Text(mode, style: style)),
              ],
            ),
            if (result.swapped) ...[
              const SizedBox(height: 8),
              const Text(
                'The two photos were in the wrong slots and were swapped automatically.',
                key: Key('swapped'),
                style: style,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Zones extends StatelessWidget {
  final FootAnalysis result;

  const _Zones({required this.result});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: SizedBox(
                height: 12,
                child: Row(
                  children: [
                    for (final zone in result.zones)
                      Expanded(
                        flex: (zone.percent * 10).round().clamp(1, 1000),
                        child: ColoredBox(color: zone.color),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (final zone in result.zones)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: zone.color,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(_zoneLabel(zone))),
                    Text(
                      '${zone.percent.toStringAsFixed(1)}%',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  final bool warning;

  const _Note({required this.text, this.warning = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: warning ? AppColors.warnBg : AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: warning ? null : Border.all(color: AppColors.line),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: warning ? AppColors.warn : AppColors.muted,
          fontSize: 13,
          height: 1.4,
        ),
      ),
    );
  }
}

/// `A · Heel`, `B · Midfoot`, `C · Forefoot`.
String _zoneLabel(FootZone zone) {
  const letters = {'heel': 'A', 'midfoot': 'B', 'forefoot': 'C'};
  final letter = letters[zone.key];
  return letter == null ? zone.name : '$letter · ${zone.name}';
}
