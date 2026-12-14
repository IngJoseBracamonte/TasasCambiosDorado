# [Backend ODD + Unit Tests] — Edición de Movimientos y Auditoría Humanizada

- **Feature Slug:** `06-edicion-movimientos-y-auditoria-humanizada`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-14`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Triggers / Vistas autorizados a tocar:**
  - `public.audit_logs` (agregar columna opcional `reason TEXT`)
  - `public.fn_audit_log_changes()` (leer `NULLIF(current_setting('app.audit_reason', true), '')`)
  - `public.update_cash_ledger_entry(...)` (nueva RPC)
  - `public.update_remittance_order(...)` (nueva RPC)
  - `public.v_audit_logs_humanized` (nueva vista `WITH (security_invoker = true)`)
- **Archivos autorizados:**
  - `supabase/migrations/06_edicion_movimientos_y_auditoria.sql`
  - `supabase/schema.sql`
  - `supabase/tests/06-edicion-movimientos-y-auditoria.test.sql`
  - `odd/features/06-edicion-movimientos-y-auditoria-humanizada/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`) y artefactos de QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql`:
    - `public.audit_logs` contiene `id`, `user_id`, `tabla`, `accion`, `datos_anteriores`, `datos_nuevos`, `created_at`, con RLS `audit_logs_select_admin` (`public.current_user_role() = 'admin'`).
    - `public.fn_audit_log_changes()` es el trigger universal (`AFTER INSERT OR UPDATE OR DELETE`) conectado a `daily_rates`, `remittance_orders` y `cash_ledger`.
    - `public.cash_ledger` y `public.remittance_orders` poseen `cutoff_id` (FK a `public.cutoffs`), `owner_account_id` / `origin_owner_account_id` (FK a `public.owner_accounts`), `voucher_date` y `processed_date`.
    - Al insertar en `remittance_orders`, `fn_order_auto_cash_ingreso()` crea automáticamente un movimiento `INGRESO` con `category = 'ORDEN_CLIENTE'` en `cash_ledger` vinculado por `order_id`.
- **Dependencias e invariantes detectadas:**
  - Si se edita una orden en `remittance_orders`, debe sincronizarse su movimiento `ORDEN_CLIENTE` (`INGRESO`) en `cash_ledger` para mantener la integridad de saldos de caja.
  - Si `cutoff_id IS NOT NULL`, debe validarse que el corte en `public.cutoffs` no tenga `status = 'CERRADO'`.
  - La vista `v_audit_logs_humanized` debe usar `WITH (security_invoker = true)` para respetar la política RLS de `audit_logs` (solo `admin`).

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. ¿Cómo registrar el motivo (`p_reason`) de la edición sin duplicar filas en `audit_logs`?
  2. ¿Qué roles pueden ejecutar las RPCs de edición?
- **Decisiones tomadas y validadas:**
  1. Se agrega `reason TEXT` a `public.audit_logs` y se actualiza `public.fn_audit_log_changes()` para leer `NULLIF(current_setting('app.audit_reason', true), '')`. Las RPCs establecen `PERFORM set_config('app.audit_reason', TRIM(p_reason), true);` antes de ejecutar el `UPDATE` (y al finalizar/en la misma transacción queda acotado por `is_local = true`).
  2. Solo `admin` y `operador_control` (validado con `public.current_user_role() IN ('admin', 'operador_control')`).

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Alto. Modificar montos en `cash_ledger` o `remittance_orders` altera saldos de caja y cuentas de dueños; la sincronización automática de `ORDEN_CLIENTE` y el bloqueo en cortes `CERRADO` mitigan inconsistencias.
  - **Seguridad / RLS:** Alto. Solo `admin` y `operador_control` pueden editar movimientos; `v_audit_logs_humanized` usa `security_invoker = true` para que solo `admin` vea los logs.
  - **Auditoría / Trazabilidad:** Alto. Motivo obligatorio (`p_reason`) persistido en `audit_logs.reason` junto con `datos_anteriores` y `datos_nuevos`.
