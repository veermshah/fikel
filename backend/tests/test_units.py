import asyncio
import io
import json
import zipfile
from contextlib import AsyncExitStack
from datetime import datetime, timedelta

import numpy as np
import pytest

from app import db
from app.services import cache
from app.services.clustering import kmeans
from app.services.feedback import classify_skip
from app.services.importer import extract_music_plays, load_takeout
from app.services.lyrics import parse_lrc
from app.services.recommender import Pool, diversify, recent_penalty
from app.services.vectors import VectorIndex


def test_classify_skip():
    assert classify_skip(3, 200) == "skip_early"
    assert classify_skip(60, 200) == "skip_mid"
    assert classify_skip(150, 200) == "skip_late"


@pytest.mark.asyncio
async def test_cache_accepts_concurrent_writes_to_a_new_key(tmp_path, monkeypatch):
    monkeypatch.setattr(db, "engine", None)
    monkeypatch.setattr(db, "SessionLocal", None)
    db.init_engine(f"sqlite+aiosqlite:///{tmp_path / 'cache.sqlite3'}")
    try:
        await db.create_all()
        async with AsyncExitStack() as stack:
            for _ in range(5):
                await stack.enter_async_context(db.engine.connect())
        ttl = timedelta(days=1)
        results = await asyncio.gather(*(cache.set("shared", None, ttl) for _ in range(5)), return_exceptions=True)
        for result in results:
            if isinstance(result, Exception):
                raise result
        assert await cache.get("shared") is None
        await cache.set("shared", ["new result"], ttl)
        assert await cache.get("shared") == ["new result"]
    finally:
        await db.dispose()


def entry(video_id, title="Watched Song", artist="Artist - Topic", time="2026-11-01T00:00:00Z", header="YouTube Music"):
    return {"header": header, "title": title, "titleUrl": f"https://music.youtube.com/watch?v={video_id}",
            "subtitles": [{"name": artist}], "time": time}


def test_extract_music_plays_dedupes_and_cleans():
    plays = extract_music_plays([
        entry("aaaaaaaaaa1", time="2026-11-01T00:00:00Z"),
        entry("aaaaaaaaaa1", time="2026-11-03T00:00:00Z"),
        entry("bbbbbbbbbb2", title="Watched Other", artist="Other"),
        {"header": "YouTube", "title": "Watched cat video", "titleUrl": "https://www.youtube.com/watch?v=ccccccccc03"},
        "junk",
    ])
    assert [(p["id"], p["plays"]) for p in plays] == [("aaaaaaaaaa1", 2), ("bbbbbbbbbb2", 1)]
    assert plays[0]["title"] == "Song" and plays[0]["artist"] == "Artist"
    assert plays[0]["last_played"] == datetime(2026, 11, 3)


def test_load_takeout_zip_prefers_music_history():
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr("Takeout/YouTube and YouTube Music/history/watch-history.json", json.dumps([entry("aaaaaaaaaa1")]))
    assert len(load_takeout(buffer.getvalue(), "takeout.zip")) == 1
    with pytest.raises(ValueError):
        load_takeout(b"<html></html>", "watch-history.html")


def test_parse_lrc():
    lines = parse_lrc("[00:01.50]Hello\n[01:02.00]World")
    assert [(round(line["time"], 2), line["text"]) for line in lines] == [(1.5, "Hello"), (62.0, "World")]


def test_recent_penalty():
    now = datetime(2026, 12, 1)
    assert recent_penalty(None, now) == 0
    assert recent_penalty(now - timedelta(hours=1), now) == 0.5
    assert recent_penalty(now - timedelta(hours=12), now) == 0.3
    assert recent_penalty(now - timedelta(days=10), now) == 0


def test_pool_noisy_or_and_diversify():
    pool = Pool()
    pool.add({"id": "x"}, graph=0.5)
    pool.add({"id": "x"}, graph=0.5)
    assert pool.items["x"]["graph"] == pytest.approx(0.75)
    tracks = [{"id": str(i), "artist_key": "same" if i < 5 else str(i)} for i in range(8)]
    picked = diversify(tracks, 6, per_artist=2)
    assert [t["id"] for t in picked] == ["0", "1", "5", "6", "7", "2"]


def test_vector_index_roundtrip(tmp_path):
    index = VectorIndex(tmp_path / "v.faiss", dim=4)
    index.add(1, [1, 0, 0, 0])
    index.add(2, [0, 1, 0, 0])
    index.add(3, [1, 1, 0, 0])
    hits = index.search([1, 0.1, 0, 0], k=2)
    assert [h[0] for h in hits] == [1, 3]
    index.save()
    reloaded = VectorIndex(tmp_path / "v.faiss", dim=4)
    assert reloaded.ntotal == 3
    assert reloaded.search([0, 1, 0, 0], k=1, exclude={2})[0][0] == 3


def test_kmeans_separates_clusters():
    rng = np.random.default_rng(1)
    points = np.vstack([rng.normal(0, 0.05, (10, 3)) + [1, 0, 0], rng.normal(0, 0.05, (10, 3)) + [0, 1, 0]])
    labels, centers = kmeans(points, 2)
    assert len(set(labels[:10])) == 1 and len(set(labels[10:])) == 1 and labels[0] != labels[10]
    assert np.allclose(np.linalg.norm(centers, axis=1), 1)
