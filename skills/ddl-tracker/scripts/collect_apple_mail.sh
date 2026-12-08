#!/bin/bash
# 读取 Apple Mail 收件箱最近邮件。
# 用法: collect_apple_mail.sh [天数]     默认 7 天
# 输出: 每行 "YYYY-MM-DD HH:MM | 发件人 | 主题 | 未读(true/false)"
# 注意: 首次使用需在 系统设置 → 隐私与安全性 → 自动化 中允许当前应用控制"邮件"。
#       本脚本只读取消息头信息，不写任何数据。
set -u
DAYS="${1:-7}"

osascript - "$DAYS" <<'APPLESCRIPT'
on run argv
  set daysBack to (item 1 of argv) as integer
  set cutoff to (current date) - (daysBack * days)
  set out to ""
  tell application "Mail"
    set msgCount to count of messages of inbox
    set maxScan to 60
    if msgCount is less than maxScan then set maxScan to msgCount
    repeat with i from 1 to maxScan
      try
        set m to message i of inbox
        set d to date received of m
        if d is greater than or equal to cutoff then
          set y to (year of d) as string
          set mo to text -2 thru -1 of ("0" & ((month of d) as integer))
          set dy to text -2 thru -1 of ("0" & (day of d))
          set hh to text -2 thru -1 of ("0" & (hours of d))
          set mi to text -2 thru -1 of ("0" & (minutes of d))
          set dstr to y & "-" & mo & "-" & dy & " " & hh & ":" & mi
          set isUnread to (not (read status of m)) as string
          set out to out & dstr & " | " & (sender of m) & " | " & (subject of m) & " | " & isUnread & linefeed
        end if
      end try
    end repeat
  end tell
  return out
end run
APPLESCRIPT

status=$?
if [ "$status" -ne 0 ]; then
  echo "错误: 无法读取 Apple Mail（exit=$status）。" >&2
  echo "若为首次使用，请在 系统设置 → 隐私与安全性 → 自动化 中允许控制\"邮件\"；并确认 Mail.app 已配置账号。" >&2
  exit "$status"
fi
