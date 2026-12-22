part of 'models.dart';

// ignore: must_be_immutable
class ContactList extends Model {
  ContactList({
    super.id,
    super.title,
    super.description,
    required this.originatorId,
    List<String>? contactList,
  }) : contactList = contactList ?? <String>[];

  ContactList.fromJson(super.json)
      : originatorId = (json['originatorId'] ?? '') as String,
        contactList = List<String>.from(json['contactList'] ?? []),
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = "ContactList";

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]).
  static const jsonListPaths = ['contactList'];

  /// ID of the model (e.g. User) that originated this contact list.
  final String originatorId;

  /// IDs of Contact models.
  List<String> contactList;

  ContactList copyWith({
    String? id,
    String? title,
    String? description,
    String? originatorId,
    List<String>? contactList,
  }) {
    // Связи переносятся копией из Model.copyWithLinks (см. там же, почему).
    return copyWithLinks(ContactList(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      originatorId: originatorId ?? this.originatorId,
      contactList: contactList ?? this.contactList,
    ));
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll({
      "originatorId": originatorId,
      "contactList": contactList,
    });

  @override
  List<Object> get props => super.props + [originatorId, contactList];

  @override
  void link({Model? to, Model? from}) {
    switch (to) {
      case Contact():
        // Contacts are tracked only in [contactList], not in children.
        contactList.add(to.id);
      default:
        super.link(to: to);
    }
    switch (from) {
      case Contact():
        // Contacts are tracked only in [contactList], not in parents.
        contactList.add(from.id);
      default:
        super.link(from: from);
    }
  }

  @override
  void unlink({Model? to, Model? from}) {
    switch (to) {
      case Contact():
        contactList.remove(to.id);
      default:
        super.unlink(to: to);
    }
    switch (from) {
      case Contact():
        contactList.remove(from.id);
      default:
        super.unlink(from: from);
    }
  }
}
