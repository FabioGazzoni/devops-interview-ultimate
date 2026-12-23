#!/usr/bin/env bash
# Runs steps 1 to 9 of infraestructura.md against Floci. Keep it in sync with that document by hand.
#   ./floci/setup.sh            create the infrastructure (Floci must be up)
#   ./floci/setup.sh --destroy  delete everything: Floci, the containers it created, and what
#                               outlives it (the ECR repository and the RDS volume)
set -euo pipefail

cd "$(dirname "$0")/.."

stop() {
    # Every container Floci creates joins its network, which blocks `down` until they are gone.
    docker ps -aq --filter network=prueba-2-floci_default | xargs -r docker rm -f > /dev/null
    docker compose -f floci/docker-compose.yml down
}

wait_floci() {
    for _ in $(seq 60); do curl -s -o /dev/null "$AWS_ENDPOINT_URL" && return; sleep 1; done
    echo "Floci is not answering on $AWS_ENDPOINT_URL: docker compose -f floci/docker-compose.yml up -d" >&2
    exit 1
}

destroy() {
    docker compose -f floci/docker-compose.yml up -d
    wait_floci
    # Floci removes the database volume only through the API, while it still knows the instance.
    aws rds delete-db-instance --db-instance-identifier $NAME-db \
        --skip-final-snapshot --delete-automated-backups > /dev/null 2>&1 || true
    aws ecr delete-repository --repository-name $NAME-backend --force > /dev/null 2>&1 || true
}

# Set here too, so the script never reaches a real AWS account even without the export.
export AWS_ENDPOINT_URL=http://localhost:4566 AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
export AWS_REGION=us-east-1
NAME=prueba-2

case "${1:-}" in
    --destroy) destroy; stop; exit ;;
    "") ;;
    *) echo "Usage: $0 [--destroy]" >&2; exit 1 ;;
esac

wait_floci

# CloudFront reaches the ALB as localhost: its DNS name has a random id, and Floci only
# allows private origins listed by exact name (floci/docker-compose.yml).
ALB_ORIGIN=localhost

# 1. Variables
export AWS_REGION=us-east-1
NAME=prueba-2
DB_USER=craftech
DB_NAME=core

# 2. Red y security groups
VPC_ID=$(aws ec2 describe-vpcs --filters Name=is-default,Values=true \
    --query 'Vpcs[0].VpcId' --output text)
SUBNETS=$(aws ec2 describe-subnets --filters Name=vpc-id,Values=$VPC_ID \
    --query 'Subnets[].SubnetId' --output text)

ALB_SG=$(aws ec2 create-security-group --group-name $NAME-alb --description "$NAME ALB" \
    --vpc-id $VPC_ID --query GroupId --output text)
ECS_SG=$(aws ec2 create-security-group --group-name $NAME-ecs --description "$NAME ECS" \
    --vpc-id $VPC_ID --query GroupId --output text)
RDS_SG=$(aws ec2 create-security-group --group-name $NAME-rds --description "$NAME RDS" \
    --vpc-id $VPC_ID --query GroupId --output text)

# Internet -> ALB:80 -> ECS:8000 -> RDS:5432
aws ec2 authorize-security-group-ingress --group-id $ALB_SG --protocol tcp --port 80 --cidr 0.0.0.0/0 > /dev/null
aws ec2 authorize-security-group-ingress --group-id $ECS_SG --protocol tcp --port 8000 --source-group $ALB_SG > /dev/null
aws ec2 authorize-security-group-ingress --group-id $RDS_SG --protocol tcp --port 5432 --source-group $ECS_SG > /dev/null

# 3. RDS Postgres
aws rds create-db-subnet-group --db-subnet-group-name $NAME \
    --db-subnet-group-description $NAME --subnet-ids $SUBNETS > /dev/null

aws rds create-db-instance --db-instance-identifier $NAME-db \
    --engine postgres --db-instance-class db.t4g.micro --allocated-storage 20 \
    --db-name $DB_NAME --master-username $DB_USER --manage-master-user-password \
    --db-subnet-group-name $NAME --vpc-security-group-ids $RDS_SG \
    --no-publicly-accessible > /dev/null

# Tarda varios minutos
aws rds wait db-instance-available --db-instance-identifier $NAME-db

