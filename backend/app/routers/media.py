import logging

import httpx
from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import FileResponse, StreamingResponse
from sqlalchemy.ext.asyncio import AsyncSession
from starlette.background import BackgroundTask

from app.db import get_session
from app.routers.common import check_video_id, require_track
from app.services import lyrics, ytdlp
from app.services.analysis import ensure_cached
from app.services.http import get_client
from app.state import state

log = logging.getLogger(__name__)
router = APIRouter(tags=["media"])

PASSTHROUGH_HEADERS = ("content-length", "content-range", "accept-ranges", "last-modified", "etag")
STREAM_TIMEOUT = httpx.Timeout(20.0, read=60.0)


async def _open_upstream(video_id: str, range_header: str | None, retry: bool = True):
    info = await ytdlp.resolve_stream(video_id)
    headers = dict(info.http_headers)
    if range_header:
        headers["Range"] = range_header
    client = get_client()
    upstream = await client.send(client.build_request("GET", info.url, headers=headers, timeout=STREAM_TIMEOUT), stream=True)
    if upstream.status_code == 403 and retry:  # signed URL expired or IP-bound: re-extract once
        await upstream.aclose()
        ytdlp.forget_stream(video_id)
        return await _open_upstream(video_id, range_header, retry=False)
    return info, upstream


IOS_PLAYABLE = {"m4a", "mp4", "mp3", "aac"}


@router.get("/stream/{video_id}")
async def stream(video_id: str, request: Request):
    """Range-capable audio stream for AVPlayer. Serves the local cache when present, else proxies YouTube."""
    check_video_id(video_id)
    path = ytdlp.cached_audio_path(video_id)
    if path is not None:
        return FileResponse(path, media_type=ytdlp.mime_for(path))
    try:
        info, upstream = await _open_upstream(video_id, request.headers.get("range"))
    except Exception as exc:
        log.warning("Stream extraction failed for %s: %s", video_id, exc)
        info, upstream = None, None
    if upstream is None or upstream.status_code >= 400 or info.ext not in IOS_PLAYABLE:
        if upstream is not None:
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
