# Prueba 2 - Infraestructura en AWS

Creación con AWS CLI de la infraestructura donde se despliega la aplicación. El despliegue se describe en el [README](README.md).

![Diagrama de infraestructura](diagrama-infra.png)

- **CloudFront**: único punto de entrada. Sirve el frontend desde S3 y envía `/api/*` al ALB, por lo que frontend y API comparten origen (sin CORS).
- **S3**: bucket privado con el build de React, accesible solo desde CloudFront (OAC).
- **ALB + ECS Fargate**: el backend corre como servicio de ECS con la imagen de ECR.
- **RDS Postgres**: base de datos, sin acceso público, solo desde las tareas de ECS.
- **Secrets Manager**: contraseña de la base (gestionada por RDS) y `SECRET_KEY` de Django.

Se usa la VPC por defecto para simplificar.

## Requisitos

- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) configurado con un usuario con permisos de administrador (`aws configure`).
- Ejecutar todos los comandos en la misma terminal, desde `prueba-2/`: cada paso usa variables de los anteriores.

## 1. Variables

``` bash
export AWS_REGION=us-east-1
NAME=prueba-2
DB_USER=craftech
DB_NAME=core
```

## 2. Red y security groups

``` bash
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
```

## 3. RDS Postgres

`--manage-master-user-password` hace que RDS genere la contraseña y la guarde en Secrets Manager.

``` bash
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
```

## 4. Secreto de Django

``` bash
SECRET_KEY_ARN=$(aws secretsmanager create-secret --name $NAME/django-secret-key \
    --secret-string "$(openssl rand -base64 48)" --query ARN --output text)
```

## 5. Rol de ejecución de ECS

Permite a ECS descargar la imagen de ECR, escribir logs y leer los dos secretos.

``` bash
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
```

## 6. ECR y logs

``` bash
REPO=$(aws ecr create-repository --repository-name $NAME-backend \
    --query repository.repositoryUri --output text)
aws logs create-log-group --log-group-name /ecs/$NAME-backend
```

## 7. Application Load Balancer

``` bash
read -r ALB_ARN ALB_DNS < <(aws elbv2 create-load-balancer --name $NAME-alb \
    --subnets $SUBNETS --security-groups $ALB_SG \
    --query 'LoadBalancers[0].[LoadBalancerArn,DNSName]' --output text)

TG_ARN=$(aws elbv2 create-target-group --name $NAME-backend --protocol HTTP --port 8000 \
    --vpc-id $VPC_ID --target-type ip --health-check-path /api/health \
    --query 'TargetGroups[0].TargetGroupArn' --output text)

aws elbv2 create-listener --load-balancer-arn $ALB_ARN --protocol HTTP --port 80 \
    --default-actions Type=forward,TargetGroupArn=$TG_ARN > /dev/null
```

## 8. ECS Fargate

La task definition apunta a la imagen `:latest`, que sube `deploy.sh`. Hasta el primer despliegue las tareas no arrancan.

``` bash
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
```

## 9. S3 y CloudFront

``` bash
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
```

La aplicación queda disponible en `https://$DIST_DOMAIN` tras el primer despliegue. Los valores que necesita `deploy.sh` se detallan en el [README](README.md#despliegue-en-aws).

## Prueba local con Floci

Los mismos comandos pueden probarse sin cuenta de AWS con [Floci](https://github.com/floci-io/floci), un emulador local de AWS. [`floci/setup.sh`](floci/setup.sh) ejecuta los pasos 1 a 9 contra Floci:

``` bash
docker compose -f floci/docker-compose.yml up -d
export AWS_ENDPOINT_URL=http://localhost:4566 AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_REGION=us-east-1
./floci/setup.sh
./floci/init_test.sh    # despliega con deploy.sh, completando los .env.deploy con los valores de Floci
```

El `export` deja la terminal apuntando a Floci para `deploy.sh` y los comandos de `aws`. La aplicación se accede por HTTP en:

``` bash
echo "http://$(aws cloudfront list-distributions --query "DistributionList.Items[?Comment=='prueba-2'].Id" --output text | tr A-Z a-z).cloudfront.localhost:4566"
```

Para eliminar el entorno (Floci guarda el estado en memoria, por lo que no se puede detener y retomar):

``` bash
./floci/setup.sh --destroy  # borra Floci, sus contenedores, la base y el repositorio de ECR
```
