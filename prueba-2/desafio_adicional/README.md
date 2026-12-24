# Prueba 2 - Desafío adicional: Kubernetes local con k3d

Despliegue de la misma aplicación en un cluster de Kubernetes local, reutilizando los Dockerfiles de [prueba-2](../README.md) sin modificarlos.

![Diagrama de Kubernetes](diagrama-k8s.png)

## Requisitos

- [Docker](https://docs.docker.com/get-started/get-docker/)
- [k3d](https://k3d.io/stable/#installation) v5
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- Puerto 80 del host libre.

## Levantar, actualizar y eliminar

Desde `prueba-2/desafio_adicional/`:

``` bash
./up.sh                      # crea el cluster y despliega la aplicación en http://localhost
./up.sh                      # con el cluster ya creado, reconstruye las imágenes y actualiza los pods
k3d cluster delete prueba-2  # elimina el cluster y todos sus datos
```

`k3d cluster delete` borra los contenedores de los nodos y del balanceador, la red, los volúmenes (incluidos los datos de Postgres) y la entrada del cluster en la kubeconfig. Las imágenes construidas quedan en el Docker local.

Para ver el estado: `kubectl --context k3d-prueba-2 -n prueba-2 get pods`.

### Qué ejecuta `up.sh`

1. Crea el cluster con [`k3d.yaml`](k3d.yaml) si no existe: un nodo server y un nodo agent, con el puerto 80 del host publicado en el balanceador de k3d. No cambia el contexto actual de `kubectl`; el script usa `--context k3d-prueba-2`.
2. Construye las imágenes con los Dockerfiles de `../backend` y `../frontend`. El frontend se construye con `REACT_APP_API_SERVER=/api/`, igual que en AWS, para que la API se acceda en el mismo origen a través del Ingress.
3. Les pone como tag el commit actual, más un timestamp si hay cambios sin commitear en `backend/` o `frontend/`. Así cada build tiene un tag único y nunca se usa solo `latest`.
4. Importa las imágenes en los nodos con `k3d image import`, sin necesidad de un registro.
5. Aplica los manifiestos de [`k8s/`](k8s) con `kubectl apply -k`, a través de un overlay temporal de Kustomize que solo fija el tag de las imágenes. Si el tag cambió, los Deployments hacen un rolling update: el pod nuevo reemplaza al anterior recién cuando pasa su readiness probe.
6. Espera a que la base, el backend y el frontend estén listos (`kubectl rollout status`) y a que la API responda a través del Ingress, ya que Traefik tarda unos segundos en registrar los pods nuevos. Luego muestra la URL.

Si una actualización falla, se vuelve a la versión anterior con `kubectl --context k3d-prueba-2 -n prueba-2 rollout undo deployment/backend` (o `frontend`).

## Manifiestos

Un archivo por componente en [`k8s/`](k8s), agrupados con [`kustomization.yaml`](k8s/kustomization.yaml), que además fija el namespace `prueba-2`:

- [`namespace.yaml`](k8s/namespace.yaml): namespace de la aplicación.
- [`configmap.yaml`](k8s/configmap.yaml): variables no sensibles, compartidas por la base y el backend.
- [`secret.yaml`](k8s/secret.yaml): contraseña de la base y `SECRET_KEY` de Django.
- [`db.yaml`](k8s/db.yaml): StatefulSet de Postgres con su volumen (PVC) y Service.
- [`networkpolicy.yaml`](k8s/networkpolicy.yaml): solo el backend puede conectarse a Postgres.
- [`backend.yaml`](k8s/backend.yaml): Deployment y Service del backend.
- [`frontend.yaml`](k8s/frontend.yaml): Deployment y Service del frontend.
- [`ingress.yaml`](k8s/ingress.yaml): `/api` al backend y el resto al frontend.

## Justificación de las decisiones

### Herramientas

- **k3d**: corre k3s, una distribución liviana y certificada de Kubernetes, en contenedores de Docker. Trae Traefik como ingress controller y el provisioner de volúmenes `local-path`, por lo que el cluster queda listo sin instalar nada más. Los manifiestos son Kubernetes estándar y funcionarían igual en kind o minikube.
- **Traefik**: ingress controller por defecto de k3s. Se usa el recurso estándar `Ingress`, no los CRDs propios de Traefik, para no atar los manifiestos al controlador. Se descartó ingress-nginx porque el proyecto fue retirado.
- **Kustomize en lugar de Helm**: viene integrado en `kubectl` y alcanza para agrupar los manifiestos y fijar el namespace y el tag de las imágenes.

### Recursos de Kubernetes

- **Services ClusterIP**: frontend, backend y base solo son accesibles dentro del cluster. Lo único expuesto es el Service LoadBalancer de Traefik, que k3d publica en el puerto 80 del host.
- **Ingress con un mismo origen**: frontend y API se sirven desde `http://localhost`.
- **StatefulSet para Postgres**: le da al pod una identidad fija y su propio volumen, y nunca levanta dos pods con el mismo volumen, lo que corrompería la base. Con una sola réplica alcanza un Service ClusterIP, con mas réplicas haría falta un Service headless o Services separados para escritura y lectura.
- **NetworkPolicy**: por defecto, cualquier pod puede conectarse a cualquier otro. La política solo permite tráfico hacia Postgres desde los pods del backend, como la red `internal` del docker-compose.
- **Probes**: el backend usa `/api/health` como startup, readiness y liveness probe. La startup probe le da tiempo a esperar a la base y migrar antes de recibir tráfico. La base usa `pg_isready`.
- **`requests` y `limits`**: reservan y limitan CPU y memoria en cada pod, para que un componente no le quite recursos a otro, en especial a Postgres.
- **Sin token de la API en los pods** (`automountServiceAccountToken: false`): la aplicación no usa la API de Kubernetes, así que un pod comprometido no obtiene credenciales del cluster.

### Nodos y la base de datos

El cluster tiene un nodo server, con el control plane y los componentes de k3s (Traefik, CoreDNS, `local-path`), y un nodo agent para los pods de la aplicación. Así la aplicación no compite por recursos con el control plane.

Separar control plane y aplicación es lo habitual en producción, donde además el control plane suele ser gestionado (EKS, GKE) y no admite pods de aplicación. En k3d, de todas formas, los nodos son contenedores de la misma máquina, por lo que no dan alta disponibilidad real. Si el agent cae, cae toda la aplicación, y el volumen `local-path` vive en el disco de ese nodo, sin réplica.

En producción, lo ideal es dejar la base de datos fuera del cluster con un servicio gestionado, como RDS en AWS, y que el cluster solo corra la aplicación sin estado. Si se quiere administrar todo con Kubernetes, la base debe correr con réplicas en distintos nodos, en máquinas o VMs distintas, con almacenamiento en red en lugar de `local-path` y reglas de anti-affinity para que las réplicas no compartan nodo.

### Variables de entorno y secretos en un ambiente real

El ConfigMap separa la configuración de la imagen, y puede variar por ambiente sin reconstruirla. El Secret de este repositorio es solo para local: en un ambiente real no se versiona, sino que se sincroniza desde un gestor de secretos, por ejemplo con External Secrets Operator leyendo de AWS Secrets Manager.

### Despliegue continuo

En un entorno real, actualizar las imágenes debería formar parte de un proceso automatizado y seguro. `up.sh` resuelve esta necesidad únicamente en el entorno local:

- **CI/CD**: el pipeline construye la imagen con un tag único, la publica en un registro y actualiza el Deployment. Debe usar una ServiceAccount `deployer` con un Role limitado a modificar los Deployments del namespace, en lugar de credenciales de administrador.
- **GitOps**: el pipeline actualiza el tag en el repositorio y Argo CD, ejecutándose dentro del cluster con su propia ServiceAccount, aplica el cambio. El pipeline no necesita acceso directo al cluster y, para volver a una versión anterior, basta con revertir el commit correspondiente.
