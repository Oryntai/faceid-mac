"""bench.py <модель> — свои тёмные кадры против чужих (чистых и искусственно затемнённых), 4 вида обработки."""
import sys, numpy as np, cv2, onnxruntime as ort
MODELS = {"r50": ("dl/buffalo/w600k_r50.onnx", True), "aura": ("dl/aura/glintr100.onnx", True), "sface": ("dl/sface/sface.onnx", False)}
name = sys.argv[1]; path, norm = MODELS[name]
so = ort.SessionOptions(); so.intra_op_num_threads = 3
S = ort.InferenceSession(path, so, providers=["CPUExecutionProvider"]); inp = S.get_inputs()[0].name
def load(n):
    rows = [l.split("\t") for l in open(f"work/{n}.tsv")]
    x = np.fromfile(f"work/{n}.bin", np.uint8).reshape(-1, 112, 112, 3)
    ok = np.array([r[1] == "1" for r in rows]); return x[ok], [r[0] for r in rows if r[1] == "1"]
W = np.array([.299, .587, .114], np.float32)
def gain(c, t=110):
    f = c.astype(np.float32); return np.clip(f * (t / max(1, (f @ W).mean())), 0, 255)
def gamma(c, t=110):
    f = c.astype(np.float32) / 255; m = np.clip((f @ W).mean(), .004, .99); return 255 * f ** np.clip(np.log(t / 255) / np.log(m), .3, 1.5)
def clahe(c):
    l = cv2.cvtColor(gain(c).astype(np.uint8), cv2.COLOR_RGB2LAB); l[..., 0] = cv2.createCLAHE(2., (4, 4)).apply(l[..., 0])
    return cv2.cvtColor(l, cv2.COLOR_LAB2RGB).astype(np.float32)
PREP = {"raw": lambda c: c.astype(np.float32), "gain": gain, "gamma": gamma, "clahe": clahe}
rng = np.random.default_rng(0)
def darken(c):
    f = c.astype(np.float32); f = f * (rng.uniform(14, 35) / (f @ W).mean())
    n = cv2.GaussianBlur(rng.normal(0, 1, f.shape).astype(np.float32), (3, 3), .7); return np.clip(np.round(f + n / n.std() * 4), 0, 255).astype(np.uint8)
def emb(x, prep):
    out = []
    for c in x:
        v = PREP[prep](c).transpose(2, 0, 1)[None]
        if norm: v = (v - 127.5) / 127.5
        e = S.run(None, {inp: v.astype(np.float32)})[0][0]; out.append(e / np.linalg.norm(e))
    return np.array(out)
ox, of = load("own"); sess = np.array([f.split("/")[-2] for f in of])
lx, lf = load("lfw"); first = [i for i, f in enumerate(lf) if f.endswith("_0.jpg")]
imp = rng.choice(first, 700, replace=False); dark = np.array([darken(c) for c in lx[imp]])
idx = {f.split("/")[-1]: i for i, f in enumerate(lf)}
pairs = [(idx[k], idx[k.replace("_1", "_0")]) for k in idx if k.endswith("_1.jpg") and k.replace("_1", "_0") in idx][:150]
if name == "r50":
    a = emb(lx[[p[0] for p in pairs]], "raw"); b = emb(lx[[p[1] for p in pairs]], "raw"); g = (a * b).sum(1)
    print("LFW свои пары (проверка выравнивания): медиана %.2f, 5%% %.2f, доля>0.3 %.3f" % (np.median(g), np.quantile(g, .05), (g > .3).mean()))
for p in PREP:
    e = emb(ox, p); c = emb(lx[imp], p); d = emb(dark, p)
    s = e @ e.T; cross = s[sess[:, None] != sess[None, :]]
    ic, idk = (c @ e.T).max(1), (d @ e.T).max(1); dd = (d @ d.T)[np.triu_indices(len(d), 1)]
    print(f"{name:5} {p:5} свои между сессиями: мин {cross.min():.2f} 5% {np.quantile(cross,.05):.2f} мед {np.median(cross):.2f} | чужие(макс по эталонам): чистые макс {ic.max():.2f}, тёмные 99% {np.quantile(idk,.99):.2f} макс {idk.max():.2f} | тёмные между собой 99.99% {np.quantile(dd,.9999):.2f}", flush=True)
