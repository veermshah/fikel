"""Unauthenticated YouTube Music search/browse via ytmusicapi, cached in SQLite."""

import asyncio
import logging
import threading
from datetime import timedelta

from ytmusicapi import YTMusic

from app.ratelimit import jitter
from app.services import cache
from app.utils import artist_key, best_thumbnail, clean_artist, is_video_id, parse_duration

log = logging.getLogger(__name__)

SEARCH_TTL = timedelta(days=1)
BROWSE_TTL = timedelta(days=7)
SONG_TTL = timedelta(days=30)
RESOLVE_TTL = timedelta(days=90)

_client: YTMusic | None = None
_client_lock = threading.Lock()


def _yt() -> YTMusic:
    global _client
    with _client_lock:
        if _client is None:
            _client = YTMusic()
    return _client


async def _cached(key: str, ttl: timedelta, method: str, *args, pace: bool = False, **kwargs):
    hit = await cache.get(key)
    if hit is not cache.MISS:
        return hit
    if pace:
        await jitter()
    try:
        data = await asyncio.to_thread(lambda: getattr(_yt(), method)(*args, **kwargs))
    except Exception as exc:  # ytmusicapi raises a mix of KeyError/Exception on bad ids or layout changes
        log.warning("ytmusicapi %s%s failed: %s", method, args, exc)
        return None
    await cache.set(key, data, ttl)
    return data


def normalize_track(item: dict | None) -> dict | None:
    if not item:
        return None
    video_id = item.get("videoId")
    if not is_video_id(video_id):
        return None
    artists = [a for a in (item.get("artists") or []) if a.get("name")]
    artist = ", ".join(a["name"] for a in artists) or item.get("author") or item.get("artist") or ""
    album = item.get("album")
    duration = (
        item.get("duration_seconds")
        or parse_duration(item.get("duration") or item.get("length"))
        or parse_duration(item.get("lengthSeconds"))
    )
    return {
        "id": video_id,
        "title": item.get("title") or "",
        "artist": clean_artist(artist),
        "primary_artist": clean_artist(artists[0]["name"] if artists else artist),
        "album": album.get("name") if isinstance(album, dict) else album,
        "duration": duration,
        "thumbnail": best_thumbnail(item.get("thumbnails") or item.get("thumbnail") or []),
        "artist_channel_id": artists[0].get("id") if artists else item.get("channelId"),
    }


def _normalize_album(item: dict) -> dict:
    artists = item.get("artists") or []
    return {
        "id": item.get("browseId"),
        "title": item.get("title"),
        "artist": ", ".join(a.get("name", "") for a in artists if a.get("name")),
        "year": item.get("year"),
        "thumbnail": best_thumbnail(item.get("thumbnails") or []),
    }


def _normalize_artist(item: dict) -> dict:
    return {
        "id": item.get("browseId"),
        "name": item.get("artist") or item.get("name") or item.get("title"),
        "thumbnail": best_thumbnail(item.get("thumbnails") or []),
    }


def _normalize_playlist(item: dict) -> dict:
    return {
        "id": item.get("browseId") or item.get("playlistId"),
        "title": item.get("title"),
        "author": item.get("author"),
        "item_count": item.get("itemCount"),
        "thumbnail": best_thumbnail(item.get("thumbnails") or []),
    }


def _tracks(items) -> list[dict]:
    return [t for t in (normalize_track(i) for i in (items or [])) if t]


async def search(query: str, filter: str | None = None, limit: int = 20) -> list[dict]:
    data = await _cached(f"ytm:search:{filter}:{limit}:{query.casefold()}", SEARCH_TTL, "search", query, filter=filter, limit=limit)
    return data or []


async def search_songs(query: str, limit: int = 20, pace: bool = False) -> list[dict]:
    data = await _cached(
        f"ytm:search:songs:{limit}:{query.casefold()}", SEARCH_TTL, "search", query, filter="songs", limit=limit, pace=pace
    )
    return _tracks(data)[:limit]


async def search_all(query: str, limit: int = 10) -> dict:
    songs, albums, artists, playlists = await asyncio.gather(
        search_songs(query, limit=limit),
        search(query, "albums", limit),
        search(query, "artists", limit),
        search(query, "playlists", limit),
    )
    return {
        "songs": songs,
        "albums": [_normalize_album(a) for a in albums if a.get("browseId")][:limit],
        "artists": [_normalize_artist(a) for a in artists if a.get("browseId")][:limit],
        "playlists": [_normalize_playlist(p) for p in playlists if p.get("browseId") or p.get("playlistId")][:limit],
    }


