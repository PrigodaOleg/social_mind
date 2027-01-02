import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/stt/stt_language.dart';

// Резолвер языка (шаг 17 ред. 2, дизайн 2.8): выбор только внутри {ru, en}
// (uk/be с большей вероятностью не выигрывают), пороги 0.2/0.10 - запас в
// язык интерфейса, одиночное множество - без детекта, сетка по письму
// 4x/40 - ровно один повтор (пороги подтверждены спайком 8.4).
void main() {
  const resolver = SttLanguageResolver();

  group('детект внутри множества', () {
    test('argmax ru при порогах (числа спайка: ru-клипы p_ru ~0.99)', () {
      expect(
        resolver.chooseFromDetect(SttLanguageSetting.auto,
            pRu: 0.991, pEn: 0.001, uiLanguage: 'ru'),
        'ru',
      );
      expect(
        resolver.chooseFromDetect(SttLanguageSetting.auto,
            pRu: 0.0002, pEn: 0.992, uiLanguage: 'ru'),
        'en',
      );
    });

    test('пороги не прошли - запас: язык интерфейса', () {
      // тишина спайка: p_en 0.38 vs p_ru 0.026 -> diff 0.354 > 0.10 и
      // max 0.38 >= 0.2 - детект срабатывает, но на слабом сигнале
      // (p 0.19/0.21) - запас.
      expect(
        resolver.chooseFromDetect(SttLanguageSetting.auto,
            pRu: 0.19, pEn: 0.21, uiLanguage: 'ru'),
        'ru',
      );
      expect(
        resolver.chooseFromDetect(SttLanguageSetting.auto,
            pRu: 0.9, pEn: 0.85, uiLanguage: 'en'),
        'en',
      );
    });

    test('uk с большей вероятностью не выигрывает - его нет в множестве',
        () {
      // Даже если детект whisper вернул бы p_uk 0.9, резолвер видит
      // только p_ru/p_en: выбор падает в запас/argmax двух.
      expect(
        resolver.chooseFromDetect(SttLanguageSetting.auto,
            pRu: 0.05, pEn: 0.04, uiLanguage: 'ru'),
        'ru',
      );
    });
  });

  group('настройка', () {
    test('одиночное множество - без детекта', () {
      expect(resolver.requestLanguage(SttLanguageSetting.ru), 'ru');
      expect(resolver.requestLanguage(SttLanguageSetting.en), 'en');
      expect(resolver.requestLanguage(SttLanguageSetting.auto), 'auto');
      expect(
        resolver.effectiveLanguage(SttLanguageSetting.ru, 'en', 'en'),
        'ru',
      );
      expect(
        resolver.effectiveLanguage(SttLanguageSetting.en, 'ru', 'ru'),
        'en',
      );
    });

    test('умолчание настройки - Авто (значение в OperationalBox)', () {
      expect(sttLanguageFromOperational(null), SttLanguageSetting.auto);
      expect(sttLanguageFromOperational('auto'), SttLanguageSetting.auto);
      expect(sttLanguageFromOperational('ru'), SttLanguageSetting.ru);
      expect(sttLanguageFromOperational('en'), SttLanguageSetting.en);
      expect(sttLanguageFromOperational('fr'), SttLanguageSetting.auto);
    });
  });

  group('сетка по письму (4x/40)', () {
    test('ru выбран, латиница >= 4x кириллицы и >= 40 букв - повтор', () {
      final latin = 'a' * 41;
      expect(resolver.scriptMismatch('ru', latin), isTrue);
    });

    test('en выбран, кириллица >= 4x латиницы и >= 40 букв - повтор', () {
      final cyr = 'б' * 41;
      expect(resolver.scriptMismatch('en', cyr), isTrue);
    });

    test('короткий текст (букв < 40) - не считается несоответствием', () {
      expect(resolver.scriptMismatch('ru', 'a' * 37 + 'б' * 1), isFalse);
      expect(resolver.scriptMismatch('en', 'б' * 37 + 'a' * 1), isFalse);
    });

    test('смешанный текст без доминирования - повтор не запускается', () {
      expect(
          resolver.scriptMismatch('ru', 'a' * 10 + 'б' * 35), isFalse);
    });

    test('другой язык множества', () {
      expect(resolver.otherLanguage('ru'), 'en');
      expect(resolver.otherLanguage('en'), 'ru');
    });
  });
}
