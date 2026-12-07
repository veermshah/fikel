"""Background audio caching + CLAP/librosa analysis queue."""

import asyncio
import logging
from pathlib import Path

from sqlalchemy import select

from app import db
from app.config import get_settings
from app.models import Embedding, Track
from app.ratelimit import jitter
from app.services import ytdlp
from app.services.embeddings import acoustic_stats, load_center_crop
from app.services.tracks import upsert_track
from app.state import state

log = logging.getLogger(__name__)


async def ensure_cached(video_id: str) -> Path:
    path, metadata = await ytdlp.download(video_id)
    async with db.session_scope() as session:
        await upsert_track(session, {**(metadata or {}), "id": video_id, "audio_path": str(path)})
        track = await session.get(Track, video_id)
        track.audio_path = str(path)
        await session.commit()
    return path


async def analyze_file(video_id: str, path: Path) -> bool:
    """Extract tempo/energy and a CLAP embedding from a 30 s center crop. Returns True if a vector was stored."""
    settings = get_settings()
    clap = state.clap_ready
    async with db.session_scope() as session:
        track = await session.get(Track, video_id)
        if track is not None and (track.analyzed or (track.tempo is not None and not clap)):
            return False
        duration = track.duration if track else None

    audio = await asyncio.to_thread(load_center_crop, path, settings.analysis_crop_seconds, duration)
    if audio.size == 0:
        log.warning("No audio decoded for %s", video_id)
        return False
    tempo, energy = await asyncio.to_thread(acoustic_stats, audio)
    vector = await asyncio.to_thread(state.encoder.encode_audio, audio) if clap else None

    async with db.session_scope() as session:
        track = await session.get(Track, video_id) or await upsert_track(session, {"id": video_id})
        track.tempo, track.rms_energy = tempo, energy
        if vector is not None:
            embedding = await session.scalar(select(Embedding).where(Embedding.track_id == video_id))
            if embedding is None:
                embedding = Embedding(track_id=video_id, model=settings.clap_model)
                session.add(embedding)
                await session.flush()
            state.index.add(embedding.id, vector)
            track.analyzed = True
        await session.commit()
    return vector is not None


class AnalysisWorker:
    def __init__(self):
        self.queue: asyncio.Queue[tuple[str, bool]] = asyncio.Queue()
        self.pending: set[str] = set()
        self._task: asyncio.Task | None = None

    def start(self) -> None:
        self._task = asyncio.create_task(self._run())

    async def stop(self) -> None:
        if self._task:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass

    def enqueue(self, video_id: str, paced: bool = True) -> None:
        if video_id in self.pending:
            return
        self.pending.add(video_id)
        self.queue.put_nowait((video_id, paced))

    async def process(self, video_id: str, paced: bool = False) -> None:
        if paced and ytdlp.cached_audio_path(video_id) is None:
            await jitter()
        path = await ensure_cached(video_id)
        await analyze_file(video_id, path)

    async def _run(self) -> None:
        while True:
            video_id, paced = await self.queue.get()
            try:
                await self.process(video_id, paced)
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("Analysis failed for %s", video_id)
            finally:
                self.pending.discard(video_id)
                self.queue.task_done()
