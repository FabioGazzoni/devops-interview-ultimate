# Prueba 3 - CI/CD con nginx

Un nginx dockerizado sirve el `index.html` de esta carpeta. Cada cambio en ese archivo, o en el `Dockerfile`, dispara un pipeline de GitHub Actions que valida la imagen, la publica y actualiza el servicio.

Para simular un entorno real, la plataforma corre en AWS y no en local: las imágenes se guardan en ECR y el contenedor corre en ECS sobre una instancia EC2. Toda la infraestructura está definida con Terraform, y GitHub se autentica contra AWS por OIDC, sin credenciales guardadas.

Contenido:

- **[CI/CD Github Actions](#cicd-github-actions):** etapas del pipeline y variables que necesita.
- **[Entorno de despliegue](#entorno-de-despliegue):** infraestructura en AWS, cómo levantarla y trade-offs.

## CI/CD Github Actions

El pipeline está en [`.github/workflows/prueba-3.yml`](../.github/workflows/prueba-3.yml). Solo se dispara cuando cambian `prueba-3/index.html` o `prueba-3/Dockerfile`.

- **Pull request a `main`:** valida el cambio (lint y build).
- **Push a `main`:** además de validar, publica la imagen en ECR y la despliega en ECS.

```mermaid
flowchart LR
    T{{"push o PR a main<br/>index.html / Dockerfile"}} --> L[lint]
    L --> B[build]
    B -->|solo push| P[preflight + push a ECR]
    P --> D[deploy a ECS]
```

### Jobs

**lint**: análisis estático, rápido y sin credenciales.
- *Dockerfile (hadolint)*: detecta malas prácticas en el Dockerfile.
- *index.html (htmlhint)*: valida la estructura del HTML.

**build**: verifica que la imagen se construye y funciona, en `main` además la publica.
- *Build image*: `docker build` de `prueba-3/`.
- *Smoke test*: levanta el contenedor y compara la respuesta de nginx con `index.html`.
- *Preflight - variables* (solo push): falla con un mensaje claro si falta alguna [variable de Actions](#variables-de-actions).
- *AWS credentials* (solo push): obtiene credenciales temporales por OIDC para acceder a los recursos de AWS.
- *Preflight - infrastructure* (solo push): verifica que existan el repositorio ECR, la task definition y el servicio, y que el cluster tenga al menos una instancia registrada.
- *Login to ECR* y *Push image* (solo push): sube la misma imagen que pasó el smoke test, con el SHA del commit como tag. ECR tiene tags inmutables, así que cada versión queda identificada y disponible para volver atrás.

**deploy**: solo en push, después de build.
- *AWS credentials*: nuevamente obtiene las credenciales temporales de AWS.
- *Login to ECR*: Se usa para obtener la dirección del registry (`<cuenta>.dkr.ecr.<región>.amazonaws.com`) y armar la URI de la imagen. No se puede recibir desde build porque contiene el ID de cuenta, que GitHub enmascara como dato sensible y por eso no lo pasa entre jobs.
- *Download current task definition*: ECS no permite cambiar solo la imagen, hay que registrar una task definition completa. Se toma la que está vigente en AWS como base.
- *Set new image*: reemplaza la imagen del contenedor por la del commit.
- *Deploy to ECS*: registra la nueva revisión, actualiza el servicio y espera hasta 10 minutos a que se estabilice. Si no lo hace, el circuit breaker de ECS vuelve a la revisión anterior y el job falla.
- `concurrency`: si llegan dos merges seguidos, el segundo deploy espera al primero en lugar de competir con él.

### Variables de Actions

Para el correcto funcionamiento de los workflows es necesario configurar algunas variables en el repositorio remoto, como el proyecto ya utiliza [terraform](#Entorno-de-despliegue) para la infraestructura se puede obtener estas variables con los outputs de terraform.

**Desde la web:** en el repositorio de GitHub, ir a **Settings > Secrets and variables > Actions**, pestaña **Variables**, y crear cada una con **New repository variable**.

| Variable | Valor | Cómo obtenerlo (desde `infra/envs/prod`) |
|---|---|---|
| `AWS_REGION` | Región de la infraestructura | `region` en `terraform.tfvars` |
| `AWS_ROLE_ARN` | Rol IAM que asume el workflow | `terraform output -raw github_role_arn` |
| `ECR_REPOSITORY` | Nombre del repositorio ECR | `terraform output -raw ecr_repository_name` |
| `ECS_CLUSTER` | Cluster ECS | `terraform output -raw ecs_cluster` |
| `ECS_SERVICE` | Servicio ECS | `terraform output -raw ecs_service` |
| `ECS_TASK_FAMILY` | Familia de la task definition | `terraform output -raw ecs_task_family` |
| `ECS_CONTAINER_NAME` | Contenedor dentro de la task | `terraform output -raw ecs_container_name` |



## Entorno de despliegue

El nginx se despliega en AWS para simular un entorno de producción real. La infraestructura está definida con Terraform en `infra/`: un repositorio ECR para las imágenes y un servicio ECS que corre el contenedor sobre una instancia EC2 `t3.micro`.

![Diagrama de infraestructura](diagrama-infra.png)

### Despliegue de la arquitectura

Requisitos: Terraform >= 1.10 y credenciales de AWS configuradas (ver [Configurar credenciales de AWS](aws-configure.md)).

1. Revisar `infra/envs/prod/terraform.tfvars`. `github_repo` debe ser el repositorio cuyos workflows podrán desplegar, con el formato del claim `sub` del token OIDC de GitHub: `owner@owner_id/repo@repo_id` (los IDs se obtienen con `curl -s https://api.github.com/repos/<owner>/<repo> | jq '.owner.id, .id'`).
2. Crear la infraestructura:

   ```bash
   cd infra/envs/prod
   terraform init
   terraform plan # Verifica que la implementación de la infraestructura es correcta.
   terraform apply
   ```

3. Abrir la URL del output `url`. La instancia tarda uno o dos minutos en registrarse en el cluster. Hasta el primer deploy del pipeline se ve la página por defecto de nginx, servida desde la imagen pública, porque el repositorio ECR empieza vacío.

Para eliminar todo: `terraform destroy`.

### Decisiones de diseño

Trade-offs conocidos de esta infraestructura:

- **Contenedores en lugar de S3 + CloudFront.** Se usa un contenedor porque la consigna pide dockerizar nginx. Para servir un sitio estático, S3 + CloudFront sería más simple y más barato.
- **EC2 en lugar de Fargate.** Con EC2, la IP pública de la instancia no cambia entre deploys del contenedor. Con Fargate, cada task nueva recibe su propia IP, por lo que la dirección cambiaría en cada deploy del pipeline si no hay un ALB delante.
- **Instancia sin reemplazo automático.** Si la instancia se cae, no se recrea sola. Un Auto Scaling Group con capacidad deseada 1 lo resolvería, pero por simplicidad del ejercicio no se aplicó.
- **Corte en cada deploy.** Hay una sola instancia y el contenedor usa el puerto 80 del host. El contenedor nuevo no puede arrancar mientras el viejo ocupa ese puerto, así que ECS detiene primero el viejo y la página queda sin servicio unos segundos.
- **State local.** El state de Terraform queda en la máquina de quien lo ejecuta, así que la infraestructura no está preparada para gestionarse desde CI/CD ni en equipo. La solución sería guardar el state en un bucket S3, accesible solo para el workflow de GitHub y los operadores.

El objetivo fue priorizar el pipeline CI/CD antes que la propia infraestructura donde se despliega la aplicación.
