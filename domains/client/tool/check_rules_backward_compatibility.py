#!/usr/bin/env python3
"""Access-control and backward-compatibility check for Firebase RTDB rules.

Replays a canonical client scenario against the OLD rules (base branch by
default) and the NEW rules (working copy) in a local RTDB emulator, with
several actors (owner, second user, domain participant, stranger, anonymous).

Verdicts per operation:
  - ``expect`` unset  : backward compatibility - an operation allowed by the
                        old rules but denied by the new rules is a BREAK.
  - ``expect='allow'``: the new rules MUST allow it (FAIL otherwise).
  - ``expect='deny'`` : the new rules MUST deny it (FAIL otherwise). If the
                        old rules allowed it, the op is reported as an
                        intentional tightening.

An operation denied before and allowed now is reported as a "relaxed"
warning (not a failure).

Prerequisites: node/npm with `firebase-tools` installed (`npm i -g firebase-tools`).

Usage:
  python3 tool/check_rules_backward_compatibility.py [--new RULES] [--old RULES]
      [--base GIT_REF] [--project NS] [--port PORT]

Environment:
  FIREBASE_TOOLS - firebase binary (default: firebase)
"""
import argparse
import base64
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
CLIENT_DIR = os.path.dirname(HERE)
DEFAULT_RULES = os.path.join(
    CLIENT_DIR, 'database', 'database.rules.json')
WORK_DIR = os.path.join(CLIENT_DIR, '.dart_tool', 'firebase_rules_compat')
# Handle of emulator.log; closed when the emulator stops.
_emulator_log = None

sys.path.insert(0, HERE)
from prepare_firebase_rules import sanitize  # noqa: E402


# --- Actors ------------------------------------------------------------------
# Email local part = user id in models (auth.token.email == '<userId>@a.aa').
#   u1   - owner: her registry, domain and child models the scenario builds on
#   u2   - second user: invitee, outsider for u1's domain
#   u4   - participant of u1's domain (votes on invitations)
#   u3   - stranger: authenticated, unrelated to anything
#   u9   - the future owner of a squatted uid path (owns nothing when the
#          squat is written by u3)
#   bad  - authenticated with a foreign email (not an app account)
#   anon - no token at all
ACTORS = {
    'u1': 'u1@a.aa',
    'u2': 'u2@a.aa',
    'u4': 'u4@a.aa',
    'u5': 'u5@a.aa',  # owner of the backward-compatibility chain
    'u3': 'u3@a.aa',
    'u9': 'u9@a.aa',
    'bad': 'someone@evil.example',
    'anon': None,
}


def op(name, actor, method, path, body=None, expect=None):
    return {'name': name, 'actor': actor, 'method': method, 'path': path,
            'body': body, 'expect': expect}


def user_with_registry(uid, reg):
    """First write of a user model: genesis transaction of her registry."""
    return {
        f'models/{uid}': {'id': uid, 'type': 'User', 'name': uid.upper(),
                          'registryId': reg},
        f'registries/{reg}/metadata': {'id': reg, 'parentId': uid},
        f'registries/{reg}/lastIdx': 0,
        f'registries/{reg}/transactions/0': {
            'id': f'{reg}-0', 'prevId': '', 'originatorId': uid,
            'changes': {uid: ''}},
    }


def tx(reg, idx, prev, originator, changes):
    return {f'registries/{reg}/lastIdx': idx,
            f'registries/{reg}/transactions/{idx}': {
                'id': f'{reg}-{idx}', 'prevId': prev,
                'originatorId': originator, 'changes': changes}}


DOMAIN_JOIN = {
    'originatorId': 'u1', 'inviteeId': 'u2', 'invitationType': 'domainJoin',
    'status': 'pending', 'role': 'participant', 'domainId': 'd1',
    'storageKey': '', 'storageInstance': '', 'approvals': {},
}

