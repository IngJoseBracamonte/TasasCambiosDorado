# [Backend ODD + Unit Tests] — Ingresos por Cuenta para Atención al Cliente

- **Feature Slug:** `atencion-ingresos-por-cuenta`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-22`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Triggers autorizados a tocar:**
  - `public.cash_ledger` (política RLS `cash_ledger_select_by_role`)
  - `public.owner_accounts` (solo lectura / verificación de RLS vigente)
- **Archivos autorizados:**
  - `supabase/migrations/16_atencion_ingresos_por_cuenta.sql`
  - `supabase/tests/16-atencion-ingresos-por-cuenta.test.sql`
  - `odd/features/atencion-ingresos-por-cuenta/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`), artefactos de QA (`03-qa-use-cases.md`), y permisos de escritura (`INSERT`/`UPDATE`/`DELETE`) para `atencion_cliente` sobre `cash_ledger` u `owner_accounts`.

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql`:
    - `public.owner_accounts` tiene la política `owner_accounts_select_authenticated` que ya permite `SELECT` a `('admin', 'atencion_cliente', 'operador_bs', 'operador_control')`.
    - `public.cash_ledger` tenía originalmente `cash_ledger_select_by_role` restringiendo a `atencion_cliente` únicamente a `category = 'ORDEN_CLIENTE'`.
  - `supabase/migrations/10-produccion-integridad-auditoria-ingresos.sql`:
    - Reafirmó `cash_ledger_select_by_role` con `deleted_at IS NULL AND (... OR (public.current_user_role() = 'atencion_cliente' AND category = 'ORDEN_CLIENTE'))`.
- **Dependencias e invariantes detectadas:**
  - `atencion_cliente` no podía ver ingresos de otras categorías (`ENTRADA_JEFE`, `TRASPASO_CUENTA`, `P2P_USDT`, `AJUSTE` con `entry_type = 'INGRESO'`).
  - Los egresos (`entry_type = 'EGRESO'`) deben seguir ocultos para `atencion_cliente`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. ¿Debe `atencion_cliente` ver egresos o solo ingresos por cuenta?
  2. ¿Qué pasa con registros anulados (`deleted_at IS NOT NULL`)?
- **Decisiones tomadas y validadas:**
  1. Se habilita `SELECT` únicamente para `entry_type = 'INGRESO'` (manteniendo `OR category = 'ORDEN_CLIENTE'` por compatibilidad). Los `EGRESO` continúan bloqueados.
  2. Se mantiene el filtro obligatorio `deleted_at IS NULL` en la política RLS.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `Low`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Nulo; no se alteran montos, triggers ni columnas generadas.
  - **Seguridad / RLS:** Bajo; solo amplía lectura (`SELECT`) de ingresos no eliminados al rol autenticado `atencion_cliente`.
  - **Auditoría / Trazabilidad:** Sin cambios en triggers de auditoría.
