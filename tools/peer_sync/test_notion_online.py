from datetime import date
from io import BytesIO
import json
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError
from uuid import UUID, uuid4

from notion_export import import_page
from notion_online import NOTION_VERSION, NotionClient, NotionError, parse_page_id, sync_diary
from peer import PeerStore, compact, revision


ROOT, MONTH, DAY, OTHER, UNSIGNED, MISC, TOGGLE, MOVED = tuple(
    str(UUID(int=n)) for n in range(1, 9)
)
TITLE = "20261210-七"
VERSION_1 = "2026-12-10T08:00:00.000Z"
VERSION_2 = "2026-12-10T09:00:00.000Z"


def child(page_id, title):
    return {"type": "child_page", "id": page_id, "child_page": {"title": title}}


def metadata(title, parent=MONTH, edited=VERSION_1):
    return {
        "last_edited_time": edited,
        "parent": {"type": "page_id", "page_id": parent},
        "properties": {"title": {"type": "title", "title": [{"plain_text": title}]}},
    }


class ImportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.store = PeerStore(directory.name)
        self.client = Mock(spec=NotionClient)
        self.children = {
            ROOT: [child(MONTH, "2026-12"), child(MISC, "目录外的页面")],
            MONTH: [child(DAY, TITLE), child(OTHER, "20261210-檬"), child(UNSIGNED, "20261212")],
        }
        self.client.children.side_effect = lambda block: self.children[block]
        self.pages = {DAY: metadata(TITLE)}
        self.client.page.side_effect = lambda page: self.pages[page]
        self.client.markdown.return_value = {
            "markdown": "# " + TITLE + "\n\n这是正文", "truncated": False, "unknown_block_ids": [],
        }
        self.source = "notion:" + UUID(DAY).hex

    def sync(self):
        return sync_diary(self.store, self.client, ROOT, author="七")

    def phone_cards(self):
        exchange = self.store.exchange(
            {"deviceId": "test-phone", "requestId": str(uuid4()), "cards": []},
            self.store.key(),
        )
        return [json.loads(card["payload"]) for card in exchange["cards"]]

    def payload(self):
        card, = self.phone_cards()
        return card

    def edit_locally(self, body):
        card = self.payload()
        card["fact"] = body
        payload = compact(card)
        with self.store.transaction() as db:
            db.execute("UPDATE cards SET payload=?, revision=?", (payload, revision(payload)))

    def test_only_signed_children_are_read_and_pages_are_incremental(self):
        self.children[MONTH].append({"type": "toggle", "has_children": True, "id": TOGGLE})
        self.children[TOGGLE] = [child(MOVED, "20261211–七")]
        # Moved away after discovery. Metadata is checked again before reading.
        self.pages[MOVED] = metadata("20261211–七", parent=MISC)
        report = self.sync()
        self.assertEqual(report, dict(added=1, updated=0, unchanged=0, conflicts=0,
                                      skipped=1, skipped_authorship=2))
        card = self.payload()
        self.assertEqual(card["title"], TITLE)
        self.assertEqual(card["fact"], "这是正文")
        self.client.markdown.assert_called_once_with(DAY)
        self.assertEqual({call.args[0] for call in self.client.page.call_args_list}, {DAY, MOVED})
        self.assertNotIn(MISC, [call.args[0] for call in self.client.children.call_args_list])

        self.pages[DAY] = metadata(TITLE, edited="2026-12-10T16:00:00+08:00")
        self.assertEqual(self.sync()["unchanged"], 1)
        self.client.markdown.assert_called_once_with(DAY)
        self.pages[DAY] = metadata(TITLE, edited=VERSION_2)
        self.client.markdown.return_value = {"markdown": "这是 Notion 更新"}
        self.assertEqual(self.sync()["updated"], 1)
        self.assertEqual(self.payload()["fact"], "这是 Notion 更新")

    def test_first_pull_updates_existing_export_in_place(self):
        import_page(self.store, self.source, date(2026, 12, 10), TITLE, "导出原文")
        original = self.payload()
        self.assertEqual(self.sync()["updated"], 1)
        updated = self.payload()
        self.assertEqual(updated["fact_id"], original["fact_id"])
        self.assertEqual(updated["fact"], "这是正文")
        self.assertEqual(self.sync()["unchanged"], 1)
        self.client.markdown.assert_called_once_with(DAY)

    def test_old_file_import_does_not_hide_current_notion_version(self):
        self.pages[DAY] = metadata(TITLE, edited=VERSION_2)
        self.assertEqual(self.sync()["added"], 1)
        self.assertEqual(import_page(self.store, self.source, date(2026, 12, 10),
                                     TITLE, "较早导出的原文"), "updated")
        self.pages[DAY] = metadata(TITLE, edited=VERSION_1)
        self.assertEqual(self.sync()["unchanged"], 1)
        self.assertEqual(self.payload()["fact"], "较早导出的原文")
        self.client.markdown.assert_called_once_with(DAY)
        self.pages[DAY] = metadata(TITLE, edited=VERSION_2)
        self.assertEqual(self.sync()["updated"], 1)
        self.assertEqual(self.payload()["fact"], "这是正文")
        self.assertEqual(self.sync()["unchanged"], 1)
        self.assertEqual(self.client.markdown.call_count, 2)

    def test_incomplete_response_and_local_conflicts_are_retried(self):
        self.client.markdown.return_value = {"markdown": "截断", "truncated": True}
        self.assertEqual(self.sync()["skipped"], 1)
        self.client.markdown.return_value = {"markdown": "完整正文"}
        self.assertEqual(self.sync()["added"], 1)
        self.edit_locally("手机编辑")
        self.pages[DAY] = metadata(TITLE, edited=VERSION_2)
        self.client.markdown.return_value = {"markdown": "Notion 编辑"}
        self.assertEqual(self.sync()["conflicts"], 1)
        self.assertEqual(self.sync()["conflicts"], 1)
        self.assertEqual(self.client.markdown.call_count, 4)
        self.assertEqual(self.payload()["fact"], "手机编辑")

    def test_rename_after_discovery_cannot_read_other_author_body(self):
        self.pages[DAY] = metadata("20261210-檬")
        self.assertEqual(self.sync()["skipped_authorship"], 3)
        self.client.markdown.assert_not_called()
        self.assertEqual(self.phone_cards(), [])


