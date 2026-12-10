# Troubleshooting

Problems met while building and running this project, with the evidence that pointed to the cause and the fix. Commands are for the local Docker Compose setup unless stated otherwise.

## Docker and Compose

### Docker commands fail with `failed to connect to the docker API`

- **Symptom:** `failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine ... The system cannot find the file specified` (Windows).
- **Cause:** Docker Desktop's engine is not running yet.
- **Fix:** start Docker Desktop and wait until it shows "Engine running".
- **Note:** when the engine came back, a container with no restart policy showed `Exited (255)` because it stopped with the engine, while a container with `restart: unless-stopped` was started again automatically.

### The API cannot reach PostgreSQL at `localhost` from inside a container

- **Symptom:** `/readyz` returns 503; the logs show connection refused on `localhost:5432`.
- **Cause:** inside a container, `localhost` is the container itself, not the host or other containers.
- **Fix:** put the containers on the same network and use the other container's name as the host. In `compose.yaml` that is the service name, `postgres`.

### The API exits at startup with `Could not parse SQLAlchemy URL`

- **Symptom:** the container stops straight after starting; the logs show `ArgumentError: Could not parse SQLAlchemy URL`.
- **Cause:** a placeholder value was left in `DATABASE_URL`.
- **Fix:** set a valid URL. On Kubernetes, the same mistake shows up as a pod in `CrashLoopBackOff`.

### Telling "dependency down" from "application down"

- `/readyz` returns 503: the API is running, but the database is unreachable.
- The request fails with "could not connect": the API itself is not running. Check `docker compose ps -a` and `docker compose logs api`.

### `/readyz` returns 200 but `/projects` returns 500

- **Evidence:** the API log shows `UndefinedTable: relation "projects" does not exist`. `\dt` in `api_db` finds no tables, while `api_db_test` has them.
- **Cause:** the database volume was new and no migrations had been applied to `api_db`. `/readyz` only checks that the database is reachable (`SELECT 1`), not that the schema exists. The test database had tables because the test suite applies the migrations itself.
- **Fix:** the `migrate` service runs `alembic upgrade head`, and the API starts only after it exits successfully.

### Requests take about 8 seconds to fail while the `postgres` container is stopped

- **Evidence:** `could not translate host name "postgres" to address`. Looking up a name that does not exist from inside the API container took 7.8 seconds to fail.
- **Cause:** Docker's DNS stops resolving a container's name when the container stops. `DB_CONNECT_TIMEOUT` (3 seconds) only applies once the name has been resolved.
- **Impact:** local only. Kubernetes Service names and the RDS endpoint keep resolving while the database is down, so the connect timeout applies there.

## PostgreSQL

### Changes to `POSTGRES_PASSWORD` or the init scripts have no effect

- **Cause:** the `postgres` image applies `POSTGRES_PASSWORD`, `POSTGRES_DB` and the scripts in `/docker-entrypoint-initdb.d` only on the first start with an empty data volume. After that, the data in the volume wins.
- **Fix:** delete the volume and start again with `docker compose down -v`, then `docker compose up -d`. This deletes all data.
- **Related:** during that first start, a temporary server listens only on a Unix socket. The healthcheck uses `pg_isready -h localhost` so that it only passes once the server accepts TCP connections.

## Local tooling (Windows)

### Changes in VS Code are not on disk

- **Symptoms:** empty commits, an "empty" Dockerfile, a README change that was never committed.
- **Cause:** files edited but not saved.
- **Fix:** turn on Auto Save. Check what is on disk with `git status` or `Get-Content`.

### The first command in a new terminal is garbled

- **Symptom:** a command mixed into another, such as `(Set-Exdocker stop ...ionPolicy RemoteSigned)`.
- **Cause:** VS Code types the virtual environment's activation command into a new terminal. Typing at the same time splices the two.
- **Fix:** wait for the `(venv)` prompt before typing.

### `ps -a` fails in PowerShell

- **Symptom:** `A parameter cannot be found that matches parameter name 'a'`.
- **Cause:** in PowerShell, `ps` is an alias for `Get-Process`, which lists Windows processes.
- **Fix:** use `docker compose ps -a` or `docker ps -a`.

### Git commands fail with `not a git repository` in Git Bash

- **Cause:** Git Bash starts in the home directory, not the repository.
- **Fix:** `cd` into the repository first.
