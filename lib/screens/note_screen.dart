import 'dart:async';

import 'package:flutter/material.dart';
import 'package:theme/theme.dart';

import '../main.dart';
import '../notes/note.dart';
import '../speech/languages.dart';
import '../speech/summarizer.dart';
import '../widgets/waveform_scrubber.dart';
import 'format.dart';

enum _Action { rerunIca2, rerunIca3, shareText, shareAudio, delete }

enum _NoteTab { summary, conversation, edit }

enum _ConversationLayout { timeline, grouped }

/// One voice note: waveform playback deck, ICA speaker summary, speaker-filtered & grouped
/// conversations, and editable raw transcript.
class NoteScreen extends StatefulWidget {
  const NoteScreen({super.key, required this.services, required this.noteId});

  final BoloServices services;
  final String noteId;

  @override
  State<NoteScreen> createState() => _NoteScreenState();
}

class _NoteScreenState extends State<NoteScreen> {
  late final TextEditingController _text;
  StreamSubscription<dynamic>? _sub;
  Timer? _debounce;

  _NoteTab _tab = _NoteTab.summary;
  _ConversationLayout _layout = _ConversationLayout.timeline;
  int? _speakerFilter;
  bool _reprocessing = false;

  bool _playing = false;
  int _pos = 0;
  int _dur = 0;
  bool _deleted = false;

  BoloServices get s => widget.services;
  Note? get note => s.notes.byId(widget.noteId);

  @override
  void initState() {
    super.initState();
    final initial = note;
    _text = TextEditingController(text: initial?.text ?? '');
    _dur = initial?.durationMs ?? 0;
    if (initial != null && initial.segments.isEmpty && (initial.summary == null || initial.summary!.isEmpty)) {
      _tab = _NoteTab.edit;
    }
    _sub = s.platform.events.listen((e) {
      if (e.type != 'play' || e.path != note?.audioPath || !mounted) return;
      setState(() {
        _playing = e.playing;
        _pos = e.posMs;
        if (e.durMs > 0) _dur = e.durMs;
      });
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    if (!_deleted) {
      final (id, text, notes) = (widget.noteId, _text.text, s.notes);
      Future.microtask(() => notes.updateText(id, text));
    }
    _sub?.cancel();
    if (_playing || _pos > 0) s.platform.stopPlay();
    _text.dispose();
    super.dispose();
  }

  void _saveNow() {
    if (!_deleted) s.notes.updateText(widget.noteId, _text.text);
  }

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _saveNow);
  }

  Future<void> _togglePlay(Note n) async {
    if (_playing) {
      await s.platform.pausePlay();
    } else {
      final ok = await s.platform.play(n.audioPath!);
      if (!ok && mounted) context.showToast('Could not play this audio.', status: UiStatus.danger);
    }
  }

  Future<void> _seekAndPlay(Note n, int ms) async {
    if (!n.hasAudio) return;
    if (!_playing && _pos == 0) {
      final ok = await s.platform.play(n.audioPath!);
      if (!ok) return;
    }
    await s.platform.seek(ms);
  }

  Future<void> _renameSpeaker(Note n, int speakerId) async {
    final next = await UiDialog.prompt(
      context,
      title: 'Rename speaker',
      label: 'Speaker name',
      hint: 'e.g. Ashvini, Riya, Alex',
      initialValue: n.speakerLabel(speakerId),
      confirmLabel: 'Save',
    );
    if (next == null || !mounted) return;
    await s.notes.renameSpeaker(n.id, speakerId, next);
  }

  Future<void> _reassignSegment(Note n, int segmentIndex, int currentSpeakerId) async {
    final ids = {...n.speakerIds, 0, 1}.toList()..sort();
    final nextId = ids[(ids.indexOf(currentSpeakerId) + 1) % ids.length];
    await s.notes.reassignSegmentSpeaker(n.id, segmentIndex, nextId);
    if (mounted) {
      context.showToast('Moved to ${n.speakerLabel(nextId)}');
    }
  }

  Future<void> _rerunIca(Note n, int count) async {
    if (_reprocessing) return;
    setState(() => _reprocessing = true);
    await s.notes.rerunIca(n.id, targetSpeakers: count);
    if (!mounted) return;
    setState(() {
      _reprocessing = false;
      _speakerFilter = null;
      _tab = _NoteTab.conversation;
    });
    context.showToast('Separated into $count speakers with FastICA');
  }

