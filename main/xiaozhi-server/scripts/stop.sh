#!/usr/bin/env bash
# 停止 xiaozhi-server（Python 核心语音对话服务）
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/app.py" ]; then
  APP_HOME="${APP_HOME:-$SCRIPT_DIR}"
else
  APP_HOME="${APP_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
fi

PID_FILE="${PID_FILE:-$APP_HOME/app.pid}"

resolve_server_port() {
  local key="$1" default="$2" f val
  for f in "$APP_HOME/data/.config.yaml" "$APP_HOME/config.yaml"; do
    [ -f "$f" ] || continue
    val="$(awk -v k="$key" '/^server:[[:space:]]*(#.*)?$/{s=1;next} s&&/^[^[:space:]#]/{s=0} s&&$1==k":"{if(match($0,/[0-9]+/))print substr($0,RSTART,RLENGTH);exit}' "$f")"
    if [ -n "$val" ]; then echo "$val"; return; fi
  done
  echo "$default"
}
PORT="${SERVER_PORT:-$(resolve_server_port port 8000)}"

pid_alive() {
  [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null
}

cmd_of() {
  ps -p "$1" -o command= 2>/dev/null || true
}

is_app_process() {
  local target_pid="$1" cmd="$2"
  if [ -n "$cmd" ]; then
    [[ "$cmd" == *python* && "$cmd" == *app.py* ]] && return 0
    return 1
  fi
  # ps 不可用（cmd 为空）时的回退：校验工作目录与 Python 解释器
  local cwd exe
  cwd="$(lsof -a -p "$target_pid" -d cwd -F n 2>/dev/null | sed -n 's/^n//p' | head -1)"
  [ "$cwd" = "$APP_HOME" ] || return 1
  exe="$(lsof -a -p "$target_pid" -d txt 2>/dev/null | grep -oE '[^ ]*/python3(\.[0-9]+)?' | head -1 || true)"
  [ -n "$exe" ]
}

pid=""
if [ -f "$PID_FILE" ]; then
  saved_pid="$(tr -d '[:space:]' < "$PID_FILE")"
  if pid_alive "$saved_pid"; then
    if is_app_process "$saved_pid" "$(cmd_of "$saved_pid")"; then
      pid="$saved_pid"
    else
      echo "PID 文件中的进程（PID=$saved_pid）不是 xiaozhi-server，忽略该文件"
    fi
  fi
  rm -f "$PID_FILE"
fi

# 回退 1：按 WebSocket 端口定位并校验进程身份（适配非本脚本启动的场景）
if [ -z "$pid" ]; then
  for candidate in $(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null || true); do
    if is_app_process "$candidate" "$(cmd_of "$candidate")"; then
      pid="$candidate"
      break
    fi
  done
fi

# 回退 2：按进程命令行查找 app.py
if [ -z "$pid" ]; then
  candidate="$(ps -eo pid=,command= 2>/dev/null | awk -v me="$$" '
    index($0, "app.py") > 0 && $1 != me && index($0, "stop.sh") == 0 && index($0, "awk") == 0 {print $1; exit}
  ' || true)"
  if [ -n "$candidate" ] && is_app_process "$candidate" "$(cmd_of "$candidate")"; then
    pid="$candidate"
  fi
fi

if [ -z "$pid" ]; then
  echo "xiaozhi-server 未运行"
  exit 0
fi

echo "停止 xiaozhi-server（PID=$pid）..."
kill -TERM "$pid" 2>/dev/null || true

for _ in $(seq 1 60); do
  if ! pid_alive "$pid"; then
    echo "xiaozhi-server 已停止"
    exit 0
  fi
  sleep 0.5
done

echo "优雅停止超时，强制终止（kill -9 PID=$pid）"
kill -KILL "$pid" 2>/dev/null || true
sleep 1
if pid_alive "$pid"; then
  echo "强制终止失败，请手动检查：ps -p $pid -o command="
  exit 1
fi
echo "xiaozhi-server 已强制停止"
