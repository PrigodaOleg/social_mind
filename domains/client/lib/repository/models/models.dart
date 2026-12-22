import 'dart:convert';
import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/repository/repository.dart';
import 'package:uuid/uuid.dart';
import 'package:hashlib/hashlib.dart';

part 'user.dart';
part 'domain.dart';
part 'task_list.dart';
part 'task.dart';
part 'contact_list.dart';
part 'contact.dart';
part 'context_state.dart';
part 'timeline_event.dart';
part 'registry.dart';
part 'invitation.dart';
part 'member_profile.dart';
part 'hierarchy.dart';
// part 'models.g.dart';
enum Location {
  local,
  remote,
  both
}

Location locationFromString(String? location) {
  if (location == Location.remote.toString()) return Location.remote;
  if (location == Location.both.toString()) return Location.both;
  return Location.local;
}

enum SyncStatus { synced, syncing, no }

/// Фабрика модели для хранилищ: разбор JSON и декларация list-путей формы
/// JSON. Хранилище, у которого списки приходят не списком (RTDB - словарём
/// `{id: ''}`), спрашивает [jsonListPaths] и приводит форму в порядок ДО
/// [fromJson]: сам разбор остаётся транспортно-агностичным, а транспорт -
/// без перечня имён полей моделей.
class ModelFactory {
  const ModelFactory(this.fromJson, [this.jsonListPaths = const <String>[]]);

  final Model Function(Map<String, dynamic> json) fromJson;

  /// List-пути формы JSON модели: ключи верхнего уровня и вложенные через
  /// `.` (например `notificationPolicy.allowedDomainIds`). Объявляет класс
  /// модели (`static const jsonListPaths`); примесь вносит своё, наследники
  /// берут у базового класса. Полнота сверяется тестом
  /// `test/model_json_shape_test.dart`.
  final List<String> jsonListPaths;

  Model call(Map<String, dynamic> json) => fromJson(json);
}

// ignore: must_be_immutable
sealed class Model extends Equatable {
  Model(
      {String? id,
      this.title = '',
      this.description = '',
      Map<String, String>? children,
      Map<String, String>? parents})
      : assert(id == null || id.isNotEmpty, 'id must be null or not empty'),
        id = id ?? const Uuid().v4(),
        location = Location.local,
        children = children ?? <String, String>{},
        parents = parents ?? <String, String>{};

  Model.fromJson(Map<String, dynamic> json)
      : id = (json['id'] ?? '') as String,
        title = (json['title'] ?? '') as String,
        description = (json['description'] ?? '') as String,
        location = locationFromString(json['location']),
        children = Map<String, String>.from(json['children'] ?? {}),
        parents = Map<String, String>.from(json['parents'] ?? {});

  final String type = "Model";

  SyncStatus sync = SyncStatus.no;

  /// The unique identifier of the model.
  ///
  /// Cannot be empty.
  final String id;

  /// The title of the model.
  ///
  /// Note that the title may be empty.
  final String title;

  /// Some information about model to understand it context.
  ///
  /// Defaults to an empty string.
  final String description;

  /// Where
  final Location location;

  /// Model ID: Model Type
  Map<String, String> children;

  /// Model ID: Model Type
  Map<String, String> parents;

  /// Ids моделей, на которые эта модель ссылается вне [children]
  /// (list-поле ссылается на другие модели): они едут в одном кластере
  /// с контейнером ([Repository._requeueCluster]). Базовый класс - пусто;
  /// семантика - в наследниках (TaskList.tasks и т.п.), общий код ходит
  /// по кластеру обезличенно.
  Set<String> get clusterLinkedIds => const <String>{};

  Map<String, dynamic> toJson() => {
        "id": id,
        "title": title,
        "description": description,
        "type": type,
        "location": location.toString(),
        "children": children,
        "parents": parents
      };

  void link({Model? to, Model? from}) {
    if (to != null) children[to.id] = to.type;
    if (from != null) parents[from.id] = from.type;
  }

  void unlink({Model? to, Model? from}) {
    if (to != null) children.remove(to.id);
    if (from != null) parents.remove(from.id);
  }

  /// Переносит связи (parents/children) в [copy] и возвращает её.
  ///
  /// Общая механика для всех Model.copyWith: копия, собранная конструктором
  /// подкласса, не получает связи оригинала (конструктор создает пустые
  /// map). Без переноса маршрутизация синхронизации
  /// (Repository._getParent -> кластер родителя) идет по parents пустой
  /// копии: модель писалась как сирота в хранилище юзера, а не домена -
  /// вторая сторона никогда не видела изменение (e2e acquaintance).
  /// Метод чинит это в одном месте, а не дублем addAll в каждом copyWith.
  T copyWithLinks<T extends Model>(T copy) {
    copy.parents.addAll(parents);
    copy.children.addAll(children);
    return copy;
  }

  /// (from this as a parent)--->(to child)
  Future<Model> linkTo(Model to, [int? subscriberId]) async {
    link(to: to);
    to.link(from: this);
    await Repository.instance.saveModels([this, to], subscriberId);
    return this;
  }

  /// (from parent)<-X->(to this as a child)
  Future<Model> linkFrom(Model from, [int? subscriberId]) async {
    link(from: from);
    from.link(to: this);
    await Repository.instance.saveModels([this, from], subscriberId);
    return this;
  }

  /// (from)<-X->(this)
  Future<Model> unlinkFrom(Model from, [int? subscriberId]) async {
    unlink(from: from, to: from);
    from.unlink(from: this, to: from);
    await Repository.instance.saveModel(this, subscriberId);
    Repository.instance.deleteModel(from,
        subscriberId); //TODO: Зачем же тут сразу удалять модель? Кажется, что для этого нужен отдельный метод с удалением
    return this;
  }

  // Returns list of children IDs with specified type
  List<String> ids<T>() {
    return children.keys.where((k) => children[k] == (T).toString()).toList();
  }

  @override
  List<Object> get props =>
      [id, title, description, location, children, parents];
}

extension JsonHelper on Map<String, dynamic> {
  // Безопасное получение значения с приведением типов и дефолтным значением
  T getOrDefault<T>(String key, T defaultValue) {
    final value = this[key];
    if (value is T) {
      return value;
    }
    return defaultValue;
  }

  // Безопасное чтение вложенного поля (например, 'user.address.city')
  dynamic getDeep(String path, {dynamic defaultValue}) {
    final keys = path.split('.');
    dynamic current = this;

    for (final key in keys) {
      if (current is Map<String, dynamic>) {
        if (current.containsKey(key)) {
          current = current[key];
        } else {
          return defaultValue;
        }
      } else {
        return defaultValue;
      }
    }

    return current ?? defaultValue;
  }

  // Безопасная запись вложенного поля (с перезаписью при коллизиях)
  void setDeep(String path, dynamic value) {
    final keys = path.split('.');
    int lastIndex = keys.length - 1;
    dynamic current = this;

    keys.asMap().forEach((index, key) {
      if (!current.containsKey(key)) {
        current[key] = <String, dynamic>{};
      } else if (current[key] is! Map<String, dynamic>) {
        current[key] = <String, dynamic>{};
      }
      if (index == lastIndex) {
        current[key] = value;
      } else {
        current = current[key];
      }
    });
  }
}
