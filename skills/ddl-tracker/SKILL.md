---
name: ddl-tracker
description: 从邮件、微信消息（通知监听+粘贴/截图）和系统通知中提取待办事项与截止时间（DDL），维护 ~/.ddl-tracker/todos.json 清单并在对话内提醒。当用户说"扫一下邮件""有没有新DDL""我的待办""整理DDL""提醒我""打开面板""启动监听"时使用。
---

# DDL 管家

把散落在邮件、微信消息、截图里的"要做的事"变成一张按截止时间排序的清单，并当面提醒用户。

所有脚本位于本 Skill 目录下的 `scripts/`（与 SKILL.md 同级）。调用时用绝对路径，并对脚本输出保持只读消费，不得重定向写回任何邮件数据库。

## 数据约定

- 清单文件：`~/.ddl-tracker/todos.json`（环境变量 `DDL_TRACKER_DIR` 可覆盖目录）。首次使用时创建目录与文件，格式损坏时先备份为 `todos.json.bak` 再重建，并向用户确认。
- 每个条目的字段：
  - `id`：`<来源>-<日期>-<序号>`，如 `mail-20261207-1`
  - `title`：一句话任务摘要（自己提炼，不整句抄原文）
  - `ddl`：`"YYYY-MM-DD HH:MM"` 或 `null`（无明确截止时间时用 `null`，并写 `due_hint`）
  - `due_hint`：时间的推断依据或模糊表述原文，如 `"邮件说'下周三前'"`（推断时间时必填）
  - `source`：`mail-mailmaster` / `mail-apple` / `wechat` / `notification` / `user`
  - `source_detail`：来源一句话，如 `"邮件【新生导师交流】王老师 2026-11-27"`
  - `hard`：`true`=硬截止（作业/报名/缴费/会议），`false`=软事项（建议参加、待回复）
  - `confidence`：`high` / `medium` / `uncertain`（由"下周三"等表述推断的时间一律 `uncertain`）
  - `status`：`open` / `done`（用户在小组件里点"完成"，带 `done_at`）/ `deleted`（用户在小组件里删掉，收集与汇报一律跳过）/ `expired`
  - `created`：提取日期 `YYYY-MM-DD`

## 收集流程

依次收集可用的信息源，任何一条通道失败都继续下一条，最后汇总：

1. **邮箱大师（邮件主通道）**：`python3 scripts/collect_mailmaster.py --days 7`
   首次运行（`todos.json` 不存在）时改用 `--days 90 --all-mailboxes` 建立基线，之后默认 `--days 7`（只看收件箱）。
   输出 JSON 数组。输出空数组且 stderr 提示未找到数据目录 → 用户未装/未登录邮箱大师，告知并跳过。
2. **Apple Mail（邮件备用通道）**：`bash scripts/collect_apple_mail.sh 7`
   每行 `日期 | 发件人 | 主题 | 未读`。报"Not authorized"/exit 非 0 → 提示用户到 系统设置→隐私与安全性→自动化 授权控制"邮件"，本次跳过该通道。
3. **通知监听日志（微信/系统通知自动通道）**：若 `~/.ddl-tracker/notifications.log` 存在，读取最近 50 行（JSONL，`texts` 通常为 [应用名, 发送者/标题, 内容]）——监听器把微信等新消息的横幅实时抓到这里，`source` 用 `notification`。日志不存在且监听器未运行（`pgrep -f watch_notifications.py` 无输出）时，引导用户启动（见「通知监听器」）。
4. **微信粘贴兜底**：监听器只能抓到弹横幅那几秒的新消息；用户粘贴文本或发截图（用 Read 工具查看图片后提取）是拿到完整上下文的可靠来源。**绝不假装已经读过微信**。
5. 用户口述的事项直接入清单，`source` 用 `user`。

## 提取规则

**算待办**：作业与提交、报名/缴费/预约、点名要回复的消息（老师/导师/同学等你答复）、会议与讲座邀请、一切"某人等你做某事"。
**不算**：广告推广（主题含"退订""优惠"）、系统通知、纯资讯无动作。

**时间解析**（决定 `ddl` 与 `confidence`）：
- 未写年份 → 取最近的未来日期（12 月说"15号"是今年，1 月说"15号"是明年）
- 相对时间（明天/下周三/三天后）以今天为基准换算，`confidence=uncertain`，`due_hint` 写明推断过程
- 只写了日期没写时刻 → 补 `23:59`
- "本周内/月底前" 这类模糊表述 → `ddl: null`，`due_hint` 保留原文
- 邮件里的时间早于当前日期很多（已过期）→ 不要默默入清单，向用户提出确认

## 合并与去重

