/// Воркер-изолят whisper (шаг 17, дизайн 3.4): длинноживущий, модель в
/// памяти до опустошения очереди + 30 с простоя. Указатель контекста живёт
/// только в воркере; отмена — флаг шима (`whisper_set_abort_callback`), НЕ
/// isolate.kill: убитый изолят не выполнит whisper_free — утечка ~300 МБ (D9).
///
/// Протокол (SendPort/ReceivePort):
///   → ['init', path]                          ← ['ready'] | ['initFailed', reason]
///   → ['transcribe', id, pcm, language, threads]   (language 'ru'|'en'|'auto')
///                                             ← ['done', id, result-map]
///                                             | ['failed', id, code]
///                                             | ['aborted', id]
///   → ['abort']      — флаг шима: текущий whisper_full прерывается
///   → ['free']       — воркер освобождает контекст и умирает (['dead']).
///
/// RG1: текст едет только в result-map 'done' → стадия → документ; логи
/// текст не печатают.
library;

import 'dart:async';
import 'dart:ffi' as dffi;
import 'dart:isolate';
import 'dart:typed_data';

import 'stt_engine.dart';
import 'stt_language.dart';
import 'whisper_ffi.dart';

/// Параметры whisper v1 (дизайн 3.4 + корректировка спайка 8.4, п.1):
const int kMaxThreads = 8; // n_threads = min(8, cores) — было min(4, cores)
const double kNoSpeechThold = 0.6;
const int kLangDetectSamples = 16000 * 30; // первые 30 с

const SttLanguageResolver resolver = SttLanguageResolver();

/// Время жизни воркера после опустошения очереди (контекст ~+200–560 МБ).
const Duration kWorkerIdleLifetime = Duration(seconds: 30);

class WhisperOutput {
  const WhisperOutput({
    required this.text,
    required this.segments,
    required this.lang,
    required this.confidence,
    required this.engineMs,
  });

  final String text;
  final List<SttSegment> segments;
  final String lang;
  final double confidence;
  final int engineMs;
}

class SttWorker {
  SttWorker._(this._isolate, this._toWorker, this._replyPort)
      : _dead = Completer<void>() {
    _replyPort.listen(_onReply);
    _bumpIdle();
  }

  final Isolate _isolate;
  final SendPort _toWorker;
  final ReceivePort _replyPort;
  final Completer<void> _dead;
  Timer _idleTimer = Timer(Duration.zero, () {});
  bool _disposed = false;
  bool _ready = false;
  final Completer<void> _readyOnce = Completer<void>();

  final Map<int, _Pending> _pending = {};

  static Future<SttWorker> spawn() async {
    final handshake = ReceivePort();
    final replies = ReceivePort();
    final isolate =
        await Isolate.spawn(_workerMain, [handshake.sendPort, replies.sendPort]);
    final toWorker = await handshake.first as SendPort;
    handshake.close();
    return SttWorker._(isolate, toWorker, replies);
  }

  /// Инициализация модели (лениво — после пред-чека энергии, 3.5.5).
  Future<void> ensureInit(String modelPath) async {
    _bumpIdle();
    if (_ready) return;
    if (_readyOnce.isCompleted) return;
    _toWorker.send(['init', modelPath]);
    await _readyOnce.future;
  }

  /// Возвращает результат или null при отмене ('aborted'); бросает
  /// StateError при сбое движка ('failed').
  Future<WhisperOutput?> transcribe({
    required Float32List pcm,
    required String language,
    required String uiLanguage,
    required int threads,
    required SttCancel cancel,
  }) {
    _bumpIdle();
    final pending = _Pending(cancel);
    _pending[pending.id] = pending;
    _toWorker.send(['transcribe', pending.id, pcm, language, threads, uiLanguage]);
    return pending.completer.future;
  }

  /// Флаг шима: текущий whisper_full вернёт ошибку → воркер ответит aborted.
  void abort() {
    _bumpIdle();
    _toWorker.send(['abort']);
  }

  void _bumpIdle() {
    _idleTimer.cancel();
    _idleTimer = Timer(kWorkerIdleLifetime, dispose);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _idleTimer.cancel();
    // Сначала флаг шима: если whisper_full ещё едет в соседнем изоляте,
    // прерываем (native-ответ может не успеть — pendings завершаем сами).
    try {
      _toWorker.send(['abort']);
      _toWorker.send(['free']);
    } catch (_) {}
    for (final pending in _pending.values) {
      pending.completer.complete(null);
    }
    _pending.clear();
    try {
      await _dead.future.timeout(const Duration(seconds: 2), onTimeout: () {});
    } catch (_) {}
    _replyPort.close();
    _isolate.kill(priority: Isolate.beforeNextEvent);
  }

