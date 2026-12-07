"""Cold-start import of YouTube / YouTube Music taste: Google Takeout history or a playlist URL."""

import io
import json
import logging
import zipfile
from collections import Counter
from datetime import datetime

from sqlalchemy import select

from app import db
from app.config import get_settings
from app.models import Artist, Event, ImportJob
from app.services import musicbrainz, ytdlp, ytmusic
from app.services.feedback import import_weight
from app.services.tracks import upsert_track
from app.state import state
from app.utils import artist_key, clean_artist, extract_video_id, to_naive_utc, utcnow

log = logging.getLogger(__name__)

TOP_ARTISTS_FOR_MBID = 25
MAX_HISTORY_BYTES = 512 * 1024 * 1024


def load_takeout(data: bytes, filename: str = "") -> list:
    if filename.lower().endswith(".zip") or data[:2] == b"PK":
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            names = [n for n in archive.namelist() if n.lower().endswith("watch-history.json")]
            if not names:
                raise ValueError(
                    "No watch-history.json found in the archive. In Google Takeout, choose JSON (not HTML) for history."
                )
            names.sort(key=lambda n: ("music" not in n.lower(), len(n)))
            if archive.getinfo(names[0]).file_size > MAX_HISTORY_BYTES:
                raise ValueError("watch-history.json is larger than 512 MB")
            data = archive.read(names[0])
    try:
        entries = json.loads(data.decode("utf-8-sig"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError("watch-history.json is not valid JSON") from exc
    if not isinstance(entries, list):
        raise ValueError("watch-history.json should contain a JSON list")
    return entries


def _parse_time(value: str | None) -> datetime | None:
    if not value:
        return None
    try:
        return to_naive_utc(datetime.fromisoformat(value.replace("Z", "+00:00")))
    except ValueError:
        return None


def extract_music_plays(entries: list) -> list[dict]:
    """Aggregate YouTube Music plays by video id, most-played first."""
    counts: Counter[str] = Counter()
    info: dict[str, dict] = {}
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        url = entry.get("titleUrl") or ""
        if entry.get("header") != "YouTube Music" and "music.youtube.com" not in url:
            continue
        video_id = extract_video_id(url)
        if not video_id:
            continue
        title = entry.get("title") or ""
        if title.startswith("Watched "):
            title = title[len("Watched "):]
        subtitles = entry.get("subtitles") or []
        artist = clean_artist(subtitles[0].get("name")) if subtitles and isinstance(subtitles[0], dict) else ""
        played_at = _parse_time(entry.get("time"))
        counts[video_id] += 1
        current = info.setdefault(video_id, {"id": video_id, "title": title, "artist": artist, "last_played": played_at})
        if played_at and (current["last_played"] is None or played_at > current["last_played"]):
            current["last_played"] = played_at
    return [{**info[vid], "plays": plays} for vid, plays in counts.most_common()]


async def seed_tracks(items: list[dict], source: str) -> dict:
    """Create tracks + weighted `import` events (dated at the last play so recency decay applies)."""
    artists: Counter[str] = Counter()
    names: dict[str, str] = {}
    async with db.session_scope() as session:
        for item in items:
            await upsert_track(session, {k: v for k, v in item.items() if k in ("id", "title", "artist", "primary_artist", "duration")})
            plays = item.get("plays", 1)
            session.add(
                Event(
                    track_id=item["id"],
                    type="import",
                    weight=import_weight(plays),
                    created_at=item.get("last_played") or utcnow(),
                )
            )
            key = artist_key(item.get("primary_artist") or item.get("artist"))
            if key:
                artists[key] += plays
                names.setdefault(key, item.get("primary_artist") or item.get("artist"))
        for key in artists:
            if await session.get(Artist, key) is None:
                session.add(Artist(key=key, name=names[key]))
        await session.commit()
    return {"source": source, "tracks": len(items), "artists": len(artists), "top_artists": [names[k] for k, _ in artists.most_common(10)]}


async def _update_job(job_id: str, **fields) -> None:
    async with db.session_scope() as session:
        job = await session.get(ImportJob, job_id)
        for name, value in fields.items():
            setattr(job, name, value)
        await session.commit()


async def enrich(job_id: str, items: list[dict]) -> None:
    """Paced background enrichment: YT Music metadata, MusicBrainz artist ids, audio analysis."""
    settings = get_settings()
    top = items[: settings.enrich_limit]
    artist_counts: Counter[str] = Counter()
    for item in items:
        artist_counts[artist_key(item.get("primary_artist") or item.get("artist"))] += item.get("plays", 1)
    artist_keys = [k for k, _ in artist_counts.most_common(TOP_ARTISTS_FOR_MBID) if k]
    await _update_job(job_id, status="running", total=len(top) + len(artist_keys), processed=0)

    processed = 0
    for item in top:
        meta = await ytmusic.song(item["id"], pace=True)
        if meta:
            async with db.session_scope() as session:
                track = await upsert_track(session, meta)
                track.enriched = True
                await session.commit()
        processed += 1
        if processed % 10 == 0:
            await _update_job(job_id, processed=processed)

    for key in artist_keys:
        async with db.session_scope() as session:
            artist = await session.get(Artist, key)
            if artist is not None and not artist.mbid_checked:
                artist.mbid = await musicbrainz.find_artist_mbid(artist.name)
                artist.mbid_checked = True
                await session.commit()
        processed += 1
        await _update_job(job_id, processed=processed)

    if state.worker:
        for item in items[: settings.import_analyze_limit]:
            state.worker.enqueue(item["id"], paced=True)


async def run_import(job_id: str, items: list[dict], source: str) -> None:
    try:
        summary = await seed_tracks(items, source)
        await _update_job(job_id, result=json.dumps(summary), message=f"Imported {summary['tracks']} tracks")
        await enrich(job_id, items)
        await _update_job(job_id, status="done", finished_at=utcnow())
    except Exception as exc:
        log.exception("Import %s failed", job_id)
        await _update_job(job_id, status="failed", message=str(exc), finished_at=utcnow())


async def playlist_items(url: str) -> tuple[str | None, list[dict]]:
    title, entries = await ytdlp.flat_playlist(url)
    return title, [{**e, "plays": 1} for e in entries]

