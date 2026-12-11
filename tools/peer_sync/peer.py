"""Local Memex card store and encrypted Wi-Fi exchange."""

import base64
from contextlib import closing, contextmanager
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import sqlite3
from urllib.parse import urlencode

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


CARD_ID = re.compile(r"[0-9]{4}/[0-9]{2}/[0-9]{2}\.md#ts_[0-9]{1,18}")
REVISION = re.compile(r"[0-9a-f]{64}")
MAX_CARD = 1024 * 1024
MAX_SNAPSHOT = 8 * MAX_CARD
MAX_BODY = 16 * MAX_CARD
EXCHANGE = "/api/peer-sync/v1/exchange"


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def revision(payload):
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def encode(raw):
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def decode(text):
    if not isinstance(text, str):
        raise ValueError("Invalid encoded field")
    return base64.b64decode(text + "=" * (-len(text) % 4), altchars=b"-_", validate=True)


class PeerStore:
    def __init__(self, directory):
        directory = Path(directory)
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.path = directory / "peer.sqlite"
        with self.transaction() as db:
            db.execute("CREATE TABLE IF NOT EXISTS cards (id TEXT PRIMARY KEY, revision TEXT NOT NULL, payload TEXT NOT NULL)")
            db.execute("CREATE TABLE IF NOT EXISTS imports (source TEXT PRIMARY KEY, card_id TEXT UNIQUE, imported_hash TEXT, source_hash TEXT)")
            db.execute("CREATE TABLE IF NOT EXISTS settings (name TEXT PRIMARY KEY, value BLOB NOT NULL)")
            db.execute("CREATE TABLE IF NOT EXISTS requests (device TEXT, id TEXT, PRIMARY KEY(device, id))")
            db.execute("INSERT OR IGNORE INTO settings VALUES ('key', ?)", (AESGCM.generate_key(256),))

    @contextmanager
    def transaction(self):
        with closing(sqlite3.connect(self.path, timeout=15)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            yield db

    def key(self):
        with closing(sqlite3.connect(self.path)) as db:
            return db.execute("SELECT value FROM settings WHERE name='key'").fetchone()[0]

    def pairing_uri(self, origin):
        return "memex-sync://pair?" + urlencode({"endpoint": origin, "key": encode(self.key())})

    def rotate_key(self):
        with self.transaction() as db:
            db.execute("UPDATE settings SET value=? WHERE name='key'", (AESGCM.generate_key(256),))

    def exchange(self, request, key):
        if not isinstance(request, dict):
            raise ValueError("Invalid request")
        device, request_id = request.get("deviceId"), request.get("requestId")
        if any(not isinstance(s, str) or not 1 <= len(s) <= 128 for s in (device, request_id)):
            raise ValueError("Missing device or request id")
        cards = request.get("cards")
        if not isinstance(cards, list) or len(cards) > 10000:
            raise ValueError("Invalid card list")
        conflicts, seen = set(), set()
        with self.transaction() as db:
            if db.execute("SELECT value FROM settings WHERE name='key'").fetchone()[0] != key:
                raise InvalidTag()
            if db.execute("SELECT 1 FROM requests WHERE device=? AND id=?", (device, request_id)).fetchone():
                raise ReplayedRequest()
            db.execute("INSERT INTO requests VALUES (?,?)", (device, request_id))
            for card in cards:
                if not isinstance(card, dict):
                    raise ValueError("Invalid card")
                fact_id, payload = card.get("id"), card.get("payload")
                base, digest = card.get("baseRevision"), card.get("revision")
                if not isinstance(fact_id, str) or not CARD_ID.fullmatch(fact_id) or fact_id in seen:
                    raise ValueError("Invalid or duplicate card id")
                seen.add(fact_id)
                if not isinstance(payload, str) or len(payload.encode()) > MAX_CARD or revision(payload) != digest:
                    raise ValueError("Invalid card revision or size")
                data = json.loads(payload)
                if (not isinstance(data, dict) or data.get("fact_id") != fact_id
                        or type(data.get("timestamp")) is not int or not isinstance(data.get("status"), str)):
                    raise ValueError("Invalid card data")
                if base is not None and (not isinstance(base, str) or not REVISION.fullmatch(base)):
                    raise ValueError("Invalid base revision")
                row = db.execute("SELECT revision FROM cards WHERE id=?", (fact_id,)).fetchone()
                current = row[0] if row else None
                if current == digest:
                    continue
                if current != base:
                    conflicts.add(fact_id)
                else:
                    db.execute("INSERT OR REPLACE INTO cards VALUES (?,?,?)", (fact_id, digest, payload))
            result = []
            total = 0
            for fact_id, digest, payload in db.execute("SELECT id,revision,payload FROM cards ORDER BY id"):
                if fact_id not in conflicts:
                    total += len(payload.encode())
                    if total > MAX_SNAPSHOT:
                        raise OverflowError("Workspace exceeds protocol v1 capacity")
                    result.append({"id": fact_id, "revision": digest, "payload": payload})
            response = {"requestId": request_id, "cards": result, "conflicts": sorted(conflicts)}
            if len(result) > 10000 or len(compact(response).encode()) > MAX_SNAPSHOT:
                raise OverflowError("Response exceeds protocol v1 capacity")
            return response


class ReplayedRequest(ValueError):
    pass


def aad(direction):
    return ("memex-peer-sync-v1/" + direction).encode("ascii")


def seal(key, value, direction):
    nonce = os.urandom(12)
    result = AESGCM(key).encrypt(nonce, compact(value).encode(), aad(direction))
    return {"version": 1, "nonce": encode(nonce), "ciphertext": encode(result[:-16]), "tag": encode(result[-16:])}


def unseal(key, envelope, direction):
    if not isinstance(envelope, dict) or envelope.get("version") != 1:
        raise ValueError("Unknown envelope")
    nonce, tag = decode(envelope["nonce"]), decode(envelope["tag"])
    if len(nonce) != 12 or len(tag) != 16:
        raise ValueError("Invalid envelope")
    plain = AESGCM(key).decrypt(nonce, decode(envelope["ciphertext"]) + tag, aad(direction))
    if len(plain) > MAX_SNAPSHOT:
        raise OverflowError("Message exceeds protocol v1 capacity")
    return json.loads(plain)


def make_server(address, store):
    class ExchangeHandler(BaseHTTPRequestHandler):
        def setup(self):
            super().setup()
            self.connection.settimeout(15)

        def do_POST(self):
            if self.path != EXCHANGE:
                return self.send_error(404)
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= MAX_BODY:
                    return self.send_error(413)
                key = store.key()
                req = unseal(key, json.loads(self.rfile.read(length)), "request")
                result = store.exchange(req, key)
                body = compact(seal(key, result, "response")).encode()
            except InvalidTag:
                return self.send_error(403)
            except ReplayedRequest:
                return self.send_error(409)
            except OverflowError:
                return self.send_error(413)
            except (ValueError, KeyError, TypeError, RecursionError):
                return self.send_error(400)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    return ThreadingHTTPServer(address, ExchangeHandler)
