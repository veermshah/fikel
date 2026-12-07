"""Hybrid recommender: graph (YT Music + ListenBrainz) x CLAP audio similarity x artist affinity.

score = 0.45 * graph + 0.35 * clap + 0.20 * affinity - recent_play_penalty

`exploration` (0 = comfort zone, 0.35 = discovery, 0.7 = deep cuts) shifts the affinity term from
"artists you already play" toward "artists you have never played", and turns familiar tracks from a
bonus into a penalty.
"""

import asyncio
import logging
import math
import random
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta

import numpy as np
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.models import Artist, Embedding, Event, Track
from app.services import cache, listenbrainz, musicbrainz, ytmusic
from app.services.clustering import kmeans
from app.services.tracks import serialize_tracks, upsert_many
from app.state import state
from app.utils import artist_key, utcnow

log = logging.getLogger(__name__)

W_GRAPH, W_CLAP, W_AFFINITY = 0.45, 0.35, 0.20
HALF_LIFE_DAYS = 30.0
DISLIKE_THRESHOLD = -0.4
MAX_PER_ARTIST = 3
RECENT_PENALTIES = ((6, 0.5), (24, 0.3), (72, 0.1))  # (hours since last play, penalty)
MB_LOOKUPS_PER_REQUEST = 3


def recent_penalty(last_played: datetime | None, now: datetime) -> float:
    if last_played is None:
        return 0.0
    hours = (now - last_played).total_seconds() / 3600
    return next((penalty for limit, penalty in RECENT_PENALTIES if hours < limit), 0.0)


@dataclass
class Taste:
    track_scores: dict[str, float] = field(default_factory=dict)
    artist_affinity: dict[str, float] = field(default_factory=dict)
    artist_names: dict[str, str] = field(default_factory=dict)
    track_artist: dict[str, str] = field(default_factory=dict)
    last_played: dict[str, datetime] = field(default_factory=dict)
    recent_plays: dict[str, int] = field(default_factory=dict)

    @property
    def empty(self) -> bool:
        return not any(score > 0 for score in self.track_scores.values())

    def top_tracks(self, n: int) -> list[str]:
        ranked = sorted(self.track_scores.items(), key=lambda kv: kv[1], reverse=True)
        return [track_id for track_id, score in ranked[:n] if score > 0]

    def top_artists(self, n: int) -> list[str]:
        ranked = sorted(self.artist_affinity.items(), key=lambda kv: kv[1], reverse=True)
        return [key for key, score in ranked[:n] if score > 0]

    def disliked(self, track_id: str) -> bool:
        return self.track_scores.get(track_id, 0.0) < DISLIKE_THRESHOLD


async def load_taste(session: AsyncSession, now: datetime | None = None) -> Taste:
    now = now or utcnow()
    rows = await session.execute(
        select(Event.track_id, Event.type, Event.weight, Event.created_at, Track.artist_key, Track.artist).join(
            Track, Track.id == Event.track_id
        )
    )
    taste = Taste()
    scores: dict[str, float] = defaultdict(float)
    month_ago = now - timedelta(days=30)
    for track_id, event_type, weight, created_at, key, artist in rows:
        age_days = max((now - created_at).total_seconds() / 86400, 0.0)
        scores[track_id] += weight * 0.5 ** (age_days / HALF_LIFE_DAYS)
        taste.track_artist[track_id] = key
        if key:
            taste.artist_names.setdefault(key, artist)
        if event_type in ("play_start", "play_complete", "repeat", "skip_early", "skip_mid", "skip_late"):
            if track_id not in taste.last_played or created_at > taste.last_played[track_id]:
                taste.last_played[track_id] = created_at
        if event_type in ("play_complete", "repeat", "import") and created_at >= month_ago:
            taste.recent_plays[track_id] = taste.recent_plays.get(track_id, 0) + 1
    taste.track_scores = dict(scores)

    artist_scores: dict[str, float] = defaultdict(float)
    for track_id, score in scores.items():
        key = taste.track_artist.get(track_id)
        if key:
            artist_scores[key] += score
    scale = max((abs(s) for s in artist_scores.values()), default=0.0)
    taste.artist_affinity = {k: (s / scale if scale else 0.0) for k, s in artist_scores.items()}
    return taste


