"""MusicBrainz + Cover Art Archive lookups, paced at 1 request/second and cached in SQLite."""

import asyncio
import logging
from datetime import timedelta

import httpx

from app.config import get_settings
from app.ratelimit import RateLimiter
from app.services import cache
from app.services.http import get_client
from app.utils import artist_key, lucene_escape

log = logging.getLogger(__name__)

BASE_URL = "https://musicbrainz.org/ws/2"
COVER_ART_URL = "https://coverartarchive.org"
CACHE_TTL = timedelta(days=30)

_limiter: RateLimiter | None = None


def limiter() -> RateLimiter:
    global _limiter
    if _limiter is None:
        _limiter = RateLimiter(get_settings().musicbrainz_rps)
    return _limiter


def cover_art_url(release_mbid: str | None, size: int = 500) -> str | None:
    return f"{COVER_ART_URL}/release/{release_mbid}/front-{size}" if release_mbid else None


async def _get(path: str, params: dict):
    key = "mb:" + path + "?" + "&".join(f"{k}={v}" for k, v in sorted(params.items()))
    hit = await cache.get(key)
    if hit is not cache.MISS:
        return hit

    for attempt in range(3):
        await limiter().wait()
        try:
            response = await get_client().get(f"{BASE_URL}/{path}", params={**params, "fmt": "json"})
        except httpx.HTTPError as exc:
            log.warning("MusicBrainz request failed: %s", exc)
            continue
        if response.status_code == 503:
            await asyncio.sleep(1.5 * (attempt + 1))
            continue
        if response.status_code == 404:
            await cache.set(key, None, CACHE_TTL)
            return None
        if response.is_success:
            data = response.json()
            await cache.set(key, data, CACHE_TTL)
            return data
        log.warning("MusicBrainz %s returned %s", path, response.status_code)
        return None
    return None


def _normalize_recording(recording: dict) -> dict:
    credits = recording.get("artist-credit") or []
    artist = "".join(c.get("name", "") + c.get("joinphrase", "") for c in credits)
    artist_mbid = (credits[0].get("artist") or {}).get("id") if credits else None
    releases = recording.get("releases") or []
    release = releases[0] if releases else {}
    length = recording.get("length")
    return {
        "mbid": recording.get("id"),
        "title": recording.get("title"),
        "artist": artist,
        "artist_credit": ", ".join(c["name"] for c in credits if c.get("name")),
        "artist_mbid": artist_mbid,
        "album": release.get("title"),
        "release_mbid": release.get("id"),
        "duration": length / 1000 if length else None,
        "cover_url": cover_art_url(release.get("id")),
        "score": recording.get("score"),
    }


async def search_recordings(query: str, limit: int = 10) -> list[dict]:
    data = await _get("recording", {"query": query, "limit": limit})
    return [_normalize_recording(r) for r in (data or {}).get("recordings", [])]


async def match_recording(title: str, artist: str, duration: float | None = None) -> dict | None:
    query = f'recording:"{lucene_escape(title)}" AND artist:"{lucene_escape(artist)}"'
    results = await search_recordings(query, limit=5)
    for result in results:
        if (result.get("score") or 0) < 80:
            continue
        if duration and result.get("duration") and abs(result["duration"] - duration) > 10:
            continue
        return result
    return None


async def find_artist_mbid(name: str) -> str | None:
    data = await _get("artist", {"query": f'artist:"{lucene_escape(name)}"', "limit": 3})
    wanted = artist_key(name)
    for artist in (data or {}).get("artists", []):
        score = artist.get("score") or 0
        if score >= 90 and (artist_key(artist.get("name")) == wanted or score == 100):
            return artist.get("id")
    return None
