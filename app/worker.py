"""Moves clicks from the queue in Redis to the database, so visitors never wait for it."""

import logging
import signal
import time
from collections import Counter

from psycopg import OperationalError
from psycopg_pool import PoolTimeout
from redis import Redis, RedisError

from app.storage import CLICKS, Database, connect_cache

log = logging.getLogger("worker")


def save_clicks(database: Database, cache: Redis, wait: float = 2) -> int:
    """Waits for a click, then saves it together with any others in the queue."""
    first = cache.blpop(CLICKS, timeout=wait)
    if first is None:
        return 0
    codes = [first[1], *(cache.lpop(CLICKS, 500) or [])]
    try:
        database.add_clicks(Counter(codes))
    except (OperationalError, PoolTimeout):
        cache.lpush(CLICKS, *codes)  # Put them back, and try again later.
        raise
    return len(codes)


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    running = True

    def stop(*_) -> None:
        nonlocal running
        running = False

    # Docker sends SIGTERM first. Finish the current batch, then stop.
    signal.signal(signal.SIGTERM, stop)
    database, cache = Database(), connect_cache()
    log.info("Worker started")
    while running:
        try:
            if saved := save_clicks(database, cache):
                log.info("Saved %s clicks", saved)
        except (RedisError, OperationalError, PoolTimeout) as error:
            log.warning("Trying again in 2 seconds: %s", error)
            time.sleep(2)
    log.info("Worker stopped")


if __name__ == "__main__":
    main()
