# Running on Kubernetes locally (kind)

The `kubernetes/` folder deploys the API and PostgreSQL to a local Kubernetes cluster created with [kind](https://kind.sigs.k8s.io/), which runs each Kubernetes node as a Docker container. The same Deployment, Service, ConfigMap, migration Job and autoscaler are intended for Amazon EKS, where RDS will replace the PostgreSQL StatefulSet.

Run all commands from the repository root. Commands are for PowerShell; where bash differs, the bash version follows.

## What gets deployed

Everything runs in the namespace `k8aws`.

| File | Creates |
|---|---|
| `kind-config.yaml` | The cluster: one control-plane node and two worker nodes. Read by `kind`, not applied with `kubectl` |
| `namespace.yaml` | Namespace `k8aws` |
| `postgres.yaml` | PostgreSQL 16: a StatefulSet with one pod and a 1Gi volume, and a Service named `postgres`. Local only |
| `api-configmap.yaml` | ConfigMap `api-config`: non-secret settings (log level, connection pool sizes, connect timeout) |
| `api-deployment.yaml` | Deployment `api`: liveness probe on `/healthz`, readiness probe on `/readyz`, CPU and memory requests and limits, rolling updates |
| `api-service.yaml` | Service `api`: a fixed address inside the cluster, port 80 to port 8000 on the pods |
| `api-hpa.yaml` | HorizontalPodAutoscaler: 2 to 5 API pods, targeting 50% of the CPU request |
| `migrate-job.yaml` | Job `migrate`: runs `alembic upgrade head` once, with the API image |
| `kustomization.yaml` | Lists the files above and sets the image tag for the API and the Job |

Two Secrets are created with `kubectl` and are not stored in git:

| Secret | Key | Used by |
|---|---|---|
| `postgres-credentials` | `POSTGRES_PASSWORD` | PostgreSQL |
| `api-credentials` | `DATABASE_URL` | API and migration Job |

## Prerequisites

- Docker Desktop, running
- kind (`winget install Kubernetes.kind` on Windows)
- kubectl, which Docker Desktop includes. Kustomize is built into kubectl (`kubectl apply -k`)
- `.env` with `POSTGRES_PASSWORD` set, as in the [local setup](app-overview.md#1-configure)

## 1. Create the cluster

```powershell
kind create cluster --config kubernetes/kind-config.yaml
kubectl get nodes
```

`kubectl get nodes` lists `k8aws-control-plane`, `k8aws-worker` and `k8aws-worker2` as `Ready`.

## 2. Build the image and load it into the cluster

The tag must match `newTag` in `kubernetes/kustomization.yaml`, currently `0.2.0`.

```powershell
docker build -f docker/Dockerfile -t k8aws-api:0.2.0 .
kind load docker-image k8aws-api:0.2.0 --name k8aws
```

The nodes cannot see the images in your local Docker, so `kind load` copies the image onto every node. The manifests use a version tag rather than `latest`, because Kubernetes always tries to download `latest` from a registry, and this image is not in one.

## 3. Install metrics-server

The autoscaler needs CPU figures, which metrics-server collects. kind does not include it.

```powershell
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.1/components.yaml
kubectl patch deployment metrics-server -n kube-system --type=json -p '[{op: add, path: /spec/template/spec/containers/0/args/-, value: --kubelet-insecure-tls}]'
kubectl rollout status deployment/metrics-server -n kube-system
```

- `--kubelet-insecure-tls` is for kind only: metrics-server cannot verify the certificates of kind's nodes. EKS does not need it.
- The patch has no double quotes on purpose. Windows PowerShell 5.1 removes double quotes from arguments it passes to programs, which breaks the usual JSON form of this command. kubectl also accepts this YAML form.

After about a minute, `kubectl top nodes` shows CPU and memory use for each node.

## 4. Create the namespace and the Secrets

The password is read from `.env`, so it is never written to a file in the repository.

```powershell
kubectl apply -f kubernetes/namespace.yaml
$pw = (Select-String -Path .env -Pattern '^POSTGRES_PASSWORD=(.*)$').Matches[0].Groups[1].Value
kubectl create secret generic postgres-credentials -n k8aws --from-literal=POSTGRES_PASSWORD="$pw"
kubectl create secret generic api-credentials -n k8aws --from-literal=DATABASE_URL="postgresql+psycopg2://postgres:$pw@postgres:5432/api_db"
```

bash:

```bash
kubectl apply -f kubernetes/namespace.yaml
pw=$(grep '^POSTGRES_PASSWORD=' .env | cut -d= -f2-)
kubectl create secret generic postgres-credentials -n k8aws --from-literal=POSTGRES_PASSWORD="$pw"
kubectl create secret generic api-credentials -n k8aws --from-literal=DATABASE_URL="postgresql+psycopg2://postgres:$pw@postgres:5432/api_db"
```

- The host in `DATABASE_URL` is `postgres`, the name of the PostgreSQL Service.
- If the password contains characters such as `@`, `:`, `/` or `%`, they must be URL-encoded in `DATABASE_URL`.
- Pods read Secrets only when they start. After changing `api-credentials`, restart the API with `kubectl rollout restart deployment/api -n k8aws`.

## 5. Deploy

PostgreSQL must be ready before the migrations run, and the migrations must finish before new API pods start. The same commands work for the first deployment and for every new version.

```powershell
kubectl apply -f kubernetes/postgres.yaml
kubectl rollout status statefulset/postgres -n k8aws --timeout=120s
kubectl delete job migrate -n k8aws --ignore-not-found
kubectl apply -k kubernetes/ -l app=migrate
kubectl wait --for=condition=complete job/migrate -n k8aws --timeout=120s
kubectl apply -k kubernetes/
kubectl rollout status deployment/api -n k8aws
```

- `-l app=migrate` applies only the migration Job, so it runs before the Deployment changes.
- A Job cannot be changed once it exists, so the previous `migrate` Job is deleted first.
- Every apply reports `statefulset.apps/postgres configured`, even when nothing changed. This is harmless; see [troubleshooting](troubleshooting.md#kubernetes-kind).

## 6. Check it

The `api` Service is only reachable from inside the cluster. To reach it from your machine, forward a local port to it. This command keeps running, so send the requests from a second terminal:

```powershell
kubectl port-forward -n k8aws svc/api 8080:80
```

```powershell
curl.exe http://localhost:8080/healthz
curl.exe http://localhost:8080/readyz
curl.exe http://localhost:8080/projects
```

In bash, use `curl` instead of `curl.exe`. Port 8080 avoids a clash with the Compose stack, which uses 8000. The port-forward connects to a single pod and stops when that pod is replaced, for example during a rolling update: start it again afterwards.

To send a request the way another pod would, through the Service:

```powershell
kubectl run check -n k8aws --rm -i --restart=Never --image=busybox:1.37 -- wget -q -O- -T 5 http://api/projects
```

A healthy API prints `[]` or a list of projects, followed by a few lines from kubectl.

## Releasing a new version

1. Change the code, then build and load the image with a new tag, for example `0.3.0` (step 2).
2. Set `newTag: "0.3.0"` in `kubernetes/kustomization.yaml`.
3. Run the commands in step 5.

The Deployment replaces pods one at a time (`maxSurge: 1`, `maxUnavailable: 0`). Each new pod must pass its readiness check before an old pod is removed, so the number of ready pods never drops below the number wanted.

To go back to the previous version:

```powershell
kubectl rollout undo deployment/api -n k8aws
kubectl rollout history deployment/api -n k8aws
```

`rollout undo` changes only the cluster. The next `kubectl apply -k` deploys the tag in `kustomization.yaml`, so change it there too.

## Autoscaling

The HorizontalPodAutoscaler checks the API pods' average CPU use every 15 seconds. Above 50% of the CPU request (50m of the 100m each pod requests), it adds pods, up to 5. It removes pods, down to 2, only after 5 minutes below the target. The Deployment has no `replicas` field, so applying it does not reset the number of pods the autoscaler chose.

To see it work, watch the autoscaler in one terminal:

```powershell
kubectl get hpa api -n k8aws -w
```

Then, in another, generate load from inside the cluster, check the pods' CPU use after a minute or two, and stop the load:

```powershell
kubectl run load -n k8aws --image=busybox:1.37 --restart=Never -- /bin/sh -c "while true; do wget -q -O /dev/null http://api/projects; done"
kubectl top pods -n k8aws
kubectl delete pod load -n k8aws
```

In a test on this cluster, the autoscaler went from 2 to 4 pods about a minute after the load started, and to 5 pods 15 seconds later, with each pod using about 120m of CPU. It went back to 2 pods about 5 minutes after the load stopped. Deleting the `load` pod takes about 30 seconds, because its shell ignores the request to stop and Kubernetes waits before stopping it by force.

## Investigating problems

| Command | Shows |
|---|---|
| `kubectl get pods -n k8aws` | Whether each pod is running and ready (`1/1`), and how many times it restarted |
| `kubectl describe pods -n k8aws -l app=api` | Details of the API pods. The Events list at the end shows probe failures, image download errors and restarts |
| `kubectl logs -n k8aws -l app=api --tail=20` | Recent log lines from every API pod. Add `--previous` to see the logs from before a container's last restart |
| `kubectl get events -n k8aws --sort-by=.lastTimestamp` | Everything that happened in the namespace recently, newest last |
| `kubectl get all -n k8aws` | Pods, Services, Deployments, StatefulSets, ReplicaSets, Jobs and the autoscaler |

The API writes one JSON object per log line, and each failed readiness check includes a full Python traceback, so the raw logs are long. In PowerShell, this shows the main fields as a table:

```powershell
kubectl logs -n k8aws -l app=api --tail=20 | ForEach-Object { $_ | ConvertFrom-Json } | Format-Table timestamp, level, message, path, status_code -AutoSize
```

Problems met so far are in [troubleshooting](troubleshooting.md#kubernetes-kind).

## Clean up

```powershell
kind delete cluster --name k8aws
```

This deletes the cluster and everything in it, including the PostgreSQL data. The Compose stack is separate and is not affected.
