TRACK = "aaaaaaaaaa1"
OTHER = "bbbbbbbbbb2"


def test_ping(client):
    body = client.get("/api/ping").json()
    assert body["status"] == "ok"
    assert body["clap"]["enabled"] is False


def test_token_required_when_configured(client, monkeypatch):
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "api_token", "s3cret")
    assert client.get("/api/library").status_code == 401
    assert client.get("/api/library", headers={"Authorization": "Bearer s3cret"}).status_code == 200
    assert client.get("/api/library?token=s3cret").status_code == 200
    assert client.get("/api/ping").status_code == 200


def test_events_skip_classification_and_repeat(client):
    events = [
        {"track_id": TRACK, "type": "skip", "position": 5},
        {"track_id": TRACK, "type": "skip", "position": 30, "duration": 200},
        {"track_id": TRACK, "type": "play_complete"},
        {"track_id": TRACK, "type": "play_complete"},
    ]
    recorded = client.post("/api/events", json={"events": events}).json()["recorded"]
    assert [(e["type"], e["weight"]) for e in recorded] == [
        ("skip_early", -0.5),
        ("skip_mid", -0.15),
        ("play_complete", 1.0),
        ("repeat", 1.5),
    ]


def test_invalid_event(client):
    assert client.post("/api/events", json={"track_id": TRACK, "type": "bogus"}).status_code == 422
    assert client.post("/api/events", json={"track_id": "bad", "type": "like"}).status_code == 400


def test_rejected_offline_batch_can_be_replayed_one_event_at_a_time(client, monkeypatch):
    from app.services import ytmusic

    missing = "missing0001"
    original_song = ytmusic.song

    async def song(video_id, pace=False):
        if video_id != missing:
            return await original_song(video_id, pace=pace)
        return None

    monkeypatch.setattr(ytmusic, "song", song)
    events = [
        {"track_id": TRACK, "type": "like"},
        {"track_id": missing, "type": "like"},
        {"track_id": TRACK, "type": "unlike"},
        {"track_id": OTHER, "type": "like"},
    ]
    assert client.post("/api/events", json={"events": events}).status_code == 404
    assert client.get("/api/library").json()["tracks"] == []

    statuses = [client.post("/api/events", json={"events": [event]}).status_code for event in events]
    assert statuses == [200, 404, 200, 200]
    assert [track["id"] for track in client.get("/api/library").json()["tracks"]] == [OTHER]


def test_library_like_unlike(client):
    client.put(f"/api/library/{TRACK}", json={"id": TRACK, "title": "Given Title", "artist": "Someone"})
    tracks = client.get("/api/library").json()["tracks"]
    assert [(t["id"], t["title"], t["liked"]) for t in tracks] == [(TRACK, "Given Title", True)]
    client.delete(f"/api/library/{TRACK}")
    assert client.get("/api/library").json()["tracks"] == []


def test_playlist_crud(client):
    created = client.post("/api/playlists", json={"name": "Road trip", "track_ids": [TRACK]})
    assert created.status_code == 201
    playlist_id = created.json()["id"]
    added = client.post(f"/api/playlists/{playlist_id}/tracks", json={"track_ids": [OTHER]}).json()
    assert [t["id"] for t in added["tracks"]] == [TRACK, OTHER]
    updated = client.patch(f"/api/playlists/{playlist_id}", json={"name": "Night drive", "track_ids": [OTHER, TRACK]}).json()
    assert updated["name"] == "Night drive"
    assert [t["id"] for t in updated["tracks"]] == [OTHER, TRACK]
    removed = client.delete(f"/api/playlists/{playlist_id}/tracks/{OTHER}").json()
    assert [t["id"] for t in removed["tracks"]] == [TRACK]
    assert client.get("/api/playlists").json()["playlists"][0]["track_count"] == 1
    assert client.delete(f"/api/playlists/{playlist_id}").status_code == 204
    assert client.get(f"/api/playlists/{playlist_id}").status_code == 404


