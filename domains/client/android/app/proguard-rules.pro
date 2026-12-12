# Правила R8 для release-сборки (Flutter включает R8 full mode по умолчанию).
# RuStore Push Kit (flutter_rustore_push -> pushclient 7.6.0) требует:
-keep public class com.vk.push.** extends android.os.Parcelable

# WorkManager (как минимум 2.7.x из транзитивных зависимостей) создаёт
# WorkDatabase_Impl рефлексией через no-arg конструктор; R8 full mode считает
# его неиспользуемым и срезает -> краш на старте
# "Failed to create an instance of androidx.work.impl.WorkDatabase".
# (https://github.com/googleads/googleads-mobile-flutter/issues/1532,
#  диагностика 12.12, AYYA Android 11.)
-keep class androidx.work.impl.WorkDatabase_Impl { <init>(); }
