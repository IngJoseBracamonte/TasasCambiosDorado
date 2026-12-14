# [Backend ODD + Unit Tests] — Cuentas por Dueño en Órdenes/Pagos/P2P, Moneda ARS, Salidas Jefe/Control y Traspasos Internos

- **Feature Slug:** `04-cuentas-duenos-y-salidas-jefe-control`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-14`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Triggers / Vistas autorizados a tocar:**
  - `public.binance_accounts` (seed idempotente de `'ARS'`)
  - `public.remittance_orders` (nueva columna `origin_owner_account_id` + índice)
  - `public.fn_order_auto_cash_ingreso()` (propagar `origin_owner_account_id` y validar moneda)
  - `public.cash_ledger` (ampliación de `CHECK` de `category` + invariantes de signo para nuevas categorías)
  - `public.register_p2p_conversion(...)` (nuevos parámetros opcionales `p_owner_account_id`, `p_usdt_owner_account_id`)
  - `public.register_order_payout(...)` (nuevo parámetro opcional `p_owner_account_id`)
  - `public.register_internal_account_transfer(...)` (nueva RPC transaccional)
  - `public.v_unassigned_account_summary` (nueva vista de movimientos sin dueño / fondos jefe)
- **Archivos autorizados:**
  - `supabase/migrations/04_cuentas_duenos_y_salidas_jefe.sql`
  - `supabase/schema.sql`
  - `supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql`
  - `odd/features/04-cuentas-duenos-y-salidas-jefe-control/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`) y artefactos de QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql`:
    - `public.binance_accounts` usa la columna `ves_operation` (`'MULTIPLY' | 'DIVIDE'`) y `default_usdt_rate`, sin `'ARS'` en el seed actual.
    - `public.owner_accounts` referencia `public.binance_accounts(code)` (`'USD-USA'`, `'USD-PER'`, `'USD-ECU'`, `'COP'`, `'VES'`, etc.; no existe `'USD'` genérico).
    - `public.remittance_orders` no tiene `origin_owner_account_id`. `fn_order_auto_cash_ingreso()` inserta en `cash_ledger` sin `owner_account_id`.
    - `public.cash_ledger.category` solo permite `('ORDEN_CLIENTE', 'PAGO_VES', 'PAGO_PAIS', 'P2P_USDT', 'GASTO_BANCARIO', 'AJUSTE')`.
    - `public.register_p2p_conversion` (7 parámetros) y `public.register_order_payout` (8 parámetros) no reciben `owner_account_id`.
    - `public.v_order_profitability`, `public.v_daily_net_profit` y `public.close_cutoff` calculan utilidad comercial únicamente desde `remittance_orders` menos `cash_ledger` con `category = 'GASTO_BANCARIO'`.
    - `public.v_owner_accounts_balance` suma todos los `INGRESO` y resta todos los `EGRESO` en `cash_ledger` vinculados a `owner_account_id`.
    - `public.audit_logs` tiene columnas `(id, user_id, tabla, accion, datos_anteriores, datos_nuevos, created_at)`.
- **Dependencias e invariantes detectadas:**
  - Al agregar parámetros con `DEFAULT NULL` a `register_p2p_conversion` y `register_order_payout`, se debe hacer `DROP FUNCTION IF EXISTS` de la firma anterior para evitar ambigüedad de sobrecarga en PostgREST/Supabase RPC.
  - `v_daily_net_profit`, `v_order_profitability` y `close_cutoff` no requieren cambios de fórmula porque filtran explícitamente `category = 'GASTO_BANCARIO'`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. ¿Qué columna usa `binance_accounts` para el operador de tasa y qué valor lleva `'ARS'`?
  2. ¿Cómo validar compatibilidad de moneda entre `owner_accounts.account_code` y `remittance_orders.origin_account` / `destination_account` sin romper posibles cuentas `'USD'` vs `'USD-USA'`?
  3. ¿Qué ocurre si `register_order_payout` recibe `p_owner_account_id IS NULL`?
  4. ¿Las nuevas categorías (`SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE`, `TRASPASO_CUENTA`) deben restringir su `entry_type`?