def test_home_cold_start_then_mixes(client):
    assert client.get("/api/home").json()["needs_import"] is True
    client.post(
        "/api/events",
        json={"events": [{"track_id": TRACK, "type": "like"}, {"track_id": TRACK, "type": "play_complete"}]},
    )
    home = client.get("/api/home?refresh=true").json()
    ids = [m["id"] for m in home["mixes"]]
    assert ids[0] == "discover-weekly"
    assert "on-repeat" in ids and "daily-1" in ids
    weekly = home["mixes"][0]["tracks"]
    assert weekly and TRACK not in {t["id"] for t in weekly}
    assert client.get("/api/mix/discover-weekly").json()["tracks"] == weekly


def test_radio_excludes_seed_and_queue(client):
    response = client.get(f"/api/radio/{TRACK}?limit=5&exclude=related0000")
    tracks = response.json()["tracks"]
    assert len(tracks) == 5
    ids = {t["id"] for t in tracks}
    assert TRACK not in ids and "related0000" not in ids
    assert all(t["stream_url"] == f"/api/stream/{t['id']}" for t in tracks)


def test_track_artist_prefers_linked_channel_then_searches_by_name(client, monkeypatch):
    from app.services import ytmusic

    linked = {"videoId": TRACK, "title": "Song", "artists": [{"name": "Linked", "id": "UClinked"}, {"name": "Guest", "id": "UCguest"}]}
    unlinked = {**linked, "artists": [{"name": "Searched Artist"}]}
    seeds = [linked]

    async def watch_playlist(video_id, limit=25, pace=False):
        return [ytmusic.normalize_track(seed) for seed in seeds]

    async def search(query, filter=None, limit=20):
        assert (query, filter) == ("Searched Artist", "artists")
        return [{"browseId": "UCother", "artist": "Other"}, {"browseId": "UCsearched", "artist": "Searched Artist"}]

    monkeypatch.setattr(ytmusic, "watch_playlist", watch_playlist)
    monkeypatch.setattr(ytmusic, "search", search)
    assert client.get(f"/api/tracks/{TRACK}/artist").json() == {"id": "UClinked", "name": "Linked"}
    seeds[0] = unlinked
    assert client.get(f"/api/tracks/{TRACK}/artist").json()["id"] == "UCsearched"
    seeds[0] = {**linked, "artists": [{"name": "Unknown Credit"}]}
    monkeypatch.setattr(ytmusic, "search", lambda *a, **k: _async([{"browseId": "UCother", "artist": "Other"}]))
    assert client.get(f"/api/tracks/{TRACK}/artist").status_code == 404


async def _async(value):
    return value


def test_artist_page_includes_singles_related_artists_and_details(client, monkeypatch):
    from app.services import ytmusic

    page = {
        "name": "Artist",
        "description": "Bio",
        "subscribers": "1.2M",
        "thumbnails": [{"url": "https://img/a.jpg", "width": 900}],
        "songs": {"browseId": "VLsongs", "results": [{"videoId": TRACK, "title": "Song", "artists": [{"name": "Artist"}]}]},
        "albums": {"results": [{"browseId": "MPalbum", "title": "Album", "year": "2024"}, {"title": "No id"}]},
        "singles": {"results": [{"browseId": "MPsingle", "title": "Single", "year": "2025"}]},
        "related": {"results": [{"browseId": "UCfriend", "title": "Friend", "thumbnails": []}]},
    }

    async def cached(key, ttl, method, *args, **kwargs):
        assert method == "get_artist"
        return page

    monkeypatch.setattr(ytmusic, "_cached", cached)
    body = client.get("/api/browse/artist/UCartist").json()
    assert body["songs"][0]["id"] == TRACK
    assert body["songs_playlist_id"] == "VLsongs"
    assert [a["id"] for a in body["albums"]] == ["MPalbum"]
    assert body["singles"][0]["title"] == "Single"
    assert body["related"] == [{"id": "UCfriend", "name": "Friend", "thumbnail": None}]
    assert (body["description"], body["subscribers"]) == ("Bio", "1.2M")


