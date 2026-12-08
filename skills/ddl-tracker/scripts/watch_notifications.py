#!/usr/bin/env python3
"""监听 macOS 通知横幅，追加写入 JSONL 日志（供 DDL 管家扫描微信等消息）。

原理：每隔 1 秒用辅助功能 API 读取 NotificationCenter 当前横幅上的文本，
去重后追加到 ~/.ddl-tracker/notifications.log。
前提：在 系统设置 → 隐私与安全性 → 辅助功能 中为运行环境（Qoder / osascript）打开开关。

用法：
  python3 watch_notifications.py                    # 前台监听（Ctrl+C 停止）
  nohup python3 watch_notifications.py >/dev/null 2>&1 &    # 后台常驻
  python3 watch_notifications.py --once             # 读一次当前横幅并退出（自检）
停止：pkill -f watch_notifications.py
"""
import argparse
import datetime as dt
import json
import os
import subprocess
import sys
import time

DEFAULT_LOG = os.path.expanduser("~/.ddl-tracker/notifications.log")

APPLESCRIPT = '''
tell application "System Events"
  tell process "NotificationCenter"
    set out to ""
    try
      set elems to entire contents of window 1
      repeat with e in elems
        try
          if class of e is static text then
            set v to value of e
            if v is not missing value and (length of v) > 0 then
              set out to out & v & linefeed
            end if
          end if
        end try
      end repeat
    end try
    return out
  end tell
end tell
'''

AX_HINTS = ("不允许辅助", "assistive access", "-25211", "-1719", "not allowed")


def read_banner_texts():
    """返回当前横幅上的文本列表；无横幅返回 []；缺权限直接退出并给指引。"""
    r = subprocess.run(["osascript", "-e", APPLESCRIPT],
                       capture_output=True, text=True, timeout=10)
    if r.returncode != 0:
        err = (r.stderr or "").strip()
        if any(h in err for h in AX_HINTS):
            print("错误: 缺少辅助功能权限，无法读取通知横幅。", file=sys.stderr)
            print("请在 系统设置 → 隐私与安全性 → 辅助功能 中，为 Qoder（或 osascript）打开开关，然后重新启动监听。", file=sys.stderr)
            sys.exit(2)
        time.sleep(2)
        return []
    return [line for line in r.stdout.split("\n") if line.strip()]


def trim_log(path, max_lines=2000):
    """日志超过 2MB 时只保留最近 max_lines 行。"""
    try:
        if os.path.getsize(path) < 2_000_000:
            return
        with open(path, encoding="utf-8") as f:
            lines = f.readlines()
        with open(path, "w", encoding="utf-8") as f:
            f.writelines(lines[-max_lines:])
    except OSError:
        pass


def main():
    ap = argparse.ArgumentParser(description="监听 macOS 通知横幅写入 JSONL 日志")
    ap.add_argument("--interval", type=float, default=1.0)
    ap.add_argument("--log", default=DEFAULT_LOG)
    ap.add_argument("--once", action="store_true", help="读一次当前横幅并退出（自检）")
    args = ap.parse_args()

    os.makedirs(os.path.dirname(args.log) or ".", exist_ok=True)
    seen = set()
    recent = []  # [(texts列表, 时间戳)]，用于识别同一横幅淡入淡出产生的子集重复

    def is_recent_overlap(texts, now):
        now_set = set(texts)
        for old_texts, ts in recent[-30:]:
            if now - ts > 30:
                continue
            old_set = set(old_texts)
            if now_set <= old_set or old_set <= now_set:
                return True
        return False

    if args.once:
        texts = read_banner_texts()
        print(json.dumps({"ts": dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                          "texts": texts}, ensure_ascii=False))
        return

    print("通知监听已启动（每 %s 秒轮询），日志: %s" % (args.interval, args.log))
    print("停止: pkill -f watch_notifications.py")
    trim_log(args.log)
    while True:
        try:
            texts = read_banner_texts()
        except SystemExit:
            raise
        except Exception:
            time.sleep(args.interval)
            continue
        if texts:
            # 横幅形态过滤：真横幅只有 1~5 条文本（应用名/标题/正文）；
            # 通知中心面板、App 小组件等常驻界面会带一堆文本，直接忽略
            if not (1 <= len(texts) <= 5):
                time.sleep(args.interval)
                continue
            # 按钮噪音过滤：全部为超短文本（如"写邮件/收邮件/扫一扫/搜索"）
            # 是 App 界面按钮被误读；真实横幅的标题/正文一定更长
            if all(len(t) <= 4 and not any(ch in t for ch in "：:，。！？!? ") for t in texts):
                time.sleep(args.interval)
                continue
            key = "\u241e".join(texts)
            now = time.time()
            if key not in seen and not is_recent_overlap(texts, now):
                seen.add(key)
                recent.append((texts, now))
                if len(seen) > 1000:
                    seen = set(list(seen)[-500:])
                rec = {"ts": dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S"), "texts": texts}
                try:
                    with open(args.log, "a", encoding="utf-8") as f:
                        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
                except OSError as e:
                    print("写入日志失败: %s" % e, file=sys.stderr)
                trim_log(args.log)
                print("捕获:", " | ".join(texts))
        time.sleep(args.interval)


if __name__ == "__main__":
    main()
