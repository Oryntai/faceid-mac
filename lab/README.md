# Лаборатория

Замер моделей и перевод выбранной в Core ML. Модели, LFW и `.venv` удалены после замера 2026-12-24; чтобы повторить:

- `dl/buffalo/buffalo_l.zip` — github.com/deepinsight/insightface, релиз v0.7 (sha256 `80ffe37d…`), внутри `w600k_r50.onnx`;
- `dl/aura/glintr100.onnx` — huggingface.co/fal/AuraFace-v1;
- `dl/sface/sface.onnx` — huggingface.co/opencv/face_recognition_sface;
- `dl/lfw/lfw.parquet` — huggingface.co/datasets/logasja/lfw, `data/train-00000-of-00001.parquet`;
- `uv venv --python 3.12 .venv && uv pip install 'torch<2.9' coremltools onnx onnxruntime onnx2torch numpy pyarrow pillow opencv-python-headless`.

Порядок: `lfw_dump.py` → `tools/align.swift` (кропы тем же кодом, что в агенте) → `bench.py r50|aura|sface` →
`convert.py` → `xcrun coremlcompiler compile work/FaceEmbedder.mlpackage ../app/Models/`.
