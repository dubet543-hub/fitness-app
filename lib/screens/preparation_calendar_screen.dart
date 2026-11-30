import 'dart:math';
import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../api_service.dart';
import '../models/preparation_calendar_entry.dart';
import '../services/preparation_calendar.dart';
import 'calorie_prep_history_screen.dart';

/// Two independent calculators (Days Format / T20 Format), switched with a
/// toggle — each format's current/start/end dates and selected week are
/// kept in SEPARATE state (_FormatState), so switching the toggle never
/// mixes or loses the other format's in-progress inputs. Live recalculation
/// is purely client-side (preparation_calendar.dart); a new, timestamped,
/// immutable history record for the ACTIVE format is created only on an
/// explicit Save tap.
class PreparationCalendarScreen extends StatefulWidget {
  const PreparationCalendarScreen({super.key});

  @override
  State<PreparationCalendarScreen> createState() => _PreparationCalendarScreenState();
}

class _FormatState {
  DateTime currentDate = DateTime.now();
  DateTime? tournamentStart;
  DateTime? tournamentEnd;
  int week = 1;
}

class _PreparationCalendarScreenState extends State<PreparationCalendarScreen> {
  PrepFormat _format = PrepFormat.days;
  final _byFormat = { PrepFormat.days: _FormatState(), PrepFormat.t20: _FormatState() };

  bool _loading = true;
  String? _error;
  bool _saving = false;
  PreparationCalendarEntry? _latestDays;
  PreparationCalendarEntry? _latestT20;

