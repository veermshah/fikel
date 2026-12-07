"""Implicit feedback: playback telemetry from the iOS app turned into weighted events."""

from datetime import datetime, timedelta

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Event, LibraryItem
from app.utils import to_naive_utc, utcnow

EVENT_WEIGHTS = {
    "play_start": 0.0,
    "skip_early": -0.5,  # skipped within the first 15 s
    "skip_mid": -0.15,  # skipped between 15 s and 60 % of the track
    "skip_late": 0.0,  # skipped after 60 %: neutral
    "play_complete": 1.0,  # > 80 % listened
    "repeat": 1.5,  # completed again within 24 h
    "like": 2.0,
    "unlike": -2.0,
}
CLIENT_TYPES = set(EVENT_WEIGHTS) | {"skip"}
PLAY_TYPES = {"play_start", "play_complete", "repeat", "skip_early", "skip_mid", "skip_late"}
REPEAT_WINDOW = timedelta(hours=24)


def classify_skip(position: float | None, duration: float | None) -> str:
    if position is None or position < 15:
        return "skip_early"
    if not duration or position / duration <= 0.6:
        return "skip_mid"
    return "skip_late"


def import_weight(plays: int) -> float:
    """Seed weight for a track seen `plays` times in an import (log-scaled, capped)."""
    import math

    return min(3.0, 0.5 + 0.75 * math.log1p(max(plays, 1)))


async def record_event(
    session: AsyncSession,
    track_id: str,
    event_type: str,
    position: float | None = None,
    duration: float | None = None,
    timestamp: datetime | None = None,
) -> Event:
    if event_type not in CLIENT_TYPES:
        raise ValueError(f"unknown event type: {event_type}")
    created_at = to_naive_utc(timestamp) if timestamp else utcnow()

    if event_type == "skip":
        event_type = classify_skip(position, duration)
    elif event_type == "play_complete":
        previous = await session.scalar(
            select(Event.id)
            .where(Event.track_id == track_id, Event.type.in_(("play_complete", "repeat")))
            .where(Event.created_at >= created_at - REPEAT_WINDOW)
            .limit(1)
        )
        if previous is not None:
            event_type = "repeat"

    if event_type == "like":
        await session.merge(LibraryItem(track_id=track_id, added_at=created_at))
    elif event_type == "unlike":
        item = await session.get(LibraryItem, track_id)
        if item is not None:
            await session.delete(item)

    event = Event(
        track_id=track_id,
        type=event_type,
        weight=EVENT_WEIGHTS[event_type],
        position=position,
        duration=duration,
        created_at=created_at,
    )
    session.add(event)
    return event