# --- Canonical scenario ------------------------------------------------------
# Paths and payloads mirror what the client writes/reads:
# lib/remote_storage/firebase_realtime_database.dart (models/registries),
# lib/repository/repository/invitations.dart, lib/notifications/*.
# Expected verdicts are the access model of database.rules.json; an ``expect``
# marks an intentional tightening (or an explicit grant) relative to the old
# open rules.
OPERATIONS = [
    # --- setup: three users, a domain with a participant, a child model ---
    op('create_user_u1', 'u1', 'PATCH', '', user_with_registry('u1', 'r1'),
       'allow'),
    op('create_user_u2', 'u2', 'PATCH', '', user_with_registry('u2', 'r2'),
       'allow'),
    op('create_user_u4', 'u4', 'PATCH', '', user_with_registry('u4', 'r4'),
       'allow'),
    op('create_domain_with_registry', 'u1', 'PATCH', '', {
        'models/d1': {'id': 'd1', 'type': 'Domain', 'title': 'Domain',
                      'registryId': 'r3', 'parents': {'u1': 'User'},
                      'participantsIds': {'u1': '', 'u4': ''}},
        'models/u1/children/d1': 'Domain',
        'models/u1/domainsIds/d1': '',
        'registries/r3/metadata': {'id': 'r3', 'parentId': 'd1'},
        **tx('r3', 0, '', 'u1', {'d1': ''}),
        **tx('r1', 1, 'r1-0', 'u1', {'u1': ''}),
    }, 'allow'),
    op('link_child_tasklist_to_domain', 'u1', 'PATCH', '', {
        'models/c1': {'id': 'c1', 'type': 'TaskList', 'title': 'List',
                      'parents': {'d1': 'Domain'}},
        'models/d1/children/c1': 'TaskList',
        **tx('r3', 1, 'r3-0', 'u1', {'c1': '', 'd1': ''}),
    }, 'allow'),
    # Профиль участника домена (MemberProfile) - маскированная копия
    # User-модели (экспонирование): лежит в кластере домена. Пара
    # Domain -> MemberProfile в таблице пар (PR #112); до 16.12.2026
    # записи отвергались и роняли весь батч синка.
    op('link_member_profile_to_domain', 'u1', 'PATCH', '', {
        'models/p1': {'id': 'p1', 'type': 'MemberProfile', 'userId': 'u1',
                      'name': 'Имя', 'parents': {'d1': 'Domain'}},
        'models/d1/children/p1': 'MemberProfile',
        **tx('r3', 2, 'r3-1', 'u1', {'p1': '', 'd1': ''}),
    }, 'allow'),
    # --- models / registries: reads ---
    op('read_model_authenticated', 'u3', 'GET', 'models/u1', None, 'allow'),
    op('read_model_anonymous', 'anon', 'GET', 'models/u1', None, 'deny'),
    op('read_whole_db_anonymous', 'anon', 'GET', '', None, 'deny'),
    op('read_whole_db_authenticated', 'u3', 'GET', '', None, 'deny'),
    op('read_registry_transactions', 'u3', 'GET', 'registries/r3/transactions',
       None, 'allow'),
    op('read_registry_last_idx_watch', 'u1', 'GET', 'registries/r3/lastIdx',
       None, 'allow'),
    op('read_registry_anonymous', 'anon', 'GET', 'registries/r3/transactions',
       None, 'deny'),
    # --- models / registries: writes ---
    op('write_anonymous', 'anon', 'PATCH', '', {'models/u1/x': 1}, 'deny'),
    op('write_foreign_email', 'bad', 'PATCH', '', {'models/u1/x': 1},
       'deny'),
    op('write_other_user_model', 'u2', 'PATCH', '', {
        **tx('r1', 2, 'r1-1', 'u1', {'u1': ''}), 'models/u1/hacked': 'x'},
       'deny'),
    op('write_own_user_field', 'u1', 'PATCH', '', {
        **tx('r1', 2, 'r1-1', 'u1', {'u1': ''}),
        'models/u1/field1': 'value1'}, 'allow'),
    op('delete_other_user_model', 'u2', 'PATCH', '', {'models/u1': None},
       'deny'),
    op('delete_own_child_model', 'u1', 'PATCH', '', {'models/c1': None},
       'allow'),
    op('registry_without_auth', 'anon', 'PATCH', '', {
        'registries/r9/metadata': {'id': 'r9', 'parentId': 'u1'}}, 'deny'),
    # --- карта хранилищ домена (шаг 11, PR 1: правила) ---
    # models/<uid>/domainStorages/<domainId> - адрес хранилища ('storageKey'
    # для домашнего, 'storageKey@instance' для остальных); пишет только
    # владелец User-модели (правило владельца на .write узла models/$mid),
    # .validate узла проверяет форму значения (непустая строка). Объявление
    # в карте - второе основание для listings (domainsIds/children):
    # домен, лежащий в другом хранилище, модели в ЭТОМ хранилище не имеет -
    # бэклинк проверить не на чем. Владелец может объявить в карте и несуществующий
    # нигде id - доступ это не меняет (чтение моделей авторизованным, членство
    # регулирует participantsIds).
    op('domain_storages_declared_by_owner', 'u1', 'PATCH', '', {
        **tx('r1', 3, 'r1-2', 'u1', {'u1': ''}),
        'models/u1/domainStorages/d-remote': 'firebase@other-instance'},
       'allow'),
    op('domain_storages_value_not_string', 'u1', 'PATCH', '', {
        **tx('r1', 4, 'r1-3', 'u1', {'u1': ''}),
        'models/u1/domainStorages/d-bad': 42}, 'deny'),
    op('domain_storages_foreign_write', 'u2', 'PUT',
       'models/u1/domainStorages/d-remote', 'firebase@other', 'deny'),
    op('domain_storages_foreign_write_full_batch', 'u2', 'PATCH', '', {
        **tx('r1', 4, 'r1-3', 'u2', {'u1': ''}),
        'models/u1/domainStorages/d-remote2': 'firebase@other'}, 'deny'),
    op('domain_storages_foreign_delete', 'u2', 'DELETE',
       'models/u1/domainStorages/d-remote', None, 'deny'),
    op('domain_storages_anonymous', 'anon', 'PUT',
       'models/u1/domainStorages/d-anon', 'firebase@other', 'deny'),
    op('domain_storages_foreign_email', 'bad', 'PUT',
       'models/u1/domainStorages/d-x', 'firebase@other', 'deny'),
    op('user_lists_declared_domain', 'u1', 'PATCH', '', {
        **tx('r1', 4, 'r1-3', 'u1', {'u1': ''}),
        'models/u1/domainsIds/d-remote': ''}, 'allow'),
    op('user_children_declared_domain', 'u1', 'PATCH', '', {
        **tx('r1', 5, 'r1-4', 'u1', {'u1': ''}),
        'models/u1/children/d-remote': ''}, 'allow'),
    op('user_lists_undeclared_domain', 'u1', 'PATCH', '', {
        **tx('r1', 6, 'r1-5', 'u1', {'u1': ''}),
        'models/u1/domainsIds/d-nowhere': ''}, 'deny'),
    # --- новый тип модели без правки правил (шаг 22, «конверт без типов») ---
    # Правила кодируют доступ и форму конверта, а не схему типов: таблица
    # пар «родитель -> ребёнок» ушла из parents/$pid, класс модели
    # (контейнер/ребёнок) определяется наличием registryId. Новый тип пишут
    # по общим путям: ребёнок - с обратной ссылкой родителя (children/
    # domainsIds), контейнер - с genesis своего реестра. При старых правилах
    # (таблица пар) первые две записи отвергались - expect='allow' фиксирует
    # новое разрешение.
    op('new_type_child_under_domain', 'u1', 'PATCH', '', {
        'models/n1': {'id': 'n1', 'type': 'Thought', 'title': 'x',
                      'parents': {'d1': 'Domain'}},
        'models/d1/children/n1': 'Thought',
        **tx('r3', 3, 'r3-2', 'u1', {'n1': '', 'd1': ''}),
    }, 'allow'),
    # Ребёнок для проверок ретайпа ниже: c1 уже удалён выше
    # (delete_own_child_model), ретайп требует существующей модели.
    op('retype_setup_link_tasklist_c2', 'u1', 'PATCH', '', {
        'models/c2': {'id': 'c2', 'type': 'TaskList', 'title': 'List',
                      'parents': {'d1': 'Domain'}},
        'models/d1/children/c2': 'TaskList',
        **tx('r3', 4, 'r3-3', 'u1', {'c2': '', 'd1': ''}),
    }, 'allow'),
    op('new_type_child_under_user', 'u1', 'PATCH', '', {
        'models/n2': {'id': 'n2', 'type': 'Note', 'parents': {'u1': 'User'}},
        'models/u1/children/n2': 'Note',
        **tx('r1', 6, 'r1-5', 'u1', {'n2': '', 'u1': ''}),
    }, 'allow'),
    # Контейнер нового типа: класс определяется registryId, не типом - свой
    # реестр с genesis-транзакцией, как у User/Domain.
    op('new_type_container_own_registry', 'u1', 'PATCH', '', {
        'models/n3': {'id': 'n3', 'type': 'Notebook', 'title': 'x',
                      'registryId': 'r9'},
        'registries/r9/metadata': {'id': 'r9', 'parentId': 'n3'},
        **tx('r9', 0, '', 'u1', {'n3': ''}),
    }, 'allow'),
    # ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ (было и для известных типов): членство в домене
    # правилами не проверить - посторонний пишет не-User модель в чужой
    # кластер. Неизвестный тип жертва не показывает (менее ощутимо, чем
    # фейковая Task). Имя *_known_limitation фиксирует состояние, чтобы
    # закрытие не прошло незамеченным.
    op('new_type_by_stranger_known_limitation', 'u3', 'PATCH', '', {
        'models/n4': {'id': 'n4', 'type': 'Thought', 'title': 'x',
                      'parents': {'d1': 'Domain'}},
        'models/d1/children/n4': 'Thought',
        **tx('r3', 5, 'r3-4', 'u3', {'n4': '', 'd1': ''}),
    }, 'allow'),
    # Обратная ссылка по-прежнему обязательна (и по старым, и по новым
    # правилам: отказ - не регрессия).
    op('new_type_bad_backlink_denied', 'u1', 'PATCH', '', {
        'models/n5': {'id': 'n5', 'type': 'Thought', 'title': 'x',
                      'parents': {'d1': 'Domain'}},
    }, 'deny'),
    # Пустая строка в registryId - ни контейнер (val != ''), ни ребёнок
    # (!exists): класс определяется registryId. Пачка с продолжением
    # реестра (запись задевает узел контейнера d1), чтобы отказ был
    # именно про класс, а не про транзакцию.
    op('new_type_child_with_empty_registry_id_denied', 'u1', 'PATCH', '', {
        'models/n6': {'id': 'n6', 'type': 'Thought', 'title': 'x',
                      'registryId': '', 'parents': {'d1': 'Domain'}},
        'models/d1/children/n6': 'Thought',
        **tx('r3', 6, 'r3-5', 'u1', {'n6': '', 'd1': ''}),
    }, 'deny'),
    # --- неизменяемость типа существующей модели (шаг 22, D3) ---
    # Полная перезапись чужого ребёнка с другим type: при старых правилах
    # разрешалась таблицей (TimelineEvent под Domain) - ужесточение видно в
    # отчёте как allowed -> denied. Без транзакции реестра - тем более
    # отказ (контейнер пишется только с транзакцией), пачка как у клиента.
    op('retype_foreign_child_model', 'u2', 'PATCH', '', {
        'models/c2': {'id': 'c2', 'type': 'TimelineEvent', 'title': 'E',
                      'originatorId': 'u1', 'parents': {'d1': 'Domain'}},
        **tx('r3', 6, 'r3-5', 'u2', {'c2': '', 'd1': ''}),
    }, 'deny'),
    # Тот же ретайп своим ребёнком: исключения для владельца нет (оно -
    # только замена сквота User-моделью).
    op('retype_own_child_model', 'u1', 'PATCH', '', {
        'models/c2': {'id': 'c2', 'type': 'TimelineEvent', 'title': 'E',
                      'originatorId': 'u1', 'parents': {'d1': 'Domain'}},
        **tx('r3', 6, 'r3-5', 'u1', {'c2': '', 'd1': ''}),
    }, 'deny'),
    # Ретайп в неизвестный тип: при старых правилах тоже deny (таблица
    # пар) - ужесточение не регрессия, а смена причины отказа.
    op('retype_foreign_child_unknown_type', 'u2', 'PUT',
       'models/c2/type', 'Thought', 'deny'),
    # --- форма конверта: чтение, удаление, форма type ---
    op('new_type_read_back', 'u3', 'GET', 'models/n1', None, 'allow'),
    op('new_type_delete', 'u1', 'PATCH', '', {'models/n1': None}, 'allow'),
    # Форма конверта: наличие type раньше не проверялось напрямую (но
    # косвенно таблица пар требовала у ребёнка известный тип; контейнеры
    # без parents могли писать type любой строки и вообще без неё).
    op('model_without_type_denied', 'u1', 'PATCH', '', {
        'models/n7': {'id': 'n7', 'title': 'x', 'parents': {'d1': 'Domain'}},
        'models/d1/children/n7': 'Thought',
        **tx('r3', 6, 'r3-5', 'u1', {'n7': '', 'd1': ''}),
    }, 'deny'),
    op('model_type_too_long_denied', 'u1', 'PATCH', '', {
        'models/n8': {'id': 'n8', 'type': 'T' * 65, 'title': 'x',
                      'parents': {'d1': 'Domain'}},
        'models/d1/children/n8': 'T' * 65,
        **tx('r3', 6, 'r3-5', 'u1', {'n8': '', 'd1': ''}),
    }, 'deny'),
    # --- сквот пути uid и исключение владельца (шаг 22, T2) ---
    # Посторонний пишет не-User модель на models/<uid> ещё не
    # зарегистрированного пользователя (правила пропускают: модель не-User).
    # ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ T2 - владелец перезапишет (операция ниже).
    # Задевает узел контейнера d1 - с продолжением его реестра.
    op('squatter_writes_uid_path_known_limitation', 'u3', 'PATCH', '', {
        'models/u9': {'id': 'u9', 'type': 'Task', 'title': 'x',
                      'originatorId': 'u3', 'parents': {'d1': 'Domain'}},
        'models/d1/children/u9': 'Task',
        **tx('r3', 6, 'r3-5', 'u3', {'u9': '', 'd1': ''}),
    }, 'allow'),
    # Исключение из неизменяемости типа: владелец заменяет сквот на своём
    # uid своей User-моделью (data.type 'Task' -> newData.type 'User').
    op('owner_replaces_squatted_model', 'u9', 'PATCH', '',
       user_with_registry('u9', 'r8'), 'allow'),
    # ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ RTDB (как vote_erasure_known_limitation):
    # .validate не проверяется при записи null, а .write берёт тип из data -
    # чужую не-User модель (в любом кластере) может удалить любой
    # авторизованный. Локальные копии владельца целы (local-first), новые
    # устройства модель не получат. Ожидание allow фиксирует текущее
    # состояние, чтобы закрытие серверной частью не прошло незамеченным.
    op('delete_foreign_child_model_known_limitation', 'u2', 'PATCH', '',
       {'models/c2': None}, 'allow'),
    # ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ (обход неизменяемости типа в два PATCH, ревью
    # #214): c2 удалена выше (T6), пересоздаём тем же id другим типом -
    # !data.exists() пропускает неизменяемость, stale-бэклинк
    # models/d1/children/c2 остался с удаления (добавлять в пачку не нужно).
    # При старых правилах отвергалось таблицей пар (Thought не был в блоке
    # Domain). Барьер мягкий, закрывается серверной частью.
    op('recreate_deleted_model_other_type_known_limitation', 'u3', 'PATCH',
       '', {
        'models/c2': {'id': 'c2', 'type': 'Thought', 'title': 'x',
                      'parents': {'d1': 'Domain'}},
    }, 'allow'),
    # --- форма значений link-карт и type (ревью #214, некритичное) ---
    # Значение children - НЕ строка: isString() внутри скобок перед обоими
    # дизъюнктами (грабль «или перед и»). Пишем в существующую пару d1/p1,
    # чтобы при старых правилах проходил бэклинк (ужесточение видно в
    # отчёте). Задевает узел контейнера d1 - с продолжением реестра.
    op('children_value_not_string_denied', 'u1', 'PATCH', '', {
        'models/d1/children/p1': 42,
        **tx('r3', 7, 'r3-6', 'u1', {'d1': ''}),
    }, 'deny'),
    # То же для domainsIds (значение p1 несуществующей модели не годится -
    # бэклинк d1 валиден). Задевает узел u1 - с продолжением r1.
    op('domains_ids_value_not_string_denied', 'u1', 'PATCH', '', {
        'models/u1/domainsIds/d1': 42,
        **tx('r1', 7, 'r1-6', 'u1', {'u1': ''}),
    }, 'deny'),
    # Пустая строка в type контейнера: старые правила форму type не
    # проверяли вовсе (контейнер без parents мимо таблицы пар) -
    # ужесточение. Отвергается - реестр r10 остаётся свободным.
    op('model_type_empty_string_denied', 'u1', 'PATCH', '', {
        'models/n9': {'id': 'n9', 'type': '', 'title': 'x',
                      'registryId': 'r10'},
        'registries/r10/metadata': {'id': 'r10', 'parentId': 'n9'},
        **tx('r10', 0, '', 'u1', {'n9': ''}),
    }, 'deny'),
    # Пустой parents-hint: значение связи - строка 1..64.
    op('parents_hint_empty_string_denied', 'u1', 'PATCH', '', {
        'models/n10': {'id': 'n10', 'type': 'Thought', 'title': 'x',
                       'parents': {'d1': ''}},
        'models/d1/children/n10': 'Thought',
        **tx('r3', 7, 'r3-6', 'u1', {'n10': '', 'd1': ''}),
    }, 'deny'),
    # --- push tokens ---
    op('push_token_own', 'u1', 'PUT', 'push_tokens/u1/dev1',
       {'token': 'tok', 'platform': 'android', 'provider': 'gms'}, 'allow'),
    op('push_token_foreign_write', 'u2', 'PUT', 'push_tokens/u1/dev2',
       {'token': 'tok', 'platform': 'android', 'provider': 'gms'}, 'deny'),
    op('push_token_own_read', 'u1', 'GET', 'push_tokens/u1', None, 'allow'),
    op('push_token_foreign_read', 'u2', 'GET', 'push_tokens/u1', None,
       'deny'),
    op('push_token_without_token_field', 'u1', 'PUT', 'push_tokens/u1/dev3',
       {'platform': 'android'}, 'deny'),
    # --- notification rules ---
    op('notification_rules_own', 'u1', 'PUT', 'notification_rules/u1',
       {'coarse_rules': {'0': {'sourceDomainIds': {'d1': ''},
                               'minPriority': 'normal',
                               'action': 'notify'}}}, 'allow'),
    op('notification_rules_foreign_write', 'u2', 'PUT',
       'notification_rules/u1', {'coarse_rules': {}}, 'deny'),
    op('notification_rules_foreign_read', 'u2', 'GET',
       'notification_rules/u1', None, 'deny'),
    # --- push intents ---
    op('push_intent_write', 'u1', 'PUT', 'push_intents/pi1',
       {'targetUid': 'u2', 'kind': 'task_assigned', 'title': 't',
        'body': 'b', 'data': {'taskId': 't1'}}, 'allow'),
    op('push_intent_read_denied', 'u1', 'GET', 'push_intents/pi1', None,
       'deny'),
    op('push_intent_without_target', 'u1', 'PUT', 'push_intents/pi2',
       {'foo': 1}, 'deny'),
    # --- маркер версии контракта хранилища (шаг 10, замок схемы) ---
    # schema/version в корне хранилища: клиент читает маркер до первой
    # записи и подписок, «слишком новое» хранилище ставит на паузу целиком.
    # Читает и пишет любой аккаунт приложения (маркер общий на хранилище -
    # его поднимает первый клиент новой версии), форма записи ограничена:
    # целое >= 1, не ниже стоящей, без удаления. Старые правила путь не
    # разрешали (корень закрыт) - строки с expect фиксируют явную выдачу
    # доступа и ограничения формы, это не ужесточение прежних разрешений.
    op('schema_read_auth', 'u3', 'GET', 'schema', None, 'allow'),
    op('schema_write_v1', 'u1', 'PUT', 'schema',
       {'version': 1, 'updatedAt': 1760000000000, 'updatedBy': 'u1'},
       'allow'),
    op('schema_write_other_account', 'u2', 'PATCH', 'schema',
       {'updatedAt': 1760000000001}, 'allow'),
    op('schema_write_anon', 'anon', 'PUT', 'schema', {'version': 1},
       'deny'),
    # Нецелое против стоящей v1: .write (1.5 >= 1) проходит - отвергает
    # .validate узла version (целостность: % 1 == 0, .floor в правилах нет).
    op('schema_non_integer', 'u1', 'PUT', 'schema', {'version': 1.5},
       'deny'),
    op('schema_below_one', 'u1', 'PUT', 'schema', {'version': 0}, 'deny'),
    # Потолок версии в .write (ревью #199, харден DoS): любой аккаунт не
    # может поставить версию выше kStorageProtocolVersion на момент деплоя
    # (сегодня 1) - иначе персистентная пауза всех знающих о маркере
    # клиентов. Подъём версии - деплой-акт: сначала правила с новым
    # потолком (порядок «правила -> ферма -> релиз»), потом сборки.
    op('schema_upgrade_v2', 'u1', 'PUT', 'schema',
       {'version': 2, 'updatedAt': 1760000000002, 'updatedBy': 'u1'},
       'deny'),
    # Даунгрейд при потолке 1 в матрице невоспроизводим: стоящая версия
    # всегда 1, запись 1 поверх 1 - штатный бэкфилл вторым клиентом.
    # Монотонность (>= стоящей) остаётся в .write как задел под потолок >= 2
    # и проверяется статическим инвариантом (test/firebase_rules_test.dart);
    # сценарий schema_downgrade вернётся в матрицу версии 2 (PR подъёма).
    op('schema_delete', 'u1', 'DELETE', 'schema', None, 'deny'),
    # --- invitations: canonical invitation, votes, status ---
    op('invitation_create', 'u1', 'PUT', 'invitations/inv1', DOMAIN_JOIN,
       'allow'),
    op('invitation_read_invitee', 'u2', 'GET', 'invitations/inv1', None,
       'allow'),
    op('invitation_read_participant', 'u4', 'GET', 'invitations/inv1', None,
       'allow'),
    op('invitation_read_stranger', 'u3', 'GET', 'invitations/inv1', None,
       'deny'),
    op('invitation_read_anonymous', 'anon', 'GET', 'invitations/inv1', None,
       'deny'),
    op('vote_own_key_participant', 'u4', 'PUT',
       'invitations/inv1/approvals/u4', True, 'allow'),
    op('vote_forged_key', 'u4', 'PUT', 'invitations/inv1/approvals/u1', True,
       'deny'),
    op('vote_non_participant', 'u3', 'PUT', 'invitations/inv1/approvals/u3',
       True, 'deny'),
    op('vote_by_invitee_not_participant', 'u2', 'PUT',
       'invitations/inv1/approvals/u2', True, 'deny'),
    op('status_by_participant', 'u4', 'PUT', 'invitations/inv1/status',
       'approved', 'allow'),
    op('status_by_stranger', 'u3', 'PUT', 'invitations/inv1/status',
       'declined', 'deny'),
    op('invitation_invalid_status', 'u1', 'PUT', 'invitations/inv9',
       {**DOMAIN_JOIN, 'status': 'weird'}, 'deny'),
    # Создатель домена вкладывает свой голос в приглашение сразу после
    # записи домена - тот летит асинхронно и может ещё не быть в базе.
    op('invitation_creator_vote_domain_not_synced', 'u1', 'PUT',
       'invitations/inv8',
       {**DOMAIN_JOIN, 'domainId': 'd-unsynced', 'approvals': {'u1': True}},
       'allow'),
    op('invitation_forged_vote_domain_not_synced', 'u1', 'PUT',
       'invitations/inv10',
       {**DOMAIN_JOIN, 'domainId': 'd-unsynced', 'approvals': {'u4': True}},
       'deny'),
    op('invitation_delete_by_invitee', 'u2', 'DELETE', 'invitations/inv1',
       None, 'allow'),
    op('invitation_create_2', 'u1', 'PUT', 'invitations/inv2',
       {**DOMAIN_JOIN, 'inviteeId': 'u3'}, 'allow'),
    op('invitation_create_3', 'u1', 'PUT', 'invitations/inv3', DOMAIN_JOIN,
       'allow'),
    op('vote_own_key_participant_3', 'u4', 'PUT',
       'invitations/inv3/approvals/u4', True, 'allow'),
    # --- invitations: inbox copies ---
    op('inbox_write_by_other_user', 'u2', 'PUT', 'invitations/by-user/u1/inv2',
       {**DOMAIN_JOIN, 'originatorId': 'u2', 'inviteeId': 'u1', 'domainId': ''},
       'allow'),
    op('inbox_read_own', 'u1', 'GET', 'invitations/by-user/u1', None,
       'allow'),
    op('inbox_read_foreign', 'u2', 'GET', 'invitations/by-user/u1', None,
       'deny'),
    op('inbox_wrong_invitee', 'u1', 'PUT', 'invitations/by-user/u1/inv3',
       {**DOMAIN_JOIN, 'inviteeId': 'u2'}, 'deny'),
    op('inbox_forged_author', 'u3', 'PUT', 'invitations/by-user/u1/inv4',
       DOMAIN_JOIN, 'deny'),
    op('inbox_status_by_non_author', 'u3', 'PUT',
       'invitations/by-user/u1/inv2/status', 'accepted', 'deny'),
    op('inbox_status_by_owner', 'u1', 'PUT',
       'invitations/by-user/u1/inv2/status', 'accepted', 'allow'),
    op('inbox_delete_by_non_owner', 'u2', 'DELETE',
       'invitations/by-user/u1/inv2', None, 'deny'),
    # --- invitations: голоса в копии инбокса (дыра #116) ---
    # Голос в копии инбокса проверяется теми же правилами, что в
    # канонической записи: без validate автор приглашения клал в чужой
    # инбокс голос под ЧУЖИМ ключом, и вторая сторона считала кворум
    # по копии.
    op('inbox_domain_join_copy_create', 'u1', 'PUT',
       'invitations/by-user/u2/inv3', DOMAIN_JOIN, 'allow'),
    op('inbox_vote_own_by_author', 'u1', 'PUT',
       'invitations/by-user/u2/inv3/approvals/u1', True, 'allow'),
    op('inbox_vote_forged_key_by_author', 'u1', 'PUT',
       'invitations/by-user/u2/inv3/approvals/u4', True, 'deny'),
    op('inbox_vote_forged_key_by_owner', 'u2', 'PUT',
       'invitations/by-user/u2/inv3/approvals/u4', True, 'deny'),
    op('inbox_vote_not_boolean', 'u1', 'PUT',
       'invitations/by-user/u2/inv3/approvals/u1', 'yes', 'deny'),
    # ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ RTDB (как vote_erasure_known_limitation ниже):
    # .validate не проверяется при записи null - владелец инбокса стирает
    # чужой голос в копии. Ожидание allow фиксирует текущее состояние.
    op('inbox_vote_erasure_known_limitation', 'u2', 'DELETE',
       'invitations/by-user/u2/inv3/approvals/u1', None, 'allow'),
    # --- invitations: индекс предложений в домен и выдача (шаг 30) ---
    # Участники домена находят pending-предложения по индексу
    # invitations/by-domain/<domainId>; пишет и удаляет только автор
    # канонической записи. Старые правила путь не знали (запись у корня
    # invitations закрыта) - строки с expect='allow' фиксируют явную
    # выдачу доступа, это не ужесточение.
    op('by_domain_index_create_by_author', 'u1', 'PUT',
       'invitations/by-domain/d1/inv3', {'originatorId': 'u1'}, 'allow'),
    op('by_domain_index_read_by_participant', 'u4', 'GET',
       'invitations/by-domain/d1', None, 'allow'),
    op('by_domain_index_read_by_stranger', 'u3', 'GET',
       'invitations/by-domain/d1', None, 'deny'),
    op('by_domain_index_write_by_non_author', 'u4', 'PUT',
       'invitations/by-domain/d1/inv5', {'originatorId': 'u4'}, 'deny'),
    op('by_domain_index_bad_originator_value', 'u1', 'PUT',
       'invitations/by-domain/d1/inv3', {'originatorId': 'u2'}, 'deny'),
    op('by_domain_index_delete_by_non_author', 'u4', 'DELETE',
       'invitations/by-domain/d1/inv3', None, 'deny'),
    op('by_domain_index_delete_by_author', 'u1', 'DELETE',
       'invitations/by-domain/d1/inv3', None, 'allow'),
    op('by_domain_index_recreate_by_author', 'u1', 'PUT',
       'invitations/by-domain/d1/inv3', {'originatorId': 'u1'}, 'allow'),
    # Запись индекса под чужим доменом: каноническая запись inv8 висит на
    # d-unsynced - под d1 её индексировать нельзя (шум в списке участников d1).
    op('by_domain_index_wrong_domain_denied', 'u1', 'PUT',
       'invitations/by-domain/d1/inv8', {'originatorId': 'u1'}, 'deny'),
    # Выдача одобренного приглашения в инбокс адресата: пока каноническая
    # запись pending, участнику домена отказ (как и раньше); после approved
    # участник доставляет копию с тем же доменом и тем же статусом.
    op('inbox_delivery_by_participant_pending_denied', 'u4', 'PUT',
       'invitations/by-user/u2/inv3', DOMAIN_JOIN, 'deny'),
    op('canonical_status_approved_by_author', 'u1', 'PUT',
       'invitations/inv3/status', 'approved', 'allow'),
    op('inbox_delivery_by_participant_when_approved', 'u4', 'PUT',
       'invitations/by-user/u2/inv3', {**DOMAIN_JOIN, 'status': 'approved'},
       'allow'),
    op('inbox_delivery_status_mismatch_denied', 'u4', 'PUT',
       'invitations/by-user/u2/inv3', {**DOMAIN_JOIN, 'status': 'declined'},
       'deny'),
    op('inbox_delivery_by_stranger_denied', 'u3', 'PUT',
       'invitations/by-user/u2/inv3', {**DOMAIN_JOIN, 'status': 'approved'},
       'deny'),
    op('canonical_status_back_to_pending_by_author', 'u1', 'PUT',
       'invitations/inv3/status', 'pending', 'allow'),
    # --- takeover attempts (review of PR #116) ---
    # Чужую User-модель нельзя переписать с другим type (иначе открывался бы
    # доступ к её полям). Попытка - полноценной пачкой (смена type +
    # продолжение реестра владельца): её может отвергнуть только правило
    # владельца. Голая запись поля чужой модели отвергается и без него
    # (.validate: контейнер пишется только с транзакцией реестра), поэтому
    # такой проверкой правило владельца не доказать. Свою модель владелец
    # пишет (write_own_user_field), удалить чужую не может
    # (delete_other_user_model). Жертва - u4: её модель и реестр до этой
    # операции не трогает ни одна другая, поэтому база к моменту проверки
    # одинакова при старых и новых правилах, и строка отчёта показывает
    # именно ужесточение (allowed -> denied).
    op('retype_other_user_model', 'u2', 'PATCH', '',
       {**tx('r4', 1, 'r4-0', 'u2', {'u4': ''}),
        'models/u4/type': 'TaskList'}, 'deny'),
    # Существующее приглашение авторизуется по данным в базе: посторонний
    # (u2 - не автор, не адресат и не участник домена inv2), знающий id, не
    # может переписать автора на себя.
    op('invitation_takeover_by_stranger', 'u2', 'PUT', 'invitations/inv2',
       {**DOMAIN_JOIN, 'originatorId': 'u2', 'inviteeId': 'u2'}, 'deny'),
    op('invitation_reassign_by_invitee', 'u2', 'PUT', 'invitations/inv3',
       {**DOMAIN_JOIN, 'originatorId': 'u2', 'inviteeId': 'u3'}, 'deny'),
    # Домен и адресат существующего приглашения тоже неизменны (#116): иначе
    # после голосования его переподвешивают на другой домен или адресата.
    # PATCH на родительский путь (merge, как пишет клиент): PATCH скалярного
    # пути REST RTDB не принимает (требует JSON-объект).
    op('invitation_domain_immutable', 'u1', 'PATCH',
       'invitations/inv3', {'domainId': 'd-other'}, 'deny'),
    op('invitation_invitee_immutable', 'u1', 'PATCH',
       'invitations/inv3', {'inviteeId': 'u3'}, 'deny'),
    # Посторонний (не автор, не адресат, не участник домена) не удаляет.
    op('invitation_delete_by_stranger', 'u3', 'DELETE', 'invitations/inv3',
       None, 'deny'),
    # В чужом инбоксе запись пишет тот, кто назван автором, - и только
    # создав её; автора существующей записи сменить нельзя (в т.ч. назвав
    # себя автором).
    op('inbox_write_naming_another_author', 'u2', 'PUT',
       'invitations/by-user/u1/inv2',
       {**DOMAIN_JOIN, 'originatorId': 'u4', 'inviteeId': 'u1'}, 'deny'),
    op('inbox_author_updates_own_record', 'u2', 'PUT',
       'invitations/by-user/u1/inv2',
       {**DOMAIN_JOIN, 'originatorId': 'u2', 'inviteeId': 'u1',
        'domainId': '', 'status': 'accepted'}, 'allow'),
    op('inbox_author_is_immutable', 'u4', 'PUT',
       'invitations/by-user/u1/inv2',
       {**DOMAIN_JOIN, 'originatorId': 'u4', 'inviteeId': 'u1'}, 'deny'),
    # ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ RTDB: .validate не проверяется при записи null,
    # поэтому любой, у кого есть .write на приглашении, может стереть чужой
    # голос - здесь адресат стирает голос участника. Ожидание allow
    # фиксирует текущее состояние, чтобы его изменение (серверная
    # проверка) не прошло незамеченным.
    op('vote_erasure_known_limitation', 'u2', 'DELETE',
       'invitations/inv3/approvals/u4', None, 'allow'),
    # --- backward compatibility: реальные записи клиента без expect ---
    # Эти операции обязаны остаться разрешёнными при любых изменениях правил
    # (BREAK, если новые правила их запрещают).
    op('compat_create_user', 'u5', 'PATCH', '', user_with_registry('u5', 'r5')),
    op('compat_update_own_field', 'u5', 'PATCH', '', {
        **tx('r5', 1, 'r5-0', 'u5', {'u5': ''}),
        'models/u5/field1': 'value1'}),
    op('compat_link_tasklist_to_user', 'u5', 'PATCH', '', {
        'models/c5': {'id': 'c5', 'type': 'TaskList', 'title': 'List',
                      'parents': {'u5': 'User'}},
        'models/u5/children/c5': 'TaskList',
        **tx('r5', 2, 'r5-1', 'u5', {'c5': '', 'u5': ''})}),
    op('compat_create_domain_with_registry', 'u5', 'PATCH', '', {
        'models/d5': {'id': 'd5', 'type': 'Domain', 'title': 'D',
                      'registryId': 'r6', 'parents': {'u5': 'User'},
                      'participantsIds': {'u5': ''}},
        'models/u5/children/d5': 'Domain',
        'models/u5/domainsIds/d5': '',
        'registries/r6/metadata': {'id': 'r6', 'parentId': 'd5'},
        **tx('r6', 0, '', 'u5', {'d5': ''}),
        **tx('r5', 3, 'r5-2', 'u5', {'u5': ''})}),
    op('compat_link_timeline_event_to_domain', 'u5', 'PATCH', '', {
        'models/e5': {'id': 'e5', 'type': 'TimelineEvent', 'title': 'Event',
                      'originatorId': 'u5', 'parents': {'d5': 'Domain'}},
        'models/d5/children/e5': 'TimelineEvent',
        **tx('r6', 1, 'r6-0', 'u5', {'e5': '', 'd5': ''})}),
    op('compat_link_state_to_user', 'u5', 'PATCH', '', {
        'models/s5': {'id': 's5', 'type': 'FatigueState', 'ownerId': 'u5',
                      'intensity': 0.5, 'parents': {'u5': 'User'}},
        'models/u5/children/s5': 'FatigueState',
        **tx('r5', 4, 'r5-3', 'u5', {'s5': '', 'u5': ''})}),
    op('compat_delete_child_model', 'u5', 'PATCH', '', {'models/c5': None}),
    op('compat_read_model', 'u3', 'GET', 'models/d5', None),
    op('compat_read_registry_transactions', 'u3', 'GET',
       'registries/r6/transactions', None),
    # NB: .info/connected (service node the client listens to before login)
    # is not reachable over the emulator REST API; it is covered by the
    # SDK-level integration test (test/integration/rules_access_emulator_test.dart).
]


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode()


