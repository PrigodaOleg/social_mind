/// Язык расшифровки (шаг 17 ред. 2, дизайн 2.8, решение Q3): настройка
/// задаёт множество кандидатов {ru, en}, детект выбирает ТОЛЬКО внутри
/// него (uk/be не могут выиграть — их нет в множестве). Полный
/// автодетект по всем языкам не используется никогда.
///
/// Настройка — локальная для устройства: `setOperational('stt.language')`
/// (существующий API, новые методы LocalStorage не нужны; `lib/stt`
/// получает значение инъекцией [SttSettings] — сторож импортов).
library;

/// Значения настройки «Язык расшифровки».
enum SttLanguageSetting {
  /// Авто: {ru, en}, детект внутри множества (по умолчанию).
  auto,

  /// Только русский: language = 'ru', без детекта.
  ru,

  /// Только English: language = 'en', без детекта.
  en,
}

/// Ключ OperationalBox: `setOperational('stt.language', <name>)`.
const String kSttLanguageSettingKey = 'stt.language';

SttLanguageSetting sttLanguageFromOperational(Object? value) {
  final name = value?.toString() ?? '';
  for (final s in SttLanguageSetting.values) {
    if (s.name == name) return s;
  }
  return SttLanguageSetting.auto;
}

/// Значения настройки для UI/движка (инъекция, без похода в хранилище).
class SttSettings {
  const SttSettings({this.language = SttLanguageSetting.auto});

  final SttLanguageSetting language;
}

/// Пороги детекта (подтверждены спайком 8.4 с запасом ×5 — не менять):
/// argmax ≥ 0.2 и |p_ru − p_en| ≥ 0.10; иначе запас — язык интерфейса.
const double kLangDetectMinProb = 0.2;
const double kLangDetectMinDiff = 0.10;

/// Сетка по письму (спайк 8.4: пороги 4×/40 подтверждены — не менять):
/// выбран ru, а латиницы ≥ 4× кириллицы и ≥ 40 букв → один повтор
/// с другим языком множества (и симметрично).
const double kScriptGridRatio = 4.0;
const int kScriptGridMinLetters = 40;

class SttLanguageResolver {
  const SttLanguageResolver();

  /// Язык запроса к движку по настройке: одиночное множество — без
  /// детекта; авто — 'auto' (движок детектит по первым 30 с, только
  /// p_ru/p_en).
  String requestLanguage(SttLanguageSetting setting) =>
      setting == SttLanguageSetting.auto ? 'auto' : setting.name;

  /// Выбор внутри множества по вероятностям детекта. Пороги не прошли —
  /// запас: язык интерфейса приложения ([uiLanguage] 'ru'/'en').
  String chooseFromDetect(
    SttLanguageSetting setting, {
    required double pRu,
    required double pEn,
    required String uiLanguage,
  }) {
    final maxP = mathMax(pRu, pEn);
    final diff = (pRu - pEn).abs();
    if (maxP >= kLangDetectMinProb && diff >= kLangDetectMinDiff) {
      return pRu >= pEn ? 'ru' : 'en';
    }
    return uiLanguage == 'en' ? 'en' : 'ru';
  }

  /// Фактический язык (после детекта движка, уже внутри множества):
  /// одиночная настройка — свой язык.
  String effectiveLanguage(
      SttLanguageSetting setting, String detected, String uiLanguage) {
    if (setting == SttLanguageSetting.ru) return 'ru';
    if (setting == SttLanguageSetting.en) return 'en';
    return detected.isEmpty
        ? (uiLanguage == 'en' ? 'en' : 'ru')
        : detected;
  }

  /// Сетка по письму: запускает РОВНО ОДИН повтор с другим языком.
  /// true — текст не соответствует выбранному языку.
  bool scriptMismatch(String chosenLang, String text) {
    if (chosenLang != 'ru' && chosenLang != 'en') return false;
    var latin = 0;
    var cyrillic = 0;
    for (final code in text.codeUnits) {
      if ((code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A)) {
        latin++;
      } else if ((code >= 0x410 && code <= 0x44F) || code == 0x401 || code == 0x451) {
        cyrillic++;
      }
    }
    final total = latin + cyrillic;
    if (total < kScriptGridMinLetters) return false;
    if (chosenLang == 'ru') {
      return latin >= kScriptGridRatio * cyrillic && latin >= cyrillic;
    }
    return cyrillic >= kScriptGridRatio * latin && cyrillic >= latin;
  }

  /// Другой язык множества для повтора.
  String otherLanguage(String lang) => lang == 'ru' ? 'en' : 'ru';
}

double mathMax(double a, double b) => a >= b ? a : b;
