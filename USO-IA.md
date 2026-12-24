# Uso de IA

## 1. Herramientas y skills

| Herramienta | Dónde se usó | Para qué |
|-------------|--------------|----------|
| Gemini (chat) | Prueba 1 | Debatir y definir la primera versión de la arquitectura de infraestructura. |
| Claude Code (CLI) | Pruebas 1, 2 y 3, documentación | Asistente de código en el repositorio. |

Plugins de Claude Code activos durante el trabajo:

- **ponytail**: orienta las soluciones hacia lo mínimo necesario (YAGNI, stdlib y funcionalidades nativas antes que dependencias nuevas).
- **caveman**: reduce la verbosidad de las respuestas del asistente en el chat. No afecta el código ni la documentación generada.

## 2. Flujo de trabajo

El trabajo con IA siguió cuatro etapas. En todas, la IA propone y ejecuta, mientras que las decisiones, la validación y la aprobación de cada resultado son mías.

### 2.1 Puesta en contexto

Antes de planificar, la IA recorre el proyecto: el enunciado, el código provisto y la estructura del repositorio. Mi aporte en esta etapa es mínimo y deliberado: unos pocos comentarios para orientar, sin condicionar todavía la solución. El objetivo es que la IA tenga un panorama inicial propio antes de proponer nada.

### 2.2 Planificación

Con el contexto armado, se construye un documento de planificación que define:

- los objetivos, bien delimitados.
- las etapas de trabajo, claramente diferenciadas.
- las herramientas a utilizar.

Siempre que es posible, el plan incluye diagramas de flujo, temporales y de estados. En esta etapa mi participación es central: discuto las propuestas, descarto alternativas, ajusto el alcance y apruebo el plan final antes de escribir código.

### 2.3 Implementación

El desarrollo avanza en etapas progresivas, siguiendo el plan. Al cerrar cada etapa controlo que el resultado refleje lo que buscaba antes de pasar a la siguiente. Si no lo hace, se corrige en ese momento.

### 2.4 Revisión

Con todo implementado, se pulen los detalles más finos y se retoman los puntos que no terminaban de convencerme.

### Tareas simples

Para implementaciones pequeñas o cambios simples no se arma un plan completo. Se pasa directo a la ejecución, con retroalimentación mía a medida que se desarrolla.

### Código generado

Los scripts, manifiestos, Dockerfiles y archivos docker-compose fueron generados con IA y revisados por mí. Cuando algo no lo manejaba con claridad, pregunté hasta entenderlo y, con ese criterio, decidí dejarlo, modificarlo o eliminarlo si no me convencía.

## 3. Síntesis de prompts

Los prompts fueron iterativos, así que se resumen por tipo de pedido y no se transcriben.

### Prueba 1 — Diagrama de Red

- Con Gemini: debatir alternativas de arquitectura en AWS para un escenario concreto (un MVP de bajo costo con demanda variable) y definir una primera versión de los servicios.
- Con Claude Code: contrastar esa primera versión con los requisitos del enunciado y redactar la justificación de cada servicio y cómo cumple cada requisito.
- Analizar trade-offs puntuales: Aurora Serverless frente a RDS fijo, un NAT Gateway frente a uno por AZ, Cognito frente a una autenticación propia, ECR frente a un registro externo.

### Prueba 2 — Deployment Django + React.js

- Analizar el código provisto y detectar qué impide dockerizarlo y desplegarlo: la URL de la API fija en el build, el `flush` de la base en cada arranque, la falta de un endpoint de salud y los nombres distintos de las variables de entorno.
- Generar los Dockerfiles multi-stage con usuario non-root y el `docker-compose.yml` con el healthcheck de Postgres y la red interna.
- Definir la infraestructura en AWS con AWS CLI y el script `deploy.sh`.
- Probar el despliegue completo en local contra el emulador Floci antes de usar una cuenta real.

### Prueba 3 — CI/CD con nginx

