"""ListenBrainz public graph endpoints (no token needed), cached in SQLite."""

import logging
import time
from datetime import timedelta
from urllib.parse import urlencode

import httpx

from app.services import cache
from app.services.http import get_client
from app.services.musicbrainz import cover_art_url

log = logging.getLogger(__name__)

API_URL = "https://api.listenbrainz.org/1"
LABS_URL = "https://labs.api.listenbrainz.org"
# Default session-based similarity dataset used by listenbrainz.org's own "similar artists" view.
SIMILAR_ARTISTS_ALGORITHM = (
    "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30"
)
CACHE_TTL = timedelta(days=7)
EMPTY_TTL = timedelta(days=1)
REQUEST_TIMEOUT = httpx.Timeout(8.0, connect=5.0)
# When ListenBrainz is down, skip it for a while instead of making every home/radio request wait on timeouts.
BACKOFF_SECONDS = 300.0
_unavailable_until = 0.0


def _trip(reason: str) -> None:
    global _unavailable_until
    if time.monotonic() >= _unavailable_until:
        log.warning("ListenBrainz unavailable (%s); skipping it for %d s", reason, BACKOFF_SECONDS)
    _unavailable_until = time.monotonic() + BACKOFF_SECONDS


async def _get_json(url: str, params: dict | None = None):
    key = "lb:" + url + "?" + urlencode(sorted((params or {}).items()), doseq=True)
    hit = await cache.get(key)
    if hit is not cache.MISS:
        return hit
    if time.monotonic() < _unavailable_until:
        return None
    try:
        response = await get_client().get(url, params=params, timeout=REQUEST_TIMEOUT)
    except httpx.HTTPError as exc:
        _trip(f"{type(exc).__name__} {exc}".strip())
        return None
    if response.status_code in (204, 401, 403, 404):  # some popularity endpoints now require a token
        await cache.set(key, None, EMPTY_TTL)
        return None
    if response.status_code >= 500:
        _trip(f"HTTP {response.status_code}")
        return None
    if not response.is_success:
        log.warning("ListenBrainz %s returned %s", url, response.status_code)
        return None
    try:
        data = response.json()
    except ValueError:
        return None
    await cache.set(key, data, CACHE_TTL)
    return data


async def similar_artists(artist_mbid: str, limit: int = 20) -> list[dict]:
    data = await _get_json(
        f"{LABS_URL}/similar-artists/json",
        {"artist_mbids": artist_mbid, "algorithm": SIMILAR_ARTISTS_ALGORITHM},
    )
    if not isinstance(data, list):
        return []
    rows = [d for d in data if d.get("artist_mbid") and d["artist_mbid"] != artist_mbid][:limit]
    top = max((d.get("score") or 0) for d in rows) if rows else 0
    return [
        {"mbid": d["artist_mbid"], "name": d.get("name"), "score": (d.get("score") or 0) / top if top else 0.0}
        for d in rows
    ]


def _recording(title, artist, recording_mbid, length_ms, release_mbid, album) -> dict:
    return {
        "title": title,
        "artist": artist,
        "recording_mbid": recording_mbid,
        "duration": length_ms / 1000 if length_ms else None,
        "album": album,
        "release_mbid": release_mbid,
        "cover_url": cover_art_url(release_mbid),
    }


async def top_recordings(artist_mbid: str, limit: int = 10) -> list[dict]:
    data = await _get_json(f"{API_URL}/popularity/top-recordings-for-artist/{artist_mbid}")
    if not isinstance(data, list):
        return []
    return [
        _recording(
            d.get("recording_name"),
            d.get("artist_name"),
            d.get("recording_mbid"),
            d.get("length"),
            d.get("caa_release_mbid") or d.get("release_mbid"),
            d.get("release_name"),
        )
        for d in data[:limit]
        if d.get("recording_name") and d.get("artist_name")
    ]


async def recordings_metadata(recording_mbids: list[str]) -> dict[str, dict]:
    if not recording_mbids:
        return {}
    data = await _get_json(
        f"{API_URL}/metadata/recording/",
        {"recording_mbids": ",".join(recording_mbids), "inc": "artist release"},
    )
    return data if isinstance(data, dict) else {}


async def recordings_for_tags(tags: list[str], count: int = 25) -> list[dict]:
    tags = [t for t in tags if t]
    if not tags:
        return []
    data = await _get_json(
        f"{API_URL}/lb-radio/tags",
        {"tag": tags, "operator": "or", "pop_begin": 0, "pop_end": 100, "count": count},
    )
    if not isinstance(data, list):
        return []
    mbids = [d["recording_mbid"] for d in data if d.get("recording_mbid")][:count]
    metadata = await recordings_metadata(mbids)
    results = []
    for mbid in mbids:
        meta = metadata.get(mbid) or {}
        recording = meta.get("recording") or {}
        release = meta.get("release") or {}
        artist = (meta.get("artist") or {}).get("name")
        if not recording.get("name") or not artist:
            continue
        results.append(
            _recording(
                recording["name"],
                artist,
                mbid,
                recording.get("length"),
                release.get("caa_release_mbid") or release.get("mbid"),
                release.get("name"),
            )
        )
    return results