read -r DB_HOST DB_PORT DB_SECRET_ARN < <(aws rds describe-db-instances \
    --db-instance-identifier $NAME-db \
    --query 'DBInstances[0].[Endpoint.Address,Endpoint.Port,MasterUserSecret.SecretArn]' \
    --output text)

# 4. Secreto de Django
SECRET_KEY_ARN=$(aws secretsmanager create-secret --name $NAME/django-secret-key \
    --secret-string "$(openssl rand -base64 48)" --query ARN --output text)

# 5. Rol de ejecución de ECS
aws iam create-role --role-name $NAME-ecs-execution --assume-role-policy-document '{
    "Version": "2012-10-17",
    "Statement": [{"Effect": "Allow", "Principal": {"Service": "ecs-tasks.amazonaws.com"}, "Action": "sts:AssumeRole"}]
}' > /dev/null
aws iam attach-role-policy --role-name $NAME-ecs-execution \
    --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
aws iam put-role-policy --role-name $NAME-ecs-execution --policy-name secrets --policy-document "{
    \"Version\": \"2012-10-17\",
    \"Statement\": [{\"Effect\": \"Allow\", \"Action\": \"secretsmanager:GetSecretValue\",
                    \"Resource\": [\"$DB_SECRET_ARN\", \"$SECRET_KEY_ARN\"]}]
}"
EXECUTION_ROLE_ARN=$(aws iam get-role --role-name $NAME-ecs-execution --query Role.Arn --output text)

# 6. ECR y logs
REPO=$(aws ecr create-repository --repository-name $NAME-backend \
    --query repository.repositoryUri --output text)
aws logs create-log-group --log-group-name /ecs/$NAME-backend

# 7. Application Load Balancer
read -r ALB_ARN ALB_DNS < <(aws elbv2 create-load-balancer --name $NAME-alb \
    --subnets $SUBNETS --security-groups $ALB_SG \
    --query 'LoadBalancers[0].[LoadBalancerArn,DNSName]' --output text)

TG_ARN=$(aws elbv2 create-target-group --name $NAME-backend --protocol HTTP --port 8000 \
    --vpc-id $VPC_ID --target-type ip --health-check-path /api/health \
    --query 'TargetGroups[0].TargetGroupArn' --output text)

aws elbv2 create-listener --load-balancer-arn $ALB_ARN --protocol HTTP --port 80 \
    --default-actions Type=forward,TargetGroupArn=$TG_ARN > /dev/null

# 8. ECS Fargate
aws ecs create-cluster --cluster-name $NAME > /dev/null

