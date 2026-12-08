#!/usr/bin/env python3
"""只读解析网易邮箱大师本地邮件库，输出最近邮件（时间/发件人/主题/摘要）。

- 全程只读：SQLite URI 以 mode=ro 打开，绝不写入、修改或删除任何邮件数据。
- 用法:
    python3 collect_mailmaster.py [--days 7] [--limit 40] [--all-mailboxes]
- 输出: JSON 数组（UTF-8, ensure_ascii=False）到 stdout；无数据或出错时输出 []，
  原因写 stderr，退出码 0/2。
"""
import argparse
import datetime as dt
import json
import os
import sqlite3
import sys
from urllib.parse import quote

BASE = os.path.expanduser(
    "~/Library/Containers/com.netease.macmail/Data/Library/Application Support/data"
)
SUMMARY_MAX = 160


def find_account_dirs():
    """返回所有形如 xxx@xxx 的账号目录（内含 mail.db）。"""
    if not os.path.isdir(BASE):
        return []
    dirs = []
    for name in sorted(os.listdir(BASE)):
        p = os.path.join(BASE, name)
        if "@" in name and os.path.isdir(p) and os.path.isfile(os.path.join(p, "mail.db")):
            dirs.append((name, p))
    return dirs


def open_readonly(path):
    """尝试只读打开；WAL 恢复失败时退回 immutable=1（快照语义，安全只读）。"""
    from urllib.parse import quote

    enc = quote(path)
    last_err = None
    for uri in ("file:%s?mode=ro" % enc, "file:%s?mode=ro&immutable=1" % enc):
        try:
            conn = sqlite3.connect(uri, uri=True)
            conn.execute("SELECT 1")
            return conn
        except sqlite3.Error as e:
            last_err = e
    print("调试: %s 打开失败: %s" % (path, last_err), file=sys.stderr)
    return None


def ms_to_iso(ms):
    """毫秒时间戳 -> 本地时间 'YYYY-MM-DD HH:MM'；异常返回空串。"""
    if not ms:
        return ""
    try:
        return dt.datetime.fromtimestamp(ms / 1000.0).strftime("%Y-%m-%d %H:%M")
    except (ValueError, OverflowError, OSError):
        return ""


def parse_from(raw):
    """Froms 字段是 JSON，形如 {"mail":"..","name":".."}；解析失败则原样截断。"""
    if not raw:
        return ""
    try:
        data = json.loads(raw)
        items = data if isinstance(data, list) else [data]
        parts = []
        for d in items:
            if not isinstance(d, dict):
                continue
            name, mail = d.get("name", ""), d.get("mail", "")
            parts.append("%s <%s>" % (name, mail) if name else str(mail))
        return "; ".join(p for p in parts if p)
    except (ValueError, TypeError):
        return raw[:80]


def fetch(conn, account, days, limit, all_mailboxes):
    cutoff_ms = int((dt.datetime.now() - dt.timedelta(days=days)).timestamp() * 1000)
    sql = """
        SELECT m.Subject, m.Froms, m.Summary, m.Unread, m.HasAttachments,
               m.Mailbox, b.DisplayName, COALESCE(m.ReceivedDate, m.OrigDate)
        FROM MailMeta m
        LEFT JOIN Mailbox b ON m.Mailbox = b.Id
        WHERE m.Deleted = 0 AND COALESCE(m.ReceivedDate, m.OrigDate) >= ?
    """
    params = [cutoff_ms]
    if not all_mailboxes:
        sql += " AND m.Mailbox = '1'"
    sql += " ORDER BY COALESCE(m.ReceivedDate, m.OrigDate) DESC LIMIT ?"
    params.append(limit)

    rows = conn.execute(sql, params).fetchall()
    out = []
    for subject, froms, summary, unread, has_att, mailbox_id, mailbox_name, when in rows:
        out.append(
            {
                "source": "mail-mailmaster",
                "account": account,
                "date": ms_to_iso(when),
                "from": parse_from(froms),
                "subject": (subject or "").strip(),
                "summary": (summary or "").replace("\n", " ").strip()[:SUMMARY_MAX],
                "unread": bool(unread),
                "has_attachments": bool(has_att),
                "mailbox": mailbox_name or mailbox_id,
            }
        )
    return out


def main():
    ap = argparse.ArgumentParser(description="只读解析邮箱大师本地邮件库")
    ap.add_argument("--days", type=int, default=7, help="只取最近 N 天（默认 7）")
    ap.add_argument("--limit", type=int, default=40, help="最多返回条数（默认 40）")
    ap.add_argument("--all-mailboxes", action="store_true", help="不限收件箱（含已发送等）")
    args = ap.parse_args()

    accounts = find_account_dirs()
    if not accounts:
        print("未找到邮箱大师数据目录（可能未安装或未登录）。", file=sys.stderr)
        print(json.dumps([], ensure_ascii=False))
        return 0

    results = []
    errors = []
    for account, path in accounts:
        conn = open_readonly(os.path.join(path, "mail.db"))
        if conn is None:
            errors.append("%s: 无法只读打开 mail.db" % account)
            continue
        try:
            results.extend(fetch(conn, account, args.days, args.limit, args.all_mailboxes))
        except sqlite3.Error as e:
            errors.append("%s: 查询失败 %s" % (account, e))
        finally:
            conn.close()

    for err in errors:
        print("警告: %s" % err, file=sys.stderr)
    print(json.dumps(results, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
