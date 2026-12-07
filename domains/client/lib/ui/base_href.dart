// Путь деплоя (содержимое <base href> документа). На web собирается с
// --base-href (например, /social_mind/ для GitHub Pages); стратегия путей
// добавляет этот префикс к каждому внутреннему маршруту при выводе в
// адресную строку и срезает его от входящего location.pathname.
//
// Но deeplink-ссылки на web приходят от app_links как ПОЛНЫЙ location.href
// с этим префиксом, а Router оперирует маршрутами уже без него - без
// нормализации префикс попадает в конфигурацию маршрута и при выводе в
// адресную строку задваивается: /social_mind/social_mind/login.

export 'base_href_stub.dart' if (dart.library.html) 'base_href_web.dart';
