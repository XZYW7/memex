import json
from pathlib import Path
import tempfile
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import build_opener, ProxyHandler, Request
from uuid import uuid4

from cryptography.exceptions import InvalidTag
from notion_export import import_folder
from peer import EXCHANGE, PeerStore, compact, make_server, revision, seal, unseal


class PeerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.store = PeerStore(self.root / "store")
        self.key = self.store.key()
        server = make_server(("127.0.0.1", 0), self.store)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.url = "http://127.0.0.1:%d%s" % (server.server_port, EXCHANGE)

    def post(self, envelope):
        req = Request(self.url, data=compact(envelope).encode(), headers={"Content-Type": "application/json"})
        with build_opener(ProxyHandler({})).open(req, timeout=3) as response:
            return json.load(response)

    def sync(self, cards=()):
        rid = str(uuid4())
        req = {"deviceId": "test-phone", "requestId": rid, "cards": list(cards)}
        result = unseal(self.key, self.post(seal(self.key, req, "request")), "response")
        self.assertEqual(result["requestId"], rid)
        return result

    def change(self, card, **fields):
        data = dict(json.loads(card["payload"]), **fields)
        payload = compact(data)
        return {"id": data["fact_id"], "revision": revision(payload), "payload": payload, "baseRevision": card["revision"]}

    def diary(self, body):
        folder = self.root / "diary"
        folder.mkdir(exist_ok=True)
        (folder / ("2026-11-17 " + "a" * 32 + ".md")).write_text("# 2026-11-17\n\n" + body, encoding="utf-8")
        return import_folder(self.store, folder)

    def test_notion_phone_roundtrip_reimport_and_concurrent_edits(self):
        self.assertEqual(self.diary("第一天的日记")["added"], 1)
        self.assertEqual(self.diary("第一天的日记")["unchanged"], 1)
        original, = self.sync()["cards"]
        self.assertEqual(json.loads(original["payload"])["fact"], "第一天的日记")
        self.assertEqual(self.diary("Notion 更新")["updated"], 1)
        stale = self.change(original, fact="手机更新")
        refused = self.sync([stale])
        self.assertEqual(refused["conflicts"], [original["id"]])
        self.assertEqual(refused["cards"], [])
        current, = self.sync()["cards"]
        accepted = self.change(current, fact="手机更新")
        self.assertEqual(self.sync([accepted])["cards"][0]["revision"], accepted["revision"])
        self.assertEqual(self.sync([accepted])["conflicts"], [])
        self.assertEqual(self.diary("Notion 再次编辑")["conflicts"], 1)
        tombstone = self.change(accepted, deleted=True)
        self.assertTrue(json.loads(self.sync([tombstone])["cards"][0]["payload"])["deleted"])

    def test_reject_replay_reflection_and_revoked_key(self):
        req = {"deviceId": "one", "requestId": "same", "cards": []}
        envelope = seal(self.key, req, "request")
        result = self.post(envelope)
        with self.assertRaises(InvalidTag):
            unseal(self.key, result, "request")
        for env, status in [(envelope, 409), (result, 403)]:
            with self.assertRaises(HTTPError) as err:
                self.post(env)
            self.assertEqual(err.exception.code, status)
        self.store.rotate_key()
        with self.assertRaises(HTTPError) as err:
            self.post(envelope)
        self.assertEqual(err.exception.code, 403)

    def test_invalid_batch_rolls_back(self):
        self.diary("正文")
        card, = self.sync()["cards"]
        first = self.change(card, title="uncommitted")
        with self.assertRaises(HTTPError) as err:
            self.sync([first, {"id": "../bad"}])
        self.assertEqual(err.exception.code, 400)
        self.assertEqual(self.sync()["cards"][0], card)


if __name__ == "__main__":
    unittest.main()