aws ecs register-task-definition --family $NAME-backend \
    --requires-compatibilities FARGATE --network-mode awsvpc --cpu 256 --memory 512 \
    --execution-role-arn $EXECUTION_ROLE_ARN --container-definitions "[{
        \"name\": \"backend\", \"image\": \"$REPO:latest\", \"essential\": true,
        \"portMappings\": [{\"containerPort\": 8000}],
        \"environment\": [
            {\"name\": \"DATABASE\", \"value\": \"postgres\"},
            {\"name\": \"SQL_HOST\", \"value\": \"$DB_HOST\"},
            {\"name\": \"SQL_PORT\", \"value\": \"$DB_PORT\"},
            {\"name\": \"SQL_DATABASE\", \"value\": \"$DB_NAME\"},
            {\"name\": \"SQL_USER\", \"value\": \"$DB_USER\"},
            {\"name\": \"DEBUG\", \"value\": \"0\"}
        ],
        \"secrets\": [
            {\"name\": \"SQL_PASSWORD\", \"valueFrom\": \"$DB_SECRET_ARN:password::\"},
            {\"name\": \"SECRET_KEY\", \"valueFrom\": \"$SECRET_KEY_ARN\"}
        ],
        \"logConfiguration\": {\"logDriver\": \"awslogs\", \"options\": {
            \"awslogs-group\": \"/ecs/$NAME-backend\", \"awslogs-region\": \"$AWS_REGION\",
            \"awslogs-stream-prefix\": \"backend\"}}
    }]" > /dev/null

# Subredes públicas de la VPC por defecto: la IP pública permite descargar la imagen sin NAT.
aws ecs create-service --cluster $NAME --service-name backend \
    --task-definition $NAME-backend --desired-count 1 --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[$(echo $SUBNETS | tr ' ' ',')],securityGroups=[$ECS_SG],assignPublicIp=ENABLED}" \
    --load-balancers targetGroupArn=$TG_ARN,containerName=backend,containerPort=8000 > /dev/null

# 9. S3 y CloudFront
BUCKET=$NAME-frontend-$(aws sts get-caller-identity --query Account --output text)
aws s3 mb s3://$BUCKET > /dev/null

OAC_ID=$(aws cloudfront create-origin-access-control --origin-access-control-config \
    Name=$NAME,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3 \
    --query OriginAccessControl.Id --output text)

ALB_ORIGIN=${ALB_ORIGIN:-$ALB_DNS}

# Solo el 404 se responde con index.html (rutas del SPA): las respuestas de error aplican a
# toda la distribución, y la API devuelve 403 ante credenciales o sesión inválidas.
read -r DIST_ID DIST_ARN DIST_DOMAIN < <(aws cloudfront create-distribution \
    --query 'Distribution.[Id,ARN,DomainName]' --output text --distribution-config "{
    \"CallerReference\": \"$NAME-$(date +%s)\", \"Comment\": \"$NAME\", \"Enabled\": true,
    \"DefaultRootObject\": \"index.html\",
    \"Origins\": {\"Quantity\": 2, \"Items\": [
        {\"Id\": \"s3\", \"DomainName\": \"$BUCKET.s3.$AWS_REGION.amazonaws.com\",
         \"OriginAccessControlId\": \"$OAC_ID\", \"S3OriginConfig\": {\"OriginAccessIdentity\": \"\"}},
        {\"Id\": \"alb\", \"DomainName\": \"$ALB_ORIGIN\",
         \"CustomOriginConfig\": {\"HTTPPort\": 80, \"HTTPSPort\": 443, \"OriginProtocolPolicy\": \"http-only\"}}
    ]},
    \"DefaultCacheBehavior\": {\"TargetOriginId\": \"s3\", \"ViewerProtocolPolicy\": \"redirect-to-https\",
        \"ForwardedValues\": {\"QueryString\": false, \"Cookies\": {\"Forward\": \"none\"}}, \"MinTTL\": 0},
    \"CacheBehaviors\": {\"Quantity\": 1, \"Items\": [{
        \"PathPattern\": \"/api/*\", \"TargetOriginId\": \"alb\", \"ViewerProtocolPolicy\": \"redirect-to-https\",
        \"AllowedMethods\": {\"Quantity\": 7, \"Items\": [\"GET\", \"HEAD\", \"OPTIONS\", \"PUT\", \"POST\", \"PATCH\", \"DELETE\"],
            \"CachedMethods\": {\"Quantity\": 2, \"Items\": [\"GET\", \"HEAD\"]}},
        \"ForwardedValues\": {\"QueryString\": true, \"Headers\": {\"Quantity\": 1, \"Items\": [\"Authorization\"]},
            \"Cookies\": {\"Forward\": \"none\"}},
        \"MinTTL\": 0, \"DefaultTTL\": 0, \"MaxTTL\": 0}]},
    \"CustomErrorResponses\": {\"Quantity\": 1, \"Items\": [
        {\"ErrorCode\": 404, \"ResponsePagePath\": \"/index.html\", \"ResponseCode\": \"200\"}
    ]}}")

# Lectura solo desde esta distribución. ListBucket hace que S3 responda 404 (no 403) a rutas inexistentes.
aws s3api put-bucket-policy --bucket $BUCKET --policy "{
    \"Version\": \"2012-10-17\",
    \"Statement\": [{\"Effect\": \"Allow\", \"Principal\": {\"Service\": \"cloudfront.amazonaws.com\"},
        \"Action\": [\"s3:GetObject\", \"s3:ListBucket\"],
        \"Resource\": [\"arn:aws:s3:::$BUCKET\", \"arn:aws:s3:::$BUCKET/*\"],
        \"Condition\": {\"StringEquals\": {\"AWS:SourceArn\": \"$DIST_ARN\"}}}]
}"
