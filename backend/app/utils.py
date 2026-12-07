import re
from datetime import datetime, timezone
from urllib.parse import parse_qs, urlparse

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")
_TOPIC_RE = re.compile(r"\s*-\s*topic$", re.IGNORECASE)
_TITLE_NOISE_RE = re.compile(
    r"\s*[\(\[][^\)\]]*\b(official|video|audio|lyrics?|visualizer|music video|hd|hq|4k|remaster(ed)?)\b[^\)\]]*[\)\]]",
    re.IGNORECASE,
)
_LUCENE_SPECIAL = re.compile(r'([+\-!(){}\[\]^"~*?:\\/]|&&|\|\|)')


def utcnow() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


def to_naive_utc(value: datetime) -> datetime:
    if value.tzinfo is not None:
        value = value.astimezone(timezone.utc).replace(tzinfo=None)
    return value


def is_video_id(value: str | None) -> bool:
    return bool(value) and bool(VIDEO_ID_RE.match(value))


def clean_artist(name: str | None) -> str:
    return _TOPIC_RE.sub("", (name or "").strip()).strip()


def artist_key(name: str | None) -> str:
    return re.sub(r"\s+", " ", clean_artist(name)).casefold()


def clean_title(title: str | None) -> str:
    cleaned = _TITLE_NOISE_RE.sub("", title or "").strip()
    return cleaned or (title or "").strip()


def upscale_thumbnail(url: str | None, size: int = 544) -> str | None:
    if not url:
        return None
    if "googleusercontent.com" in url or "ggpht.com" in url:
        return re.sub(r"=w\d+-h\d+", f"=w{size}-h{size}", url)
    return url


def best_thumbnail(thumbnails) -> str | None:
    if isinstance(thumbnails, dict):
        thumbnails = thumbnails.get("thumbnails") or []
    if not thumbnails:
        return None
    best = max(thumbnails, key=lambda t: (t.get("width") or 0) * (t.get("height") or 0))
    return upscale_thumbnail(best.get("url"))


def parse_duration(value) -> float | None:
    if value is None or value == "":
        return None
    if isinstance(value, (int, float)):
        return float(value)
    parts = str(value).strip().split(":")
    try:
        seconds = 0.0
        for part in parts:
            seconds = seconds * 60 + float(part)
        return seconds
    except ValueError:
        return None


def lucene_escape(value: str) -> str:
    return _LUCENE_SPECIAL.sub(r"\\\1", value)


def extract_video_id(url: str | None) -> str | None:
    if not url:
        return None
    if is_video_id(url):
        return url
    parsed = urlparse(url)
    if parsed.hostname and parsed.hostname.endswith("youtu.be"):
        candidate = parsed.path.lstrip("/").split("/")[0]
        return candidate if is_video_id(candidate) else None
    candidate = (parse_qs(parsed.query).get("v") or [None])[0]
    return candidate if is_video_id(candidate) else None


YOUTUBE_HOSTS = {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"}


def is_youtube_url(url: str | None) -> bool:
    if not url:
        return False
    parsed = urlparse(url)
    return parsed.scheme in ("http", "https") and (parsed.hostname or "").lower() in YOUTUBE_HOSTS


def extract_playlist_id(url: str | None) -> str | None:
    if not url:
        return None
    return (parse_qs(urlparse(url).query).get("list") or [None])[0]
