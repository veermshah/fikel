import logging
import re
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI
from sqlalchemy import select, update

from app import __version__, db
from app.auth import require_token
from app.config import get_settings
from app.models import Embedding, ImportJob, Track
from app.routers import discovery, feedback, imports, media, playlists
from app.services.analysis import AnalysisWorker
from app.services.embeddings import ClapEncoder
from app.services.http import close_client
from app.services.vectors import VectorIndex
from app.state import state
from app.utils import utcnow

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")


class _RedactTokens(logging.Filter):
    """Media URLs carry ?token=, so keep it out of access logs."""

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.args, tuple):
            record.args = tuple(re.sub(r"(token=)[^&\s]+", r"\1***", a) if isinstance(a, str) else a for a in record.args)
        return True


logging.getLogger("uvicorn.access").addFilter(_RedactTokens())


@asynccontextmanager
async def lifespan(_app: FastAPI):
    settings = get_settings()
    settings.ensure_dirs()
    db.init_engine(f"sqlite+aiosqlite:///{settings.db_path}")
    await db.create_all()
    async with db.session_scope() as session:
        await session.execute(
            update(ImportJob)
            .where(ImportJob.status.in_(("queued", "running")))
            .values(status="failed", message="Interrupted by a server restart", finished_at=utcnow())
        )
        await session.commit()

    state.index = VectorIndex(settings.vectors_dir / "clap.faiss")
    state.encoder = ClapEncoder(settings.clap_model, settings.device, settings.models_dir) if settings.enable_clap else None
    state.worker = AnalysisWorker()
    state.worker.start()
    await _requeue_missing_vectors()
    try:
        yield
    finally:
        await state.worker.stop()
        state.index.save()
        await close_client()
        await db.dispose()


async def _requeue_missing_vectors() -> None:
    """Re-analyze tracks whose vectors were added after the last index save (e.g. after an unclean shutdown)."""
    async with db.session_scope() as session:
        rows = await session.execute(select(Embedding.id, Embedding.track_id))
        missing = [track_id for embedding_id, track_id in rows if state.index.get(embedding_id) is None]
        if not missing:
            return
        await session.execute(update(Track).where(Track.id.in_(missing)).values(analyzed=False))
        await session.commit()
    logging.getLogger(__name__).info("Re-queueing %d tracks missing from the vector index", len(missing))
    for track_id in missing:
        state.worker.enqueue(track_id)


app = FastAPI(title="Fikel", version=__version__, lifespan=lifespan)


@app.get("/api/ping", tags=["health"])
async def ping():
    encoder = state.encoder
    return {
        "status": "ok",
        "name": "fikel",
        "version": __version__,
        "auth_required": bool(get_settings().api_token),
        "clap": {
            "enabled": encoder is not None,
            "available": state.clap_ready,
            "loaded": bool(encoder and encoder.loaded),
            "device": encoder.device if encoder else None,
        },
        "indexed_tracks": state.index.ntotal if state.index else 0,
        "analysis_queue": state.worker.queue.qsize() if state.worker else 0,
    }


for router in (discovery.router, feedback.router, media.router, playlists.router, imports.router):
    app.include_router(router, prefix="/api", dependencies=[Depends(require_token)])
