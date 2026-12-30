// Фикстуры формы JSON: экземпляр каждого типа фабрики со ВСЕМИ list-полями
// (включая вложенные объекты - notificationPolicy: по умолчанию он null, и
// его списки иначе выпадут из формы). Новый тип в фабрике без фикстуры роняет
// test/model_json_shape_test.dart: декларация list-путей не может быть
// забыта молча.
//
// Фикстура типа, который бывает ребёнком, несёт и parents (подсказки
// родителей - как их пишет Model.link в проде): полноту клиентского
// манифеста kAllowedParentTypes по этим фикстурам сверяет
// test/hierarchy_manifest_test.dart. Тип без parents здесь = тип, который
// ребёнком не бывает (корень иерархии User; raw-записи вне иерархии -
// Invitation).
import 'package:kinnee/repository/models/models.dart';

final samples = <String, Model>{
  'Domain': Domain(
    originatorId: 'u1',
    participantsIds: ['u1', 'u2'],
    observersIds: ['u3'],
    notificationPolicy: NotificationPolicy(
      allowedDomainIds: {'d1', 'd2'},
      allowedUserIds: {'u1', 'u2'},
    ),
  )..parents['u1'] = 'User',
  'User': User(name: 'n', domainsIds: ['d1', 'd2'])
    ..domainStorages['d1'] = 'FirebaseRealtimeDatabase',
  'Task': Task(originatorId: 'u1', participantIds: ['u1', 'u2'])
    ..notificationPolicy = NotificationPolicy(allowedDomainIds: {'d1', 'd2'})
    ..parents['l1'] = 'TaskList',
  'TaskList': TaskList()..parents['u1'] = 'User',
  'ContactList': ContactList(originatorId: 'u1', contactList: ['k1', 'k2'])
    ..parents['u1'] = 'User',
  'Contact': Contact(userId: 'u1')..parents['cl1'] = 'ContactList',
  'MemberProfile': MemberProfile(userId: 'u1')..parents['d1'] = 'Domain',
  'Invitation': Invitation(originatorId: 'u1'),
  'TimelineEvent': TimelineEvent(participantIds: ['u1', 'u2'])
    ..notificationPolicy = NotificationPolicy(allowedUserIds: {'u1', 'u2'})
    ..parents['d1'] = 'Domain',
  'FatigueState': FatigueState()
    ..sharedDomainIds = ['d1', 'd2']
    ..parents['u1'] = 'User',
  'MoodState': MoodState()
    ..sharedDomainIds = ['d1', 'd2']
    ..parents['u1'] = 'User',
  'SleepState': SleepState()
    ..sharedDomainIds = ['d1', 'd2']
    ..parents['u1'] = 'User',
  'HungerState': HungerState()
    ..sharedDomainIds = ['d1', 'd2']
    ..parents['u1'] = 'User',
  'LifePhaseState': LifePhaseState()
    ..sharedDomainIds = ['d1', 'd2']
    ..parents['u1'] = 'User',
};
