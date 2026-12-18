# CLIP 权重（不入库）

`ViT-B-32.pt`（约 338MB）超过 GitHub 单文件 100MB 限制，**不随仓库推送**。需要时请自行下载到本目录。

## 下载

- 模型：OpenAI CLIP **ViT-B/32**
- 官方直链：

```text
https://openaipublic.azureedge.net/clip/models/40d365715913c9da98579312b702a82c18be219cc2a73407c4526f58eba950af/ViT-B-32.pt
```

- 来源仓库：[openai/CLIP](https://github.com/openai/CLIP)
- 期望文件名 / 路径：`weights/clip/ViT-B-32.pt`
- SHA256（URL 路径中的哈希）：`40d365715913c9da98579312b702a82c18be219cc2a73407c4526f58eba950af`

### 命令行示例

```bash
# 在仓库根目录执行
mkdir -p weights/clip
curl -L -o weights/clip/ViT-B-32.pt \
  "https://openaipublic.azureedge.net/clip/models/40d365715913c9da98579312b702a82c18be219cc2a73407c4526f58eba950af/ViT-B-32.pt"
```

Windows PowerShell：

```powershell
New-Item -ItemType Directory -Force -Path weights\clip | Out-Null
Invoke-WebRequest -Uri "https://openaipublic.azureedge.net/clip/models/40d365715913c9da98579312b702a82c18be219cc2a73407c4526f58eba950af/ViT-B-32.pt" -OutFile "weights\clip\ViT-B-32.pt"
```

也可通过 `pip install git+https://github.com/openai/CLIP.git` 后由 `clip.load("ViT-B/32")` 自动缓存到 `~/.cache/clip`；若代码约定读本目录，请把文件拷到 `weights/clip/ViT-B-32.pt`。
