#!/usr/bin/env bash
# Deploys prueba-2 to the Floci infrastructure created by setup.sh: reads the deploy values
# with the commands of the table in README.md, writes frontend/.env.deploy and
# backend/.env.deploy (overwriting them) and runs deploy.sh --front --back.
set -euo pipefail

cd "$(dirname "$0")/.."

export AWS_ENDPOINT_URL=http://localhost:4566 AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
export AWS_REGION=us-east-1

S3_BUCKET=$(aws s3api list-buckets --query "Buckets[?starts_with(Name,'prueba-2-frontend-')].Name" --output text)
DIST_ID=$(aws cloudfront list-distributions --query "DistributionList.Items[?Comment=='prueba-2'].Id" --output text)
REPO=$(aws ecr describe-repositories --repository-names prueba-2-backend --query 'repositories[0].repositoryUri' --output text)
CLUSTER=$(aws ecs list-clusters --query "clusterArns[?ends_with(@,'/prueba-2')]" --output text)
SERVICE=$(aws ecs list-services --cluster prueba-2 --query 'serviceArns' --output text)

cat > frontend/.env.deploy <<EOF
AWS_REGION=$AWS_REGION
S3_BUCKET=$S3_BUCKET
CLOUDFRONT_DISTRIBUTION_ID=$DIST_ID
REACT_APP_API_SERVER=/api/
AWS_ENDPOINT_URL=$AWS_ENDPOINT_URL
EOF

cat > backend/.env.deploy <<EOF
AWS_REGION=$AWS_REGION
ECR_REPOSITORY=$REPO
ECS_CLUSTER=$CLUSTER
ECS_SERVICE=$SERVICE
AWS_ENDPOINT_URL=$AWS_ENDPOINT_URL
EOF

./deploy.sh --front --back

echo "App: http://$(echo "$DIST_ID" | tr A-Z a-z).cloudfront.localhost:4566"
