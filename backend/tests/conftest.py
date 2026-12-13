import pytest
from fastapi.testclient import TestClient


def fake_track(video_id: str, artist: str = "Artist A") -> dict:
    return {"id": video_id, "title": f"Song {video_id}", "artist": artist, "primary_artist": artist, "duration": 200.0}


RELATED = [fake_track(f"related{i:04d}", artist=f"Artist {chr(66 + i % 4)}") for i in range(12)]


@pytest.fixture
def client(tmp_path, monkeypatch):
    """App wired to a temp data dir with all network-backed services stubbed out."""
    monkeypatch.setenv("FIKEL_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("FIKEL_ENABLE_CLAP", "false")
    monkeypatch.delenv("FIKEL_API_TOKEN", raising=False)
    from app.config import get_settings

    get_settings.cache_clear()

    from app.services import musicbrainz, ytmusic
    from app.services.analysis import AnalysisWorker

    async def song(video_id, pace=False):
        return fake_track(video_id)

    async def watch_playlist(video_id, limit=25, pace=False):
        return RELATED[:limit]

    async def find_artist_mbid(name):
        return None

    async def search_recordings(query, limit=10):
        return []

    monkeypatch.setattr(ytmusic, "song", song)
    monkeypatch.setattr(ytmusic, "watch_playlist", watch_playlist)
    monkeypatch.setattr(musicbrainz, "find_artist_mbid", find_artist_mbid)
    monkeypatch.setattr(musicbrainz, "search_recordings", search_recordings)
    monkeypatch.setattr(AnalysisWorker, "enqueue", lambda self, *args, **kwargs: None)

    from app.main import app

    with TestClient(app) as test_client:
        yield test_client
    get_settings.cache_clear()
