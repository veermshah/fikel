"""yt-dlp wrappers: stream URL resolution, audio caching and flat playlist parsing."""

import asyncio
import logging
import time
from dataclasses import dataclass, field
from pathlib import Path
from tempfile import TemporaryDirectory

import yt_dlp

from app.config import get_settings
from app.utils import clean_artist, is_video_id

log = logging.getLogger(__name__)

# AVPlayer can't decode WebM/Opus, so prefer AAC-in-MP4 (YouTube itag 140) and transcode anything else.
AUDIO_FORMAT = "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio"
AUDIO_EXTENSIONS = ("m4a", "mp3", "opus", "webm")
MIME_TYPES = {"m4a": "audio/mp4", "mp4": "audio/mp4", "mp3": "audio/mpeg", "opus": "audio/ogg", "webm": "audio/webm"}
STREAM_URL_TTL = 2 * 60 * 60


@dataclass
class StreamInfo:
    url: str
    ext: str
    mime: str
    http_headers: dict = field(default_factory=dict)
    filesize: int | None = None
    metadata: dict = field(default_factory=dict)


_stream_cache: dict[str, tuple[float, StreamInfo]] = {}
_download_locks: dict[str, asyncio.Lock] = {}


def watch_url(video_id: str) -> str:
    return f"https://music.youtube.com/watch?v={video_id}"


def _base_opts() -> dict:
    return {"quiet": True, "no_warnings": True, "noplaylist": True, "noprogress": True, "format": AUDIO_FORMAT}


def metadata_from_info(info: dict) -> dict:
    artist = info.get("artist") or info.get("creator") or info.get("uploader") or info.get("channel") or ""
    primary = (info.get("artists") or [artist])[0] if info.get("artists") else artist.split(",")[0]
    return {
        "id": info.get("id"),
        "title": info.get("track") or info.get("title") or "Unknown",
        "artist": clean_artist(artist),
        "primary_artist": clean_artist(primary),
        "album": info.get("album"),
        "duration": info.get("duration"),
        "thumbnail": info.get("thumbnail"),
    }


def mime_for(path: Path) -> str:
    return MIME_TYPES.get(path.suffix.lstrip(".").lower(), "application/octet-stream")


def cached_audio_path(video_id: str) -> Path | None:
    directory = get_settings().audio_cache_dir
    for ext in AUDIO_EXTENSIONS:
        candidate = directory / f"{video_id}.{ext}"
        if candidate.exists() and candidate.stat().st_size > 0:
            return candidate
    return None


async def resolve_stream(video_id: str) -> StreamInfo:
    cached = _stream_cache.get(video_id)
    if cached and cached[0] > time.monotonic():
        return cached[1]

    def extract() -> dict:
        with yt_dlp.YoutubeDL(_base_opts()) as ydl:
            return ydl.extract_info(watch_url(video_id), download=False)

    info = await asyncio.to_thread(extract)
    ext = info.get("ext") or "m4a"
    stream = StreamInfo(
        url=info["url"],
        ext=ext,
        mime=MIME_TYPES.get(ext, "audio/mp4"),
        http_headers=dict(info.get("http_headers") or {}),
        filesize=info.get("filesize") or info.get("filesize_approx"),
        metadata=metadata_from_info(info),
    )
    _stream_cache[video_id] = (time.monotonic() + STREAM_URL_TTL, stream)
    return stream


def download_in_progress(video_id: str) -> bool:
    lock = _download_locks.get(video_id)
    return lock is not None and lock.locked()


async def download(video_id: str) -> tuple[Path, dict | None]:
    """Download audio into the cache (idempotent). Returns (path, yt-dlp metadata or None if already cached)."""
    if not is_video_id(video_id):
        raise ValueError(f"invalid video id: {video_id}")
    lock = _download_locks.setdefault(video_id, asyncio.Lock())
    async with lock:
        existing = cached_audio_path(video_id)
        if existing:
            return existing, None
        directory = get_settings().audio_cache_dir

        def run() -> dict:
            # Publish the file only after conversion and tagging have finished.
            with TemporaryDirectory(dir=directory) as staging:
                opts = {
                    **_base_opts(),
                    "outtmpl": str(Path(staging) / f"{video_id}.%(ext)s"),
                    "writethumbnail": True,
                    "postprocessors": [
                        {"key": "FFmpegExtractAudio", "preferredcodec": "m4a"},
                        {"key": "FFmpegMetadata", "add_chapters": False, "add_metadata": True, "add_infojson": False},
                        {"key": "EmbedThumbnail", "already_have_thumbnail": False},
                    ],
                }
                with yt_dlp.YoutubeDL(opts) as ydl:
                    info = ydl.extract_info(watch_url(video_id), download=True)
                audio = Path(staging) / f"{video_id}.m4a"
                if not audio.is_file() or audio.stat().st_size == 0:
                    raise RuntimeError(f"yt-dlp finished but no audio file was written for {video_id}")
                audio.replace(directory / audio.name)
                return info

        info = await asyncio.to_thread(run)
        path = cached_audio_path(video_id)
        if path is None:
            raise RuntimeError(f"yt-dlp finished but no audio file was written for {video_id}")
        return path, metadata_from_info(info)


async def flat_playlist(url: str) -> tuple[str | None, list[dict]]:
    """Equivalent of `yt-dlp --flat-playlist`: list entries without resolving each video."""

    def extract() -> dict:
        opts = {"quiet": True, "no_warnings": True, "extract_flat": "in_playlist", "skip_download": True}
        with yt_dlp.YoutubeDL(opts) as ydl:
            return ydl.extract_info(url, download=False)

    info = await asyncio.to_thread(extract)
    entries = []
    for entry in info.get("entries") or []:
        if not entry or not is_video_id(entry.get("id")):
            continue
        artist = clean_artist(entry.get("artist") or entry.get("uploader") or entry.get("channel") or "")
        entries.append(
            {
                "id": entry["id"],
                "title": entry.get("track") or entry.get("title") or "Unknown",
                "artist": artist,
                "primary_artist": artist.split(",")[0].strip(),
                "duration": entry.get("duration"),
            }
        )
    return info.get("title"), entries


def forget_stream(video_id: str) -> None:
    _stream_cache.pop(video_id, None)
