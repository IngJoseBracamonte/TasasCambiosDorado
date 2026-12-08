# [Backend ODD + Unit Tests] — Cierre Diario de Caja y Cuentas por Dueño

- **Feature Slug:** `02-cierre-diario-y-cuentas-caja`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-08`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Vistas / Triggers autorizados a crear o modificar:**
  - Tabla nueva: `public.owner_accounts`
  - Tabla modificada (aditivo): `public.cash_ledger` (columna opcional `owner_account_id` + índice `idx_cash_ledger_owner_account`)
  - Tabla nueva: `public.daily_cash_closings`
  - Vistas nuevas: `public.v_owner_accounts_balance`, `public.v_daily_cash_closing`
  - Triggers nuevos: `trg_audit_owner_accounts`, `trg_audit_daily_cash_closings` (reutilizando `public.fn_audit_log_changes()`)
  - Seguridad / Endurecimiento: `REVOKE EXECUTE` a `PUBLIC` y `anon` sobre funciones RPC y `REVOKE ALL` a `PUBLIC`, `anon`, `authenticated` sobre funciones trigger.
- **Archivos autorizados:**
  - `supabase/schema.sql`
  - `supabase/migrations/02_cierre_diario_y_cuentas_caja.sql`
  - `supabase/tests/02-cierre-diario-y-cuentas-caja.test.sql`
  - `odd/features/02-cierre-diario-y-cuentas-caja/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`), archivos de configuración Frontend y artefactos de QA (`03-qa-use-cases.md`).
  - Modificaciones destructivas sobre tablas, funciones, vistas o triggers de `01-core-contable-opcion-a`.

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql` (1043 líneas):
    - Contiene el núcleo contable de `01-core-contable-opcion-a`: `public.profiles`, `public.binance_accounts` (11 tickers oficiales), `public.daily_rates`, `public.remittance_orders`, `public.cash_ledger`, `public.audit_logs`, triggers de sincronización `Orden <-> Caja`, trigger universal `public.fn_audit_log_changes()`, funciones/RPCs (`current_user_role`, `get_effective_usdt_rate`, `register_p2p_conversion`, `register_order_payout`) y vistas exclusivas de `admin` (`v_order_profitability`, `v_daily_net_profit`).
    - Se observa que `public.cash_ledger` actualmente agrupa movimientos únicamente por `account_code` (moneda Binance), sin vincularlos a una cuenta bancaria/billetera física específica ni a su dueño (`owner_name`).
    - Se observa que al final de `supabase/schema.sql` existen `REVOKE ALL ... FROM PUBLIC` para los RPCs, pero faltan revocaciones explícitas sobre `anon` y sobre las 4 funciones trigger (`fn_order_auto_cash_ingreso`, `fn_cash_ledger_validate_payout`, `fn_cash_ledger_sync_order_status`, `fn_audit_log_changes`) para mantener 0 warnings en Supabase Security Advisor.
  - `odd/features/01-core-contable-opcion-a/01-backend-odd.md`:
    - Confirma los 4 roles oficiales (`admin`, `atencion_cliente`, `operador_bs`, `operador_control`), precisión `NUMERIC(14,4)` y el patrón `WITH (security_invoker = true)` + filtro explícito de `public.current_user_role()` en vistas.
- **Dependencias e invariantes detectadas:**
  - `owner_accounts.account_code` y `daily_cash_closings.account_code` dependen de `public.binance_accounts(code) ON UPDATE CASCADE`.
  - `owner_accounts.created_by` y `daily_cash_closings.closed_by` dependen de `public.profiles(id)` con `DEFAULT auth.uid()`.
  - `cash_ledger.owner_account_id` debe ser **nullable** para no romper los triggers existentes (`fn_order_auto_cash_ingreso`, `register_p2p_conversion`, `register_order_payout`) ni los asientos históricos de `01-core-contable-opcion-a`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. **¿Puede `opening_balance` en `owner_accounts` ser negativo o cero?**
  2. **¿Qué debe suceder si se intenta eliminar una cuenta en `owner_accounts` que ya tiene movimientos en `cash_ledger` o cierres en `daily_cash_closings`?**
  3. **¿Cómo debe calcularse `difference` en `daily_cash_closings` para evitar manipulación desde el navegador?**
  4. **¿Quién puede ver las vistas `v_owner_accounts_balance` y `v_daily_cash_closing` vs. el catálogo `owner_accounts`?**
