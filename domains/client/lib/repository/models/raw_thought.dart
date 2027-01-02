part of 'models.dart';

/// Голосовая или текстовая мысль до разбора конвейером (шаг 16).
///
/// Обычная модель общего конвейера (D1: `saveModels`, реестр домена, синк
/// между устройствами). Личный по месту хранения: лежит в контейнере
/// [ThoughtInbox] личного домена ([Domain.isPersonal]) - экспонирование
/// и пуш-инты её не видят (нет примесей `Schedulable`/`ContextStateNode`).
///
/// Аудио-исходник - НЕ модель (D5): файл/blob живёт на устройстве записи,
/// в документе только относительный логический путь [audioPath]
/// (`thoughts/<id>.wav`) и метаданные. Между устройствами доезжает
/// документ: у прочих устройств исходника нет (карточка «Исходник — на
/// устройстве записи»), расшифровка (шаг 17) приедет полем [transcript].
///
/// Владение полями (3.5): конвейер пишет `status`/`transcript`/`metaJson`,
/// пользователь - `text`/`markers`/ручной архив, захват - `source`,
/// `createdAt`, `audio*`, `endReason`, `parents` (после остановки не меняются).
/// Поля не пересекаются (D9) - полевой ребейз не даёт неразрешимых скаляров.
class RawThought extends Model {
  // Статусы конвейера (3.4) - СТРОКИ, не enum: новый статус старого
  // клиента не должен ронять разбор документа (аддитивная эволюция, D16).
  /// Идёт запись (оптимистичная строка создана, исходник пишется).
  static const statusRecording = 'recording';

  /// Запись остановлена, исходник на устройстве, расшифровки нет.
  static const statusRawAudio = 'raw_audio';

  /// Есть текст (машинная расшифровка шага 17 или набранный руками).
  static const statusTranscribed = 'transcribed';

  /// Разобран конвейером классификации (шаг 18).
  static const statusClassified = 'classified';

  /// Превращена в задачу/событие (шаг 20).
  static const statusScheduled = 'scheduled';

  /// Отложена пользователем; остаётся в контейнере (3.3).
  static const statusArchived = 'archived';

  /// Запись не удалась (отказ права, исключение, потеря исходника).
  static const statusFailed = 'failed';

  /// Заявка на расшифровку подана, движок работает (шаг 17): новая
  /// статус-строка, аддитивно - старый клиент показывает сырую строку (R7).
  static const statusTranscribing = 'transcribing';

  /// Захвачена голосом.
  static const sourceVoice = 'voice';

  /// Захвачена текстом (создаётся сразу `transcribed`).
  static const sourceText = 'text';

  /// Причины окончания/потери записи (3.1 [endReason]). Пусто - запись
  /// остановлена пользователем штатно.
  static const endReasonCall = 'call';
  static const endReasonBackground = 'background';
  static const endReasonCrash = 'crash';
  static const endReasonLimit = 'limit';
  static const endReasonError = 'error';
  static const endReasonLost = 'lost';

  RawThought({
    super.id,
    super.title,
    super.description,
    this.source = '',
    this.status = '',
    this.createdAt,
    this.text = '',
    this.transcript = '',
    this.audioPath = '',
    this.durationMs = 0,
    this.audioBytes = 0,
    this.audioSampleRate = 16000,
    this.audioChannels = 1,
    List<String>? markers,
    this.endReason = '',
    this.metaJson = '',
  }) : markers = markers ?? <String>[];

