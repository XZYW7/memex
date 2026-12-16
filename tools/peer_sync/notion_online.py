"""Read signed journal entries directly from a Notion page tree."""

from contextlib import nullcontext
from datetime import datetime, timezone
import json
import re
from time import monotonic, sleep
from urllib.error import HTTPError
from urllib.parse import unquote, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import UUID

from notion_export import import_page, journal_date, title_authors
from peer import MAX_CARD


NOTION_VERSION = "2026-12-01"
_NOTION_ORIGIN = "https://api.notion.com/v1"
_ID = r"(?:[0-9a-f]{32}|[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})"
_MONTH = re.compile(r"20[0-9]{2}-(?:0[1-9]|1[0-2])")
_PAGE_CONTAINERS = {
    "bulleted_list_item",
    "column",
    "column_list",
    "heading_1",
    "heading_2",
    "heading_3",
    "numbered_list_item",
    "toggle",
}
_MAX_RESPONSE = 8 * MAX_CARD


class NotionError(ValueError):
    def __init__(self, message, *, status=None):
        super().__init__(message)
        self.status = status


def parse_page_id(url_or_id):
    """Return the UUID in a Notion page link or a bare page ID."""
    if not isinstance(url_or_id, str):
        raise NotionError("请填写 Notion 父页面链接或页面 ID。")
    value = url_or_id.strip()
    if re.fullmatch(_ID, value, re.I):
        return str(UUID(value))
    try:
        link = urlsplit(value)
        host = link.hostname or ""
        if (
            link.scheme == "https"
            and link.username is None
            and link.password is None
            and link.port in (None, 443)
            and (
                host in {"notion.so", "notion.com"}
                or host.endswith((".notion.so", ".notion.com", ".notion.site"))
            )
        ):
            slug = unquote(link.path.rstrip("/").rsplit("/", 1)[-1])
            match = re.search(r"(?:^|-)(" + _ID + r")$", slug, re.I)
            if match:
                return str(UUID(match[1]))
    except ValueError:
        pass
    raise NotionError("请填写 Notion 父页面链接或页面 ID。")


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class NotionClient:
    def __init__(self, token):
        token = token.strip()
        if not token or not token.isascii() or any(ch.isspace() for ch in token):
            raise NotionError("请填写有效的 Notion 集成密钥。")
        self._token = token
        self._opener = build_opener(_NoRedirect())
        self._last_request = 0.0

    def _request(self, path, **query):
        url = _NOTION_ORIGIN + path
        if query:
            url += "?" + urlencode(query)
        request = Request(
            url,
            method="GET",
            headers={
                "Accept": "application/json",
                "Authorization": "Bearer " + self._token,
                "Notion-Version": NOTION_VERSION,
            },
        )
        for attempt in range(3):
            sleep(max(0.0, 0.35 - (monotonic() - self._last_request)))
            self._last_request = monotonic()
            try:
                with self._opener.open(request, timeout=20) as response:
                    raw = response.read(_MAX_RESPONSE + 1)
            except HTTPError as error:
                status = error.code
                retry_after = error.headers.get("Retry-After", "") if error.headers else ""
                error.close()
                if attempt < 2 and status in (429, 500, 502, 503, 504, 529):
                    delay = attempt + 1
                    if retry_after.isascii() and retry_after.isdigit() and len(retry_after) <= 3:
                        delay = int(retry_after)
                    if delay <= 30:
                        sleep(delay)
                        continue
                messages = {
                    401: "Notion 集成密钥无效或已失效。",
                    403: "Notion 集成需要页面读取权限。",
                    404: "未找到 Notion 页面。请确认页面链接，并把父页面共享给该集成。",
                    429: "Notion 请求过于频繁，请稍后重试。",
                }
                raise NotionError(
                    messages.get(status, f"Notion 请求失败（HTTP {status}）。"),
                    status=status,
                ) from None
            except (OSError, ValueError):
                raise NotionError("无法连接 Notion，请检查网络后重试。") from None
            if len(raw) > _MAX_RESPONSE:
                raise NotionError("Notion 页面响应过大。", status=413)
            try:
                data = json.loads(raw)
            except (ValueError, RecursionError):
                raise NotionError("Notion 返回了无法读取的数据。") from None
            if not isinstance(data, dict):
                raise NotionError("Notion 返回了无法读取的数据。")
            return data

    def children(self, block_id):
        page = parse_page_id(block_id)
        params = {"page_size": 100}
        seen_cursors = set()
        while True:
            data = self._request(f"/blocks/{page}/children", **params)
            results = data.get("results")
            if not isinstance(results, list) or not all(isinstance(block, dict) for block in results):
                raise NotionError("Notion 返回的子页面列表格式有误。")
            yield from results
            if not data.get("has_more"):
                break
            cursor = data.get("next_cursor")
            if not isinstance(cursor, str) or not cursor or cursor in seen_cursors:
                raise NotionError("Notion 返回的分页标记无效。")
            seen_cursors.add(cursor)
            params["start_cursor"] = cursor

    def page(self, page_id):
        return self._request(f"/pages/{parse_page_id(page_id)}")

    def markdown(self, page_id):
        return self._request(f"/pages/{parse_page_id(page_id)}/markdown")


