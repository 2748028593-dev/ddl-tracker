#!/usr/bin/env python3
"""用模板生成实时面板 ~/.ddl-tracker/dashboard.html。

数据 = todos.json 全部条目 + notifications.log 最近 20 条，注入模板 __DDL_DATA__。
用法: python3 build_dashboard.py
"""
import datetime as dt
import json
import os

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
TEMPLATE = os.path.normpath(os.path.join(SCRIPT_DIR, "..", "assets", "dashboard_template.html"))
DATA_DIR = os.environ.get("DDL_TRACKER_DIR", os.path.expanduser("~/.ddl-tracker"))
OUT = os.path.join(DATA_DIR, "dashboard.html")


def load_todos():
    path = os.path.join(DATA_DIR, "todos.json")
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def load_notifications(n=20):
    path = os.path.join(DATA_DIR, "notifications.log")
    recs = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    recs.append(json.loads(line))
                except ValueError:
                    continue
    except OSError:
        pass
    return recs[-n:]


def main():
    todos = load_todos()
    notifs = load_notifications()
    data = {
        "generated": dt.datetime.now().strftime("%Y-%m-%d %H:%M"),
        "todos": todos,
        "notifications": notifs,
    }
    with open(TEMPLATE, encoding="utf-8") as f:
        html = f.read()
    if "__DDL_DATA_PAYLOAD__" not in html:
        raise SystemExit("模板缺少 __DDL_DATA__ 占位符")
    html = html.replace("__DDL_DATA_PAYLOAD__", json.dumps(data, ensure_ascii=False))
    os.makedirs(DATA_DIR, exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(html)
    print(OUT)


if __name__ == "__main__":
    main()
