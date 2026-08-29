# lerobot_data_collect

基于 [lerobot](https://github.com/huggingface/lerobot) `v0.4.4` 的数据采集工程。仓库只做**遥操作 + 数据采集**，训练与推理放到其他环境。

## 目录结构

```
lerobot_data_collect/
├── scripts/
│   └── install.sh          # 一键环境安装脚本
└── third_party/
    └── lerobot/            # git submodule,固定到 lerobot v0.4.4
```

## scripts/install.sh

一键把 submodule 拉到指定版本、创建 conda 环境、装好 CPU torch 和 lerobot(editable)。**幂等**,重复跑不会重装。

### 什么时候用

- **第一次 clone 仓库后**:submodule 目录是空的,需要跑一次拉源码 + 建环境
- **切换 `LEROBOT_TAG` 后**:让脚本把 submodule 重新 checkout 到新 tag
- **误删了 conda 环境**:重新跑一次会自动重建

不需要每次进项目都跑,装完一次就够了。日常只需要 `conda activate lerobot_collect`。

### 用法

```bash
bash scripts/install.sh
```

顶部所有配置项都可以用环境变量覆盖:

| 变量 | 默认值 | 说明 |
|---|---|---|
| `LEROBOT_TAG` | `v0.4.4` | submodule 要 checkout 的 tag |
| `SUBMODULE_PATH` | `third_party/lerobot` | submodule 在仓库里的路径 |
| `CONDA_ENV_NAME` | `lerobot_collect` | conda 环境名 |
| `PYTHON_VERSION` | `3.10` | 环境 Python 版本 |
| `CONDA_ROOT` | `$HOME/workspace/miniconda3` | conda 安装根目录 |
| `TORCH_INDEX_URL` | `https://download.pytorch.org/whl/cpu` | torch wheel 源,采集不需要 CUDA |

示例:

```bash
CONDA_ENV_NAME=my_env LEROBOT_TAG=v0.4.4 bash scripts/install.sh
```

### 脚本做了什么

1. **Submodule 检查**:`third_party/lerobot/.git` 不存在就 `git submodule update --init --recursive`;已初始化则 `git fetch --tags` 并把 HEAD 对齐到 `LEROBOT_TAG`
2. **Conda 环境**:同名 env 已存在就复用,否则用指定 Python 版本创建
3. **CPU torch**:采集/遥操不需要 GPU,从 pytorch CPU wheel 源装
4. **lerobot editable**:`pip install -e third_party/lerobot`

装完后终端会打印激活命令和一条 `lerobot-find-port` 快速验证指令。

## 后续步骤

环境就绪后,采集流程大致是:

1. `lerobot-find-port` — 识别两条 SO101 臂各自对应哪个 `/dev/ttyACM*`
2. `lerobot-calibrate` — 分别标定 follower / leader
3. `lerobot-teleoperate` — 遥操作跑通
4. `lerobot-record` — 采集数据集
