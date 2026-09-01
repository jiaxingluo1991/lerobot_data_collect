#!/usr/bin/env bash
# Set up the lerobot_data_collect environment:
#   1. Ensure the lerobot submodule is initialised and pinned to the configured tag.
#   2. Create/refresh a conda env with CPU PyTorch and lerobot installed editable.
#
# Re-runnable. Safe to invoke multiple times.
#
# Usage:
#   bash scripts/install.sh
#
# Override any of the defaults below via env vars, e.g.
#   CONDA_ENV_NAME=my_env bash scripts/install.sh

set -euo pipefail

# ---------------------------------------------------------------------------
# Config (override via env vars)
# ---------------------------------------------------------------------------
LEROBOT_TAG="${LEROBOT_TAG:-v0.4.4}"
SUBMODULE_PATH="${SUBMODULE_PATH:-third_party/lerobot}"
CONDA_ENV_NAME="${CONDA_ENV_NAME:-lerobot_collect}"
PYTHON_VERSION="${PYTHON_VERSION:-3.10}"
CONDA_ROOT="${CONDA_ROOT:-$HOME/workspace/miniconda3}"
TORCH_INDEX_URL="${TORCH_INDEX_URL:-https://download.pytorch.org/whl/cpu}"
# OpenCV GUI build version range; override to pin a specific one.
OPENCV_GUI_VERSION="${OPENCV_GUI_VERSION:->=4.5,<6.0}"

# ---------------------------------------------------------------------------
# Locate repo root
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

