import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/workshop/workshop.dart';

import 'testing/memory_local_storage.dart';

// # «Мастерская» (шаг 16, 8.3): чтение инбокса личного домена, бейдж
// неразобранных, архив/удаление, синк-обновление. Плеер - фейк (обертка
// не проверяется здесь, только canPlay-производное).

Repository _repo() {
  final repo = Repository(localStorage: MemoryLocalStorage());
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  return repo;
}

WorkshopBloc _bloc(Repository repo) {
  final bloc = WorkshopBloc(
    repository: repo,
    captureController: ThoughtCaptureController(
      repository: repo,
      audioStore: MemoryCaptureAudioStore(),
    ),
  );
  addTearDown(bloc.close);
  return bloc;
}

/// Кладёт личный домен с контейнером и мыслями (сид).
Future<ThoughtInbox> _seedInbox(
  Repository repo,
  List<RawThought> thoughts,
) async {
  final ensured = await repo.ensurePersonalDomain(title: 'Личное');
  final inbox = ensured.inbox;
  for (final thought in thoughts) {
    final copy = inbox.copyWith();
    copy.link(to: thought);
    thought.link(from: copy);
    await repo.saveModels([copy, thought]);
  }
  return repo.thoughtInboxOf(ensured.domain)!;
}

void main() {
  test('без личного домена: пустое состояние, бейдж 0', () async {
    final repo = _repo();
    final bloc = _bloc(repo);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.domain, isNull);
    expect(bloc.state.inboxCount, 0);
    expect(bloc.state.unsorted, isEmpty);
    expect(bloc.state.archived, isEmpty);
  });

  test('инбокс читается, бейдж = неразобранные (без archived/failed)',
      () async {
    final repo = _repo();
    await _seedInbox(repo, [
      RawThought(
        id: 't1',
        source: RawThought.sourceVoice,
        status: RawThought.statusRawAudio,
        createdAt: DateTime.utc(2026, 12, 30, 12),
        audioPath: 'thoughts/t1.wav',
      ),
      RawThought(
        id: 't2',
        source: RawThought.sourceText,
        status: RawThought.statusTranscribed,
        createdAt: DateTime.utc(2026, 12, 30, 13),
        text: 'Мысль два',
      ),
      RawThought(
        id: 't3',
        source: RawThought.sourceVoice,
        status: RawThought.statusArchived,
        createdAt: DateTime.utc(2026, 12, 29),
      ),
      RawThought(
        id: 't4',
        source: RawThought.sourceVoice,
        status: RawThought.statusFailed,
        createdAt: DateTime.utc(2026, 12, 28),
      ),
    ]);
    final bloc = _bloc(repo);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(bloc.state.inbox!.id, ThoughtInbox.idFor(bloc.state.domain!.id));
    // Новые сверху.
    expect(
      bloc.state.unsorted.map((v) => v.thought.id),
      ['t2', 't1'],
    );
    // Бейдж: только неразобранные (recording/raw_audio/transcribed/classified).
    expect(bloc.state.inboxCount, 2);
    // Архив и failed - вне бейджа.
    expect(bloc.state.archived.map((v) => v.thought.id), ['t3']);
    // Бюджет: исходник один (t1), failed без файла не считается файлом.
    expect(bloc.state.audioFiles, 1);
  });

  test('доступность исходника: есть - плеер; нет - подпись', () async {
    final repo = _repo();
    await _seedInbox(repo, [
      RawThought(
        id: 'local',
        source: RawThought.sourceVoice,
        status: RawThought.statusRawAudio,
        audioPath: 'thoughts/local.wav',
        createdAt: DateTime.utc(2026, 12, 30, 9),
      ),
      // «Чужая» мысль: исходник на устройстве записи.
      RawThought(
        id: 'remote',
        source: RawThought.sourceVoice,
        status: RawThought.statusRawAudio,
        audioPath: 'thoughts/remote.wav',
        createdAt: DateTime.utc(2026, 12, 30, 10),
      ),
    ]);
    // local.wav кладём в хранилище.
    final store = MemoryCaptureAudioStore();
    await store.save(
      'thoughts/local.wav',
      Uint8List.fromList(List<int>.generate(64, (i) => i % 256)),
    );

    final bloc = WorkshopBloc(
      repository: repo,
      captureController: ThoughtCaptureController(
        repository: repo,
        audioStore: store,
      ),
    );
    addTearDown(bloc.close);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final byId = {
      for (final view in bloc.state.thoughts) view.thought.id: view,
    };
    expect(byId['local']!.canPlay, isTrue);
    expect(byId['remote']!.canPlay, isFalse);
  });

  test('архив и удаление меняют инбокс', () async {
    final repo = _repo();
    final inbox = await _seedInbox(repo, [
      RawThought(
        id: 't1',
        source: RawThought.sourceText,
        status: RawThought.statusTranscribed,
        createdAt: DateTime.utc(2026, 12, 30, 12),
        text: 'Хлеб',
      ),
    ]);
    final bloc = _bloc(repo);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.inboxCount, 1);

    // В архив: бейдж падает, мысль в секции архива.
    bloc.add(WorkshopArchived(bloc.state.unsorted.single.thought));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.inboxCount, 0);
    expect(bloc.state.archived, hasLength(1));

    // Вернуть из архива.
    bloc.add(WorkshopArchived(
      bloc.state.archived.single.thought,
      archive: false,
    ));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.inboxCount, 1);

    // Удалить: tombstone в контейнере, модель из хранилища.
    bloc.add(WorkshopDeleted(bloc.state.unsorted.single.thought));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.inboxCount, 0);
    final storage = repo.localStorage as MemoryLocalStorage;
    expect(storage.modelsMap['t1'], isNull);
    expect(inbox.children, isEmpty);
  });

  test('sync-событие мысли пересобирает состояние (revision растёт)',
      () async {
    final repo = _repo();
    await _seedInbox(repo, []);
    final bloc = _bloc(repo);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final before = bloc.state.revision;

    // Пришла новая мысль (как от синка с другого устройства).
    final inbox = repo.thoughtInboxOf(repo.personalDomain())!;
    final thought = RawThought(
      id: 'synced',
      source: RawThought.sourceText,
      status: RawThought.statusTranscribed,
      text: 'От второго устройства',
      createdAt: DateTime.utc(2026, 12, 30, 15),
    );
    final copy = inbox.copyWith();
    copy.link(to: thought);
    thought.link(from: copy);
    await repo.saveModels([copy, thought]);

    // Sync-слушатель получает событие - bloc пересобирается сам.
    repo.syncListeners.values
        .firstWhere((_) => true)
        .call(thought.id, thought);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(bloc.state.revision, greaterThan(before));
    expect(bloc.state.inboxCount, 1);
    expect(bloc.state.unsorted.single.thought.id, 'synced');
  });
}