class ClientTests(unittest.TestCase):
    def test_page_links_and_ids(self):
        raw = UUID(ROOT).hex
        self.assertEqual(parse_page_id(f"https://app.notion.com/p/{raw}?pvs=4"), ROOT)
        self.assertEqual(parse_page_id(f"https://www.notion.so/Diary-{raw}"), ROOT)
        self.assertEqual(parse_page_id(raw), ROOT)
        for bad in (f"http://notion.so/{raw}", f"https://notion.so.example.org/{raw}", "invalid"):
            with self.subTest(bad=bad), self.assertRaises(NotionError):
                parse_page_id(bad)

    def test_child_list_paginates_with_versioned_api_headers(self):
        client = NotionClient("mock-test-secret")
        client._opener = Mock()
        client._opener.open.side_effect = [
            BytesIO(json.dumps({"results": [child(MONTH, "2026-12")],
                                "has_more": True, "next_cursor": "page / 2"}).encode()),
            BytesIO(json.dumps({"results": [child(MISC, "其他")], "has_more": False}).encode()),
        ]
        with patch("notion_online.sleep"):
            pages = list(client.children(ROOT))
        self.assertEqual([page["id"] for page in pages], [MONTH, MISC])
        first, second = [call.args[0] for call in client._opener.open.call_args_list]
        self.assertEqual(first.get_method(), "GET")
        self.assertEqual(first.get_header("Notion-version"), NOTION_VERSION)
        self.assertEqual(first.get_header("Authorization"), "Bearer mock-test-secret")
        self.assertEqual(first.full_url, f"https://api.notion.com/v1/blocks/{ROOT}/children?page_size=100")
        self.assertIn("start_cursor=page+%2F+2", second.full_url)

    def test_redirect_cannot_forward_authorization(self):
        client = NotionClient("mock-test-secret")
        handler, = [handler for handler in client._opener.handlers
                    if hasattr(handler, "redirect_request")]
        self.assertIsNone(handler.redirect_request(None, None, 302, "redirect", None,
                                                    "https://elsewhere.invalid/"))

    def test_rate_limit_retries_without_disclosing_response_details(self):
        client = NotionClient("mock-test-secret")
        client._opener = Mock()
        client._opener.open.side_effect = [
            HTTPError("https://api.notion.com/", 429, "private mocked text",
                      {"Retry-After": "3"}, BytesIO()),
            HTTPError("https://api.notion.com/", 401, "private mocked text", {}, BytesIO()),
        ]
        with patch("notion_online.sleep") as delay, self.assertRaises(NotionError) as caught:
            client.page(ROOT)
        self.assertEqual(caught.exception.status, 401)
        self.assertNotIn("private", str(caught.exception))
        self.assertNotIn("mock-test-secret", str(caught.exception))
        delay.assert_any_call(3)


if __name__ == "__main__":
    unittest.main()
