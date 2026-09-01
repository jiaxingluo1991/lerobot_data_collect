#!/usr/bin/env bash
# SO101 双臂遥操作（无相机）：leader 主臂动，follower 从臂实时跟随。
#
# 依赖：
#   - 已经跑过 scripts/install.sh
#   - 已经跑过 scripts/calibrate.sh，生成了：
#       $PORTS_ENV_FILE
#       ~/.cache/huggingface/lerobot/calibration/robots/so_follower/<FOLLOWER_ID>.json
#       ~/.cache/huggingface/lerobot/calibration/teleoperators/so_leader/<LEADER_ID>.json
#
# 用法：
#   bash scripts/teleop.sh                 # 60 FPS，无限时长（Ctrl+C 退出）
#   TELEOP_FPS=30 bash scripts/teleop.sh   # 覆盖帧率
#   TELEOP_TIME_S=30 bash scripts/teleop.sh# 只跑 30 秒后自动停

set -euo pipefail

CONDA_ENV_NAME="${CONDA_ENV_NAME:-lerobot_collect}"
CONDA_ROOT="${CONDA_ROOT:-$HOME/workspace/miniconda3}"
FOLLOWER_ID="${FOLLOWER_ID:-follower}"
LEADER_ID="${LEADER_ID:-leader}"
FOLLOWER_TYPE="${FOLLOWER_TYPE:-so101_follower}"
LEADER_TYPE="${LEADER_TYPE:-so101_leader}"
PORTS_ENV_FILE="${PORTS_ENV_FILE:-$HOME/.config/lerobot_data_collect/ports.env}"
TELEOP_FPS="${TELEOP_FPS:-60}"
TELEOP_TIME_S="${TELEOP_TIME_S:-}"

c_green="\033[32m"; c_yellow="\033[33m"; c_red="\033[31m"; c_reset="\033[0m"
log()   { echo -e "${c_green}[遥操作]${c_reset} $*"; }
warn()  { echo -e "${c_yellow}[遥操作]${c_reset} $*"; }
fatal() { echo -e "${c_red}[遥操作]${c_reset} $*" >&2; exit 1; }

# 激活 conda 环境
[ -f "$CONDA_ROOT/etc/profile.d/conda.sh" ] || fatal "在 $CONDA_ROOT 找不到 conda。"
# shellcheck disable=SC1091
source "$CONDA_ROOT/etc/profile.d/conda.sh"
conda activate "$CONDA_ENV_NAME" 2>/dev/null || fatal "找不到 conda 环境 '$CONDA_ENV_NAME'，请先跑 scripts/install.sh。"
command -v lerobot-teleoperate >/dev/null || fatal "PATH 里没有 'lerobot-teleoperate'。"

# 加载端口
[ -f "$PORTS_ENV_FILE" ] || fatal "找不到端口配置 $PORTS_ENV_FILE，请先跑 scripts/calibrate.sh。"
# shellcheck disable=SC1090
source "$PORTS_ENV_FILE"
[ -n "${FOLLOWER_PORT:-}" ] && [ -n "${LEADER_PORT:-}" ] || fatal "$PORTS_ENV_FILE 里缺 FOLLOWER_PORT / LEADER_PORT。"
[ -e "$FOLLOWER_PORT" ] || fatal "$FOLLOWER_PORT 当前不存在，请检查 USB。"
[ -e "$LEADER_PORT" ]   || fatal "$LEADER_PORT 当前不存在，请检查 USB。"

# 让 lerobot 自己算标定根目录：优先 $HF_LEROBOT_HOME，其次 $HF_HOME/lerobot，
# 最后回退 ~/.cache/huggingface/lerobot。硬写路径会踩到 HF_HOME 被改到别处的坑。
CAL_ROOT="$(python -c 'from lerobot.utils.constants import HF_LEROBOT_HOME; print(HF_LEROBOT_HOME)')"
FCAL="$CAL_ROOT/calibration/robots/so_follower/${FOLLOWER_ID}.json"
LCAL="$CAL_ROOT/calibration/teleoperators/so_leader/${LEADER_ID}.json"
[ -f "$FCAL" ] || fatal "缺 follower 标定文件: $FCAL（请先跑 scripts/calibrate.sh）"
[ -f "$LCAL" ] || fatal "缺 leader   标定文件: $LCAL（请先跑 scripts/calibrate.sh）"

log "FOLLOWER: $FOLLOWER_TYPE @ $FOLLOWER_PORT (id=$FOLLOWER_ID)"
log "LEADER:   $LEADER_TYPE @ $LEADER_PORT (id=$LEADER_ID)"
log "FPS: $TELEOP_FPS${TELEOP_TIME_S:+   时长: ${TELEOP_TIME_S}s}"
log "按 Ctrl+C 退出。"
echo

CMD=(
  lerobot-teleoperate
  --robot.type="$FOLLOWER_TYPE"
  --robot.port="$FOLLOWER_PORT"
  --robot.id="$FOLLOWER_ID"
  --teleop.type="$LEADER_TYPE"
  --teleop.port="$LEADER_PORT"
  --teleop.id="$LEADER_ID"
  --fps="$TELEOP_FPS"
  --display_data=false
)
[ -n "$TELEOP_TIME_S" ] && CMD+=(--teleop_time_s="$TELEOP_TIME_S")

exec "${CMD[@]}"
