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

sys.path.insert(0, HERE)
from prepare_firebase_rules import sanitize  # noqa: E402


# --- Actors ------------------------------------------------------------------
# Email local part = user id in models (auth.token.email == '<userId>@a.aa').
#   u1   - owner: her registry, domain and child models the scenario builds on
#   u2   - second user: invitee, outsider for u1's domain
#   u4   - participant of u1's domain (votes on invitations)
#   u3   - stranger: authenticated, unrelated to anything
#   bad  - authenticated with a foreign email (not an app account)
#   anon - no token at all
ACTORS = {
    'u1': 'u1@a.aa',
    'u2': 'u2@a.aa',
    'u4': 'u4@a.aa',
    'u3': 'u3@a.aa',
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

    proc = subprocess.Popen(
        [firebase, 'emulators:start', '--only', 'database',
         '--project', 'rules-compat-test'],
        cwd=WORK_DIR,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        env=my_env,
        text=True
    )

    for _ in range(90):
        if proc.poll() is not None:
            raise RuntimeError(
                f'Firebase CLI exited with code {proc.returncode} before the '
                f'emulator came up (see firebase-tools output)')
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

    proc.terminate()
    raise RuntimeError('RTDB emulator failed to start')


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
        if operation['method'] == 'PUT' and not isinstance(body, (dict, list)):
            data = json.dumps(body).encode()  # scalar / boolean literals
    req = urllib.request.Request(url, data=data, method=operation['method'])
    try:
        urllib.request.urlopen(req, timeout=10).read()
        return True
    except urllib.error.HTTPError as e:
        if e.code in (401, 403, 404):
            return False
        raise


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
