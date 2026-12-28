import pytest
from fakeredis import FakeRedis, FakeServer
from fastapi.testclient import TestClient
from psycopg import OperationalError

from app.api import create_app
from app.storage import CLICKS
from app.worker import save_clicks


class FakeDatabase:
    """Stands in for PostgreSQL. test.sh checks the real one."""

    def __init__(self):
        self.links = {}
        self.lookups = 0
        self.broken = False

    def ping(self):
        pass

    def create(self, url):
        code = f"code{len(self.links) + 1}"
        self.links[code] = {"code": code, "url": url, "clicks": 0}
        return code

    def find(self, code):
        self.lookups += 1
        return self.links.get(code)

    def add_clicks(self, clicks):
        if self.broken:
            raise OperationalError("database is down")
        for code, count in clicks.items():
            self.links[code]["clicks"] += count


@pytest.fixture
def database():
    return FakeDatabase()


@pytest.fixture
def server():
    return FakeServer()


@pytest.fixture
def cache(server):
    return FakeRedis(server=server, decode_responses=True)


@pytest.fixture
def client(database, cache):
    return TestClient(create_app(database, cache), follow_redirects=False)


def shorten(client, url="https://example.com/a?b=1"):
    response = client.post("/api/links", json={"url": url})
    assert response.status_code == 201
    return response.json()["code"]


def test_short_link_redirects(client):
    response = client.get(f"/{shorten(client)}")
    assert response.status_code == 302
    assert response.headers["location"] == "https://example.com/a?b=1"


def test_unknown_link_is_not_found(client):
    assert client.get("/missing").status_code == 404
    assert client.get("/api/links/missing").status_code == 404


@pytest.mark.parametrize("url", ["javascript:alert(1)", "ftp://example.com", "not a url", ""])
def test_unsafe_addresses_are_rejected(client, url):
    assert client.post("/api/links", json={"url": url}).status_code == 422


def test_second_visit_uses_the_cache(client, database):
    code = shorten(client)
    client.get(f"/{code}")
    client.get(f"/{code}")
    assert database.lookups == 1


def test_links_work_without_the_cache(client, server):
    code = shorten(client)
    server.connected = False
    assert client.get(f"/{code}").status_code == 302


def test_worker_saves_clicks(client, database, cache):
    code = shorten(client)
    for _ in range(3):
        client.get(f"/{code}")
    assert save_clicks(database, cache) == 3
    assert client.get(f"/api/links/{code}").json()["clicks"] == 3
    assert save_clicks(database, cache, wait=0.1) == 0


def test_worker_keeps_clicks_when_the_database_is_down(client, database, cache):
    code = shorten(client)
    client.get(f"/{code}")
    client.get(f"/{code}")
    database.broken = True
    with pytest.raises(OperationalError):
        save_clicks(database, cache)
    assert cache.lrange(CLICKS, 0, -1) == [code, code]
