# Fikel: Open-Source Self-Hosted Music Streaming & Recommendation App (Docker Backend + Native iOS Client)

## 1. Objective & Philosophy
Build a complete, zero-cost, self-hosted alternative to Spotify and YouTube Music consisting of:
1. **A Dockerized Python Backend (`backend/`)**: Handles music discovery, collaborative-filtering graph lookups, CLAP audio embeddings, implicit feedback tracking, synced lyrics, YouTube Music audio extraction/caching, and YouTube Music taste import (via Google Takeout JSON/ZIP or playlist URLs).
2. **A Native SwiftUI iOS App (`ios-app/`)**: A polished, dark-mode-first iPhone client supporting offline downloads, background playback, Lock Screen / Control Center (`MPNowPlayingInfoCenter`), toggleable CarPlay templates (`ENABLE_CARPLAY`), synced time-coded lyrics, infinite Song Radio, mood/vibe search, and playlists.

**Do NOT reinvent solved problems from scratch.** Heavily study, adapt, and integrate proven patterns and modules from these open-source repositories:
- **Recommendation Graph & Pipelines**: `metabrainz/troi-recommendation-playground` (ListenBrainz collaborative filtering, artist similarity, and modular recommendation patches) & `LumePart/Explo` (automated weekly playlist generation and track resolution).
- **Audio Embeddings & Sonic Similarity**: `Philippe-Guerrier/pulseflow-ai-offline-music-recommender` (CLAP 512-dim audio/text embeddings + `librosa` acoustic feature extraction + FAISS vector indexing).
- **Audio Extraction, Metadata & Lyrics (100% Free, Zero Paid API Keys)**: `yt-dlp` (YouTube Music audio streams & playlist parsing), `ytmusicapi` (unauthenticated search/browse), `MusicBrainz` API + Cover Art Archive (canonical metadata & artwork), and `LRCLIB` API (`lrclib.net/api` for free time-synced `.lrc` lyrics).

---

## 2. Architecture, Deployment & Rate-Limit Pacing

### Backend (`backend/`)
- **Cross-Platform Docker Portability**:
  - Must run cleanly via `docker compose up --build` across **Apple Silicon (Mac Studio)**, **Windows/Linux with NVIDIA GPU (RTX 5070 Ti, CUDA)**, and **CPU-only cloud VMs**.
  - Provide `docker-compose.yml` (portable CPU/default profile) and `docker-compose.gpu.yml` (NVIDIA CUDA override for accelerated CLAP embedding extraction).
  - Persist all databases, FAISS vector indexes, and cached audio files in mounted `./data/` volumes (`./data/db`, `./data/vectors`, `./data/audio_cache`, `./data/imports`).
- **Tech Stack**:
  - **Framework**: FastAPI (async) + Uvicorn, Pydantic v2, SQLite (WAL mode enabled) via SQLAlchemy / `aiosqlite`.
  - **ML / Audio Stack**: `laion-clap` (or HuggingFace `laion/clap-htsat-unfused` via PyTorch with automatic device detection: `cuda` -> `mps` -> `cpu`), `faiss-cpu`, `librosa`, `soundfile`, `numpy`.
  - **Streaming & Scraping**: `yt-dlp`, `ytmusicapi`, `httpx`.
- **Polite Rate-Limiting & Caching (Critical for Free APIs)**:
  - **MusicBrainz**: Enforce a strict async rate limiter of **1 request/second** and include a compliant `User-Agent` header (`OpenMusicStream/1.0`).
  - **YouTube (`yt-dlp` / `ytmusicapi`)**: Add randomized jitter delays (1–2.5 seconds) between background batch downloads and metadata lookups to avoid IP throttling.
  - **Aggressive SQLite Caching**: Cache all MusicBrainz metadata, ListenBrainz graph lookups, and LRCLIB lyrics locally so repeated requests hit SQLite in milliseconds.

---

## 3. Recommendation Engine Specification (Non-LLM Hybrid Pipeline)
Do **not** use an LLM for recommendations. Implement a fast, deterministic, hybrid recommender inspired by Spotify's architecture:

1. **YouTube / YouTube Music Cold-Start Importer (`POST /api/import/youtube`)**:
   - **Method A (Google Takeout `watch-history.json` or `.zip`)**:
     - Accept an uploaded `.json` or `.zip` archive from Google Takeout (`Takeout/YouTube and YouTube Music/history/watch-history.json`).
     - Parse entries where `header == "YouTube Music"` or music-related `titleUrl` entries. Clean track titles (stripping `"Watched "` prefixes) and extract artist names from `subtitles[0].name` (stripping `" - Topic"`).
     - Deduplicate, count play frequency, resolve top tracks/artists via `ytmusicapi` / MusicBrainz in paced background tasks, and seed initial artist/track affinity scores.
   - **Method B (YouTube / YouTube Music Playlist URL)**:
     - Accept any public or unlisted YouTube / YouTube Music playlist URL, extract tracks via `yt-dlp --flat-playlist`, and seed user taste + audio embeddings.
2. **Candidate Generation (Graph & Collaborative Filtering)**:
   - Query **ListenBrainz** public APIs (similar artists, artist radio, tag-based discovery, and ListenBrainz Labs collaborative filtering endpoints) + **YTMusic** related tracks (`get_watch_playlist`) seeded from the user's top-weighted artists and tracks.
