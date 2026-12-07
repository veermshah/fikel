from fastapi import HTTPException
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Track
from app.schemas import TrackMeta
from app.services.tracks import ensure_track, upsert_track
from app.utils import is_video_id


def check_video_id(video_id: str) -> str:
    if not is_video_id(video_id):
        raise HTTPException(status_code=400, detail="Invalid YouTube video id")
    return video_id


async def require_track(session: AsyncSession, track_id: str, meta: TrackMeta | None = None) -> Track:
    check_video_id(track_id)
    if meta is not None and meta.title:
        track = await upsert_track(session, meta.model_dump() | {"id": track_id})
        await session.flush()
        return track
    track = await ensure_track(session, track_id)
    if track is None:
        raise HTTPException(status_code=404, detail="Track not found on YouTube Music")
    return track