- **Decisiones tomadas y validadas:**
  1. `binance_accounts` usa `ves_operation`. Se inserta `('ARS', 'Pesos Argentinos (ARS)', 'DIVIDE', 1200.0000)` de forma idempotente (`ON CONFLICT (code) DO NOTHING`).
  2. Tanto `owner_accounts.account_code` como `remittance_orders.origin_account` referencian `binance_accounts(code)`. Se exige igualdad exacta (`owner_acc.account_code = target_account`), permitiendo adicionalmente compatibilidad si `owner_acc.account_code = 'USD'` y `target_account LIKE 'USD-%'`.
  3. `p_owner_account_id IS NULL` representa pago **"Sin Dueño (Fondos Jefe / Externo)"**: liquida la orden y calcula ganancia normal sin descontar saldo de ninguna `owner_account`, quedando reflejado en `v_unassigned_account_summary`.
  4. `SALIDA_JEFE` y `SALIDA_CONTROL` solo admiten `entry_type = 'EGRESO'`; `ENTRADA_JEFE` solo admite `entry_type = 'INGRESO'`; `TRASPASO_CUENTA` admite ambos (`EGRESO` en origen, `INGRESO` en destino).

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Los saldos por cuenta/dueño pasan a actualizarse automáticamente en órdenes, P2P, pagos, salidas y traspasos internos, manteniendo impacto **0** en la utilidad comercial (`v_order_profitability`, `v_daily_net_profit`, `close_cutoff`).
  - **Seguridad / RLS:** `register_internal_account_transfer` debe restringirse estrictamente a `admin` y `operador_control`. `v_unassigned_account_summary` debe filtrar por `admin` y `operador_control` con `security_invoker = true`.
  - **Auditoría / Trazabilidad:** Todas las inserciones en `remittance_orders` y `cash_ledger` disparan `trg_audit_*` hacia `public.audit_logs`.