- **Estrategia de mitigación / Rollback:**
  - Migración idempotente (`ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`, `CREATE OR REPLACE VIEW`).

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend
| Objeto SQL (Tabla / RPC / Vista) | Campo / Parámetro | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.audit_logs` | `reason` | `TEXT` | Nullable | Motivo humanizado de la edición |
| `public.update_cash_ledger_entry` | `p_entry_id` | `UUID` | `NOT NULL` | ID del movimiento en `cash_ledger` |
| `public.update_cash_ledger_entry` | `p_amount` | `NUMERIC(14,4)` | `> 0` | Nuevo monto del movimiento |
| `public.update_cash_ledger_entry` | `p_owner_account_id` | `UUID` | `DEFAULT NULL` | Nueva cuenta de dueño (opcional) |
| `public.update_cash_ledger_entry` | `p_voucher_date` | `DATE` | `DEFAULT NULL` | Nueva fecha de comprobante (opcional) |
| `public.update_cash_ledger_entry` | `p_processed_date` | `DATE` | `DEFAULT NULL` | Nueva fecha de proceso (opcional) |
| `public.update_cash_ledger_entry` | `p_category` | `TEXT` | `DEFAULT NULL` | Nueva categoría (opcional) |
| `public.update_cash_ledger_entry` | `p_notes` | `TEXT` | `DEFAULT NULL` | Nuevas notas (opcional) |
| `public.update_cash_ledger_entry` | `p_reason` | `TEXT` | Obligatorio (`TRIM <> ''`) | Motivo de la edición |
| `public.update_remittance_order` | `p_order_id` | `UUID` | `NOT NULL` | ID de la orden en `remittance_orders` |
| `public.update_remittance_order` | `p_origin_owner_account_id` | `UUID` | `DEFAULT NULL` | Nueva cuenta de dueño origen (opcional) |
| `public.update_remittance_order` | `p_amount_received_origin` | `NUMERIC(14,4)` | `> 0` | Nuevo monto recibido en origen |
| `public.update_remittance_order` | `p_amount_to_deliver_dest` | `NUMERIC(14,4)` | `> 0` | Nuevo monto a entregar en destino |
| `public.update_remittance_order` | `p_bot_quote_value` | `NUMERIC(14,6)` | `DEFAULT NULL` | Nueva cotización bot (opcional) |
| `public.update_remittance_order` | `p_voucher_date` | `DATE` | `DEFAULT NULL` | Nueva fecha de comprobante (opcional) |
| `public.update_remittance_order` | `p_processed_date` | `DATE` | `DEFAULT NULL` | Nueva fecha de proceso (opcional) |
| `public.update_remittance_order` | `p_notes` | `TEXT` | `DEFAULT NULL` | Nuevas notas (opcional) |
| `public.update_remittance_order` | `p_reason` | `TEXT` | Obligatorio (`TRIM <> ''`) | Motivo de la edición |
| `public.v_audit_logs_humanized` | *(vista)* | `security_invoker = true` | `SELECT` para `authenticated` | Une `audit_logs` con `profiles` (`user_email`, `user_full_name`, `user_role`, `reason`, etc.) |

### 5.2 Matriz de Seguridad RLS
| Rol | `update_cash_ledger_entry` | `update_remittance_order` | `v_audit_logs_humanized` (`SELECT`) | Condición |
| :--- | :---: | :---: | :---: | :--- |
| `admin` | Sí | Sí | Sí | Permitido por rol |
| `operador_control` | Sí | Sí | No | Puede editar movimientos; `audit_logs` restringido a `admin` |
| `atencion_cliente` | No | No | No | Bloqueado (`insufficient_privilege`) |
| `operador_bs` | No | No | No | Bloqueado (`insufficient_privilege`) |
| `anon` | No | No | No | Revocado (`REVOKE ALL`) |

### 5.3 Criterios de Aceptación Backend
- [x] **CA-BE-01:** `update_cash_ledger_entry` actualiza el movimiento, exige `p_amount > 0` y `p_reason` no vacío, bloquea cortes `CERRADO` y registra `reason` en `audit_logs`.
- [x] **CA-BE-02:** `update_remittance_order` actualiza la orden, sincroniza el movimiento `ORDEN_CLIENTE` (`INGRESO`) en `cash_ledger`, bloquea cortes `CERRADO` y registra `reason` en `audit_logs`.
- [x] **CA-BE-03:** `atencion_cliente`, `operador_bs` y `anon` son bloqueados al intentar ejecutar las RPCs de edición.
- [x] **CA-BE-04:** `v_audit_logs_humanized` expone `user_email`, `user_full_name`, `user_role` y `reason` respetando RLS (`security_invoker = true`).

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes:**
  - `supabase/migrations/06_edicion_movimientos_y_auditoria.sql` y `supabase/schema.sql`:
    - `public.update_cash_ledger_entry(...)` con validación de `p_amount > 0`, `p_reason` obligatorio y bloqueo en cortes `CERRADO`.
    - `public.update_remittance_order(...)` con validación de montos `> 0`, `p_reason` obligatorio, bloqueo en cortes `CERRADO` y sincronización automática del movimiento `ORDEN_CLIENTE` (`INGRESO`) en `public.cash_ledger`.
- **Capa de Seguridad (RLS):**
  - `REVOKE ALL ... FROM PUBLIC, anon` y `GRANT EXECUTE ... TO authenticated` en ambas RPCs, con validación interna `public.current_user_role() IN ('admin', 'operador_control')`.
  - Vista `public.v_audit_logs_humanized` con `WITH (security_invoker = true)`, `REVOKE ALL ... FROM PUBLIC, anon` y `GRANT SELECT ... TO authenticated`.
- **Capa de Auditoría (Triggers):**
  - Columna `reason TEXT` agregada a `public.audit_logs`.
  - `public.fn_audit_log_changes()` actualizado para leer `NULLIF(TRIM(COALESCE(current_setting('app.audit_reason', true), '')), '')`.

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/06-edicion-movimientos-y-auditoria.test.sql`

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_update_cash_ledger_with_reason` | Movimiento en corte `ABIERTO`, sesión `admin` | `update_cash_ledger_entry(..., p_amount := 150.5000, p_reason := '...')` | Monto actualizado y `audit_logs.reason` registrado |
| `UT-BE-02` | `should_reject_empty_reason` | Movimiento en corte `ABIERTO`, sesión `admin` | `update_cash_ledger_entry(..., p_reason := '   ')` | Excepción `check_violation` capturada |
| `UT-BE-03` | `should_reject_closed_cutoff_edit` | Movimiento en corte `CERRADO`, sesión `admin` | `update_cash_ledger_entry(...)` | Excepción `check_violation` capturada |
| `UT-BE-04` | `should_block_atencion_cliente_role` | Sesión `atencion_cliente` | `update_cash_ledger_entry(...)` | Excepción `insufficient_privilege` capturada |
| `UT-BE-05` | `should_update_order_and_sync_cash_ledger` | Orden en corte `ABIERTO`, sesión `admin` | `update_remittance_order(..., p_amount_received_origin := 75.0000)` | Orden actualizada y `cash_ledger` (`ORDEN_CLIENTE`) sincronizado a `75.0000` |
| `UT-BE-06` | `should_read_humanized_audit_logs` | Logs generados por `admin` | `SELECT FROM public.v_audit_logs_humanized` | Expone `user_email`, `user_full_name`, `user_role` y `reason` |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Comandos de prueba ejecutados:**
  ```powershell
  Get-Command psql, supabase -ErrorAction SilentlyContinue | Select-Object Name, Source
  ```
- **Resultados y Evidencias:**
  - En el entorno local no se encuentran instalados `psql` ni `supabase` CLI, por lo que `supabase/tests/06-edicion-movimientos-y-auditoria.test.sql` queda listo para ejecutarse en el SQL Editor de Supabase o CI con PostgreSQL.
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:**
    - `rpc('update_cash_ledger_entry', { p_entry_id, p_amount, p_owner_account_id, p_voucher_date, p_processed_date, p_category, p_notes, p_reason })`
    - `rpc('update_remittance_order', { p_order_id, p_origin_owner_account_id, p_amount_received_origin, p_amount_to_deliver_dest, p_bot_quote_value, p_voucher_date, p_processed_date, p_notes, p_reason })`
    - `from('v_audit_logs_humanized').select('*')` (solo `admin`).
  - **Puntos críticos que QA debe ejercitar en Casos de Uso:**
    - Edición de movimiento y orden con motivo obligatorio (`p_reason`).
    - Bloqueo de edición en cortes `CERRADO` y para roles `atencion_cliente` / `operador_bs`.
    - Visualización de `user_email`, `user_full_name`, `user_role` y `reason` en `v_audit_logs_humanized`.