def test_search_includes_local_tracks_and_keeps_remote_categories(client, monkeypatch):
    from app.services import ytmusic

    client.put(f"/api/library/{TRACK}", json={"id": TRACK, "title": "100% Fikel", "artist": "Local Artist"})

    async def search_all(query, limit):
        songs = [{"id": TRACK, "title": "Remote Title"}, {"id": OTHER, "title": "Another song"}]
        return {"songs": songs if query == "100%" else [], "albums": [{"id": "album"}], "artists": [], "playlists": []}

    monkeypatch.setattr(ytmusic, "search_all", search_all)
    combined = client.get("/api/search", params={"q": "100%"}).json()
    assert [(track["id"], track["title"], track["liked"]) for track in combined["songs"]] == [
        (TRACK, "100% Fikel", True), (OTHER, "Another song", False),
    ]
    assert combined["albums"] == [{"id": "album"}]
    local_only = client.get("/api/search", params={"q": "local artist 100%"}).json()
    assert [track["id"] for track in local_only["songs"]] == [TRACK]
    assert client.get("/api/search", params={"q": "%fikel"}).json()["songs"] == []


def test_search_keeps_youtube_ranking_with_matching_local_tracks(client, monkeypatch):
    from app.services import ytmusic

    client.put(f"/api/library/{TRACK}", json={"id": TRACK, "title": "Old Song", "artist": "Same Band"})

    async def search_all(query, limit):
        songs = [{"id": OTHER, "title": "New Song", "artist": "Same Band"}]
        return {"songs": songs, "albums": [], "artists": [], "playlists": []}

    monkeypatch.setattr(ytmusic, "search_all", search_all)
    response = client.get("/api/search", params={"q": "same band", "limit": 1}).json()
    assert [track["id"] for track in response["songs"]] == [OTHER]
    response = client.get("/api/search", params={"q": "same band", "limit": 2}).json()
    assert [track["id"] for track in response["songs"]] == [OTHER, TRACK]


def test_local_search_matches_accented_letters_across_case(client, monkeypatch):
    from app.services import ytmusic

    client.put(f"/api/library/{TRACK}", json={"id": TRACK, "title": "DÉJÀ VU", "artist": "Beyoncé"})

    async def search_all(query, limit):
        return {"songs": [], "albums": [], "artists": [], "playlists": []}

    monkeypatch.setattr(ytmusic, "search_all", search_all)
    response = client.get("/api/search", params={"q": "BEYONCÉ déjà vu"}).json()
    assert [track["id"] for track in response["songs"]] == [TRACK]


def test_search_resolves_musicbrainz_recordings_to_playable_tracks(client, monkeypatch):
    from app.services import musicbrainz, ytmusic

    async def search_all(query, limit):
        return {"songs": [], "albums": [], "artists": [], "playlists": []}

    async def search_recordings(query, limit):
        return [musicbrainz._normalize_recording({
            "id": "recording",
            "title": "First Song",
            "artist-credit": [{"name": "Example Artist", "joinphrase": " feat. "}, {"name": "Guest Artist"}],
            "length": 180_000,
            "releases": [{"id": "release", "title": "First Album"}],
        })]

    async def search_songs(query, limit, pace=False):
        artists = [{"name": "Example Artist"}, {"name": "Guest Artist"}]
        return [ytmusic.normalize_track(track) for track in [
            {"videoId": OTHER, "title": "Different Song", "artists": artists, "duration_seconds": 180},
            {"videoId": "liveVersion", "title": "First Song", "artists": artists, "duration_seconds": 270},
            {"videoId": "soloVersion", "title": "First Song", "artists": artists[:1], "duration_seconds": 180},
            {"videoId": TRACK, "title": "First Song", "artists": artists, "duration_seconds": 182},
        ]]

    monkeypatch.setattr(ytmusic, "search_all", search_all)
    monkeypatch.setattr(musicbrainz, "search_recordings", search_recordings)
    monkeypatch.setattr(ytmusic, "search_songs", search_songs)
    response = client.get("/api/search", params={"q": "First Song"}).json()
    assert len(response["songs"]) == 1
    song = response["songs"][0]
    assert song["stream_url"] == f"/api/stream/{TRACK}"
    assert song["album"] == "First Album"
    assert song["cover_url"] == musicbrainz.cover_art_url("release")


