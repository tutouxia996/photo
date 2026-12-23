# 长街景模式（VGGT-Long++）

与传统 `run_pipeline.ps1`（COLMAP + Brush）**完全独立**。前端选择「长街景」时才会调用本管线。

## 显卡要求

官方默认开 `activation_checkpoint` + `head_checkpoint` 时峰值约 **5.08 GiB**。

| 显卡 | 长街景 |
|------|--------|
| RTX 4060 8GB | **可以**（会慢一些） |
| GTX 1050 Ti 4GB | **不可用**（前端会禁用选项并提示） |

后端用 `nvidia-smi` 检测显存，默认门槛 `album.splat.street-min-vram-mb: 6144`（6GB）。相册默认使用 `configs/album_4060_8g.yaml`（更低分辨率 / 更小 chunk / LoRA rank 32），优先保证不 OOM。

建议（满足门槛时）：

- 先用「快速」档试短片段
- 关闭其它占显存程序
- 需 **CUDA 版 PyTorch**（与机器 CUDA 驱动匹配）

## 安装（一次性）

```bash
git clone https://github.com/ruixu15/vggt-long-plus-plus.git D:/tools/vggt-long-plus-plus
cd D:/tools/vggt-long-plus-plus
conda create -n vggt-long-plus-plus python=3.12 -y
conda activate vggt-long-plus-plus
pip install -r requirements.txt
# 按仓库说明安装 CUDA 版 torch
bash scripts/download_weights.sh
```

Windows 若无 bash，可按仓库 scripts 内容手动下载 π³ / SALAD 权重到 `weights/`。

在 `application-local.yml` 中：

```yaml
album.splat.streetPipelineScript: D:/work/学习/相册网站/splat-worker/run_pipeline_street.ps1
album.splat.vggtRoot: D:/tools/vggt-long-plus-plus
album.splat.vggtPython: C:/Users/<you>/miniconda3/envs/vggt-long-plus-plus/python.exe
```

重启后端后，在 3D 弹窗选「长街景（向前走）」即可。

## 输出

- `final_map.ply`（VGGT 彩色点云）→ 转为相册 viewer 可加载的高斯兼容 `point_cloud.ply`
- **不是** 完整 3DGS 训练结果；适合浏览街景几何，观感与传统 Brush 不同
