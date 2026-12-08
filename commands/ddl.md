---
description: 收集邮件与通知，整理当前 DDL 清单并提醒
---

按 ddl-tracker skill 的完整流程执行一遍：

1. 收集：运行 `scripts/collect_mailmaster.py`（默认 `--days 7`；若 `~/.ddl-tracker/todos.json` 尚不存在，改用 `--days 90 --all-mailboxes` 建立基线）与 `scripts/collect_apple_mail.sh 7`；读取 `~/.ddl-tracker/notifications.log` 最近 50 行（微信/通知监听日志）；如果我在对话里粘贴过新的微信消息或发过截图，一并纳入提取。
2. 提取待办与 DDL，按 skill 的规则合并去重写入 `~/.ddl-tracker/todos.json`。
3. 按 ddl 升序汇报清单，按五档优先级分档（💥过期 / 🚨48小时内 / 😺72小时内 / 🐾一周内 / 🐟两周内 / 🧶三周内 / 🎈无明确截止）。
4. 对 48 小时内未完成的条目，用 `scripts/notify.sh` 弹窗提醒（最多 5 条）。
5. 运行 `scripts/build_dashboard.py` 刷新实时面板；监听器未运行时提示我启动：`nohup python3 scripts/watch_notifications.py >/dev/null 2>&1 &`。
