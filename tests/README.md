# Pruebas Funcionales y de Integración (Postman / Newman)

Colección de pruebas end-to-end ([tero-integration.postman_collection.json](./tero-integration.postman_collection.json)) que verifica salud, trazabilidad de versión y comunicación real entre los microservicios de Tero (`ui`, `admin`, `catalog`, `carts`, `orders` y PostgreSQL):

1. `GET /health` en `ui` y `admin` (HTTP 200 + campo `version`).
2. `GET /api/catalog/products` (obtiene productos desde `catalog`).
3. `POST` y `GET` en `/api/carts/{customerId}` (verifica persistencia en `carts` + PostgreSQL).
4. `POST` y `GET` en `/api/orders` (crea una orden y confirma su persistencia en `orders` + PostgreSQL).
5. `DELETE` en `/api/carts/{customerId}` (limpia los datos temporales de prueba).

## Cómo ejecutarla

### En local (Docker Compose)

```bash
npx --yes newman run tests/tero-integration.postman_collection.json \
  --env-var "baseUrl=http://localhost:8080" \
  --env-var "adminUrl=http://localhost:8081"
```

### Contra un ambiente en AWS EKS (ALB)

```bash
npx --yes newman run tests/tero-integration.postman_collection.json \
  --env-var "baseUrl=http://<ALB_DNS>" \
  --env-var "adminUrl=http://<ALB_DNS>:8081"
```

También podés importar `tests/tero-integration.postman_collection.json` directamente en la app de escritorio de **Postman** y ejecutar el **Collection Runner**.