- Diseñar un pipeline de GitHub Actions que se dispare solo ante cambios en `index.html` o en el `Dockerfile`, validando en los pull requests y desplegando en los push a `main`.
- Agregar validaciones previas (lint, smoke test, preflight de variables e infraestructura) para que los errores fallen temprano y con un mensaje claro.
- Definir la infraestructura con Terraform (ECR, ECS sobre EC2 y rol de OIDC para GitHub) y documentar sus trade-offs.

### Documentación

- Redactar y revisar los README de cada prueba y este documento a partir de lo implementado.

## 4. Conceptos aplicados

La IA generó gran parte del código, pero cada resultado se apoya en conceptos técnicos que tuve que entender para poder evaluarlo: saber por qué una solución es correcta es lo que permite decidir si se deja, se modifica o se descarta. Esta sección lista esos conceptos por prueba.

No todos surgieron del mismo lado. Algunos los propuse yo desde el inicio, como requisitos o decisiones de diseño que la IA tuvo que respetar. Otros los propuso la IA durante la planificación o la implementación; en esos casos pregunté hasta entenderlos y recién entonces decidí incorporarlos, ajustarlos o descartarlos. En ambos casos, lo que quedó en la entrega es criterio que asumo como propio, no algo delegado en la IA.

### Prueba 1 — Diagrama de Red

- **Alta disponibilidad multi-AZ**: cada componente con estado o punto de entrada se replica en dos zonas (tareas de ECS, ALB, NAT Gateways, writer y reader de Aurora).
- **Escalado elástico**: Service Auto Scaling en ECS, ACUs en Aurora Serverless v2 y DynamoDB on-demand.
- **Backend stateless**: el estado vive en servicios distribuidos, lo que permite que cualquier tarea atienda cualquier petición y que el autoscaling agregue o quite tareas sin perder datos.
- **Persistencia políglota**: base relacional para datos con integridad referencial y no relacional para acceso por clave con baja latencia.
- **Caché y fallback** de las APIs externas con TTL en DynamoDB.
- **Defensa en profundidad**: WAF en el borde, subredes por capa y Security Groups con mínimo privilegio.
- **CDN y origen único**: CloudFront sirve el frontend y enruta `/api/*` al backend bajo el mismo dominio.
- **Observabilidad**: métricas y alarmas, incluidas métricas propias de las dependencias externas.

### Prueba 2 — Deployment Django + React.js

- **Builds multi-stage**: las imágenes finales no llevan compiladores, Node ni dependencias de build.
- **Contenedores non-root** para reducir el impacto de una vulnerabilidad.
- **Un proceso por contenedor**, orquestados con Compose.
- **Orden de arranque con healthchecks**: `depends_on` con `condition: service_healthy` frente a esperar solo a que el contenedor arranque.
- **Aislamiento de red**: la base solo es accesible desde el backend, en una red `internal`.
- **Configuración en build time frente a runtime**: la URL de la API queda fija en el bundle de React, por lo que se pasa como build arg.
- **Separar configuración y secretos**: variables de entorno para la configuración y Secrets Manager para las credenciales.
- **Servicios gestionados frente a contenedores propios**: RDS en lugar de Postgres en un contenedor, y S3 con CloudFront en lugar de nginx en Fargate.
- **Paridad entre entornos**: el mismo `deploy.sh` corre contra el emulador local y contra AWS, y solo cambia el endpoint.

### Prueba 3 — CI/CD con nginx

- **Triggers por ruta** (`paths`), para que el pipeline solo corra ante cambios relevantes.
- **Fail fast**: lint, smoke test y preflight antes de publicar o desplegar.
- **Build once, deploy many**: se publica la misma imagen que pasó el smoke test.
- **Tags inmutables por commit** (SHA), que dan trazabilidad y versiones disponibles para volver atrás.
- **Credenciales temporales con OIDC**, sin access keys guardadas en GitHub.
- **Infraestructura como código** con Terraform.
- **Rollback automático** con el circuit breaker de ECS si el servicio no se estabiliza.
- **Control de concurrencia** para que dos deploys no compitan entre sí.