def forged_token(email: str) -> str:
    """Unsigned JWT accepted by the RTDB emulator (signature is not checked)."""
    header = {'alg': 'none', 'typ': 'JWT'}
    payload = {'sub': email.split('@')[0], 'email': email,
               'email_verified': True,
               'iat': int(time.time()), 'exp': int(time.time()) + 3600}
    return f'{b64url(json.dumps(header).encode())}.' \
           f'{b64url(json.dumps(payload).encode())}.'


def get_old_rules_from_git(base_ref: str) -> str:
    repo_root = subprocess.run(
        ['git', '-C', CLIENT_DIR, 'rev-parse', '--show-toplevel'],
        capture_output=True, text=True, check=True).stdout.strip()
    rel = os.path.relpath(DEFAULT_RULES, repo_root)
    r = subprocess.run(
        ['git', '-C', CLIENT_DIR, 'show', f'{base_ref}:{rel}'],
        capture_output=True, text=True, encoding='utf-8')
    if r.returncode != 0:
        return None  # rules file does not exist on the base ref (new file)
    return r.stdout


def start_emulator(port: int, initial_rules: str) -> subprocess.Popen:
    os.makedirs(WORK_DIR, exist_ok=True)
    with open(os.path.join(WORK_DIR, 'rules.json'), 'w',
              encoding='utf-8') as f:
        f.write(sanitize(initial_rules))
    with open(os.path.join(WORK_DIR, 'firebase.json'), 'w') as f:
        json.dump({'database': {'rules': 'rules.json'},
                   'emulators': {'database': {'port': port},
                                 'hub': {'port': port + 100},
                                 'ui': {'enabled': False}}}, f)
    firebase = os.environ.get('FIREBASE_TOOLS',
                              shutil.which('firebase') or 'firebase')

    # Флаг CI, чтобы Firebase CLI не задавал интерактивных вопросов
    my_env = os.environ.copy()
    my_env["CI"] = "true"

    emulator_log = os.path.join(WORK_DIR, 'emulator.log')
    global _emulator_log
    log = open(emulator_log, 'w', encoding='utf-8')
    _emulator_log = log
    proc = subprocess.Popen(
        [firebase, 'emulators:start', '--only', 'database',
         '--project', 'rules-compat-test'],
        cwd=WORK_DIR,
        stdout=log,
        stderr=subprocess.STDOUT,
        env=my_env,
        text=True
    )

    def stop() -> None:
        global _emulator_log
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        log.close()
        _emulator_log = None

    for _ in range(90):
        if proc.poll() is not None:
            log.close()
            _emulator_log = None
            raise RuntimeError(
                f'Firebase CLI exited with code {proc.returncode} before the '
                f'emulator came up (see {emulator_log})')
        try:
            urllib.request.urlopen(
                f'http://127.0.0.1:{port}/.json?ns=rules-compat-test',
                timeout=2)
            return proc
        except urllib.error.HTTPError:
            # emulator is up; HTTP error comes from rules, which is fine
            return proc
        except Exception:
            time.sleep(1)

    stop()
    raise RuntimeError(f'RTDB emulator failed to start (see {emulator_log})')


