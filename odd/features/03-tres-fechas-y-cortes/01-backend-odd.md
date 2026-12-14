# [Backend ODD + Unit Tests] — Tres Fechas, Huella Inmutable y Cortes Reales

- **Feature Slug:** `03-tres-fechas-y-cortes`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-14`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Triggers / Vistas autorizados a tocar:**
  - `public.cutoffs` (nueva tabla + RLS + trigger de auditoría)
  - `public.remittance_orders` (nuevas columnas, backfill, RLS `UPDATE`, trigger de protección)
  - `public.cash_ledger` (nuevas columnas, backfill, RLS `UPDATE`, trigger de protección)
  - `public.fn_order_auto_cash_ingreso()` (actualización para propagar `voucher_date`, `processed_date`, `entered_by`, `cutoff_id`)
  - `public.v_order_profitability` y `public.v_daily_net_profit` (cálculo por `processed_date` y exposición de nuevas columnas)
  - `public.assign_to_cutoff(UUID, UUID[], TEXT)` (nueva RPC)
  - `public.close_cutoff(UUID, TEXT)` (nueva RPC)
  - `public.reopen_cutoff(UUID, TEXT)` (nueva RPC)
- **Archivos autorizados:**
  - `supabase/migrations/03_tres_fechas_y_cortes.sql`
  - `supabase/schema.sql`
  - `supabase/tests/03-tres-fechas-y-cortes.test.sql`
  - `odd/features/03-tres-fechas-y-cortes/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`) y artefactos de QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql`:
    - `public.remittance_orders` (líneas 202–261) y `public.cash_ledger` (líneas 266–340) usan `operation_date` y `cutoff_period` (`DATE` mensual).
    - `public.fn_order_auto_cash_ingreso()` (líneas 373–410) inserta el `INGRESO` en `cash_ledger` copiando `operation_date`, `cutoff_period`, `created_by`.
    - `public.v_order_profitability` (líneas 912–980) y `public.v_daily_net_profit` (líneas 983–1038) invocan `get_effective_usdt_rate(..., operation_date)` y filtran por `current_user_role() = 'admin'`.
    - `public.fn_audit_log_changes()` (líneas 531–555) registra `INSERT/UPDATE/DELETE` en `public.audit_logs`.
- **Dependencias e invariantes detectadas:**
  - `v_order_profitability` restringe filas a `admin`. Por ello, `close_cutoff()` (que también puede ejecutar `operador_control`) debe calcular la foto del cierre con `SECURITY DEFINER` directamente sobre `remittance_orders`, `cash_ledger` y `get_effective_usdt_rate()` sin depender de la vista filtrada por rol.
  - Los triggers de protección `BEFORE INSERT OR UPDATE` deben ejecutarse antes de cualquier escritura para garantizar inmutabilidad de `entered_at`/`entered_by` y bloqueo de cortes `CERRADO`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. ¿Qué ocurre con `voucher_date` en movimientos de `cash_ledger` que no provienen de una orden (ej. `P2P_USDT`, `GASTO_BANCARIO`, `AJUSTE`)?
  2. ¿Cómo se comporta `processed_date` cuando `operador_control` o `admin` editan una orden ya creada?
  3. ¿Puede `operador_control` actualizar `processed_date` y `cutoff_id` si las políticas RLS actuales de `remittance_orders` y `cash_ledger` solo permiten `UPDATE` a `admin`?
- **Decisiones tomadas y validadas:**
  1. `voucher_date` en `cash_ledger` (y `remittance_orders`) tiene `DEFAULT CURRENT_DATE` con `NOT NULL`, y en el backfill se iguala a `operation_date` para preservar compatibilidad con RPCs existentes (`register_p2p_conversion`, `register_order_payout`).
  2. Al crear una orden, `atencion_cliente` y `operador_bs` solo pueden insertar `processed_date = CURRENT_DATE` y `cutoff_id IS NULL`. Solo `admin` y `operador_control` pueden modificar `processed_date` o `cutoff_id` posteriormente, siempre que el corte no esté `CERRADO`.
  3. Se actualizan las políticas `UPDATE` de `remittance_orders` y `cash_ledger` para permitir `admin` y `operador_control`, delegando al trigger `BEFORE UPDATE` la validación fina de inmutabilidad (`entered_at`, `entered_by`) y bloqueo de cortes `CERRADO`.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Cambiar el pivote de tasa diaria de `operation_date` a `processed_date` altera la utilidad calculada en `v_order_profitability` y `v_daily_net_profit`, y congela métricas en `cutoffs.snapshot_*`.
  - **Seguridad / RLS:** `atencion_cliente` y `operador_bs` no deben ver `public.cutoffs` ni manipular `processed_date` o `cutoff_id`.
  - **Auditoría / Trazabilidad:** `entered_at` y `entered_by` deben ser estrictamente inmutables; `cutoffs` debe auditarse en `audit_logs`.