def test_vibe_search_falls_back_to_listenbrainz_tags_then_text(client, monkeypatch):
    from app.services import listenbrainz, ytmusic

    async def recordings_for_tags(tags, count):
        if tags == ["progressive rock"]:
            return [{"title": "Night Drive", "artist": "Example Artist"}]
        if "rock" in tags:
            return [{"title": "Generic Rock", "artist": "Example Artist"}]
        return [{"title": "Night Drive", "artist": "Example Artist"}] if "phonk" in tags else []

    async def search_songs(query, limit):
        if query == "Night Drive Example Artist":
            return [{"id": TRACK, "title": "Night Drive", "artist": "Example Artist"}]
        if query == "Generic Rock Example Artist":
            return [{"id": OTHER, "title": "Generic Rock", "artist": "Example Artist"}]
        return [{"id": OTHER, "title": "Text Result"}]

    monkeypatch.setattr(listenbrainz, "recordings_for_tags", recordings_for_tags)
    monkeypatch.setattr(ytmusic, "search_songs", search_songs)
    exact = client.get("/api/search/vibe", params={"q": "Progressive Rock", "limit": 1}).json()
    assert exact["mode"] == "tags"
    assert [track["id"] for track in exact["tracks"]] == [TRACK]
    tagged = client.get("/api/search/vibe", params={"q": "Aggressive gym phonk"}).json()
    assert tagged["mode"] == "tags"
    assert [track["id"] for track in tagged["tracks"]] == [TRACK]
    text = client.get("/api/search/vibe", params={"q": "unmatched tag"}).json()
    assert text["mode"] == "text"
    assert [track["id"] for track in text["tracks"]] == [OTHER]


def test_import_takeout(client):
    import json

    history = [
        {"header": "YouTube Music", "title": "Watched Song One", "titleUrl": "https://music.youtube.com/watch?v=ccccccccc01",
         "subtitles": [{"name": "Band - Topic"}], "time": "2026-11-01T10:00:00Z"},
        {"header": "YouTube Music", "title": "Watched Song One", "titleUrl": "https://music.youtube.com/watch?v=ccccccccc01",
         "subtitles": [{"name": "Band - Topic"}], "time": "2026-11-02T10:00:00Z"},
        {"header": "YouTube", "title": "Watched a vlog", "titleUrl": "https://www.youtube.com/watch?v=ddddddddd01"},
    ]
    response = client.post(
        "/api/import/youtube", files={"file": ("watch-history.json", json.dumps(history), "application/json")}
    )
    assert response.status_code == 202
    assert response.json()["total"] == 1
    assert client.post("/api/import/youtube").status_code == 400


def test_prepare_only_warms_known_tracks_once(client, monkeypatch, tmp_path):
    from app.routers import media

    warmed = []
    path = tmp_path / 'pick.m4a'

    async def cache(video_id):
        warmed.append(video_id)
        path.write_bytes(b'abcdef')
        return path

    async def no_delay():
        pass

    monkeypatch.setattr(media, 'jitter', no_delay)
    monkeypatch.setattr(media, 'ensure_cached', cache)
    monkeypatch.setattr(media.ytdlp, 'cached_audio_path', lambda key: path if key in warmed else None)
    assert client.post(f'/api/prepare/{TRACK}').status_code == 404
    client.post('/api/events', json={'track_id': TRACK, 'type': 'like'}).raise_for_status()
    for _ in range(2):
        assert client.post(f'/api/prepare/{TRACK}').status_code == 202
    assert warmed == [TRACK]
    response = client.get(f'/api/stream/{TRACK}', headers={'Range': 'bytes=0-1'})
    assert response.status_code == 206
    assert response.content == b'ab'


def test_rapid_like_then_unlike_removes_library_item(client):
    events = [{"track_id": TRACK, "type": action} for action in ("like", "unlike", "like", "unlike")]
    client.post("/api/events", json={"events": events}).raise_for_status()
    assert client.get("/api/library").json()["tracks"] == []
