"""Persistent FAISS inner-product index over L2-normalized CLAP vectors (cosine similarity)."""

import os
import threading
from pathlib import Path

import faiss
import numpy as np

SAVE_EVERY = 10


def normalize(vector) -> np.ndarray:
    vector = np.asarray(vector, dtype=np.float32).reshape(-1)
    norm = float(np.linalg.norm(vector))
    return vector / norm if norm > 0 else vector


class VectorIndex:
    def __init__(self, path: Path, dim: int = 512):
        self.path = path
        self.dim = dim
        self._lock = threading.RLock()
        self._unsaved = 0
        if path.exists():
            self.index = faiss.read_index(str(path))
        else:
            self.index = faiss.IndexIDMap2(faiss.IndexFlatIP(dim))

    @property
    def ntotal(self) -> int:
        return int(self.index.ntotal)

    def add(self, vector_id: int, vector) -> None:
        ids = np.array([vector_id], dtype=np.int64)
        with self._lock:
            self.index.remove_ids(ids)
            self.index.add_with_ids(normalize(vector).reshape(1, -1), ids)
            self._unsaved += 1
            if self._unsaved >= SAVE_EVERY:
                self.save()

    def get(self, vector_id: int) -> np.ndarray | None:
        with self._lock:
            try:
                return self.index.reconstruct(int(vector_id))
            except RuntimeError:
                return None

    def search(self, vector, k: int, exclude: set[int] | None = None) -> list[tuple[int, float]]:
        exclude = exclude or set()
        with self._lock:
            if self.ntotal == 0 or k <= 0:
                return []
            count = min(self.ntotal, k + len(exclude))
            scores, ids = self.index.search(normalize(vector).reshape(1, -1), count)
        results = [(int(i), float(s)) for i, s in zip(ids[0], scores[0]) if i != -1 and int(i) not in exclude]
        return results[:k]

    def save(self) -> None:
        with self._lock:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.path.with_suffix(".tmp")
            faiss.write_index(self.index, str(tmp))
            os.replace(tmp, self.path)
            self._unsaved = 0
