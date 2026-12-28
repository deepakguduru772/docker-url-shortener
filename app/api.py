"""The web API: creates short links and sends visitors to the real address."""

import logging
import socket

from fastapi import FastAPI, HTTPException
from fastapi.responses import RedirectResponse
from pydantic import BaseModel, HttpUrl
from redis import Redis, RedisError

from app.storage import CLICKS, Database, connect_cache

log = logging.getLogger("uvicorn.error")


class NewLink(BaseModel):
    url: HttpUrl  # Only http and https addresses, up to 2083 characters.


class Link(BaseModel):
    code: str
    url: str
    clicks: int


def create_app(database: Database | None = None, cache: Redis | None = None) -> FastAPI:
    app = FastAPI(title="URL shortener", docs_url="/api/docs", openapi_url="/api/openapi.json")
    database = database or Database()
    cache = cache or connect_cache()

    @app.get("/health")
    def health() -> dict[str, str]:
        database.ping()
        return {"status": "ok", "host": socket.gethostname()}

    @app.post("/api/links", status_code=201)
    def create_link(body: NewLink) -> Link:
        url = str(body.url)
        return Link(code=database.create(url), url=url, clicks=0)

    @app.get("/api/links/{code}")
    def show_link(code: str) -> Link:
        link = database.find(code)
        if link is None:
            raise HTTPException(status_code=404, detail="Link not found")
        return Link(**link)

    @app.get("/{code}")
    def visit(code: str) -> RedirectResponse:
        url = cached_url(code)
        if url is None:
            url = show_link(code).url
            remember(code, url)
        count_click(code)
        # 302 is temporary, so browsers come back and every click is counted.
        return RedirectResponse(url, status_code=302)

    # Redis only makes things faster. If it is down, links must keep working.
    def cached_url(code: str) -> str | None:
        try:
            return cache.get(f"link:{code}")
        except RedisError:
            log.warning("Cache is not available, using the database")
            return None

    def remember(code: str, url: str) -> None:
        try:
            cache.set(f"link:{code}", url, ex=3600)
        except RedisError:
            pass  # Already logged.

    def count_click(code: str) -> None:
        try:
            cache.rpush(CLICKS, code)
        except RedisError:
            log.warning("A click on %s was not counted", code)

    return app
