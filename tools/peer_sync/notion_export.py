"""Import date-titled journal pages from a local Notion Markdown export."""

from datetime import date, datetime, time
import hashlib
from pathlib import Path
import re

from peer import compact, MAX_CARD, revision


PAGE = re.compile(r"(?:^| )([0-9a-f]{32}|[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$", re.I)
DATE = re.compile(r"(?<!\d)(20\d\d)[-./年](\d{1,2})[-./月](\d{1,2})(?!\d)")
AUTHOR_PREFIX = r"^(?:[七檬]的?\s*)?"
COMPACT_DATE = re.compile(AUTHOR_PREFIX + r"(20\d{2})(\d{2})(\d{2})(?!\d)")
AUTHOR_PATTERNS = (
    re.compile(r"^([七檬])(?:的|[\s:：·\-–—]|(?=\d))"),
    re.compile(r"[\d日号\s:：·\-–—]([七檬])$"),
)


def title_authors(title):
    return {match[1] for pattern in AUTHOR_PATTERNS if (match := pattern.search(title))}


def journal_date(title):
    full = COMPACT_DATE.match(title) or DATE.search(title)
    try:
        if full:
            return date(*(int(part) for part in full.groups()))
    except ValueError:
        return None
    return None


def import_folder(store, directory, *, author=None):
    root = Path(directory)
    if not root.is_dir():
        raise ValueError("请选择解压后的 Notion 日记目录")
    if author not in (None, "七", "檬"):
        raise ValueError("请填写页面标题里的署名")
    paths = sorted(root.rglob("*.md"))
    if author is None and any(title_authors(PAGE.sub("", path.stem).strip()) for path in paths):
        raise ValueError("这个目录含有署名日记，请先填写要导入的署名")

    counts = dict(added=0, updated=0, unchanged=0, conflicts=0, skipped=0, skipped_authorship=0)
    for path in paths:
        if path.is_symlink() or not path.resolve().is_relative_to(root.resolve()):
            counts["skipped"] += 1
            continue
        if path.stat().st_size > MAX_CARD:
            counts["skipped"] += 1
            continue
        try:
            text = path.read_text(encoding="utf-8-sig")
        except UnicodeError:
            counts["skipped"] += 1
            continue
        match = PAGE.search(path.stem)
        name = path.stem[:match.start()].strip() if match else path.stem
        source = ("notion:" + match[1].lower().replace("-", "") if match
                  else "path:" + path.relative_to(root).as_posix())
        first, _, rest = text.strip().partition("\n")
        has_title = first.startswith("# ")
        title = first[2:].strip() if has_title else name
        body = rest.strip() if has_title else text.strip()
        day = journal_date(title) or journal_date(name)
        if day is None or not body:
            counts["skipped"] += 1
            continue
        signatures = title_authors(title) | title_authors(name)
        if (author is not None and signatures != {author}) or (author is None and signatures):
            counts["skipped_authorship"] += 1
            continue
        outcome = import_page(store, source, day, title, body)
        counts[outcome] += 1
    return counts


def import_page(store, source, day, title, body):
    source_hash = revision(compact([day.isoformat(), title, body]))
    with store.transaction() as db:
        row = db.execute("SELECT card_id, imported_hash, source_hash FROM imports WHERE source=?", (source,)).fetchone()
        if row:
            fact_id, imported_hash, old_source_hash = row
            if old_source_hash == source_hash:
                return "unchanged"
            current = db.execute("SELECT revision FROM cards WHERE id=?", (fact_id,)).fetchone()
            if not current or current[0] != imported_hash:
                return "conflicts"
        else:
            number = int.from_bytes(hashlib.sha256(source.encode()).digest()[:5], "big")
            prefix = day.strftime("%Y/%m/%d.md#ts_")
            fact_id = prefix + str(number)
            while db.execute("SELECT 1 FROM cards WHERE id=?", (fact_id,)).fetchone():
                number += 1
                fact_id = prefix + str(number)
        event_time = int(datetime.combine(day, time(12)).timestamp())
        payload = compact({"fact_id": fact_id, "timestamp": event_time, "status": "completed",
                           "tags": ["Notion"], "ui_configs": [{"template_id": "classic_card", "data": {"content": body}}],
                           "title": title, "fact": body})
        if len(payload.encode()) > MAX_CARD:
            return "skipped"
        digest = revision(payload)
        db.execute("INSERT OR REPLACE INTO cards VALUES (?,?,?)", (fact_id, digest, payload))
        db.execute("INSERT OR REPLACE INTO imports VALUES (?,?,?,?)", (source, fact_id, digest, source_hash))
        return "updated" if row else "added"
