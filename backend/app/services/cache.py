"""SQLite-backed JSON cache for third-party API responses."""

import json
from datetime import timedelta

from sqlalchemy.dialects.sqlite import insert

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
    entry = insert(CacheEntry).values(
        key=key,
        value=json.dumps({"v": value}),
        expires_at=utcnow() + ttl if ttl else None,
    )
    async with db.session_scope() as session:
        await session.execute(
            entry.on_conflict_do_update(
                index_elements=[CacheEntry.key],
                set_={"value": entry.excluded.value, "expires_at": entry.excluded.expires_at},
            )
        )
        await session.commit()


async def delete(key: str) -> None:
    async with db.session_scope() as session:
        row = await session.get(CacheEntry, key)
        if row is not None:
            await session.delete(row)
            await session.commit()
