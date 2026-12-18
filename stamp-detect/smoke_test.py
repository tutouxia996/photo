import json
import urllib.request
from pathlib import Path

samples = [
    ("black", Path(r"C:\Users\guoxinpeng\.cursor\projects\d-work\assets\88cc5422e81f311aed23d49385e9b61e-c3f512bb-3954-46cb-b400-bd334cef0c1b.jpg")),
    ("gray", Path(r"C:\Users\guoxinpeng\.cursor\projects\d-work\assets\7ddbf72d26c1a168b141bbeb5dece101-64e201e8-a67d-4405-b5e9-87fba48a999a.jpg")),
    ("cat", Path(r"C:\Users\guoxinpeng\.cursor\projects\d-work\assets\667102d92f26aa64f93061bd132b7cdf-d03b7251-3461-4730-967f-520a9b9d48c7.jpg")),
]


def detect(path: Path):
    boundary = "----Bound"
    data = path.read_bytes()
    body = b""
    body += f"--{boundary}\r\n".encode()
    body += f'Content-Disposition: form-data; name="file"; filename="{path.name}"\r\n'.encode()
    body += b"Content-Type: image/jpeg\r\n\r\n"
    body += data + b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    req = urllib.request.Request("http://127.0.0.1:8091/detect", data=body, method="POST")
    req.add_header("Content-Type", f"multipart/form-data; boundary={boundary}")
    with urllib.request.urlopen(req, timeout=180) as resp:
        return json.loads(resp.read().decode())


if __name__ == "__main__":
    for name, p in samples:
        r = detect(p)
        regs = r.get("regions", [])
        print(name, "engine=", r.get("engine"), "n=", len(regs), "size=", r.get("width"), r.get("height"))
        for i, x in enumerate(regs):
            print(
                " ",
                i,
                "score",
                round(x["score"], 3),
                "ang",
                round(x["angleDeg"], 2),
                "box",
                [round(v) for v in [x["x1"], x["y1"], x["x2"], x["y2"]]],
            )
