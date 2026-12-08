#!/bin/bash
# 弹一条 macOS 系统通知横幅（仅插件内提醒；不写入系统提醒事项/日历）。
# 用法: notify.sh [标题] [正文]
# 若系统通知被关闭，脚本仍会在 stdout 输出文本兜底。
set -u
TITLE="${1:-待办提醒}"
BODY="${2:-}"

osascript - "$TITLE" "$BODY" <<'APPLESCRIPT'
on run argv
  display notification (item 2 of argv) with title "DDL 管家" subtitle (item 1 of argv) sound name "default"
end run
APPLESCRIPT

if [ $? -ne 0 ]; then
  echo "[弹窗不可用，文本兜底] $TITLE: $BODY"
  exit 1
fi
echo "已弹窗: [$TITLE] $BODY"
