"""SQLite-backed JSON cache for third-party API responses."""

import json
from datetime import timedelta

from app import db
from app.models import CacheEntry
from app.utils import utcnow

MISS = object()


async def get(key: str):
    async with db.session_scope() as session:
        row = await session.get(CacheEntry, key)
        if row is None or (row.expires_at is not None and row.expires_at < utcnow()):
            return MISS
        return json.loads(row.value)["v"]


async def set(key: str, value, ttl: timedelta | None) -> None:
    async with db.session_scope() as session:
        await session.merge(
            CacheEntry(
                key=key,
                value=json.dumps({"v": value}),
                expires_at=utcnow() + ttl if ttl else None,
            )
        )
        await session.commit()


async def delete(key: str) -> None:
    async with db.session_scope() as session:
        row = await session.get(CacheEntry, key)
        if row is not None:
            await session.delete(row)
            await session.commit()