- 新条目与已有条目按 `title` 语义相近且 `source` 一致判断为同一条：只更新时间/状态，不新增重复行；拿不准时问用户。
- `ddl` 已过且 `status` 仍为 `open` → 置 `expired`。
- 用户确认已完成 → 置 `done`。
- **绝不覆盖小组件里的操作结果**：`status=done`（含 `done_at`）、`status=deleted` 的条目不复活、不重置为 `open`；同一条目在新邮件/消息里再次出现时，只在用户明确要求时才重新打开。

## 汇报格式（对话内）

1. 按 `ddl` 升序的清单，按五档优先级分档（剩余时间：≤48h / ≤72h / ≤7天 / ≤14天 / ≤21天）：
   - 🚨 **48 小时内**（标注"还剩 X 小时"）
   - 😺 **72 小时内**
   - 🐾 **一周内**（标注"还剩 X 天"）
   - 🐟 **两周内**
   - 🧶 **三周内**（更远的归入 🌈 以后再说）
2. 已过期未完成（💥）单独一组放最前，避免被淹没；无明确截止（🎈）单独一组列 `due_hint`。
3. 每条标注来源（邮箱大师/微信/口述）。
4. 清单末尾问一句：要不要对 48 小时内的事项弹一次窗？用户已说"提醒我"则直接弹，不再问。
5. 收尾提示：实时面板已同步刷新，说"打开面板"即可查看；监听器没在运行的话顺便问要不要启动。

## 提醒（仅插件内）

- 弹窗：`bash scripts/notify.sh "标题" "正文"`。正文 ≤1 行，一次最多弹 5 条。
- 只在两种情况弹窗：用户明确要求提醒；收集/汇报时发现 48 小时内 `hard=true` 且 `status=open` 的事项。
- 不做后台常驻、不写系统提醒事项或日历。

## 通知监听器（微信/通知实时抓取）

- 启动后台常驻：`nohup python3 scripts/watch_notifications.py >/dev/null 2>&1 &`（nohup 保证会话结束后继续运行）
- 自检一次：`python3 scripts/watch_notifications.py --once`——输出 JSON；exit 2 = 缺辅助功能权限，提示用户到 系统设置→隐私与安全性→辅助功能 打开 Qoder 的开关后重试
- 状态：`pgrep -f watch_notifications.py`；停止：`pkill -f watch_notifications.py`
- 对用户如实说明局限：只能抓到弹横幅那几秒的新消息；正在前台聊天的会话不弹横幅；微信通知开关被关闭则抓不到——此时走粘贴兜底。
- **免打扰群抓不到**（不弹横幅是微信机制）：用户问起时给出三个办法——①群设置→消息免打扰→添加"关注的群成员"（老师/课代表发言会弹横幅，可被抓）；②重要消息用 @用户 的方式发（多数情况可突破免打扰）；③对真正重要的课群直接取消免打扰。微信 4.x 界面不暴露辅助功能信息，无法通过读窗口补抓。

## 实时面板（小组件）

每次更新 todos.json 或收集到新通知后重建面板：`python3 scripts/build_dashboard.py`
（读 assets/dashboard_template.html，注入清单全部条目与 notifications.log 最近 20 条，写 ~/.ddl-tracker/dashboard.html）。
然后 `open ~/.ddl-tracker/dashboard.html`。面板每 2 分钟自动重载数据、每秒实时倒计时；建议用户在浏览器菜单里把它"打开为独立窗口"，即可当桌面小组件常驻。

### 桌面小组件（DDLWidget.app，本机已装好）

