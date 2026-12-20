# splat-worker（Windows + GTX 1050 Ti）

本机 3D 高斯重建 Worker。相册后端通过 `run_pipeline.ps1` 启动；也可用 `01`/`02` bat 手工调试。

- 完整说明（下载/解压路径/配置）：[doc/3D高斯重建-1050Ti.md](../doc/3D高斯重建-1050Ti.md)  
- 离线安装包（Git LFS）：[tools/3dgs-packages/](../tools/3dgs-packages/)

## 后端调用入口

`run_pipeline.ps1`（由 `album.splat.pipeline-script` 配置绝对路径）

### 主要参数

| 参数 | 说明 |
|------|------|
| `-Quality` | `fast` / `balanced` / `fine` |
| `-InputType` | `auto` / `perspective` / `pano`（约 2:1 ERP 全景会展开六面） |
| `-ExtraVideos` | 附加视频路径，用 `\|` 分隔（多段/补拍合并） |
| `-BrushRetry` | Brush 失败后降点重试次数，默认 1 |
| `-AutoAdapt` | `1/0`，按显卡自动填帧数/分辨率/splat 上限 |

## 手工调试

```bat
copy config.example.bat config.local.bat
notepad config.local.bat
01_extract_frames.bat
02_run_colmap.bat
```

然后按 `03_hint_brush.txt` 用 Brush GUI，或配置好 brush 后直接跑 `run_pipeline.ps1`。