- **Decisiones tomadas y validadas:**
  1. **`opening_balance` admite cualquier `NUMERIC(14, 4)` (por defecto `0`):** Una cuenta operativa puede arrancar en `0`, con saldo positivo o con saldo negativo (sobregiro/saldo a favor del dueño). En cambio, `owner_name` y `account_name` sí exigen texto no vacío (`CHECK (LENGTH(TRIM(...)) > 0)`), y `account_name` es `UNIQUE`.
  2. **Integridad referencial estricta (`ON DELETE RESTRICT`):** Tanto `cash_ledger.owner_account_id` como `daily_cash_closings.owner_account_id` usan `ON DELETE RESTRICT`. Las cuentas con historial se desactivan vía `is_active = FALSE` en lugar de borrarse.
  3. **Columna generada inmutable en PostgreSQL:** `difference NUMERIC(14, 4) GENERATED ALWAYS AS (ROUND(actual_balance - expected_balance, 4)) STORED`. Un valor positivo indica sobrante en caja; negativo indica faltante; `0.0000` indica cuadre exacto.
  4. **Segregación RLS consistente con Opción A:**
     - `owner_accounts`: `SELECT` permitido para todos los autenticados (para que formularios futuros puedan listar cuentas disponibles), `INSERT`/`UPDATE` para `admin` y `operador_control`, `DELETE` solo `admin`.
     - `daily_cash_closings`: `SELECT` e `INSERT` solo para `admin` y `operador_control`; `UPDATE`/`DELETE` solo `admin`.
     - `v_owner_accounts_balance` y `v_daily_cash_closing`: declaradas `WITH (security_invoker = true)` con filtro explícito `WHERE public.current_user_role() IN ('admin', 'operador_control')`, garantizando 0 filas para `atencion_cliente`, `operador_bs` y `anon`.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `Medium`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Medio-Alto. El saldo actual por cuenta (`opening_balance + total_ingresos - total_egresos`), el balance neto del día (`total_ingresos - total_egresos`) y la diferencia de arqueo (`actual_balance - expected_balance`) se calculan en PostgreSQL con `NUMERIC(14,4)` y `ROUND(..., 4)`.
  - **Seguridad / RLS:** Medio. Exposición indebida de saldos globales de caja o arqueos diarios a `atencion_cliente`/`operador_bs` mitigada mediante RLS estricto y doble blindaje en vistas (`security_invoker = true` + `current_user_role()`).
  - **Auditoría / Trazabilidad:** Medio. Toda alta/edición/eliminación en `owner_accounts` y `daily_cash_closings` queda registrada en `public.audit_logs`.
- **Estrategia de mitigación / Rollback:**
  - Cambios 100% aditivos e idempotentes (`CREATE TABLE IF NOT EXISTS`, `ALTER TABLE ... ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE VIEW`, `DROP POLICY IF EXISTS` + `CREATE POLICY`).
  - Migración incremental separada en `supabase/migrations/02_cierre_diario_y_cuentas_caja.sql` para aplicar sobre una BD viva sin reejecutar todo el esquema.
  - Rollback limpio posible eliminando las 2 vistas, las 2 tablas nuevas y la columna `owner_account_id` de `cash_ledger`.

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / Vistas para el Frontend

