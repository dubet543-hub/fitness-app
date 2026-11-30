import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../models/motion_lab_models.dart';

/// Interpretation-state badge + expandable technical details for one
/// [Finding] — the terminology/evidence layer from the Motion Lab
/// scientific-accuracy upgrade. Shared by the live post-capture review
/// screen (posture_screen.dart) and the saved-history detail screen
/// (motion_lab_history_screen.dart) so both present a Finding identically.
class FindingCard extends StatefulWidget {
  final Finding finding;
  const FindingCard({super.key, required this.finding});

  @override
  State<FindingCard> createState() => _FindingCardState();
}

class _FindingCardState extends State<FindingCard> {
  bool _expanded = false;

  static (Color, String) _stateStyle(FindingInterpretation s) => switch (s) {
        FindingInterpretation.withinReference => (kSuccess, 'Within reference range'),
        FindingInterpretation.possibleDeviation => (kWarn, 'Possible deviation'),
        FindingInterpretation.reviewSuggested => (kWarn, 'Review suggested'),
        FindingInterpretation.inconclusive => (kTextMuted, 'Inconclusive'),
        FindingInterpretation.unavailable => (kTextMuted, 'Measurement unavailable'),
      };

  @override
  Widget build(BuildContext context) {
    final f = widget.finding;
    final (color, stateLabel) = _stateStyle(f.interpretationState);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(kRadiusSm),
        border: Border.all(color: kBorder, width: 0.6),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(kRadiusSm),
        onTap: () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(f.label, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: kTextPrimary)),
                  ),
                  if (f.value != null)
                    Text('${f.value!.toStringAsFixed(1)}${f.unit.isEmpty ? '' : f.unit == 'deg' ? '°' : ' ${f.unit}'}',
                        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: kTextPrimary)),
                  const SizedBox(width: 6),
                  Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: kTextMuted),
                ],
              ),
              const SizedBox(height: 4),
              Text(stateLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color)),
              const SizedBox(height: 4),
              Text(f.interpretationText, style: const TextStyle(fontSize: 13, color: kTextSecondary, height: 1.35)),
              if (_expanded) ...[
                const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Divider(height: 0.6, color: kBorder)),
                _techRow('Formula', f.formula.isEmpty ? '—' : f.formula),
                if (f.landmarksUsed.isNotEmpty) _techRow('Landmarks used', f.landmarksUsed.join(', ')),
                _techRow('Confidence', f.confidence.name),
                if (f.referenceSource.isNotEmpty) _techRow('Reference', f.referenceSource),
                if (f.limitations.isNotEmpty) _techRow('Limitations', f.limitations),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _techRow(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(), style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: kTextMuted)),
            const SizedBox(height: 2),
            Text(value, style: const TextStyle(fontSize: 12.5, color: kTextSecondary, height: 1.4)),
          ],
        ),
      );
}

/// A compact summary row: how many findings fell into each interpretation
/// state. Never a single invented "overall score" — just a tally of the
/// already-computed states, same convention _PostureSummaryHeader already
/// used for the legacy results array.
class FindingsSummaryTally extends StatelessWidget {
  final List<Finding> findings;
  const FindingsSummaryTally({super.key, required this.findings});

  @override
  Widget build(BuildContext context) {
    if (findings.isEmpty) return const SizedBox.shrink();
    int count(FindingInterpretation s) => findings.where((f) => f.interpretationState == s).length;
    final within = count(FindingInterpretation.withinReference);
    final deviation = count(FindingInterpretation.possibleDeviation) + count(FindingInterpretation.reviewSuggested);
    final unavailable = count(FindingInterpretation.unavailable) + count(FindingInterpretation.inconclusive);
    return Wrap(spacing: 14, runSpacing: 6, children: [
      if (within > 0) _tally(kSuccess, within, 'within reference'),
      if (deviation > 0) _tally(kWarn, deviation, 'to review'),
      if (unavailable > 0) _tally(kTextMuted, unavailable, 'unavailable'),
    ]);
  }

  Widget _tally(Color color, int n, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text('$n $label', style: const TextStyle(fontSize: 12.5, color: kTextSecondary)),
      ]);
}
