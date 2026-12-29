#!/usr/bin/env bash
# 启动 manager-api（Spring Boot）
# 服务器部署目录：jar、application.yml、start.sh/stop.sh/restart.sh 位于同一目录
set -uo pipefail

APP_HOME="${APP_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
PID_FILE="${PID_FILE:-$APP_HOME/app.pid}"
LOG_FILE="${LOG_FILE:-$APP_HOME/logs/manager-api.log}"
JAVA_OPTS="${JAVA_OPTS:--Xms256m -Xmx1024m}"
APP_ARGS="${APP_ARGS:-}"

# 自动发现 jar：优先同目录，其次上级 target/（兼容仓库内开发目录）
JAR_FILE="${JAR_FILE:-$(find "$APP_HOME" -maxdepth 1 -type f -name '*.jar' ! -name '*.original' 2>/dev/null | sort | head -1)}"
if [ -z "$JAR_FILE" ] && [ -f "$APP_HOME/../target/xiaozhi-esp32-api.jar" ]; then
  JAR_FILE="$APP_HOME/../target/xiaozhi-esp32-api.jar"
fi
JAR_NAME="$(basename "${JAR_FILE:-}")"

# 自动发现同目录外部配置文件
CONFIG_FILE="${CONFIG_FILE:-}"
if [ -z "$CONFIG_FILE" ]; then
  for c in "$APP_HOME/application.yml" "$APP_HOME/application.yaml"; do
    if [ -f "$c" ]; then CONFIG_FILE="$c"; break; fi
  done
fi

# 端口：环境变量优先，其次从外部 application.yml 读取，默认 8002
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

saved_pid=""
if [ -f "$PID_FILE" ]; then
  saved_pid="$(tr -d '[:space:]' < "$PID_FILE")"
fi
if pid_alive "$saved_pid"; then
  echo "manager-api 已在运行（PID=$saved_pid），无需重复启动"
  exit 0
fi
[ -f "$PID_FILE" ] && rm -f "$PID_FILE"

if [ -z "$JAR_FILE" ] || [ ! -f "$JAR_FILE" ]; then
  echo "找不到 jar 包（期望位于 $APP_HOME 或 $APP_HOME/../target）"
  exit 1
fi
if ! command -v java >/dev/null 2>&1; then
  echo "未找到 java 命令，请先安装 JDK 17+"
  exit 1
fi

port_pid="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
if [ -n "$port_pid" ]; then
  echo "端口 $PORT 已被 PID=$port_pid 占用，请先停止该进程"
  exit 1
fi

SPRING_ARGS=()
if [ -n "$CONFIG_FILE" ]; then
  SPRING_ARGS+=("--spring.config.additional-location=file:$APP_HOME/")
fi
if [ -n "${SPRING_PROFILES_ACTIVE:-}" ]; then
  SPRING_ARGS+=("--spring.profiles.active=$SPRING_PROFILES_ACTIVE")
fi
if [ -n "${SERVER_PORT:-}" ]; then
  SPRING_ARGS+=("--server.port=$SERVER_PORT")
fi

mkdir -p "$(dirname "$LOG_FILE")"
# 切换工作目录，使 logback 的 ./logs 落在部署目录下
cd "$APP_HOME" || exit 1

echo "启动 manager-api：jar=$JAR_NAME config=${CONFIG_FILE:-jar内置} port=$PORT"
nohup java $JAVA_OPTS -jar "$JAR_FILE" ${SPRING_ARGS[@]+"${SPRING_ARGS[@]}"} $APP_ARGS >> "$LOG_FILE" 2>&1 &
pid=$!
echo "$pid" > "$PID_FILE"

for _ in $(seq 1 60); do
  if ! pid_alive "$pid"; then
    echo "启动失败，进程已退出。最近日志："
    tail -30 "$LOG_FILE"
    rm -f "$PID_FILE"
    exit 1
  fi
  if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | grep -qx "$pid"; then
    echo "manager-api 启动成功（PID=$pid），端口 $PORT"
    echo "访问地址：http://127.0.0.1:$PORT/xiaozhi/"
    echo "日志文件：$LOG_FILE"
    exit 0
  fi
  sleep 0.5
done

echo "manager-api 启动超时（30 秒），进程 PID=$pid 仍在运行，请查看日志：$LOG_FILE"
exit 1
