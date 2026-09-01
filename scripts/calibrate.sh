#!/usr/bin/env bash
# SO101 双臂 (follower + leader) 引导式标定脚本。
#
# 流程：
#   1. 通过依次拔插 USB，识别 follower / leader 分别对应哪个 /dev/ttyACM*。
#   2. 检查串口读写权限，必要时 chmod 666（需要 sudo）。
#   3. 运行 `lerobot-calibrate` 标定 follower 臂。
#   4. 运行 `lerobot-calibrate` 标定 leader   臂。
#   5. 端口结果写入 $PORTS_ENV_FILE，供后续脚本复用。
#
# 幂等：如果 ports.env / 标定文件已存在，默认沿用；只有回答 n 才会重新执行。
#
# 用法：
#   bash scripts/calibrate.sh
#
# 可通过环境变量覆盖的配置：
#   CONDA_ENV_NAME, CONDA_ROOT, FOLLOWER_ID, LEADER_ID,
#   FOLLOWER_TYPE, LEADER_TYPE, PORTS_ENV_FILE

set -euo pipefail

# ---------------------------------------------------------------------------
# 配置
# ---------------------------------------------------------------------------
CONDA_ENV_NAME="${CONDA_ENV_NAME:-lerobot_collect}"
CONDA_ROOT="${CONDA_ROOT:-$HOME/workspace/miniconda3}"
FOLLOWER_ID="${FOLLOWER_ID:-follower}"
LEADER_ID="${LEADER_ID:-leader}"
FOLLOWER_TYPE="${FOLLOWER_TYPE:-so101_follower}"
LEADER_TYPE="${LEADER_TYPE:-so101_leader}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PORTS_ENV_FILE="${PORTS_ENV_FILE:-$HOME/.config/lerobot_data_collect/ports.env}"

# ---------------------------------------------------------------------------
# 日志与交互辅助
# ---------------------------------------------------------------------------
c_green="\033[32m"; c_yellow="\033[33m"; c_red="\033[31m"; c_cyan="\033[36m"; c_bold="\033[1m"; c_reset="\033[0m"
step()  { echo -e "\n${c_bold}${c_cyan}== $* ==${c_reset}"; }
log()   { echo -e "${c_green}[标定]${c_reset} $*"; }
warn()  { echo -e "${c_yellow}[标定]${c_reset} $*"; }
fatal() { echo -e "${c_red}[标定]${c_reset} $*" >&2; exit 1; }
ask()   { read -r -p "$(echo -e "${c_bold}$*${c_reset} ")" _; }

# 二选一：必须输入 y 或 n。
confirm_yn() {
  local prompt="$1" ans
  while true; do
    read -r -p "$(echo -e "${c_bold}${prompt} [y/n]:${c_reset} ")" ans
    case "${ans,,}" in
      y|yes) return 0 ;;
      n|no)  return 1 ;;
    esac
  done
}

# 沿用/重做：回车 (默认) 或 y 表示沿用，n 表示重做。
# 用于"这一步之前做过，是否复用旧结果？"这类问题——安全默认是沿用。
confirm_reuse() {
  local prompt="$1" ans
  while true; do
    read -r -p "$(echo -e "${c_bold}${prompt} [Y/n]:${c_reset} ")" ans
    case "${ans,,}" in
      ""|y|yes) return 0 ;;
      n|no)     return 1 ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# 激活 conda 环境
# ---------------------------------------------------------------------------
[ -f "$CONDA_ROOT/etc/profile.d/conda.sh" ] || fatal "在 $CONDA_ROOT 找不到 conda。"
# shellcheck disable=SC1091
source "$CONDA_ROOT/etc/profile.d/conda.sh"
conda activate "$CONDA_ENV_NAME" 2>/dev/null || fatal "找不到 conda 环境 '$CONDA_ENV_NAME'，请先跑 scripts/install.sh。"
command -v lerobot-calibrate >/dev/null || fatal "PATH 里没有 'lerobot-calibrate'，install.sh 是否执行完了？"
log "已激活 conda 环境: $CONDA_ENV_NAME"

# 让 lerobot 自己算标定根目录，避免 HF_HOME 被改到别处时踩坑。
# 优先 $HF_LEROBOT_HOME，其次 $HF_HOME/lerobot，最后 ~/.cache/huggingface/lerobot。
CAL_ROOT="$(python -c 'from lerobot.utils.constants import HF_LEROBOT_HOME; print(HF_LEROBOT_HOME)')"
log "标定文件根目录: $CAL_ROOT"

