# ЗАГОТОВКА (PR 1): xcframework whisper.cpp для iOS собирается и
# вендорится в PR 3 (Apple-движок, шаг 17 ред. 2 / 8.3). Платформа iOS
# в pubspec плагина НЕ объявлена — эта заготовка сборку не участвует,
# чтобы не ломать build-ios/локальный make ios до готовности.
#
# WhisperEngine на iOS в PR 1 недоступен: SttEngineSelector возвращает
# пустой список (web/desktop — то же, UnavailableSttEngine).
#
# План PR 3: podspec с vendored xcframework (device + simulator slices),
# линковка Accelerate (vDSP/BLAS), Metal выключен (v1 — CPU-only).

Pod::Spec.new do |s|
  s.name             = 'kinnee_stt'
  s.version          = '0.1.0'
  s.summary          = 'Kinnee on-device STT: whisper.cpp (MIT) — iOS stub (PR 3).'
  s.description      = 'Заготовка: реальная сборка xcframework появится в PR 3.'
  s.homepage         = 'https://kinnee.app'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = { 'Kinnee' => 'dev@kinnee.app' }
  s.source           = { :path => '.' }
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.vendored_libraries = 'Libs/libkinnee_stt.xcframework/**/*.a'
end
