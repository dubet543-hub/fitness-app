import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/theme.dart';

class UnitsLanguagePage extends StatefulWidget {
  const UnitsLanguagePage({super.key});

  @override
  State<UnitsLanguagePage> createState() => _UnitsLanguagePageState();
}

class _UnitsLanguagePageState extends State<UnitsLanguagePage> {
  static const _kLanguage = 'setting_language';

  static const _languages = [
    ('en', 'English'),
    ('es', 'Español'),
    ('fr', 'Français'),
    ('de', 'Deutsch'),
    ('it', 'Italiano'),
    ('pt', 'Português'),
    ('nl', 'Nederlands'),
    ('sv', 'Svenska'),
    ('no', 'Norsk'),
    ('da', 'Dansk'),
    ('fi', 'Suomi'),
    ('pl', 'Polski'),
    ('cs', 'Čeština'),
    ('sk', 'Slovenčina'),
    ('hu', 'Magyar'),
    ('ro', 'Română'),
    ('bg', 'Български'),
    ('el', 'Ελληνικά'),
    ('tr', 'Türkçe'),
    ('ru', 'Русский'),
    ('uk', 'Українська'),
    ('ar', 'العربية'),
    ('he', 'עברית'),
    ('hi', 'हिन्दी'),
    ('bn', 'বাংলা'),
    ('ur', 'اردو'),
    ('fa', 'فارسی'),
    ('th', 'ไทย'),
    ('vi', 'Tiếng Việt'),
    ('id', 'Bahasa Indonesia'),
    ('ms', 'Bahasa Melayu'),
    ('tl', 'Filipino'),
    ('sw', 'Kiswahili'),
    ('zh', '中文'),
    ('ja', '日本語'),
    ('ko', '한국어'),
  ];

  // The language the app actually renders in today — not configurable, since
  // no localization system exists yet. Shown so the "Currently applied" /
  // "Saved preference" distinction below is never a lie either way.
  static const _appliedLanguage = 'en';

  // A preference saved from before this page made clear that only English is
  // actually applied. Kept exactly as the user left it — never reset or
  // deleted — so it's honoured automatically the moment localization ships.
  String _savedPreference = 'en';
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _savedPreference = prefs.getString(_kLanguage) ?? 'en';
      _loaded = true;
    });
  }

  Future<void> _setLanguage(String code) async {
    setState(() => _savedPreference = code);
    (await SharedPreferences.getInstance()).setString(_kLanguage, code);
  }

  String _labelFor(String code) =>
      _languages.firstWhere((l) => l.$1 == code, orElse: () => ('en', 'English')).$2;

  @override
  Widget build(BuildContext context) {
    final hasUnappliedPreference = _loaded && _savedPreference != _appliedLanguage;
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(title: const Text('Language')),
      body: ListView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(kGutter, 16, kGutter, 32),
        children: [
          _Notice(
            text: hasUnappliedPreference
                ? 'SOLIDCORE is currently available in English only — more '
                  'languages are coming soon. Your saved preference '
                  '(${_labelFor(_savedPreference)}) is kept and will be '
                  'applied automatically once translations are available.'
                : 'SOLIDCORE is currently available in English only. More '
                  'languages are coming soon.',
          ),
          const SizedBox(height: 16),

          // ── Language ─────────────────────────────────────────────
          _Group(children: [
            for (final (code, label) in _languages)
              _RadioTile(
                label: label,
                subtitle: code == 'en'
                    ? 'Currently applied'
                    : (code == _savedPreference ? 'Saved — not yet applied' : ''),
                selected: code == _appliedLanguage,
                comingSoon: code != 'en',
                onTap: code == 'en' ? () => _setLanguage(code) : null,
              ),
          ]),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  final String text;
  const _Notice({required this.text});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    decoration: BoxDecoration(
      color: kCard,
      borderRadius: BorderRadius.circular(kRadiusSm),
      border: Border.all(color: kBorder, width: 0.6),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.info_outline_rounded, size: 18, color: kTextSecondary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, style: const TextStyle(fontSize: 14, color: kTextSecondary, height: 1.4)),
        ),
      ],
    ),
  );
}

class _Group extends StatelessWidget {
  final List<Widget> children;
  const _Group({required this.children});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: const BorderSide(color: kBorder, width: 0.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(height: 0.6, thickness: 0.6, indent: 16, color: kBorder),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _RadioTile extends StatelessWidget {
  final String label, subtitle;
  final bool   selected;
  final bool   comingSoon;
  final VoidCallback? onTap;
  const _RadioTile({
    required this.label, required this.subtitle, required this.selected,
    this.comingSoon = false, this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = comingSoon ? kTextMuted : kTextPrimary;
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: InkWell(
        onTap: onTap == null ? null : () { if (!selected) hapticSelect(); onTap!(); },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(label, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: fg)),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(subtitle, style: const TextStyle(fontSize: 13, color: kTextSecondary)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (comingSoon)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: kCardAlt,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: kBorder, width: 0.6),
                    ),
                    child: const Text('Coming soon',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: kTextMuted)),
                  )
                else
                  SizedBox(
                    width: 22,
                    child: selected
                        ? const Icon(Icons.check_rounded, size: 22, color: kAccent)
                        : null,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
