# 相机配置（单一事实来源）

`cameras.json` 是整套采集流程里所有相机参数的**唯一**出处。`check_cameras.py`、
以后的 `record.sh`、以及训练文档里提到的相机配置，一律从这里读，不许各自硬编码。

## 文件结构

```jsonc
{
  "layout": { ... },            // 只描述 check_cameras 的拼图布局，不传给 lerobot
  "fps": 30,                    // 全局兜底 fps；单路没写 fps 时用它
  "cameras": {
    "base_0_rgb":      { "type": "opencv", "index_or_path": "/dev/v4l/by-id/...", "width": 1280, "height": 720, "fps": 30, "fourcc": "MJPG", "rotation": 0 },
    "left_wrist_0_rgb":{ ... },
    "right_wrist_0_rgb":{ ... }
  }
}
```

每路相机的字段名与 lerobot 的 [`OpenCVCameraConfig`](../../third_party/lerobot/src/lerobot/cameras/opencv/configuration_opencv.py) 一一对应：
`type / index_or_path / width / height / fps / fourcc / rotation`。

- `index_or_path` 用 **`/dev/v4l/by-*` 稳定路径**，不要用 `/dev/videoN` —— 后者在重启后可能漂移。
  用 `v4l2-ctl --list-devices` 或 `ls /dev/v4l/by-id/` 重新确认。
- `fourcc` 设成 `"MJPG"` 能撑起帧率（带宽更高）。
- `rotation`：相机固定装反时改成 `180`；`90` / `-90` 用于竖装（值见 `Cv2Rotation`）。

## 当前三路（pi0.5 采集）

| 槽位 | 设备 | 分辨率 | 路径类型 |
|---|---|---|---|
| `base_0_rgb` | Femto Bolt（头部/世界） | 1280×720@30 | by-id |
| `left_wrist_0_rgb` | Gemini 335（左腕） | 640×480@30 | **by-path**（彩色流不在 by-id 里） |
| `right_wrist_0_rgb` | DSJ-2062-309（右腕） | 640×480@30 | by-id |

> `left_wrist_0_rgb` 用 by-path 的原因：Orbbec 深度相机在 UVC 模式下暴露多个
> `/dev/video*` 节点，Gemini 335 的彩色流不在 by-id 的映射里（by-id 只覆盖深度/灰度/Bayer 节点），
> 必须用 by-path 的 `1.4-video-index0`。这是排查过才定下来的，别改成 `/dev/videoN`。

## 怎么用

```bash
# 查看/校验配置
python scripts/cameras_config.py --show              # 解析后的相机清单
python scripts/cameras_config.py --validate          # 校验 /dev 设备路径当前是否存在
python scripts/cameras_config.py --record-cmd        # 生成 record 用的 --robot.cameras 参数字符串

# 测试三路拼接（读 config，不再硬编码）
python scripts/check_cameras.py --frames 30 --save   # headless 跑 30 帧并存 camera_overview.jpg
```

## 生成 record 参数

`--record-cmd` 输出的字符串可直接作为 record 的 `--robot.cameras` 参数。它已被
draccus 实测能正确反序列化成 `OpenCVCameraConfig`，所以 record 会用它，而非脚本里另写一份。

```bash
CAM=$(python scripts/cameras_config.py --record-cmd)
lerobot-record ... --robot.cameras="$CAM"
```