- **Estrategia de mitigación / Rollback:**
  - Migración idempotente (`ADD COLUMN IF NOT EXISTS`, `CREATE TABLE IF NOT EXISTS`, `CREATE OR REPLACE`) con backfill seguro de filas existentes antes de aplicar `NOT NULL`.

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend
| Objeto SQL (Tabla / RPC) | Campo / Parámetro | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.cutoffs` | `id`, `name`, `start_date`, `end_date`, `status` | `UUID`, `TEXT`, `DATE`, `DATE`, `TEXT` | `end_date >= start_date`, `status IN ('ABIERTO','CERRADO','REABIERTO')` | Cabecera de corte contable real |
| `public.cutoffs` | `snapshot_orders_count`, `snapshot_volume_usdt`, `snapshot_gross_profit_usdt`, `snapshot_bank_fees_usdt`, `snapshot_net_profit_usdt` | `INTEGER`, `NUMERIC(14,4)` | Nullable hasta cerrar | Foto congelada al ejecutar `close_cutoff` |
| `public.remittance_orders` / `cash_ledger` | `voucher_date`, `processed_date`, `entered_at`, `entered_by`, `cutoff_id` | `DATE`, `DATE`, `TIMESTAMPTZ`, `UUID`, `UUID` | `entered_at`/`entered_by` inmutables; `cutoff_id` FK `cutoffs(id) ON DELETE RESTRICT` | Tres momentos + huella + corte |
| `public.assign_to_cutoff` | `(p_cutoff_id UUID, p_order_ids UUID[], p_notes TEXT DEFAULT NULL)` | `RETURNS INTEGER` | Solo `admin` / `operador_control`; corte `ABIERTO`/`REABIERTO` | Asigna órdenes y sus movimientos en `cash_ledger` al corte |
| `public.close_cutoff` | `(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL)` | `RETURNS public.cutoffs` | Solo `admin` / `operador_control`; corte `ABIERTO`/`REABIERTO` | Calcula foto `snapshot_*` usando `processed_date` y cierra el corte |
| `public.reopen_cutoff` | `(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL)` | `RETURNS public.cutoffs` | Solo `admin` / `operador_control`; corte `CERRADO` | Reabre el corte (`status = 'REABIERTO'`) |

### 5.2 Matriz de Seguridad RLS
| Rol | `cutoffs` SELECT | `cutoffs` INSERT/UPDATE | `cutoffs` DELETE | `remittance_orders`/`cash_ledger` `cutoff_id` & `processed_date` |
| :--- | :---: | :---: | :---: | :--- |
| `admin` | Sí | Sí | Sí | Lectura/escritura total (bloqueado si corte `CERRADO`) |
| `operador_control` | Sí | Sí | No | Lectura/escritura (bloqueado si corte `CERRADO`) |
| `atencion_cliente` | No | No | No | Solo `INSERT` con `processed_date = CURRENT_DATE` y `cutoff_id IS NULL` |
| `operador_bs` | No | No | No | Solo `INSERT` con `processed_date = CURRENT_DATE` y `cutoff_id IS NULL` |
| `anon` | No | No | No | Bloqueado por RLS |

### 5.3 Criterios de Aceptación Backend
- [ ] **CA-BE-01:** `entered_at` y `entered_by` son inmutables ante cualquier `UPDATE` en `remittance_orders` y `cash_ledger`.
- [ ] **CA-BE-02:** `assign_to_cutoff` asigna en bloque órdenes y sus movimientos en `cash_ledger` a un corte `ABIERTO`/`REABIERTO`.
- [ ] **CA-BE-03:** Ningún rol puede editar filas de `remittance_orders` o `cash_ledger` cuyo `cutoff_id` pertenezca a un corte `CERRADO`.
- [ ] **CA-BE-04:** `close_cutoff` congela `snapshot_*` y `reopen_cutoff` cambia estado a `REABIERTO` permitiendo nuevas ediciones.
- [ ] **CA-BE-05:** `v_order_profitability` y `v_daily_net_profit` calculan la tasa del día usando `processed_date`.
- [ ] **CA-BE-06:** `atencion_cliente` y `operador_bs` tienen bloqueado el acceso a `cutoffs` por RLS y no pueden fijar `cutoff_id` ni `processed_date <> CURRENT_DATE`.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes (`supabase/migrations/03_tres_fechas_y_cortes.sql` & `supabase/schema.sql`):**
  - Nueva tabla `public.cutoffs` con `CHECK (end_date >= start_date)`, `status IN ('ABIERTO', 'CERRADO', 'REABIERTO')` y columnas `snapshot_*` para la foto del cierre.
  - Extensión de `public.remittance_orders` y `public.cash_ledger` con `voucher_date`, `processed_date`, `entered_at`, `entered_by`, `cutoff_id` y backfill seguro desde `operation_date`/`created_at`/`created_by`.
  - Actualización de `fn_order_auto_cash_ingreso()` para propagar las tres fechas, huella y `cutoff_id` al `INGRESO` en `cash_ledger`.
  - Trigger `fn_protect_dates_and_closed_cutoff()` en `remittance_orders` y `cash_ledger` para: (1) impedir modificar `entered_at` o `entered_by`, (2) bloquear edición/asignación en cortes `CERRADO`, y (3) impedir que `atencion_cliente` u `operador_bs` fijen `cutoff_id` o `processed_date <> CURRENT_DATE`.
  - Actualización de `v_order_profitability` y `v_daily_net_profit` para calcular la tasa del día usando `processed_date` y exponer `voucher_date`, `processed_date`, `entered_at`, `cutoff_id`.
  - Nuevas RPCs transaccionales `SECURITY DEFINER`: `assign_to_cutoff()`, `close_cutoff()` y `reopen_cutoff()`.
- **Capa de Seguridad (RLS):**
  - `public.cutoffs`: `SELECT`/`INSERT`/`UPDATE` para `admin` y `operador_control`; `DELETE` solo `admin`; bloqueado para `atencion_cliente`, `operador_bs` y `anon`.
  - `remittance_orders` y `cash_ledger`: políticas `UPDATE` actualizadas para permitir `admin` y `operador_control` (con validación de corte `CERRADO` e inmutabilidad en trigger).
- **Capa de Auditoría (Triggers):**
  - `trg_audit_cutoffs` (`AFTER INSERT OR UPDATE OR DELETE`) conectado a `public.fn_audit_log_changes()`.

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/03-tres-fechas-y-cortes.test.sql`

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_enforce_immutable_entered_at_by` | Orden creada por `atencion_cliente` | `operador_control` intenta `UPDATE entered_at` | Excepción `'entered_at y entered_by son inmutables'` |
| `UT-BE-02` | `should_assign_orders_in_bulk_to_cutoff` | Corte `ABIERTO` + orden válida | `assign_to_cutoff(cutoff_id, ARRAY[order_id])` | Retorna `1` y `cash_ledger` hereda `cutoff_id` |
| `UT-BE-03` | `should_block_edits_on_closed_cutoff` | Corte cerrado vía `close_cutoff()` | `UPDATE remittance_orders` de ese corte | Snapshot congelado (`100.0000 USDT`) y excepción `'corte CERRADO'` |
| `UT-BE-04` | `should_reopen_cutoff_and_allow_edits` | Corte en estado `CERRADO` | `reopen_cutoff()` + `UPDATE remittance_orders` | `status = 'REABIERTO'` y edición permitida |
| `UT-BE-05` | `should_calculate_rate_by_processed_date` | Tasas distintas para `voucher_date` (`4000`) y `processed_date` (`4200`) | Consulta `v_order_profitability` como `admin` | `origin_usdt_rate = 4200.0000` |
| `UT-BE-06` | `should_enforce_rls_and_audit_on_cutoffs` | Sesión `atencion_cliente` y `audit_logs` | `INSERT` con `processed_date <> CURRENT_DATE` y `SELECT cutoffs` | Bloqueado por trigger/RLS (`0` filas visibles) y `>= 3` registros en `audit_logs` |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Comandos de prueba ejecutados:**
  ```powershell
  Get-Command supabase, psql -ErrorAction SilentlyContinue
  # Resultado: Sin motor PostgreSQL/Supabase CLI local activo en el entorno; validación estática de sintaxis, idempotencia y contratos completada.
  ```
  Para ejecutar en Supabase / PostgreSQL:
  ```bash
  psql "$DATABASE_URL" -f supabase/migrations/03_tres_fechas_y_cortes.sql
  psql "$DATABASE_URL" -f supabase/tests/03-tres-fechas-y-cortes.test.sql
  ```
- **Resultados y Evidencias:**
  - `supabase/migrations/03_tres-fechas-y-cortes.sql` y `supabase/schema.sql` sincronizados de forma idempotente.
  - `supabase/tests/03-tres-fechas-y-cortes.test.sql` cubre los 6 escenarios AAA solicitados dentro de `BEGIN; ... ROLLBACK;`.
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:** Tabla `public.cutoffs`, columnas `voucher_date`, `processed_date`, `entered_at`, `entered_by`, `cutoff_id` en `remittance_orders` y `cash_ledger`, vistas `v_order_profitability` / `v_daily_net_profit`, y RPCs `assign_to_cutoff`, `close_cutoff`, `reopen_cutoff`.
  - **Puntos críticos que QA debe ejercitar en Casos de Uso:**
    - Atención al Cliente solo carga `voucher_date` manual; no ve `cutoffs` ni puede alterar `processed_date` o `cutoff_id`.
    - Control puede asignar órdenes en bloque, editar `processed_date`, cerrar corte (congelando `snapshot_*`) y reabrirlo si requiere ajustes.
    - Ningún rol puede editar órdenes/movimientos de un corte `CERRADO` ni alterar `entered_at`/`entered_by`.
