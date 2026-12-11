"""Isolated live-server fixture for the Dart client integration test."""
import json
from pathlib import Path
import sys
import tempfile
import threading

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "tools" / "peer_sync"))
from notion_export import import_folder
from peer import PeerStore, compact, make_server, revision

with tempfile.TemporaryDirectory(prefix="memex-dart-peer-") as directory:
    store = PeerStore(directory)
    server = make_server(("127.0.0.1", 0), store)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(store.pairing_uri("http://127.0.0.1:%d" % server.server_port), flush=True)
    for line in sys.stdin:
        command = json.loads(line)
        if command["action"] == "stop":
            break
        if command["action"] == "put":
            data = command["data"]
            payload = compact(data)
            with store.transaction() as db:
                db.execute("INSERT OR REPLACE INTO cards VALUES (?,?,?)", (data["fact_id"], revision(payload), payload))
            print("ok", flush=True)
        if command["action"] == "import_notion":
            folder = Path(directory) / "notion"
            folder.mkdir(exist_ok=True)
            page = folder / ("2026-12-05 " + "a" * 32 + ".md")
            page.write_text("# 2026-12-05\n\n" + command["body"], encoding="utf-8")
            print(json.dumps(import_folder(store, folder)), flush=True)
    server.shutdown()
    server.server_close()
