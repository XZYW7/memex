"""Store this computer's Notion connection alongside the local peer settings."""

import base64
import ctypes
from ctypes import wintypes
from dataclasses import dataclass, field
import json
import sys


_SETTING = "notion_connection"
_DPAPI_UI_FORBIDDEN = 0x1


@dataclass(frozen=True)
class NotionConnection:
    page_id: str
    author: str
    token: str = field(repr=False)


class _DataBlob(ctypes.Structure):
    _fields_ = [
        ("size", wintypes.DWORD),
        ("buffer", ctypes.POINTER(ctypes.c_ubyte)),
    ]


def _dpapi(data, *, encrypt):
    source_buffer = (ctypes.c_ubyte * len(data)).from_buffer_copy(data)
    source = _DataBlob(len(data), source_buffer)
    destination = _DataBlob()

    crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
    transform = crypt32.CryptProtectData if encrypt else crypt32.CryptUnprotectData
    transform.argtypes = [
        ctypes.POINTER(_DataBlob),
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(_DataBlob),
    ]
    transform.restype = wintypes.BOOL
    if not transform(ctypes.byref(source), None, None, None, None,
                     _DPAPI_UI_FORBIDDEN, ctypes.byref(destination)):
        raise ctypes.WinError(ctypes.get_last_error())

    try:
        return ctypes.string_at(destination.buffer, destination.size)
    finally:
        if not encrypt:
            ctypes.memset(destination.buffer, 0, destination.size)
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.LocalFree.argtypes = [ctypes.c_void_p]
        kernel32.LocalFree.restype = ctypes.c_void_p
        kernel32.LocalFree(destination.buffer)


class NotionPreferences:
    def __init__(self, store):
        self.store = store
        self.persistent = sys.platform == "win32"
        self._session = None

    def load(self):
        if not self.persistent:
            return self._session
        with self.store.transaction() as db:
            row = db.execute("SELECT value FROM settings WHERE name=?", (_SETTING,)).fetchone()
        if row is None:
            return None

        try:
            values = json.loads(row[0])
            page_id = values["page_id"]
            author = values["author"]
            token = _dpapi(base64.b64decode(values["token"], validate=True),
                           encrypt=False).decode("utf-8")
            if not all(isinstance(item, str) and item.strip() for item in (page_id, author, token)):
                raise ValueError
        except (OSError, KeyError, TypeError, ValueError):
            raise ValueError("无法解密已保存的 Notion 连接，请重新设置") from None
        return NotionConnection(page_id, author, token)

    def save(self, connection):
        if not self.persistent:
            self._session = connection
            return

        encrypted = _dpapi(connection.token.encode("utf-8"), encrypt=True)
        values = {
            "page_id": connection.page_id,
            "author": connection.author,
            "token": base64.b64encode(encrypted).decode("ascii"),
        }
        with self.store.transaction() as db:
            db.execute("INSERT OR REPLACE INTO settings VALUES (?, ?)",
                       (_SETTING, json.dumps(values, ensure_ascii=False)))

    def clear(self):
        if not self.persistent:
            self._session = None
            return

        with self.store.transaction() as db:
            db.execute("DELETE FROM settings WHERE name=?", (_SETTING,))
