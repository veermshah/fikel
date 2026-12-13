# Fikel

Self-hosted music streaming and recommendation app: a Dockerized FastAPI backend (`backend/`) and a native SwiftUI iOS client (`ios-app/`). It runs on free public APIs, with no accounts and no monthly cost.

- **Discovery:** Discover Weekly, Daily Mixes 1–3, On Repeat, and an infinite song radio.
- **Hybrid recommender:** `0.45·graph + 0.35·CLAP cosine + 0.20·artist affinity − recent-play penalty`, with three exploration levels (comfort, discover, deep cuts).
- **Search:** YouTube Music and local tracks, with a MusicBrainz fallback for recordings. Vibe Search uses LAION CLAP embeddings in FAISS, or ListenBrainz genre tags and text search before tracks are indexed.
- **Implicit feedback:** skips, completions, repeats and likes are weighted with a 30-day half-life.
- **Import:** YouTube Music history from Google Takeout (ZIP or `watch-history.json`), or any public/unlisted playlist URL.
- **iOS app:** AVQueuePlayer with preloading, offline downloads with embedded tags and available cover art, synced lyrics (LRCLIB), background audio, Lock Screen and Control Center controls, and optional CarPlay.

See [docs/SPEC.md](docs/SPEC.md) for the full specification and [website/](website/index.html) for the project page.

## Server

Requires Docker.

```bash
docker compose up -d --build                     # CPU / Apple Silicon
docker compose -f docker-compose.yml -f docker-compose.gpu.yml up -d --build   # NVIDIA (needs NVIDIA Container Toolkit)
curl localhost:8000/api/ping
```

All state (SQLite, audio cache, FAISS vectors, CLAP model) lives in `./data`.

| Variable | Default | Purpose |
| --- | --- | --- |
| `FIKEL_PORT` | `8000` | Host port |
| `FIKEL_API_TOKEN` | unset | Require `Authorization: Bearer <token>` (or `?token=`) on all API calls |
| `FIKEL_ENABLE_CLAP` | `true` | Audio embeddings and Vibe Search |
| `FIKEL_DEVICE` | auto | `cuda`, `mps` or `cpu` for CLAP |
| `FIKEL_INSTALL_ML` | `true` | Build arg. Set `false` for a slimmer image without PyTorch/CLAP |

Interactive API docs: `http://localhost:8000/docs`.

### Local development

```bash
cd backend
python3.12 -m venv ../.venv && source ../.venv/bin/activate
pip install -r requirements.txt -r requirements-ml.txt -r requirements-dev.txt
uvicorn app.main:app --reload
python -m pytest
```

Needs `ffmpeg` and `deno` (used by yt-dlp) on `PATH`.

## iOS app

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). Targets iOS 17+.

```bash
cd ios-app
xcodegen generate
open Fikel.xcodeproj
```

In the app, open **Settings** and enter your server address (for example `http://192.168.1.10:8000`, or a Tailscale IP when away from home).

### Sideloading with a free Apple ID

```bash
ios-app/scripts/build-ipa.sh           # writes ios-app/build/Fikel.ipa (unsigned)
```

You can also run [Build unsigned iOS IPA](https://github.com/veermshah/fikel/actions/workflows/build-ipa.yml)
from the repository's Actions tab and download the `Fikel-unsigned` artifact from the completed run.

Install the IPA with Sideloadly, AltStore, or SideStore, which re-sign it with your Apple ID.

### CarPlay

CarPlay is compiled out by default, because the `com.apple.developer.carplay-audio` entitlement can't be used with a free Apple ID. With a paid developer account that has the entitlement:

```bash
ios-app/scripts/build-ipa.sh --carplay
```

This compiles the CarPlay scenes and produces an unsigned IPA. To run it on a device,
sign the app with a provisioning profile that includes the CarPlay audio entitlement
in `Fikel/Resources/CarPlay.entitlements`.

## Disclaimer

Fikel is for personal use. Respect the terms of the services it connects to.

Fikel's source code is available under the [MIT License](LICENSE). Third-party
recordings, lyrics, and artwork remain subject to their respective rights.