async def taste_version(session: AsyncSession) -> int:
    count = await session.scalar(select(func.count(Event.id)).where(Event.type != "play_start"))
    return int(count or 0) // 5


class Pool:
    """Candidate tracks with their best graph and CLAP evidence."""

    def __init__(self):
        self.items: dict[str, dict] = {}

    def add(self, track: dict | None, graph: float = 0.0, clap: float | None = None, source: str = "") -> None:
        if not track or not track.get("id"):
            return
        item = self.items.setdefault(track["id"], {"track": track, "graph": 0.0, "clap": None, "sources": set()})
        item["graph"] = 1 - (1 - item["graph"]) * (1 - max(0.0, min(graph, 1.0)))  # noisy-or across seeds
        if clap is not None:
            item["clap"] = clap if item["clap"] is None else max(item["clap"], clap)
        if source:
            item["sources"].add(source)

    def __len__(self) -> int:
        return len(self.items)


async def add_ytm_related(pool: Pool, seed_id: str, weight: float = 1.0, limit: int = 25) -> None:
    related = [t for t in await ytmusic.watch_playlist(seed_id, limit=limit) if t["id"] != seed_id]
    for rank, track in enumerate(related):
        pool.add(track, graph=weight * (1 - 0.5 * rank / max(len(related), 1)), source="ytmusic")


async def add_listenbrainz_related(pool: Pool, artist_mbid: str, weight: float = 0.9, artists: int = 4, per_artist: int = 3) -> None:
    similar = (await listenbrainz.similar_artists(artist_mbid, limit=artists * 2))[:artists]
    semaphore = asyncio.Semaphore(4)

    async def resolve(recording: dict, score: float) -> None:
        async with semaphore:
            track = await ytmusic.resolve(recording["title"], recording["artist"])
        if track:
            track = {**track, "cover_url": recording.get("cover_url"), "recording_mbid": recording.get("recording_mbid")}
            pool.add(track, graph=weight * score, source="listenbrainz")

    jobs = []
    for artist in similar:
        for rank, recording in enumerate(await listenbrainz.top_recordings(artist["mbid"], limit=per_artist)):
            jobs.append(resolve(recording, artist["score"] * (1 - 0.15 * rank)))
    await asyncio.gather(*jobs)


async def artist_mbids(session: AsyncSession, keys: list[str]) -> list[str]:
    """MusicBrainz ids for artist keys; performs at most a few (rate-limited) lookups per call."""
    lookups = 0
    mbids = []
    for key in keys:
        artist = await session.get(Artist, key)
        if artist is None:
            continue
        if not artist.mbid_checked and lookups < MB_LOOKUPS_PER_REQUEST:
            artist.mbid = await musicbrainz.find_artist_mbid(artist.name)
            artist.mbid_checked = True
            lookups += 1
            await session.commit()
        if artist.mbid:
            mbids.append(artist.mbid)
    return mbids


async def embedding_ids(session: AsyncSession, track_ids) -> dict[str, int]:
    track_ids = list(track_ids)
    if not track_ids:
        return {}
    rows = await session.execute(select(Embedding.track_id, Embedding.id).where(Embedding.track_id.in_(track_ids)))
    return dict(rows.all())


async def vectors_for(session: AsyncSession, track_ids) -> dict[str, np.ndarray]:
    if state.index is None:
        return {}
    out = {}
    for track_id, vector_id in (await embedding_ids(session, track_ids)).items():
        vector = state.index.get(vector_id)
        if vector is not None:
            out[track_id] = vector
    return out


def centroid(vectors: list[np.ndarray], weights: list[float] | None = None) -> np.ndarray | None:
    if not vectors:
        return None
    mean = np.average(np.stack(vectors), axis=0, weights=weights)
    norm = np.linalg.norm(mean)
    return mean / norm if norm > 0 else None


