#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Загрузка черновика версии Kinnee в RuStore через Public (S2S) API — шаг 50.

Автоматизирует ручной сценарий «создать черновик бета-версии и залить APK»:
  1. POST /public/auth/         — JWE-токен по ключу Publish API (ttl 900 c);
  2. POST .../application/<pkg>/version — черновик (предыдущий черновик RuStore
     удаляет автоматически, новый остаётся черновиком до модерации);
  3. POST .../version/<id>/apk  — загрузка APK (isMainApk=true).

СЕКРЕТЫ: ключ/токен читаются ТОЛЬКО из переменных окружения, в коде не хранятся
и не печатаются (ни сам ключ, ни подпись, ни токен не попадают в вывод).

  RUSTORE_API_TOKEN        — готовый токен Public API (если есть; тогда ключ не нужен)
  RUSTORE_KEY_ID           — id ключа Publish API из RuStore Консоли
  RUSTORE_PRIVATE_KEY_B64  — приватный ключ из консоли (строка Base64) ИЛИ
  RUSTORE_PRIVATE_KEY_FILE — путь к файлу ключа (Base64-DER или PEM)

Первый выкат делается руками через консоль (см. reports/50-release-infra.md):
Public API требует, чтобы у приложения уже была активная версия, а ключ
Publish API создаётся в консоли (Инструменты -> S2S API -> ключ Publish API).

Примеры:
  python3 tool/rustore_draft_upload.py --check-auth
  python3 tool/rustore_draft_upload.py \
      --apk build/app/outputs/flutter-apk/app-arm64-v8a-release.apk \
      --whats-new "Внутренняя сборка $(tool/release_version.sh | sed -n 's/^NAME=//p')"
