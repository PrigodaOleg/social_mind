import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/capture/capture_audio_store_factory.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

// # «Мастерская» (шаг 16, дизайн 6.4): инбокс контейнера личного домена.
// Источник: personalDomain() -> ThoughtInbox -> children -> getModels
// <RawThought> + sync-слушатель. Бейдж вкладки - число неразобранных
// (recording/raw_audio/transcribed/classified). Состояние со счётчиком
// эмиссий (revision) - как TimelineState.revision: Equatable глушит emit
// на deep-equal графах из кешированных инстансов.

/// Вид доступности исходника карточки (5.6): исходник есть на устройстве
/// («здесь записано») или нет («на устройстве записи» / «недоступен»).
class WorkshopThoughtView extends Equatable {
  const WorkshopThoughtView({
    required this.thought,
    required this.hasSource,
  });

  final RawThought thought;

  /// Есть ли исходник на ЭТОМ устройстве (производное UI, не документ).
  final bool hasSource;

  /// Неразобранная (бейдж и секция «Неразобранные»).
  bool get isUnsorted => const [
        RawThought.statusRecording,
        RawThought.statusRawAudio,
        RawThought.statusTranscribed,
        RawThought.statusClassified,
      ].contains(thought.status);

  /// В архиве (отдельная секция).
  bool get isArchived => thought.status == RawThought.statusArchived;

  /// Голосовая с доступным исходником - плеер (D18); иначе честная подпись.
  bool get canPlay =>
      thought.source == RawThought.sourceVoice &&
      thought.audioPath.isNotEmpty &&
      hasSource;

  @override
  List<Object?> get props => [thought, hasSource];
}

/// Состояние «Мастерской».
class WorkshopState extends Equatable {
  const WorkshopState({
    this.domain,
    this.inbox,
    this.thoughts = const <WorkshopThoughtView>[],
    this.revision = 0,
    this.sourceLookupVersion = 0,
  });

  final Domain? domain;
  final ThoughtInbox? inbox;
  final List<WorkshopThoughtView> thoughts;

  /// Счётчик эмиссий: пересборка списков UI даже на равных данных.
  final int revision;

  /// Версия опроса исходников (store.has) - выросла после обновления.
  final int sourceLookupVersion;

  /// Неразобранные - бейдж вкладки и секция сверху.
  List<WorkshopThoughtView> get unsorted =>
      thoughts.where((t) => t.isUnsorted).toList();

  /// В архиве.
  List<WorkshopThoughtView> get archived =>
      thoughts.where((t) => t.isArchived).toList();

  int get inboxCount => unsorted.length;

  /// Бюджет аудио (6.4): файлы и байты голосовых исходников.
  int get audioFiles =>
      thoughts.where((t) => t.thought.audioPath.isNotEmpty).length;

  int get audioBytes => thoughts.fold(
        0,
        (sum, t) => sum + t.thought.audioBytes,
      );

  WorkshopState copyWith({
    Domain? Function()? domain,
    ThoughtInbox? Function()? inbox,
    List<WorkshopThoughtView>? thoughts,
    int? revision,
    int? sourceLookupVersion,
  }) {
    return WorkshopState(
      domain: domain != null ? domain() : this.domain,
      inbox: inbox != null ? inbox() : this.inbox,
      thoughts: thoughts ?? this.thoughts,
      revision: revision ?? this.revision,
      sourceLookupVersion: sourceLookupVersion ?? this.sourceLookupVersion,
    );
  }

  @override
  List<Object?> get props => [
        domain,
        inbox,
        thoughts,
        revision,
        sourceLookupVersion,
      ];
}

// -- События -----------------------------------------------------------------

/// Первая сборка/пересборка по sync-событию.
class WorkshopRefreshRequested extends WorkshopEvent {
  const WorkshopRefreshRequested();
}

/// «В архив» / вернуть из архива.
class WorkshopArchived extends WorkshopEvent {
  const WorkshopArchived(this.thought, {this.archive = true});

  final RawThought thought;

  final bool archive;
}

/// Удалить мысль: tombstone в контейнере, deleteModel, исходник сразу.
class WorkshopDeleted extends WorkshopEvent {
  const WorkshopDeleted(this.thought);

  final RawThought thought;
}

abstract class WorkshopEvent {
  const WorkshopEvent();
}