def _child_pages(client, root):
    pending = [root]
    visited = set()
    while pending:
        block_id = pending.pop()
        if block_id in visited:
            continue
        visited.add(block_id)
        for block in client.children(block_id):
            if block.get("archived") or block.get("in_trash"):
                continue
            kind = block.get("type")
            if kind == "child_page":
                try:
                    title = block["child_page"]["title"].strip()
                    yield parse_page_id(block["id"]), title, {block_id, root}
                except (AttributeError, KeyError, TypeError):
                    raise NotionError("Notion 返回的子页面列表格式有误。") from None
            elif block.get("has_children") and kind in _PAGE_CONTAINERS:
                pending.append(parse_page_id(block.get("id")))


def _edited_at(page):
    try:
        value = page["last_edited_time"]
        edited = datetime.fromisoformat(value[:-1] + "+00:00" if value.endswith("Z") else value)
        if edited.tzinfo is None:
            raise ValueError()
        return edited.astimezone(timezone.utc).isoformat(timespec="microseconds")
    except (AttributeError, KeyError, TypeError, ValueError):
        raise NotionError("Notion 日记缺少有效的修改时间。") from None


def _page_title(page):
    for property_data in page.get("properties", {}).values():
        if property_data.get("type") == "title":
            return "".join(part["plain_text"] for part in property_data["title"]).strip()
    return ""


def _already_imported(db, source, edited):
    cached = db.execute(
        """SELECT online.edited_at, online.source_hash, imports.source_hash
           FROM notion_online_versions AS online
           LEFT JOIN imports ON imports.source = online.source
           WHERE online.source = ?""",
        (source,),
    ).fetchone()
    if cached is None:
        return False
    previous, previous_hash, imported_hash = cached
    return previous > edited or (
        previous == edited and previous_hash is not None and previous_hash == imported_hash
    )


class _TransactionStore:
    """Let the existing importer write into the active sync transaction."""

    def __init__(self, db):
        self.db = db

    def transaction(self):
        return nullcontext(self.db)


def _save_page(store, source, edited, day, title, body):
    with store.transaction() as db:
        if _already_imported(db, source, edited):
            return "unchanged"
        result = import_page(_TransactionStore(db), source, day, title, body)
        if result in ("added", "updated", "unchanged"):
            db.execute(
                """INSERT OR REPLACE INTO notion_online_versions (source, edited_at, source_hash)
                   SELECT source, ?, source_hash FROM imports WHERE source = ?""",
                (edited, source),
            )
        return result


def _sync_page(store, client, page_id, parent_ids, author):
    source = "notion:" + UUID(page_id).hex
    page = client.page(page_id)
    if page.get("in_trash") or page.get("archived"):
        return "skipped"
    parent = page.get("parent", {})
    parent_type = parent.get("type")
    if parent_type not in ("page_id", "block_id") or parse_page_id(parent.get(parent_type)) not in parent_ids:
        return "skipped"
    title = _page_title(page)
    day = journal_date(title)
    if day is None or title_authors(title) != {author}:
        return "skipped_authorship"
    edited = _edited_at(page)
    with store.transaction() as db:
        if _already_imported(db, source, edited):
            return "unchanged"
    result = client.markdown(page_id)
    if result.get("truncated") or result.get("unknown_block_ids"):
        return "skipped"
    markdown = result.get("markdown")
    if not isinstance(markdown, str):
        raise NotionError("Notion 返回的日记正文格式有误。")
    body = markdown.strip()
    if body.split("\n", 1)[0].strip() == "# " + title:
        body = body.partition("\n")[2].strip()
    if not body or len(body.encode("utf-8")) > MAX_CARD:
        return "skipped"
    return _save_page(store, source, edited, day, title, body)


def sync_diary(store, client, root_url, author="七"):
    """Pull dated pages with the chosen signature from a parent or its months."""
    if author not in ("七", "檬"):
        raise NotionError("请填写页面标题里的署名。")
    root = parse_page_id(root_url)
    with store.transaction() as db:
        db.execute(
            """CREATE TABLE IF NOT EXISTS notion_online_versions (
                source TEXT PRIMARY KEY, edited_at TEXT NOT NULL, source_hash TEXT)"""
        )
        columns = db.execute("PRAGMA table_info(notion_online_versions)").fetchall()
        if not any(column[1] == "source_hash" for column in columns):
            db.execute("ALTER TABLE notion_online_versions ADD COLUMN source_hash TEXT")
    counts = dict(added=0, updated=0, unchanged=0, conflicts=0, skipped=0, skipped_authorship=0)
    discovered = list(_child_pages(client, root))
    for month_id, title, _ in discovered.copy():
        if _MONTH.fullmatch(title):
            try:
                discovered.extend(_child_pages(client, month_id))
            except NotionError as error:
                if error.status not in (403, 404):
                    raise
                counts["skipped"] += 1
    visited = set()
    for page_id, title, parent_ids in discovered:
        if page_id in visited or journal_date(title) is None:
            continue
        visited.add(page_id)
        if title_authors(title) != {author}:
            counts["skipped_authorship"] += 1
            continue
        try:
            outcome = _sync_page(store, client, page_id, parent_ids, author)
        except NotionError as error:
            if error.status not in (403, 404, 413):
                raise
            outcome = "skipped"
        except (AttributeError, KeyError, TypeError):
            raise NotionError("Notion 返回的日记页面格式有误。") from None
        counts[outcome] += 1
    return counts