"""

import argparse
import base64
import binascii
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import ssl
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timezone

BASE = "https://public-api-m.rustore.ru"
DEFAULT_PACKAGE = "app.kinnee.mobile"
DEFAULT_APK_MIME = "application/vnd.android.package-archive"
# У APК по умолчанию 5-минутный таймаут мало: черновик может весить >100 МБ.
HTTP_TIMEOUT_AUTH = 30
HTTP_TIMEOUT_JSON = 60
HTTP_TIMEOUT_UPLOAD = 900


class RuStoreError(Exception):
    pass


def log(msg: str) -> None:
    print(msg, flush=True)


def _ssl_context():
    # RUSTORE_CA_BUNDLE: приватный CA-bundle для окружений, где корень
    # Russian Trusted Root CA отсутствует в дефолтных сторах (GitHub-раннеры,
    # свежие инсталляции Python). По умолчанию — штатный полный verify.
    bundle = os.environ.get("RUSTORE_CA_BUNDLE", "")
    if bundle and os.path.isfile(bundle):
        return ssl.create_default_context(cafile=bundle)
    return None


def http_json(method: str, url: str, payload: dict, headers: dict, timeout: int) -> dict:
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=timeout, context=_ssl_context()) as response:
            raw = response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", "replace")
        raise RuStoreError("HTTP %s: %s" % (exc.code, raw[:500])) from None
    except urllib.error.URLError as exc:
        raise RuStoreError("сетевая ошибка: %s" % exc.reason) from None
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError:
        raise RuStoreError("не-JSON ответ: %s" % raw[:300]) from None
    code = str(parsed.get("code", ""))
    if code != "OK":
        # code/message не содержат секретов (токен нигде не эхоится).
        raise RuStoreError("код=%s, message=%s" % (code or "<нет>", parsed.get("message")))
    return parsed


def http_multipart(url: str, field: str, filename: str, content: bytes, mime: str,
                   headers: dict, timeout: int) -> dict:
    boundary = uuid.uuid4().hex
    body = b"".join([
        ("--%s\r\n" % boundary).encode(),
        ('Content-Disposition: form-data; name="%s"; filename="%s"\r\n'
         % (field, filename)).encode(),
        ("Content-Type: %s\r\n\r\n" % mime).encode(),
        content,
        ("\r\n--%s--\r\n" % boundary).encode(),
    ])
    request_headers = dict(headers)
    request_headers["Content-Type"] = "multipart/form-data; boundary=%s" % boundary
    request = urllib.request.Request(url, data=body, headers=request_headers, method="POST")
    try:
        with urllib.request.urlopen(request, timeout=timeout, context=_ssl_context()) as response:
            raw = response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", "replace")
        raise RuStoreError("HTTP %s: %s" % (exc.code, raw[:500])) from None
    except urllib.error.URLError as exc:
        # Обрыв сети на многовековой загрузке APK — не сырой traceback.
        raise RuStoreError("сетевая ошибка: %s" % exc.reason) from None
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError:
        raise RuStoreError("не-JSON ответ: %s" % raw[:300]) from None
    code = str(parsed.get("code", ""))
    if code != "OK":
        raise RuStoreError("код=%s, message=%s" % (code or "<нет>", parsed.get("message")))
    return parsed


def sign_message(message: str, key_id: str, key_b64: str, key_file: str) -> str:
    """SHA512withRSA(keyId + timestamp), ключ из консоли (Base64-DER или PEM).

    openssl dgst -sha512 -sign = PKCS#1 v1.5 по SHA-512-дайджесту сообщения
    (то же, что SHA512withRSA). Ключ лежит во временном файле с правами 0600
    и удаляется в finally. Никаких выводов ключа/подписи наружу. Замечание:
    macOS-овский /usr/bin/openssl — LibreSSL (pkeyutl без -inform), поэтому
    DER-ключ сперва конвертируется в PEM отдельной командой.
    """
    key_path = None
    msg_path = None
    sig_path = None
    try:
        if key_file:
            with open(key_file, "rb") as fh:
                key_raw = fh.read()
        elif key_b64:
            try:
                key_raw = base64.b64decode(key_b64)
            except (binascii.Error, ValueError):
                raise RuStoreError(
                    "RUSTORE_PRIVATE_KEY_B64 не является корректным Base64") from None
        else:
            raise RuStoreError("нет ключа: задайте RUSTORE_PRIVATE_KEY_B64 или RUSTORE_PRIVATE_KEY_FILE")

        if key_raw.startswith(b"-----BEGIN"):
            key_path = _new_secret_file()
            with open(key_path, "wb") as fh:
                fh.write(key_raw)
        else:
            # Base64 из консоли декодирован в DER-тело: конвертируем в PEM.
            der_path = _new_secret_file()
            key_path = _new_secret_file()
            try:
                with open(der_path, "wb") as fh:
                    fh.write(key_raw)
                try:
                    proc = subprocess.run(
                        ["openssl", "pkey", "-inform", "DER", "-in", der_path, "-out", key_path],
                        capture_output=True)
                except OSError as exc:
                    raise RuStoreError("openssl недоступен: %s" % exc) from None
                if proc.returncode != 0:
                    raise RuStoreError("openssl pkey не смог конвертировать DER-ключ в PEM")
            finally:
                os.unlink(der_path)

        with tempfile.NamedTemporaryFile(prefix="rs_msg_", delete=False) as msg_fh:
            msg_path = msg_fh.name
            msg_fh.write(message.encode("utf-8"))
        sig_path = _new_secret_file()

        try:
            proc = subprocess.run(["openssl", "dgst", "-sha512", "-sign", key_path,
                                   "-out", sig_path, msg_path], capture_output=True)
        except OSError as exc:
            raise RuStoreError("openssl недоступен: %s" % exc) from None
        if proc.returncode != 0:
            raise RuStoreError("openssl dgst не смог подписать (проверьте формат ключа)")
        with open(sig_path, "rb") as fh:
            return base64.b64encode(fh.read()).decode()
    finally:
        for path in (key_path, msg_path, sig_path):
            if path and os.path.exists(path):
                os.unlink(path)


def _new_secret_file() -> str:
    fd, path = tempfile.mkstemp(prefix="rs_key_", suffix=".pem")
    os.close(fd)
    os.chmod(path, 0o600)
    return path


def mint_token(key_id: str, key_b64: str, key_file: str) -> str:
    timestamp = datetime.now(timezone.utc).isoformat(timespec="milliseconds")
    signature = sign_message(key_id + timestamp, key_id, key_b64, key_file)
    parsed = http_json(
        "POST", BASE + "/public/auth/",
        {"keyId": key_id, "timestamp": timestamp, "signature": signature},
        {"Content-Type": "application/json", "User-Agent": "kinnee-release/1.0"},
        HTTP_TIMEOUT_AUTH,
    )
    body = parsed.get("body") or {}
    token = body.get("jwe")
    if not token:
        raise RuStoreError("auth: в ответе нет jwe")
    return token


def extract_version_id(parsed: dict) -> int:
    body = parsed.get("body")
    if isinstance(body, int):
        return body
    if isinstance(body, dict):
        for key in ("versionId", "version_id", "id"):
            if isinstance(body.get(key), int):
                return body[key]
    raise RuStoreError("не смог вытащить versionId из ответа: %r" % (body,))


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Черновик бета-версии в RuStore через Public (S2S) API.",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--apk", help="путь к .apk (для AAB есть отдельный эндпоинт — не реализован)")
    parser.add_argument("--package", default=os.environ.get("RUSTORE_PACKAGE", DEFAULT_PACKAGE),
                        help="имя пакета (по умолчанию %s)" % DEFAULT_PACKAGE)
    parser.add_argument("--app-name", help="название версии (необязательно; иначе из активной версии)")
    parser.add_argument("--whats-new", help="текст «Что нового» или @путь-к-файлу")
    parser.add_argument("--testing", choices=["BETA", "RELEASE"], default="BETA",
                        help="BETA — черновик бета-версии (внутренний трек); RELEASE — релизный черновик")
    parser.add_argument("--publish", choices=["MANUAL", "INSTANTLY", "DELAYED"], default="MANUAL",
                        help="тип публикации, по умолчанию MANUAL (без ручного подтверждения не выкатится)")
    parser.add_argument("--check-auth", action="store_true",
                        help="только проверка авторизации (токен), без создания черновика")
    parser.add_argument("--dry-run", action="store_true",
                        help="проверить аргументы и наличие ключей без сети")
    args = parser.parse_args()

    key_id = os.environ.get("RUSTORE_KEY_ID", "")
    key_b64 = os.environ.get("RUSTORE_PRIVATE_KEY_B64", "")
    key_file = os.environ.get("RUSTORE_PRIVATE_KEY_FILE", "")
    token = os.environ.get("RUSTORE_API_TOKEN", "")

    whats_new = ""
    if args.whats_new:
        if args.whats_new.startswith("@"):
            try:
                with open(args.whats_new[1:], "r", encoding="utf-8") as fh:
                    whats_new = fh.read().strip()
            except OSError as exc:
                parser.error("--whats-new @файл недоступен: %s" % exc)
        else:
            whats_new = args.whats_new

    if args.dry_run:
        log("dry-run: пакет=%s, testing=%s, publish=%s" % (args.package, args.testing, args.publish))
        if not token:
            missing = [name for name, value in
                       (("RUSTORE_KEY_ID", key_id), ("RUSTORE_PRIVATE_KEY_B64|FILE", key_b64 or key_file))
                       if not value]
            if missing:
                log("dry-run: НЕ хватает секретов: %s" % ", ".join(missing))
                return 1
        if args.check_auth:
            log("dry-run: авторизация пропущена (--dry-run)")
            return 0
        if not args.apk or not os.path.isfile(args.apk):
            log("dry-run: APK не задан или не существует (--apk)")
            return 1
        log("dry-run: всё на месте, сетевых вызовов не было")
        return 0

    headers = {"Public-Token": token, "User-Agent": "kinnee-release/1.0",
               "Accept-Version": "v1", "Content-Type": "application/json"}

    if not token:
        if not key_id:
            log("ошибка: нет RUSTORE_API_TOKEN и нет RUSTORE_KEY_ID (ключ Publish API из консоли)")
            return 1
        try:
            token = mint_token(key_id, key_b64, key_file)
        except RuStoreError as exc:
            log("ошибка auth: %s" % exc)
            return 1
        log("auth OK: токен получен (ttl 900 c)")
        headers["Public-Token"] = token
    else:
        log("auth: использую RUSTORE_API_TOKEN из окружения")

    if args.check_auth:
        log("check-auth OK")
        return 0

    if not args.apk or not os.path.isfile(args.apk):
        log("ошибка: APK не задан или не существует (--apk)")
        return 1

    draft_body: dict = {"publishType": args.publish}
    if args.testing == "BETA":
        draft_body["testingType"] = "BETA"
    if whats_new:
        draft_body["whatsNew"] = whats_new
    if args.app_name:
        draft_body["appName"] = args.app_name

    url = "%s/public/v1/application/%s/version" % (BASE, args.package)
    log("создаю черновик (%s, %s): %s" % (args.testing, args.publish, args.package))
    try:
        parsed = http_json("POST", url, draft_body, headers, HTTP_TIMEOUT_JSON)
    except RuStoreError as exc:
        log("ошибка create-draft: %s" % exc)
        log("подсказка: Public API требует хотя бы одну АКТИВНУЮ версию приложения; "
            "если её ещё нет — первый черновик залейте руками через консоль.")
        return 1
    version_id = extract_version_id(parsed)
    log("черновик создан: versionId=%s" % version_id)

    upload_url = "%s/public/v1/application/%s/version/%s/apk?isMainApk=true&servicesType=Unknown" % (
        BASE, args.package, version_id)
    log("загружаю APK: %s" % args.apk)
    with open(args.apk, "rb") as fh:
        content = fh.read()
    try:
        parsed = http_multipart(upload_url, "file", os.path.basename(args.apk), content,
                                DEFAULT_APK_MIME, headers, HTTP_TIMEOUT_UPLOAD)
    except RuStoreError as exc:
        log("ошибка upload-apk: %s" % exc)
        return 1

    detected = parsed.get("body") or {}
    if isinstance(detected, dict) and detected.get("permissions"):
        log("разрешения, найденные в APK: %s" % json.dumps(detected["permissions"], ensure_ascii=False))
    log("Готово: черновик versionId=%s в консоли RuStore. Установочный файл станет "
        "виден в консоли после отправки черновика на модерацию (руками)." % version_id)
    return 0


if __name__ == "__main__":
    sys.exit(main())