3. **Sonic & Vibe Indexing (CLAP Embeddings)**:
   - Whenever a track is cached or analyzed, extract a 512-dim **CLAP audio embedding** (from a 30-second center crop for speed) plus acoustic stats (`tempo`, `rms_energy`) and store the normalized vector in **FAISS** mapped to `track_id`.
   - Expose a **Vibe / Mood Search** endpoint (`GET /api/search/vibe?q=...`) that encodes text prompts (e.g., *"late night driving synthwave"*, *"high energy workout"*) into a CLAP text vector and runs cosine similarity against indexed tracks + ListenBrainz tag fallback.
4. **Implicit Feedback Loop & Hybrid Scoring (`POST /api/events`)**:
   - Track granular playback telemetry from the iOS app:
     - `play_start`
     - `skip_early` (skipped within first 15s -> strong negative penalty `-0.5`)
     - `skip_mid` (skipped between 15s and 60% -> mild negative `-0.15`)
     - `play_complete` (>80% listened -> strong positive `+1.0`)
     - `repeat` (replayed within 24h -> `+1.5`)
     - `like` / `unlike` (`+2.0` / `-2.0`)
   - Compute a weighted user taste centroid vector in CLAP embedding space (exponentially decayed by recency) and score candidates:
     $$\text{Score} = 0.45 \cdot \text{GraphSimilarity} + 0.35 \cdot \text{CLAP\_CosineSimilarity} + 0.20 \cdot \text{ArtistAffinity} - \text{RecentPlayPenalty}$$
   - Support a tunable `exploration` parameter (`0.0` = Daily Mix / comfort zone, `0.35` = Discover Weekly, `0.7` = deep cuts).
5. **Pre-Built Dynamic Mixes (`GET /api/home`)**:
   - **Discover Weekly**: High exploration (`0.4`), strictly unplayed tracks matching user's taste graph + CLAP profile.
   - **Daily Mixes (1–3)**: Cluster user's favorite tracks by CLAP embeddings (K-Means, `k=3`) to generate 3 distinct mood/genre mixes blending familiar favorites and fresh adjacent tracks.
   - **On Repeat**: Highest recent completion + repeat scores.
   - **Infinite Song Radio (`GET /api/radio/{track_id}`)**: Given any seed track, return a continuous queue of 25 tracks ordered by smooth sonic + graph transitions, dynamically extendable as the user approaches the end of the queue.

---

## 4. Audio Streaming, Caching & Synced Lyrics API
- `GET /api/search?q=...`: Unified search across local cache, YTMusic tracks/albums/artists/playlists, and MusicBrainz metadata.
- `GET /api/stream/{video_id}`: Resolves best audio stream (`m4a`/`opus`) via `yt-dlp`, supports HTTP `Range` headers for instant seeking on iOS `AVPlayer`, and asynchronously caches the audio file to `./data/audio_cache/` while running background CLAP embedding extraction.
- `GET /api/download/{video_id}`: Returns full audio file + embedded metadata/cover art for permanent offline storage on the iPhone.
- `GET /api/lyrics/{track_id}`: Queries **LRCLIB** (`https://lrclib.net`) using track name, artist, album, and duration; caches synced LRC timestamps + plain lyrics in SQLite.
- Full CRUD endpoints for **Playlists** (`/api/playlists`), **Library / Liked Songs** (`/api/library`), and **Tailscale / LAN Connection Health Check** (`GET /api/ping`).

---

## 5. Native iOS Client (`ios-app/`) Specification
Build a clean, dark-mode-first **SwiftUI** app targeting **iOS 17+** using `MVVM` architecture and `SwiftData` for local offline persistence.

### Core Features (Feature Parity with Spotify & YouTube Music)
1. **Home & Discovery Feed**:
   - Quick-pick grid (recent playlists/mixes), **Discover Weekly**, **Daily Mix 1–3**, **On Repeat**, and a **YouTube Takeout / Playlist Importer** sheet (allowing users to pick a Google Takeout `.json`/`.zip` file from iOS Files or paste a YouTube playlist URL).
2. **Search & Vibe Discovery**:
   - Standard instant search (Songs, Artists, Albums, Playlists) + a toggle for **"Vibe Search"** (powered by CLAP text-to-audio similarity).
3. **Full-Featured Audio Player (`AVQueuePlayer` + `AVAssetResourceLoaderDelegate`)**:
   - Gapless-style preloading of the next track in queue.
   - **Infinite Queue**: Automatically fetches more `Song Radio` tracks when `< 3` songs remain in the queue; drag-to-reorder queue UI.
   - **Background Playback & Car Audio Controls**: Configure `AVAudioSession` (`.playback`), full **Lock Screen, Control Center, and Car Dashboard / Steering Wheel** metadata, album artwork, scrub bar, and skip/like commands via `MPRemoteCommandCenter` & `MPNowPlayingInfoCenter` (works automatically over Bluetooth/USB in any car with a free Apple ID).
   - **CarPlay Compatibility & Free-Account Toggle (`ENABLE_CARPLAY`)**:
     - Implement the full `CPTemplateApplicationSceneDelegate` (`CPNowPlayingTemplate`, `CPListTemplate` for Library, Offline Downloads, Daily Mixes, and Discover Weekly) inside `#if ENABLE_CARPLAY` compiler guards.
     - Keep the default build target and GitHub Actions `.ipa` workflow configured **without** the `com.apple.developer.carplay-audio` entitlement so the app sideloads cleanly with a free Apple ID via SideStore.
