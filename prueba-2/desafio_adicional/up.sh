#!/usr/bin/env bash
# Creates the k3d cluster (if it does not exist), builds the images with the Dockerfiles of
# prueba-2, imports them into the cluster and applies the manifests. Running it again
# rebuilds the images with a new tag and updates the Deployments (rolling update).
set -euo pipefail

cd "$(dirname "$0")"

CLUSTER=prueba-2
KUBECTL="kubectl --context k3d-$CLUSTER"

if ! k3d cluster get "$CLUSTER" > /dev/null 2>&1; then
    echo "==> Creating cluster $CLUSTER"
    k3d cluster create --config k3d.yaml
fi

# One tag per build: the commit, plus a timestamp when the code has uncommitted changes.
TAG=$(git rev-parse --short HEAD)
if [ -n "$(git status --porcelain -- ../backend ../frontend)" ]; then
    TAG="$TAG-$(date +%s)"
fi

echo "==> Building images (tag $TAG)"
docker build -t "prueba-2-backend:$TAG" ../backend
# Same origin through the Ingress: the browser calls /api/.
docker build --build-arg REACT_APP_API_SERVER=/api/ -t "prueba-2-frontend:$TAG" ../frontend

echo "==> Importing images into the cluster"
k3d image import -c "$CLUSTER" "prueba-2-backend:$TAG" "prueba-2-frontend:$TAG"

echo "==> Applying manifests"
# Temporary overlay that sets the image tags without editing k8s/.
overlay=$(mktemp -d)
trap 'rm -rf "$overlay"' EXIT
cat > "$overlay/kustomization.yaml" <<EOF
resources:
  - $(realpath --relative-to="$overlay" k8s)
images:
  - name: prueba-2-backend
    newTag: "$TAG"
  - name: prueba-2-frontend
    newTag: "$TAG"
EOF
$KUBECTL apply -k "$overlay"

echo "==> Waiting for the rollouts"
$KUBECTL -n prueba-2 rollout status statefulset/db --timeout=180s
$KUBECTL -n prueba-2 rollout status deployment/backend --timeout=300s
$KUBECTL -n prueba-2 rollout status deployment/frontend --timeout=120s

# Traefik takes a few seconds to pick up new endpoints after a rollout.
for _ in $(seq 30); do
    curl -sf -o /dev/null http://localhost/api/health && break
    sleep 2
done

echo "==> App: http://localhost"
