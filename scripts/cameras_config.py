#!/usr/bin/env python
"""
相机配置加载器 —— lerobot_data_collect 里所有用相机的脚本共用的入口。

它只办三件事：
  1. 读取 config/cameras.json,并校验必填字段 / 稳定路径是否存在。
  2. 把配置翻译成 lerobot record 能直接用的 --robot.cameras CLI 参数字符串。
  3. 供 check_cameras.py 等脚本 import,拿到统一的命名空间(相机名、尺寸、布局)。

字段名与 lerobot 的 OpenCVCameraConfig 一一对应:
  type, index_or_path, width, height, fps, fourcc, rotation
这样配置里没有一处是为脚本私造的,一份 JSON 同时喂给 check 和 record。
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path

# 配置文件固定放仓库根目录下的 config/ 里。路径对 CWD 不敏感:
# 用 __file__ 定位脚本所在目录,再上溯到仓库根。
SCRIPT_DIR = Path(__file__).resolve().parent
CONFIG_PATH = SCRIPT_DIR.parent / "config" / "cameras.json"


@dataclass
class CameraConfig:
    name: str
    type: str
    index_or_path: str
    width: int
    height: int
    fps: int
    fourcc: str | None = None
    rotation: int = 0


def load_config(path: Path | str = CONFIG_PATH) -> dict:
    """读取并基础校验 cameras.json。返回原始 dict。"""
    p = Path(path)
    if not p.is_file():
        raise FileNotFoundError(
            f"找不到配置文件 {p}。请检查路径,或确认仓库里有 config/cameras.json。"
        )
    with open(p, encoding="utf-8") as f:
        cfg = json.load(f)

    cameras = cfg.get("cameras")
    if not cameras or not isinstance(cameras, dict):
        raise ValueError(f"{p} 里缺少非空的 'cameras' 字典。")

    fps = cfg.get("fps")
    for name, cam in cameras.items():
        if not isinstance(cam, dict):
            raise ValueError(f"相机条目 {name} 必须是对象。")
        cam.setdefault("type", "opencv")
        cam.setdefault("fps", fps)
        cam.setdefault("rotation", 0)

    return cfg


def parse_cameras(cfg: dict | None = None) -> dict[str, CameraConfig]:
    """把 config dict 解析成 {name: CameraConfig} 结构体。"""
    if cfg is None:
        cfg = load_config()
    cams = {}
    for name, raw in cfg["cameras"].items():
        cams[name] = CameraConfig(
            name=name,
            type=raw["type"],
            index_or_path=raw["index_or_path"],
            width=raw["width"],
            height=raw["height"],
            fps=raw["fps"],
            fourcc=raw.get("fourcc"),
            rotation=raw["rotation"],
        )
    return cams


def _cli_value(raw: dict) -> str:
    """把单路相机的 dict 序列化成 draccus 的 {type: ..., key: val} 字符串片段。

    example 里四字字符串(如 MJPG)在 draccus 里是合法裸值,不需要引号;
    但路径 /dev/... 含斜杠,会被 draccus 当作字面量,必须加引号。
    所以这里只对字符串值加引号,数字保持裸值。
    """
    parts = []
    for key, val in raw.items():
        if key == "note":
            continue  # 注释字段不进 CLI
        if isinstance(val, bool):
            parts.append(f"{key}: {str(val).lower()}")
        elif isinstance(val, (int, float)):
            parts.append(f"{key}: {val}")
        elif isinstance(val, str):
            # 四字 FOURCC 已经是合法标识符;路径/其它字符串加引号
            if val.isalnum() and len(val) <= 4:
                parts.append(f"{key}: {val}")
            else:
                parts.append(f"{key}: \"{val}\"")
        else:
            parts.append(f"{key}: {val}")
    return "{" + ", ".join(parts) + "}"


def build_record_cameras_arg(cfg: dict | None = None) -> str:
    """生成 record 的 --robot.cameras 参数值(整个 dict 字符串)。"""
    if cfg is None:
        cfg = load_config()
    inner = ", ".join(f"{name}: {_cli_value(raw)}" for name, raw in cfg["cameras"].items())
    return "{" + inner + "}"


def validate_devices(rtn: bool = True):
    """校验每个 index_or_path 稳定路径当前是否存在。

    exists 时返回 None,否则返回缺失路径列表。rtn=True 返回,rtn=False 抛出。
    """
    cfg = load_config()
    missing = []
    for name, cam in parse_cameras(cfg).items():
        p = cam.index_or_path
        if not p.startswith("/dev/"):
            continue  # 非设备路径(整数索引/视频文件)跳过
        if not os.path.exists(p):
            missing.append((name, p))
    if rtn:
        return missing
    if missing:
        raise FileNotFoundError("以下相机设备路径不存在:\n" + "\n".join(f"  {n}: {p}" for n, p in missing))


def main():
    import argparse
    import sys

    ap = argparse.ArgumentParser(description="读取 / 校验 / 生成相机配置,供脚本与 record 复用。")
    ap.add_argument("--config", default=str(CONFIG_PATH), help="cameras.json 路径(默认仓库内 config/cameras.json)")
    ap.add_argument("--show", action="store_true", help="打印解析后的配置")
    ap.add_argument("--record-cmd", action="store_true", help="打印可直接传给 record 的 --robot.cameras 参数")
    ap.add_argument("--validate", action="store_true", help="校验设备路径是否存在")
    args = ap.parse_args()

    cfg = load_config(args.config)
    cams = parse_cameras(cfg)

    if args.validate:
        missing = validate_devices(args.config)
        if missing:
            for name, p in missing:
                print(f"缺失: {name} -> {p}", file=sys.stderr)
            sys.exit(1)
        print("校验通过:所有 /dev/ 设备路径均存在。")
        return

    if args.show:
        fps = cfg.get("fps")
        print(f"布局: {cfg['layout']['arrange']}  (全局 fps: {fps})")
        for name, c in cams.items():
            extra = f", fourcc={c.fourcc}" if c.fourcc else ""
            print(f"  {name:20s} {c.width}x{c.height}@{c.fps}{extra}  {c.index_or_path}")

    if args.record_cmd:
        print(build_record_cameras_arg(cfg))


if __name__ == "__main__":
    main()
