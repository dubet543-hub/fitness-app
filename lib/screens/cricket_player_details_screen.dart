import 'package:flutter/material.dart';
import '../api_service.dart';
import '../core/theme.dart';
import '../widgets/common_widgets.dart';
import '../widgets/legal_consent.dart';

// ── Cricket Player Details (Step 22) ────────────────────────────────────────
//
// Mandatory onboarding gate shown right after login/registration whenever
// the server reports profileComplete: false (see ApiUser.profileComplete —
// always server-computed, never a value this screen invents). No back
// button, no skip action: auth_screen.dart renders this INSTEAD OF
// MainShell, the same way it already does for LegalConsentGate, so there
// is no route to deep-link or restart past. The one way out is Sign Out
// (Phase 3: "preserve essential access to authentication").

const List<String> kCricketGenders = ['Male', 'Female', 'Other', 'Prefer not to say'];
const List<String> kCricketRoles = ['Batsman', 'Bowler', 'All-Rounder', 'Wicketkeeper-Batsman'];
const List<String> kBattingStyles = ['Right-Handed', 'Left-Handed'];
const List<String> kBowlingStyles = [
  'Right-Arm Fast', 'Right-Arm Medium', 'Left-Arm Fast', 'Left-Arm Medium',
  'Right-Arm Off Spin', 'Right-Arm Leg Spin', 'Left-Arm Orthodox Spin', 'Left-Arm Wrist Spin',
  'Does Not Bowl',
];
const List<String> kDominantHands = ['Right', 'Left'];
const List<String> kPlayingLevels = ['Beginner', 'School', 'Academy/Club', 'District', 'State', 'National', 'Professional'];

class CricketPlayerDetailsScreen extends StatefulWidget {
  final String email;
  /// Whatever the server already has on file — prefills the form so a
  /// partially-completed profile (or a field added since the player last
  /// filled this in) never makes them re-type everything (Phase 3.3).
  final Map<String, dynamic>? existing;
  /// Called with the freshly saved user (server-confirmed profileComplete
  /// and all) — never invented locally, so the caller updates its own
  /// state from the exact same source of truth the server just returned.
  final ValueChanged<ApiUser> onSaved;
  final VoidCallback onSignOut;

  const CricketPlayerDetailsScreen({
    super.key,
    required this.email,
    required this.onSaved,
    required this.onSignOut,
    this.existing,
  });

  @override
  State<CricketPlayerDetailsScreen> createState() => _CricketPlayerDetailsScreenState();
}

class _CricketPlayerDetailsScreenState extends State<CricketPlayerDetailsScreen> {
  final _formKey = GlobalKey<FormState>();

  late final _fullNameCtrl = TextEditingController(text: _existing('fullName'));
  late final _mobileCtrl   = TextEditingController(text: _existing('mobileNumber'));
  late final _cityCtrl     = TextEditingController(text: _existing('city'));
  late final _stateCtrl    = TextEditingController(text: _existing('state'));
  late final _clubCtrl     = TextEditingController(text: _existing('clubAcademyName'));
  late final _yearsCtrl    = TextEditingController(
      text: widget.existing?['yearsOfExperience'] != null ? '${widget.existing!['yearsOfExperience']}' : '');

  DateTime? _dateOfBirth;
  String? _gender;
  String? _primaryRole;
  String? _battingStyle;
  String? _bowlingStyle;
  String? _dominantHand;
  String? _playingLevel;
  bool _privacyAcknowledged = false;
  bool _guardianConsent = false;

  bool _saving = false;
  String? _error;
  Map<String, String> _fieldErrors = {};

