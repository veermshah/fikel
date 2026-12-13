"""Time-synced lyrics from LRCLIB (https://lrclib.net), cached in SQLite."""

import logging
import re
from datetime import timedelta

import httpx
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Lyrics, Track
from app.services.http import get_client
from app.utils import clean_title, utcnow

log = logging.getLogger(__name__)

LRCLIB_URL = "https://lrclib.net/api"
RETRY_MISSING_AFTER = timedelta(days=7)
_TIMESTAMP_RE = re.compile(r"\[(\d+):(\d+(?:\.\d+)?)\]")


def parse_lrc(text: str | None) -> list[dict]:
    lines = []
    for raw in (text or "").splitlines():
        stamps = list(_TIMESTAMP_RE.finditer(raw))
        if not stamps:
            continue
        lyric = raw[stamps[-1].end():].strip()
        for stamp in stamps:
            lines.append({"time": round(int(stamp.group(1)) * 60 + float(stamp.group(2)), 3), "text": lyric})
    return sorted(lines, key=lambda line: line["time"])


def _pick_search_result(results: list[dict], duration: float | None) -> dict | None:
    if not results:
        return None
    if duration:
        close = [r for r in results if r.get("duration") and abs(r["duration"] - duration) <= 5]
        results = close or results
    synced = [r for r in results if r.get("syncedLyrics")]
    return (synced or results)[0]


async def fetch_lrclib(title: str, artist: str, album: str | None, duration: float | None) -> dict | None:
    client = get_client()
    params = {"track_name": title, "artist_name": artist}
    if album:
        params["album_name"] = album
    if duration:
        params["duration"] = int(round(duration))
    try:
        response = await client.get(f"{LRCLIB_URL}/get", params=params)
        if response.status_code == 200:
            return response.json()
        response = await client.get(f"{LRCLIB_URL}/search", params={"track_name": title, "artist_name": artist})
        if response.status_code == 200:
            return _pick_search_result(response.json(), duration)
    except (httpx.HTTPError, ValueError) as exc:
        log.warning("LRCLIB lookup failed for %s - %s: %s", artist, title, exc)
        raise
    return None


async def get_lyrics(session: AsyncSession, track: Track) -> Lyrics:
    row = await session.get(Lyrics, track.id)
    if row is not None and (row.found or utcnow() - row.fetched_at < RETRY_MISSING_AFTER):
        return row

    artist = (track.artist or "").split(",")[0].strip()
    data = await fetch_lrclib(clean_title(track.title), artist, track.album, track.duration)
    if row is None:
        row = Lyrics(track_id=track.id)
        session.add(row)
    row.found = bool(data and (data.get("syncedLyrics") or data.get("plainLyrics") or data.get("instrumental")))
    row.synced = (data or {}).get("syncedLyrics")
    row.plain = (data or {}).get("plainLyrics")
    row.instrumental = bool((data or {}).get("instrumental"))
    row.fetched_at = utcnow()
    await session.commit()
    return row


def serialize_lyrics(track_id: str, row: Lyrics) -> dict:
    lines = parse_lrc(row.synced)
    return {
        "track_id": track_id,
        "found": row.found,
        "synced": bool(lines),
        "instrumental": row.instrumental,
        "lines": lines,
        "plain": row.plain,
        "source": row.source,
    }
