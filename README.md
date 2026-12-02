# Proyecto Tero — Plataforma E-Commerce & Arquitectura DevOps (ORT Uruguay)

Tero es un marketplace basado en microservicios (tienda, catálogo, carrito, checkout, órdenes y panel de administración) preparado para operar tanto de forma local con contenedores aislados como en la nube sobre **AWS EKS** con pipelines **DevSecOps** de integración y despliegue continuo.

- **Obligatorio:** Certificado en DevOps — Universidad ORT Uruguay (Agosto 2026)
- **Equipo:**
  - **Nicolás Ceglán (338602)** — Propietario del repositorio GitHub y responsable de cuenta AWS **Prod**
  - **Axel Darnauchans (314298)** — Colaborador/Revisor y responsable de cuentas AWS **Dev** y **Test**

> Los nombres técnicos originales (`catalog`, `carts`, `orders`, `checkout`, prefijos `RETAIL_*` y usuario local `retail_user`) se mantienen para preservar compatibilidad con el código base de la aplicación.

---

## 1. Arquitectura General y Microservicios

La solución cloud replica el patrón de **AWS EKS + AWS Load Balancer Controller + RDS privado + CloudWatch + Lambda** dentro de las restricciones de **AWS Academy Learner Lab** (`us-east-1`), reutilizando `LabRole` mediante metadata IMDS con `hop_limit = 2`, sin `NAT Gateway`, sin `KMS` personalizado y sin `WAF/Shield`.

```mermaid
flowchart LR
    User["Usuario / Navegador"] -->|HTTP :80| ALB["ALB Público Compartido (AWS LB Controller)"]
    User -->|HTTP :8081| ALB

    subgraph AWS["AWS Academy Learner Lab (us-east-1) · VPC Aislada"]
        ALB -->|":80 -> ui:8080"| UI["ui (Node 22 Alpine)"]
        ALB -->|":8081 -> admin:8080"| Admin["admin (Node 22 Alpine)"]

        subgraph EKS["Amazon EKS 1.35 · Managed Node Group AL2023 (t3.medium, LabRole)"]
            UI -->|HTTP ClusterIP| Catalog["catalog (Go 1.27 · Alpine 3.23)"]
            UI -->|HTTP ClusterIP| Carts["carts (Python 3.12 · Alpine)"]
            UI -->|HTTP ClusterIP| Checkout["checkout (NestJS · Node 22)"]
            UI -->|HTTP ClusterIP| Orders["orders (Go 1.27 · Distroless)"]
            Checkout -->|HTTP| Orders
            Checkout -->|TCP :6379| Redis["Redis 7 (ClusterIP)"]
            DBInit["Job db-init"] -.->|Inicializa esquemas| RDS
            FluentBit["Fluent Bit DaemonSet (kube.*)"]
        end

        Catalog & Carts & Orders & Admin -->|PostgreSQL SSL| RDS["RDS PostgreSQL 16 (Subredes privadas)"]
    end

    ECR["Amazon ECR (6 repos)"] -.->|Pull imágenes| EKS
    FluentBit -->|Logs JSON /tero/<env>/app| CW["CloudWatch Logs + Dashboard + 5 Alarmas"]
    CW -->|Alarma| SNS["Amazon SNS"] --> Lambda["AWS Lambda (alert_handler.py)"]
```

### Inventario de servicios

