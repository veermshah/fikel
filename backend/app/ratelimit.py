import asyncio
import random
import time

from app.config import get_settings


class RateLimiter:
    """Spaces calls at least `1 / rate_per_second` apart, across all coroutines."""

    def __init__(self, rate_per_second: float):
        self.interval = 1.0 / rate_per_second if rate_per_second > 0 else 0.0
        self._lock = asyncio.Lock()
        self._next_allowed = 0.0

    async def wait(self) -> None:
        async with self._lock:
            now = time.monotonic()
            if self._next_allowed > now:
                await asyncio.sleep(self._next_allowed - now)
            self._next_allowed = max(time.monotonic(), self._next_allowed) + self.interval


async def jitter() -> None:
    """Randomized delay between background YouTube requests to avoid IP throttling."""
    settings = get_settings()
    low, high = settings.yt_jitter_min, settings.yt_jitter_max
    if high <= 0:
        return
    await asyncio.sleep(random.uniform(low, max(low, high)))