  String? _existing(String key) => widget.existing?[key] as String?;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      final dob = e['dateOfBirth'] as String?;
      if (dob != null) _dateOfBirth = DateTime.tryParse(dob);
      _gender        = e['gender'] as String?;
      _primaryRole   = e['primaryRole'] as String?;
      _battingStyle  = e['battingStyle'] as String?;
      _bowlingStyle  = e['bowlingStyle'] as String?;
      _dominantHand  = e['dominantHand'] as String?;
      _playingLevel  = e['playingLevel'] as String?;
      // privacyAcknowledged/guardianConsentAcknowledged are deliberately
      // NOT prefilled from an incomplete prior attempt — re-asking costs
      // one tap and avoids ever silently carrying forward a consent the
      // player may not have actually meant to give this time.
    }
  }

  @override
  void dispose() {
    _fullNameCtrl.dispose();
    _mobileCtrl.dispose();
    _cityCtrl.dispose();
    _stateCtrl.dispose();
    _clubCtrl.dispose();
    _yearsCtrl.dispose();
    super.dispose();
  }

  bool get _isMinor {
    final dob = _dateOfBirth;
    if (dob == null) return false;
    final now = DateTime.now();
    var age = now.year - dob.year;
    if (now.month < dob.month || (now.month == dob.month && now.day < dob.day)) age -= 1;
    return age < 18;
  }

  /// Fraction of required fields filled — Phase 6's "progress indication".
  /// Purely a UX nicety; the server re-validates everything regardless.
  double get _progress {
    final required = <bool>[
      _fullNameCtrl.text.trim().isNotEmpty,
      _dateOfBirth != null,
      _mobileCtrl.text.trim().isNotEmpty,
      _cityCtrl.text.trim().isNotEmpty,
      _stateCtrl.text.trim().isNotEmpty,
      _primaryRole != null,
      _battingStyle != null,
      _bowlingStyle != null,
      _playingLevel != null,
      _privacyAcknowledged,
      if (_isMinor) _guardianConsent,
    ];
    final done = required.where((f) => f).length;
    return required.isEmpty ? 0 : done / required.length;
  }

  Future<void> _pickDateOfBirth() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dateOfBirth ?? DateTime(now.year - 16, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: now,
      helpText: 'Date of birth',
    );
    if (picked != null) setState(() => _dateOfBirth = picked);
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    final formOk = _formKey.currentState?.validate() ?? false;
    if (_dateOfBirth == null) {
      setState(() => _error = 'Please select a date of birth.');
      return;
    }
    if (!_privacyAcknowledged) {
      setState(() => _error = 'Please accept the privacy policy to continue.');
      return;
    }
    if (_isMinor && !_guardianConsent) {
      setState(() => _error = 'Guardian consent is required for players under 18.');
      return;
    }
    if (!formOk) return;

    setState(() { _saving = true; _fieldErrors = {}; });
    try {
      final updated = await ApiService.saveCricketProfile({
        'fullName': _fullNameCtrl.text.trim(),
        'dateOfBirth': _dateOfBirth!.toIso8601String(),
        'mobileNumber': _mobileCtrl.text.trim(),
        'gender': _gender,
        'city': _cityCtrl.text.trim(),
        'state': _stateCtrl.text.trim(),
        'primaryRole': _primaryRole,
        'battingStyle': _battingStyle,
        'bowlingStyle': _bowlingStyle,
        'dominantHand': _dominantHand,
        'playingLevel': _playingLevel,
        'yearsOfExperience': _yearsCtrl.text.trim().isEmpty ? null : num.tryParse(_yearsCtrl.text.trim()),
        'clubAcademyName': _clubCtrl.text.trim().isEmpty ? null : _clubCtrl.text.trim(),
        'privacyAcknowledged': _privacyAcknowledged,
        'guardianConsentAcknowledged': _guardianConsent,
      });
      widget.onSaved(updated);
    } on CricketProfileValidationException catch (e) {
      setState(() {
        _fieldErrors = e.fields;
        _error = 'Please correct the highlighted fields.';
      });
      _formKey.currentState?.validate();
    } catch (e) {
      setState(() => _error = 'Could not save your details. Please check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        automaticallyImplyLeading: false, // no back button — this gate cannot be skipped
        title: const Text('Player Details'),
        actions: [
          TextButton(
            onPressed: _saving ? null : widget.onSignOut,
            child: const Text('Sign out', style: TextStyle(color: kTextSecondary, fontSize: 14)),
          ),
        ],
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          onChanged: () => setState(() {}), // keeps the progress bar live
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(kGutter, 8, kGutter, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: BrandLogo(width: 96)),
                const SizedBox(height: 16),
                const Text('Complete your Cricket Player Profile',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700,
                        color: kTextPrimary, letterSpacing: -0.4, height: 1.2)),
                const SizedBox(height: 6),
                const Text(
                  'Required once, so coaches and your SOLIDCORE profile always reflect who you really are as a player.',
                  style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4),
                ),
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _progress, minHeight: 6,
                    backgroundColor: kCard, color: kAccent,
                  ),
                ),
                const SizedBox(height: 24),

                const SectionHeader('PERSONAL DETAILS'),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _fullNameCtrl,
                  decoration: const InputDecoration(labelText: 'Full Name'),
                  textCapitalization: TextCapitalization.words,
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Full name is required' : _fieldErrors['fullName'],
                ),
                const SizedBox(height: 14),
                InkWell(
                  borderRadius: BorderRadius.circular(kRadiusSm),
                  onTap: _pickDateOfBirth,
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: 'Date of Birth',
                      errorText: _fieldErrors['dateOfBirth'],
                      suffixIcon: const Icon(Icons.calendar_today_outlined, size: 20, color: kTextSecondary),
                    ),
                    child: Text(
                      _dateOfBirth == null
                          ? 'Select date'
                          : '${_dateOfBirth!.day.toString().padLeft(2, '0')}/'
                            '${_dateOfBirth!.month.toString().padLeft(2, '0')}/${_dateOfBirth!.year}',
                      style: TextStyle(
                        fontSize: 16,
                        color: _dateOfBirth == null ? kTextMuted : kTextPrimary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _mobileCtrl,
                  decoration: const InputDecoration(labelText: 'Mobile Number'),
                  keyboardType: TextInputType.phone,
                  validator: (v) {
                    final digits = (v ?? '').replaceAll(RegExp(r'[^0-9]'), '');
                    if (digits.length < 7 || digits.length > 15) return 'A valid mobile number is required';
                    return _fieldErrors['mobileNumber'];
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  initialValue: widget.email,
                  decoration: const InputDecoration(labelText: 'Email Address'),
                  enabled: false,
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _gender,
                  decoration: const InputDecoration(labelText: 'Gender (optional)'),
                  items: kCricketGenders.map((g) => DropdownMenuItem(value: g, child: Text(g))).toList(),
                  onChanged: (v) => setState(() => _gender = v),
                ),
                const SizedBox(height: 14),
                Row(children: [
                  Expanded(
                    child: TextFormField(
                      controller: _cityCtrl,
                      decoration: const InputDecoration(labelText: 'City'),
                      textCapitalization: TextCapitalization.words,
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : _fieldErrors['city'],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _stateCtrl,
                      decoration: const InputDecoration(labelText: 'State'),
                      textCapitalization: TextCapitalization.words,
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : _fieldErrors['state'],
                    ),
                  ),
                ]),

                const SizedBox(height: 28),
                const SectionHeader('CRICKET DETAILS'),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _primaryRole,
                  decoration: const InputDecoration(labelText: 'Primary Player Role'),
                  items: kCricketRoles.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                  onChanged: (v) => setState(() {
                    _primaryRole = v;
                    // Light, non-binding suggestion only — a batsman or
                    // keeper can still pick a real bowling style if they do
                    // bowl; this just saves a tap for the common case.
                    if (_bowlingStyle == null && (v == 'Batsman' || v == 'Wicketkeeper-Batsman')) {
                      _bowlingStyle = 'Does Not Bowl';
                    }
                  }),
                  validator: (v) => v == null ? 'Player role is required' : _fieldErrors['primaryRole'],
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _battingStyle,
                  decoration: const InputDecoration(labelText: 'Batting Style'),
                  items: kBattingStyles.map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                  onChanged: (v) => setState(() => _battingStyle = v),
                  validator: (v) => v == null ? 'Batting style is required' : _fieldErrors['battingStyle'],
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _bowlingStyle,
                  decoration: const InputDecoration(labelText: 'Bowling Style'),
                  items: kBowlingStyles.map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                  onChanged: (v) => setState(() => _bowlingStyle = v),
                  validator: (v) => v == null ? 'Bowling style is required' : _fieldErrors['bowlingStyle'],
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _dominantHand,
                  decoration: const InputDecoration(labelText: 'Dominant Hand (optional)'),
                  items: kDominantHands.map((h) => DropdownMenuItem(value: h, child: Text(h))).toList(),
                  onChanged: (v) => setState(() => _dominantHand = v),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _playingLevel,
                  decoration: const InputDecoration(labelText: 'Playing Level'),
                  items: kPlayingLevels.map((l) => DropdownMenuItem(value: l, child: Text(l))).toList(),
                  onChanged: (v) => setState(() => _playingLevel = v),
                  validator: (v) => v == null ? 'Playing level is required' : _fieldErrors['playingLevel'],
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _yearsCtrl,
                  decoration: const InputDecoration(labelText: 'Years of Cricket Experience (optional)'),
                  keyboardType: TextInputType.number,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    final n = num.tryParse(v.trim());
                    if (n == null || n < 0 || n > 100) return 'Enter a number between 0 and 100';
                    return null;
                  },
                ),

                const SizedBox(height: 28),
                const SectionHeader('CRICKET ORGANISATION'),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _clubCtrl,
                  decoration: const InputDecoration(labelText: 'Cricket Club / Academy Name (optional)'),
                  textCapitalization: TextCapitalization.words,
                ),

                const SizedBox(height: 28),
                const SectionHeader('CONSENT'),
                const SizedBox(height: 12),
                LegalAgreementCheckbox(
                  value: _privacyAcknowledged,
                  onChanged: (v) => setState(() => _privacyAcknowledged = v),
                ),
                if (_isMinor) ...[
                  const SizedBox(height: 8),
                  ConsentTickBox(
                    value: _guardianConsent,
                    onChanged: (v) => setState(() => _guardianConsent = v),
                    label: const Text(
                      'I confirm a parent or guardian is aware of and consents to this player\'s registration on SOLIDCORE AMS.',
                      style: TextStyle(fontSize: 14, color: kTextSecondary, height: 1.45),
                    ),
                  ),
                ],

                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Text(_error!, style: const TextStyle(color: kDanger, fontSize: 14)),
                ],

                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: _saving ? null : _submit,
                  child: _saving
                      ? const SizedBox(width: 20, height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                      : const Text('Save & Continue'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