def put_rules(port: int, rules_src: str) -> None:
    rules = sanitize(rules_src)
    json.loads(rules)  # fail fast on unparseable rules
    with open(os.path.join(WORK_DIR, 'rules.json'), 'w',
              encoding='utf-8') as f:
        f.write(rules)
    url = (f'http://127.0.0.1:{port}/.settings/rules.json'
           f'?ns=rules-compat-test')
    req = urllib.request.Request(url, data=rules.encode(), method='PUT',
                                 headers={'Authorization': 'Bearer owner'})
    urllib.request.urlopen(req, timeout=10).read()


def run_operation(port: int, operation: dict) -> bool:
    token = forged_token(ACTORS[operation['actor']]) \
        if ACTORS[operation['actor']] else None
    auth = f'&auth={token}' if token else ''
    url = (f'http://127.0.0.1:{port}/{operation["path"]}.json'
           f'?ns=rules-compat-test{auth}')
    body = operation['body']
    data = None
    if body is not None:
        data = json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=operation['method'])
    try:
        urllib.request.urlopen(req, timeout=10).read()
        return True
    except urllib.error.HTTPError as e:
        if e.code in (401, 403):
            return False
        raise  # 404 = опечатка в пути, а не отказ правил


def evaluate_rules(port: int, rules_src: str) -> dict:
    put_rules(port, rules_src)
    # fresh database state per rules version
    req = urllib.request.Request(
        f'http://127.0.0.1:{port}/.json?ns=rules-compat-test', data=b'',
        method='DELETE', headers={'Authorization': 'Bearer owner'})
    urllib.request.urlopen(req, timeout=10).read()
    results = {}
    for operation in OPERATIONS:
        results[operation['name']] = run_operation(port, operation)
    return results


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--new', default=DEFAULT_RULES)
    ap.add_argument('--old', default=None,
                    help='Path to old rules; defaults to --base git ref')
    ap.add_argument('--base', default='origin/main',
                    help='Git ref to take old rules from (default: origin/main)')
    ap.add_argument('--port', type=int, default=9100)
    args = ap.parse_args()

    with open(args.new, encoding='utf-8') as f:
        new_src = f.read()
    if args.old:
        with open(args.old, encoding='utf-8') as f:
            old_src = f.read()
    else:
        old_src = get_old_rules_from_git(args.base)
    if old_src is None:
        old_src = new_src
        print('No rules file on the base ref: only the access expectations '
              'of the new rules are checked.')

    emulator = start_emulator(args.port, old_src)
    try:
        old_res = evaluate_rules(args.port, old_src)
        new_res = evaluate_rules(args.port, new_src)
    finally:
        emulator.terminate()
        try:
            emulator.wait(timeout=10)
        except subprocess.TimeoutExpired:
            emulator.kill()
            emulator.wait()
        if _emulator_log is not None:
            _emulator_log.close()

    fmt = lambda allowed: 'allowed' if allowed else 'denied'  # noqa: E731
    print(f'{"operation":<38} {"actor":<6} {"old":<9} {"new":<9} '
          f'{"expected":<9} verdict')
    breaks = failures = relaxed = tightened = 0
    for operation in OPERATIONS:
        name = operation['name']
        o, n = old_res[name], new_res[name]
        expected = operation['expect']
        if expected == 'allow':
            ok = n
            verdict = 'ok' if ok else 'FAIL (must be allowed)'
        elif expected == 'deny':
            ok = not n
            verdict = 'ok' if ok else 'FAIL (must be denied)'
            if ok and o:
                verdict = 'ok (tightened)'
                tightened += 1
        else:
            ok = not (o and not n)
            if not ok:
                verdict = 'BREAK'
            elif n and not o:
                verdict = 'relaxed'
            else:
                verdict = 'ok'
        if verdict == 'BREAK':
            breaks += 1
        elif verdict.startswith('FAIL'):
            failures += 1
        elif verdict == 'relaxed':
            relaxed += 1
        print(f'{name:<38} {operation["actor"]:<6} {fmt(o):<9} {fmt(n):<9} '
              f'{(expected or "-"):<9} {verdict}')

    if breaks or failures:
        print(f'\nFAIL: {breaks} backward-compatibility break(s), '
              f'{failures} access expectation(s) not met.')
        return 1
    print(f'\nOK: no backward-compatibility breaks, all access expectations '
          f'met ({tightened} intentionally tightened'
          + (f', {relaxed} relaxed' if relaxed else '') + ')')
    return 0


if __name__ == '__main__':
    sys.exit(main())
