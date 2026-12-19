# 本机 3D 高斯重建 — 安装包

本目录存放 Windows 部署机所需离线安装包（体积较大，**已用 Git LFS 跟踪**）。

| 文件 | 大小约 | 用途 |
|------|--------|------|
| `colmap-x64-windows-nocuda.zip` | 115 MB | COLMAP SfM（无 CUDA，CPU 提特征；适合 1050 Ti） |
| `brush-app-x86_64-pc-windows-msvc.zip` | 151 MB | Brush 训练/导出 PLY（含 `brush_app.exe`） |
| `ffmpeg-release-essentials-bin.zip` | 70 MB | ffmpeg / ffprobe 抽帧（本仓库从本机 essentials 打包） |

> 若 `git clone` 后 zip 只有几百字节，说明未拉 LFS：执行 `git lfs install` 后 `git lfs pull`。

## 官方下载（备份）

- COLMAP：https://github.com/colmap/colmap/releases （选 `colmap-x64-windows-nocuda.zip`）
- Brush：https://github.com/ArthurBrussee/brush/releases （选 `brush-app-x86_64-pc-windows-msvc.zip`）
- ffmpeg：https://www.gyan.dev/ffmpeg/builds/ （`ffmpeg-release-essentials.zip`）

完整安装与配置步骤见：[doc/3D高斯重建-1050Ti.md](../../doc/3D高斯重建-1050Ti.md)
