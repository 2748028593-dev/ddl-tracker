#!/bin/bash
# DDLWidget 桌面小组件一键安装（macOS）
# 做四件事：检查编译工具 → 编译签名 App → 写 LaunchAgent（开机自启+崩溃自动重启）→ 启动
# 重跑本脚本 = 更新到最新代码并重启
set -euo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"   # skills/ddl-tracker/
SRC="$DIR/assets/widget.swift"
APP="$HOME/Applications/DDLWidget.app"
BIN="$APP/Contents/MacOS/DDLWidget"
PLIST="$HOME/Library/LaunchAgents/com.user.ddlwidget.plist"
LOG="$HOME/Library/Logs/ddlwidget.log"

# 1. 编译工具
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "缺少 Xcode 命令行工具，正在弹出系统安装窗口："
  echo "  点「安装」，等它装完（可能要几分钟），然后重新跑一次本脚本"
  xcode-select --install || true
  exit 1
fi

# 2. App 骨架 + 编译 + 签名（装到 ~/Applications，不污染系统目录）
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'INFO'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>DDLWidget</string>
  <key>CFBundleIdentifier</key><string>com.user.ddlwidget</string>
  <key>CFBundleName</key><string>DDLWidget</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
INFO
xcrun swiftc -O "$SRC" -o "$BIN"
codesign --force -s - "$APP"

# 3. LaunchAgent：开机自启；崩溃（非 0 退出）自动重启，手动退出不被打扰
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.user.ddlwidget</string>
  <key>ProgramArguments</key>
  <array><string>$BIN</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict><key>SuccessfulExit</key><false/></dict>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST

# 4. 启动（旧实例先停掉，换上新二进制）
launchctl bootout "gui/$(id -u)/com.user.ddlwidget" 2>/dev/null || true
pkill -f "$BIN" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "装好了：桌面上就是小组件，菜单栏有 🌱（显示/隐藏面板、退出都在里面）"
echo "想让颜色跟着壁纸变：系统设置 → 隐私与安全性 → 屏幕录制 → 勾选 DDLWidget"
