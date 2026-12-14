"""Application configuration loaded from environment variables and .env files."""

from __future__ import annotations

import os
from functools import lru_cache
from pathlib import Path
from typing import Literal

from pydantic_settings import BaseSettings, SettingsConfigDict

BACKEND_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ENV_FILE = BACKEND_ROOT / ".env"


class Settings(BaseSettings):
    """Runtime settings for the Browser Reader backend."""

    model_config = SettingsConfigDict(
        env_file=(str(DEFAULT_ENV_FILE), ".env"),
        env_file_encoding="utf-8",
        extra="ignore",
    )

    firecrawl_api_key: str = ""
    firecrawl_base_url: str = "https://api.firecrawl.dev/v1"

    phonon_model: str = "hf://gradium/phonon-31m-en"
    phonon_model_dir: str = ""
    phonon_offline: bool = True
    phonon_lang: str = "en"
    phonon_quant: str = "q8"
    phonon_voice: str = "Easton"
    phonon_sample_rate: int = 24000

    reader_tts_model: str = "gradium/phonon-31m-en"
    reader_tts_device: Literal["auto", "cpu", "cuda", "metal", "mps"] = "auto"

    host: str = "127.0.0.1"
    port: int = 8765

    @property
    def firecrawl_configured(self) -> bool:
        return bool(self.firecrawl_api_key and self.firecrawl_api_key.strip())

    @property
    def resolved_model_dir(self) -> Path | None:
        raw = (self.phonon_model_dir or "").strip()
        if not raw:
            return None
        return Path(raw).expanduser().resolve()

    @property
    def hf_repo_id(self) -> str:
        """Extract Hugging Face repo_id (e.g. 'gradium/phonon-31m-en') from phonon_model."""
        model = (self.phonon_model or "").strip()
        if model.startswith("hf://"):
            return model[len("hf://") :].strip("/")
        return model

    def apply_offline_env(self) -> None:
        """Enforce Hugging Face offline environment variables when PHONON_OFFLINE is enabled."""
        if self.phonon_offline:
            os.environ["HF_HUB_OFFLINE"] = "1"
            os.environ["TRANSFORMERS_OFFLINE"] = "1"


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    """Return cached settings instance."""
    return Settings()


def reload_settings() -> Settings:
    """Clear settings cache and reload from environment/.env."""
    get_settings.cache_clear()
    return get_settings()
