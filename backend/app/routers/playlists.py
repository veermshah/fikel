from fastapi import APIRouter, Depends, HTTPException, Query, Response
from sqlalchemy import delete, func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_session
from app.models import Playlist, PlaylistItem, Track
from app.routers.common import require_track
from app.schemas import PlaylistCreate, PlaylistUpdate, TrackIds
from app.services.tracks import serialize_tracks
from app.utils import utcnow

router = APIRouter(prefix="/playlists", tags=["playlists"])


async def _get(session: AsyncSession, playlist_id: int) -> Playlist:
    playlist = await session.get(Playlist, playlist_id)
    if playlist is None:
        raise HTTPException(status_code=404, detail="Playlist not found")
    return playlist


async def _items(session: AsyncSession, playlist_id: int) -> list[Track]:
    rows = await session.execute(
        select(Track)
        .join(PlaylistItem, PlaylistItem.track_id == Track.id)
        .where(PlaylistItem.playlist_id == playlist_id)
        .order_by(PlaylistItem.position)
    )
    return list(rows.scalars())


async def _append(session: AsyncSession, playlist_id: int, track_ids: list[str]) -> None:
    position = await session.scalar(
        select(func.coalesce(func.max(PlaylistItem.position), -1)).where(PlaylistItem.playlist_id == playlist_id)
    )
    for track_id in track_ids:
        await require_track(session, track_id)
        position += 1
        session.add(PlaylistItem(playlist_id=playlist_id, track_id=track_id, position=position))


async def _resolve(session: AsyncSession, track_ids: list[str]) -> None:
    """Fetch metadata for unknown tracks before writing playlist rows.

    Lookups write to the cache on another connection, so commit after each one instead of holding SQLite's write lock.
    """
    for track_id in dict.fromkeys(track_ids):
        await require_track(session, track_id)
        await session.commit()


async def _detail(session: AsyncSession, playlist: Playlist) -> dict:
    tracks = await _items(session, playlist.id)
    return {
        "id": playlist.id,
        "name": playlist.name,
        "description": playlist.description,
        "track_count": len(tracks),
        "updated_at": playlist.updated_at.isoformat(),
        "tracks": await serialize_tracks(session, tracks),
    }


@router.get("")
async def list_playlists(session: AsyncSession = Depends(get_session)):
    rows = await session.execute(
        select(Playlist, func.count(PlaylistItem.id))
        .outerjoin(PlaylistItem, PlaylistItem.playlist_id == Playlist.id)
        .group_by(Playlist.id)
        .order_by(Playlist.updated_at.desc())
    )
    playlists = []
    for playlist, count in rows.all():
        first = await session.scalar(
            select(Track).join(PlaylistItem, PlaylistItem.track_id == Track.id)
            .where(PlaylistItem.playlist_id == playlist.id).order_by(PlaylistItem.position).limit(1)
        )
        playlists.append(
            {
                "id": playlist.id,
                "name": playlist.name,
                "description": playlist.description,
                "track_count": count,
                "artwork_url": (first.thumbnail or first.cover_url) if first else None,
                "updated_at": playlist.updated_at.isoformat(),
            }
        )
    return {"playlists": playlists}


@router.post("", status_code=201)
async def create_playlist(body: PlaylistCreate, session: AsyncSession = Depends(get_session)):
    await _resolve(session, body.track_ids)
    playlist = Playlist(name=body.name, description=body.description)
    session.add(playlist)
    await session.flush()
    await _append(session, playlist.id, body.track_ids)
    await session.commit()
    return await _detail(session, playlist)


@router.get("/{playlist_id}")
async def get_playlist(playlist_id: int, session: AsyncSession = Depends(get_session)):
    return await _detail(session, await _get(session, playlist_id))


@router.patch("/{playlist_id}")
async def update_playlist(playlist_id: int, body: PlaylistUpdate, session: AsyncSession = Depends(get_session)):
    await _resolve(session, body.track_ids or [])
    playlist = await _get(session, playlist_id)
    if body.name is not None:
        playlist.name = body.name
    if body.description is not None:
        playlist.description = body.description
    if body.track_ids is not None:
        await session.execute(delete(PlaylistItem).where(PlaylistItem.playlist_id == playlist_id))
        await _append(session, playlist_id, body.track_ids)
    playlist.updated_at = utcnow()
    await session.commit()
    return await _detail(session, playlist)


@router.delete("/{playlist_id}", status_code=204)
async def delete_playlist(playlist_id: int, session: AsyncSession = Depends(get_session)):
    await session.delete(await _get(session, playlist_id))
    await session.commit()
    return Response(status_code=204)


@router.post("/{playlist_id}/tracks")
async def add_tracks(playlist_id: int, body: TrackIds, session: AsyncSession = Depends(get_session)):
    await _resolve(session, body.track_ids)
    playlist = await _get(session, playlist_id)
    await _append(session, playlist_id, body.track_ids)
    playlist.updated_at = utcnow()
    await session.commit()
    return await _detail(session, playlist)


@router.delete("/{playlist_id}/tracks/{track_id}")
async def remove_track(
    playlist_id: int,
    track_id: str,
    index: int | None = Query(default=None, ge=0, description="Remove only the entry at this position in the list"),
    session: AsyncSession = Depends(get_session),
):
    playlist = await _get(session, playlist_id)
    if index is None:
        await session.execute(
            delete(PlaylistItem).where(PlaylistItem.playlist_id == playlist_id, PlaylistItem.track_id == track_id)
        )
    else:
        items = list(await session.scalars(
            select(PlaylistItem).where(PlaylistItem.playlist_id == playlist_id).order_by(PlaylistItem.position)
        ))
        if index >= len(items) or items[index].track_id != track_id:
            raise HTTPException(status_code=409, detail="Playlist changed; refresh and try again")
        await session.delete(items[index])
    playlist.updated_at = utcnow()
    await session.commit()
    return await _detail(session, playlist)
