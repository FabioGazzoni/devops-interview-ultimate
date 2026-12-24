#!/usr/bin/env bash
# Builds and deploys prueba-2 to AWS. The infrastructure (S3, CloudFront, ECR, ECS, RDS)
# must already exist; see infraestructura.md. Each part reads its settings from <part>/.env.deploy.
set -euo pipefail

usage() {
    echo "Usage: $0 [--front] [--back]"
    echo "  --front  Build the frontend, upload it to S3 and invalidate CloudFront (frontend/.env.deploy)"
    echo "  --back   Build the backend image, push it to ECR and redeploy ECS (backend/.env.deploy)"
    exit "${1:-0}"
}

FRONT=0 BACK=0
[ $# -gt 0 ] || usage 1
for arg in "$@"; do
    case "$arg" in
        --front) FRONT=1 ;;
        --back) BACK=1 ;;
        -h|--help) usage ;;
        *) echo "Unknown option: $arg" >&2; usage 1 ;;
    esac
done

cd "$(dirname "$0")"

# Loads <dir>/.env.deploy and checks that the given variables are set.
load_env() {
    local dir="$1"; shift
    local file="$dir/.env.deploy"
    if [ ! -f "$file" ]; then
        echo "Missing $file (copy $dir/.env.deploy.example)" >&2
        exit 1
    fi
    set -a; . "$file"; set +a
    for name in "$@"; do
        if [ -z "${!name:-}" ]; then
            echo "Missing $name in $file" >&2
            exit 1
        fi
    done
}

deploy_front() (
    load_env frontend AWS_REGION S3_BUCKET CLOUDFRONT_DISTRIBUTION_ID REACT_APP_API_SERVER
    echo "==> Building frontend (API: $REACT_APP_API_SERVER)"
    docker build --target build --build-arg REACT_APP_API_SERVER -t prueba-2-frontend-build frontend
    rm -rf frontend/build
    container=$(docker create prueba-2-frontend-build)
    docker cp "$container:/app/build" frontend/build
    docker rm "$container" > /dev/null

    echo "==> Uploading to s3://$S3_BUCKET"
    aws s3 sync frontend/build "s3://$S3_BUCKET" --delete
    aws cloudfront create-invalidation --distribution-id "$CLOUDFRONT_DISTRIBUTION_ID" --paths '/*' > /dev/null
    echo "==> Frontend deployed"
)

deploy_back() (
    load_env backend AWS_REGION ECR_REPOSITORY ECS_CLUSTER ECS_SERVICE
    tag=$(git rev-parse --short HEAD)
    echo "==> Building backend image $ECR_REPOSITORY:$tag"
    docker build --platform linux/amd64 -t "$ECR_REPOSITORY:$tag" -t "$ECR_REPOSITORY:latest" backend

    aws ecr get-login-password | docker login --username AWS --password-stdin "${ECR_REPOSITORY%%/*}"
    docker push "$ECR_REPOSITORY:$tag"
    docker push "$ECR_REPOSITORY:latest"

    echo "==> Redeploying ECS service $ECS_SERVICE"
    aws ecs update-service --cluster "$ECS_CLUSTER" --service "$ECS_SERVICE" --force-new-deployment > /dev/null
    aws ecs wait services-stable --cluster "$ECS_CLUSTER" --services "$ECS_SERVICE"
    echo "==> Backend deployed"
)

[ "$FRONT" = 1 ] && deploy_front
[ "$BACK" = 1 ] && deploy_back
exit 0