| Servicio | Carpeta | Stack / Runtime | Puerto / Exposición | Usuario contenedor | Notas críticas |
|---|---|---|---|---|---|
| **ui** | `src/ui` | TypeScript / Express (Node 22 Alpine) | `:80` (ALB → `:8080`) | UID `10001` | Proxy reverso interno vía DNS `ClusterIP` |
| **admin** | `src/admin` | TypeScript / Express (Node 22 Alpine) | `:8081` (ALB → `:8080`) | UID `10001` | Auth JWT *fail-fast* (`requireEnv()`), logs JSON de login y RDS SSL |
| **checkout** | `src/checkout` | TypeScript / NestJS (Node 22 + Yarn 4) | `:8080` (`ClusterIP`) | UID `10001` | Sesiones en Redis (`redis:6379`) y creación de órdenes en `orders` |
| **catalog** | `src/catalog` | Go 1.27 / Gin + GORM (`alpine:3.23`) | `:8080` (`ClusterIP`) | UID `10001` | `CGO_ENABLED=1`, RDS `catalogdb` con SSL y `/chaos/*` según `ENABLE_CHAOS` |
| **orders** | `src/orders` | Go 1.27 / Gin + GORM (`distroless:nonroot`) | `:8080` (`ClusterIP`) | UID `65532` | Binario estático `CGO_ENABLED=0` y RDS `orders` con SSL |
| **carts** | `src/cart` | Python 3.12 / FastAPI (`python:3.12-alpine`) | `:8080` (`ClusterIP`) | UID `10001` | Reconexión automática a `cartdb` y `/health` HTTP `503` si cae la DB |
| **db** | — | PostgreSQL 16 | `:5432` (red privada) | — | Local vía Docker (`init-db.sql`); en AWS vía RDS (`db.t3.micro`) |
| **redis** | — | Redis 7 Alpine | `:6379` (`ClusterIP`) | — | Sin exposición al host |

Todos los microservicios devuelven `APP_VERSION` en `GET /health` y emiten logs JSON estructurados a `stdout`.

---

## 2. Requisitos Previos