class WorkshopBloc extends Bloc<WorkshopEvent, WorkshopState> {
  WorkshopBloc({
    required Repository repository,
    required ThoughtCaptureController captureController,
  })  : _repo = repository,
        _capture = captureController,
        super(const WorkshopState()) {
    on<WorkshopRefreshRequested>(_onRefresh);
    on<WorkshopArchived>(_onArchived);
    on<WorkshopDeleted>(_onDeleted);
    // Sync-слушатель: мысли и контейнер приезжают от синка - пересборка.
    _subscriberId = repository.addSyncListener(
      _onRemoteChange,
      (_, __) {},
    );
    add(const WorkshopRefreshRequested());
  }

  final Repository _repo;
  final ThoughtCaptureController _capture;
  late final int _subscriberId;

  /// Хранилище аудио КОНТРОЛЛЕРА (тот же инстанс, что пишет исходники):
  /// на VM/десктопе createPlatformAudioStore() недоступен (path_provider) -
  /// собственный инстанс bloc'а в тестах всегда отвечал «исходника нет».
  CaptureAudioStore get _store => _capture.audioStore;

  /// Хранилище аудио для UI (плеер карточки резолвит URL ТОЛЬКО через него:
  /// blob-реестр web инстанс-локален - свой инстанс вернул бы null и
  /// кнопка Play молча не играла, D15/D18).
  CaptureAudioStore get audioStore => _capture.audioStore;

  @override
  Future<void> close() {
    _repo.removeSyncListener(_subscriberId);
    return super.close();
  }

  void _onRemoteChange(String id, dynamic value) {
    if (value is RawThought || value is ThoughtInbox || value is Domain) {
      add(const WorkshopRefreshRequested());
    }
  }

  Future<void> _onRefresh(
    WorkshopRefreshRequested event,
    Emitter<WorkshopState> emit,
  ) async {
    final domain = _repo.personalDomain();
    final inbox = _repo.thoughtInboxOf(domain);
    if (domain == null || inbox == null) {
      emit(state.copyWith(
        domain: () => null,
        inbox: () => null,
        thoughts: const <WorkshopThoughtView>[],
        revision: state.revision + 1,
      ));
      return;
    }
    final models =
        _repo.getModels<RawThought>(inbox.children.keys.toList()).values;
    // Доступность исходников - опрос хранилища (быстрый: реестр/существование).
    final views = <WorkshopThoughtView>[];
    for (final thought in models) {
      var hasSource = false;
      if (thought.audioPath.isNotEmpty) {
        try {
          hasSource = await _store.has(thought.audioPath);
        } catch (_) {
          hasSource = false;
        }
      }
      views.add(WorkshopThoughtView(thought: thought, hasSource: hasSource));
    }
    views.sort((a, b) => (b.thought.createdAt ?? DateTime.utc(1970))
        .compareTo(a.thought.createdAt ?? DateTime.utc(1970)));
    emit(state.copyWith(
      domain: () => domain,
      inbox: () => inbox,
      thoughts: views,
      revision: state.revision + 1,
      sourceLookupVersion: state.sourceLookupVersion + 1,
    ));
  }

  Future<void> _onArchived(
    WorkshopArchived event,
    Emitter<WorkshopState> emit,
  ) async {
    final inbox = state.inbox;
    if (inbox == null) return;
    // Правит пользователь (владение полями 3.5): копией, не экземпляром
    // из хранилища. Возврат из архива восстанавливает статус по источнику:
    // текст - transcribed, голос - raw_audio (ждал расшифровки шага 17).
    // Классифицированные/запланированные в архив вручную не уходят (UI v1).
    final restoredStatus = event.thought.source == RawThought.sourceText
        ? RawThought.statusTranscribed
        : RawThought.statusRawAudio;
    final copy = event.thought.copyWith(
      status: event.archive
          ? RawThought.statusArchived
          : restoredStatus,
    );
    await _repo.saveModel(copy);
    add(const WorkshopRefreshRequested());
  }

  Future<void> _onDeleted(
    WorkshopDeleted event,
    Emitter<WorkshopState> emit,
  ) async {
    final inbox = state.inbox;
    if (inbox == null) return;
    await _capture.deleteThought(inbox, event.thought);
    add(const WorkshopRefreshRequested());
  }
}
