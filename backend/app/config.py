from functools import lru_cache
from pathlib import Path

from pydantic import field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="FIKEL_", env_file=".env", extra="ignore")

    data_dir: Path = Path("./data")
    api_token: str | None = None
    user_agent: str = "OpenMusicStream/1.0 ( https://github.com/veermshah/fikel )"

    enable_clap: bool = True
    clap_model: str = "laion/clap-htsat-unfused"
    device: str | None = None
    analysis_crop_seconds: float = 30.0

    musicbrainz_rps: float = 1.0
    yt_jitter_min: float = 1.0
    yt_jitter_max: float = 2.5

    prefetch_candidates: int = 8
    home_cache_minutes: int = 360
    enrich_limit: int = 200
    import_analyze_limit: int = 25

    @field_validator("api_token", "device", mode="before")
    @classmethod
    def _blank_to_none(cls, value):
        return value or None

    @property
    def db_path(self) -> Path:
        return self.data_dir / "db" / "fikel.sqlite3"

    @property
    def vectors_dir(self) -> Path:
        return self.data_dir / "vectors"

    @property
    def audio_cache_dir(self) -> Path:
        return self.data_dir / "audio_cache"

    @property
    def imports_dir(self) -> Path:
        return self.data_dir / "imports"

    @property
    def models_dir(self) -> Path:
        return self.data_dir / "models"

    def ensure_dirs(self) -> None:
        for directory in (
            self.db_path.parent,
            self.vectors_dir,
            self.audio_cache_dir,
            self.imports_dir,
            self.models_dir,
        ):
            directory.mkdir(parents=True, exist_ok=True)


@lru_cache
def get_settings() -> Settings:
    return Settings()