### Para ejecución local
- [Docker](https://docs.docker.com/get-docker/) 24+ y [Docker Compose](https://docs.docker.com/compose/install/) v2.20+
- Node.js 20+ (opcional, para correr pruebas **Newman** localmente)

### Para despliegue en AWS EKS y CI/CD
- Dos cuentas de **AWS Academy Learner Lab** (`us-east-1`) con rol `LabRole` disponible:
  - Cuenta de **Axel:** ambientes `dev` y `test` (VPCs separadas)
  - Cuenta de **Nicolás:** ambiente `prod`
- Un bucket S3 en cada cuenta AWS para el estado remoto de Terraform con patrón `tero-tfstate-<account-id>` (**creado y versionado automáticamente por `_deploy-env.yml`** en el primer despliegue; no requiere creación manual previa para CI/CD).
- Herramientas CLI locales (si se opera manualmente desde terminal):
  - `terraform >= 1.10`, `aws` CLI v2, `kubectl`, `helm >= 3`, `envsubst` (gettext) y `jq`
- **GitHub Environments** configurados en el repositorio (`dev`, `test`, `prod`) con sus credenciales de sesión Learner Lab y secretos propios del ambiente.
  - > **Importante (Learner Lab):** las credenciales temporales (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`) caducan al cerrar o vencer la sesión del laboratorio; renovalas en el GitHub Environment correspondiente antes de ejecutar `deploy.yaml` o `destroy.yaml`.

---

## 3. Inicio Rápido (Desarrollo Local)

1. Copiá la plantilla de variables de entorno y completá valores locales (`.env` está ignorado en `.gitignore`):
   ```bash
   cp .env.example .env
   ```
2. Levantá todos los servicios con Docker Compose:
   ```bash
   docker compose up --build
   ```
3. Verificá acceso y trazabilidad de versión:

| Endpoint / Interfaz | URL |
|---|---|
| Tienda (UI) | `http://localhost:8080` |
| Panel de Administración | `http://localhost:8081` |
| Health UI / Admin | `http://localhost:8080/health` · `http://localhost:8081/health` |

> PostgreSQL y Redis no exponen puertos hacia el host y corren exclusivamente en la red `backend` (`internal: true`).

### Comandos útiles en local

```bash
# Detener contenedores manteniendo datos
docker compose down

# Detener y borrar volúmenes (reiniciar PostgreSQL e init-db.sql)
docker compose down -v

# Reconstruir un servicio específico
docker compose up --build <servicio>

# Seguir logs JSON estructurados
docker compose logs -f <servicio>
```

---

## 4. Variables de Entorno y Secretos

### Plantilla local (`.env` basado en `.env.example`)

| Variable | Uso | Valor ejemplo en `.env.example` |
|---|---|---|
| `POSTGRES_USER` | Usuario PostgreSQL local | `retail_user` |
| `POSTGRES_PASSWORD` | Contraseña PostgreSQL local | `CHANGE_ME_LOCAL_DB_PASSWORD` |
| `POSTGRES_DB` | Base inicial PostgreSQL | `orders` |
| `DB_SSLMODE` | SSL en DB (`disable` local / `require` en RDS) | `disable` |
| `ADMIN_USERNAME` | Usuario del panel admin | `admin` |
| `ADMIN_PASSWORD` | Contraseña del panel admin | `CHANGE_ME_LOCAL_ADMIN_PASSWORD` |
| `ADMIN_JWT_SECRET` | Clave de firma JWT (mín. 32 caracteres) | `CHANGE_ME_LOCAL_JWT_SECRET_MIN_32_CHARS` |
| `COOKIE_SECURE` | Flag `Secure` en cookies HTTP/HTTPS | `false` |
| `ENABLE_CHAOS` | Habilita rutas `/chaos/*` en `catalog` | `false` |
| `APP_VERSION` | Versión reportada en `/health` y logs | `local` |

### Variables por servicio (Compose y Kubernetes `ConfigMap` / `Secret`)

- **UI:** `RETAIL_UI_ENDPOINTS_CATALOG`, `RETAIL_UI_ENDPOINTS_CARTS`, `RETAIL_UI_ENDPOINTS_CHECKOUT`, `RETAIL_UI_ENDPOINTS_ORDERS`, `APP_VERSION`.
- **Catalog:** `RETAIL_CATALOG_PERSISTENCE_PROVIDER`, `RETAIL_CATALOG_PERSISTENCE_ENDPOINT`, `RETAIL_CATALOG_PERSISTENCE_DB_NAME` (`catalogdb`), `RETAIL_CATALOG_PERSISTENCE_USER`, `RETAIL_CATALOG_PERSISTENCE_PASSWORD`, `RETAIL_CATALOG_PERSISTENCE_SSLMODE`, `ENABLE_CHAOS`, `GIN_MODE`.
- **Carts:** `CART_PERSISTENCE_PROVIDER`, `CART_POSTGRES_HOST`, `CART_POSTGRES_PORT`, `CART_POSTGRES_DB` (`cartdb`), `CART_POSTGRES_USER`, `CART_POSTGRES_PASSWORD`, `CART_POSTGRES_SSLMODE`, `PORT`.
- **Orders:** `RETAIL_ORDERS_PERSISTENCE_ENDPOINT`, `RETAIL_ORDERS_PERSISTENCE_NAME` (`orders`), `RETAIL_ORDERS_PERSISTENCE_USERNAME`, `RETAIL_ORDERS_PERSISTENCE_PASSWORD`, `RETAIL_ORDERS_PERSISTENCE_SSLMODE`, `GIN_MODE`.
- **Checkout:** `RETAIL_CHECKOUT_PERSISTENCE_PROVIDER` (`redis`), `RETAIL_CHECKOUT_PERSISTENCE_REDIS_URL` (`redis://redis:6379`), `RETAIL_CHECKOUT_ENDPOINTS_ORDERS`.
- **Admin:** `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_SSLMODE`, `ADMIN_USERNAME`, `ADMIN_PASSWORD`, `ADMIN_JWT_SECRET`, `COOKIE_SECURE` (todas las credenciales validadas al arranque con `requireEnv()`).

### Secretos y Variables en GitHub Environments (`dev`, `test`, `prod`)

| Nombre | Tipo | Descripción |
|---|---|---|
| `AWS_ACCESS_KEY_ID` | Secret | Credencial temporal de Learner Lab de la cuenta del ambiente |
| `AWS_SECRET_ACCESS_KEY` | Secret | Clave secreta de Learner Lab |
| `AWS_SESSION_TOKEN` | Secret | Token de sesión de Learner Lab |
| `DB_PASSWORD` | Secret | Contraseña maestra de RDS (inyectada como `TF_VAR_db_password` y Kubernetes `Secret`) |
| `ADMIN_PASSWORD` | Secret | Contraseña del panel admin (Kubernetes `Secret`) |
| `ADMIN_JWT_SECRET` | Secret | Secreto de firma JWT (Kubernetes `Secret`) |
| `ALERT_WEBHOOK_URL` | Secret (opcional) | Webhook HTTPS para reenvío de alertas desde Lambda (`TF_VAR_alert_webhook_url`) |
| `ALERT_EMAIL` | Variable (opcional) | Email suscripto al tópico SNS de alertas (`vars.ALERT_EMAIL` → `TF_VAR_alert_email`) |

> El nombre del bucket de estado (`tero-tfstate-<account-id>`) se calcula automáticamente con `aws sts get-caller-identity` en `_deploy-env.yml` y `destroy.yaml` (no requiere secret/variable adicional). El usuario administrador (`ADMIN_USERNAME`) se define en [`k8s/01-configmap.yaml`](./k8s/01-configmap.yaml) como `admin`.

---

## 5. Infraestructura como Código (Terraform) y Serverless

Toda la infraestructura AWS vive en `infra/` con 7 módulos reutilizables (`networking`, `eks`, `alb_controller`, `ecr`, `database`, `serverless`, `observability`) y archivos diferenciados por ambiente en `infra/envs/`:

| Ambiente | Cuenta AWS | Archivo `.tfvars` | VPC CIDR | Backend S3 Key | Nodos EKS | `ENABLE_CHAOS` |
|---|---|---|---|---|---|---|
| **dev** | Axel (314298) | `infra/envs/dev.tfvars` | `10.10.0.0/16` | `dev/terraform.tfstate` | `t3.medium` (min 1 / des 2 / max 3) | `true` |
| **test** | Axel (314298) | `infra/envs/test.tfvars` | `10.20.0.0/16` | `test/terraform.tfstate` | `t3.medium` (min 1 / des 2 / max 3) | `true` |
| **prod** | Nicolás (338602) | `infra/envs/prod.tfvars` | `10.30.0.0/16` | `prod/terraform.tfstate` | `t3.medium` (min 2 / des 2 / max 4) | `false` |

### Servicio Serverless (`infra/modules/serverless`)
Las alarmas de CloudWatch publican eventos hacia un tópico **Amazon SNS**, que invoca la función **AWS Lambda** `alert_handler.py` (Python 3.12, ejecutando con `LabRole`). La función parsea la alarma, adjunta el enlace al runbook operativo correspondiente, deja un log JSON estructurado en CloudWatch y envía notificación HTTPS opcional vía `ALERT_WEBHOOK_URL`.

### Bootstrap del bucket S3 de estado remoto (automático en CD / opcional manual)

Al desplegar mediante GitHub Actions, [`_deploy-env.yml`](./.github/workflows/_deploy-env.yml) verifica si existe `tero-tfstate-<account-id>`, lo crea automáticamente y habilita el versionado antes de ejecutar `terraform init`, por lo que **no necesitás crear los buckets manualmente** para usar `CD - Deploy`.

Si necesitás inicializar Terraform de forma 100% manual desde tu terminal **antes** de cualquier corrida de `CD - Deploy`, la carpeta [`infra/bootstrap/`](./infra/bootstrap/main.tf) provee un bloque Terraform independiente con estado local que crea el bucket `tero-tfstate-<account-id>` con versionado, cifrado `AES256` (sin KMS custom por Learner Lab) y bloqueo total de acceso público:

```bash
cd infra/bootstrap
terraform init
terraform apply
```

El output `tfstate_bucket_name` confirma el nombre creado (`tero-tfstate-<account-id>`). No se debe subir el `terraform.tfstate` local generado por este bootstrap (ya está cubierto por `.gitignore`).

### Comandos manuales de Terraform (referencia)

```bash
cd infra

# Validación estática y pruebas unitarias con mock_provider (sin credenciales AWS)
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
terraform test

# Inicializar y aplicar un ambiente específico (con credenciales AWS activas y TF_VAR_db_password)
terraform init -reconfigure \
  -backend-config="bucket=tero-tfstate-<account-id>" \
  -backend-config="key=<env>/terraform.tfstate"

terraform plan -var-file="envs/<env>.tfvars"
terraform apply -var-file="envs/<env>.tfvars"
```

---

## 6. Pipelines CI/CD y Despliegue en AWS EKS

### Pipeline CI Shift-Left (`.github/workflows/ci-security-quality.yml`)
Obligatorio en todo Pull Request hacia `main` mediante el status check **`Quality Gate (Seguridad y Calidad)`** (herramientas 100% abiertas y gratuitas):

1. **Secret Scanning (`Gitleaks` + `.gitleaks.toml`):** 0 secretos en working tree ni en commits del PR (incluye regla custom contra credenciales heredadas).
2. **SCA (`Trivy fs` + `.trivyignore`):** bloquea ante vulnerabilidades `CRITICAL` o `HIGH` (incluso sin parche disponible).
3. **SAST (`Semgrep` + `.semgrepignore`):** bloquea ante hallazgos de severidad `ERROR`.
4. **Calidad estática:** `go vet` + `golangci-lint` (`gosec`, `errcheck`, `gocyclo <= 15` en `catalog` y `orders`), `ruff` (`Bandit S`, McCabe `C90 <= 10` en `carts` y Lambda), `tsc --noEmit` / `nest build` (`ui`, `admin`, `checkout`) y `hadolint` en los 6 `Dockerfile`.
5. **IaC (`terraform-quality`):** `terraform fmt -check`, `terraform validate` y `terraform test` (7 pruebas unitarias).
6. **Contenedores (`docker-build-and-scan`):** build multi-stage de las 6 imágenes + `Trivy image` bloqueando `CRITICAL` o `HIGH`.

### Estrategia CD Multi-Ambiente (`deploy.yaml`, `_deploy-env.yml`, `destroy.yaml`)
- **Promoción controlada:**
  - `dev` y `test` (cuenta de Axel) se despliegan en cadena ante `push` a `main` (excluyendo cambios en `docs/**` y `**.md`) o manualmente con `workflow_dispatch`.
  - `prod` (cuenta de Nicolás) queda bloqueado en `push` y exige disparo manual por **`workflow_dispatch` desde la rama `main`** (validado por preflight) más aprobación humana cruzada obligatoria (`Required Reviewers` + `Prevent self-review`) en el GitHub Environment `prod`, tras haber aprobado la revisión de PR correspondiente.
- **Etapas de despliegue (`_deploy-env.yml`):**
  1. Verificación del Quality Gate (CI) y ejecución idempotente de **Terraform** (`networking`, `eks`, `alb_controller`, `ecr`, `database`, `serverless`, `observability`).
  2. Compilación y push de las 6 imágenes a **Amazon ECR** con tag del commit (`GITHUB_SHA`) — este paso se omite si se ejecuta rollback con `skip_build=true`.
  3. Conexión al clúster (`aws eks update-kubeconfig`), creación/actualización de `tero-secrets` en Kubernetes, renderizado de `k8s/00-*.yaml` .. `k8s/11-*.yaml` con `envsubst`, ejecución del `Job db-init` (crea bases `catalogdb`, `cartdb`, `orders` y tablas de `init-db.sql`) y espera de `kubectl rollout status`.
  4. Espera del DNS público del ALB, verificación de `/health` (HTTP 200 + `APP_VERSION` exacta) en UI (`:80`) y Admin (`:8081`) y ejecución de la suite E2E de **Newman** (`8/8`).

### Operación manual vía GitHub Actions (`workflow_dispatch`)
- **Desplegar o hacer rollback (`CD - Deploy` / `deploy.yaml`):**
  - `target_env`: `dev`, `test`, `prod` o `all` (`prod` requiere ejecutar desde `main`).
  - `image_tag`: vacío para usar el commit actual, o el SHA corto/largo de una imagen previa en ECR para hacer **rollback**.
  - `skip_build`: marcar en `true` en caso de rollback para reutilizar las imágenes existentes en ECR sin recompilar.
- **Apagar un ambiente (`CD - Destroy` / `destroy.yaml`):**
  - `environment`: `dev`, `test` o `prod` (recomendado en `dev`/`test` fuera de uso para preservar créditos).
  - `confirm`: escribir exactamente `destroy`. Elimina primero el namespace `tero`, aguarda 60s a que AWS Load Balancer Controller libere el ALB/TargetGroups y luego ejecuta `terraform destroy`.

### Despliegue manual de manifiestos Kubernetes (referencia fuera de CI)

```bash
# 1. Configurar acceso al clúster EKS
aws eks update-kubeconfig --region us-east-1 --name tero-<env>-eks

# 2. Crear namespace y secreto de aplicación (inyectar valores sin guardarlos en archivos)
kubectl apply -f k8s/00-namespace.yaml
kubectl create secret generic tero-secrets -n tero \
  --from-literal=DB_PASSWORD="<DB_PASSWORD>" \
  --from-literal=ADMIN_PASSWORD="<ADMIN_PASSWORD>" \
  --from-literal=ADMIN_JWT_SECRET="<ADMIN_JWT_SECRET>" \
  --dry-run=client -o yaml | kubectl apply -f -

# 3. Exportar outputs de Terraform / entorno y aplicar manifiestos base + db-init + servicios
export ECR_REGISTRY="<ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com"
export NAME_PREFIX="tero-<env>" IMAGE_TAG="<TAG>" ENVIRONMENT="<env>" AWS_REGION="us-east-1"
export RDS_ADDRESS="<RDS_ENDPOINT_HOST>" DB_USER="tero_admin" REPLICAS="1" ENABLE_CHAOS="true"

for f in k8s/01-configmap.yaml k8s/02-redis.yaml; do
  envsubst '${ECR_REGISTRY} ${NAME_PREFIX} ${IMAGE_TAG} ${ENVIRONMENT} ${AWS_REGION} ${RDS_ADDRESS} ${DB_USER} ${REPLICAS} ${ENABLE_CHAOS}' < "$f" | kubectl apply -f -
done
kubectl apply -f k8s/03-db-init-job.yaml
kubectl wait --for=condition=complete job/db-init -n tero --timeout=180s
for f in k8s/0[4-9]-*.yaml k8s/1[01]-*.yaml; do
  envsubst '${ECR_REGISTRY} ${NAME_PREFIX} ${IMAGE_TAG} ${ENVIRONMENT} ${AWS_REGION} ${RDS_ADDRESS} ${DB_USER} ${REPLICAS} ${ENABLE_CHAOS}' < "$f" | kubectl apply -f -
done

# 4. Obtener DNS público del ALB para acceder o correr Newman
kubectl get ingress tero-ui -n tero -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
```

---

## 7. Pruebas Automatizadas de Integración (Postman / Newman)

La colección [`tests/tero-integration.postman_collection.json`](./tests/tero-integration.postman_collection.json) ejecuta 8 peticiones encadenadas validando salud, versión desplegada y persistencia real entre microservicios y PostgreSQL (`ui`, `admin`, `catalog`, `carts`, `orders`). Ver guía detallada en [`tests/README.md`](./tests/README.md).

```bash
# Contra ambiente local (Docker Compose)
npx --yes newman run tests/tero-integration.postman_collection.json \
  --env-var "baseUrl=http://localhost:8080" \
  --env-var "adminUrl=http://localhost:8081"

# Contra un ambiente desplegado en AWS EKS (ALB público)
npx --yes newman run tests/tero-integration.postman_collection.json \
  --env-var "baseUrl=http://<ALB_DNS>" \
  --env-var "adminUrl=http://<ALB_DNS>:8081"
```

---

## 8. Observabilidad Centralizada y Runbooks

El DaemonSet **Fluent Bit** (`k8s/11-fluent-bit.yaml`) recolecta los logs JSON de todos los contenedores y los centraliza en **AWS CloudWatch Logs** (`/tero/<env>/app`), donde operan un Dashboard de 5 widgets, 2 Metric Filters sobre eventos JSON y **5 alarmas** conectadas a **SNS + Lambda**:

| Alarma | Condición (Trigger) | Runbook básico de respuesta |
|---|---|---|
| `tero-<env>-rds-high-cpu` | `AWS/RDS CPUUtilization > 80%` (2 min) | Revisar conexiones activas y consultas lentas; descartar bucle de reintentos o tráfico anómalo |
| `tero-<env>-rds-low-storage` | `AWS/RDS FreeStorageSpace < 2 GiB` | Depurar datos de prueba o incrementar `db_allocated_storage` en `infra/envs/<env>.tfvars` |
| `tero-<env>-rds-high-connections` | `AWS/RDS DatabaseConnections > 50` (2 min) | Verificar reinicios/réplicas de pods y revisar logs JSON de conexión en CloudWatch Logs Insights |
| `tero-<env>-http-5xx` | `Http5xxCount` (`$.status >= 500`) `>= 5` en 5 min | Filtrar `status >= 500` en Logs Insights, revisar salud de pods/RDS/Redis y ejecutar rollback vía `workflow_dispatch` si coincide con un deploy |
| `tero-<env>-auth-bruteforce` | `AuthLoginFailedCount` (`$.event = auth_login_failed`) `>= 5` en 5 min | Identificar IP/usuario en logs JSON de `admin` y rotar `ADMIN_PASSWORD` / `ADMIN_JWT_SECRET` en el GitHub Environment |

---

## 9. Control de Versiones y Estructura del Repositorio

Se utiliza **GitHub Flow** (`main` protegida y siempre desplegable + ramas cortas `feat/*`, `fix/*`, `hotfix/*`, `docs/*` + Pull Requests con revisión cruzada obligatoria entre Nicolás y Axel). Las *Branch Protection Rules* sobre `main` exigen Pull Request obligatorio, al menos 1 aprobación de revisión y el check `Quality Gate (Seguridad y Calidad)` en verde con rama actualizada (*Require branches to be up to date*).

```text
.
├── .github/workflows/       # Pipeline CI Shift-Left y workflows CD multi-ambiente
├── infra/                   # Terraform modular (7 módulos), .tfvars por ambiente y tests
│   ├── bootstrap/           # Bootstrap único por cuenta AWS para crear el bucket S3 de tfstate
│   ├── envs/                # dev.tfvars, test.tfvars, prod.tfvars
│   ├── modules/             # networking, eks, alb_controller, ecr, database, serverless, observability
│   └── tests/               # Pruebas unitarias nativas (infra.tftest.hcl)
├── k8s/                     # 12 manifiestos Kubernetes (Namespace, ConfigMap, Redis, db-init, servicios, Ingress, Fluent Bit)
├── src/                     # Código fuente de los 6 microservicios + Dockerfiles multi-stage y .dockerignore
│   ├── admin/               # TypeScript / Express
│   ├── cart/                # Python 3.12 / FastAPI
│   ├── catalog/             # Go 1.27 / Gin + GORM
│   ├── checkout/            # TypeScript / NestJS (Yarn 4)
│   ├── orders/              # Go 1.27 / Gin + GORM
│   └── ui/                  # TypeScript / Express
├── tests/                   # Colección Postman / Newman (8 requests E2E) y guía de ejecución
├── docker-compose.yml       # Orquestación local aislada con variables vía .env
├── init-db.sql              # Esquemas y datos semilla para PostgreSQL
├── .env.example             # Plantilla sin secretos para desarrollo local
└── README.md                # Guía técnica principal
```
