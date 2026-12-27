import numpy as np, cv2, glob
rows=[l.rstrip("\n").split("\t") for l in open("work/own.tsv")]
x=np.fromfile("work/own.bin",np.uint8).reshape(-1,112,112,3)
for s in sorted({q[0].split("/")[-2] for q in rows}):
    print(s,[(q[0].split("/")[-1][:-4],round(float(q[5]))) for q in rows if q[0].split("/")[-2]==s and q[1]=="1"][::3])
g=[np.clip(x[i].astype(float)*110/max(1,x[i].mean()),0,255).astype(np.uint8)[...,::-1] for i in [i for i,q in enumerate(rows) if q[1]=="1"][::2]][:42]
g+=[np.zeros((112,112,3),np.uint8)]*(42-len(g))
cv2.imwrite("work/montage.png",np.vstack([np.hstack(g[i:i+14]) for i in range(0,42,14)]))
f=sorted(glob.glob("../probe/out/frames/1115-202042/*base*.jpg"))[:2]+sorted(glob.glob("../probe/out/frames/1115-202839/*base*.jpg"))[:2]
cv2.imwrite("work/miss.png",np.clip(np.hstack([cv2.resize(cv2.imread(p),(480,270)) for p in f]).astype(float)*3,0,255).astype(np.uint8))
