import numpy as np


def kmeans(points: np.ndarray, k: int, iterations: int = 50, seed: int = 0) -> tuple[np.ndarray, np.ndarray]:
    """Deterministic k-means++ on (n, d) points. Returns (labels, L2-normalized centers)."""
    n = len(points)
    k = max(1, min(k, n))
    rng = np.random.default_rng(seed)
    centers = [points[rng.integers(n)]]
    for _ in range(1, k):
        distances = np.min(((points[:, None, :] - np.stack(centers)[None]) ** 2).sum(-1), axis=1)
        total = distances.sum()
        probabilities = distances / total if total > 0 else np.full(n, 1 / n)
        centers.append(points[rng.choice(n, p=probabilities)])
    centers = np.stack(centers)

    labels = np.zeros(n, dtype=int)
    for _ in range(iterations):
        labels = ((points[:, None, :] - centers[None]) ** 2).sum(-1).argmin(axis=1)
        updated = np.stack(
            [points[labels == j].mean(axis=0) if np.any(labels == j) else centers[j] for j in range(k)]
        )
        if np.allclose(updated, centers):
            break
        centers = updated

    norms = np.linalg.norm(centers, axis=1, keepdims=True)
    return labels, centers / np.where(norms > 0, norms, 1)