  void _onReply(dynamic message) {
    if (_disposed) return;
    if (message is! List || message.isEmpty) return;
    final op = message[0] as String;
    switch (op) {
      case 'ready':
        _bumpIdle();
        _ready = true;
        _readyOnce.complete();
      case 'initFailed':
        _readyOnce.completeError(StateError('${message.length > 1 ? message[1] : 'init failed'}'));
      case 'done':
        _bumpIdle();
        final pending = _pending.remove(message[1] as int);
        if (pending == null) return;
        final map = (message[2] as Map).cast<String, Object?>();
        pending.completer.complete(WhisperOutput(
          text: map['text'] as String? ?? '',
          segments: [
            for (final seg in (map['segments'] as List? ?? []))
              SttSegment(
                text: ((seg as Map)['text'] ?? '') as String,
                t0Ms: ((seg)['t0'] as num?)?.toInt() ?? 0,
                t1Ms: ((seg)['t1'] as num?)?.toInt() ?? 0,
                p: ((seg)['p'] as num?)?.toDouble(),
              ),
          ],
          lang: map['lang'] as String? ?? '',
          confidence: (map['p'] as num?)?.toDouble() ?? 0,
          engineMs: (map['ms'] as num?)?.toInt() ?? 0,
        ));
      case 'failed':
        _bumpIdle();
        final pending = _pending.remove(message[1] as int);
        if (pending == null) return;
        pending.completer
            .completeError(StateError('${message.length > 2 ? message[2] : 'failed'}'));
      case 'aborted':
        _bumpIdle();
        final pending = _pending.remove(message[1] as int);
        if (pending == null) return;
        pending.completer.complete(null);
      case 'dead':
        _dead.complete();
      default:
        break;
    }
  }
}

class _Pending {
  _Pending(this.cancel)
      : id = _nextId++,
        completer = Completer<WhisperOutput?>();

  static int _nextId = 0;

  final int id;
  final SttCancel cancel;
  final Completer<WhisperOutput?> completer;
}

/// Точка входа воркер-изолята: держит контекст whisper, слушает команды.
Future<void> _workerMain(List<SendPort> ports) async {
  final handshake = ports[0];
  final mainPort = ports[1];
  final inbox = ReceivePort();
  handshake.send(inbox.sendPort);

  final native = WhisperFfi.instance;
  if (native == null) {
    mainPort.send(['initFailed', 'no native library']);
    return;
  }
  dffi.Pointer<dffi.Void>? ctx;

  await for (final message in inbox) {
    final cmd = message as List;
    switch (cmd[0] as String) {
      case 'init':
        final opened = native.init(cmd[1] as String);
        if (opened == null) {
          mainPort.send(['initFailed', 'whisper_init failed (model corrupt?)']);
        } else {
          ctx = opened;
          mainPort.send(['ready']);
        }
      case 'transcribe':
        final id = cmd[1] as int;
        final pcm = cmd[2] as Float32List;
        final language = cmd[3] as String;
        final threads = ((cmd[4] as num?)?.toInt() ?? kMaxThreads).clamp(1, kMaxThreads);
        final uiLanguage = cmd.length > 5 ? cmd[5] as String : 'ru';
        if (ctx == null) {
          mainPort.send(['failed', id, 'not initialized']);
          break;
        }
        // Язык (2.8): 'auto' — ограниченный детект по первым 30 с, только
        // p_ru/p_en, С ПОРОГАМИ (argmax >= 0.2, |diff| >= 0.10) и запасом в
        // язык интерфейса; одиночное множество — принудительный язык.
        // 'auto' в whisper_full не подаётся НИКОГДА (полный автодетект
        // по всем языкам запрещён дизайном).
        int langId;
        String actualLang;
        if (language == 'auto') {
          final detect = native.langDetect(
              ctx,
              pcm.length > kLangDetectSamples
                  ? Float32List.fromList(pcm.sublist(0, kLangDetectSamples))
                  : pcm,
              threads);
          actualLang = detect == null
              ? (uiLanguage == 'en' ? 'en' : 'ru')
              : resolver.chooseFromDetect(SttLanguageSetting.auto,
                  pRu: detect.pRu, pEn: detect.pEn, uiLanguage: uiLanguage);
          langId = native.langId(actualLang);
          if (langId < 0) {
            langId = native.langId('ru'); // недостижимо для ru/en, guard
          }
        } else {
          langId = native.langId(language);
          actualLang = language;
        }
        final out = Int64Out();
        final rc = native.full(ctx, pcm, langId, threads, kNoSpeechThold, out);
        if (rc == -2) {
          mainPort.send(['aborted', id]);
        } else if (rc != 0) {
          mainPort.send(['failed', id, 'whisper_full rc=$rc']);
        } else {
          final n = native.nSegments(ctx);
          final segments = <Map<String, Object?>>[];
          var sumP = 0.0;
          final text = StringBuffer();
          for (var i = 0; i < n; i++) {
            final p = native.segP(ctx, i);
            final segText = native.segText(ctx, i);
            segments.add({
              'text': segText,
              't0': native.segT0(ctx, i),
              't1': native.segT1(ctx, i),
              'p': p,
            });
            text.write(segText);
            sumP += p;
          }
          mainPort.send([
            'done',
            id,
            <String, Object?>{
              'text': text.toString().trim(),
              'segments': segments,
              'lang': actualLang,
              'p': n > 0 ? sumP / n : 0.0,
              'ms': out.value,
            },
          ]);
        }
      case 'abort':
        whisperAbortSet(1);
      case 'free':
        if (ctx != null) native.free(ctx);
        ctx = null;
        whisperAbortSet(0);
        mainPort.send(['dead']);
        return;
    }
  }
}

