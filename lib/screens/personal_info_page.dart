import 'package:flutter/material.dart';
import '../api_service.dart';
import '../core/theme.dart';

class PersonalInfoPage extends StatefulWidget {
  final String name;
  final String email;

  const PersonalInfoPage({super.key, required this.name, required this.email});

  @override
  State<PersonalInfoPage> createState() => _PersonalInfoPageState();
}

class _PersonalInfoPageState extends State<PersonalInfoPage> {
  late TextEditingController _firstNameCtrl;
  late TextEditingController _lastNameCtrl;
  late TextEditingController _emailCtrl;
  final _formKey = GlobalKey<FormState>();

  late String _initialFirstName;
  late String _initialLastName;

  final _firstNameFocus = FocusNode();
  final _lastNameFocus  = FocusNode();

  @override
  void initState() {
    super.initState();
    final parts      = widget.name.trim().split(' ');
    _initialFirstName = parts.isNotEmpty ? parts[0] : '';
    _initialLastName  = parts.length > 1 ? parts.sublist(1).join(' ') : '';
    _firstNameCtrl = TextEditingController(text: _initialFirstName);
    _lastNameCtrl  = TextEditingController(text: _initialLastName);
    _emailCtrl     = TextEditingController(text: widget.email);
  }

  @override
  void dispose() {
    _firstNameCtrl.dispose();
    _lastNameCtrl.dispose();
    _emailCtrl.dispose();
    _firstNameFocus.dispose();
    _lastNameFocus.dispose();
    super.dispose();
  }

  String get _initials {
    final f = _firstNameCtrl.text.trim();
    final l = _lastNameCtrl.text.trim();
    if (f.isEmpty) return '?';
    return (f[0] + (l.isNotEmpty ? l[0] : '')).toUpperCase();
  }

  // Email is read-only here, so it never contributes to dirtiness.
  bool get _isDirty =>
      _firstNameCtrl.text != _initialFirstName ||
      _lastNameCtrl.text != _initialLastName;

  Future<bool> _confirmDiscardIfDirty() async {
    if (!_isDirty) return true;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard these changes?'),
        content: const Text(
            "You have unsaved changes. If you leave now, they won't be saved."),
        actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Discard', style: TextStyle(color: kDanger)),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  bool _saving = false;

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final fullName = '${_firstNameCtrl.text.trim()} ${_lastNameCtrl.text.trim()}'.trim();
    setState(() => _saving = true);
    try {
      await ApiService.updateProfile(name: fullName); // persists to backend + cache
      if (!mounted) return;
      Navigator.pop(context, {'name': fullName, 'email': _emailCtrl.text.trim()});
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e.toString().replaceFirst('Exception: ', '')),
        duration: const Duration(seconds: 2),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Guards the system back button/gesture and the AppBar's own back
      // arrow (both go through Navigator.maybePop, which respects this). A
      // pop this screen initiates itself — Cancel, or after a successful
      // save — calls Navigator.pop() directly, which always proceeds
      // regardless of canPop, so it does its own check first instead.
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        if (await _confirmDiscardIfDirty() && mounted) {
          Navigator.of(this.context).pop();
        }
      },
      child: Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(
          title: const Text('Personal info'),
        ),
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => FocusScope.of(context).unfocus(),
          child: Form(
            key: _formKey,
            child: ListView(
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 32),
              children: [
                // ── Avatar ───────────────────────────────────────────
                Center(
                  child: Container(
                    width: 80, height: 80,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: kBorderBright, width: 1),
                      color: kCard,
                    ),
                    child: Center(
                      child: Text(
                        _initials,
                        style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: kTextPrimary, letterSpacing: -0.4),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 28),

                // ── Fields ───────────────────────────────────────────
                const _SectionLabel('Name'),
                const SizedBox(height: 12),
                _FieldGroup(children: [
                  _FormField(
                    controller: _firstNameCtrl,
                    label: 'First name',
                    hint: 'First name',
                    focusNode: _firstNameFocus,
                    textInputAction: TextInputAction.next,
                    onEditingComplete: () => _lastNameFocus.requestFocus(),
                    onChanged: (_) => setState(() {}),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                  ),
                  _FormField(
                    controller: _lastNameCtrl,
                    label: 'Last name',
                    hint: 'Last name',
                    focusNode: _lastNameFocus,
                    textInputAction: TextInputAction.done,
                    onEditingComplete: () => _lastNameFocus.unfocus(),
                    onChanged: (_) => setState(() {}),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                  ),
                ]),
                const SizedBox(height: 24),

                const _SectionLabel('Account'),
                const SizedBox(height: 12),
                _FieldGroup(children: [
                  _FormField(
                    controller: _emailCtrl,
                    label: 'Email',
                    hint: 'you@example.com',
                    keyboardType: TextInputType.emailAddress,
                    enabled: false,
                  ),
                ]),
                const SizedBox(height: 8),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Text("Email can't be changed here — contact support to update it.",
                      style: TextStyle(fontSize: 13, color: kTextMuted, height: 1.4)),
                ),

                const SizedBox(height: 32),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: OutlinedButton(
                          onPressed: _saving ? null : () async {
                            hapticSelect();
                            if (await _confirmDiscardIfDirty() && mounted) {
                              Navigator.of(this.context).pop();
                            }
                          },
                          child: const Text('Cancel'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: ElevatedButton(
                          onPressed: _saving ? null : () { hapticConfirm(); _save(); },
                          child: _saving
                              ? const Row(mainAxisSize: MainAxisSize.min, children: [
                                  SizedBox(width: 16, height: 16,
                                      child: CircularProgressIndicator(color: kTextSecondary, strokeWidth: 2)),
                                  SizedBox(width: 8),
                                  Flexible(child: Text('Saving…', overflow: TextOverflow.ellipsis)),
                                ])
                              : const Text('Save changes'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSecondary),
      ),
    ),
  );
}

/// Groups related fields into one flat card, hairline-separated — same
/// visual language as the Training Load / Wellness log forms.
class _FieldGroup extends StatelessWidget {
  final List<Widget> children;
  const _FieldGroup({required this.children});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
    decoration: BoxDecoration(
      color: kCard,
      borderRadius: BorderRadius.circular(kRadius),
      border: Border.all(color: kBorder, width: 0.6),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (int i = 0; i < children.length; i++) ...[
          children[i],
          const SizedBox(height: 10),
        ],
      ],
    ),
  );
}

class _FormField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String hint;
  final TextInputType? keyboardType;
  final String? Function(String?)? validator;
  final ValueChanged<String>? onChanged;
  final bool enabled;
  final FocusNode? focusNode;
  final TextInputAction? textInputAction;
  final VoidCallback? onEditingComplete;

  const _FormField({
    required this.controller, required this.label, required this.hint,
    this.keyboardType, this.validator, this.onChanged, this.enabled = true,
    this.focusNode, this.textInputAction, this.onEditingComplete,
  });

  @override
  Widget build(BuildContext context) {
    // Filled kCard, radius 12 and hairline borders come from the theme; only
    // the read-only state is tuned so it reads as clearly non-editable.
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      keyboardType: keyboardType,
      validator: validator,
      onChanged: onChanged,
      textInputAction: textInputAction,
      onEditingComplete: onEditingComplete,
      enabled: enabled,
      style: TextStyle(fontSize: 16, color: enabled ? kTextPrimary : kTextSecondary),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        fillColor: enabled ? kCard : kCardAlt,
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(kRadiusSm),
          borderSide: const BorderSide(color: kBorder, width: 0.6),
        ),
      ),
    );
  }
}
