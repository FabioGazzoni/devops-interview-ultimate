# Prueba 2 - Deployment Django + React.js

Para realizar el deploy de las apps proporcionadas se generaron los Dockerfile [frontend](frontend/Dockerfile) y [backend](backend/Dockerfile) y el [docker compose](docker-compose.yml) que levanta toda la aplicación.

## Ejecución local

### Requisitos previos

Tener instalados [Docker](https://docs.docker.com/get-started/get-docker/) y [Docker Compose](https://docs.docker.com/compose/install/) v2.

Los puertos 3000 (frontend) y 8000 (backend) deben estar libres.

### Variables de entorno

Los servicios `db` y `backend` comparten el archivo [`backend/.env.postgres`](backend/.env.postgres), que ya viene con valores por defecto:

``` bash
DATABASE           # Motor que espera entrypoint.sh antes de arrancar Django (postgres)
POSTGRES_USER      # Usuario de la base de datos
POSTGRES_PASSWORD  # Contraseña del usuario
POSTGRES_DB        # Nombre de la base de datos
SQL_HOST           # Host de Postgres (nombre del servicio en el compose)
SQL_PORT           # Puerto de Postgres
RESET_DB           # 1: vacía la base y carga el usuario de prueba en cada arranque (solo local)
```

`SQL_DATABASE`, `SQL_USER` y `SQL_PASSWORD`, que usa Django, toman sus valores de las `POSTGRES_*`, por lo que para cambiar las credenciales basta con modificar estas últimas. Postgres solo las aplica al crear la base por primera vez: si el volumen ya existe, recrearlo con `docker compose down -v`.

### Levantar la aplicación

1. Desde la raíz del repositorio, moverse a la carpeta de la prueba:

    ``` bash
    cd prueba-2
    ```

2. Construir las imágenes:

    ``` bash
    docker compose build
    ```

3. Levantar los contenedores:

    ``` bash
    docker compose up -d
    ```

    El flag `-d` ejecuta los contenedores en segundo plano. Para ver los logs, ejecutar sin el flag o, con el proyecto ya en funcionamiento, usar `docker compose logs -f <servicio>`, donde `<servicio>` puede ser `frontend`, `backend` o `db`.

4. Ingresar desde un navegador a [http://localhost:3000](http://localhost:3000).

> **Nota:** con `RESET_DB=1` (valor por defecto en local) el backend vacía la base de datos en cada arranque, por lo que los datos no persisten entre reinicios del contenedor `backend`.

### Detener la aplicación

Detener y eliminar los contenedores, conservando los datos de Postgres en su volumen:

``` bash
docker compose down
```

Detener y eliminar los contenedores junto con el volumen `postgres_data` (se pierden los datos de la base):

``` bash
docker compose down -v
```

## Cambios en el código fuente

Para poder desplegar la aplicación en la nube se modificaron tres archivos del código original:

- [`frontend/src/config/constant.js`](frontend/src/config/constant.js): la URL de la API (`API_SERVER`) estaba fija en `http://localhost:8000/api/`. Ahora se toma de la variable `REACT_APP_API_SERVER` en tiempo de build, y si no se define mantiene el valor original, por lo que la ejecución local no cambia. El [Dockerfile del frontend](frontend/Dockerfile) la recibe como build arg.
- [`backend/entrypoint.sh`](backend/entrypoint.sh): vaciaba la base (`flush`) y cargaba el usuario de prueba en cada arranque, lo que en la nube borraría la base de datos en cada despliegue o reinicio de una tarea. Ahora solo lo hace si `RESET_DB=1`.
- [`backend/core/urls.py`](backend/core/urls.py): la API no tenía un endpoint de salud y todas sus rutas son POST, por lo que el health check del ALB no tenía una ruta que respondiera 200. Se agregó `GET /api/health`, que responde `200 ok` sin autenticación ni consultas a la base.

## Despliegue en AWS

Antes del primer despliegue hay que crear la infraestructura siguiendo [infraestructura.md](infraestructura.md).

Requiere Docker y AWS CLI v2. Preparar la terminal con las credenciales de la cuenta y la región de la infraestructura:

``` bash
aws configure                # credenciales de la cuenta (o export AWS_PROFILE=<perfil>)
export AWS_REGION=us-east-1  # región donde se creó la infraestructura
unset AWS_ENDPOINT_URL       # sin endpoint personalizado: usa los endpoints de AWS
```

El script lee `frontend/.env.deploy` y `backend/.env.deploy`, que se crean copiando sus plantillas `.env.deploy.example`. Los valores se obtienen con estos comandos (para `NAME=prueba-2`):

| Archivo | Variable | Valor |
| --- | --- | --- |
| ambos | `AWS_REGION` | Región donde se creó la infraestructura (`us-east-1`) |
| `frontend` | `S3_BUCKET` | `aws s3api list-buckets --query "Buckets[?starts_with(Name,'prueba-2-frontend-')].Name" --output text` |
| `frontend` | `CLOUDFRONT_DISTRIBUTION_ID` | `aws cloudfront list-distributions --query "DistributionList.Items[?Comment=='prueba-2'].Id" --output text` |
| `frontend` | `REACT_APP_API_SERVER` | `/api/` (fijo) |
| `backend` | `ECR_REPOSITORY` | `aws ecr describe-repositories --repository-names prueba-2-backend --query 'repositories[0].repositoryUri' --output text` |
| `backend` | `ECS_CLUSTER` | `aws ecs list-clusters --query "clusterArns[?ends_with(@,'/prueba-2')]" --output text` |
| `backend` | `ECS_SERVICE` | `aws ecs list-services --cluster prueba-2 --query 'serviceArns' --output text` |
| ambos | `AWS_ENDPOINT_URL` | Opcional: endpoint personalizado de la API de AWS. Sin definir, usa los de AWS |

El despliegue se hace con [`deploy.sh`](deploy.sh), desde `prueba-2/`:

``` bash
./deploy.sh --front           # frontend
./deploy.sh --back            # backend
./deploy.sh --front --back    # ambos
```

### Qué ejecuta `deploy.sh`

Primero carga el `.env.deploy` de cada parte y verifica que estén definidas todas sus variables. Luego ejecuta, en orden:

**`--front`**

1. Construye solo la etapa de build del [Dockerfile del frontend](frontend/Dockerfile) con `REACT_APP_API_SERVER=/api/`, por lo que no hace falta Node instalado.
2. Copia el build generado (`/app/build`) del contenedor a `frontend/build`.
3. Sincroniza esa carpeta con el bucket, borrando los archivos que ya no existen.
4. Invalida la caché de CloudFront para que sirva la nueva versión.

``` bash
docker build --target build --build-arg REACT_APP_API_SERVER -t prueba-2-frontend-build frontend
docker cp <contenedor>:/app/build frontend/build
aws s3 sync frontend/build s3://$S3_BUCKET --delete
aws cloudfront create-invalidation --distribution-id $CLOUDFRONT_DISTRIBUTION_ID --paths '/*'
```

**`--back`**

1. Construye la imagen del backend para `linux/amd64` (la arquitectura de Fargate), con dos tags: el commit actual y `latest`.
2. Inicia sesión en ECR y sube ambos tags.
3. Fuerza un nuevo despliegue del servicio de ECS: la task definition apunta a `:latest`, así que las nuevas tareas usan la imagen recién subida.
4. Espera a que el servicio quede estable, es decir, a que las tareas nuevas pasen el health check del ALB y reemplacen a las anteriores.

``` bash
docker build --platform linux/amd64 -t $ECR_REPOSITORY:<commit> -t $ECR_REPOSITORY:latest backend
aws ecr get-login-password | docker login --username AWS --password-stdin <registro de ECR>
docker push $ECR_REPOSITORY:<commit>
docker push $ECR_REPOSITORY:latest
aws ecs update-service --cluster $ECS_CLUSTER --service $ECS_SERVICE --force-new-deployment
aws ecs wait services-stable --cluster $ECS_CLUSTER --services $ECS_SERVICE
```

## Justificación de las decisiones

### Imágenes

- **Multi-stage**: en el backend, una etapa compila `psycopg2` con `gcc` y los headers de Postgres, y la imagen final solo lleva las librerías de runtime. En el frontend, una etapa con Node genera el build y la imagen final es nginx sirviendo archivos estáticos. Las imágenes finales no incluyen compiladores, Node ni `node_modules`: son más livianas y exponen menos superficie de ataque.
- **Usuario non-root**: el backend corre con un usuario sin privilegios (`app`) y el frontend con el usuario `nginx` de la imagen oficial, por lo que una vulnerabilidad en la aplicación o en nginx no da acceso root dentro del contenedor.

### Compose

- **Un contenedor por proceso, orquestado con Compose**: cada servicio (Postgres, Django, nginx) corre en su propio contenedor y Compose los levanta juntos con su red y su volumen.
- **Un único `docker-compose.yml`**: en la raíz de `prueba-2/`, construye backend y frontend desde sus Dockerfiles y levanta Postgres.
- **Healthcheck de Postgres**: `depends_on` por sí solo espera a que el contenedor arranque, no a que Postgres acepte conexiones. Con `pg_isready` y `condition: service_healthy`, el backend arranca recién cuando la base está lista, y las migraciones no fallan en el primer arranque, cuando Postgres todavía está inicializando el volumen.
- **Red aislada para la base**: Postgres solo está en la red `db`, compartida con el backend y declarada `internal`. No publica su puerto en el host, el frontend no la alcanza y no tiene salida a internet: solo el backend puede conectarse a la base.

### AWS como infraestructura de despliegue

- **Se rompe el esquema de tres contenedores**: el frontend es estático, por lo que se sirve desde S3 con CloudFront. El backend corre en ECS Fargate y la base en RDS.
- **Por qué no los tres contenedores en ECS**: sería posible replicar el esquema local en un cluster de ECS, pero no es lo adecuado para producción. Postgres en un contenedor obliga a resolver a mano la persistencia, los backups y la alta disponibilidad que RDS ya ofrece, y nginx en Fargate se paga por hora aunque no haya tráfico, mientras que S3 y CloudFront se pagan por uso. Resultaría más costoso y menos robusto.
- **Despliegue por script y no por CI/CD**: el script permite probar el despliegue completo en local contra [Floci](infraestructura.md#prueba-local-con-floci). `deploy.sh` no tiene nada específico del emulador: usa los mismos comandos de AWS CLI y Docker, y la única diferencia es `AWS_ENDPOINT_URL` en los `.env.deploy`, que la CLI usa para redirigir todas sus llamadas. Contra AWS real se ejecuta el mismo script, y un pipeline de CI/CD podría invocarlo tal cual.