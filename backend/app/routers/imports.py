import asyncio
import json
import uuid

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db import get_session
from app.models import ImportJob
from app.services import importer
from app.utils import extract_playlist_id, is_youtube_url

router = APIRouter(prefix="/import", tags=["import"])

MAX_UPLOAD_BYTES = 200 * 1024 * 1024
_tasks: set[asyncio.Task] = set()


def serialize_job(job: ImportJob) -> dict:
    return {
        "id": job.id,
        "kind": job.kind,
        "status": job.status,
        "message": job.message,
        "total": job.total,
        "processed": job.processed,
        "result": json.loads(job.result) if job.result else None,
        "created_at": job.created_at.isoformat(),
        "finished_at": job.finished_at.isoformat() if job.finished_at else None,
    }


@router.post("/youtube", status_code=202)
async def import_youtube(
    file: UploadFile | None = File(default=None, description="Google Takeout ZIP or watch-history.json"),
    url: str | None = Form(default=None, description="Public/unlisted YouTube or YouTube Music playlist URL"),
    session: AsyncSession = Depends(get_session),
):
    job_id = uuid.uuid4().hex
    if file is not None:
        data = await file.read(MAX_UPLOAD_BYTES + 1)
        if len(data) > MAX_UPLOAD_BYTES:
            raise HTTPException(status_code=413, detail="Upload is larger than 200 MB")
        name = (file.filename or "upload").replace("/", "_")
        (get_settings().imports_dir / f"{job_id}-{name}").write_bytes(data)
        try:
            items = importer.extract_music_plays(importer.load_takeout(data, name))
        except (ValueError, OSError) as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        kind, source = "takeout", name
    elif url:
        if not is_youtube_url(url) or not extract_playlist_id(url):
            raise HTTPException(status_code=400, detail="Use a YouTube or YouTube Music playlist URL (with list=...)")
        try:
            title, items = await importer.playlist_items(url)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Could not read playlist: {exc}") from exc
        kind, source = "playlist", title or url
    else:
        raise HTTPException(status_code=400, detail="Send a Takeout file or a playlist url")
    if not items:
        raise HTTPException(status_code=400, detail="No YouTube Music plays found")

    job = ImportJob(id=job_id, kind=kind, status="queued", total=len(items), message=f"Found {len(items)} tracks")
    session.add(job)
    await session.commit()
    task = asyncio.create_task(importer.run_import(job_id, items, source))
    _tasks.add(task)
    task.add_done_callback(_tasks.discard)
    return serialize_job(job)


@router.get("")
async def list_jobs(session: AsyncSession = Depends(get_session)):
    rows = await session.execute(select(ImportJob).order_by(ImportJob.created_at.desc()).limit(20))
    return {"jobs": [serialize_job(job) for job in rows.scalars()]}


@router.get("/{job_id}")
async def get_job(job_id: str, session: AsyncSession = Depends(get_session)):
    job = await session.get(ImportJob, job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="Import job not found")
    return serialize_job(job)