  Future<void> _onAction(_Action a, Note n) async {
    switch (a) {
      case _Action.rerunIca2:
        await _rerunIca(n, 2);
      case _Action.rerunIca3:
        await _rerunIca(n, 3);
      case _Action.shareText:
        _saveNow();
        await s.platform.shareText(n.shareableText);
      case _Action.shareAudio:
        try {
          await s.platform.shareAudio(n.audioPath!);
        } catch (_) {
          if (mounted) context.showToast('The audio file is missing.', status: UiStatus.danger);
        }
      case _Action.delete:
        final ok = await UiDialog.confirm(
          context,
          title: 'Delete this recording?',
          message: n.hasAudio
              ? 'The transcript, summary, and audio will be removed from this phone.'
              : 'The transcript and summary will be removed from this phone.',
          confirmLabel: 'Delete',
          destructive: true,
        );
        if (!ok) return;
        _deleted = true;
        await s.platform.stopPlay();
        await s.notes.delete(n.id);
        if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s.notes,
      builder: (context, _) {
        final n = note;
        if (n == null) return const UiScaffold(body: SizedBox.shrink());
        final groups = ConversationSummarizer.groupBySpeaker(n);
        final summary = n.summary ??
            ConversationSummarizer.summarize(
              fullText: n.text,
              segments: n.segments,
              speakerNames: n.speakerNames,
            );

        return UiScaffold(
          scrollable: true,
          appBar: UiAppBar(
            title: formatWhen(n.createdAt),
            actions: [
              UiIconButton(
                n.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                tooltip: n.pinned ? 'Unpin' : 'Pin',
                onPressed: () => s.notes.togglePin(n.id),
              ),
              UiMenuButton<_Action>(
                onSelected: (a) => _onAction(a, n),
                items: [
                  const UiMenuItem(_Action.rerunIca2, 'Separate 2 speakers (ICA)', icon: Icons.groups_rounded),
                  const UiMenuItem(_Action.rerunIca3, 'Separate 3 speakers (ICA)', icon: Icons.diversity_3_rounded),
                  const UiMenuItem.divider(),
                  const UiMenuItem(_Action.shareText, 'Share summary & text', icon: Icons.notes_rounded),
                  if (n.hasAudio) const UiMenuItem(_Action.shareAudio, 'Share audio', icon: Icons.graphic_eq_rounded),
                  const UiMenuItem.divider(),
                  const UiMenuItem(_Action.delete, 'Delete', icon: Icons.delete_outline_rounded, destructive: true),
                ],
              ),
            ],
          ),
          body: UiColumn(
            gap: UiSpace.md,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (n.hasAudio) _AudioDeckCard(
                note: n,
                playing: _playing,
                posMs: _pos,
                durMs: _dur > 0 ? _dur : n.durationMs,
                highlightedSpeakerId: _speakerFilter,
                onTogglePlay: () => _togglePlay(n),
                onSeek: (ms) => _seekAndPlay(n, ms),
              ),
              UiSegmentedControl<_NoteTab>(
                const [
                  UiSegment(_NoteTab.summary, label: 'Summary'),
                  UiSegment(_NoteTab.conversation, label: 'Speakers'),
                  UiSegment(_NoteTab.edit, label: 'Edit'),
                ],
                value: _tab,
                expand: true,
                size: UiSize.sm,
                onChanged: (v) => setState(() => _tab = v),
              ),
              if (_reprocessing)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(child: UiSpinner(size: 26)),
                )
              else
                switch (_tab) {
                  _NoteTab.summary => _SummaryView(
                    note: n,
                    summary: summary,
                    groups: groups,
                    onRenameSpeaker: (id) => _renameSpeaker(n, id),
                    onFilterSpeaker: (id) => setState(() {
                      _speakerFilter = id;
                      _tab = _NoteTab.conversation;
                    }),
                    onSeparate2P: () => _rerunIca(n, 2),
                  ),
                  _NoteTab.conversation => _ConversationView(
                    note: n,
                    groups: groups,
                    speakerFilter: _speakerFilter,
                    layout: _layout,
                    onFilterChanged: (id) => setState(() => _speakerFilter = id),
                    onLayoutChanged: (v) => setState(() => _layout = v),
                    onRenameSpeaker: (id) => _renameSpeaker(n, id),
                    onReassignSegment: (idx, spk) => _reassignSegment(n, idx, spk),
                    onSeek: (ms) => _seekAndPlay(n, ms),
                    onSeparate2P: () => _rerunIca(n, 2),
                  ),
                  _NoteTab.edit => UiTextArea(
                    controller: _text,
                    label: 'Transcript',
                    hint: 'Nothing was heard. Type your note here.',
                    minLines: 8,
                    maxLines: 40,
                    onChanged: _onChanged,
                  ),
                },
              Text(
                '${SpeechLanguage.of(n.lang).label}'
                '${n.icaApplied ? ' · FastICA' : ''}'
                '${n.updatedAt.isAfter(n.createdAt.add(const Duration(seconds: 5))) ? ' · edited ${formatWhen(n.updatedAt)}' : ''}',
                style: context.text.bodySmall?.copyWith(color: context.colors.textMuted),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AudioDeckCard extends StatelessWidget {
  const _AudioDeckCard({
    required this.note,
    required this.playing,
    required this.posMs,
    required this.durMs,
    required this.highlightedSpeakerId,
    required this.onTogglePlay,
    required this.onSeek,
  });

  final Note note;
  final bool playing;
  final int posMs;
  final int durMs;
  final int? highlightedSpeakerId;
  final VoidCallback onTogglePlay;
  final ValueChanged<int> onSeek;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFF0E0E11),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF25252B)),
      ),
      child: Column(
        children: [
          WaveformScrubber(
            waveform: note.waveform,
            segments: note.segments,
            positionMs: posMs,
            durationMs: durMs,
            highlightedSpeakerId: highlightedSpeakerId,
            onSeek: onSeek,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Semantics(
                button: true,
                label: playing ? 'Pause audio' : 'Play audio',
                child: Material(
                  color: const Color(0xFFD4F85A),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onTogglePlay,
                    child: SizedBox(
                      width: 42,
                      height: 42,
                      child: Icon(
                        playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        color: const Color(0xFF101114),
                        size: 24,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                formatClockMs(posMs),
                style: UiTypography.mono(fontSize: 13, color: const Color(0xFFF3F3F6)),
              ),
              Text(
                ' / ${formatClockMs(durMs)}',
                style: UiTypography.mono(fontSize: 13, color: const Color(0xFF8A8A94)),
              ),
              const Spacer(),
              if (note.isMultiSpeaker)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final id in note.speakerIds.take(3)) ...[
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: context.colors.chartColor(id),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      '${note.speakerCount}P',
                      style: UiTypography.mono(fontSize: 11, color: const Color(0xFF8A8A94)),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SummaryView extends StatelessWidget {
  const _SummaryView({
    required this.note,
    required this.summary,
    required this.groups,
    required this.onRenameSpeaker,
    required this.onFilterSpeaker,
    required this.onSeparate2P,
  });

  final Note note;
  final NoteSummary summary;
  final List<SpeakerGroup> groups;
  final ValueChanged<int> onRenameSpeaker;
  final ValueChanged<int> onFilterSpeaker;
  final VoidCallback onSeparate2P;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return UiColumn(
      gap: UiSpace.md,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiCard(
          padding: const EdgeInsets.all(UiSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Overview',
                      style: context.text.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (note.icaApplied || note.isMultiSpeaker) ...[
                    const SizedBox(width: UiSpace.sm),
                    Flexible(
                      child: UiStatusPill(
                        note.isMultiSpeaker
                            ? 'ICA · ${note.speakerCount}P'
                            : 'ICA',
                        status: UiStatus.accent,
                        dot: true,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: UiSpace.sm),
              Text(
                summary.overview.isEmpty ? 'No summary available yet.' : summary.overview,
                style: context.text.bodyMedium,
              ),
              if (summary.topics.isNotEmpty) ...[
                const SizedBox(height: UiSpace.md),
                Wrap(
                  spacing: UiSpace.xs,
                  runSpacing: UiSpace.xs,
                  children: [
                    for (final topic in summary.topics) UiTag(topic, status: UiStatus.info),
                  ],
                ),
              ],
              if (summary.actionItems.isNotEmpty) ...[
                const SizedBox(height: UiSpace.md),
                const UiDivider(),
                const SizedBox(height: UiSpace.sm),
                Text('Key points & follow-ups', style: context.text.labelLarge),
                const SizedBox(height: UiSpace.xs),
                for (final item in summary.actionItems)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.check_circle_outline_rounded, size: 16, color: colors.accent),
                        const SizedBox(width: 8),
                        Expanded(child: Text(item, style: context.text.bodySmall?.copyWith(color: colors.text))),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (groups.isNotEmpty) ...[
          Row(
            children: [
              Text('Speakers (${groups.length})', style: context.text.titleSmall),
              const Spacer(),
              if (groups.length < 2 && note.text.trim().length > 24)
                UiButton(
                  'Split 2 users (ICA)',
                  size: UiSize.sm,
                  variant: UiButtonVariant.secondary,
                  icon: Icons.groups_rounded,
                  onPressed: onSeparate2P,
                ),
            ],
          ),
          for (final g in groups)
            _SpeakerDigestCard(
              group: g,
              onRename: () => onRenameSpeaker(g.speakerId),
              onFilter: () => onFilterSpeaker(g.speakerId),
            ),
        ] else if (note.text.trim().isNotEmpty)
          UiCard(
            variant: UiCardVariant.outlined,
            padding: const EdgeInsets.all(UiSpace.md),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Run FastICA to separate this transcript into 2 speakers.',
                    style: context.text.bodySmall?.copyWith(color: colors.textMuted),
                  ),
                ),
                const SizedBox(width: UiSpace.sm),
                UiButton('Run ICA', size: UiSize.sm, onPressed: onSeparate2P),
              ],
            ),
          ),
      ],
    );
  }
}

class _SpeakerDigestCard extends StatelessWidget {
  const _SpeakerDigestCard({
    required this.group,
    required this.onRename,
    required this.onFilter,
  });

  final SpeakerGroup group;
  final VoidCallback onRename;
  final VoidCallback onFilter;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tint = colors.chartColor(group.speakerId);
    final pct = (group.share * 100).round();

    return UiCard(
      variant: UiCardVariant.outlined,
      padding: const EdgeInsets.all(UiSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(color: tint.withValues(alpha: 0.16), shape: BoxShape.circle),
                child: Center(
                  child: Text(
                    'S${group.speakerId + 1}',
                    style: UiTypography.mono(fontSize: 11, fontWeight: FontWeight.w700, color: tint),
                  ),
                ),
              ),
              const SizedBox(width: UiSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(group.label, style: context.text.titleSmall),
                    Text(
                      '$pct% share · ${group.turns.length} ${group.turns.length == 1 ? 'turn' : 'turns'} · ${group.wordCount} words',
                      style: context.text.bodySmall?.copyWith(color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              UiIconButton(
                Icons.edit_rounded,
                tooltip: 'Rename ${group.label}',
                size: UiSize.sm,
                onPressed: onRename,
              ),
            ],
          ),
          const SizedBox(height: UiSpace.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: group.share.clamp(0.05, 1.0),
              minHeight: 5,
              backgroundColor: colors.surfaceMuted,
              valueColor: AlwaysStoppedAnimation<Color>(tint),
            ),
          ),
          if (group.summary.isNotEmpty) ...[
            const SizedBox(height: UiSpace.sm),
            Text(group.summary, style: context.text.bodyMedium),
          ],
          const SizedBox(height: UiSpace.sm),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: UiSpace.xs,
                  runSpacing: UiSpace.xs,
                  children: [
                    for (final t in group.topics.take(3)) UiTag(t, color: tint),
                  ],
                ),
              ),
              UiButton(
                'Filter',
                size: UiSize.sm,
                variant: UiButtonVariant.ghost,
                icon: Icons.filter_list_rounded,
                onPressed: onFilter,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ConversationView extends StatelessWidget {
  const _ConversationView({
    required this.note,
    required this.groups,
    required this.speakerFilter,
    required this.layout,
    required this.onFilterChanged,
    required this.onLayoutChanged,
    required this.onRenameSpeaker,
    required this.onReassignSegment,
    required this.onSeek,
    required this.onSeparate2P,
  });

  final Note note;
  final List<SpeakerGroup> groups;
  final int? speakerFilter;
  final _ConversationLayout layout;
  final ValueChanged<int?> onFilterChanged;
  final ValueChanged<_ConversationLayout> onLayoutChanged;
  final ValueChanged<int> onRenameSpeaker;
  final void Function(int segmentIndex, int currentSpeakerId) onReassignSegment;
  final ValueChanged<int> onSeek;
  final VoidCallback onSeparate2P;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (note.segments.isEmpty) {
      return UiCard(
        variant: UiCardVariant.outlined,
        padding: const EdgeInsets.all(UiSpace.lg),
        child: Column(
          children: [
            Text(
              'This note does not have separated speaker segments yet.',
              style: context.text.bodyMedium?.copyWith(color: colors.textMuted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: UiSpace.md),
            UiButton('Separate speakers with ICA', icon: Icons.groups_rounded, onPressed: onSeparate2P),
          ],
        ),
      );
    }

    final turns = ConversationSummarizer.groupByTurn(note.segments);
    final filteredTurns = speakerFilter == null
        ? turns
        : [for (final t in turns) if (t.speakerId == speakerFilter) t];

    return UiColumn(
      gap: UiSpace.md,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Filter out individual users' conversations with one tap
        UiChipGroup(
          scrollable: true,
          children: [
            UiChip(
              'All (${turns.length})',
              size: UiSize.sm,
              selected: speakerFilter == null,
              onTap: () => onFilterChanged(null),
            ),
            for (final g in groups)
              UiChip(
                '${g.label} (${g.turns.length})',
                size: UiSize.sm,
                selected: speakerFilter == g.speakerId,
                avatar: Container(color: colors.chartColor(g.speakerId)),
                onTap: () => onFilterChanged(speakerFilter == g.speakerId ? null : g.speakerId),
              ),
          ],
        ),
        Row(
          children: [
            UiChoiceChips<_ConversationLayout>(
              size: UiSize.sm,
              value: layout,
              onChanged: onLayoutChanged,
              options: const [
                UiChoice(_ConversationLayout.timeline, 'Timeline', icon: Icons.view_agenda_outlined),
                UiChoice(_ConversationLayout.grouped, 'Grouped', icon: Icons.workspaces_outlined),
              ],
            ),
            const Spacer(),
            if (groups.length < 2)
              UiButton(
                'Split 2P',
                size: UiSize.sm,
                variant: UiButtonVariant.secondary,
                onPressed: onSeparate2P,
              ),
          ],
        ),
        if (layout == _ConversationLayout.timeline) ...[
          for (final t in filteredTurns)
            _TurnBubble(
              note: note,
              turn: t,
              onTapSpeaker: () => onReassignSegment(t.segmentIndices.first, t.speakerId),
              onLongPressSpeaker: () => onRenameSpeaker(t.speakerId),
              onTapTimestamp: note.hasAudio ? () => onSeek(t.startMs) : null,
            ),
        ] else ...[
          for (final g in groups)
            if (speakerFilter == null || speakerFilter == g.speakerId)
              UiCard(
                variant: UiCardVariant.outlined,
                padding: const EdgeInsets.all(UiSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.chartColor(g.speakerId),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(g.label, style: context.text.titleSmall)),
                        Text(
                          '${(g.share * 100).round()}%',
                          style: UiTypography.mono(fontSize: 12, color: colors.textMuted),
                        ),
                      ],
                    ),
                    if (g.summary.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(UiSpace.sm),
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: UiRadius.all(UiRadius.sm),
                        ),
                        child: Text(
                          g.summary,
                          style: context.text.bodySmall?.copyWith(color: colors.textMuted),
                        ),
                      ),
                    ],
                    const SizedBox(height: UiSpace.sm),
                    for (var i = 0; i < g.turns.length; i++) ...[
                      if (i > 0) const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: UiDivider()),
                      InkWell(
                        onTap: note.hasAudio ? () => onSeek(g.turns[i].startMs) : null,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              formatClockMs(g.turns[i].startMs),
                              style: UiTypography.mono(fontSize: 11, color: colors.textSubtle),
                            ),
                            const SizedBox(width: 10),
                            Expanded(child: Text(g.turns[i].text, style: context.text.bodyMedium)),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
        ],
      ],
    );
  }
}

class _TurnBubble extends StatelessWidget {
  const _TurnBubble({
    required this.note,
    required this.turn,
    required this.onTapSpeaker,
    required this.onLongPressSpeaker,
    this.onTapTimestamp,
  });

  final Note note;
  final SpeakerTurn turn;
  final VoidCallback onTapSpeaker;
  final VoidCallback onLongPressSpeaker;
  final VoidCallback? onTapTimestamp;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tint = colors.chartColor(turn.speakerId);
    return UiCard(
      variant: UiCardVariant.outlined,
      padding: const EdgeInsets.all(UiSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GestureDetector(
                onTap: onTapSpeaker,
                onLongPress: onLongPressSpeaker,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: tint),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        note.speakerLabel(turn.speakerId),
                        style: context.text.labelSmall?.copyWith(color: tint, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
              const Spacer(),
              InkWell(
                onTap: onTapTimestamp,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (onTapTimestamp != null) ...[
                        Icon(Icons.play_arrow_rounded, size: 14, color: colors.textSubtle),
                        const SizedBox(width: 2),
                      ],
                      Text(
                        formatClockMs(turn.startMs),
                        style: UiTypography.mono(fontSize: 11, color: colors.textSubtle),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(turn.text, style: context.text.bodyMedium),
        ],
      ),
    );
  }
}