- **Estrategia de mitigación / Rollback:**
  - Migración idempotente (`ADD COLUMN IF NOT EXISTS`, `ON CONFLICT DO NOTHING`, `CREATE OR REPLACE`). Parámetros nuevos con `DEFAULT NULL` al final de las RPCs existentes.

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend
| Objeto SQL (Tabla / RPC / Vista) | Campo / Parámetro | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.binance_accounts` | `code = 'ARS'` | `TEXT` | `ves_operation = 'DIVIDE'`, `default_usdt_rate = 1200.0000` | Seed idempotente Pesos Argentinos |
| `public.remittance_orders` | `origin_owner_account_id` | `UUID` | Nullable, FK `owner_accounts(id) ON DELETE RESTRICT` | Cuenta receptora del cliente (`NULL` = Sin Dueño) |
| `public.cash_ledger` | `category` | `TEXT` | Agrega `'SALIDA_JEFE'`, `'SALIDA_CONTROL'`, `'ENTRADA_JEFE'`, `'TRASPASO_CUENTA'` | Nuevas categorías operativas sin ganancia |
| `public.register_p2p_conversion` | `(..., p_owner_account_id UUID DEFAULT NULL, p_usdt_owner_account_id UUID DEFAULT NULL)` | `UUID` | Opcional al final; valida moneda | Vincula pata local a `p_owner_account_id` y pata USDT a `p_usdt_owner_account_id` |
| `public.register_order_payout` | `(..., p_owner_account_id UUID DEFAULT NULL)` | `UUID` | Opcional al final; valida moneda destino | Vincula `EGRESO` de pago y `GASTO_BANCARIO` a `p_owner_account_id` |
| `public.register_internal_account_transfer` | `(p_from_owner_account_id UUID, p_to_owner_account_id UUID, p_amount NUMERIC, p_processed_date DATE DEFAULT CURRENT_DATE, p_notes TEXT DEFAULT NULL, p_bank_fee_amount NUMERIC DEFAULT 0)` | `RETURNS TABLE (out_entry_id UUID, in_entry_id UUID, bank_fee_entry_id UUID)` | Solo `admin` / `operador_control`; misma moneda; cuentas distintas; `p_amount > 0` | Traspaso entre cuentas con dueño + gasto bancario opcional en origen |
| `public.v_unassigned_account_summary` | `(account_code, total_inflows, total_outflows, boss_outflows, net_balance, movements_count)` | `VIEW` | `security_invoker = true`; `owner_account_id IS NULL` | Bloque "Movimientos Sin Dueño / Fondos Jefe" |

### 5.2 Matriz de Seguridad RLS
| Rol | `register_internal_account_transfer` | `v_unassigned_account_summary` | `remittance_orders.origin_owner_account_id` | `cash_ledger` nuevas categorías |
| :--- | :---: | :---: | :---: | :---: |
| `admin` | Sí | Sí | Lectura/Escritura | Lectura/Escritura |
| `operador_control` | Sí | Sí | Lectura/Escritura | Lectura/Escritura |
| `atencion_cliente` | No | No | `INSERT` en orden propia | No |
| `operador_bs` | No | No | Solo lectura `VES` | Solo `PAGO_VES`/`GASTO_BANCARIO` en `VES` |
| `anon` | No | No | Bloqueado | Bloqueado |

### 5.3 Criterios de Aceptación Backend
- [ ] **CA-BE-01:** `'ARS'` existe en `public.binance_accounts` con `ves_operation = 'DIVIDE'`.
- [ ] **CA-BE-02:** Crear una orden con `origin_owner_account_id` propaga el ID al `INGRESO` en `cash_ledger` y suma al `current_balance` de `v_owner_accounts_balance`; moneda incompatible es rechazada.
- [ ] **CA-BE-03:** `register_p2p_conversion` con `p_owner_account_id` resta en `TO_USDT` y suma en `FROM_USDT` sobre la cuenta indicada, dejando la pata `USDT` en `NULL` por defecto.
- [ ] **CA-BE-04:** `register_order_payout` con `p_owner_account_id` resta pago y `GASTO_BANCARIO` de esa cuenta; con `NULL` liquida orden y calcula utilidad sin afectar `owner_accounts`.
- [ ] **CA-BE-05:** `SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE` y `TRASPASO_CUENTA` afectan `v_owner_accounts_balance` (y `v_unassigned_account_summary` si `NULL`), con impacto **0** en `v_daily_net_profit` y `close_cutoff`.
- [ ] **CA-BE-06:** `register_internal_account_transfer` traspasa saldo en misma moneda (y `GASTO_BANCARIO` en origen), bloquea roles no autorizados y registra auditoría en `audit_logs`.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes (`supabase/migrations/04_cuentas_duenos_y_salidas_jefe.sql` y `supabase/schema.sql`):**
  - Seed idempotente de `'ARS'` (`Pesos Argentinos (ARS)`, `ves_operation = 'DIVIDE'`, `default_usdt_rate = 1200.0000`) en `public.binance_accounts`.
  - Columna `origin_owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT` + índice en `public.remittance_orders`.
  - Actualización de `fn_order_auto_cash_ingreso()` para validar compatibilidad de moneda y propagar `origin_owner_account_id` hacia `cash_ledger.owner_account_id`.
  - Ampliación de `CHECK` en `public.cash_ledger.category` agregando `'SALIDA_JEFE'`, `'SALIDA_CONTROL'`, `'ENTRADA_JEFE'`, `'TRASPASO_CUENTA'` y restricciones de signo (`chk_cash_ledger_salidas_egreso`, `chk_cash_ledger_entrada_jefe_ingreso`).
  - Actualización de `public.register_p2p_conversion(...)` (con `p_owner_account_id`, `p_usdt_owner_account_id`) y `public.register_order_payout(...)` (con `p_owner_account_id`), haciendo `DROP FUNCTION IF EXISTS` de las firmas previas para evitar ambigüedad en PostgREST.
  - Nueva RPC `public.register_internal_account_transfer(...)` para traspasos en misma moneda con `GASTO_BANCARIO` opcional en origen.
  - Nueva vista `public.v_unassigned_account_summary` (`security_invoker = true`) para movimientos sin dueño (`owner_account_id IS NULL`).
- **Capa de Seguridad (RLS y Privilegios):**
  - `REVOKE ALL / EXECUTE` de `PUBLIC` y `anon` en todas las nuevas funciones y vistas; `REVOKE EXECUTE` de `authenticated` en `fn_order_auto_cash_ingreso()`.
  - `register_internal_account_transfer` restringida a `admin` y `operador_control`; `v_unassigned_account_summary` filtrada a `admin` y `operador_control`.
- **Capa de Auditoría (Triggers):**
  - Todas las escrituras generadas por órdenes, pagos, P2P, salidas y traspasos quedan cubiertas por `trg_audit_remittance_orders` y `trg_audit_cash_ledger` en `public.audit_logs`.

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql`

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_seed_ars_currency_with_divide` | Semilla de `binance_accounts` | Consulta `code = 'ARS'` | `ves_operation = 'DIVIDE'` |
| `UT-BE-02` | `should_credit_owner_account_on_order_and_reject_mismatch` | Cuentas `ARS-Mateo-04` y `COP-Frank-04` | `INSERT` en `remittance_orders` con `origin_owner_account_id` | Moneda distinta falla; moneda `ARS` suma `120000` en `v_owner_accounts_balance` |
| `UT-BE-03` | `should_debit_owner_account_on_p2p_conversion` | `ARS-Mateo-04` con saldo `220000` | `register_p2p_conversion(..., 'TO_USDT', ..., v_acc_ars_1)` | Saldo baja a `160000` y pata `USDT` queda con `owner_account_id IS NULL` |
| `UT-BE-04` | `should_debit_payout_and_bank_fee_from_owner_account` | `VES-Elena-04` con `10000` | `register_order_payout(..., 3600, ..., 40, ..., v_acc_ves)` | Orden `COMPLETED` y saldo baja a `6360.0000` |
| `UT-BE-05` | `should_liquidate_unassigned_payout_without_affecting_owners` | Orden `COP->VES` con `origin_owner_account_id = NULL` | `register_order_payout(..., p_owner_account_id = NULL)` | Orden `COMPLETED`, saldo `VES-Elena-04` intacto en `6360.0000` |
| `UT-BE-06` | `should_keep_zero_commercial_profit_impact_for_boss_and_control_flows` | `v_daily_net_profit` previo y corte `cutoffs` | `INSERT` de `SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE` + `close_cutoff` | Utilidad diaria y `snapshot_net_profit_usdt` invariantes; `v_unassigned_account_summary` refleja `boss_outflows` |
| `UT-BE-07` | `should_transfer_same_currency_with_fee_and_reject_cross_currency` | `ARS-Mateo-04` y `ARS-Lucas-04` | `register_internal_account_transfer` válido e inválido (`ARS->COP`) | Rechaza distinta moneda; traspasa `20000` + `500` fee en origen |
| `UT-BE-08` | `should_enforce_rls_and_append_audit_logs` | Sesión `atencion_cliente` + `audit_logs` | Llamada a `register_internal_account_transfer` y `SELECT v_unassigned_account_summary` | Acceso denegado por rol y `audit_logs` (`tabla = 'remittance_orders'`) con registro |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Comandos de prueba propuestos (pendiente de ejecución en Supabase SQL Editor / `psql`):**
  ```sql
  -- 1. Aplicar migración sobre BD viva (o ejecutar supabase/schema.sql completo en BD limpia)
  \i supabase/migrations/04_cuentas_duenos_y_salidas_jefe.sql

  -- 2. Ejecutar suite transaccional de Unit Tests (BEGIN; ... ROLLBACK;)
  \i supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql
  ```
- **Resultados y Evidencias:**
  - Archivos generados y revisados contra `supabase/schema.sql` (`profiles.email`, `daily_rates.manual_usdt_rate`, `audit_logs.tabla`, `binance_accounts.ves_operation`).
  - *Nota:* No se ejecutó `execute_sql` ni `apply_migration` desde este subagente; queda listo para aplicación y corrida de `04-cuentas-duenos-y-salidas-jefe.test.sql` en Supabase.
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:**
    - Selector opcional `origin_owner_account_id` al crear órdenes (`NULL` = Sin Dueño).
    - Selector opcional `p_owner_account_id` al final de `register_p2p_conversion` y `register_order_payout`.
    - Nueva RPC `register_internal_account_transfer` para traspasos entre cuentas de la misma moneda.
    - Nuevas categorías `SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE` en `cash_ledger` y vista `v_unassigned_account_summary` para el bloque "Movimientos Sin Dueño / Fondos Jefe".
  - **Puntos críticos que QA debe ejercitar en Casos de Uso:**
    - Validar que `SALIDA_JEFE` / `SALIDA_CONTROL` / `ENTRADA_JEFE` / `TRASPASO_CUENTA` nunca alteren `v_daily_net_profit` ni el snapshot de `close_cutoff`.
    - Validar que un pago con `p_owner_account_id = NULL` liquide la orden y aparezca en `v_unassigned_account_summary`.
    - Validar bloqueo de traspasos entre monedas distintas y bloqueo de roles `atencion_cliente` / `operador_bs`.