- 把 dashboard.html 渲染成贴在桌面上的原生面板：360×640 右上角、**桌面文件图标层级之上**/普通窗口之下、跨空间常驻、不抢焦点，数据由 build_dashboard.py 重写 dashboard.html 后自动刷新（页面每 2 分钟 meta refresh，App 每 5 分钟强制重载）。
- **伸缩式**：点击标题或"最近"条收起为 120 高的窄条（只显示最近一条截止+倒计时）/展开为全面板；状态由 Swift 端持有，页面重载后自动恢复。
- **菜单栏图标 🌱 + 单实例**：运行时菜单栏有 🌱，菜单 = 显示/隐藏面板、打开网页面板、退出 DDLWidget（⌘Q）。退出后 launchd 不会拉起（KeepAlive=SuccessfulExit:false，只在崩溃时自动重启），下次登录自动回来；期间双击 ~/Applications/DDLWidget.app 可唤起。重复启动时新进程自动退出并让已有面板带到前台，桌面上永远只有一个面板。
- **可拖动 + 可拉伸**：按住面板任意处拖 >6pt 即移动；**右/下边缘 10pt 内按住拖动可调节大小**（宽 280-640、高 160-1100，收起状态只能横向拉；右下角有小圆点把手提示），点击仍触发伸缩，拖动/拉伸结束 0.35s 内的连带 click 会被忽略；位置与尺寸存 `~/.ddl-tracker/widget_pos.json`（x/y/w/h），删除该文件复位到右上角默认 360×640。
- **卡片交互**（todos.json 由 App 直接改写，改前自动备份 `todos.json.bak`）：点卡片展开操作行 —— ✅ 完成 / ⏰ 顺延1小时 / 🗑️ 删掉，完成后卡片归入底部"✅ 已完成"区（可撤销），标题栏实时显示"🌱 完成 x/总数"；**到时间未完成的任务自动归入"🏃 进行中"组**（不再叫过期）。
- **毛玻璃半透明**：NSVisualEffectView（popover 材质、40px 圆角）垫底 + 页面 body 84% 透明渐变，能透出壁纸；验证视觉效果**必须用 ScreenCaptureKit 抓窗口**（如临时脚本 SCContentFilter(desktopIndependentWindow:)），`screencapture -l` 截不到 WKWebView 的跨进程图层、对被遮挡窗口会输出黑块，别被它误导。
- **主题随壁纸**：App 每 5 分钟用 ScreenCaptureKit 截取壁纸窗口、裁出小组件背后区域取均色（先提饱和度再配色，壁纸色调肉眼可见），推导 bg/card/ink/sub/line 五个 CSS 变量（暗色壁纸自动转深色主题；优先级档位徽章保持语义色）。壁纸轮换后最多 5 分钟跟随。需要 **屏幕录制权限**（系统设置→隐私与安全性→屏幕录制→勾选 DDLWidget，勾完 TCC 会杀掉进程、KeepAlive 自动重启即生效）；缺权限时每次运行只弹一次授权请求（防 2 分钟循环弹窗），其余走文件兜底。**注意：重编译会改变 ad-hoc 签名 → 之前的授权失效**，用 `tccutil reset ScreenCapture com.user.ddlwidget` 清掉旧条目后重新勾一次。没权限时退化为读壁纸配置里的壁纸文件取色，再不行就用默认奶油猫配色。运行日志在 `~/Library/Logs/ddlwidget.log`（LaunchAgent 已配 StandardErrorPath），能看出走的哪条取色路径。
- **新机器一键安装**：`bash scripts/install_widget.sh`（自动检查 Xcode 命令行工具、编译签名 App、写 LaunchAgent 开机自启并启动）
- 改了 dashboard_template.html 或 widget.swift 后重编译并重启：
  `xcrun swiftc -O assets/widget.swift -o ~/Applications/DDLWidget.app/Contents/MacOS/DDLWidget && codesign --force -s - ~/Applications/DDLWidget.app`
  然后 `launchctl bootout gui/$(id -u)/com.user.ddlwidget; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.user.ddlwidget.plist`
- 只改了 todos.json / dashboard.html 不需要重启：小组件自己会重载页面。
- 停止/卸载：日常退出走菜单栏 🌱→"退出"（下次登录自动回来）；彻底卸载用 `launchctl bootout gui/$(id -u)/com.user.ddlwidget`，再删 ~/Applications/DDLWidget.app 和 ~/Library/LaunchAgents/com.user.ddlwidget.plist。
- 源码在 assets/widget.swift（NSPanel + WKWebView，桌面图标层级-1，visibleFrame 右上角定位）。

## 隐私红线

- 所有数据库访问必须只读（脚本已内置 SQLite `mode=ro`），不得写入、修改、删除邮箱大师或 Mail 的任何数据。
- 清单只存任务摘要与来源指针，不存消息正文原文；对话中引用原文只引关键句。
- 用户粘贴的微信内容只用于本轮提取，不复制到清单之外。

## 常见错误处理

| 现象 | 处理 |
| --- | --- |
| collect_mailmaster.py 输出 `[]` | 邮箱大师未安装/未登录，告知用户并改走 Apple Mail 或粘贴通道 |
| Apple Mail exit=-1743 或"未授权" | 引导用户授权自动化权限，本次跳过该通道 |
| todos.json 损坏 | 备份后重建，列出受影响条目请用户确认 |
| 用户粘贴内容信息太少提不出 ddl | 先给出已确定的部分，逐条追问缺的时间/事项 |
| watch_notifications.py --once 报缺权限（exit 2） | 引导用户开辅助功能权限后再启动监听，本次走粘贴兜底 |
| dashboard.html 显示旧数据 | 确认流程末尾运行了 build_dashboard.py；面板本身每 2 分钟自动重载 |
