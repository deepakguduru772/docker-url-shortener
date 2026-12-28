# Docker URL Shortener

[![CI](https://github.com/deepakguduru772/docker-url-shortener/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/deepakguduru772/docker-url-shortener/actions/workflows/ci.yml)

Turns long web addresses into short links and counts the clicks. The app is small on purpose: the project is about running several containers together safely with Docker Compose.

```mermaid
flowchart LR
  visitor[Visitor] -->|Port 8080| proxy[nginx]
  subgraph front[Front network]
    proxy --> api1[API copy 1]
    proxy --> api2[API copy 2]
  end
  subgraph back[Back network, no internet]
    db[(PostgreSQL)]
    cache[(Redis)]
    worker[Worker]
    backup[Daily backup]
  end
  api1 --> db
  api2 --> db
  api1 --> cache
  api2 --> cache
  cache -->|Queue of clicks| worker
  worker --> db
  db --> backup
```

## Run it

Needs Docker with Compose, on Linux, macOS or WSL.

```bash
bash setup.sh                  # Creates a random database password
docker compose up --build -d   # Starts everything
```

Open http://127.0.0.1:8080/api/docs to create a link, then visit `http://127.0.0.1:8080/<code>`.

```bash
docker compose ps                        # Is everything healthy?
docker compose up -d --scale api=4       # Run more copies of the API
docker compose run --rm backup once      # Back up now
docker compose run --rm backup restore   # Restore the newest backup
docker compose down                      # Stop. Add --volumes to delete the data too
```

## What it shows

| Topic | How it is used here |
|---|---|
| Multi-stage build | The compiler stays in the first stage, so it is not in the final [image](Dockerfile) |
| Networks | Only nginx can be reached from outside. The database has no internet access |
| Volumes | Links and backups stay when containers are deleted |
| Secrets | The database password is a file, not an environment variable |
| Health checks | Each service waits until the ones it needs are ready |
| Scaling | nginx finds new copies of the API by itself |
| Recovery | Docker restarts containers that stop by themselves |
| Least privilege | The app, nginx and Redis do not run as root and cannot change their own files |
| Backups | One a day, kept for a week, with a tested restore |

## Tests

[`test.sh`](test.sh) starts the real containers and checks all of this for every pull request. For example, it stops a copy of the API while visitors keep coming, and deletes every link before restoring the backup.

Running it yourself deletes this project's links and backups, so it asks for `--delete-data` first.

## Choices and limits

- **Clicks are counted in the background.** The API puts them in a Redis queue, so visitors do not wait for the database. The trade-off is that clicks still in the queue are lost if Redis stops.
- **Redis is optional while running.** If it goes down, links keep working from the database, but clicks are not counted.
- **Backups are on the same computer.** They help after a mistake, not after a broken disk. A real service should also copy them somewhere else.
- **No HTTPS and no login.** That is why it only listens on this computer by default.
- **One computer.** For several machines, use Kubernetes, as in [devops-flagship](https://github.com/deepakguduru772/devops-flagship).
