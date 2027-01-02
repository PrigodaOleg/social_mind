/// dart:ffi-байндинг C-шима kinnee_stt (packages/stt). Рукописный
/// вместо вывода ffigen: поверхность — 11 функций над скалярами, шим прячет
/// `whisper_full_params` (раскладка меняется между версиями — пин v1.7.6
/// в CMakeLists.txt). Загружается только на Android; прочие платформы —
/// [WhisperFfi.unavailable] (iOS xcframework — PR 3).
library;

import 'dart:convert';
import 'dart:ffi' as dffi;

import 'package:ffi/ffi.dart' as pffi;
import 'package:flutter/foundation.dart';

typedef _InitNative = dffi.Pointer<dffi.Void> Function(dffi.Pointer<dffi.Uint8>);
typedef _InitDart = dffi.Pointer<dffi.Void> Function(dffi.Pointer<dffi.Uint8>);
typedef _FreeNative = dffi.Void Function(dffi.Pointer<dffi.Void>);
typedef _FreeDart = void Function(dffi.Pointer<dffi.Void>);
typedef _AbortSetNative = dffi.Void Function(dffi.Int);
typedef _AbortSetDart = void Function(int);
typedef _LangDetectNative = dffi.Int Function(dffi.Pointer<dffi.Void>,
    dffi.Pointer<dffi.Float>, dffi.Int, dffi.Int, dffi.Pointer<dffi.Float>,
    dffi.Pointer<dffi.Float>);
typedef _LangDetectDart = int Function(dffi.Pointer<dffi.Void>,
    dffi.Pointer<dffi.Float>, int, int, dffi.Pointer<dffi.Float>,
    dffi.Pointer<dffi.Float>);
typedef _FullNative = dffi.Int Function(
    dffi.Pointer<dffi.Void>,
    dffi.Pointer<dffi.Float>,
    dffi.Int,
    dffi.Int,
    dffi.Int,
    dffi.Float,
    dffi.Pointer<dffi.Int64>);
typedef _FullDart = int Function(dffi.Pointer<dffi.Void>, dffi.Pointer<dffi.Float>,
    int, int, int, double, dffi.Pointer<dffi.Int64>);
typedef _NSegNative = dffi.Int Function(dffi.Pointer<dffi.Void>);
typedef _NSegDart = int Function(dffi.Pointer<dffi.Void>);
typedef _SegTextNative = dffi.Pointer<dffi.Uint8> Function(
    dffi.Pointer<dffi.Void>, dffi.Int);
typedef _SegTextDart = dffi.Pointer<dffi.Uint8> Function(
    dffi.Pointer<dffi.Void>, int);
typedef _SegI64Native = dffi.Int64 Function(dffi.Pointer<dffi.Void>, dffi.Int);
typedef _SegI64Dart = int Function(dffi.Pointer<dffi.Void>, int);
typedef _SegFNative = dffi.Float Function(dffi.Pointer<dffi.Void>, dffi.Int);
typedef _SegFDart = double Function(dffi.Pointer<dffi.Void>, int);
typedef _LangIdNative = dffi.Int Function(dffi.Pointer<dffi.Uint8>);
typedef _LangIdDart = int Function(dffi.Pointer<dffi.Uint8>);

class WhisperFfi {
  WhisperFfi._(this._lib) {
    _init = _lib
        .lookupFunction<_InitNative, _InitDart>('kinnee_stt_init');
    _free = _lib
        .lookupFunction<_FreeNative, _FreeDart>('kinnee_stt_free');
    _abortSet = _lib
        .lookupFunction<_AbortSetNative, _AbortSetDart>('kinnee_stt_abort_set');
    _langDetect = _lib
        .lookupFunction<_LangDetectNative, _LangDetectDart>('kinnee_stt_lang_detect');
    _full = _lib.lookupFunction<_FullNative, _FullDart>('kinnee_stt_full');
    _nSegments = _lib
        .lookupFunction<_NSegNative, _NSegDart>('kinnee_stt_n_segments');
    _segText = _lib
        .lookupFunction<_SegTextNative, _SegTextDart>('kinnee_stt_seg_text');
    _segT0 =
        _lib.lookupFunction<_SegI64Native, _SegI64Dart>('kinnee_stt_seg_t0');
    _segT1 =
        _lib.lookupFunction<_SegI64Native, _SegI64Dart>('kinnee_stt_seg_t1');
    _segP = _lib.lookupFunction<_SegFNative, _SegFDart>('kinnee_stt_seg_p');
    _langId =
        _lib.lookupFunction<_LangIdNative, _LangIdDart>('kinnee_stt_lang_id');
  }

  final dffi.DynamicLibrary _lib;

