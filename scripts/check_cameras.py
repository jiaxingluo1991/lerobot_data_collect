#!/usr/bin/env python
"""
多相机拼接测试。

验证 pi0.5 采集配置的三路相机能否同时读帧并拼接显示。
相机与布局参数一律从 config/cameras.json 读取（见 scripts/cameras_config.py），
这个脚本本身不再硬编码任何相机路径或分辨率。

画布布局(来自 config/cameras.json 的 layout)：
  +---------------------------+
  |        base_0_rgb         |  1280x720
  |    (Femto Bolt, 1280)     |
  +------------+--------------+
  | left_wrist |  right_wrist |  640x480 x2 并排
  |  (Gemini)  |    (DSJ)     |
  +------------+--------------+
  总画布 = 1280 x 1200

用法：
  python scripts/check_cameras.py            # 实时显示，按 q 退出
  python scripts/check_cameras.py --save     # 同时每 5 秒把拼接图存到 ./camera_overview.jpg
  python scripts/check_cameras.py --frames 30  # 只跑 30 帧后自动退出（无显示环境时用）
"""

import argparse
import sys
import time
from pathlib import Path

import cv2
import numpy as np

# 让本脚本无论从哪个目录被调用，都能 import 同在 scripts/ 下的 cameras_config。
sys.path.insert(0, str(Path(__file__).resolve().parent))
from cameras_config import load_config, parse_cameras

# ---------------------------------------------------------------------------
# 从 config/cameras.json 加载相机 + 布局
# ---------------------------------------------------------------------------
CFG = load_config()
CAMS = parse_cameras(CFG)

# 画布布局：base 顶排整行，两个 wrist 底排并排。尺寸从配置推导，不写死。
TOP_NAME, BOT_LEFT_NAME, BOT_RIGHT_NAME = "base_0_rgb", "left_wrist_0_rgb", "right_wrist_0_rgb"
TOP_W = CAMS[TOP_NAME].width      # 1280
TOP_H = CAMS[TOP_NAME].height     # 720
BOT_W = CAMS[BOT_LEFT_NAME].width   # 640
BOT_H = CAMS[BOT_LEFT_NAME].height  # 480
CANVAS_W = TOP_W                  # 1280
CANVAS_H = TOP_H + BOT_H          # 1200


def _cam_dict(c: "CameraConfig"):
    """CameraConfig -> open_camera 期望的 dict。"""
    return {
        "path": c.index_or_path,
        "width": c.width,
        "height": c.height,
        "fps": c.fps,
        "fourcc": c.fourcc,
    }


def open_camera(cfg):
    """打开一路相机，优先 MJPG，失败退化为 YUYV/默认。"""
    cap = cv2.VideoCapture(cfg["path"], cv2.CAP_V4L2)
    if not cap.isOpened():
        return None
    # 先强制 MJPG（带宽高，能撑起帧率）；写不进去就回退。
    if cfg.get("fourcc"):
        cap.set(cv2.CAP_PROP_FOURCC, cv2.VideoWriter_fourcc(*cfg["fourcc"]))
    cap.set(cv2.CAP_PROP_FRAME_WIDTH, cfg["width"])
    cap.set(cv2.CAP_PROP_FRAME_HEIGHT, cfg["height"])
    cap.set(cv2.CAP_PROP_FPS, cfg["fps"])
    return cap


def read_frame(cap, cfg, retries=5):
    """读一帧，失败跳过重试。返回 None 表示连续 retries 次都失败。"""
    for _ in range(retries):
        try:
            ok, frame = cap.read()
        except cv2.error:
            ok, frame = False, None
        if ok and frame is not None and frame.size > 0:
            # 统一到目标尺寸（V4L2 有时会返回比请求小的分辨率）
            if frame.shape[1] != cfg["width"] or frame.shape[0] != cfg["height"]:
                frame = cv2.resize(frame, (cfg["width"], cfg["height"]))
            return frame
        # 坏的/空的帧，跳过去读下一帧
    return None


