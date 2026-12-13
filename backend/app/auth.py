import secrets

from fastapi import Header, HTTPException, Query

from app.config import get_settings


async def require_token(
    authorization: str | None = Header(default=None),
    x_api_key: str | None = Header(default=None),
    token: str | None = Query(default=None, include_in_schema=False),
) -> None:
    """Optional shared-secret auth. Disabled unless FIKEL_API_TOKEN is set.

    `?token=` is accepted because AVPlayer cannot always attach headers to media requests.
    """
    expected = get_settings().api_token
    if not expected:
        return
    supplied = x_api_key or token
    if not supplied and authorization and authorization.lower().startswith("bearer "):
        supplied = authorization[7:].strip()
    if not supplied or not secrets.compare_digest(supplied, expected):
        raise HTTPException(status_code=401, detail="Invalid or missing API token")
