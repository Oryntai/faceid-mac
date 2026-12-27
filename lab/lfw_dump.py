"""LFW → по картинке на человека (чужие) и по второй для людей с парой (проверка выравнивания)."""
import collections, pathlib, pyarrow.parquet as pq
t = pq.read_table("dl/lfw/lfw.parquet"); print(t.schema.names, t.num_rows)
img = next(c for c in t.schema.names if "image" in c.lower()); lab = next(c for c in t.schema.names if "label" in c.lower())
out = pathlib.Path("work/lfw"); out.mkdir(parents=True, exist_ok=True)
seen = collections.Counter(); names = []
for im, l in zip(t[img].to_pylist(), t[lab].to_pylist()):
    if seen[l] >= 2: continue
    p = out / f"{l:05d}_{seen[l]}.jpg"; p.write_bytes(im["bytes"]); names.append(str(p.resolve())); seen[l] += 1
pathlib.Path("work/lfw.txt").write_text("\n".join(names)); print(len(seen), len(names))