async def add_clap_neighbors(session: AsyncSession, pool: Pool, reference: np.ndarray | None, k: int = 30) -> None:
    if reference is None or state.index is None or state.index.ntotal == 0:
        return
    hits = await asyncio.to_thread(state.index.search, reference, k)
    if not hits:
        return
    rows = await session.execute(
        select(Embedding.id, Track).join(Track, Track.id == Embedding.track_id).where(Embedding.id.in_([h[0] for h in hits]))
    )
    tracks = {vector_id: track for vector_id, track in rows.all()}
    for vector_id, similarity in hits:
        track = tracks.get(vector_id)
        if track:
            pool.add(_track_dict(track), graph=0.0, clap=similarity, source="clap")


def _track_dict(track: Track) -> dict:
    return {
        "id": track.id,
        "title": track.title,
        "artist": track.artist,
        "primary_artist": None,
        "artist_key": track.artist_key,
        "album": track.album,
        "duration": track.duration,
        "thumbnail": track.thumbnail,
        "cover_url": track.cover_url,
        "analyzed": track.analyzed,
        "tempo": track.tempo,
        "energy": track.rms_energy,
    }


def _candidate_artist(track: dict) -> str:
    return track.get("artist_key") or artist_key(track.get("primary_artist") or track.get("artist"))


async def score_pool(
    session: AsyncSession,
    pool: Pool,
    taste: Taste,
    exploration: float,
    reference: np.ndarray | None = None,
    exclude: set[str] | None = None,
    rng: random.Random | None = None,
) -> list[dict]:
    exclude = exclude or set()
    rng = rng or random.Random()
    now = utcnow()
    vectors = await vectors_for(session, pool.items) if reference is not None else {}
    scored = []
    for track_id, item in pool.items.items():
        if track_id in exclude or taste.disliked(track_id):
            continue
        track = item["track"]
        key = _candidate_artist(track)
        affinity = taste.artist_affinity.get(key, 0.0)
        if affinity < -0.5:
            continue

        clap = item["clap"]
        if clap is None and track_id in vectors:
            clap = float(np.dot(vectors[track_id], reference))
        familiar_artist = max(affinity, 0.0)
        affinity_term = familiar_artist * (1 - exploration) + (1 - familiar_artist) * exploration
        if clap is None:
            # no audio vector yet: spread CLAP's weight over the remaining signals
            base = (W_GRAPH * item["graph"] + W_AFFINITY * affinity_term) / (W_GRAPH + W_AFFINITY)
        else:
            base = W_GRAPH * item["graph"] + W_CLAP * max(clap, 0.0) + W_AFFINITY * affinity_term

        own = taste.track_scores.get(track_id, 0.0)
        familiarity = (1 - 2 * exploration) * 0.15 * min(own / 3, 1.0) if own > 0 else 0.0
        noise = exploration * 0.15 * rng.random()
        score = base + familiarity + noise - recent_penalty(taste.last_played.get(track_id), now)
        scored.append({**track, "score": round(score, 4), "artist_key": key, "sources": sorted(item["sources"])})
    scored.sort(key=lambda t: t["score"], reverse=True)
    return scored


def diversify(tracks: list[dict], limit: int, per_artist: int = MAX_PER_ARTIST) -> list[dict]:
    counts: dict[str, int] = defaultdict(int)
    picked, overflow = [], []
    for track in tracks:
        key = track.get("artist_key") or ""
        if counts[key] < per_artist:
            counts[key] += 1
            picked.append(track)
        else:
            overflow.append(track)
        if len(picked) >= limit:
            break
    return (picked + overflow)[:limit]


async def _finish(session: AsyncSession, tracks: list[dict]) -> list[dict]:
    """Persist recommended tracks (so events/lyrics work) and serialize them for the client."""
    await upsert_many(session, tracks)
    await session.commit()
    extras = {t["id"]: t.get("score") for t in tracks}
    serialized = await serialize_tracks(session, tracks)
    for item in serialized:
        if extras.get(item["id"]) is not None:
            item["score"] = extras[item["id"]]
    return serialized