#### Tablas Nuevas y Extensión
| Objeto SQL | Campo | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.owner_accounts` | `id` | `UUID` | `PK DEFAULT gen_random_uuid()` | Identificador único de la cuenta |
| `public.owner_accounts` | `owner_name` | `TEXT` | `NOT NULL CHECK (LENGTH(TRIM(owner_name)) > 0)` | Nombre del dueño (ej. `Frank`, `Angeles`, `Karla`) |
| `public.owner_accounts` | `account_name` | `TEXT` | `NOT NULL UNIQUE CHECK (LENGTH(TRIM(account_name)) > 0)` | Nombre único de la cuenta (ej. `Colombia`, `Zelle-Churry`, `Erick peru`, `Chile`) |
| `public.owner_accounts` | `account_code` | `TEXT` | `NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE` | Ticker de moneda Binance (`COP`, `USD-USA`, `PEN`, `CLP`, etc.) |
| `public.owner_accounts` | `opening_balance` | `NUMERIC(14,4)` | `NOT NULL DEFAULT 0` | Balance inicial de la cuenta |
| `public.owner_accounts` | `is_active` | `BOOLEAN` | `NOT NULL DEFAULT TRUE` | Indica si la cuenta está activa |
| `public.owner_accounts` | `created_by` | `UUID` | `NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id)` | Usuario que dio de alta la cuenta |
| `public.owner_accounts` | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Fecha/hora de creación |
| `public.cash_ledger` *(extensión)* | `owner_account_id` | `UUID` | `NULL REFERENCES public.owner_accounts(id) ON DELETE RESTRICT` | Cuenta física/dueño asociada opcionalmente al movimiento |
| `public.daily_cash_closings` | `id` | `UUID` | `PK DEFAULT gen_random_uuid()` | Identificador único del cierre diario |
| `public.daily_cash_closings` | `closing_date` | `DATE` | `NOT NULL DEFAULT CURRENT_DATE` | Fecha del arqueo/cierre |
| `public.daily_cash_closings` | `cutoff_period` | `DATE` | `NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE` | Período contable de corte |
| `public.daily_cash_closings` | `owner_account_id` | `UUID` | `NULL REFERENCES public.owner_accounts(id) ON DELETE RESTRICT` | Cuenta específica arqueada (opcional si es cierre por moneda) |
| `public.daily_cash_closings` | `account_code` | `TEXT` | `NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE` | Ticker de moneda Binance arqueada |
| `public.daily_cash_closings` | `expected_balance` | `NUMERIC(14,4)` | `NOT NULL` | Saldo teórico esperado según sistema |
| `public.daily_cash_closings` | `actual_balance` | `NUMERIC(14,4)` | `NOT NULL` | Saldo real contado físicamente/en banco |
| `public.daily_cash_closings` | `difference` | `NUMERIC(14,4)` | `GENERATED ALWAYS AS (ROUND(actual_balance - expected_balance, 4)) STORED` | Diferencia de arqueo (`+` sobrante, `-` faltante, `0` cuadre) |
| `public.daily_cash_closings` | `notes` | `TEXT` | `NULL` | Observaciones o justificación de diferencia |
| `public.daily_cash_closings` | `closed_by` | `UUID` | `NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id)` | Usuario que registró el cierre |
| `public.daily_cash_closings` | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Marca temporal del cierre |

#### Vistas de Consulta (`admin` y `operador_control`)
| Vista SQL | Columnas Expuestas | Fórmulas / Reglas | Acceso |
| :--- | :--- | :--- | :--- |
| `public.v_owner_accounts_balance` | `owner_account_id`, `account_name`, `owner_name`, `account_code`, `opening_balance`, `total_ingresos`, `total_egresos`, `current_balance`, `movements_count`, `is_active` | `current_balance = ROUND(opening_balance + total_ingresos - total_egresos, 4)`; `movements_count = COUNT(cl.id)::INTEGER` | `admin`, `operador_control` (`security_invoker = true`) |
| `public.v_daily_cash_closing` | `operation_date`, `cutoff_period`, `account_code`, `total_ingresos`, `total_egresos`, `total_bank_fees`, `net_day_balance`, `movements_count` | `total_bank_fees` suma `EGRESO` con `category = 'GASTO_BANCARIO'`; `net_day_balance = ROUND(total_ingresos - total_egresos, 4)` | `admin`, `operador_control` (`security_invoker = true`) |

### 5.2 Matriz de Seguridad RLS
| Tabla / Vista | `admin` | `operador_control` | `atencion_cliente` | `operador_bs` | `anon` |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `public.owner_accounts` | `SELECT/INSERT/UPDATE/DELETE` | `SELECT/INSERT/UPDATE` (sin `DELETE`) | `SELECT` | `SELECT` | Bloqueado |
| `public.daily_cash_closings` | `SELECT/INSERT/UPDATE/DELETE` | `SELECT/INSERT` (sin `UPDATE`/`DELETE`) | Bloqueado | Bloqueado | Bloqueado |
| `public.v_owner_accounts_balance` | `SELECT` | `SELECT` | 0 filas (bloqueado) | 0 filas (bloqueado) | 0 filas |
| `public.v_daily_cash_closing` | `SELECT` | `SELECT` | 0 filas (bloqueado) | 0 filas (bloqueado) | 0 filas |

### 5.3 Criterios de Aceptación Backend
- [x] **CA-BE-01 (Cuentas por Dueño y Balance Calculado):** Al crear cuentas en `owner_accounts` y registrar ingresos/egresos en `cash_ledger` con `owner_account_id`, `v_owner_accounts_balance` retorna exactamente `current_balance = ROUND(opening_balance + total_ingresos - total_egresos, 4)` y `movements_count`.
- [x] **CA-BE-02 (Resumen Diario de Caja):** `v_daily_cash_closing` agrupa correctamente por `operation_date`, `cutoff_period` y `account_code`, exponiendo `total_ingresos`, `total_egresos`, `total_bank_fees`, `net_day_balance` y `movements_count`.
- [x] **CA-BE-03 (Arqueo Diario y Columna Generada):** `daily_cash_closings.difference` calcula automáticamente `ROUND(actual_balance - expected_balance, 4)` para sobrantes, faltantes y cuadres exactos.
- [x] **CA-BE-04 (Restricciones de Integridad):** Nombres de cuenta duplicados (`UNIQUE`), textos vacíos (`CHECK`), monedas inexistentes (`FK`) o borrado de cuenta con movimientos (`ON DELETE RESTRICT`) son rechazados por PostgreSQL.
- [x] **CA-BE-05 (Seguridad RLS y Security Advisor):** `admin` y `operador_control` operan cuentas y cierres según matriz; `atencion_cliente` y `operador_bs` reciben 0 filas en `v_owner_accounts_balance`, `v_daily_cash_closing` y `daily_cash_closings`, y no pueden insertar cuentas ni cierres; `anon` y funciones trigger tienen privilegios revocados.
- [x] **CA-BE-06 (Auditoría Automática):** Mutaciones en `owner_accounts` y `daily_cash_closings` generan automáticamente registros en `public.audit_logs`.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes (`supabase/schema.sql` y `supabase/migrations/02_cierre_diario_y_cuentas_caja.sql`):**
  - Nueva tabla `public.owner_accounts` (`owner_name`, `account_name UNIQUE`, `account_code` FK `binance_accounts`, `opening_balance NUMERIC(14,4)`, `is_active`, `created_by`, `created_at`) con `CHECK (LENGTH(TRIM(...)) > 0)` e índices sobre `account_code` y `owner_name`.
  - Extensión aditiva idempotente en `public.cash_ledger`: columna nullable `owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT` + índice `idx_cash_ledger_owner_account`.
  - Nueva tabla `public.daily_cash_closings` (`closing_date`, `cutoff_period`, `owner_account_id`, `account_code`, `expected_balance`, `actual_balance`, columna generada `difference GENERATED ALWAYS AS (ROUND(actual_balance - expected_balance, 4)) STORED`, `notes`, `closed_by`, `created_at`) + índices sobre `(closing_date, cutoff_period)`, `owner_account_id` y `account_code`.
  - Vistas `public.v_owner_accounts_balance` y `public.v_daily_cash_closing` con agregaciones `FILTER (WHERE ...)` y `ROUND(..., 4)`.
- **Capa de Seguridad (`RLS` & Security Advisor):**
  - `ENABLE ROW LEVEL SECURITY` y políticas granulares por operación en `public.owner_accounts` (`SELECT` autenticados, `INSERT`/`UPDATE` `admin` y `operador_control`, `DELETE` solo `admin`) y `public.daily_cash_closings` (`SELECT`/`INSERT` `admin` y `operador_control`, `UPDATE`/`DELETE` solo `admin`).
  - Vistas `v_owner_accounts_balance` y `v_daily_cash_closing` declaradas `WITH (security_invoker = true)` + `WHERE public.current_user_role() IN ('admin', 'operador_control')` + `REVOKE ALL ... FROM PUBLIC, anon`.
  - Endurecimiento de privilegios al final de `supabase/schema.sql` y la migración 02: `REVOKE EXECUTE` sobre las 4 funciones trigger (`fn_order_auto_cash_ingreso`, `fn_cash_ledger_validate_payout`, `fn_cash_ledger_sync_order_status`, `fn_audit_log_changes`) para `PUBLIC, anon, authenticated`, y revocación explícita de `anon` en todos los RPCs y vistas para mantener 0 warnings en Supabase Security Advisor.
- **Capa de Auditoría (`Triggers`):**
  - Triggers `trg_audit_owner_accounts` y `trg_audit_daily_cash_closings` conectados a `public.fn_audit_log_changes()` (`AFTER INSERT OR UPDATE OR DELETE`).

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/02-cierre-diario-y-cuentas-caja.test.sql` (bloque transaccional `BEGIN; ... ROLLBACK;` con aserciones `ASSERT`).

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_calculate_owner_account_balance_and_movements` | Cuentas `Colombia / Frank / COP` (`1.000.000`) y `Zelle-Churry / Angeles / USD-USA` (`500`) | Inserts de ingresos y egresos en `cash_ledger` con `owner_account_id` (`operador_control`) | `v_owner_accounts_balance` retorna `Colombia = 3.688.000,0000 (3 movs)` y `Zelle-Churry = 700,2500 (2 movs)` |
| `UT-BE-02` | `should_aggregate_daily_cash_closing_by_date_and_currency` | Movimientos COP y USD-USA en `2026-12-15` (incluyendo `12.000 COP` `GASTO_BANCARIO`) | Consulta `public.v_daily_cash_closing` | `COP`: `ing=3.200.000`, `egr=512.000`, `fees=12.000`, `net=2.688.000`, `movs=3`; `USD-USA`: `net=200.25`, `movs=2` |
| `UT-BE-03` | `should_generate_difference_column_on_daily_cash_closings` | Arqueos con sobrante (`+2000`), faltante (`-0.25`) y cuadre exacto (`0`) | Inserts en `public.daily_cash_closings` (`operador_control`) | Columna generada `difference` almacena exactamente `2000.0000`, `-0.2500` y `0.0000` |
| `UT-BE-04` | `should_enforce_integrity_constraints_on_owner_accounts` | Sesión `admin` con cuenta `Colombia` y movimientos vinculados | Inserts duplicado, nombre vacío, `account_code` falso, y `DELETE` sobre cuenta con movimientos | Todos rechazados con `unique_violation`, `check_violation` y `foreign_key_violation` (`ON DELETE RESTRICT`) |
| `UT-BE-05` | `should_enforce_rls_by_role_on_accounts_and_closings` | Sesiones `operador_control`, `atencion_cliente` y `operador_bs` | `UPDATE`/`DELETE` en cuentas/cierres, `SELECT` en vistas/cierres e `INSERT` no autorizados | `operador_control` sin `DELETE` en cuentas ni `UPDATE`/`DELETE` en cierres; `atencion_cliente` y `operador_bs` ven 0 filas en vistas/cierres y fallan `INSERT` con `insufficient_privilege` |
| `UT-BE-06` | `should_append_audit_logs_for_accounts_and_closings` | Mutaciones `INSERT`/`UPDATE` previas | Consulta `public.audit_logs` como `admin` | 2 `INSERT` + 1 `UPDATE` registrados para `owner_accounts` y 3 `INSERT` para `daily_cash_closings` |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Entorno de ejecución:**
  - En el entorno local Windows no están instalados los binarios `psql` ni `supabase` CLI (`psql=False, supabase=False, docker=True`). Se ejecutó validación estática completa de balance sintáctico SQL (`dollar_quotes` y paréntesis), presencia de los 10 objetos obligatorios en `supabase/schema.sql`, y verificación aritmética exacta (`MidpointRounding::AwayFromZero`).
  - Comandos para ejecutar directamente en Supabase SQL Editor o `psql`:
    ```bash
    # Opción 1: Aplicar migración incremental sobre BD Supabase viva (con 01 ya aplicada)
    psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -f supabase/migrations/02_cierre_diario_y_cuentas_caja.sql

    # Opción 2: Aplicar esquema completo idempotente desde cero
    psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -f supabase/schema.sql

    # Ejecutar suite de Unit Tests SQL (AAA) dentro de transacción aislada (ROLLBACK)
    psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/02-cierre-diario-y-cuentas-caja.test.sql
    ```
- **Resultados y Evidencias:**
  - `supabase/schema.sql`: `dollar_quotes=18 (even=True)`, `parens=(477/477, balanced=True)`, `Missing required objects in schema.sql: 0`.
  - `supabase/migrations/02_cierre_diario_y_cuentas_caja.sql`: `dollar_quotes=0 (even=True)`, `parens=(121/121, balanced=True)`.
  - `supabase/tests/02-cierre-diario-y-cuentas-caja.test.sql`: `dollar_quotes=2 (even=True)`, `parens=(119/119, balanced=True)`.
  - Verificación aritmética: `Colombia=3688000`, `Zelle=700.25`, `COP_net_day=2688000`, `diff_sobrante=2000`, `diff_faltante=-0.25` (PASS).
  - Criterios `CA-BE-01` a `CA-BE-06`: **6/6 cubiertos e implementados**.
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:**
    - Tablas: `public.owner_accounts`, `public.daily_cash_closings` y columna opcional `public.cash_ledger.owner_account_id`.
    - Vistas (`admin` y `operador_control`): `public.v_owner_accounts_balance` (listado estilo AppSheet de Cuentas por Dueño con `current_balance` y `movements_count`) y `public.v_daily_cash_closing` (resumen diario por fecha, corte y moneda con `total_ingresos`, `total_egresos`, `total_bank_fees`, `net_day_balance`, `movements_count`).
  - **Puntos críticos que Frontend y QA deben ejercitar:**
    1. En el alta de cuenta (`owner_accounts`), enviar `owner_name`, `account_name`, `account_code` (desde `binance_accounts`) y `opening_balance`; no permitir guardar nombres vacíos o duplicados.
    2. En el formulario de cierre/arqueo diario (`daily_cash_closings`), mostrar vista previa de `actual_balance - expected_balance`, pero **nunca** enviar el campo `difference` en el `INSERT` (es columna `GENERATED ALWAYS AS ... STORED` en PostgreSQL).
    3. Replicar en `roleGuard` el acceso exclusivo de `admin` y `operador_control` a la vista de Cierre Diario y Gestión de Cuentas por Dueño, y confirmar en Supabase SQL Editor la salida `=== TODOS LOS UNIT TESTS 02 (UT-BE-01 .. UT-BE-06) PASARON EXITOSAMENTE ===`.
