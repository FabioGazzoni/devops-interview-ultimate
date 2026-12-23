# Configurar credenciales de AWS

Terraform usa las mismas credenciales que el AWS CLI. Requisito: [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html).

## 1. Crear un usuario IAM con access key

1. En la consola de AWS, ir a **IAM > Users > Create user**.
2. En permisos, elegir **Attach policies directly** y asignar `AdministratorAccess`.
3. Entrar al usuario creado, ir a **Security credentials > Create access key** y elegir **Command Line Interface (CLI)**.
4. Guardar el `Access key ID` y el `Secret access key`. El secret se muestra una sola vez.

## 2. Configurar un perfil

Un perfil con nombre evita mezclar estas credenciales con otras que ya estén configuradas en la máquina:

```bash
aws configure --profile prueba3
```

```
AWS Access Key ID [None]: <Access key ID>
AWS Secret Access Key [None]: <Secret access key>
Default region name [None]: us-east-2
Default output format [None]: json
```

La región debe coincidir con `region` en `infra/envs/prod/terraform.tfvars`.

## 3. Usar el perfil y verificar

```bash
export AWS_PROFILE=prueba3
aws sts get-caller-identity
```

El comando debe mostrar el ID de tu cuenta y el ARN del usuario creado. Con `AWS_PROFILE` exportado.
