# Prueba 3 - Desafío adicional: ambientes, versionado y rollback

Propuesta de cómo extender el pipeline para soportar dos ambientes y un flujo de deploy más robusto.

La idea central: el nginx se desplegaría en dos ambientes, **staging** y **production**, cada uno en su propia cuenta de AWS. Staging recibiría cada cambio en `main` y production solo cambiaría al crear un tag de release. Production nunca reconstruiría la imagen: copiaría a su propio registro exactamente la que se probó en staging.

![Diagrama de infraestructura propuesta](diagrama-infra.png)

## 1. Ambientes diferenciados

Cada ambiente viviría en una cuenta de AWS distinta, dentro de una misma AWS Organization. Es el aislamiento más fuerte que ofrece AWS: ningún error en staging puede afectar lo que corre en production.

| | staging | production |
|---|---|---|
| Se despliega con | push a `main` que cambie `prueba-3/index.html` o `prueba-3/Dockerfile` | tag de release `v*` (por ejemplo `v1.0.0`) |
| Cuenta de AWS | staging | production |
| Imágenes en su ECR | una por cada push a `main` | solo las publicadas en una release |
| Quién puede asumir el rol | jobs que corren en la rama `main` | jobs que corren en el GitHub Environment `production` |

- **Un OIDC provider por cuenta.** GitHub se registra como proveedor de identidad en cada cuenta, y el rol de cada una restringe qué jobs pueden asumirlo. Ningún job de `main` puede obtener credenciales de production.
- **Un ECR por cuenta.** Destruir staging no borra las imágenes de production, y el rollback de production solo usa su propio registro.
- **Acceso entre cuentas mínimo.** El único vínculo es que el ECR de staging tendría una policy de repositorio que le permite al rol de deploy de production **leer** imágenes. El permiso lo da el recurso, así que production no necesita credenciales de staging.

## 2. Pipeline

El pipeline tendría dos etapas independientes. La de staging es el pipeline actual sin cambios, apuntado a la cuenta de staging. La de production es nueva y consta de 2 jobs, resolve y deploy:

```mermaid
flowchart LR
    subgraph staging["Etapa staging: push a main"]
        L[lint] --> B["build"] --> S["deploy staging"]
    end
    subgraph production["Etapa production: tag v* o ejecución manual"]
        R["resolve"] --> P["deploy production"]
    end
    S -. "misma imagen (copia por digest)" .-> P
```

| Evento | Etapa | Jobs |
|---|---|---|
| Pull request a `main` | staging (solo validación) | lint, build sin push |
| Push a `main` | staging | lint, build, deploy staging |
| Tag `v*` | production | resolve, deploy production |
| Ejecución manual con una `version` | production (rollback) | resolve, deploy production |

### Etapa staging: push a `main`

Los mismos jobs y steps que el pipeline actual; la única diferencia es que las variables y el rol apuntan a la cuenta de staging.

**lint**: análisis estático, sin credenciales.
- Revisa el Dockerfile (hadolint) y la estructura del `index.html` (htmlhint).

**build**: verifica que la imagen se construye y funciona, y en `main` la publica.
- Construye la imagen.
- Smoke test: levanta el contenedor y compara la respuesta de nginx con el `index.html` del repositorio.
- Preflight (solo push): verifica las variables y que existan el repositorio ECR, la task definition, el servicio y una instancia registrada en el cluster de staging.
- Obtiene credenciales de la cuenta de staging por OIDC (solo push).
- Sube al ECR de staging la misma imagen que pasó el smoke test, con el SHA del commit como tag (solo push).

**deploy staging**: solo en push, después de build.
- Toma la task definition vigente, le cambia la imagen, actualiza el servicio y espera a que se estabilice.

### Etapa production: tag `v*` o ejecución manual

Los dos jobs corren en el GitHub Environment `production`, el único que puede asumir el rol de la cuenta de production.

**resolve**: valida la release.
- Obtiene el SHA del commit al que apunta el tag (el pusheado o el ingresado a mano).
- Obtiene credenciales de la cuenta de production por OIDC.
- Preflight: verifica las variables del environment y los recursos de la cuenta producción.
- Verifica que la imagen del SHA exista en el ECR de production o en el de staging.

**deploy production**: después de resolve.
- Promueve la imagen: si el SHA no está en el ECR de production, lo copia desde el ECR de staging conservando el digest. Si ya está (un rollback o un re-deploy), la copia se saltea.
- Despliega por digest: toma la task definition vigente, le cambia la imagen, actualiza el servicio y espera a que se estabilice.


## 3. Versionado de imágenes

- Cada imagen se identifica con el **SHA del commit**: un identificador único por build que permite saber qué código corre en cada ambiente.
- Los dos ECR tienen **tags inmutables**, así que un tag nunca se pisa.
- El tag de release (`v1.0.0`) es un tag de git, no de la imagen: el pipeline lo resuelve al SHA de su commit y promueve esa imagen.
- La copia conserva el **digest**, y production despliega por digest: hay garantía de que lo que corre en production es byte a byte lo que se probó en staging.

Publicar una release, una vez verificado el commit en staging:

```bash
git tag v1.0.0 <sha>
git push origin v1.0.0
```

## 4. Rollback

**Automático.** El servicio ECS tiene activado el *deployment circuit breaker* con rollback: si las tasks de la revisión nueva no logran quedar corriendo (la imagen no baja, el contenedor se cae), ECS vuelve solo a la revisión anterior y el job de deploy falla.

**Manual**, para un deploy que funciona pero tiene un error:

1. Mitigar: ejecutar el workflow a mano con la última release sana como `version`. La imagen ya está en el ECR de production, así que se redespliega sin reconstruir y sin depender de staging. Queda registrado quién lo ejecutó y qué versión desplegó.
2. Corregir: `git revert` del cambio en `main` y un tag nuevo, para que el código vuelva a coincidir con lo desplegado.


Último recurso, si GitHub no está disponible: apuntar el servicio de production a la revisión anterior de su task definition con `aws ecs update-service`.

## Trade-offs

Además de los trade-offs base del problema, se agregan los siguientes:

- **Publicar una release depende de staging.** La imagen se copia desde el ECR de staging, así que sin staging no se puede promover una versión nueva.
- **Dos cuentas.** Más aislamiento a cambio de más gestión (Organizations, cuentas, accesos).
