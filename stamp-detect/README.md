# stamp-detect

邮票检测推理服务（FastAPI + YOLO-World + OpenCV 后处理）。

## 启动

```bash
cd stamp-detect
python -m venv .venv
# Windows
.venv\Scripts\activate
pip install -r requirements.txt
uvicorn main:app --host 0.0.0.0 --port 8091
```

YOLO-World 权重首次推理时自动下载（需可访问 GitHub）。若下载失败（如 SSL），服务仍可用内置 OpenCV 经典分割回退。

可选：将 `yolov8s-world.pt` 放到当前工作目录后即可启用模型路径。

### CLIP 权重（可选，不入库）

`weights/clip/ViT-B-32.pt` 约 338MB，超过 GitHub 单文件限制，**仓库内不包含该文件**。需要时请按 [weights/clip/README.md](../weights/clip/README.md) 自行下载到对应路径。

## 接口

`POST /detect` multipart 字段 `file`

返回：

```json
{
  "width": 960,
  "height": 960,
  "engine": "yolo-world",
  "regions": [
    { "x1": 10, "y1": 20, "x2": 200, "y2": 280, "score": 0.82, "angleDeg": -2.5 }
  ]
}
```

`angleDeg` 为顶边倾角（OpenCV 图像坐标，逆时针为正）；前端 canvas 旋转取负值。

## 健康检查

`GET /health`