# ---------------------------------------------------------------------------
# Step 1: 识别端口
# ---------------------------------------------------------------------------
run_find_port() {
  # 包一层 lerobot-find-port，方便捕获识别到的端口。
  # stdout 通过 tee 一路给用户看、一路保存到临时文件；
  # stdin 保持接终端，让工具里的 input() 提示能正常等待用户按 ENTER。
  # PYTHONUNBUFFERED=1 防止提示被 Python 的行缓冲卡住。
  local out_file="$1"
  PYTHONUNBUFFERED=1 lerobot-find-port | tee "$out_file"
}

parse_port_from_output() {
  # 从下面这种行里抽端口：
  #   The port of this MotorsBus is '/dev/ttyACM0'
  grep -oE "The port of this MotorsBus is '[^']+'" "$1" | tail -n1 \
    | sed -E "s/.*'([^']+)'.*/\1/"
}

# 列出当前所有可能是机械臂的串口设备（/dev/ttyACM* 与 /dev/ttyUSB*）。
list_serial_ports() {
  # 用 shopt 让不匹配的 glob 展开为空，避免打印字面量。
  shopt -s nullglob
  local ports=(/dev/ttyACM* /dev/ttyUSB*)
  shopt -u nullglob
  printf '%s\n' "${ports[@]}"
}

# 阻塞式检查：直到检测到恰好 2 个串口，才继续。
wait_for_two_arms() {
  while true; do
    local ports_str
    ports_str="$(list_serial_ports)"
    local n=0
    [ -n "$ports_str" ] && n="$(printf '%s\n' "$ports_str" | wc -l)"
    if [ "$n" -eq 2 ]; then
      log "检测到 2 个串口设备："
      printf '%s\n' "$ports_str" | sed 's/^/    /'
      if confirm_reuse "确认这两个就是 follower 和 leader 吗？（n = 重新检测）"; then
        return
      fi
    elif [ "$n" -lt 2 ]; then
      warn "当前只检测到 $n 个串口设备，需要 2 个 (follower + leader)。"
      if [ "$n" -gt 0 ]; then
        echo "  已检测到："
        printf '%s\n' "$ports_str" | sed 's/^/    /'
      fi
      ask "请把两只臂都插到 USB，然后按 ENTER 重新检测..."
    else
      warn "检测到 $n 个串口设备（多于预期的 2 个）："
      printf '%s\n' "$ports_str" | sed 's/^/    /'
      warn "请拔掉与机械臂无关的其他串口设备（如 Arduino、调试板等）。"
      ask "整理好后按 ENTER 重新检测..."
    fi
  done
}

discover_ports() {
  step "Step 1/4: 识别 FOLLOWER 与 LEADER 对应的 USB 端口"

  # 先做设备数量预检查——两只臂必须都插好。
  wait_for_two_arms

  echo
  echo -e "接下来会调用两次 ${c_bold}lerobot-find-port${c_reset}。"
  echo    "每一轮：先提示你拔掉一只臂的 USB，按 ENTER，脚本通过对比消失的端口来识别。"
  echo
  echo -e "  第 1 轮：请拔掉 ${c_bold}FOLLOWER${c_reset}（从臂）的 USB。"
  echo -e "  第 2 轮：请拔掉 ${c_bold}LEADER${c_reset}  （主臂）的 USB。"
  echo
  echo    "两轮之间记得把臂重新插回去。"
  echo
  ask "按 ENTER 开始第 1 轮..."

  # ---- 第 1 轮：follower ----
  log "== 第 1/2 轮：识别 FOLLOWER 端口 =="
  log "看到下方提示后，只拔掉 FOLLOWER（从臂）的 USB。"
  local tmp_f
  tmp_f="$(mktemp)"
  run_find_port "$tmp_f"
  FOLLOWER_PORT="$(parse_port_from_output "$tmp_f")"
  rm -f "$tmp_f"
  [ -n "$FOLLOWER_PORT" ] || fatal "从 lerobot-find-port 的输出里没解析到 follower 端口。"
  log "FOLLOWER 端口: $FOLLOWER_PORT"

  wait_for_port_back "$FOLLOWER_PORT" "FOLLOWER"

  # ---- 第 2 轮：leader ----
  log "== 第 2/2 轮：识别 LEADER 端口 =="
  log "看到下方提示后，只拔掉 LEADER（主臂）的 USB。"
  local tmp_l
  tmp_l="$(mktemp)"
  run_find_port "$tmp_l"
  LEADER_PORT="$(parse_port_from_output "$tmp_l")"
  rm -f "$tmp_l"
  [ -n "$LEADER_PORT" ] || fatal "从 lerobot-find-port 的输出里没解析到 leader 端口。"
  log "LEADER 端口: $LEADER_PORT"

  wait_for_port_back "$LEADER_PORT" "LEADER"

  if [ "$FOLLOWER_PORT" = "$LEADER_PORT" ]; then
    fatal "follower 和 leader 识别到了同一个端口 ($FOLLOWER_PORT)，退出。"
  fi
}

