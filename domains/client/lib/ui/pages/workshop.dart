import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' show DateFormat, Intl;
import 'package:kinnee/capture/capture_audio_store_factory.dart';
import 'package:kinnee/capture/thought_player.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/state.dart';

import '../capture/capture_overlay.dart' show CaptureOverlay;
import '../keys.dart';
import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart' show TimelinePalette;

/// «Мастерская» (шаг 16, 6.4): инбокс контейнера личного домена. Секции
/// «Неразобранные» / «Архив», карточки с минимальным плеером, действия
/// «В архив» / «Удалить»; колонтитул — бюджет аудио. Свайпы «в Задачу»,
/// деревья — шаги 18–20.
class WorkshopPage extends StatelessWidget {
  const WorkshopPage(this.repository, {super.key});

  static const routeName = '/workshop';

  final Repository repository;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => WorkshopBloc(
        repository: repository,
        captureController: context.read<CaptureBloc>().controller,
      )..add(const WorkshopRefreshRequested()),
      child: const _WorkshopView(),
    );
  }
}

class _WorkshopView extends StatelessWidget {
  const _WorkshopView();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    // Локали DateFormat (init) — грабля «DateFormat вне таймлайна».
    return Scaffold(
      appBar: AppBar(title: Text(l.workshopTitle)),
      body: BlocBuilder<WorkshopBloc, WorkshopState>(
        builder: (context, state) {
          if (state.domain == null || state.inbox == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l.workshopEmpty,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: TimelinePalette.of(Theme.of(context).brightness)
                        .textSecondary,
                  ),
                ),
              ),
            );
          }
          final unsorted = state.unsorted;
          final archived = state.archived;
          return ListView(
            key: UiKeys.workshopList,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              if (unsorted.isNotEmpty) ...[
                _SectionHeader(label: l.workshopInboxSection),
                for (final view in unsorted)
                  _ThoughtCard(
                    key: UiKeys.workshopTile(view.thought.id),
                    view: view,
                  ),
              ],
              if (archived.isNotEmpty) ...[
                _SectionHeader(label: l.workshopArchiveSection),
                for (final view in archived)
                  _ThoughtCard(
                    key: UiKeys.workshopTile(view.thought.id),
                    view: view,
                  ),
              ],
              if (unsorted.isEmpty && archived.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text(
                      l.workshopEmpty,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: TimelinePalette.of(
                          Theme.of(context).brightness,
                        ).textSecondary,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              // Бюджет аудио (6.4): «Аудио: N файлов · M МБ».
              Text(
                l.workshopAudioBudget(
                  state.audioFiles,
                  _formatBytes(state.audioBytes),
                ),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: TimelinePalette.of(Theme.of(context).brightness)
                      .textSecondary,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${bytes ~/ 1024} КБ';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Text(
        label,
        style: TextStyle(
          color: TimelinePalette.of(Theme.of(context).brightness)
              .textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Карточка мысли: источник, время, длительность, чипы маркеров, статус,
/// причина обрыва, предпросмотр, «не подтверждено», плеер, действия.
class _ThoughtCard extends StatefulWidget {
  const _ThoughtCard({super.key, required this.view});

  final WorkshopThoughtView view;

  @override
  State<_ThoughtCard> createState() => _ThoughtCardState();
}

class _ThoughtCardState extends State<_ThoughtCard> {
  ThoughtPlayer? _player;
  StreamSubscription<void>? _playerSub;
  bool _playing = false;

  WorkshopThoughtView get view => widget.view;
  RawThought get thought => view.thought;

  @override
  void dispose() {
    _playerSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  void _togglePlay() {
    if (!view.canPlay) return;
    if (_player == null) {
      // URL резолвит хранилище аудио (blob web / файл IO).
      () async {
        final store = createPlatformAudioStore();
        final url = await store.url(thought.audioPath);
        if (url == null || !mounted) return;
        final player = ThoughtPlayer.forUrl(url);
        _player = player;
        _playerSub = player.changes.listen((_) {
          if (mounted) {
            setState(() => _playing = player.playing);
          }
        });
        await player.toggle();
      }();
      return;
    }
    _player!.toggle();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    // Данные локали intl инициализируем на месте (идемпотентно, как в
    // week_strip): страница может открыться до первого таймлайна
    // (грабля AGENTS «DateFormat вне таймлайна»).
    initializeDateFormatting(Intl.getCurrentLocale());
    final createdAt = thought.createdAt;
    final time = createdAt != null
        // Локальное время устройства — как в лентах проекта.
        ? DateFormat('d MMM, HH:mm').format(createdAt.toLocal())
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  thought.source == RawThought.sourceVoice
                      ? Icons.mic_none
                      : Icons.notes,
                  size: 16,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  time,
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                ),
                if (thought.durationMs > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    CaptureOverlay.formatDuration(thought.durationMs),
                    style:
                        TextStyle(fontSize: 12, color: palette.textSecondary),
                  ),
                ],
                const Spacer(),
                // «Не подтверждено» (docs/ai/11).
                if (thought.sync != SyncStatus.synced)
                  Icon(Icons.cloud_off,
                      size: 14, color: palette.textSecondary),
                const SizedBox(width: 8),
                Text(
                  _statusLabel(l),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: thought.status == RawThought.statusFailed
                        ? Theme.of(context).colorScheme.error
                        : palette.textSecondary,
                  ),
                ),
              ],
            ),
            if (thought.endReason.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _endReasonLabel(l),
                style: TextStyle(
                  fontSize: 12,
                  color: palette.textSecondary,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
            // Предпросмотр текста/транскрипта.
            if (thought.previewText.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                thought.previewText,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.textPrimary, fontSize: 14),
              ),
            ],
            // Чипы маркеров.
            if (thought.parsedMarkers.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final marker in thought.parsedMarkers)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: palette.chipBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: palette.border),
                      ),
                      child: Text(
                        '${_markerLabel(l, marker.kind)} '
                        '${CaptureOverlay.formatDuration(marker.atMs)}',
                        style: TextStyle(
                            fontSize: 11, color: palette.textSecondary),
                      ),
                    ),
                ],
              ),
            ],
            // Плеер (D18) или честная подпись об исходнике.
            if (thought.source == RawThought.sourceVoice &&
                thought.audioPath.isNotEmpty) ...[
              const SizedBox(height: 8),
              if (view.canPlay)
                Row(
                  children: [
                    IconButton(
                      key: UiKeys.workshopTilePlay(thought.id),
                      visualDensity: VisualDensity.compact,
                      onPressed: _togglePlay,
                      icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                    ),
                    Text(
                      _playing
                          ? l.workshopPlaying
                          : l.workshopPlayA11y,
                      style: TextStyle(
                          fontSize: 12, color: palette.textSecondary),
                    ),
                  ],
                )
              else
                Text(
                  l.workshopSourceUnavailable,
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.textSecondary,
                    fontStyle: FontStyle.italic,
                  ),
                ),
            ],
            // Действия v1: «В архив» / «Удалить».
            const SizedBox(height: 4),
            Row(
              children: [
                TextButton(
                  key: UiKeys.workshopTileArchive(thought.id),
                  onPressed: () => context.read<WorkshopBloc>().add(
                        WorkshopArchived(
                          thought,
                          archive: !view.isArchived,
                        ),
                      ),
                  child: Text(
                    view.isArchived
                        ? l.workshopUnarchiveAction
                        : l.workshopArchiveAction,
                  ),
                ),
                TextButton(
                  key: UiKeys.workshopTileDelete(thought.id),
                  onPressed: () => context
                      .read<WorkshopBloc>()
                      .add(WorkshopDeleted(thought)),
                  child: Text(l.workshopDeleteAction),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void initializeDateFormatting(BuildContext context) {
    // Данные локалей intl грузит первым построенный таймлайн; страница
    // может открыться до него (грабля AGENTS «DateFormat вне таймлайна»).
    if (!_dateFormatInitialized) {
      DateFormat('d MMM, HH:mm').format(DateTime.now());
      _dateFormatInitialized = true;
    }
  }

  bool _dateFormatInitialized = false;

  String _statusLabel(AppLocalizations l) => switch (thought.status) {
        RawThought.statusRecording => l.thoughtStatusRecording,
        RawThought.statusRawAudio => l.thoughtStatusWaiting,
        RawThought.statusTranscribed => l.thoughtStatusTranscribed,
        RawThought.statusClassified => l.thoughtStatusClassified,
        RawThought.statusScheduled => l.thoughtStatusScheduled,
        RawThought.statusArchived => l.thoughtStatusArchived,
        RawThought.statusFailed => l.thoughtStatusFailed,
        _ => thought.status,
      };

  String _endReasonLabel(AppLocalizations l) => switch (thought.endReason) {
        RawThought.endReasonCall => l.thoughtEndReasonCall,
        RawThought.endReasonBackground => l.thoughtEndReasonBackground,
        RawThought.endReasonCrash => l.thoughtEndReasonCrash,
        RawThought.endReasonLimit => l.thoughtEndReasonLimit,
        RawThought.endReasonError => l.thoughtEndReasonError,
        RawThought.endReasonLost => l.thoughtEndReasonLost,
        _ => '',
      };

  String _markerLabel(AppLocalizations l, String kind) => switch (kind) {
        'branch' => l.captureMarkerBranch,
        'important' => l.captureMarkerImportant,
        'question' => l.captureMarkerQuestion,
        _ => kind,
      };
}
