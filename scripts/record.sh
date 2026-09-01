#!/usr/bin/env bash
# SO101 双臂遥操作数据采集（record）。
#
# 交互流程（与用户确认过的设计）：
#   1) 读默认配置 ~/.config/lerobot_data_collect/record.env（首次自动生成）
#   2) 打印默认配置，询问是否使用；否 → 逐项提问，默认值从配置文件读
#   3) 检查数据集目录：不存在=新建；存在=追加（resume，episode 从已有集数接着编）
#   4) 总确认后 exec lerobot-record
#
# 依赖：
#   - scripts/install.sh（conda env、lerobot[feetech]、GUI OpenCV）
#   - scripts/calibrate.sh（生成 ports.env + 标定文件）
#   - config/cameras.json（三路相机配置，scripts/cameras_config.py 读取）
#
# 用法：
#   bash scripts/record.sh
#
# 环境变量（全部可选，有默认值）：
#   CONDA_ENV_NAME, CONDA_ROOT, FOLLOWER_ID, LEADER_ID,
#   FOLLOWER_TYPE, LEADER_TYPE, PORTS_ENV_FILE, RECORD_ENV_FILE, DATASET_ROOT
#   DRY_RUN=1 只打印最终命令不执行（用于检查交互流程，不碰硬件）

set -euo pipefail

CONDA_ENV_NAME="${CONDA_ENV_NAME:-lerobot_collect}"
CONDA_ROOT="${CONDA_ROOT:-$HOME/workspace/miniconda3}"
FOLLOWER_ID="${FOLLOWER_ID:-follower}"
LEADER_ID="${LEADER_ID:-leader}"
FOLLOWER_TYPE="${FOLLOWER_TYPE:-so101_follower}"
LEADER_TYPE="${LEADER_TYPE:-so101_leader}"
PORTS_ENV_FILE="${PORTS_ENV_FILE:-$HOME/.config/lerobot_data_collect/ports.env}"
RECORD_ENV_FILE="${RECORD_ENV_FILE:-$HOME/.config/lerobot_data_collect/record.env}"
DATASET_ROOT="${DATASET_ROOT:-$HOME/workspace/datasets}"

