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
  // Шаг 16: контейнер мыслей и мысль. Ид - детерминированный idFor (как
  // в проде); у RawThought - непустые markers (скалярные строки) и parents.
  'ThoughtInbox': ThoughtInbox(id: ThoughtInbox.idFor('d1'))
    ..parents['d1'] = 'Domain',
  'RawThought': RawThought(
    source: RawThought.sourceVoice,
    status: RawThought.statusTranscribing,
    createdAt: DateTime.utc(2026, 12, 30, 14, 20, 13),
    text: '',
    transcript: '',
    audioPath: 'thoughts/3f1c9a.wav',
    durationMs: 92400,
    audioBytes: 2956844,
    audioSampleRate: 16000,
    audioChannels: 1,
    markers: ['branch:12500', 'important:48210'],
    endReason: '',
    metaJson:
        '{"stt":{"v":1,"engine":"whisper.cpp","model":"small-q5_1","attempt":1}}',
  )..parents['inbox1'] = 'ThoughtInbox',
  // RFC #211 PR-1: метаданные копии - op-items, синком не ездят (D1).
  // В иерархии не участвуют (в kAllowedParentTypes не входят), parents
  // не несут; списки - только скалярные строки.
  'CloudAccountMeta': CloudAccountMeta(
    userId: 'u1',
    kind: CloudAccountMeta.kindWebdav,
    label: 'Nextcloud · olga@example.com',
    endpoint: 'https://cloud.example.com/remote.php/dav',
    prefix: 'AppColdStorage',
    wifiOnly: true,
    paused: false,
    status: CloudAccountMeta.statusActive,
    statusDetail: null,
    quotaUsed: 1024,
    quotaLimit: 2048,
    createdAt: DateTime.utc(2027, 1, 1, 12, 0, 0),
    lastRunAt: DateTime.utc(2027, 1, 1, 14, 0, 0),
    lastOkAt: DateTime.utc(2027, 1, 1, 14, 2, 0),
  ),
  'ColdStorageEntry': ColdStorageEntry(
    id: ColdStorageEntry.idFor('u1', 'acct1', ColdStorageEntry.kindDelta,
        'aa11223344556677'),
    accountId: 'acct1',
    kind: ColdStorageEntry.kindDelta,
    blobHash: 'aa112233445566778899aabbccddeeff00112233445566778899aabbccddeeff',
    sizeBytes: 8192,
    modelCount: 3,
    modelIds: ['t1', 't2', 'd9'],
    registryId: 'reg1',
    fromIdx: 120,
    toIdx: 135,
    tombstones: ['gone1'],
    packedAt: DateTime.utc(2027, 1, 1, 14, 2, 0),
    seq: 42,
  ),
};
