"""Links live in PostgreSQL. Redis keeps copies of popular links and a queue of clicks."""

import os
import secrets
import string
from collections.abc import Mapping
from pathlib import Path

from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool
from redis import Redis

ALPHABET = string.ascii_letters + string.digits
CLICKS = "clicks"


def connect_cache() -> Redis:
    return Redis.from_url(
        os.environ["REDIS_URL"], decode_responses=True, socket_connect_timeout=1, socket_timeout=5
    )


class Database:
    def __init__(self) -> None:
        # Docker puts the password in a file, so it never shows up in the container's settings.
        password = Path(os.environ["DB_PASSWORD_FILE"]).read_text().strip()
        self._pool = ConnectionPool(
            kwargs={
                "host": os.environ["DB_HOST"],
                "dbname": "links",
                "user": "app",
                "password": password,
                "row_factory": dict_row,
            },
            min_size=1,
            max_size=5,
            timeout=5,
            check=ConnectionPool.check_connection,  # Replaces connections lost in a restart.
            open=True,
        )

    def ping(self) -> None:
        with self._pool.connection() as connection:
            connection.execute("SELECT 1")

    def create(self, url: str) -> str:
        while True:
            code = "".join(secrets.choice(ALPHABET) for _ in range(7))
            with self._pool.connection() as connection:
                created = connection.execute(
                    "INSERT INTO links (code, url) VALUES (%s, %s) ON CONFLICT DO NOTHING",
                    (code, url),
                )
                if created.rowcount:  # Otherwise the code was taken, so try another one.
                    return code

    def find(self, code: str) -> dict | None:
        with self._pool.connection() as connection:
            return connection.execute(
                "SELECT code, url, clicks FROM links WHERE code = %s", (code,)
            ).fetchone()

    def add_clicks(self, clicks: Mapping[str, int]) -> None:
        with self._pool.connection() as connection, connection.cursor() as cursor:
            cursor.executemany(
                "UPDATE links SET clicks = clicks + %s WHERE code = %s",
                [(count, code) for code, count in sorted(clicks.items())],
            )
