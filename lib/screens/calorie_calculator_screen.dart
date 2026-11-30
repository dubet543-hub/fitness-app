import 'dart:math';
import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../api_service.dart';
import '../models/calorie_calculation.dart';
import '../services/calorie_calculator.dart';
import 'calorie_prep_history_screen.dart';

/// Live, in-memory calculation only — no network call on every keystroke.
/// A new, timestamped, immutable history record is created ONLY when the
/// athlete taps Save (see ApiService.createCalorieCalculation). Prefills
/// from the athlete's existing profile/body-composition data on first open
/// (when no history exists yet) — never overwrites what they've already
/// typed in this session, and never writes back to the profile itself.
class CalorieCalculatorScreen extends StatefulWidget {
  const CalorieCalculatorScreen({super.key});

  @override
  State<CalorieCalculatorScreen> createState() => _CalorieCalculatorScreenState();
}

class _CalorieCalculatorScreenState extends State<CalorieCalculatorScreen> {
  final _nameCtrl = TextEditingController();
  final _ageCtrl = TextEditingController();
  final _heightCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  String _gender = 'M';
  String _activity = '';

  bool _loading = true;
  String? _error;
  bool _saving = false;
  CalorieCalculation? _latest;

  @override
  void initState() {
    super.initState();
    _ageCtrl.addListener(_recalc);
    _heightCtrl.addListener(_recalc);
    _weightCtrl.addListener(_recalc);
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _ageCtrl.dispose();
    _heightCtrl.dispose();
    _weightCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final history = await ApiService.fetchCalorieCalculationHistory(limit: 1);
      if (!mounted) return;
      if (history.isNotEmpty) {
        final latest = history.first;
        setState(() {
          _latest = latest;
          _nameCtrl.text = latest.name;
          _ageCtrl.text = latest.age.toString();
          _gender = latest.gender.trim().toUpperCase().startsWith('M') ? 'M' : 'F';
          _heightCtrl.text = latest.heightCm.toString();
          _weightCtrl.text = latest.weightKg.toString();
          _activity = kActivityLabels.contains(latest.activity) ? latest.activity : '';
          _loading = false;
        });
      } else {
        await _prefillFromProfile();
        if (!mounted) return;
        setState(() => _loading = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Could not load your saved history: $e'; });
    }
  }

  /// First-time-only prefill from the athlete's existing profile and latest
  /// body-composition entry — never applied once a saved history record
  /// already exists (handled by the early return in [_load] above).
  Future<void> _prefillFromProfile() async {
    try {
      final user = await ApiService.getCachedUser();
      if (user != null && _nameCtrl.text.isEmpty) _nameCtrl.text = user.name;

      final cricket = user?.cricketProfile;
      final dobRaw = cricket?['dateOfBirth'] as String?;
      final dob = dobRaw != null ? DateTime.tryParse(dobRaw) : null;
      if (dob != null && _ageCtrl.text.isEmpty) {
        _ageCtrl.text = _ageOn(dob).toString();
      }
      final profileGender = cricket?['gender'] as String?;
      if (profileGender != null) {
        if (profileGender.trim().toLowerCase() == 'male') _gender = 'M';
        if (profileGender.trim().toLowerCase() == 'female') _gender = 'F';
      }

      final bodyComp = await ApiService.fetchBodyComposition();
      if (bodyComp.isNotEmpty) {
        final latest = bodyComp.first; // newest first
        final h = latest['heightCm'];
        final w = latest['weightKg'];
        if (h is num && _heightCtrl.text.isEmpty) _heightCtrl.text = h.toString();
        if (w is num && _weightCtrl.text.isEmpty) _weightCtrl.text = w.toString();
      }
    } catch (_) {
      // Best-effort only — an empty form is a perfectly fine starting point.
    }
  }

  static int _ageOn(DateTime dob, [DateTime? now]) {
    final n = now ?? DateTime.now();
    var age = n.year - dob.year;
    final beforeBirthday = n.month < dob.month || (n.month == dob.month && n.day < dob.day);
    if (beforeBirthday) age -= 1;
    return age;
  }

  void _recalc() => setState(() {});

  num? get _age => num.tryParse(_ageCtrl.text.trim());
  num? get _height => num.tryParse(_heightCtrl.text.trim());
  num? get _weight => num.tryParse(_weightCtrl.text.trim());

  String? get _validationError {
    if (_age == null || _age! <= 0) return 'Age must be a number greater than 0';
    if (_height == null || _height! <= 0) return 'Height must be a number greater than 0';
    if (_weight == null || _weight! <= 0) return 'Weight must be a number greater than 0';
    return null;
  }

  CalorieResult? get _result {
    if (_validationError != null) return null;
    return computeCalories(age: _age!, gender: _gender, heightCm: _height!, weightKg: _weight!, activity: _activity);
  }

  Future<void> _save() async {
    final error = _validationError;
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      final now = DateTime.now();
      final saved = await ApiService.createCalorieCalculation(
        name: _nameCtrl.text.trim(),
        age: _age!,
        gender: _gender,
        heightCm: _height!,
        weightKg: _weight!,
        activity: _activity,
        savedAt: now,
        idempotencyKey: _newIdempotencyKey(),
      );
      if (!mounted) return;
      setState(() { _latest = saved; _saving = false; });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Saved')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() { _saving = false; _error = e.toString().replaceFirst('Exception: ', ''); });
    }
  }