# 等待 $1 这个端口重新出现（用户拔完后再插回）。
# 内核偶尔会重新枚举成不同的 minor（例如 ttyACM1 → ttyACM2），
# 这时需要提醒用户，并让端口识别整体重来。
wait_for_port_back() {
  local expected="$1" label="$2"
  ask "把 $label 重新插回去，然后按 ENTER 继续..."
  # 给 udev 一点时间
  sleep 0.5
  local retries=0
  while [ ! -e "$expected" ]; do
    if [ "$retries" -ge 3 ]; then
      warn "$expected 一直没回来。当前串口设备列表："
      list_serial_ports | sed 's/^/    /'
      warn "$label 可能被内核重新分配到了另一个设备名（例如 ttyACMx → ttyACMy）。"
      if confirm_yn "重新执行端口识别 (Step 1)？"; then
        discover_ports
        return
      else
        fatal "$expected 不存在，无法继续。"
      fi
    fi
    warn "$expected 还没出现，等 1 秒后重试... (第 $((retries+1))/3 次)"
    sleep 1
    retries=$((retries+1))
  done
  log "$label ($expected) 已就绪。"
}

load_or_discover_ports() {
  if [ -f "$PORTS_ENV_FILE" ]; then
    # shellcheck disable=SC1090
    source "$PORTS_ENV_FILE"
    log "从 $PORTS_ENV_FILE 读到已有端口分配："
    echo "    FOLLOWER_PORT=$FOLLOWER_PORT"
    echo "    LEADER_PORT=$LEADER_PORT"
    if confirm_reuse "沿用这份端口分配吗？（n = 重新识别）"; then
      return
    fi
  fi
  discover_ports
  mkdir -p "$(dirname "$PORTS_ENV_FILE")"
  cat > "$PORTS_ENV_FILE" <<EOF
# 由 scripts/calibrate.sh 生成，仅本机使用。
FOLLOWER_PORT=$FOLLOWER_PORT
LEADER_PORT=$LEADER_PORT
EOF
  log "端口已保存到 $PORTS_ENV_FILE"
}

load_or_discover_ports

# 进 Step 2 之前，再确认一次两个端口都真实存在。
# 沿用旧 ports.env 的情况下，设备可能已经变了。
verify_ports_exist_or_rediscover() {
  local missing=()
  [ -e "$FOLLOWER_PORT" ] || missing+=("$FOLLOWER_PORT (follower)")
  [ -e "$LEADER_PORT" ]   || missing+=("$LEADER_PORT (leader)")
  if [ "${#missing[@]}" -eq 0 ]; then
    return
  fi
  warn "下列端口当前不存在："
  printf '    %s\n' "${missing[@]}"
  warn "当前系统上的串口设备："
  list_serial_ports | sed 's/^/    /'
  if confirm_yn "重新执行端口识别 (Step 1)？"; then
    discover_ports
    mkdir -p "$(dirname "$PORTS_ENV_FILE")"
    cat > "$PORTS_ENV_FILE" <<EOF
# 由 scripts/calibrate.sh 生成，仅本机使用。
FOLLOWER_PORT=$FOLLOWER_PORT
LEADER_PORT=$LEADER_PORT
EOF
    log "端口已更新到 $PORTS_ENV_FILE"
  else
    fatal "端口缺失，无法继续。"
  fi
}
verify_ports_exist_or_rediscover

# ---------------------------------------------------------------------------
# Step 2: 检查端口权限
# ---------------------------------------------------------------------------
ensure_perm() {
  local port="$1"
  if [ ! -r "$port" ] || [ ! -w "$port" ]; then
    warn "$port 当前用户没有读/写权限。"
    log "执行: sudo chmod 666 $port  （临时权限，重启后失效）"
    sudo chmod 666 "$port"
  fi
}

