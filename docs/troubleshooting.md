# Troubleshooting

Problems met while building and running this project, with the evidence that pointed to the cause and the fix. Commands are for the local Docker Compose setup, except in the Kubernetes section, which uses the local kind cluster described in [kubernetes-local.md](kubernetes-local.md).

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

## Kubernetes (kind)

### Every request to the API fails with `Connection refused`

This was a break-and-fix exercise: the fault was introduced on purpose, and the cause was found from the evidence below.

- **Symptom:** a request from a pod in the cluster fails with `wget: can't connect to remote host (10.96.178.111): Connection refused`. `10.96.178.111` is the address of the `api` Service.
- **Evidence:**
  - `kubectl get pods -n k8aws`: both API pods `0/1 Running` with 0 restarts, and no `postgres-0` pod.
  - `kubectl logs -n k8aws -l app=api`: `readiness check failed: database unreachable`, ending in `connection to server at "postgres" (10.96.81.43), port 5432 failed: Connection refused`. `/readyz` returns 503 and `/healthz` returns 200.
  - `kubectl get statefulset -n k8aws`: `postgres 0/0`.
  - `kubectl get events -n k8aws --sort-by=.lastTimestamp`: `Delete Pod postgres-0 in StatefulSet postgres successful`.
- **Cause:** the PostgreSQL StatefulSet had been scaled to 0 pods. With no pod behind the `postgres` Service, the API's database connections were refused, `/readyz` failed, and Kubernetes marked both API pods as not ready. A Service with no ready pods refuses connections, so every request failed.
- **Fix:** `kubectl apply -k kubernetes/` set the StatefulSet back to the 1 pod in `postgres.yaml`. `postgres-0` came back with its existing data, which is kept on its own volume, and both API pods became ready again without restarting.
- **Note:** liveness (`/healthz`) does not check the database, so Kubernetes did not restart the API pods during the outage. A restart would not have fixed anything. The raw logs are long because each failed readiness check includes a Python traceback; the last line of a traceback is the actual error.

### `kubectl apply` fails with `mapping values are not allowed in this context`

- **Symptom:** `error converting YAML to JSON: yaml: line 8: mapping values are not allowed in this context`.
- **Cause:** a new `strategy:` block in the Deployment was indented by 6 spaces, while `replicas:`, at the same level, had 2. YAML uses indentation to decide what belongs to what.
- **Fix:** indent with spaces only, 2 per level, with keys at the same level in the same column. `kubectl apply --dry-run=server -f kubernetes/api-deployment.yaml` checks a file without changing anything.

### `kubectl apply -k` fails with `The Job "migrate" is invalid`

- **Symptom:** after the image tag was changed, `kubectl apply -k kubernetes/ --dry-run=server` returned `The Job "migrate" is invalid: spec.template: Invalid value: ...`.
- **Cause:** a Job's pod template cannot be changed once the Job exists, and the new tag changes it.
- **Fix:** delete the previous Job before applying a new version: `kubectl delete job migrate -n k8aws --ignore-not-found`. The [deploy steps](kubernetes-local.md#5-deploy) do this.

### Every `kubectl apply` reports `statefulset.apps/postgres configured`

- **Symptom:** the line appears on every apply, even when `postgres.yaml` has not changed.
- **Cause:** Kubernetes stores the StatefulSet's volume claim template with extra fields filled in (`apiVersion`, `kind`, `volumeMode: Filesystem`, `status`). `kubectl apply` compares the file with the stored copy, finds a difference and sends that part again. The result is the same as before.
- **Evidence that nothing changed:** the StatefulSet's `metadata.generation` stayed at 1, it still has a single revision (`kubectl get controllerrevisions -n k8aws`), and `postgres-0` did not restart.
- **Fix:** none needed.

### Removing `replicas` from the Deployment dropped the API to one pod

- **Symptom:** `replicas: 2` was deleted from `api-deployment.yaml`, because the autoscaler now sets the number of pods. The next apply removed one of the two API pods, and a new one started about 10 seconds later.
- **Evidence:** the events `Scaled down replica set api-cc79b6684 from 2 to 1`, then the autoscaler's `New size: 2; reason: Current number of replicas below Spec.MinReplicas`.
- **Cause:** `kubectl apply` removed the `replicas` field from the Deployment, and a Deployment without one runs 1 pod. The autoscaler then raised it back to its minimum of 2.
- **Impact:** happens once, at the apply that removes the field.

## Local tooling (Windows)

### Changes in VS Code are not on disk

- **Symptoms:** empty commits, an "empty" Dockerfile, a README change that was never committed, and `kubectl apply` reporting `deployment.apps/api unchanged` after a line had been deleted.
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