async def watch_playlist(video_id: str, limit: int = 25, pace: bool = False) -> list[dict]:
    """YouTube Music's own "radio"/up-next for a track: a strong related-tracks signal."""
    data = await _cached(
        f"ytm:watch:{video_id}:{limit}", SEARCH_TTL, "get_watch_playlist", videoId=video_id, limit=limit, radio=True, pace=pace
    )
    return _tracks((data or {}).get("tracks"))


async def track_artist(video_id: str, name: str | None = None) -> dict | None:
    """The artist page for a song's primary credit, preferring YouTube Music's own artist link."""
    seed = next((t for t in await watch_playlist(video_id, limit=5) if t["id"] == video_id), None)
    if seed and (seed.get("artist_channel_id") or "").startswith("UC"):
        return {"id": seed["artist_channel_id"], "name": seed["primary_artist"]}
    name = (seed or {}).get("primary_artist") or name
    if not name:
        return None
    artists = [_normalize_artist(a) for a in await search(name, "artists", 5) if a.get("browseId")]
    wanted = artist_key(name)
    return next((a for a in artists if artist_key(a["name"] or "") == wanted), None)


async def song(video_id: str, pace: bool = False) -> dict | None:
    data = await _cached(f"ytm:song:{video_id}", SONG_TTL, "get_song", video_id, pace=pace)
    return normalize_track((data or {}).get("videoDetails"))


async def resolve(title: str, artist: str, pace: bool = False) -> dict | None:
    """Find the YouTube Music song for a (title, artist) pair from MusicBrainz/ListenBrainz."""
    key = f"ytm:resolve:{artist_key(artist)}:{title.casefold()}"
    hit = await cache.get(key)
    if hit is not cache.MISS:
        return hit
    results = await search_songs(f"{title} {artist}", limit=5, pace=pace)
    wanted = artist_key(artist)
    match = next(
        (r for r in results if wanted and (wanted in artist_key(r["artist"]) or artist_key(r["primary_artist"]) in wanted)),
        None,
    )
    await cache.set(key, match, RESOLVE_TTL)
    return match


async def album(browse_id: str) -> dict | None:
    data = await _cached(f"ytm:album:{browse_id}", BROWSE_TTL, "get_album", browse_id)
    if not data:
        return None
    thumbnail = best_thumbnail(data.get("thumbnails") or [])
    tracks = _tracks(data.get("tracks"))
    for track in tracks:
        track["album"] = track.get("album") or data.get("title")
        track["thumbnail"] = track.get("thumbnail") or thumbnail
    return {
        "id": browse_id,
        "title": data.get("title"),
        "artist": ", ".join(a.get("name", "") for a in (data.get("artists") or []) if a.get("name")),
        "year": data.get("year"),
        "thumbnail": thumbnail,
        "tracks": tracks,
    }


async def artist(channel_id: str) -> dict | None:
    data = await _cached(f"ytm:artist:{channel_id}", BROWSE_TTL, "get_artist", channel_id)
    if not data:
        return None
    songs = data.get("songs") or {}

    def shelf(key: str, normalize) -> list[dict]:
        return [normalize(a) for a in (data.get(key) or {}).get("results") or [] if a.get("browseId")]

    return {
        "id": channel_id,
        "name": data.get("name"),
        "thumbnail": best_thumbnail(data.get("thumbnails") or []),
        "description": data.get("description"),
        "subscribers": data.get("subscribers"),
        "views": data.get("views"),
        "songs_playlist_id": songs.get("browseId"),
        "songs": _tracks(songs.get("results")),
        "albums": shelf("albums", _normalize_album),
        "singles": shelf("singles", _normalize_album),
        "related": shelf("related", _normalize_artist),
    }


async def playlist(playlist_id: str, limit: int = 200) -> dict | None:
    data = await _cached(f"ytm:playlist:{playlist_id}:{limit}", BROWSE_TTL, "get_playlist", playlist_id, limit=limit)
    if not data:
        return None
    return {
        "id": playlist_id,
        "title": data.get("title"),
        "author": (data.get("author") or {}).get("name") if isinstance(data.get("author"), dict) else data.get("author"),
        "thumbnail": best_thumbnail(data.get("thumbnails") or []),
        "tracks": _tracks(data.get("tracks")),
    }
