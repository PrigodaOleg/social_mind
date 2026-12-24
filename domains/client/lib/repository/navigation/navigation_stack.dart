import 'package:equatable/equatable.dart';

// part 'navigation_stack.g.dart';
class NavStackEntry extends Equatable {
  NavStackEntry(
    this.path,
    this.args, {
    this.tab,
  });
  String path;
  Map<String, dynamic> args;

  /// Метка вкладки каркаса (шаг 32, аддитивно): какой вкладке нижнего бара
  /// принадлежит запись истории. null - метки нет: вкладка выводится из пути,
  /// для страниц без вкладки - наследуется у головы истории (см.
  /// AppRouterDelegate.currentTabId).
  String? tab;

  Map<String, dynamic> toJson() => {
    "path": path,
    "args": args,
    if (tab != null) "tab": tab,
  };

  NavStackEntry.fromJson(Map<String, dynamic> json) :
    path = json['path'] as String,
    args = json['args'] as Map<String, dynamic>,
    tab = json['tab'] as String?;

  /// Копия записи для повторного посещения (прыжок вкладкой к «последнему
  /// месту»): новый объект обязателен - страницы навигатора ключуются по
  /// identity записи (ObjectKey), дубликат ключа роняет стек.
  NavStackEntry copy() =>
      NavStackEntry(path, Map<String, dynamic>.of(args), tab: tab);

  @override
  List<Object?> get props => [path, args, tab];
}