  _FormatState get _state => _byFormat[_format]!;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.days, limit: 1),
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.t20, limit: 1),
      ]);
      if (!mounted) return;
      final days = results[0].firstOrNull;
      final t20 = results[1].firstOrNull;
      setState(() {
        _latestDays = days;
        _latestT20 = t20;
        if (days != null) _applyLatest(PrepFormat.days, days);
        if (t20 != null) _applyLatest(PrepFormat.t20, t20);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Could not load your saved history: $e'; });
    }
  }

  void _applyLatest(PrepFormat format, PreparationCalendarEntry e) {
    final s = _byFormat[format]!;
    s.tournamentStart = e.tournamentStart;
    s.tournamentEnd = e.tournamentEnd;
    s.week = e.week;
    // currentDate intentionally stays "today" (its own default) rather than
    // the saved snapshot's — re-opening the calculator should measure from
    // now, not re-show a stale "days ago" current date.
  }

  double? get _weeks {
    final start = _state.tournamentStart;
    if (start == null) return null;
    return weeksForPreparation(_state.currentDate, start);
  }

  String? get _protocol {
    final w = _weeks;
    return w == null ? null : protocolFor(w);
  }

  PrepTableRow? get _row => rowForWeek(_format, _state.week);

  bool get _endBeforeStart {
    final start = _state.tournamentStart;
    final end = _state.tournamentEnd;
    return start != null && end != null && end.isBefore(start);
  }

  Future<void> _pickDate(DateTime initial, ValueChanged<DateTime> onPicked) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(initial.year - 3),
      lastDate: DateTime(initial.year + 3),
    );
    if (picked != null) setState(() => onPicked(picked));
  }

  Future<void> _save() async {
    final start = _state.tournamentStart;
    if (start == null) {
      setState(() => _error = 'Tournament start date is required');
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      final now = DateTime.now();
      final saved = await ApiService.createPreparationCalendarEntry(
        format: _format,
        currentDate: _state.currentDate,
        tournamentStart: start,
        tournamentEnd: _state.tournamentEnd,
        week: _state.week,
        savedAt: now,
        idempotencyKey: _newIdempotencyKey(),
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (_format == PrepFormat.days) {
          _latestDays = saved;
        } else {
          _latestT20 = saved;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved')));
    } catch (e) {
      if (!mounted) return;
      setState(() { _saving = false; _error = 'Could not save: $e'; });
    }
  }

  static final _rng = Random.secure();
  String _newIdempotencyKey() {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final rand = _rng.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return 'pc-$ts-$rand';
  }

  @override
  Widget build(BuildContext context) {
    final latest = _format == PrepFormat.days ? _latestDays : _latestT20;
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text('Preparation Calendar'),
        actions: [
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history_rounded),
            onPressed: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => const CaloriePrepHistoryScreen(initialFilter: HistoryFilter.preparation),
            )),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : ListView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(kGutter, 8, kGutter, 40),
                children: [
                  _formatToggle(),
                  const SizedBox(height: 16),
                  _dateRow('Current date', _state.currentDate, (d) => _state.currentDate = d),
                  const SizedBox(height: 10),
                  _dateRow('Tournament start date', _state.tournamentStart, (d) => _state.tournamentStart = d, placeholder: 'Select start date'),
                  const SizedBox(height: 10),
                  _dateRow('Tournament end date', _state.tournamentEnd, (d) => _state.tournamentEnd = d, placeholder: 'Select end date (optional)'),
                  if (_endBeforeStart) ...[
                    const SizedBox(height: 10),
                    _warningBanner('Tournament end date is before the start date.'),
                  ],
                  const SizedBox(height: 10),
                  _weekDropdown(),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    _errorBanner(_error!),
                  ],
                  const SizedBox(height: 20),
                  if (_weeks != null && _protocol != null) _protocolBanner(_weeks!, _protocol!),
                  const SizedBox(height: 16),
                  if (_row != null) _rowCard(_row!),
                  const SizedBox(height: 20),
                  const Text('Competition & Post-Competition', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kTextPrimary)),
                  const SizedBox(height: 8),
                  ...competitionRows(_format).map((r) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _rowCard(r, compact: true),
                      )),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Save'),
                    ),
                  ),
                  if (latest != null) ...[
                    const SizedBox(height: 10),
                    Center(
                      child: Text('Last saved ${_fmtDate(latest.savedAt)}', style: const TextStyle(fontSize: 12.5, color: kTextSecondary)),
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _formatToggle() {
    return Container(
      decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
      padding: const EdgeInsets.all(4),
      child: Row(
        children: PrepFormat.values.map((f) {
          final selected = f == _format;
          return Expanded(
            child: GestureDetector(
              onTap: () { hapticSelect(); setState(() => _format = f); },
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: selected ? kAccent : Colors.transparent,
                  borderRadius: BorderRadius.circular(kRadiusSm - 2),
                ),
                child: Text(
                  f == PrepFormat.days ? 'Days Format' : 'T20 Format',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: selected ? kOnAccent : kTextSecondary),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _dateRow(String label, DateTime? value, ValueChanged<DateTime> onPicked, {String placeholder = 'Select a date'}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSecondary)),
        const SizedBox(height: 6),
        InkWell(
          borderRadius: BorderRadius.circular(kRadiusSm),
          onTap: () => _pickDate(value ?? DateTime.now(), onPicked),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
            child: Row(
              children: [
                const Icon(Icons.calendar_month_rounded, size: 18, color: kTextSecondary),
                const SizedBox(width: 10),
                Text(
                  value == null ? placeholder : _fmtDate(value),
                  style: TextStyle(fontSize: 15, color: value == null ? kTextMuted : kTextPrimary),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _weekDropdown() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Week', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSecondary)),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: _state.week,
              isExpanded: true,
              dropdownColor: kCard,
              style: const TextStyle(color: kTextPrimary, fontSize: 15),
              items: List.generate(12, (i) => i + 1)
                  .map((w) => DropdownMenuItem(value: w, child: Text('Wk $w')))
                  .toList(),
              onChanged: (v) => setState(() => _state.week = v ?? 1),
            ),
          ),
        ),
      ],
    );
  }

  Widget _protocolBanner(double weeks, String protocol) {
    final color = switch (protocol) {
      'Tapering & Priming Protocol' => kWarn,
      'Pre Competition Phase' => kInfo,
      _ => kSuccess,
    };
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: kBorder, width: 0.6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Expanded(child: Text(protocol, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: kTextPrimary))),
          ]),
          const SizedBox(height: 8),
          Text('${weeks.toStringAsFixed(2)} weeks for preparation', style: const TextStyle(fontSize: 14, color: kTextSecondary)),
        ],
      ),
    );
  }

  Widget _rowCard(PrepTableRow row, {bool compact = false}) {
    return Container(
      padding: EdgeInsets.all(compact ? 14 : 18),
      decoration: BoxDecoration(color: kCardAlt, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: kBorder, width: 0.6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(row.phase, style: TextStyle(fontSize: compact ? 14 : 16, fontWeight: FontWeight.w700, color: kTextPrimary)),
          const SizedBox(height: 8),
          _kv('Volume', row.volume),
          const SizedBox(height: 4),
          _kv('Gym Intensity', row.gymIntensity),
          const SizedBox(height: 8),
          Text(row.focus, style: const TextStyle(fontSize: 13, color: kTextSecondary, height: 1.4)),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 100, child: Text(k, style: const TextStyle(fontSize: 12.5, color: kTextMuted))),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextPrimary))),
        ],
      );

  Widget _errorBanner(String message) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.error_outline_rounded, color: kDanger, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: const TextStyle(color: kTextSecondary, fontSize: 14, height: 1.4))),
        ]),
      );

  Widget _warningBanner(String message) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kWarn, width: 0.6)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.warning_amber_rounded, color: kWarn, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: const TextStyle(color: kTextSecondary, fontSize: 14, height: 1.4))),
        ]),
      );

  String _fmtDate(DateTime d) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }
}

extension _FirstOrNull<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
