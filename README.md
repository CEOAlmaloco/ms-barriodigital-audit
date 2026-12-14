# ms-barriodigital-audit

Timeline de **auditoría** (BarrioDigital). Consume `requests.events` y `audit.timeline`.

Puerto: **8087**

## Base de datos: migraciones Flyway (EP3.5-06)

- Esquema propio `BD_AUDIT`: dueño `BD_AUDIT` (solo migra) y usuario de aplicación `BD_AUDIT_APP`. Los crea un ADMIN con `barriodigital-infra/db/create-users.sql`.
- Los SQL versionados están en `src/main/resources/db/migration` (`V1__baseline.sql` y `R__grants.sql`). Hibernate corre con `ddl-auto: ${JPA_DDL_AUTO:validate}`: valida, no crea ni cambia tablas.
- Cambio de esquema = nuevo `V<n>__descripcion.sql`; nunca se edita uno ya aplicado. Si se agrega una tabla, se agrega su `GRANT` en `R__grants.sql`.
- Audit es append-only: `BD_AUDIT_APP` solo tiene `SELECT` e `INSERT` sobre `AUDIT_ENTRIES`; `UPDATE` y `DELETE` fallan con ORA-41900 (verificado en CI).
- Aplicar: `barriodigital-infra/apps/secrets/migrate-db.sh` (lee los SQL del jar) o el contenedor `flyway/flyway` con `-placeholders.app_user=BD_AUDIT_APP`. Un entorno nuevo queda listo solo con las migraciones.
- Historial (conectado como dueño): `SELECT "installed_rank","version","description","success" FROM "flyway_schema_history" ORDER BY "installed_rank";`
- `ORACLE_SCHEMA` (por defecto `BD_AUDIT`) fija el esquema de la sesión (`ALTER SESSION SET CURRENT_SCHEMA`); `ORACLE_USER` es `BD_AUDIT_APP`.
- Requiere Oracle 23ai o superior. El job `migrations` de CI aplica las migraciones a un Oracle Free y corre `OracleSchemaValidationTest` (Hibernate `validate`); en local se omite sin `ORACLE_IT_URL`.

## Contratos

Contratos vigentes en `barriodigital-infra` ([índice](https://github.com/CEOAlmaloco/barriodigital-infra/blob/develop/docs/contratos/README.md)):

- [APIs report y audit](https://github.com/CEOAlmaloco/barriodigital-infra/blob/develop/docs/contratos/report-audit.md)
- [Eventos Kafka](https://github.com/CEOAlmaloco/barriodigital-infra/blob/develop/docs/contratos/kafka-topicos.md)
- [Publicación y consumo Kafka](https://github.com/CEOAlmaloco/barriodigital-infra/blob/develop/docs/contratos/kafka-publicacion.md)

## Persistencia

Oracle Autonomous, el mismo patrón que `ms-barriodigital-requests`: `.env` local, wallet fuera del repo, Hibernate con `ddl-auto: validate` (esquema por Flyway).

Dependencias base: Spring Boot 3.3.5, Java 21, `spring-kafka`, `data-jpa`, `web`, `actuator` y driver Oracle (+ wallet).

## Consumidor `requests.events` (EP3-40)

- Grupo `audit-group`, concurrencia 3, `AckMode.RECORD` (offset después del commit en Oracle).
- Errores: reintentos 1/2/4 s y DLT `requests.events.audit.DLT`.
- `AuditTrailService` guarda actor, rol, tipo, trámite, folio, `sequence`, resumen, detalle y `occurredAt` (`uk_audit_entries_event_id`).

## Consumidor `audit.timeline` (EP3-41)

- Grupo `audit-group`, concurrencia 3, DLT `audit.timeline.audit.DLT`.
- Guarda `resourceType`, `resourceId`, `action`, `before`, `after`, `result` y `sourceIp` en `audit_entries` (`uk_audit_entries_event_id`).
- `AuditTrailService` no conoce Kafka: el listener valida y delega.


## Arranque

1. Copiá `.env.example` a `.env` y completá Oracle (podés copiar los valores de requests).
2. El wallet queda **fuera** del repo.

```powershell
copy .env.example .env
.\mvnw.cmd spring-boot:run
```

```powershell
curl http://localhost:8087/actuator/health
```

`GET /actuator/health` responde `{"status":"UP"}` cuando Oracle conectó. El health de Kafka está desactivado: Kafka caído no tumba el servicio.

Tests locales (H2, sin Oracle):

```powershell
.\mvnw.cmd test
```

## Docker

Puerto **8087**. La imagen no lleva el wallet ni el `.env`: el wallet entra como volumen de solo lectura y Oracle llega por variables.

| Variable | Dentro del contenedor |
|---|---|
| `ORACLE_URL` | `jdbc:oracle:thin:@<alias>?TNS_ADMIN=/wallet` |
| `ORACLE_USER` | Usuario de la aplicación |
| `ORACLE_PASSWORD` | Contraseña de ese usuario |
| `ORACLE_WALLET_DIR` | `/wallet` |
| `KAFKA_BOOTSTRAP_SERVERS` | Brokers de Kafka |

```powershell
docker build -t bd-audit .

docker run --rm -p 8087:8087 `
  -e ORACLE_URL="jdbc:oracle:thin:@barriodig_low?TNS_ADMIN=/wallet" `
  -e ORACLE_USER=barriodigital `
  -e ORACLE_PASSWORD=******** `
  -e ORACLE_WALLET_DIR=/wallet `
  -e KAFKA_BOOTSTRAP_SERVERS=host.docker.internal:9092 `
  -v "C:/ruta/a/Wallet_BARRIODIG:/wallet:ro" `
  bd-audit
```

## Git

`.gitignore` cubre `target/`, `.env` y el wallet. Los secretos solo van en `.env`.

## Contratos verificables

- `contracts/openapi.json`: contrato HTTP del servicio, generado desde los controladores. `OpenApiContractTest` falla si una ruta, un parámetro o un cuerpo cambia sin actualizarlo. Para regenerarlo después de revisar el cambio: `./mvnw test -Dtest=OpenApiContractTest -Dopenapi.update=true`.
- La CI corre las pruebas, busca secretos en los commits nuevos con gitleaks y escanea la imagen con Trivy. Falla si el cambio agrega una vulnerabilidad crítica que la rama destino no tenía; las existentes quedan en el resumen del job.

## Identidad firmada entre servicios (EP3.5-07)

Todo, salvo `/actuator/health`, exige `Authorization: Bearer` emitido por el BFF con audiencia `:` (`ServiceIdentityFilter`). Sin token válido responde 401 y no se lee ningún `X-User-*`; con token válido esos headers salen del claim, no de la red. Un token emitido para otro servicio no sirve. Las claves se leen de `BFF_JWKS_URL` (por defecto `http://bff:8080/internal/jwks.json`) y se refrescan al ver un `kid` nuevo, así una rotación no corta el servicio. Solo local: `EDGE_IDENTITY_REQUIRED=false`.