  RawThought.fromJson(super.json)
      : source = (json['source'] ?? '') as String,
        status = (json['status'] ?? '') as String,
        createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? ''),
        text = (json['text'] ?? '') as String,
        transcript = (json['transcript'] ?? '') as String,
        audioPath = (json['audioPath'] ?? '') as String,
        durationMs = (json['durationMs'] as num?)?.toInt() ?? 0,
        audioBytes = (json['audioBytes'] as num?)?.toInt() ?? 0,
        audioSampleRate = (json['audioSampleRate'] as num?)?.toInt() ?? 16000,
        audioChannels = (json['audioChannels'] as num?)?.toInt() ?? 1,
        markers = [
          // Незнакомые поля игнорируются, отсутствующие - умолчания;
          // marker - скалярная строка (М1), malformed остаётся строкой
          // и отфильтровывается геттером [parsedMarkers].
          for (final marker in (json['markers'] ?? []) as List)
            marker?.toString() ?? '',
        ],
        endReason = (json['endReason'] ?? '') as String,
        metaJson = (json['metaJson'] ?? '') as String,
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = 'RawThought';

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]): маркеры.
  /// Только скалярные строковые списки - транспорт пишет списки строками
  /// (М1, дизайн 2.1).
  static const jsonListPaths = ['markers'];

  /// Голос или текст: [sourceVoice]/[sourceText].
  final String source;

  /// Статус конвейера (3.4): [statusRecording] → [statusRawAudio] →
  /// [statusTranscribed] → [statusClassified] → [statusScheduled]/архив;
  /// [statusFailed] - не записалось.
  final String status;

  /// Когда мысль создана (захват пишет один раз, дальше не трогает).
  final DateTime? createdAt;

  /// Набранный текст (source = text); пользователь.
  final String text;

  /// Машинная расшифровка (шаг 17, source = voice); конвейер.
  final String transcript;

  /// Логический путь исходника `thoughts/<id>.wav` (не модель, D5):
  /// на IO - относительно Application Support, на web - ключ реестра
  /// blob'ов. Пусто - аудио нет (текст, удалённый исходник).
  final String audioPath;

  /// Длительность из заголовка WAV (IO) или по размеру и конфигурации (web).
  final int durationMs;

  /// Размер исходника в байтах.
  final int audioBytes;

  /// Фактическая частота сэмплов (платформа может подменить конфиг).
  final int audioSampleRate;

  /// Фактическое число каналов.
  final int audioChannels;

  /// Маркеры ветвления (D2, М1): `kind:atMs`, виды [ThoughtMarker.kinds],
  /// `atMs` - смещение от старта записи в мс. Скалярные строки - транспорт
  /// пишет списки строками.
  final List<String> markers;

  /// Почему запись закончилась или потерялась ([endReason*]); пусто -
  /// штатная остановка пользователем.
  final String endReason;

  /// Мета конвейера по стадиям (шаг 17, дизайн 4.1): JSON-строка, ключи
  /// по стадиям (`stt` - 17, `cls` - 18), каждая стадия пишет read-modify-
  /// write. Умолчание '' - поле аддитивное: незнакомое поле старым клиентом
  /// игнорируется (models_test). Новых методов хранилища не требует -
  /// `ModelBox.modelData` хранит сериализованный JSON.
  final String metaJson;

  /// Маркеры, разобранные в [ThoughtMarker]: malformed-строки и строки
  /// неизвестного вида отфильтровываются (геттер - не поле документа).
  List<ThoughtMarker> get parsedMarkers => [
        for (final marker in markers) if (ThoughtMarker.tryParse(marker) != null)
          ThoughtMarker.tryParse(marker)!,
      ];

  /// Есть ли машинная расшифровка (source = voice).
  bool get hasTranscript => transcript.trim().isNotEmpty;

  /// Текст для предпросмотра карточки: набранный или расшифрованный.
  String get previewText => text.trim().isNotEmpty ? text.trim() : transcript.trim();

  RawThought copyWith({
    String? id,
    String? title,
    String? description,
    String? source,
    String? status,
    DateTime? createdAt,
    String? text,
    String? transcript,
    String? audioPath,
    int? durationMs,
    int? audioBytes,
    int? audioSampleRate,
    int? audioChannels,
    List<String>? markers,
    String? endReason,
    String? metaJson,
  }) {
    // Связи переносятся копией из Model.copyWithLinks: маршрутизация синка
    // (Repository._getParent -> кластер домена через контейнер) идет по
    // parents, копия без связей писалась бы сиротой в хранилище юзера.
    return copyWithLinks(RawThought(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      source: source ?? this.source,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
      text: text ?? this.text,
      transcript: transcript ?? this.transcript,
      audioPath: audioPath ?? this.audioPath,
      durationMs: durationMs ?? this.durationMs,
      audioBytes: audioBytes ?? this.audioBytes,
      audioSampleRate: audioSampleRate ?? this.audioSampleRate,
      audioChannels: audioChannels ?? this.audioChannels,
      markers: markers ?? List<String>.from(this.markers),
      endReason: endReason ?? this.endReason,
      metaJson: metaJson ?? this.metaJson,
    ));
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll({
      'source': source,
      'status': status,
      'createdAt': createdAt?.toIso8601String(),
      'text': text,
      'transcript': transcript,
      'audioPath': audioPath,
      'durationMs': durationMs,
      'audioBytes': audioBytes,
      'audioSampleRate': audioSampleRate,
      'audioChannels': audioChannels,
      'markers': markers,
      'endReason': endReason,
      'metaJson': metaJson,
    });

  @override
  List<Object> get props => super.props + [
        source,
        status,
        createdAt?.millisecondsSinceEpoch ?? -1,
        text,
        transcript,
        audioPath,
        durationMs,
        audioBytes,
        audioSampleRate,
        audioChannels,
        markers,
        endReason,
        metaJson,
      ];
}

/// Маркер ветвления мысли (D2): вид + смещение от старта записи.
///
/// Документ хранит маркеры строками `kind:atMs` (М1); этот класс - типовая
/// обертка для чтения/UI. `tryParse` возвращает null для malformed-строк и
/// видов вне [kinds] (новый вид старого клиента не роняет разбор: строка
/// остаётся в документе, геттер [RawThought.parsedMarkers] её отфильтрует).
class ThoughtMarker extends Equatable {
  /// «Ветка» - развилка мысли (дуга влево).
  static const kindBranch = 'branch';

  /// «Важно/Суть» (дуга вверх).
  static const kindImportant = 'important';

  /// «Вопрос» (дуга вправо).
  static const kindQuestion = 'question';

  /// Виды маркеров шага 16 (дуги оверлея захвата).
  static const kinds = <String>[kindBranch, kindImportant, kindQuestion];

  const ThoughtMarker({required this.kind, required this.atMs});

  final String kind;

  /// Смещение от старта записи, мс (таймкод - момент входа пальца в дугу).
  final int atMs;

  /// Форма в документе: `kind:atMs`.
  String encode() => '$kind:$atMs';

  static ThoughtMarker? tryParse(String value) {
    final separator = value.indexOf(':');
    if (separator <= 0) return null;
    final kind = value.substring(0, separator);
    if (!kinds.contains(kind)) return null;
    final at = int.tryParse(value.substring(separator + 1));
    if (at == null || at < 0) return null;
    return ThoughtMarker(kind: kind, atMs: at);
  }

  @override
  List<Object?> get props => [kind, atMs];
}
