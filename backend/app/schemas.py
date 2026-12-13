from datetime import datetime

from pydantic import BaseModel, Field


class TrackMeta(BaseModel):
    """Optional metadata the client already has, so the server can skip a YT Music lookup."""

    id: str
    title: str | None = None
    artist: str | None = None
    album: str | None = None
    duration: float | None = None
    thumbnail: str | None = None


class EventIn(BaseModel):
    track_id: str
    type: str = Field(description="play_start | skip | skip_early | skip_mid | play_complete | repeat | like | unlike")
    position: float | None = Field(default=None, description="Playback position in seconds when the event fired")
    duration: float | None = None
    timestamp: datetime | None = None
    track: TrackMeta | None = None


class EventBatch(BaseModel):
    events: list[EventIn]


class PlaylistCreate(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    description: str = ""
    track_ids: list[str] = []


class PlaylistUpdate(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=200)
    description: str | None = None
    track_ids: list[str] | None = Field(default=None, description="Replaces the playlist's tracks, in order")


class TrackIds(BaseModel):
    track_ids: list[str]
