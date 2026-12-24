# DevOps Interview — Prueba Técnica

> **Importante:** la prueba técnica completa debe ser entregada en un único repositorio.
>
> El enunciado original de cada prueba se encuentra en [`Devops - Prueba Técnica.pdf`](<Devops - Prueba Técnica.pdf>).

## Alcance

| Prueba | Consigna base | Desafío adicional |
|--------|:-------------:|:-----------------:|
| 1 — Diagrama de Red | ✅ | ❌ |
| 2 — Deployment Django + React.js | ✅ | ✅ |
| 3 — CI/CD con nginx | ✅ | ✅ |

## Índice

| Prueba | Descripción | Documentación |
|--------|-------------|---------------|
| 1 — Diagrama de Red | Arquitectura de una aplicación web en AWS con alta disponibilidad y cargas variables. | [prueba-1/README.md](prueba-1/README.md) |
| 2 — Deployment Django + React.js | Dockerfiles del backend y del frontend y un `docker-compose.yml` que levanta todos los servicios. Desafío adicional: despliegue en Kubernetes local con k3d. | [prueba-2/README.md](prueba-2/README.md), [desafío adicional](prueba-2/desafio_adicional/README.md) |
| 3 — CI/CD con nginx | Imagen nginx y pipeline de GitHub Actions que buildea y actualiza el servicio ante cambios en `index.html`. Desafío adicional: propuesta de ambientes staging y production en cuentas separadas, versionado y rollback. | [prueba-3/README.md](prueba-3/README.md), [desafío adicional](prueba-3/desafio_adicional/README.md) |

## Uso de IA

El detalle de cómo se usaron herramientas de IA en cada prueba está en [USO-IA.md](USO-IA.md).
