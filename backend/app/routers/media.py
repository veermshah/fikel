import asyncio
import logging
import time

import httpx
from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from sqlalchemy.ext.asyncio import AsyncSession
from starlette.background import BackgroundTask

from app.db import get_session
from app.models import Track
from app.ratelimit import jitter
from app.routers.common import check_video_id, require_track
from app.services import lyrics, ytdlp
from app.services.analysis import ensure_cached
from app.services.http import get_client
from app.state import state

log = logging.getLogger(__name__)
router = APIRouter(tags=["media"])

PASSTHROUGH_HEADERS = ("content-length", "content-range", "accept-ranges", "last-modified", "etag")
STREAM_TIMEOUT = httpx.Timeout(20.0, read=60.0)


# Avoid repeated URL extraction while the upstream rejects direct playback.
_proxy_retry_at = 0.0


async def _open_upstream(video_id: str, range_header: str | None):
    info = await ytdlp.resolve_stream(video_id)
    headers = dict(info.http_headers)
    if range_header:
        headers["Range"] = range_header
    client = get_client()
    upstream = await client.send(client.build_request("GET", info.url, headers=headers, timeout=STREAM_TIMEOUT), stream=True)
    return info, upstream


IOS_PLAYABLE = {"m4a", "mp4", "mp3", "aac"}


@router.get("/stream/{video_id}")
async def stream(video_id: str, request: Request):
    """Range-capable audio stream for AVPlayer. Serves the local cache when present, else proxies YouTube."""
    global _proxy_retry_at
    check_video_id(video_id)
    path = ytdlp.cached_audio_path(video_id)
    if path is not None:
        return FileResponse(path, media_type=ytdlp.mime_for(path))
    if time.monotonic() < _proxy_retry_at or ytdlp.download_in_progress(video_id):
        return await _serve_download(video_id)
    try:
        info, upstream = await _open_upstream(video_id, request.headers.get("range"))
    except Exception as exc:
        log.warning("Stream extraction failed for %s: %s", video_id, exc)
        info, upstream = None, None
    if upstream is None or upstream.status_code >= 400 or info.ext not in IOS_PLAYABLE:
        if upstream is not None:
            if upstream.status_code == 403:
                ytdlp.forget_stream(video_id)
                _proxy_retry_at = time.monotonic() + 120
            log.warning("Upstream HTTP %s (%s) for %s; serving a converted download", upstream.status_code, info.ext, video_id)
            await upstream.aclose()
        return await _serve_download(video_id)
    if state.worker is not None:
        state.worker.enqueue(video_id, paced=False)
    headers = {k: upstream.headers[k] for k in PASSTHROUGH_HEADERS if k in upstream.headers}
    headers.setdefault("accept-ranges", "bytes")
    return StreamingResponse(
        upstream.aiter_raw(),
        status_code=upstream.status_code,
        headers=headers,
        media_type=info.mime,
        background=BackgroundTask(upstream.aclose),
    )


# Analysis can be minutes behind during an import. Bound speculative work
# separately and share the download lock with actual play requests.
_preparing: set[str] = set()
_prepare_slots = asyncio.Semaphore(2)


async def _prepare_audio(video_id: str):
    try:
        async with _prepare_slots:
            await jitter()
            if ytdlp.cached_audio_path(video_id) is None:
                await ensure_cached(video_id)
    except Exception:
        log.warning("Could not prepare %s", video_id)
    finally:
        _preparing.discard(video_id)


@router.post("/prepare/{video_id}", status_code=202)
async def prepare(video_id: str, session: AsyncSession = Depends(get_session)):
    """Warm a visible catalog pick without transferring audio to the phone."""
    check_video_id(video_id)
    if await session.get(Track, video_id) is None:
        raise HTTPException(status_code=404, detail="Unknown catalog track")
    if video_id in _preparing or ytdlp.cached_audio_path(video_id) or ytdlp.download_in_progress(video_id):
        return {"id": video_id}
    if len(_preparing) >= 4:
        raise HTTPException(status_code=429, detail="Preparation queue full")
    _preparing.add(video_id)
    return JSONResponse({"id": video_id}, status_code=202, background=BackgroundTask(_prepare_audio, video_id))


@router.get("/download/{video_id}")
async def download(video_id: str):
    """Full audio file for offline storage on the device (also warms the server cache + analysis)."""
    check_video_id(video_id)
    return await _serve_download(video_id, attachment=True)


async def _serve_download(video_id: str, attachment: bool = False):
    try:
        path = await ensure_cached(video_id)
    except Exception as exc:
        log.warning("Download failed for %s: %s", video_id, exc)
        raise HTTPException(status_code=502, detail=f"Could not download audio: {exc}") from exc
    if state.worker is not None:
        state.worker.enqueue(video_id, paced=False)
    return FileResponse(path, media_type=ytdlp.mime_for(path), filename=path.name if attachment else None)


@router.get("/lyrics/{track_id}")
async def get_lyrics(track_id: str, session: AsyncSession = Depends(get_session)):
    track = await require_track(session, track_id)
    row = await lyrics.get_lyrics(session, track)
    await session.commit()
    return lyrics.serialize_lyrics(track_id, row)
