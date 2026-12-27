"""w600k_r50.onnx → Core ML (float16), сверка с ONNX на настоящих кропах."""
import numpy as np, torch, onnx, coremltools as ct, onnxruntime as ort
from onnx2torch import convert
m = onnx.load("dl/buffalo/w600k_r50.onnx"); net = convert(m).eval()
class N(torch.nn.Module):
    def __init__(s, n): super().__init__(); s.n = n
    def forward(s, x):
        e = s.n((x - 127.5) / 127.5); return e / e.norm(dim=1, keepdim=True)
ex = torch.rand(1, 3, 112, 112) * 255
with torch.no_grad(): tr = torch.jit.trace(N(net).eval(), ex, check_trace=False)
ml = ct.convert(tr, inputs=[ct.TensorType("face", (1, 3, 112, 112), dtype=np.float32)], outputs=[ct.TensorType("embedding", dtype=np.float32)],
                minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT16)
ml.short_description = "InsightFace w600k_r50, вход RGB 0…255; веса только для некоммерческого использования"
ml.save("work/FaceEmbedder.mlpackage")
s = ort.InferenceSession("dl/buffalo/w600k_r50.onnx", providers=["CPUExecutionProvider"])
rows = [l.split("\t") for l in open("work/own.tsv")]; x = np.fromfile("work/own.bin", np.uint8).reshape(-1, 112, 112, 3)
cos = []
for i in [i for i, r in enumerate(rows) if r[1] == "1"][::8]:
    v = x[i].transpose(2, 0, 1)[None].astype(np.float32)
    a = s.run(None, {"input.1": (v - 127.5) / 127.5})[0][0]; b = ml.predict({"face": v})["embedding"][0]
    cos.append(float(a @ b / np.linalg.norm(a) / np.linalg.norm(b)))
print("сходство Core ML и ONNX: мин", min(cos), "кадров", len(cos))
