// Dashboard → History — combined, filterable history for the Calorie
// Calculator and the Preparation Calendar (both formats). Parallels
// motion_lab_history_screen.dart's MotionLabHistoryScreen/
// MotionLabHistoryDetailScreen pattern: a list of saved snapshots, newest
// first, each reopening to show its EXACT preserved values — never
// recomputed from the current formula/tables, even though the formula
// never actually changes; the point is that a saved row is self-contained.
import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../api_service.dart';
import '../models/calorie_calculation.dart';
import '../models/preparation_calendar_entry.dart';
import '../services/preparation_calendar.dart' show PrepFormat;

enum HistoryFilter { all, calorie, preparation }

/// One merged row — either a [CalorieCalculation] or a
/// [PreparationCalendarEntry]. Internal to this file only.
class _HistoryItem {
  final CalorieCalculation? calorie;
  final PreparationCalendarEntry? prep;
  const _HistoryItem.calorie(this.calorie) : prep = null;
  const _HistoryItem.prep(this.prep) : calorie = null;

  DateTime get savedAt => (calorie?.savedAt ?? prep?.savedAt)!;
  HistoryFilter get kind => calorie != null ? HistoryFilter.calorie : HistoryFilter.preparation;
}

class CaloriePrepHistoryScreen extends StatefulWidget {
  final HistoryFilter initialFilter;
  /// When true, renders just the content (no Scaffold/AppBar) so it can be
  /// embedded inside another screen — the Dashboard's History tab.
  final bool embedded;
  const CaloriePrepHistoryScreen({super.key, this.initialFilter = HistoryFilter.all, this.embedded = false});

  @override
  State<CaloriePrepHistoryScreen> createState() => _CaloriePrepHistoryScreenState();
}

class _CaloriePrepHistoryScreenState extends State<CaloriePrepHistoryScreen> {
  static const _pageSize = 50;

  late HistoryFilter _filter = widget.initialFilter;
  bool _loading = true;
  String? _error;
  List<_HistoryItem> _items = [];
  int _calorieSkip = 0, _daysSkip = 0, _t20Skip = 0;
  bool _hasMore = false;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<_HistoryItem> _sorted(List<_HistoryItem> items) =>
      items..sort((a, b) => b.savedAt.compareTo(a.savedAt));

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final results = await Future.wait([
        ApiService.fetchCalorieCalculationHistory(limit: _pageSize, skip: 0),
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.days, limit: _pageSize, skip: 0),
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.t20, limit: _pageSize, skip: 0),
      ]);
      final calorie = results[0] as List<CalorieCalculation>;
      final days = results[1] as List<PreparationCalendarEntry>;
      final t20 = results[2] as List<PreparationCalendarEntry>;
      if (!mounted) return;
      setState(() {
        _items = _sorted([
          ...calorie.map(_HistoryItem.calorie),
          ...days.map(_HistoryItem.prep),
          ...t20.map(_HistoryItem.prep),
        ]);
        _calorieSkip = calorie.length;
        _daysSkip = days.length;
        _t20Skip = t20.length;
        _hasMore = calorie.length == _pageSize || days.length == _pageSize || t20.length == _pageSize;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Could not load your history: $e'; });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final results = await Future.wait([
        ApiService.fetchCalorieCalculationHistory(limit: _pageSize, skip: _calorieSkip),
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.days, limit: _pageSize, skip: _daysSkip),
        ApiService.fetchPreparationCalendarHistory(format: PrepFormat.t20, limit: _pageSize, skip: _t20Skip),
      ]);
      final calorie = results[0] as List<CalorieCalculation>;
      final days = results[1] as List<PreparationCalendarEntry>;
      final t20 = results[2] as List<PreparationCalendarEntry>;
      if (!mounted) return;
      setState(() {
        _items = _sorted([
          ..._items,
          ...calorie.map(_HistoryItem.calorie),
          ...days.map(_HistoryItem.prep),
          ...t20.map(_HistoryItem.prep),
        ]);
        _calorieSkip += calorie.length;
        _daysSkip += days.length;
        _t20Skip += t20.length;
        _hasMore = calorie.length == _pageSize || days.length == _pageSize || t20.length == _pageSize;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false); // best-effort — the user can retry via the same button
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filter == HistoryFilter.all ? _items : _items.where((i) => i.kind == _filter).toList();
    final body = _loading
        ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
        : _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: kTextSecondary, fontSize: 14)),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: _load, child: const Text('Try again')),
                  ]),
                ),
              )
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 4),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      child: Row(children: [
                        _chip('All', HistoryFilter.all),
                        const SizedBox(width: 8),
                        _chip('Calorie Calculator', HistoryFilter.calorie),
                        const SizedBox(width: 8),
                        _chip('Preparation Calendar', HistoryFilter.preparation),
                      ]),
                    ),
                  ),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(
                            child: Text('No saved results yet', style: TextStyle(color: kTextSecondary, fontSize: 15)),
                          )
                        : ListView.separated(
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.fromLTRB(kGutter, 12, kGutter, 24),
                            itemCount: filtered.length + (_hasMore && _filter == HistoryFilter.all ? 1 : 0),
                            separatorBuilder: (_, _) => const SizedBox(height: 10),
                            itemBuilder: (context, i) {
                              if (i >= filtered.length) {
                                return Center(
                                  child: _loadingMore
                                      ? const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2))
                                      : OutlinedButton(onPressed: _loadMore, child: const Text('Load more')),
                                );
                              }
                              final item = filtered[i];
                              return _HistoryRow(item: item, onTap: () => _openDetail(item));
                            },
                          ),
                  ),
                ],
              );
    if (widget.embedded) return body;
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(title: const Text('History')),
      body: body,
    );
  }

  void _openDetail(_HistoryItem item) {
    hapticSelect();
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => item.calorie != null
          ? CalorieCalculationDetailScreen(entry: item.calorie!)
          : PreparationCalendarEntryDetailScreen(entry: item.prep!),
    ));
  }

  Widget _chip(String label, HistoryFilter value) {
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) { hapticSelect(); setState(() => _filter = value); },
      selectedColor: kAccent,
      backgroundColor: kCard,
      side: BorderSide(color: selected ? kAccent : kBorder, width: 0.6),
      labelStyle: TextStyle(color: selected ? kOnAccent : kTextPrimary, fontSize: 13, fontWeight: FontWeight.w600),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final _HistoryItem item;
  final VoidCallback onTap;
  const _HistoryRow({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = item.calorie;
    final p = item.prep;
    final icon = c != null ? Icons.local_fire_department_rounded : Icons.event_note_rounded;
    final title = c != null ? 'Calorie Calculator' : 'Preparation Calendar (${p!.format == PrepFormat.t20 ? 'T20' : 'Days'})';
    final subtitle = c != null
        ? '${c.calorieRequirement.toStringAsFixed(0)} kcal/day'
        : '${p!.protocol} · Wk ${p.week}';
    return Material(
      color: kCard,
      borderRadius: BorderRadius.circular(kRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: kBorder, width: 0.6)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, size: 20, color: kTextSecondary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary)),
                    const SizedBox(height: 3),
                    Text(subtitle, style: const TextStyle(fontSize: 13, color: kTextSecondary)),
                    const SizedBox(height: 3),
                    Text(_fmtDate(item.savedAt), style: const TextStyle(fontSize: 11.5, color: kTextMuted)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: kTextMuted, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class CalorieCalculationDetailScreen extends StatelessWidget {
  final CalorieCalculation entry;
  const CalorieCalculationDetailScreen({super.key, required this.entry});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(title: const Text('Calorie Calculator')),
        body: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 24),
          children: [
            Text(_fmtDate(entry.savedAt), style: const TextStyle(fontSize: 14, color: kTextSecondary)),
            const SizedBox(height: 16),
            _MetricsCard(metrics: [
              if (entry.name.isNotEmpty) ('Name', entry.name),
              ('Age', '${entry.age}'),
              ('Gender', entry.gender),
              ('Height', '${entry.heightCm} cm'),
              ('Weight', '${entry.weightKg} kg'),
              if (entry.activity.isNotEmpty) ('Activity', entry.activity),
              ('BMR', '${entry.bmr.toStringAsFixed(3)} kcal'),
              ('Calorie Req.', '${entry.calorieRequirement.toStringAsFixed(3)} kcal/day'),
            ]),
          ],
        ),
      );
}