def placeholder(w, h, label, color):
    """某路失败时的占位块。"""
    img = np.full((h, w, 3), color, dtype=np.uint8)
    cv2.putText(img, label, (10, h // 2), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (255, 255, 255), 2)
    return img


def build_canvas(frames):
    """frames: dict[name->frame]。组装成 1280x1200 画布。"""
    canvas = np.zeros((CANVAS_H, CANVAS_W, 3), dtype=np.uint8)

    base = frames.get(TOP_NAME)
    left = frames.get(BOT_LEFT_NAME)
    right = frames.get(BOT_RIGHT_NAME)

    # 顶部整行 base
    if base is not None:
        canvas[0:TOP_H, 0:TOP_W] = base
    else:
        canvas[0:TOP_H, 0:TOP_W] = placeholder(TOP_W, TOP_H, f"{TOP_NAME} FAIL", (0, 0, 128))

    # 底排两个 wrist
    if left is not None:
        canvas[TOP_H:CANVAS_H, 0:BOT_W] = left
    else:
        canvas[TOP_H:CANVAS_H, 0:BOT_W] = placeholder(BOT_W, BOT_H, f"{BOT_LEFT_NAME} FAIL", (0, 0, 128))
    if right is not None:
        canvas[TOP_H:CANVAS_H, BOT_W:CANVAS_W] = right
    else:
        canvas[TOP_H:CANVAS_H, BOT_W:CANVAS_W] = placeholder(BOT_W, BOT_H, f"{BOT_RIGHT_NAME} FAIL", (0, 0, 128))

    # 分区描边 + 标签，便于看清边界
    cv2.line(canvas, (0, TOP_H), (CANVAS_W, TOP_H), (0, 255, 0), 2)
    cv2.line(canvas, (BOT_W, TOP_H), (BOT_W, CANVAS_H), (0, 255, 0), 2)
    cv2.putText(canvas, f"{TOP_NAME} {TOP_W}x{TOP_H}", (10, 25), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (0, 255, 0), 2)
    cv2.putText(canvas, f"{BOT_LEFT_NAME} {BOT_W}x{BOT_H}", (10, TOP_H + 25), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (0, 255, 0), 2)
    cv2.putText(canvas, f"{BOT_RIGHT_NAME} {BOT_W}x{BOT_H}", (BOT_W + 10, TOP_H + 25), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (0, 255, 0), 2)

    return canvas


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--save", action="store_true", help="每 5 秒存一帧拼接图到 camera_overview.jpg")
    ap.add_argument("--frames", type=int, default=0, help="跑 N 帧后自动退出（0=无限，用 q 退出）")
    args = ap.parse_args()

    caps = {}
    for name, cam in CAMS.items():
        cfg = _cam_dict(cam)
        cap = open_camera(cfg)
        if cap is None:
            print(f"[!] {name} ({cfg['path']}) 打开失败")
            continue
        actual = (int(cap.get(cv2.CAP_PROP_FRAME_WIDTH)), int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT)))
        fourcc = int(cap.get(cv2.CAP_PROP_FOURCC))
        fcc_str = "".join([chr((fourcc >> 8 * i) & 0xFF) for i in range(4)]) if fourcc else "?"
        print(f"[o] {name} opened: {cfg['path']}")
        print(f"    请求 {cfg['width']}x{cfg['height']}@{cfg['fps']}fps | 实际 {actual[0]}x{actual[1]} | fourcc={fcc_str}")
        caps[name] = cap

    if not caps:
        print("没有任何相机能打开。")
        sys.exit(1)

    # 测试显示后端（无 GUI 的环境，cv2.imshow 会抛错）
    display_ok = True
    try:
        cv2.namedWindow("camera overview", cv2.WINDOW_NORMAL)
    except cv2.error:
        print("[!] 无显示窗口（headless 环境），改为保存图片。")
        display_ok = False

    frame_i = 0
    last_save = time.time()
    canvas = None
    try:
        while True:
            frames = {}
            for name, cam in CAMS.items():
                cap = caps.get(name)
                if cap is None:
                    frames[name] = None
                else:
                    frames[name] = read_frame(cap, _cam_dict(cam))

            canvas = build_canvas(frames)
            frame_i += 1

            if display_ok:
                cv2.imshow("camera overview", canvas)
                key = cv2.waitKey(1) & 0xFF
                if key == ord("q"):
                    break

            if args.save and (time.time() - last_save >= 5.0):
                cv2.imwrite("camera_overview.jpg", canvas)
                print(f"[save] frame {frame_i} -> camera_overview.jpg")
                last_save = time.time()

            if args.frames and frame_i >= args.frames:
                break

    except KeyboardInterrupt:
        print("\n[!] 用户中断。")

    finally:
        if display_ok:
            cv2.destroyAllWindows()
        for cap in caps.values():
            if cap is not None:
                cap.release()
        print(f"共读取 {frame_i} 帧。")

    # 无显示环境时，至少存一帧供人查看
    if not display_ok and canvas is not None:
        cv2.imwrite("camera_overview.jpg", canvas)
        print("[save] 无显示环境，拼接图已存到 camera_overview.jpg")


if __name__ == "__main__":
    main()