c_green="\033[32m"; c_yellow="\033[33m"; c_red="\033[31m"; c_bold="\033[1m"; c_reset="\033[0m"
log()   { echo -e "${c_green}[采集]${c_reset} $*"; }
warn()  { echo -e "${c_yellow}[采集]${c_reset} $*"; }
fatal() { echo -e "${c_red}[采集]${c_reset} $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 0) 定位仓库根目录（脚本可能在任意目录被调用）
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_PATH="$REPO_ROOT/config/cameras.json"
CAMERAS_PY="$SCRIPT_DIR/cameras_config.py"

# ---------------------------------------------------------------------------
# 1) 前置校验（硬卡死，缺一样就退出）
# ---------------------------------------------------------------------------
log "前置检查..."

[ -f "$CONDA_ROOT/etc/profile.d/conda.sh" ] || fatal "在 $CONDA_ROOT 找不到 conda。"
# shellcheck disable=SC1091
source "$CONDA_ROOT/etc/profile.d/conda.sh"
conda activate "$CONDA_ENV_NAME" 2>/dev/null || fatal "找不到 conda 环境 '$CONDA_ENV_NAME'，请先跑 scripts/install.sh。"
command -v lerobot-record >/dev/null || fatal "PATH 里没有 'lerobot-record'。"

# 端口
[ -f "$PORTS_ENV_FILE" ] || fatal "找不到端口配置 $PORTS_ENV_FILE，请先跑 scripts/calibrate.sh。"
# shellcheck disable=SC1090
source "$PORTS_ENV_FILE"
[ -n "${FOLLOWER_PORT:-}" ] && [ -n "${LEADER_PORT:-}" ] || fatal "$PORTS_ENV_FILE 里缺 FOLLOWER_PORT / LEADER_PORT。"
[ -e "$FOLLOWER_PORT" ] || fatal "$FOLLOWER_PORT 当前不存在，请检查 USB。"
[ -e "$LEADER_PORT" ]   || fatal "$LEADER_PORT 当前不存在，请检查 USB。"

# 标定文件（路径让 lerobot 自己算，避免硬编码踩 HF_HOME 被改的坑）
CAL_ROOT="$(python -c 'from lerobot.utils.constants import HF_LEROBOT_HOME; print(HF_LEROBOT_HOME)')"
FCAL="$CAL_ROOT/calibration/robots/so_follower/${FOLLOWER_ID}.json"
LCAL="$CAL_ROOT/calibration/teleoperators/so_leader/${LEADER_ID}.json"
[ -f "$FCAL" ] || fatal "缺 follower 标定文件: $FCAL（请先跑 scripts/calibrate.sh）"
[ -f "$LCAL" ] || fatal "缺 leader   标定文件: $LCAL（请先跑 scripts/calibrate.sh）"

# 相机配置 + 设备存在性
[ -f "$CONFIG_PATH" ] || fatal "找不到相机配置 $CONFIG_PATH"
CAM_ARG="$(python "$CAMERAS_PY" --record-cmd)"
python "$CAMERAS_PY" --validate >/dev/null 2>&1 || {
  warn "以下相机设备路径不存在，请先跑 scripts/check_cameras.py 排查："
  python "$CAMERAS_PY" --validate || true
  fatal "相机设备路径校验失败。"
}

# ---------------------------------------------------------------------------
# 2) 默认配置：读取或生成 record.env
# ---------------------------------------------------------------------------
if [ ! -f "$RECORD_ENV_FILE" ]; then
  log "首次运行，生成默认配置 $RECORD_ENV_FILE"
  cat > "$RECORD_ENV_FILE" <<EOF
# 由 scripts/record.sh 生成/维护。修改后下次采集默认值从这里读。
# 注意：带空格的值（如 SINGLE_TASK 的英文任务描述）必须加引号，否则 source 时会拆成命令。
REPO_ID=lerobot/pick-cube
SINGLE_TASK="Pick up the blue cube and put it in the box"
EPISODE_TIME_S=60
RESET_TIME_S=60
NUM_EPISODES=30
FPS=30
VIDEO=true
VCODEC=libsvtav1
# DATASET_ROOT 由 record.sh 的 DATASET_ROOT 环境变量决定，不建议写死在配置文件里
EOF
fi

# shellcheck disable=SC1090
source "$RECORD_ENV_FILE"
REPO_ID="${REPO_ID:-l}"
SINGLE_TASK="${SINGLE_TASK:-}"
EPISODE_TIME_S="${EPISODE_TIME_S:-60}"
RESET_TIME_S="${RESET_TIME_S:-60}"
NUM_EPISODES="${NUM_EPISODES:-30}"
FPS="${FPS:-30}"
VIDEO="${VIDEO:-true}"
VCODEC="${VCODEC:-libsvtav1}"
DATASET_DIR="$DATASET_ROOT/$REPO_ID"

# ---------------------------------------------------------------------------
# 3) 显示默认配置并询问
# ---------------------------------------------------------------------------
echo
log "${c_bold}本次采集配置（默认，来自 $RECORD_ENV_FILE）：${c_reset}"
echo "  数据集名   : $REPO_ID"
echo "  任务描述   : $SINGLE_TASK"
echo "  每集时长   : ${EPISODE_TIME_S}s  |  集间重置: ${RESET_TIME_S}s"
echo "  集数       : $NUM_EPISODES  |  帧率: ${FPS}fps"
echo "  视频       : $VIDEO  |  编码: $VCODEC"
echo "  存储目录   : $DATASET_DIR"

read -rp "$(echo -e "${c_bold}使用默认配置？${c_reset} [Y/n] ")" yn
if [[ "${yn:-Y}" =~ ^[Nn]$ ]]; then
  echo
  log "逐项修改（直接回车=用上面默认值）："
  read -rp "数据集名 (owner/名字, 默认 ${REPO_ID}) : " _v; REPO_ID="${_v:-$REPO_ID}"
  read -rp "任务描述 (默认 ${SINGLE_TASK}) : " _v; SINGLE_TASK="${_v:-$SINGLE_TASK}"
  read -rp "每集时长秒 (默认 ${EPISODE_TIME_S}) : " _v; EPISODE_TIME_S="${_v:-$EPISODE_TIME_S}"
  read -rp "集间重置秒 (默认 ${RESET_TIME_S}) : " _v; RESET_TIME_S="${_v:-$RESET_TIME_S}"
  read -rp "集数 (默认 ${NUM_EPISODES}) : " _v; NUM_EPISODES="${_v:-$NUM_EPISODES}"
  read -rp "帧率 (默认 ${FPS}) : " _v; FPS="${_v:-$FPS}"
  read -rp "视频 (true/false, 默认 ${VIDEO}) : " _v; VIDEO="${_v:-$VIDEO}"
  read -rp "编码 (默认 ${VCODEC}) : " _v; VCODEC="${_v:-$VCODEC}"
  DATASET_DIR="$DATASET_ROOT/$REPO_ID"

  # 问是否写回配置文件，方便下次复用
  read -rp "$(echo -e "${c_bold}把这次的值写回 $RECORD_ENV_FILE 以便下次复用？${c_reset} [y/N] ")" sv
  if [[ "${sv:-N}" =~ ^[Yy]$ ]]; then
    cat > "$RECORD_ENV_FILE" <<EOF
REPO_ID=$REPO_ID
SINGLE_TASK="$SINGLE_TASK"
EPISODE_TIME_S=$EPISODE_TIME_S
RESET_TIME_S=$RESET_TIME_S
NUM_EPISODES=$NUM_EPISODES
FPS=$FPS
VIDEO=$VIDEO
VCODEC=$VCODEC
EOF
    log "已写回 $RECORD_ENV_FILE"
  fi
fi

# ---------------------------------------------------------------------------
# 4) 新建 vs 追加
# ---------------------------------------------------------------------------
# 清理已存在的数据集目录并重新确认新建（残骸、或用户拒追加后要求重录时共用）。
_create_new() {
  read -rp "$(echo -e "${c_bold}确认新建采集 $REPO_ID？${c_reset} [Y/n] ")" sy || sy=""
  if [[ "${sy:-Y}" =~ ^[Nn]$ ]]; then
    fatal "已取消采集。"
  fi
  return 0
}

RESUME=false
if [ -d "$DATASET_DIR" ] && [ -f "$DATASET_DIR/meta/info.json" ]; then
  existing="$(python - "$DATASET_DIR" <<'PY'
import json, sys, pathlib
root = pathlib.Path(sys.argv[1])
info = json.loads((root / "meta" / "info.json").read_text())
total = info.get("total_episodes", 0)

# v0.4.4 存成 chunk 格式，episode parquet 在 meta/episodes/chunk-000/file-000.parquet（嵌套子目录），
# 不是 v0.3 的 meta/episodes/episode_000000.parquet（扁平）。用 rglob 递归匹配两代格式。
ep_dir = root / "meta" / "episodes"
has_parquet = ep_dir.is_dir() and any(ep_dir.rglob("*.parquet"))

# 之前误判的根源：只 glob 了根目录 *.parquet，而 chunk 格式在子目录里，永远匹配不到。
has_data = (root / "data").is_dir() and any((root / "data").rglob("*.parquet"))

# 判据：total_episodes>0 且 (episodes parquet 或 data parquet 至少有一个)。
# 只有 create() 初始化时写了 info.json（total=0，什么 parquet 都没有）才真是残骸。
valid = total > 0 and (has_parquet or has_data)
print(f"{total} {valid}")
PY
)"
  total="${existing%% *}"; valid="${existing##* }"
  if [ "$valid" != "True" ]; then
    warn "$DATASET_DIR 是上次未完成采集留下的残骸（total_episodes=$total，缺 episodes/data parquet），不是可追加的数据集。"
    read -rp "$(echo -e "${c_bold}检测到残骸，是否清理并重新新建？${c_reset} [Y/n] ")" sy || sy=""
    if [[ "${sy:-Y}" =~ ^[Nn]$ ]]; then
      fatal "已取消采集。"
    fi
    rm -rf "$DATASET_DIR" || fatal "清理残留目录失败: $DATASET_DIR"
    log "已清理残骸：$DATASET_DIR"
    log "数据集不存在：$DATASET_DIR"
    _create_new
  else
    log "本次以 ${c_bold}追加${c_reset} 模式录制（episode 从 ${total} 接着编），"
    log "共新增 $NUM_EPISODES 集，追加后总数 $((total + NUM_EPISODES)) 集。"
    warn "注意：追加要求相机配置与上次完全一致，否则 lerobot 会报 dataset not compatible。"
    read -rp "$(echo -e "${c_bold}确认追加？${c_reset} [Y/n] ")" sy || sy=""
    if [[ "${sy:-Y}" =~ ^[Nn]$ ]]; then
      warn "已取消追加。"
      read -rp "$(echo -e "${c_bold}是否清理数据集并重新新建 $REPO_ID？${c_reset} [y/N] ")" sy || sy=""
      if [[ "${sy:-N}" =~ ^[Yy]$ ]]; then
        rm -rf "$DATASET_DIR" || fatal "清理数据集失败: $DATASET_DIR"
        log "已清理数据集：$DATASET_DIR"
        log "数据集不存在：$DATASET_DIR"
        _create_new
      else
        fatal "已取消采集。"
      fi
    else
      RESUME=true
    fi
  fi
