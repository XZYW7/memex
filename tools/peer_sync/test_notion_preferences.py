from pathlib import Path
import tempfile
import unittest

from notion_preferences import NotionConnection, NotionPreferences
from peer import PeerStore


class NotionPreferencesTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.store = PeerStore(Path(directory.name))
        self.connection = NotionConnection(
            "12345678-1234-4000-8000-123456789abc", "七", "ntn_test_value_only"
        )

    def test_session_only_does_not_persist_credentials(self):
        preferences = NotionPreferences(self.store)
        preferences.persistent = False
        preferences.save(self.connection)
        self.assertEqual(preferences.load(), self.connection)
        fresh = NotionPreferences(self.store)
        fresh.persistent = False
        self.assertIsNone(fresh.load())
        preferences.clear()
        self.assertIsNone(preferences.load())

    def test_windows_saves_encrypted_token_and_can_clear_it(self):
        preferences = NotionPreferences(self.store)
        if not preferences.persistent:
            self.skipTest("Windows DPAPI is only available on Windows")
        preferences.save(self.connection)
        self.assertNotIn(self.connection.token.encode(), self.store.path.read_bytes())
        self.assertNotIn(self.connection.token, repr(self.connection))
        reopened = NotionPreferences(self.store)
        self.assertEqual(reopened.load(), self.connection)
        reopened.clear()
        self.assertIsNone(preferences.load())


if __name__ == "__main__":
    unittest.main()
