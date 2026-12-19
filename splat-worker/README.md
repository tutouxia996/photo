# splat-worker（Windows + GTX 1050 Ti）

本机 3D 高斯重建 Worker。相册后端通过 `run_pipeline.ps1` 启动；也可用 `01`/`02` bat 手工调试。

- 完整说明（下载/解压路径/配置）：[doc/3D高斯重建-1050Ti.md](../doc/3D高斯重建-1050Ti.md)  
- 离线安装包（Git LFS）：[tools/3dgs-packages/](../tools/3dgs-packages/)

## 后端调用入口

`run_pipeline.ps1`（由 `album.splat.pipeline-script` 配置绝对路径）

## 手工调试

```bat
copy config.example.bat config.local.bat
notepad config.local.bat
01_extract_frames.bat
02_run_colmap.bat
```

然后按 `03_hint_brush.txt` 用 Brush GUI，或配置好 brush 后直接跑 `run_pipeline.ps1`。