# Pretty logging
c_green="\033[32m"; c_yellow="\033[33m"; c_red="\033[31m"; c_reset="\033[0m"
log()   { echo -e "${c_green}[install]${c_reset} $*"; }
warn()  { echo -e "${c_yellow}[install]${c_reset} $*"; }
fatal() { echo -e "${c_red}[install]${c_reset} $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Step 1: Submodule
# ---------------------------------------------------------------------------
ensure_submodule() {
  local sm_dir="$REPO_ROOT/$SUBMODULE_PATH"
  log "Checking submodule at '$SUBMODULE_PATH' (target tag: $LEROBOT_TAG)"

  if [ ! -f "$REPO_ROOT/.gitmodules" ]; then
    fatal ".gitmodules not found at repo root. Aborting."
  fi

  # If the submodule directory is empty or missing .git, initialise it.
  if [ ! -e "$sm_dir/.git" ]; then
    log "Submodule not initialised — running 'git submodule update --init --recursive'"
    git submodule update --init --recursive "$SUBMODULE_PATH"
  else
    log "Submodule already initialised"
  fi

  # Ensure the submodule is at the pinned tag. If the parent repo records a
  # different commit than the tag, prefer the parent's recorded commit
  # (that's the source of truth); otherwise force-checkout the tag.
  pushd "$sm_dir" >/dev/null

  # Fetch tags in case the local clone is stale.
  git fetch --tags --quiet origin || warn "git fetch failed (offline?) — using local refs"

  local target_sha
  if ! target_sha="$(git rev-parse --verify --quiet "refs/tags/${LEROBOT_TAG}^{commit}")"; then
    fatal "Tag '${LEROBOT_TAG}' not found in submodule. Check LEROBOT_TAG or run 'git fetch --tags'."
  fi

  local current_sha
  current_sha="$(git rev-parse HEAD)"

  if [ "$current_sha" != "$target_sha" ]; then
    warn "Submodule is at $current_sha, expected $target_sha (${LEROBOT_TAG}). Checking out tag..."
    git -c advice.detachedHead=false checkout "refs/tags/${LEROBOT_TAG}"
  else
    log "Submodule is at ${LEROBOT_TAG} ($current_sha)"
  fi

  popd >/dev/null
}

ensure_submodule

# ---------------------------------------------------------------------------
# Step 2: Conda env
# ---------------------------------------------------------------------------
ensure_conda() {
  if [ ! -f "$CONDA_ROOT/etc/profile.d/conda.sh" ]; then
    fatal "Conda not found at $CONDA_ROOT. Set CONDA_ROOT or install miniconda first."
  fi
  # shellcheck disable=SC1091
  source "$CONDA_ROOT/etc/profile.d/conda.sh"
}

ensure_env() {
  ensure_conda
  if conda env list | awk '{print $1}' | grep -Fxq "$CONDA_ENV_NAME"; then
    log "Conda env '$CONDA_ENV_NAME' already exists — reusing"
  else
    log "Creating conda env '$CONDA_ENV_NAME' (python=$PYTHON_VERSION)"
    conda create -y -n "$CONDA_ENV_NAME" "python=$PYTHON_VERSION"
  fi
  conda activate "$CONDA_ENV_NAME"

  local py_ver
  py_ver="$(python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
  if [ "$py_ver" != "$PYTHON_VERSION" ]; then
    warn "Env python is $py_ver, expected $PYTHON_VERSION"
  fi
}

ensure_env

# ---------------------------------------------------------------------------
# Step 3: Install CPU torch (before lerobot, so pip re-uses it)
# ---------------------------------------------------------------------------
install_torch() {
  if python -c "import torch, torchvision" >/dev/null 2>&1; then
    local tver
    tver="$(python -c 'import torch; print(torch.__version__)')"
    log "torch already installed ($tver) — skipping"
    return
  fi
  log "Installing CPU torch + torchvision from $TORCH_INDEX_URL"
  pip install --index-url "$TORCH_INDEX_URL" "torch>=2.2.1,<2.11.0" "torchvision>=0.21.0,<0.26.0"
}

install_torch

# ---------------------------------------------------------------------------
# Step 4: Install lerobot editable from the submodule
# ---------------------------------------------------------------------------
install_lerobot() {
  local sm_dir="$REPO_ROOT/$SUBMODULE_PATH"
  # SO101 uses Feetech STS3215 servos → needs the feetech-servo-sdk extra
  # (imported as `scservo_sdk` in lerobot/motors/feetech/feetech.py).
  # Without this extra, calibrate/teleop crash with ModuleNotFoundError.
  log "Installing lerobot[feetech] (editable) from $sm_dir"
  pip install -e "${sm_dir}[feetech]"
}

install_lerobot

# ---------------------------------------------------------------------------
# Step 5: OpenCV with a GUI backend
# ---------------------------------------------------------------------------
# lerobot declares opencv-python-headless as a core dependency, so a fresh
# install ends up with a cv2 that has NO imshow/namedWindow. check_cameras.py
# (and any live preview) then falls back to saving JPEGs only.
# We want a window-capable build for interactive testing, so swap it here.
# Idempotent: only acts when the installed cv2 reports GUI: NONE.
ensure_opencv_gui() {
  if ! python -c "import cv2" >/dev/null 2>&1; then
    warn "cv2 not importable yet — skipping OpenCV GUI step"
    return
  fi

  # GUI: NONE  → headless build; GUI: QT5/GTK/...
  local gui
  gui="$(python -c 'import cv2; print(next((l.strip() for l in cv2.getBuildInformation().splitlines() if "GUI:" in l), ""))' 2>/dev/null || true)"

  if [ -n "$gui" ] && [ "${gui#GUI: NONE}" = "$gui" ]; then
    log "cv2 GUI backend present ($gui) — leaving OpenCV as-is"
    return
  fi

  warn "cv2 is headless (GUI: NONE) — swapping to opencv-python (GUI build)..."
  pip uninstall -y opencv-python-headless opencv-python >/dev/null 2>&1 || true
  # Keep lerobot working: it imports `cv2` and uses `cv2.VideoCapture`, which
  # both builds provide. We pin <6.0 to stay within the API surface lerobot
  # was developed against (headless pins were <5.0; the GUI wheel tracks 5.x).
  local ver=">=4.5,<6.0"
  if [ -n "${OPENCV_GUI_VERSION:-}" ]; then
    ver="$OPENCV_GUI_VERSION"
  fi
  pip install "opencv-python$ver"
  python -c 'import cv2; print(f"[install] active cv2 = {cv2.__version__}")'
}

ensure_opencv_gui

# ---------------------------------------------------------------------------
# Step 6: dialout group hint (warn only, non-fatal)
# ---------------------------------------------------------------------------
check_dialout() {
  if id -nG "$USER" | tr ' ' '\n' | grep -qx dialout; then
    log "User '$USER' is in the 'dialout' group — serial ports accessible."
    return
  fi
  warn "User '$USER' is NOT in the 'dialout' group."
  warn "Without it, /dev/ttyACM* require 'sudo chmod 666' after every reboot."
  warn "One-time permanent fix (then log out & back in):"
  warn "    sudo usermod -aG dialout \$USER"
}

check_dialout

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
log "Environment ready. Activate with:"
echo
echo "    source $CONDA_ROOT/etc/profile.d/conda.sh && conda activate $CONDA_ENV_NAME"
echo
log "Quick check:"
echo "    lerobot-find-port"
