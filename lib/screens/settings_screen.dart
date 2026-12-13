import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../main.dart';
import '../speech/languages.dart';

/// Dictation & ICA speaker separation options, then Appearance, Updates and Developer.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.services});

  final BoloServices services;

  @override
  Widget build(BuildContext context) {
    final settings = services.settings;
    return UiScaffold(
      appBar: const UiAppBar(title: 'Settings'),
      scrollable: true,
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => UiColumn(
          gap: UiSpace.lg,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            UiSection(
              title: 'Dictation',
              child: UiColumn(
                gap: UiSpace.md,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  UiChoiceChips<String>(
                    scrollable: true,
                    value: settings.lang,
                    onChanged: settings.setLang,
                    options: [for (final l in SpeechLanguage.all) UiChoice(l.tag, l.label)],
                  ),
                  UiSwitchTile(
                    'Keep audio',
                    icon: Icons.graphic_eq_rounded,
                    value: settings.keepAudio,
                    subtitle: 'Save a recording and live frequency spectrum on Android 13 or later.',
                    onChanged: settings.setKeepAudio,
                  ),
                  UiListTile(
                    'Speech language packs',
                    subtitle: 'Download a language so dictation works offline.',
                    icon: Icons.download_rounded,
                    chevron: true,
                    onTap: () => services.platform.openLanguageSettings(settings.lang),
                  ),
                ],
              ),
            ),
            UiSection(
              title: 'Speaker Separation (ICA)',
              child: UiColumn(
                gap: UiSpace.md,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  UiSwitchTile(
                    'Separate speakers automatically',
                    icon: Icons.groups_rounded,
                    value: settings.speakerSeparation,
                    subtitle: 'Use on-device Independent Component Analysis to filter each speaker, group turns, and summarize.',
                    onChanged: settings.setSpeakerSeparation,
                  ),
                  if (settings.speakerSeparation)
                    UiChoiceChips<int>(
                      scrollable: true,
                      value: settings.speakerCount,
                      onChanged: settings.setSpeakerCount,
                      options: const [
                        UiChoice(0, 'Auto (1–3 speakers)'),
                        UiChoice(2, '2 Speakers'),
                        UiChoice(3, '3 Speakers'),
                      ],
                    ),
                ],
              ),
            ),
            const UiAppearanceSection(),
            const UiUpdateSection(storeId: 'bolo'),
            const UiDeveloperSection(),
          ],
        ),
      ),
    );
  }
}
