"""CLAP audio/text embeddings (laion/clap-htsat-unfused) and librosa acoustic stats."""

import importlib.util
import logging
import subprocess
import threading
from pathlib import Path

import numpy as np

log = logging.getLogger(__name__)

SAMPLE_RATE = 48_000  # CLAP is trained on 48 kHz audio
EMBEDDING_DIM = 512


def detect_device(preferred: str | None = None) -> str:
    import torch

    if preferred:
        return preferred
    if torch.cuda.is_available():
        return "cuda"
    mps = getattr(torch.backends, "mps", None)
    if mps is not None and mps.is_available():
        return "mps"
    return "cpu"


def _normalize(vector: np.ndarray) -> np.ndarray:
    vector = np.asarray(vector, dtype=np.float32).reshape(-1)
    norm = float(np.linalg.norm(vector))
    return vector / norm if norm > 0 else vector


class ClapEncoder:
    def __init__(self, model_name: str, device: str | None = None, cache_dir: Path | None = None):
        self.model_name = model_name
        self.preferred_device = device
        self.cache_dir = str(cache_dir) if cache_dir else None
        self.device: str | None = None
        self._model = None
        self._processor = None
        self._lock = threading.Lock()
        self._available = all(importlib.util.find_spec(m) is not None for m in ("torch", "transformers"))
        if not self._available:
            log.warning("torch/transformers not installed: CLAP embeddings disabled")

    @property
    def available(self) -> bool:
        return self._available

    @property
    def loaded(self) -> bool:
        return self._model is not None

    def _load(self) -> None:
        with self._lock:
            if self._model is not None:
                return
            from transformers import ClapModel, ClapProcessor

            self.device = detect_device(self.preferred_device)
            log.info("Loading %s on %s", self.model_name, self.device)
            self._processor = ClapProcessor.from_pretrained(self.model_name, cache_dir=self.cache_dir)
            self._model = ClapModel.from_pretrained(self.model_name, cache_dir=self.cache_dir).to(self.device).eval()

    def _features(self, method: str, inputs) -> np.ndarray:
        import torch

        inputs = {k: v.to(self.device) for k, v in inputs.items()}
        with self._lock, torch.inference_mode():
            output = getattr(self._model, method)(**inputs)
        tensor = getattr(output, "pooler_output", output)
        return _normalize(tensor[0].float().cpu().numpy())

    def encode_audio(self, audio: np.ndarray) -> np.ndarray:
        self._load()
        inputs = self._processor(audio=[audio], sampling_rate=SAMPLE_RATE, return_tensors="pt")
        return self._features("get_audio_features", inputs)

    def encode_text(self, text: str) -> np.ndarray:
        self._load()
        inputs = self._processor(text=[text], return_tensors="pt", padding=True)
        return self._features("get_text_features", inputs)


def probe_duration(path: Path) -> float | None:
    try:
        output = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
            capture_output=True,
            text=True,
            check=True,
            timeout=30,
        ).stdout.strip()
        return float(output) if output else None
    except (subprocess.SubprocessError, ValueError, FileNotFoundError):
        return None


def load_center_crop(path: Path, seconds: float = 30.0, duration: float | None = None) -> np.ndarray:
    """Decode a mono 48 kHz `seconds`-long crop from the middle of the file with ffmpeg."""
    duration = duration or probe_duration(path) or 0.0
    start = max(0.0, duration / 2 - seconds / 2) if duration > seconds else 0.0
    command = [
        "ffmpeg", "-v", "error", "-ss", f"{start:.2f}", "-t", f"{seconds:.2f}", "-i", str(path),
        "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "f32le", "-",
    ]
    raw = subprocess.run(command, capture_output=True, check=True, timeout=120).stdout
    return np.frombuffer(raw, dtype=np.float32).copy()


def acoustic_stats(audio: np.ndarray, sample_rate: int = SAMPLE_RATE) -> tuple[float | None, float | None]:
    if audio.size == 0:
        return None, None
    import librosa

    target_rate = 22_050
    resampled = librosa.resample(audio, orig_sr=sample_rate, target_sr=target_rate)
    tempo, _ = librosa.beat.beat_track(y=resampled, sr=target_rate)
    rms = librosa.feature.rms(y=resampled)
    return float(np.atleast_1d(tempo)[0]), float(np.mean(rms))
