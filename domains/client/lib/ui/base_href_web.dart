// Web-реализация: <base href> из документа через package:web (JS-интероп).
// dart:html устарел; package:web транзитивная зависимость всех web-плагинов.
import 'package:web/web.dart' as web;

/// base href документа (например, `/social_mind/`) или null вне web.
String? appBaseHref() {
  final String baseUri = web.document.baseURI;
  if (baseUri.isEmpty) return null;
  return baseUri;
}
