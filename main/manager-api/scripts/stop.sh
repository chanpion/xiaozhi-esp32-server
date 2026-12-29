#!/usr/bin/env bash
# 停止 manager-api（Spring Boot）
# 服务器部署目录：jar、application.yml、start.sh/stop.sh/restart.sh 位于同一目录
set -uo pipefail

APP_HOME="${APP_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
PID_FILE="${PID_FILE:-$APP_HOME/app.pid}"

JAR_FILE="${JAR_FILE:-$(find "$APP_HOME" -maxdepth 1 -type f -name '*.jar' ! -name '*.original' 2>/dev/null | sort | head -1)}"
if [ -z "$JAR_FILE" ] && [ -f "$APP_HOME/../target/xiaozhi-esp32-api.jar" ]; then
  JAR_FILE="$APP_HOME/../target/xiaozhi-esp32-api.jar"
fi
JAR_NAME="$(basename "${JAR_FILE:-xiaozhi-esp32-api.jar}")"

CONFIG_FILE="${CONFIG_FILE:-}"
if [ -z "$CONFIG_FILE" ]; then
  for c in "$APP_HOME/application.yml" "$APP_HOME/application.yaml"; do
    if [ -f "$c" ]; then CONFIG_FILE="$c"; break; fi
  done
fi

resolve_port() {
  if [ -n "${SERVER_PORT:-}" ]; then echo "$SERVER_PORT"; return; fi
  local cfg="${CONFIG_FILE:-$APP_HOME/application.yml}"
  if [ -f "$cfg" ]; then
    awk '/^server:[[:space:]]*(#.*)?$/{s=1;next} s&&/^[^[:space:]#]/{s=0} s&&/^[[:space:]]+port:[[:space:]]*[0-9]+/{if(match($0,/[0-9]+/))print substr($0,RSTART,RLENGTH);exit}' "$cfg"
  fi
}
PORT="$(resolve_port)"; PORT="${PORT:-8002}"

pid_alive() {
  [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null
}

cmd_of() {
  ps -p "$1" -o command= 2>/dev/null || true
}

is_app_process() {
  local cmd="$1"
  [[ "$cmd" == *java* && "$cmd" == *"$JAR_NAME"* ]]
}

pid=""
if [ -f "$PID_FILE" ]; then
  saved_pid="$(tr -d '[:space:]' < "$PID_FILE")"
  if pid_alive "$saved_pid"; then
    if is_app_process "$(cmd_of "$saved_pid")"; then
      pid="$saved_pid"
    else
      echo "PID 文件中的进程（PID=$saved_pid）不是 manager-api，忽略该文件"
    fi
  fi
  rm -f "$PID_FILE"
fi

# 回退 1：按 jar 名查找运行中的 java 进程（适配非本脚本启动的场景）
if [ -z "$pid" ]; then
  candidate="$(ps -eo pid=,command= 2>/dev/null | awk -v jar="$JAR_NAME" -v me="$$" '
    index($0, jar) > 0 && $1 != me && index($0, "stop.sh") == 0 && index($0, "awk") == 0 {print $1; exit}
  ' || true)"
  if [ -n "$candidate" ] && is_app_process "$(cmd_of "$candidate")"; then
    pid="$candidate"
  fi
fi

# 回退 2：按端口查找并校验命令行
if [ -z "$pid" ]; then
  for candidate in $(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null || true); do
    if is_app_process "$(cmd_of "$candidate")"; then
      pid="$candidate"
      break
    fi
  done
fi

if [ -z "$pid" ]; then
  echo "manager-api 未运行"
  exit 0
fi

echo "停止 manager-api（PID=$pid）..."
kill -TERM "$pid" 2>/dev/null || true

for _ in $(seq 1 60); do
  if ! pid_alive "$pid"; then
    echo "manager-api 已停止"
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
echo "manager-api 已强制停止"
