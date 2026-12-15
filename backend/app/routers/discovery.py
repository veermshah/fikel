import asyncio
import re

from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy import func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_session
from app.models import Track
from app.routers.common import check_video_id, require_track
from app.services import cache, listenbrainz, musicbrainz, recommender, ytmusic
from app.services.tracks import resolve_recordings, serialize_track, serialize_tracks, upsert_many
from app.state import state
from app.utils import lucene_escape

router = APIRouter(tags=["discovery"])

Exploration = Query(0.35, ge=0.0, le=1.0, description="0 = comfort zone, 0.35 = discovery, 0.7 = deep cuts")
CATALOG_FALLBACK_TIMEOUT = 6
CATALOG_FALLBACK_LIMIT = 8


@router.get("/home")
async def home(exploration: float = Exploration, refresh: bool = False, session: AsyncSession = Depends(get_session)):
    return await recommender.build_home(session, exploration, refresh)


@router.get("/mix/{mix_id}")
async def mix(mix_id: str):
    home = await cache.get("home:latest")
    for item in [] if home is cache.MISS else home["mixes"]:
        if item["id"] == mix_id:
            return item
    raise HTTPException(status_code=404, detail="Mix not found; load /api/home first")


@router.get("/radio/{track_id}")
async def radio(
    track_id: str,
    exploration: float = Exploration,
    limit: int = Query(25, ge=1, le=100),
    exclude: str = Query("", description="Comma-separated track ids already queued"),
    session: AsyncSession = Depends(get_session),
):
    seed = await require_track(session, track_id)
    await session.commit()
    excluded = {i for i in exclude.split(",") if i}
    tracks = await recommender.radio(session, track_id, exploration, limit, excluded)
    return {"seed": serialize_track(seed), "tracks": tracks}


@router.get("/search")
async def search(q: str = Query(min_length=1), limit: int = Query(10, ge=1, le=50), session: AsyncSession = Depends(get_session)):
    query = q.strip()
    if not query:
        return {"songs": [], "albums": [], "artists": [], "playlists": []}

    results = await ytmusic.search_all(query, limit=limit)
    songs = {track.id: track for track in await upsert_many(session, results["songs"])}
    await session.commit()
    if len(songs) < limit:
        folded_query = query.casefold()
        local = await session.scalars(
            select(Track)
            .where(
                Track.id.not_in(songs),
                or_(
                    func.instr(func.unicode_casefold(Track.title + " " + Track.artist), folded_query) > 0,
                    func.instr(func.unicode_casefold(Track.artist + " " + Track.title), folded_query) > 0,
                    func.instr(func.unicode_casefold(Track.album), folded_query) > 0,
                ),
            )
            .order_by(Track.updated_at.desc(), Track.id)
            .limit(limit - len(songs))
        )
        songs.update((track.id, track) for track in local)
    if not songs:
        await session.commit()
        try:
            async with asyncio.timeout(CATALOG_FALLBACK_TIMEOUT):
                recordings = await musicbrainz.search_recordings(lucene_escape(query), min(limit, CATALOG_FALLBACK_LIMIT))
                matches = await resolve_recordings(recordings)
        except TimeoutError:
            matches = []
        songs = {track.id: track for track in await upsert_many(session, matches)}
        await session.commit()
    return {**results, "songs": await serialize_tracks(session, list(songs.values())[:limit])}


@router.get("/search/vibe")
async def vibe_search(q: str = Query(min_length=1), limit: int = Query(25, ge=1, le=100), session: AsyncSession = Depends(get_session)):
    """Natural-language search over analyzed audio, with genre-tag and text fallbacks."""
    query = q.strip()
    if not query:
        return {"mode": "text", "query": q, "tracks": []}
    if state.clap_ready and state.index is not None and state.index.ntotal > 0:
        tracks = await recommender.vibe_search(session, query, limit)
        if tracks:
            return {"mode": "clap", "query": q, "tracks": tracks}

    phrase = query.casefold()
    catalog_limit = min(limit, CATALOG_FALLBACK_LIMIT)
    try:
        async with asyncio.timeout(CATALOG_FALLBACK_TIMEOUT):
            recordings = await listenbrainz.recordings_for_tags([phrase], catalog_limit)
            songs = await resolve_recordings(recordings)
            if not songs:
                words = re.findall(r"[\w-]+", phrase)[-4:]
                pairs = [f"{left} {right}" for left, right in zip(words, words[1:])]
                tags = [tag for tag in dict.fromkeys([*pairs, *words]) if tag != phrase]
                if tags:
                    recordings = await listenbrainz.recordings_for_tags(tags, catalog_limit)
                    songs = await resolve_recordings(recordings)
    except TimeoutError:
        songs = []
    mode = "tags" if songs else "text"
    if not songs:
        songs = await ytmusic.search_songs(query, limit=limit)
    tracks = await upsert_many(session, songs)
    await session.commit()
    return {"mode": mode, "query": q, "tracks": await serialize_tracks(session, tracks)}


@router.get("/tracks/{track_id}")
async def track(track_id: str, session: AsyncSession = Depends(get_session)):
    item = await require_track(session, track_id)
    await session.commit()
    return (await serialize_tracks(session, [item]))[0]


async def _browse(session: AsyncSession, data: dict | None, key: str) -> dict:
    if not data:
        raise HTTPException(status_code=404, detail="Not found on YouTube Music")
    tracks = data.get(key) or []
    await upsert_many(session, tracks)
    await session.commit()
    return {**data, key: await serialize_tracks(session, tracks)}


@router.get("/browse/album/{browse_id}")
async def album(browse_id: str, session: AsyncSession = Depends(get_session)):
    return await _browse(session, await ytmusic.album(browse_id), "tracks")


@router.get("/browse/artist/{channel_id}")
async def artist(channel_id: str, session: AsyncSession = Depends(get_session)):
    return await _browse(session, await ytmusic.artist(channel_id), "songs")


@router.get("/tracks/{video_id}/artist")
async def track_artist(video_id: str, session: AsyncSession = Depends(get_session)):
    check_video_id(video_id)
    track = await session.get(Track, video_id)
    primary = track.artist.split(",")[0].strip() if track and track.artist else None
    found = await ytmusic.track_artist(video_id, primary)
    if not found or not found.get("id"):
        raise HTTPException(status_code=404, detail="Artist not found on YouTube Music")
    return found


@router.get("/browse/playlist/{playlist_id}")
async def playlist(playlist_id: str, session: AsyncSession = Depends(get_session)):
    return await _browse(session, await ytmusic.playlist(playlist_id), "tracks")


@router.post("/analyze/{track_id}", status_code=202)
async def analyze(track_id: str):
    check_video_id(track_id)
    if state.worker is None:
        raise HTTPException(status_code=503, detail="Analysis worker not running")
    state.worker.enqueue(track_id, paced=False)
    return {"queued": track_id, "queue_size": state.worker.queue.qsize()}