def prefetch(tracks: list[dict]) -> None:
    """Background pre-fetcher: cache + analyze the top candidates so they gain CLAP vectors."""
    if state.worker is None:
        return
    for track in tracks[: get_settings().prefetch_candidates]:
        if not track.get("analyzed"):
            state.worker.enqueue(track["id"], paced=True)


async def radio(
    session: AsyncSession,
    track_id: str,
    exploration: float = 0.35,
    limit: int = 25,
    exclude: set[str] | None = None,
    taste: Taste | None = None,
) -> list[dict]:
    """Infinite song radio: call again with the queue so far in `exclude` to keep extending it."""
    taste = taste or await load_taste(session)
    seed = await session.get(Track, track_id)
    pool = Pool()
    jobs = [add_ytm_related(pool, track_id, weight=1.0, limit=50)]
    if seed is not None and seed.artist_key:
        for mbid in await artist_mbids(session, [seed.artist_key]):
            jobs.append(add_listenbrainz_related(pool, mbid, weight=0.8))
    await asyncio.gather(*jobs)

    seed_vectors = await vectors_for(session, [track_id])
    reference = seed_vectors.get(track_id)
    if reference is None:
        reference = await taste_centroid(session, taste)
    await add_clap_neighbors(session, pool, seed_vectors.get(track_id))
    scored = await score_pool(session, pool, taste, exploration, reference, exclude=(exclude or set()) | {track_id})
    result = diversify(scored, limit)
    prefetch(result)
    return await _finish(session, result)


async def taste_centroid(session: AsyncSession, taste: Taste, top: int = 50) -> np.ndarray | None:
    ids = taste.top_tracks(top)
    vectors = await vectors_for(session, ids)
    if not vectors:
        return None
    return centroid(list(vectors.values()), [taste.track_scores[i] for i in vectors])


async def on_repeat(session: AsyncSession, taste: Taste, limit: int = 25) -> list[dict]:
    ranked = sorted(
        (tid for tid, plays in taste.recent_plays.items() if taste.track_scores.get(tid, 0) > 0),
        key=lambda tid: (taste.recent_plays[tid], taste.track_scores[tid]),
        reverse=True,
    )[:limit]
    tracks = [await session.get(Track, tid) for tid in ranked]
    return await serialize_tracks(session, [t for t in tracks if t is not None])


async def discover_weekly(session: AsyncSession, taste: Taste, exploration: float, limit: int = 30) -> list[dict]:
    exploration = max(exploration, 0.35)
    week = utcnow().isocalendar()
    rng = random.Random(f"{week.year}-{week.week}")
    seeds = taste.top_tracks(20)
    seeds = rng.sample(seeds, min(6, len(seeds)))
    pool = Pool()
    jobs = [add_ytm_related(pool, seed, weight=0.9) for seed in seeds]
    for mbid in await artist_mbids(session, taste.top_artists(3)):
        jobs.append(add_listenbrainz_related(pool, mbid, weight=1.0))
    await asyncio.gather(*jobs)
    reference = await taste_centroid(session, taste)
    await add_clap_neighbors(session, pool, reference, k=40)
    known = {tid for tid, score in taste.track_scores.items() if score != 0}
    scored = await score_pool(session, pool, taste, exploration, reference, exclude=known, rng=rng)
    result = diversify(scored, limit, per_artist=2)
    prefetch(result)
    return await _finish(session, result)


async def _mix_groups(session: AsyncSession, taste: Taste, count: int = 3) -> list[list[str]]:
    """Split the listener's favourite tracks into `count` taste clusters (CLAP k-means, else by artist)."""
    top = taste.top_tracks(60)
    vectors = await vectors_for(session, top)
    if len(vectors) >= count * 3:
        ids = list(vectors)
        labels, _ = await asyncio.to_thread(kmeans, np.stack([vectors[i] for i in ids]), count)
        groups = [[ids[j] for j in range(len(ids)) if labels[j] == c] for c in range(count)]
        groups = [sorted(g, key=lambda tid: taste.track_scores[tid], reverse=True) for g in groups if g]
        return sorted(groups, key=lambda g: sum(taste.track_scores[t] for t in g), reverse=True)
    groups = []
    for key in taste.top_artists(count):
        members = [tid for tid in top if taste.track_artist.get(tid) == key]
        if members:
            groups.append(members)
    return groups