class PreparationCalendarEntryDetailScreen extends StatelessWidget {
  final PreparationCalendarEntry entry;
  const PreparationCalendarEntryDetailScreen({super.key, required this.entry});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(title: Text('Preparation Calendar (${entry.format == PrepFormat.t20 ? 'T20' : 'Days'} Format)')),
        body: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 24),
          children: [
            Text(_fmtDate(entry.savedAt), style: const TextStyle(fontSize: 14, color: kTextSecondary)),
            const SizedBox(height: 16),
            _MetricsCard(metrics: [
              ('Current date', _fmtDate(entry.currentDate)),
              ('Tournament start', _fmtDate(entry.tournamentStart)),
              if (entry.tournamentEnd != null) ('Tournament end', _fmtDate(entry.tournamentEnd!)),
              ('Week', 'Wk ${entry.week}'),
              ('Weeks for preparation', entry.weeksForPreparation.toStringAsFixed(2)),
              ('Protocol', entry.protocol),
            ]),
            const SizedBox(height: 16),
            _MetricsCard(metrics: [
              ('Phase', entry.rowPhase),
              ('Volume', entry.rowVolume),
              ('Gym Intensity', entry.rowGymIntensity),
              ('Primary Focus', entry.rowFocus),
            ]),
          ],
        ),
      );
}

String _fmtDate(DateTime d) {
  const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

/// Private copy of motion_lab_history_screen.dart's own _MetricsCard — same
/// visual language, kept independent so each file stays self-contained.
class _MetricsCard extends StatelessWidget {
  final List<(String, String)> metrics;
  const _MetricsCard({required this.metrics});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: kBorder, width: 0.6)),
        child: Column(
          children: [
            for (int i = 0; i < metrics.length; i++) ...[
              if (i > 0) const Padding(padding: EdgeInsets.only(left: 16), child: Divider(height: 0.6, thickness: 0.6, color: kBorder)),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    children: [
                      Expanded(child: Text(metrics[i].$1, style: const TextStyle(fontSize: 15, color: kTextSecondary))),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text(
                          metrics[i].$2,
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.2),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      );
}
