# Prueba 1 - Diagrama de Red

A continuación se detallarán las decisiones tomadas respecto a la solución planteada para el primer problema de la prueba técnica.

## Marco de contexto

Antes de comenzar, se va a plantear un escenario hipotético y simplificado respecto a la solución propuesta al diagrama de red, para fundamentar las decisiones sobre los servicios y entornos elegidos.

Se toma como referencia una **pequeña startup** que quiere lanzar un buscador y comparador de precios de **repuestos automotores** publicados en distintos e-commerce. El objetivo es salir con un **MVP rápido** y de **bajo costo**.

- La búsqueda es **en tiempo real**: ante cada consulta, el sistema obtiene la información de las fuentes externas y la presenta al usuario.
- Los resultados se procesan y se **almacenan en una base de datos relacional** como **histórico**, para futuras consultas comparativas (por marca, período, tipo de envío, entre otros).
- Los precios pueden mostrarse en **distintas divisas**, normalizando los de productos extranjeros.
- Los usuarios se **registran** y acceden desde una **aplicación web en JavaScript**. Se guarda su modelo de suscripción, sus preferencias y su historial de búsquedas.
- La información de cada usuario debe ser **accesible con baja latencia**.
- La demanda es **variable**, con picos de consultas simultáneas, y el servicio debe **mantenerse disponible** ante la falla de componentes individuales.

El sistema consume **2 servicios externos**:

- **API de catálogo de proveedores**: agrega precios, disponibilidad y fichas técnicas de los distintos e-commerce.
- **API de cotización de divisas**: provee los tipos de cambio.

## Diagrama de red general

![](diagrama-red.png)

## Servicios utilizados

### S3 + CloudFront

El frontend en JavaScript se compila a archivos estáticos que se almacenan en un bucket S3 privado, accesible solo desde CloudFront mediante Origin Access Control. CloudFront distribuye el contenido desde ubicaciones edge con caché, lo que reduce la latencia y absorbe picos de carga sin llegar al backend. Además, enruta `/api/*` hacia el ALB, de modo que frontend y API comparten dominio y certificado TLS. Ambos servicios son gestionados y de alta disponibilidad, y se pagan por uso.

### AWS WAF

Una Web ACL asociada a CloudFront filtra todo el tráfico público antes de que llegue a S3 o al ALB. Aplica grupos de reglas gestionadas por AWS contra ataques comunes e IPs de mala reputación, y reglas rate-based que limitan las peticiones por IP. Esto protege al backend del scraping y del abuso, que además consumirían la cuota de las APIs externas.

### Amazon Route 53

Route 53 gestiona el DNS del dominio de la aplicación. Un registro alias apunta el dominio a la distribución de CloudFront, que es el único punto de entrada público tanto para el frontend como para la API.

### Amazon Cognito

Cognito User Pools gestiona el registro, el login y la recuperación de cuentas, y emite y firma los JWT con los que el frontend se autentica. El backend valida cada token localmente con las claves públicas del User Pool, sin almacenar sesiones ni administrar claves de firma, lo que acelera el MVP y delega una parte sensible de la seguridad. El servicio se cobra por usuario activo mensual, con un free tier de 10.000 MAU. Al crecer la base de usuarios activos, conviene evaluar el costo frente a un sistema de autenticación propio.

### Application Load Balancer (ALB)

El ALB se ubica en subredes públicas de dos AZs y recibe únicamente el tráfico `/api/*` que llega desde CloudFront. Distribuye las peticiones entre las tareas de ECS de ambas zonas y realiza health checks para excluir automáticamente las tareas que fallan. Escala de forma gestionada según el tráfico. No valida los JWT: esa responsabilidad queda en el backend, que de todas formas evalúa el contenido del token para autorizar cada operación.

### Amazon ECS (Fargate)

El backend corre como servicio de ECS con capacidad Fargate. Fargate elimina la administración de instancias y reduce el escalado a la cantidad de tareas, ajustada por Service Auto Scaling según métricas de CloudWatch. El servicio mantiene al menos 2 tareas en distintas AZs detrás del ALB. Con carga alta y estable se puede evaluar migrar a EC2 o usar Savings Plans sin cambiar la arquitectura.

La validación de los JWT emitidos por Cognito se realiza en la aplicación, que además evalúa sus claims y scope para autorizar cada operación.

### Repositorio de imágenes de contenedores

ECS puede descargar imágenes de cualquier registro compatible con Docker:

- **Amazon ECR**: las tareas acceden mediante su rol IAM, sin credenciales adicionales, y las descargas pueden mantenerse dentro de la red de AWS mediante VPC endpoints. Incluye escaneo de vulnerabilidades.
- **Registros externos** (Docker Hub, GitHub Container Registry, GitLab Container Registry): requieren credenciales almacenadas en Secrets Manager. Cada tarea nueva depende de la disponibilidad y los límites de descarga del registro, lo que puede afectar el escalado.

### Amazon Aurora Serverless v2

Aurora (compatible con PostgreSQL) almacena los datos estructurados que requieren integridad referencial y consultas con agregaciones: usuarios y suscripciones (asociados al identificador de Cognito), el catálogo de repuestos, marcas y proveedores, y el histórico de precios con su divisa, etc.

El almacenamiento se replica automáticamente en 3 AZs y el cómputo escala por ACUs según la demanda, sin dimensionar instancias de antemano. Una instancia writer y una reader en distintas AZs permiten el failover automático ante la caída de una zona.

El trade-off es un costo base mayor que una instancia RDS fija con carga estable, a cambio de elasticidad ante una demanda variable.

### Amazon DynamoDB

DynamoDB almacena los datos de acceso por clave que requieren baja latencia: las preferencias y el historial de búsquedas de cada usuario, y la caché de respuestas de las APIs externas. Los resultados del catálogo se guardan con un TTL de minutos y la última cotización conocida sirve como fallback si la API de divisas no responde.

Como el backend es stateless y las tareas de ECS no guardan datos en memoria, la caché compartida en DynamoDB permite que cualquier tarea atienda cualquier petición, que el autoscaling cree o elimine tareas sin perder datos y que no se repitan llamadas a las APIs externas.

En modo on-demand se paga por petición, escala automáticamente y replica los datos en varias AZs.

### Amazon VPC

La VPC abarca dos AZs, cada una con tres niveles de subred: 
- Públicas para el ALB y el NAT Gateway, con salida a internet mediante un Internet Gateway.
- Privadas de aplicación para las tareas de ECS.
- Privadas de datos para Aurora, sin ruta a internet.

Los Security Groups aplican mínimo privilegio entre capas: el ALB solo acepta tráfico de CloudFront, ECS solo del ALB y Aurora solo de ECS. Cada AZ tiene su propio NAT Gateway para la salida hacia las APIs externas.

El tráfico entre servicios circula por la red privada de AWS. ECS accede a Aurora por IP privada y a DynamoDB mediante un VPC Gateway Endpoint gratuito, evitando el costo por GB procesado del NAT Gateway y la exposición a internet. Solo el tráfico hacia las APIs externas y Cognito sale por el NAT.

El trade-off de costo es tener 2 NAT Gateways, un costo fijo por mes más el tráfico. Con uno solo, la caída de su AZ deja a ECS de ambas zonas sin salida hacia las APIs externas.

### Amazon CloudWatch

CloudWatch centraliza métricas y logs de todos los servicios:
- Las métricas de CPU, memoria y peticiones por tarea alimentan el Service Auto Scaling de ECS, que ajusta la cantidad de tareas según la demanda.
- Las alarmas notifican al equipo mediante SNS ante:
  - Errores 5XX, aumento de latencia o targets no saludables en el ALB.
  - Tareas de ECS por debajo del mínimo.
  - Aurora cerca de su capacidad máxima de ACUs.
  - Throttling en DynamoDB y errores del NAT Gateway.
- El backend publica además métricas propias de latencia y errores de cada API externa y de aciertos de la caché, ya que su disponibilidad no es visible desde AWS.

## Cumplimiento de requisitos

- **Cargas variables**: ECS ajusta la cantidad de tareas según métricas de CloudWatch, Aurora Serverless v2 escala su cómputo por ACUs y DynamoDB on-demand escala por petición. CloudFront y la caché en DynamoDB absorben picos sin llegar al backend ni a las APIs externas.
- **Alta disponibilidad**: todos los componentes se distribuyen en dos AZs: tareas de ECS, ALB, NAT Gateways y las instancias writer y reader de Aurora. S3, CloudFront, DynamoDB, Cognito y Route 53 son servicios gestionados con redundancia propia.
- **Frontend en JavaScript**: se sirve como contenido estático desde S3 a través de CloudFront.
- **Base de datos relacional y no relacional**: Aurora almacena los datos estructurados y el histórico de precios. DynamoDB, los datos de acceso por clave y la caché.
- **Dos microservicios externos**: el backend consume la API de catálogo de proveedores y la API de cotización de divisas a través de los NAT Gateways, con caché y fallback en DynamoDB.
- **Soluciones distribuidas**: el backend stateless permite que cualquier tarea atienda cualquier petición, y el estado vive en servicios distribuidos por diseño: el almacenamiento replicado de Aurora, las particiones de DynamoDB y la red edge de CloudFront.