else
  log "数据集不存在：$DATASET_DIR"
  _create_new
fi

# ---------------------------------------------------------------------------
# 5) 总确认并执行
# ---------------------------------------------------------------------------
echo
log "${c_bold}最后确认：${c_reset}"
cat <<EOF
  机器人   : $FOLLOWER_TYPE @ $FOLLOWER_PORT (id=$FOLLOWER_ID)
  遥操作   : $LEADER_TYPE   @ $LEADER_PORT (id=$LEADER_ID)
  相机     : base_0_rgb + left_wrist_0_rgb + right_wrist_0_rgb（见 config/cameras.json）
  数据集   : $REPO_ID
  任务     : $SINGLE_TASK
  集数     : $NUM_EPISODES 集 × ${EPISODE_TIME_S}s，集间重置 ${RESET_TIME_S}s
  模式     : $([ "$RESUME" = true ] && echo "追加(resume)" || echo "新建")
  存储     : $DATASET_DIR
EOF
# 最后一个 read 允许 EOF（如管道输入/DRY_RUN），否则 set -e 会在非交互会话里报错退出。
read -rp "$(echo -e "${c_bold}按 ENTER 开始采集，录制中按 R 重录当前集，Ctrl+C 停${c_reset}")" _ || _=""

CMD=(
  lerobot-record
  --robot.type="$FOLLOWER_TYPE"
  --robot.port="$FOLLOWER_PORT"
  --robot.id="$FOLLOWER_ID"
  --robot.cameras="$CAM_ARG"
  --teleop.type="$LEADER_TYPE"
  --teleop.port="$LEADER_PORT"
  --teleop.id="$LEADER_ID"
  --dataset.repo_id="$REPO_ID"
  # record 的 --dataset.root 是数据集目录本身（不是父目录），
  # create() 会 mkdir(..., exist_ok=False)，传父目录会撞 FileExistsError。
  --dataset.root="$DATASET_DIR"
  --dataset.single_task="$SINGLE_TASK"
  --dataset.episode_time_s="$EPISODE_TIME_S"
  --dataset.reset_time_s="$RESET_TIME_S"
  --dataset.num_episodes="$NUM_EPISODES"
  --dataset.fps="$FPS"
  --dataset.video="$VIDEO"
  --dataset.vcodec="$VCODEC"
  --dataset.push_to_hub=false
  --display_data=false
  --play_sounds=false
)
# --resume 是 bool 型,须带值(draccus 不接受裸 flag)
[ "$RESUME" = true ] && CMD+=(--resume=true)

echo
log "执行："
printf '  %s\n' "${CMD[@]}"
echo

if [ "${DRY_RUN:-}" = "1" ]; then
  log "${c_yellow}DRY_RUN=1 —— 仅检查，不执行。${c_reset}"
  exit 0
fi

exec "${CMD[@]}"