- **Estrategia de mitigación / Rollback:**
  - Restaurar la política `cash_ledger_select_by_role` de la migración 10 (`AND category = 'ORDEN_CLIENTE'`).

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend
| Objeto SQL (Tabla / Vista) | Campo | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.owner_accounts` | `id` | `UUID` | `PK` | Identificador de la cuenta del dueño |
| `public.owner_accounts` | `account_name` | `TEXT` | `NOT NULL` | Nombre de la cuenta |
| `public.owner_accounts` | `owner_name` | `TEXT` | `NOT NULL` | Nombre del dueño/titular |
| `public.owner_accounts` | `account_code` | `TEXT` | `NOT NULL` | Moneda/código de cuenta (`USD`, `VES`, etc.) |
| `public.cash_ledger` | `id` | `UUID` | `PK` | Identificador del movimiento |
| `public.cash_ledger` | `operation_date` | `DATE` | `NOT NULL` | Fecha de operación |
| `public.cash_ledger` | `account_code` | `TEXT` | `NOT NULL` | Código de moneda/cuenta |
| `public.cash_ledger` | `owner_account_id` | `UUID` | `FK -> owner_accounts(id)` | Cuenta específica donde ingresó |
| `public.cash_ledger` | `entry_type` | `TEXT` | `'INGRESO' \| 'EGRESO'` | Tipo de movimiento (`INGRESO` visible para ATC) |
| `public.cash_ledger` | `category` | `TEXT` | `NOT NULL` | Categoría (`ORDEN_CLIENTE`, `ENTRADA_JEFE`, etc.) |
| `public.cash_ledger` | `amount` | `NUMERIC(14,4)` | `> 0` | Monto exacto del ingreso |
| `public.cash_ledger` | `notes` | `TEXT` | `NULL` | Notas / referencia del ingreso |
| `public.cash_ledger` | `created_at` | `TIMESTAMPTZ` | `NOT NULL` | Timestamp de creación |

### 5.2 Matriz de Seguridad RLS
| Rol | `SELECT` (`owner_accounts`) | `SELECT` (`cash_ledger`) | `INSERT` / `UPDATE` / `DELETE` | Condición RLS |
| :--- | :---: | :---: | :---: | :--- |
| `admin` | Sí | Sí | Según políticas vigentes | `deleted_at IS NULL` |
| `operador_control` | Sí | Sí | Según políticas vigentes | `deleted_at IS NULL` |
| `atencion_cliente` | Sí | Solo `INGRESO` | No | `deleted_at IS NULL AND (entry_type = 'INGRESO' OR category = 'ORDEN_CLIENTE')` |
| `anon` | No | No | No | Bloqueado por RLS |

### 5.3 Criterios de Aceptación Backend
- [x] **CA-BE-01:** `atencion_cliente` puede consultar `public.owner_accounts`.
- [x] **CA-BE-02:** `atencion_cliente` puede consultar todos los registros `INGRESO` activos (`deleted_at IS NULL`) en `public.cash_ledger`, incluyendo `ENTRADA_JEFE`, `ORDEN_CLIENTE`, etc.
- [x] **CA-BE-03:** `atencion_cliente` sigue bloqueado para consultar registros `EGRESO` en `public.cash_ledger`.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes:** Sin cambios.
- **Capa de Seguridad (RLS):** Actualizada política `cash_ledger_select_by_role` en `supabase/migrations/16_atencion_ingresos_por_cuenta.sql`.
- **Capa de Auditoría (Triggers):** Sin cambios.

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/16-atencion-ingresos-por-cuenta.test.sql`

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `atc_can_select_owner_accounts` | Perfil `atencion_cliente` y cuenta en `owner_accounts` | `SELECT` en `owner_accounts` | `COUNT(*) = 1` |
| `UT-BE-02` | `atc_can_select_ingreso_in_cash_ledger` | Movimiento `INGRESO` (`ENTRADA_JEFE`) en `cash_ledger` | `SELECT` en `cash_ledger` | `COUNT(*) = 1` |
| `UT-BE-03` | `atc_cannot_select_egreso_in_cash_ledger` | Movimiento `EGRESO` (`SALIDA_JEFE`) en `cash_ledger` | `SELECT` en `cash_ledger` | `COUNT(*) = 0` |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Comandos de prueba propuestos (entorno PostgreSQL/Supabase):**
  ```bash
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/migrations/16_atencion_ingresos_por_cuenta.sql
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/16-atencion-ingresos-por-cuenta.test.sql
  ```
- **Resultados y Evidencias:**
  - Migración SQL idempotente y suite de pruebas AAA generadas y alineadas con el esquema vigente (`cash_ledger` + `owner_accounts`).
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:** Consultar `public.cash_ledger` filtrando `entry_type = 'INGRESO'` y asociando `owner_account_id` con `public.owner_accounts` (`account_name`, `owner_name`, `account_code`).
  - **Puntos críticos que QA debe ejercitar en Casos de Uso:** Verificar que `atencion_cliente` visualiza ingresos por cuenta (incluidos `ENTRADA_JEFE` y `ORDEN_CLIENTE`) y que no se exponen egresos.
