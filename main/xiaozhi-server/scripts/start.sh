#!/usr/bin/env bash
# 启动 xiaozhi-server（Python 核心语音对话服务）
# 兼容两种部署形态：
#   1) 服务器扁平部署：app.py、config.yaml、data/、start.sh/stop.sh/restart.sh 同目录
#   2) 仓库内开发部署：脚本位于 scripts/ 下，应用目录为上级目录
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/app.py" ]; then
  APP_HOME="${APP_HOME:-$SCRIPT_DIR}"
else
  APP_HOME="${APP_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
fi

PID_FILE="${PID_FILE:-$APP_HOME/app.pid}"
LOG_FILE="${LOG_FILE:-$APP_HOME/logs/xiaozhi-server.log}"
CONFIG_FILE="${CONFIG_FILE:-$APP_HOME/data/.config.yaml}"
APP_ARGS="${APP_ARGS:-}"

# 端口：环境变量优先，其次从 data/.config.yaml -> config.yaml 的 server 段解析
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
HTTP_PORT="${HTTP_PORT:-$(resolve_server_port http_port 8003)}"

# Python 解释器：直接使用系统环境变量/PATH 中的 python，不绑定项目虚拟环境
PYTHON="${PYTHON:-python}"

pid_alive() {
  [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null
}

saved_pid=""
if [ -f "$PID_FILE" ]; then
  saved_pid="$(tr -d '[:space:]' < "$PID_FILE")"
fi
if pid_alive "$saved_pid"; then
  echo "xiaozhi-server 已在运行（PID=$saved_pid），无需重复启动"
  exit 0
fi
[ -f "$PID_FILE" ] && rm -f "$PID_FILE"

if [ ! -f "$APP_HOME/app.py" ]; then
  echo "找不到 app.py（期望位于 $APP_HOME）"
  exit 1
fi
if ! "$PYTHON" --version >/dev/null 2>&1; then
  echo "Python 解释器不可用：$PYTHON"
  exit 1
fi
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "未找到 ffmpeg，app.py 启动时会校验失败，请先安装"
  exit 1
fi

for p in "$PORT" "$HTTP_PORT"; do
  occupied="$(lsof -nP -iTCP:"$p" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
  if [ -n "$occupied" ]; then
    echo "端口 $p 已被 PID=$occupied 占用，请先执行 stop.sh 或停止该进程"
    exit 1
  fi
done

# 不注入虚拟环境：PATH、动态库路径（LD_LIBRARY_PATH / DYLD_FALLBACK_LIBRARY_PATH）
# 等运行时环境全部继承系统已有环境变量
cd "$APP_HOME" || exit 1
mkdir -p "$(dirname "$LOG_FILE")"

echo "启动 xiaozhi-server：python=$(command -v "$PYTHON") config=$CONFIG_FILE ws_port=$PORT http_port=$HTTP_PORT"
nohup "$PYTHON" -u app.py $APP_ARGS >> "$LOG_FILE" 2>&1 &
pid=$!
echo "$pid" > "$PID_FILE"

for _ in $(seq 1 240); do
  if ! pid_alive "$pid"; then
    echo "启动失败，进程已退出。最近日志："
    tail -30 "$LOG_FILE"
    rm -f "$PID_FILE"
    exit 1
  fi
  ok_ws="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | grep -qx "$pid" && echo 1 || true)"
  ok_http="$(lsof -nP -iTCP:"$HTTP_PORT" -sTCP:LISTEN -t 2>/dev/null | grep -qx "$pid" && echo 1 || true)"
  if [ -n "$ok_ws" ] && [ -n "$ok_http" ]; then
    echo "xiaozhi-server 启动成功（PID=$pid）"
    echo "WebSocket  : ws://<本机IP>:$PORT/xiaozhi/v1/"
    echo "OTA接口    : http://127.0.0.1:$HTTP_PORT/xiaozhi/ota/"
    echo "视觉分析接口: http://127.0.0.1:$HTTP_PORT/mcp/vision/explain"
    echo "日志文件   : $LOG_FILE"
    exit 0
  fi
  sleep 0.5
done

echo "xiaozhi-server 启动超时（120 秒），进程 PID=$pid 仍在运行，请查看日志：$LOG_FILE"
exit 1