async def daily_mixes(session: AsyncSession, taste: Taste, exploration: float, per_mix: int = 25) -> list[dict]:
    day_rng = random.Random(utcnow().date().isoformat())
    mixes = []
    used: set[str] = set()
    for number, members in enumerate(await _mix_groups(session, taste), start=1):
        pool = Pool()
        await asyncio.gather(*(add_ytm_related(pool, seed, weight=0.9) for seed in members[:3]))
        member_vectors = await vectors_for(session, members)
        reference = centroid(list(member_vectors.values()))
        await add_clap_neighbors(session, pool, reference, k=20)
        familiar = math.ceil(per_mix * 0.4 * (1 - exploration))
        for tid in members[: familiar or 1]:
            track = await session.get(Track, tid)
            if track is not None:
                pool.add(_track_dict(track), graph=0.8, source="favourite")
        scored = await score_pool(session, pool, taste, exploration, reference, exclude=used, rng=day_rng)
        tracks = diversify(scored, per_mix)
        used.update(t["id"] for t in tracks)
        names = []
        for t in tracks:
            name = taste.artist_names.get(t["artist_key"]) or t.get("artist")
            if name and name not in names:
                names.append(name)
        prefetch(tracks)
        mixes.append(
            {
                "id": f"daily-{number}",
                "title": f"Daily Mix {number}",
                "subtitle": ", ".join(names[:3]),
                "tracks": await _finish(session, tracks),
            }
        )
    return mixes


async def build_home(session: AsyncSession, exploration: float = 0.35, refresh: bool = False) -> dict:
    exploration = max(0.0, min(exploration, 1.0))
    key = f"home:{exploration:.2f}:{await taste_version(session)}"
    if not refresh:
        hit = await cache.get(key)
        if hit is not cache.MISS:
            return hit

    taste = await load_taste(session)
    if taste.empty:
        return {"exploration": exploration, "needs_import": True, "mixes": [], "generated_at": utcnow().isoformat()}

    mixes = []
    repeat_tracks = await on_repeat(session, taste)
    if repeat_tracks:
        mixes.append({"id": "on-repeat", "title": "On Repeat", "subtitle": "Songs you can't stop playing", "tracks": repeat_tracks})
    try:
        weekly = await discover_weekly(session, taste, exploration)
        if weekly:
            mixes.insert(0, {"id": "discover-weekly", "title": "Discover Weekly", "subtitle": "New music picked for you", "tracks": weekly})
    except Exception:
        log.exception("Discover Weekly failed")
    try:
        mixes.extend(await daily_mixes(session, taste, exploration))
    except Exception:
        log.exception("Daily mixes failed")

    home = {
        "exploration": exploration,
        "needs_import": False,
        "mixes": mixes,
        "top_artists": [taste.artist_names.get(k, k) for k in taste.top_artists(8)],
        "generated_at": utcnow().isoformat(),
    }
    await cache.set(key, home, timedelta(minutes=get_settings().home_cache_minutes))
    await cache.set("home:latest", home, None)
    return home


async def vibe_search(session: AsyncSession, query: str, limit: int = 25) -> list[dict]:
    """Text-to-audio search over analyzed tracks with CLAP's shared embedding space."""
    vector = await asyncio.to_thread(state.encoder.encode_text, query)
    hits = await asyncio.to_thread(state.index.search, vector, limit)
    if not hits:
        return []
    rows = await session.execute(
        select(Embedding.id, Track).join(Track, Track.id == Embedding.track_id).where(Embedding.id.in_([h[0] for h in hits]))
    )
    tracks = dict(rows.all())
    ordered = [(tracks[vid], sim) for vid, sim in hits if vid in tracks]
    serialized = await serialize_tracks(session, [t for t, _ in ordered])
    for item, (_, sim) in zip(serialized, ordered):
        item["similarity"] = round(sim, 4)
    return serialized
