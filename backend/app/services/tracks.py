import asyncio

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import LibraryItem, Track
from app.services import ytmusic
from app.services.ytdlp import cached_audio_path
from app.utils import artist_key, clean_title, upscale_thumbnail

FIELDS = ("title", "artist", "album", "duration", "thumbnail", "cover_url", "artist_mbid", "recording_mbid", "audio_path")
PLACEHOLDERS = (None, "", "Unknown")


async def upsert_track(session: AsyncSession, data: dict, overwrite: bool = False) -> Track:
    track = await session.get(Track, data["id"])
    if track is None:
        track = Track(id=data["id"], title=data.get("title") or "Unknown", artist=data.get("artist") or "")
        session.add(track)
        await session.flush()  # no ORM relationships, so make sure the row exists before dependent rows
    for name in FIELDS:
        value = data.get(name)
        if value in PLACEHOLDERS:
            continue
        if overwrite or getattr(track, name) in PLACEHOLDERS:
            setattr(track, name, value)
    key = artist_key(data.get("primary_artist") or track.artist)
    if key and (overwrite or not track.artist_key):
        track.artist_key = key
    return track


async def upsert_many(session: AsyncSession, items: list[dict]) -> list[Track]:
    return [await upsert_track(session, item) for item in items if item and item.get("id")]


async def resolve_recordings(recordings: list[dict]) -> list[dict]:
    """Resolve catalog recordings to playable YouTube Music tracks in catalog order."""
    async def resolve(recording: dict) -> dict | None:
        title, artist = recording.get("title"), recording.get("artist")
        if not title or not artist:
            return None
        wanted_title = clean_title(title).casefold()
        wanted_artists = {artist_key(artist)}
        if recording.get("artist_credit"):
            wanted_artists.add(artist_key(recording["artist_credit"]))
        wanted_duration = recording.get("duration")

        def matches(candidate: dict) -> bool:
            duration = candidate.get("duration")
            return (
                clean_title(candidate.get("title")).casefold() == wanted_title
                and not wanted_artists.isdisjoint(
                    (artist_key(candidate.get("artist")), artist_key(candidate.get("primary_artist")))
                )
                and (not wanted_duration or not duration or abs(wanted_duration - duration) <= 10)
            )

        candidates = await ytmusic.search_songs(f"{title} {artist}", limit=5)
        track = next((candidate for candidate in candidates if matches(candidate)), None)
        if track is None:
            return None
        return {
            **track,
            "album": recording.get("album") or track.get("album"),
            "artist_mbid": recording.get("artist_mbid"),
            "recording_mbid": recording.get("recording_mbid") or recording.get("mbid"),
            "cover_url": recording.get("cover_url"),
        }

    tracks = await asyncio.gather(*(resolve(recording) for recording in recordings))
    return list({track["id"]: track for track in tracks if track is not None}.values())


async def ensure_track(session: AsyncSession, track_id: str) -> Track | None:
    track = await session.get(Track, track_id)
    if track is not None:
        return track
    meta = await ytmusic.song(track_id)
    if not meta:
        return None
    track = await upsert_track(session, meta)
    track.enriched = True
    await session.commit()
    return track


async def liked_ids(session: AsyncSession, track_ids: list[str]) -> set[str]:
    if not track_ids:
        return set()
    rows = await session.execute(select(LibraryItem.track_id).where(LibraryItem.track_id.in_(track_ids)))
    return set(rows.scalars())


def serialize_track(track: Track | dict, liked: bool | None = None, **extra) -> dict:
    data = track if isinstance(track, dict) else {
        "id": track.id,
        "title": track.title,
        "artist": track.artist,
        "album": track.album,
        "duration": track.duration,
        "thumbnail": track.thumbnail,
        "cover_url": track.cover_url,
        "analyzed": track.analyzed,
        "tempo": track.tempo,
        "energy": track.rms_energy,
    }
    thumbnail = upscale_thumbnail(data.get("thumbnail"))
    out = {
        "id": data["id"],
        "title": data.get("title") or "Unknown",
        "artist": data.get("artist") or "",
        "album": data.get("album"),
        "duration": data.get("duration"),
        "artwork_url": thumbnail or data.get("cover_url"),
        "cover_url": data.get("cover_url"),
        "analyzed": bool(data.get("analyzed")),
        "tempo": data.get("tempo"),
        "energy": data.get("energy"),
        "cached": cached_audio_path(data["id"]) is not None,
        "stream_url": f"/api/stream/{data['id']}",
        "download_url": f"/api/download/{data['id']}",
    }
    if liked is not None:
        out["liked"] = liked
    out.update({k: v for k, v in extra.items() if v is not None})
    return out


async def serialize_tracks(session: AsyncSession, tracks: list[Track | dict], **extra) -> list[dict]:
    ids = [t["id"] if isinstance(t, dict) else t.id for t in tracks]
    liked = await liked_ids(session, ids)
    return [serialize_track(t, liked=(t["id"] if isinstance(t, dict) else t.id) in liked, **extra) for t in tracks]
