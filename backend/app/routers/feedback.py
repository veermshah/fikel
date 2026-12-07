from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_session
from app.models import LibraryItem, Track
from app.routers.common import require_track
from app.schemas import EventBatch, EventIn, TrackMeta
from app.services.feedback import record_event
from app.services.tracks import serialize_tracks
from app.state import state

router = APIRouter(tags=["feedback"])

ANALYZE_ON = {"play_complete", "repeat", "like"}


async def _record(session: AsyncSession, events: list[EventIn]) -> list[dict]:
    recorded = []
    for item in events:
        await require_track(session, item.track_id, item.track)
        try:
            event = await record_event(session, item.track_id, item.type, item.position, item.duration, item.timestamp)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        recorded.append({"track_id": event.track_id, "type": event.type, "weight": event.weight})
    await session.commit()
    if state.worker is not None:
        for item in recorded:
            if item["type"] in ANALYZE_ON:
                state.worker.enqueue(item["track_id"], paced=True)
    return recorded


@router.post("/events")
async def post_events(body: EventBatch | EventIn, session: AsyncSession = Depends(get_session)):
    """Playback telemetry. Send one event or `{"events": [...]}` (e.g. flushed after being offline)."""
    events = body.events if isinstance(body, EventBatch) else [body]
    return {"recorded": await _record(session, events)}


@router.get("/library")
async def library(limit: int = 500, offset: int = 0, session: AsyncSession = Depends(get_session)):
    rows = await session.execute(
        select(Track, LibraryItem.added_at)
        .join(LibraryItem, LibraryItem.track_id == Track.id)
        .order_by(LibraryItem.added_at.desc())
        .offset(offset)
        .limit(limit)
    )
    tracks = [track for track, _ in rows.all()]
    return {"tracks": await serialize_tracks(session, tracks)}


@router.put("/library/{track_id}")
async def like(track_id: str, meta: TrackMeta | None = None, session: AsyncSession = Depends(get_session)):
    await _record(session, [EventIn(track_id=track_id, type="like", track=meta)])
    return {"track_id": track_id, "liked": True}


@router.delete("/library/{track_id}")
async def unlike(track_id: str, session: AsyncSession = Depends(get_session)):
    await _record(session, [EventIn(track_id=track_id, type="unlike")])
    return {"track_id": track_id, "liked": False}