# 判断某一步标定是否需要执行。
# 返回 0：需要跑；返回 1：跳过，沿用旧文件。
# 用户选择重做时，会先删掉旧文件，避免 lerobot-calibrate 再弹重复确认。
should_calibrate() {
  local label="$1" cal_file="$2"
  if [ ! -f "$cal_file" ]; then
    log "没找到 $label 的历史标定文件，需要执行标定。"
    return 0
  fi
  log "已存在 $label 标定文件: $cal_file"
  if confirm_reuse "沿用这份 $label 标定、跳过本步吗？"; then
    log "跳过 $label 标定。"
    return 1
  fi
  rm -f "$cal_file"
  warn "已删除旧的 $label 标定文件。"
  return 0
}

step "Step 2/4: 检查 USB 端口权限"
needs_chmod=0
for _p in "$FOLLOWER_PORT" "$LEADER_PORT"; do
  if [ ! -r "$_p" ] || [ ! -w "$_p" ]; then
    needs_chmod=1
    break
  fi
done
if [ "$needs_chmod" -eq 0 ]; then
  log "两个端口都已可读写，跳过 chmod。"
else
  if ! id -nG "$USER" | tr ' ' '\n' | grep -qx dialout; then
    warn "当前用户不在 'dialout' 组，chmod 666 只在本次重启前有效。"
    warn "一劳永逸的做法（执行后需注销并重新登录）："
    warn "    sudo usermod -aG dialout \$USER"
  fi
  ensure_perm "$FOLLOWER_PORT"
  ensure_perm "$LEADER_PORT"
  log "端口权限已就绪。"
fi

# ---------------------------------------------------------------------------
# Step 3: 标定 follower
# ---------------------------------------------------------------------------
step "Step 3/4: 标定 FOLLOWER ($FOLLOWER_TYPE, id=$FOLLOWER_ID)"
FOLLOWER_CAL_FILE="$CAL_ROOT/calibration/robots/so_follower/${FOLLOWER_ID}.json"
if should_calibrate "follower" "$FOLLOWER_CAL_FILE"; then
  echo    "lerobot-calibrate 会带你完成 follower 的标定，共两小步："
  echo    "  1. 把 follower 每个关节都摆到行程的 中点，然后按 ENTER。"
  echo    "  2. 除 wrist_roll 外，把每个关节 缓慢来回打到极限位置 若干次，"
  echo    "     采完后按 ENTER 结束记录。"
  echo
  echo    "标定结果会写到："
  echo    "  $FOLLOWER_CAL_FILE"
  echo
  if confirm_yn "现在开始 follower 标定？"; then
    lerobot-calibrate \
      --robot.type="$FOLLOWER_TYPE" \
      --robot.port="$FOLLOWER_PORT" \
      --robot.id="$FOLLOWER_ID"
    log "follower 标定完成。"
  else
    warn "用户中止了 follower 标定。"
  fi
fi

# ---------------------------------------------------------------------------
# Step 4: 标定 leader
# ---------------------------------------------------------------------------
step "Step 4/4: 标定 LEADER ($LEADER_TYPE, id=$LEADER_ID)"
LEADER_CAL_FILE="$CAL_ROOT/calibration/teleoperators/so_leader/${LEADER_ID}.json"
if should_calibrate "leader" "$LEADER_CAL_FILE"; then
  echo    "步骤与 follower 完全一致，只是这次对 leader 主臂操作。"
  echo    "标定结果会写到："
  echo    "  $LEADER_CAL_FILE"
  echo
  if confirm_yn "现在开始 leader 标定？"; then
    lerobot-calibrate \
      --teleop.type="$LEADER_TYPE" \
      --teleop.port="$LEADER_PORT" \
      --teleop.id="$LEADER_ID"
    log "leader 标定完成。"
  else
    warn "用户中止了 leader 标定。"
  fi
fi

echo
log "全部完成。"
echo -e "  ${c_bold}FOLLOWER:${c_reset} 端口=$FOLLOWER_PORT id=$FOLLOWER_ID"
echo -e "  ${c_bold}LEADER:  ${c_reset} 端口=$LEADER_PORT id=$LEADER_ID"
echo -e "  端口配置已保存到: $PORTS_ENV_FILE"