  /// One save per calendar day — mirrors the server-side gate in
  /// backend/routes/calorieCalculator.js. This is a proactive UX check only
  /// (compared against the device's local day); the server is the actual
  /// source of truth and is what [_save] ultimately obeys.
  bool get _alreadySavedToday {
    final latest = _latest;
    if (latest == null) return false;
    final last = latest.savedAt.toLocal();
    final now = DateTime.now();
    return last.year == now.year && last.month == now.month && last.day == now.day;
  }

  static final _rng = Random.secure();
  String _newIdempotencyKey() {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final rand = _rng.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return 'cc-$ts-$rand';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        title: const Text('Calorie Calculator'),
        actions: [
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history_rounded),
            onPressed: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => const CaloriePrepHistoryScreen(initialFilter: HistoryFilter.calorie),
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
                  _field(_nameCtrl, 'Name', 'e.g. Suyog Bhagwat', keyboardType: TextInputType.name, onChanged: (_) => setState(() {})),
                  const SizedBox(height: 12),
                  _field(_ageCtrl, 'Age (years)', 'e.g. 22', keyboardType: TextInputType.number),
                  const SizedBox(height: 12),
                  _genderDropdown(),
                  const SizedBox(height: 12),
                  _field(_heightCtrl, 'Height (cm)', 'e.g. 187', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                  const SizedBox(height: 12),
                  _field(_weightCtrl, 'Weight (kg)', 'e.g. 88', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                  const SizedBox(height: 12),
                  _activityDropdown(),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    _errorBanner(_error!),
                  ],
                  if (_alreadySavedToday) ...[
                    const SizedBox(height: 12),
                    _errorBanner("You've already saved today — come back tomorrow for another entry."),
                  ],
                  const SizedBox(height: 24),
                  if (_result != null) _resultCard(_result!),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (_saving || _alreadySavedToday) ? null : _save,
                      child: _saving
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : Text(_alreadySavedToday ? 'Saved for today' : 'Save'),
                    ),
                  ),
                  if (_latest != null) ...[
                    const SizedBox(height: 10),
                    Center(
                      child: Text(
                        'Last saved ${_fmtDate(_latest!.savedAt)}',
                        style: const TextStyle(fontSize: 12.5, color: kTextSecondary),
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _field(TextEditingController ctrl, String label, String hint, {TextInputType? keyboardType, ValueChanged<String>? onChanged}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSecondary)),
        const SizedBox(height: 6),
        TextField(
          controller: ctrl,
          keyboardType: keyboardType,
          onChanged: onChanged,
          style: const TextStyle(color: kTextPrimary, fontSize: 15),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: kTextMuted),
            filled: true,
            fillColor: kCard,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadiusSm), borderSide: const BorderSide(color: kBorder, width: 0.6)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadiusSm), borderSide: const BorderSide(color: kBorder, width: 0.6)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(kRadiusSm), borderSide: const BorderSide(color: kAccent, width: 1.2)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          ),
        ),
      ],
    );
  }

  Widget _genderDropdown() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Gender', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSecondary)),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _gender,
              isExpanded: true,
              dropdownColor: kCard,
              style: const TextStyle(color: kTextPrimary, fontSize: 15),
              items: const [
                DropdownMenuItem(value: 'M', child: Text('M')),
                DropdownMenuItem(value: 'F', child: Text('F')),
              ],
              onChanged: (v) => setState(() => _gender = v ?? 'M'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _activityDropdown() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Activity', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSecondary)),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _activity.isEmpty ? null : _activity,
              hint: const Text('Select activity level', style: TextStyle(color: kTextMuted, fontSize: 15)),
              isExpanded: true,
              dropdownColor: kCard,
              style: const TextStyle(color: kTextPrimary, fontSize: 15),
              items: kActivityLabels
                  .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                  .toList(),
              onChanged: (v) => setState(() => _activity = v ?? ''),
            ),
          ),
        ),
        if (_activity.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            kActivityDescriptions[_activity] ?? '',
            style: const TextStyle(fontSize: 12.5, color: kTextMuted, height: 1.3),
          ),
        ],
      ],
    );
  }

  Widget _errorBanner(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadiusSm), border: Border.all(color: kBorder, width: 0.6)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.error_outline_rounded, color: kDanger, size: 18),
        const SizedBox(width: 10),
        Expanded(child: Text(message, style: const TextStyle(color: kTextSecondary, fontSize: 14, height: 1.4))),
      ]),
    );
  }

  Widget _resultCard(CalorieResult r) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(kRadius), border: Border.all(color: kBorder, width: 0.6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('BMR', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary, letterSpacing: 0.4)),
                    const SizedBox(height: 4),
                    Text('${r.bmr.toStringAsFixed(3)} kcal', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kTextPrimary)),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('CALORIE REQ.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary, letterSpacing: 0.4)),
                    const SizedBox(height: 4),
                    Text('${r.calorieRequirement.toStringAsFixed(3)} kcal/day', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kAccent)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _fmtDate(DateTime d) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }
}
