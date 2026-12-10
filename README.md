# K8AWS

A REST API for managing projects and tasks, built with FastAPI and PostgreSQL. It is built to be deployed on Amazon EKS, with infrastructure provisioned by Terraform, CI/CD through GitHub Actions and monitoring in CloudWatch. The application is complete and containerised; the cloud infrastructure is not yet built.

## Status

Done:

- Application: CRUD endpoints for projects and tasks, liveness and readiness endpoints, structured JSON logging
- Database migrations with Alembic
- Test suite (pytest) running against a real PostgreSQL database
- Docker image (`docker/Dockerfile`): slim Python 3.14 base, runs as a non-root user
- Local stack with Docker Compose (`compose.yaml`): API, PostgreSQL with a persistent volume, a one-off migration service, and healthchecks

Planned:

- Kubernetes manifests (Amazon EKS)
- Terraform for AWS infrastructure
- CI/CD with GitHub Actions
- Observability with CloudWatch

## Architecture

Diagram to be added at `docs/architecture.png`.

## Quickstart

Requires Docker (Docker Desktop on Windows and macOS). The [full setup](docs/app-overview.md#local-development) covers running the tests, everyday commands and macOS/Linux equivalents.

PowerShell:

```powershell
Copy-Item .env.example .env
```

Open `.env` and replace `change-me` with your own password in all three places. Do this before the first start: the database keeps the password it was created with.

```powershell
docker compose up -d --build
```

This builds the image, starts PostgreSQL, applies the database migrations and then starts the API. The API runs at http://localhost:8000, with interactive docs at http://localhost:8000/docs. `docker compose ps` shows `postgres` and `api` as `(healthy)` once they are ready.

## Documentation

- [Application overview](docs/app-overview.md): structure, API, configuration, design, migrations, testing, full local setup
- [Decisions](docs/decisions.md): technology choices and the alternatives considered
- [Troubleshooting](docs/troubleshooting.md): problems met so far, with the evidence, cause and fix for each
