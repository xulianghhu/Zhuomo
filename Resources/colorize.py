"""Offline inference for Faridzar/manga-colorization-v2-onnx, fp16 export."""
import errno
import hashlib
import sys
from pathlib import Path

try:
    import numpy as np
    import onnxruntime as ort
    from PIL import Image
except ImportError:
    sys.exit(11)

def local_io(operation):
    try:
        return operation()
    except OSError as error:
        if error.errno in (errno.EAGAIN, errno.EBUSY, errno.EINTR, errno.ETXTBSY):
            sys.exit(75)
        raise


model = Path(sys.argv[1])
if model.stat().st_size != 61650260:
    sys.exit(12)
weights = local_io(model.read_bytes)
if hashlib.sha256(weights).hexdigest() != "39660d0047ea6f1a0ddee6aa89054997f95ea566f4d56ff762f66dbcf1a1a7ef":
    sys.exit(12)
options = ort.SessionOptions()
options.intra_op_num_threads = 4
session = ort.InferenceSession(weights, options, providers=["CPUExecutionProvider"])
gray = local_io(lambda: Image.open("source.png").convert("L"))
scale = min(1, 832 / max(gray.size))
w, h = (max(128, round(n * scale / 32) * 32) for n in gray.size)
# Channel 0 is the scan; the other four channels are empty RGB hints and mask.
tensor = np.zeros((1, 5, h, w), np.float32)
tensor[0, 0] = np.asarray(gray.resize((w, h), Image.Resampling.LANCZOS), np.float32) / 255
rgb = session.run(["rgb"], {"input": tensor})[0][0].transpose(1, 2, 0)
if not np.isfinite(rgb).all():
    sys.exit(13)
prediction = Image.fromarray(np.clip(rgb * 255, 0, 255).astype("uint8"))
# Use neural chroma at original resolution without redrawing text or ink.
prediction = prediction.resize(gray.size, Image.Resampling.BICUBIC)
result = Image.new("RGB", gray.size)
for top in range(0, gray.height, 256):
    box = (0, top, gray.width, min(top + 256, gray.height))
    color = np.asarray(prediction.crop(box), np.float32)
    ink = np.asarray(gray.crop(box), np.float32)[:, :, None]
    color -= color.max(axis=2, keepdims=True)
    out = ink + color * np.clip((ink - 45) / 130, 0, 1)
    result.paste(Image.fromarray(np.clip(out, 0, 255).astype("uint8")), box)
local_io(lambda: result.save("result.png"))