  late final _InitDart _init;
  late final _FreeDart _free;
  late final _AbortSetDart _abortSet;
  late final _LangDetectDart _langDetect;
  late final _FullDart _full;
  late final _NSegDart _nSegments;
  late final _SegTextDart _segText;
  late final _SegI64Dart _segT0;
  late final _SegI64Dart _segT1;
  late final _SegFDart _segP;
  late final _LangIdDart _langId;

  static WhisperFfi? _instance;

  /// Android: `libkinnee_stt.so` из FFI-плагина. Прочие платформы — null
  /// (UnavailableSttEngine); MissingPlugin/сборка без натива — null, не краш.
  static WhisperFfi? get instance {
    if (_instance != null) return _instance;
    if (kIsWeb) return null;
    try {
      final lib = _open();
      if (lib == null) return null;
      return _instance = WhisperFfi._(lib);
    } catch (_) {
      return null;
    }
  }

  static dffi.DynamicLibrary? _open() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return dffi.DynamicLibrary.open('libkinnee_stt.so');
    }
    return null; // iOS — PR 3 (xcframework); desktop — нет движка (D13).
  }

  dffi.Pointer<dffi.Void>? init(String modelPath) {
    final units = utf8.encode(modelPath);
    final p = callocAllocate<dffi.Uint8>(units.length + 1);
    p.asTypedList(units.length + 1)
        .setRange(0, units.length, units);
    p[units.length] = 0;
    try {
      final ctx = _init(p);
      return ctx == dffi.nullptr ? null : ctx;
    } finally {
      callocFree(p);
    }
  }

  void free(dffi.Pointer<dffi.Void> ctx) => _free(ctx);

  void abortSet(int flag) => _abortSet(flag);

  /// Возвращает (pRu, pEn) или null при ошибке.
  ({double pRu, double pEn})? langDetect(
      dffi.Pointer<dffi.Void> ctx, Float32List pcm, int threads) {
    final pcmP = callocAllocate<dffi.Float>(pcm.length * 4);
    pcmP.asTypedList(pcm.length).setAll(0, pcm);
    final ruP = callocAllocate<dffi.Float>(4);
    final enP = callocAllocate<dffi.Float>(4);
    try {
      final rc = _langDetect(ctx, pcmP, pcm.length, threads, ruP, enP);
      if (rc != 0) return null;
      return (pRu: ruP[0], pEn: enP[0]);
    } finally {
      callocFree(pcmP);
      callocFree(ruP);
      callocFree(enP);
    }
  }

  /// 0 — успех, -1 — ошибка, -2 — прервано.
  int full(dffi.Pointer<dffi.Void> ctx, Float32List pcm, int langId, int threads,
      double noSpeechThold, Int64Out outMs) {
    final pcmP = callocAllocate<dffi.Float>(pcm.length * 4);
    pcmP.asTypedList(pcm.length).setAll(0, pcm);
    final msP = callocAllocate<dffi.Int64>(8);
    try {
      final rc =
          _full(ctx, pcmP, pcm.length, langId, threads, noSpeechThold, msP);
      outMs.value = msP[0];
      return rc;
    } finally {
      callocFree(pcmP);
      callocFree(msP);
    }
  }

  int nSegments(dffi.Pointer<dffi.Void> ctx) => _nSegments(ctx);

  String segText(dffi.Pointer<dffi.Void> ctx, int i) {
    final p = _segText(ctx, i);
    if (p == dffi.nullptr) return '';
    return utf8.decode(p.cast<dffi.Uint8>().asTypedList(_strlen(p)),
        allowMalformed: true);
  }

  int segT0(dffi.Pointer<dffi.Void> ctx, int i) => _segT0(ctx, i);

  int segT1(dffi.Pointer<dffi.Void> ctx, int i) => _segT1(ctx, i);

  double segP(dffi.Pointer<dffi.Void> ctx, int i) => _segP(ctx, i);

  int langId(String code) {
    final units = utf8.encode(code);
    final p = callocAllocate<dffi.Uint8>(units.length + 1);
    p.asTypedList(units.length + 1).setRange(0, units.length, units);
    p[units.length] = 0;
    try {
      return _langId(p);
    } finally {
      callocFree(p);
    }
  }
}

/// Выходной параметр «время whisper_full, мс».
int _strlen(dffi.Pointer<dffi.Uint8> p) {
  var len = 0;
  while (p[len] != 0) {
    len++;
  }
  return len;
}

dffi.Pointer<T> callocAllocate<T extends dffi.SizedNativeType>(int bytes) =>
    pffi.malloc.allocate<T>(bytes);

void callocFree<T extends dffi.NativeType>(dffi.Pointer<T> p) =>
    pffi.malloc.free(p);

/// Отмена: процесс-глобальный флаг шима (D9) — видно из воркер-изолята.
void whisperAbortSet(int flag) => WhisperFfi.instance?.abortSet(flag);

/// Выходной параметр «время whisper_full, мс».
class Int64Out {
  int value = 0;
}
