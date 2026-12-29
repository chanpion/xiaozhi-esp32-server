#!/usr/bin/env bash
# 重启 manager-api（Spring Boot）服务
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

"$SCRIPT_DIR/stop.sh" || exit 1
"$SCRIPT_DIR/start.sh" "$@"
