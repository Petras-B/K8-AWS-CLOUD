### Backend Application Stack Decisions

To satisfy the requirements of a Kubernetes-ready REST API, the following Python libraries were selected after evaluating industry alternatives:

*   **API Framework: FastAPI (`fastapi`)**
    *   **Rationale:** Provides native asynchronous capabilities and automatically generates interactive OpenAPI documentation.
    *   **Rejected Alternatives:** *Flask* lacks native async support and requires multiple plugins for validation. *Django* is monolithic and too heavy for a containerized microservice.

*   **Web Server: Uvicorn (`uvicorn[standard]`)**
    *   **Rationale:** High-performance ASGI server required to execute the asynchronous FastAPI application and listen for network traffic.
    *   **Rejected Alternatives:** *Gunicorn* is a WSGI server that is synchronous by default; it cannot run async FastAPI natively without Uvicorn worker processes.

*   **Data & Config Validation: Pydantic (`pydantic`, `pydantic-settings`)**
    *   **Rationale:** Enforces strict data typing and implements 12-Factor App principles by safely parsing environment variables into application code.
    *   **Rejected Alternatives:** *Marshmallow* requires writing verbose, separate validation schemas instead of utilizing standard Python type hints.

*   **Database ORM: SQLAlchemy (`sqlalchemy`)**
    *   **Rationale:** Industry-standard ORM that maps tables and relationships to Python classes, keeping queries maintainable as the schema grows. Integrates with Alembic for versioned schema migrations. Parameterises queries by default, making SQL injection difficult to introduce accidentally.
    *   **Rejected Alternatives:** *Raw SQL* (with parameterised queries) is safe but becomes hard to maintain across joins, relationships and schema changes, with no migration tooling. *Peewee* has a smaller ecosystem and weaker support for complex relationships and migrations.

*   **Database Driver: Psycopg2 (`psycopg2-binary`)**
    *   **Rationale:** Mature, widely deployed PostgreSQL driver with a simple synchronous model. Because the driver is synchronous, API routes are defined as standard `def` functions, which FastAPI executes in a threadpool so blocking database calls do not stall the event loop. Horizontal scaling is handled by Kubernetes (more pods) rather than in-process concurrency.
    *   **Rejected Alternatives:** *asyncpg* offers higher throughput but requires SQLAlchemy's async engine and async sessions throughout, adding complexity with no meaningful benefit at this project's scale. *psycopg (v3)* supports both sync and async and is the likely upgrade path if async database access becomes necessary.

*   **Testing Suite: Pytest & HTTPX (`pytest`, `httpx`)**
    *   **Rationale:** Pytest provides fixtures for isolated test setup, such as overriding the database dependency. FastAPI's `TestClient` is built on HTTPX and calls the application in-process through the ASGI interface, so endpoint tests run without starting a server. This keeps tests fast and suitable for CI.
    *   **Rejected Alternatives:** *Requests* can only send real HTTP requests over the network, so tests would need a running server, making CI slower and more fragile. *unittest* works but is more verbose, and its fixture handling is less flexible.

### Local Kubernetes Decisions

The Kubernetes manifests were built and tested on a local cluster before moving to AWS. See [kubernetes-local.md](kubernetes-local.md).

*   **Local cluster: kind**
    *   **Rationale:** Runs a multi-node Kubernetes cluster as Docker containers, at no cost. The cluster is defined in a file in the repository (`kubernetes/kind-config.yaml`), and its two worker nodes show pods being spread across nodes.
    *   **Rejected Alternatives:** *Docker Desktop's built-in Kubernetes* is configured through Docker Desktop's settings rather than a file in the repository. *minikube* would also work; kind was chosen for its small configuration file and quick cluster creation.

*   **Local database: PostgreSQL as a StatefulSet**
    *   **Rationale:** A StatefulSet gives the database pod a fixed name (`postgres-0`) and its own volume, which stays when the pod is replaced. On AWS, RDS will replace it, so this manifest is for local use only.
    *   **Rejected Alternatives:** *A Deployment with a volume* gives the pod a new random name each time, and during an update the new pod can start while the old one still holds the volume. *Reaching the Compose database from the cluster* would tie the two local setups together and skip running storage in Kubernetes.

*   **Migrations: a Kubernetes Job, run before the rollout**
    *   **Rationale:** Runs `alembic upgrade head` once per deployment, with the same image as the API, so the migrations always match the code. If it fails, the rollout does not start and the previous version keeps serving.
    *   **Rejected Alternatives:** *Running migrations when the API starts* would run them in every pod at the same time. *An init container* in the API pod has the same problem, and repeats on every restart.

*   **Image tags: Kustomize**
    *   **Rationale:** Built into kubectl (`kubectl apply -k`). `kustomization.yaml` lists the manifests and sets the image tag in one place, which the CI pipeline will update.
    *   **Rejected Alternatives:** *sed* edits the manifests as plain text, which breaks easily. *Helm* adds a templating language and chart structure that this project does not need yet.

*   **Secrets: created with kubectl, not stored in git**
    *   **Rationale:** The database password is read from the untracked `.env` file when the Secrets are created. On EKS, AWS Secrets Manager will be the source.
    *   **Rejected Alternatives:** *Secret manifests in git:* Secret values are only base64-encoded, not encrypted, so anyone with access to the repository would have the password.

*   **Rolling updates: `maxSurge: 1`, `maxUnavailable: 0`**
    *   **Rationale:** Each new pod must be ready before an old one is removed, so capacity never drops during a deployment. The cost is one extra pod while the update runs.
    *   **Rejected Alternatives:** *Recreate* stops all old pods before starting the new ones, which causes downtime.

*   **Autoscaling: HorizontalPodAutoscaler on CPU, 2 to 5 pods, 50% target**
    *   **Rationale:** CPU use follows load for this API: in a load test, each pod went from about 2m to about 120m of CPU, while memory stayed between 67Mi and 86Mi. A minimum of 2 pods keeps the API available when one fails. The Deployment has no `replicas` field, so applying it does not reset the number of pods the autoscaler chose.
    *   **Rejected Alternatives:** *A fixed number of pods* cannot absorb load spikes, and wastes capacity when idle. *Scaling on memory* would not react to load, because memory barely changed.

*   **Load test: a loop of requests from a pod inside the cluster**
    *   **Rationale:** The requests go through the `api` Service, which spreads them across all pods, as real traffic would. It needs only the `busybox` image.
    *   **Rejected Alternatives:** *Load from the laptop through `kubectl port-forward`* sends every request to a single pod. *k6 or hey* report response times, which are not needed to show autoscaling; they may be used later, for monitoring work.

    