# [Backend ODD + Unit Tests] — Core Contable Opción A (`Caja` Binance + Ingeniería Inversa)

- **Feature Slug:** `01-core-contable-opcion-a`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-08`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Vistas / Triggers autorizados a tocar:**
  - Tablas: `public.profiles`, `public.binance_accounts`, `public.daily_rates`, `public.remittance_orders`, `public.cash_ledger`, `public.audit_logs`
  - Funciones / RPCs: `public.current_user_role()`, `public.get_effective_usdt_rate(TEXT, DATE)`, `public.register_p2p_conversion(...)`, `public.register_order_payout(...)`
  - Vistas (Admin): `public.v_order_profitability`, `public.v_daily_net_profit`
  - Triggers: `trg_order_auto_cash_ingreso`, `trg_cash_ledger_validate_payout`, `trg_cash_ledger_sync_order_status`, `trg_audit_daily_rates`, `trg_audit_remittance_orders`, `trg_audit_cash_ledger`
- **Archivos autorizados:**
  - `supabase/schema.sql`
  - `supabase/tests/01-core-contable-opcion-a.test.sql`
  - `odd/features/01-core-contable-opcion-a/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`), archivos de configuración Frontend y artefactos de QA (`03-qa-use-cases.md`).
  - Eliminación destructiva de datos existentes; el script `supabase/schema.sql` debe ser idempotente para ejecución directa en el SQL Editor de Supabase.

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql` (106 líneas):
    - Contiene esquema inicial básico con `public.profiles` (roles anteriores: `'admin'`, `'operador'`), `public.exchange_rates` (cálculo directo `base_rate + margin_percent`), `public.audit_logs` y trigger `log_exchange_rate_changes()`.
    - **Hallazgo crítico de RLS:** La política `"Admins pueden ver todos los perfiles"` consultaba `public.profiles` dentro de una política sobre `public.profiles`, lo que genera riesgo de recursión infinita en PostgreSQL. Se resolverá mediante función auxiliar `public.current_user_role()` con `SECURITY DEFINER` y `SET search_path = public`.
  - `odd/PLAN_OPCION_A.md`:
    - Fija la arquitectura contable **Opción A**: tickers oficiales de Binance (`USDT`, `VES`, `COP`, `PEN`, `CLP`, `BRL`, `MXN`, `EUR`, `USD-USA`, `USD-PER`, `USD-ECU`), libro de `Caja` estilo AppSheet sin autocalcular impuestos/comisiones bancarias, costo real diario en `USDT` (prioridad P2P ponderado del día → `daily_rates` → `default_usdt_rate`), y 4 roles segregados (`admin`, `atencion_cliente`, `operador_bs`, `operador_control`).
- **Dependencias e invariantes detectadas:**
  - `public.profiles.id` referencia `auth.users(id) ON DELETE CASCADE`.
  - `public.audit_logs.user_id` referencia `auth.users(id)`.
  - Se requiere mantener compatibilidad idempotente si `public.profiles` ya existía con el constraint antiguo de roles (`'admin'`, `'operador'`), actualizándolo de forma segura a los 4 roles de la Opción A.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. **¿Cómo se calcula el costo real en `USDT` del día cuando hay múltiples conversiones P2P en una misma moneda?**
  2. **¿Cómo se imputan gastos bancarios explícitos (ej. `4x1000` en Colombia o `300 CLP` en BancoEstado) sin autocalcular porcentajes?**
  3. **¿Cómo evitar que operadores manipulen montos de órdenes o estados manualmente, pero permitir que los pagos `1:N` actualicen el estado `PENDING -> PARTIAL -> COMPLETED`?**
  4. **¿Cómo proteger las vistas de rentabilidad (`v_order_profitability` y `v_daily_net_profit`) para que únicamente `admin` pueda leerlas?**
  5. **¿Qué precisión decimal y redondeo se aplica en ingeniería inversa?**
- **Decisiones tomadas y validadas:**
  1. **Promedio ponderado P2P diario:** `get_effective_usdt_rate(p_account_code, p_date)` calcula `ROUND(SUM(amount) / SUM(usdt_pair_amount), 4)` sobre filas de `cash_ledger` con `category = 'P2P_USDT'` y `usdt_pair_amount > 0` en esa fecha. Si no existen, busca el último `manual_usdt_rate` en `daily_rates` con `rate_date <= p_date`; si tampoco existe, usa `binance_accounts.default_usdt_rate`. Para `USDT` siempre retorna `1.0000`.
  2. **Gastos bancarios explícitos:** Nunca se autocalculan. Se registran como `EGRESO` con `category = 'GASTO_BANCARIO'` y monto exacto en `cash_ledger` (ya sea mediante el parámetro opcional `p_bank_fee_amount` de `register_order_payout` vinculado a `order_id`, o como egreso suelto en la `Caja` del día por `operador_control`/`admin`). En `v_order_profitability` se descuentan los gastos vinculados a `order_id`; en `v_daily_net_profit` se descuentan **todos** los `GASTO_BANCARIO` de la fecha y período de corte.
  3. **Inmutabilidad de órdenes y sincronización automática:** Los operadores no tienen `UPDATE` directo sobre `remittance_orders`. Al insertar una orden, el trigger `trg_order_auto_cash_ingreso` (`SECURITY DEFINER`) crea el `INGRESO` (`ORDEN_CLIENTE`) en `cash_ledger`. Al registrar pagos vía `register_order_payout` (o `EGRESO` `PAGO_VES`/`PAGO_PAIS`), el trigger `BEFORE INSERT` valida que la orden no esté `CANCELLED` y que coincida la moneda destino, y el trigger `AFTER INSERT/UPDATE/DELETE` recalcula el total pagado y actualiza `status` (`PENDING`, `PARTIAL`, `COMPLETED`).
  4. **Doble blindaje en vistas Admin:** Ambas vistas se declaran `WITH (security_invoker = true)` y filtran explícitamente `WHERE public.current_user_role() = 'admin'`, garantizando 0 filas para cualquier otro rol o `anon`.
  5. **Precisión financiera exacta:** Todos los montos y tasas usan `NUMERIC(14, 4)` con `ROUND(..., 4)` para montos en `USDT` y `ROUND(..., 2)` para porcentajes de margen.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Alto. Cualquier error en la prioridad de tasas (`P2P -> daily_rates -> default`), redondeo o suma de gastos bancarios distorsionaría la utilidad neta real en `USDT`.
  - **Seguridad / RLS:** Alto. Exposición indebida de utilidades a operadores o eliminación accidental de movimientos en `cash_ledger` / `remittance_orders`.
  - **Auditoría / Trazabilidad:** Alto. Todas las mutaciones en `daily_rates`, `remittance_orders` y `cash_ledger` deben dejar rastro inmutable en `public.audit_logs`.
- **Estrategia de mitigación / Rollback:**
  - Esquema 100% idempotente (`CREATE TABLE IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`, `DROP POLICY IF EXISTS` + `CREATE POLICY`, `ON CONFLICT DO NOTHING` en semillas).
  - Restricciones `CHECK` a nivel motor PostgreSQL impiden estados inválidos incluso ante bugs de cliente.
  - Suite de Unit Tests SQL ejecutada dentro de `BEGIN; ... ROLLBACK;` sin contaminar datos productivos.

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC / Vistas para el Frontend

#### Tablas Principales
| Objeto SQL | Campo | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.profiles` | `id` | `UUID` | `PK REFERENCES auth.users(id) ON DELETE CASCADE` | ID del usuario autenticado |
| `public.profiles` | `email` | `TEXT` | `NOT NULL` | Correo electrónico |
| `public.profiles` | `full_name` | `TEXT` | `NULL` | Nombre completo |
| `public.profiles` | `role` | `TEXT` | `NOT NULL DEFAULT 'atencion_cliente' CHECK (role IN ('admin','atencion_cliente','operador_bs','operador_control'))` | Rol operativo RLS |
| `public.profiles` | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Fecha de alta |
| `public.binance_accounts` | `code` | `TEXT` | `PK` | Ticker oficial Binance (`USDT`, `VES`, `COP`, `PEN`, `CLP`, `BRL`, `MXN`, `EUR`, `USD-USA`, `USD-PER`, `USD-ECU`) |
| `public.binance_accounts` | `name` | `TEXT` | `NOT NULL` | Nombre descriptivo de la caja |
| `public.binance_accounts` | `ves_operation` | `TEXT` | `NOT NULL DEFAULT 'MULTIPLY' CHECK (ves_operation IN ('MULTIPLY','DIVIDE'))` | Regla matemática hacia `VES` (`DIVIDE` para `COP`, `MULTIPLY` resto) |
| `public.binance_accounts` | `default_usdt_rate` | `NUMERIC(14,4)` | `NOT NULL CHECK (default_usdt_rate > 0)` | Tasa base `Moneda / USDT` de respaldo |
| `public.binance_accounts` | `is_active` | `BOOLEAN` | `NOT NULL DEFAULT TRUE` | Estado activo de la caja |
| `public.daily_rates` | `id` | `UUID` | `PK DEFAULT gen_random_uuid()` | Identificador único |
| `public.daily_rates` | `rate_date` | `DATE` | `NOT NULL DEFAULT CURRENT_DATE` | Fecha de vigencia |
| `public.daily_rates` | `account_code` | `TEXT` | `NOT NULL REFERENCES public.binance_accounts(code)` | Ticker Binance |
| `public.daily_rates` | `manual_usdt_rate` | `NUMERIC(14,4)` | `NOT NULL CHECK (manual_usdt_rate > 0)` | Tasa manual `Moneda / USDT` |
| `public.daily_rates` | `updated_by` | `UUID` | `NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id)` | Usuario que actualizó |
| `public.daily_rates` | `updated_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Marca temporal |
| `public.daily_rates` | `UNIQUE` | `(rate_date, account_code)` | `uq_daily_rates_date_account` | Una tasa manual por moneda y fecha |
| `public.remittance_orders` | `id` | `UUID` | `PK DEFAULT gen_random_uuid()` | ID de la orden |
| `public.remittance_orders` | `operation_date` | `DATE` | `NOT NULL DEFAULT CURRENT_DATE` | Fecha operativa |
| `public.remittance_orders` | `cutoff_period` | `DATE` | `NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE` | Fecha de corte / período contable |
| `public.remittance_orders` | `origin_account` | `TEXT` | `NOT NULL REFERENCES public.binance_accounts(code)` | Moneda recibida del cliente |
| `public.remittance_orders` | `destination_account` | `TEXT` | `NOT NULL REFERENCES public.binance_accounts(code)` | Moneda a entregar (distinta de `origin_account`) |
| `public.remittance_orders` | `bot_quote_mode` | `TEXT` | `NOT NULL CHECK (bot_quote_mode IN ('RATE','FIXED_FEE','PERCENTAGE'))` | Modo cotizado por el bot de Telegram |
| `public.remittance_orders` | `bot_quote_value` | `NUMERIC(14,4)` | `NOT NULL CHECK (bot_quote_value >= 0)` + `> 0` si `'RATE'` | Valor de tasa, comisión fija o porcentaje |
| `public.remittance_orders` | `amount_received_origin` | `NUMERIC(14,4)` | `NOT NULL CHECK (amount_received_origin > 0)` | Monto exacto recibido en `origin_account` |
| `public.remittance_orders` | `amount_to_deliver_dest` | `NUMERIC(14,4)` | `NOT NULL CHECK (amount_to_deliver_dest > 0)` | Monto exacto a pagar en `destination_account` |
| `public.remittance_orders` | `status` | `TEXT` | `NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','PARTIAL','COMPLETED','CANCELLED'))` | Estado sincronizado automáticamente por pagos |
| `public.remittance_orders` | `notes` | `TEXT` | `NULL` | Observaciones / referencia del cliente |
| `public.remittance_orders` | `created_by` | `UUID` | `NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id)` | Usuario creador |
| `public.remittance_orders` | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Fecha de creación |
| `public.cash_ledger` | `id` | `UUID` | `PK DEFAULT gen_random_uuid()` | ID del asiento de caja |
| `public.cash_ledger` | `operation_date` | `DATE` | `NOT NULL DEFAULT CURRENT_DATE` | Fecha del movimiento |
| `public.cash_ledger` | `cutoff_period` | `DATE` | `NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE` | Fecha de corte contable |
| `public.cash_ledger` | `account_code` | `TEXT` | `NOT NULL REFERENCES public.binance_accounts(code)` | Caja Binance afectada |
| `public.cash_ledger` | `entry_type` | `TEXT` | `NOT NULL CHECK (entry_type IN ('INGRESO','EGRESO'))` | Naturaleza del movimiento |
| `public.cash_ledger` | `category` | `TEXT` | `NOT NULL CHECK (category IN ('ORDEN_CLIENTE','PAGO_VES','PAGO_PAIS','P2P_USDT','GASTO_BANCARIO','AJUSTE'))` | Clasificación operativa |
| `public.cash_ledger` | `amount` | `NUMERIC(14,4)` | `NOT NULL CHECK (amount > 0)` | Monto positivo del movimiento |
| `public.cash_ledger` | `usdt_pair_amount` | `NUMERIC(14,4)` | `NULL CHECK (usdt_pair_amount IS NULL OR (category = 'P2P_USDT' AND usdt_pair_amount > 0))` | Contrapartida en USDT para conversiones P2P |
| `public.cash_ledger` | `order_id` | `UUID` | `NULL REFERENCES public.remittance_orders(id) ON DELETE RESTRICT` | Vínculo opcional/obligatorio a orden |
| `public.cash_ledger` | `notes` | `TEXT` | `NULL` | Detalle (ej. `4x1000`, `BancoEstado 300 CLP`, ref. Pago Móvil) |
| `public.cash_ledger` | `created_by` | `UUID` | `NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id)` | Usuario que registró el asiento |
| `public.cash_ledger` | `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Marca temporal |
| `public.audit_logs` | `id`, `user_id`, `tabla`, `accion`, `datos_anteriores`, `datos_nuevos`, `created_at` | `UUID`, `UUID`, `TEXT`, `TEXT`, `JSONB`, `JSONB`, `TIMESTAMPTZ` | Solo lectura `admin`; escritura vía trigger `SECURITY DEFINER` | Bitácora inmutable de auditoría |

#### Funciones y RPCs
| Función / RPC | Parámetros de Entrada | Retorno | Roles Permitidos | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.get_effective_usdt_rate` | `p_account_code TEXT`, `p_date DATE DEFAULT CURRENT_DATE` | `NUMERIC(14,4)` | Todos los autenticados | Prioriza promedio ponderado P2P del día → `daily_rates` (`<= p_date`) → `binance_accounts.default_usdt_rate`. |
| `public.register_p2p_conversion` | `p_operation_date DATE`, `p_cutoff_period DATE`, `p_currency_account TEXT`, `p_direction TEXT` (`'TO_USDT'` \| `'FROM_USDT'`), `p_currency_amount NUMERIC(14,4)`, `p_usdt_amount NUMERIC(14,4)`, `p_notes TEXT DEFAULT NULL` | `TABLE(currency_entry_id UUID, usdt_entry_id UUID, implied_usdt_rate NUMERIC(14,4))` | `admin`, `operador_control` | Registra atómicamente ambos lados (`EGRESO`/`INGRESO`) de un pase `Moneda ↔ USDT` en `cash_ledger`. |
| `public.register_order_payout` | `p_order_id UUID`, `p_payout_amount NUMERIC(14,4)`, `p_operation_date DATE DEFAULT CURRENT_DATE`, `p_cutoff_period DATE DEFAULT NULL`, `p_bank_fee_amount NUMERIC(14,4) DEFAULT 0`, `p_bank_fee_account TEXT DEFAULT NULL`, `p_notes TEXT DEFAULT NULL`, `p_bank_fee_notes TEXT DEFAULT NULL` | `TABLE(payout_entry_id UUID, bank_fee_entry_id UUID, new_order_status TEXT, total_paid_dest NUMERIC(14,4))` | `admin` (todos), `operador_bs` (solo destino `VES`), `operador_control` (solo destino `!= VES`) | Registra pago vinculado a una orden + gasto bancario explícito opcional (nunca autocalculado) y actualiza el estado de la orden. |

#### Vistas Exclusivas de Rentabilidad (`admin`)
| Vista SQL | Columnas Expuestas | Acceso |
| :--- | :--- | :--- |
| `public.v_order_profitability` | `order_id`, `operation_date`, `cutoff_period`, `origin_account`, `destination_account`, `bot_quote_mode`, `bot_quote_value`, `amount_received_origin`, `amount_to_deliver_dest`, `status`, `origin_usdt_rate`, `dest_usdt_rate`, `usdt_in`, `usdt_out`, `gross_profit_usdt`, `gross_margin_pct`, `direct_bank_fee_usdt`, `net_order_profit_usdt`, `net_order_margin_pct`, `created_by`, `created_at` | Exclusivo `admin` (`security_invoker = true` + `WHERE current_user_role() = 'admin'`) |
| `public.v_daily_net_profit` | `operation_date`, `cutoff_period`, `orders_count`, `volume_usdt`, `gross_profit_usdt`, `total_bank_fees_usdt`, `net_profit_usdt`, `net_margin_pct` | Exclusivo `admin` (`security_invoker = true` + `WHERE current_user_role() = 'admin'`) |

### 5.2 Matriz de Seguridad RLS
| Tabla / Vista | `admin` | `atencion_cliente` | `operador_bs` | `operador_control` | `anon` |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `public.profiles` | `SELECT/INSERT/UPDATE/DELETE` (todos) | `SELECT` (propio) | `SELECT` (propio) | `SELECT` (propio) | Bloqueado |
| `public.binance_accounts` | `SELECT/INSERT/UPDATE/DELETE` | `SELECT` | `SELECT` | `SELECT` | Bloqueado |
| `public.daily_rates` | `SELECT/INSERT/UPDATE/DELETE` | `SELECT` | `SELECT` | `SELECT/INSERT/UPDATE` | Bloqueado |
| `public.remittance_orders` | `SELECT/INSERT/UPDATE/DELETE` | `SELECT/INSERT` (sin `UPDATE`/`DELETE`) | `SELECT` solo `destination_account = 'VES'` (sin `INSERT`/`UPDATE`/`DELETE`) | `SELECT` (sin `UPDATE`/`DELETE`) | Bloqueado |
| `public.cash_ledger` | `SELECT/INSERT/UPDATE/DELETE` | `SELECT` solo `category = 'ORDEN_CLIENTE'` (sin `INSERT`/`UPDATE`/`DELETE`) | `SELECT` solo `account_code = 'VES'`; `INSERT` solo `EGRESO` en `VES` (`PAGO_VES`/`GASTO_BANCARIO`); sin `UPDATE`/`DELETE` | `SELECT/INSERT` (sin `UPDATE`/`DELETE`) | Bloqueado |
| `public.audit_logs` | `SELECT` | Bloqueado | Bloqueado | Bloqueado | Bloqueado |
| `public.v_order_profitability` | `SELECT` | 0 filas (bloqueado) | 0 filas (bloqueado) | 0 filas (bloqueado) | 0 filas |
| `public.v_daily_net_profit` | `SELECT` | 0 filas (bloqueado) | 0 filas (bloqueado) | 0 filas (bloqueado) | 0 filas |

### 5.3 Criterios de Aceptación Backend
- [x] **CA-BE-01 (Semillas Binance):** Las 11 cajas Binance (`USDT`, `VES`, `COP`, `PEN`, `CLP`, `BRL`, `MXN`, `EUR`, `USD-USA`, `USD-PER`, `USD-ECU`) se crean con sus tasas por defecto y regla `DIVIDE` solo en `COP`.
- [x] **CA-BE-02 (Caso 1 — `COP -> VES` con `4x1000`):** `3.200.000 COP` a `3.467` + `12.000 COP` (`4x1000`) + `334 COP` genera exactamente `+56.1430 USDT` netos (`6.14%`).
- [x] **CA-BE-03 (Caso 2 — `PEN -> CLP` comisión fija + BancoEstado):** `352 PEN -> 94.500 CLP` + `300 CLP` BancoEstado vía `register_order_payout` genera exactamente `+9.7143 USDT` netos (`9.71%`).
- [x] **CA-BE-04 (Caso 3 — `USD-USA -> BRL` porcentaje con tasa P2P real `5.72`):** Pase P2P de `operador_control` fija la tasa efectiva de `BRL` en `5.7200`, generando `+11.0140 USDT` (`5.51%`) sobre `200 USD -> 1.081 BRL`.
- [x] **CA-BE-05 (Pagos parciales `1:N` y orden cancelada):** Múltiples pagos `VES` transicionan `PENDING -> PARTIAL -> COMPLETED`; intentar pagar una orden `CANCELLED` es rechazado con error.
- [x] **CA-BE-06 (Restricciones `CHECK`):** Montos `<= 0`, monedas iguales origen/destino, modos de cotización inválidos o `GASTO_BANCARIO` como `INGRESO` son rechazados.
- [x] **CA-BE-07 (Seguridad RLS y Roles):** Operadores no pueden leer `v_order_profitability`, `v_daily_net_profit` ni `audit_logs`, ni ejecutar `DELETE` en `remittance_orders`/`cash_ledger`, y `register_order_payout` restringe `operador_bs` a `VES` y `operador_control` a `!= VES`.
- [x] **CA-BE-08 (Auditoría Automática):** Toda mutación en `daily_rates`, `remittance_orders` y `cash_ledger` inserta automáticamente el registro correspondiente en `public.audit_logs`.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes (`supabase/schema.sql`):**
  - Tablas `public.profiles` (con migración idempotente de constraint de roles), `public.binance_accounts` (con las 11 semillas Binance y regla `DIVIDE` solo en `COP`), `public.daily_rates` (`UNIQUE (rate_date, account_code)`), `public.remittance_orders` y `public.cash_ledger`.
  - Restricciones `CHECK` estrictas sobre montos positivos (`NUMERIC(14,4)`), modos de cotización (`RATE`, `FIXED_FEE`, `PERCENTAGE`), categorías contables, obligatoriedad de `EGRESO` en `GASTO_BANCARIO` y vínculo obligatorio `order_id` en `PAGO_VES`/`PAGO_PAIS`.
  - Triggers de sincronización `Orden <-> Caja`: `trg_order_auto_cash_ingreso` (`AFTER INSERT` en `remittance_orders`), `trg_cash_ledger_validate_payout` (`BEFORE INSERT` en `cash_ledger`, bloqueando pagos en órdenes `CANCELLED` y validando moneda) y `trg_cash_ledger_sync_order_status` (`AFTER INSERT OR UPDATE OR DELETE`, recalculando `PENDING -> PARTIAL -> COMPLETED`).
  - Funciones y RPCs transaccionales: `public.get_effective_usdt_rate`, `public.register_p2p_conversion` y `public.register_order_payout`.
  - Vistas de ingeniería inversa: `public.v_order_profitability` y `public.v_daily_net_profit`.
- **Capa de Seguridad (`RLS` & `GRANT`):**
  - Función `public.current_user_role()` (`SECURITY DEFINER`) eliminando recursión RLS en `public.profiles`.
  - `ENABLE ROW LEVEL SECURITY` y políticas granulares por operación en las 6 tablas públicas, bloqueando `DELETE` en `remittance_orders` y `cash_ledger` para todos los operadores.
  - Vistas de rentabilidad con `WITH (security_invoker = true)` + `WHERE public.current_user_role() = 'admin'`, devolviendo 0 filas a roles no administradores.
  - Validación de rol interna en `register_p2p_conversion` (`admin`, `operador_control`) y `register_order_payout` (`operador_bs` solo `VES`, `operador_control` solo `!= VES`, `admin` todos).
- **Capa de Auditoría (`Triggers`):**
  - `public.fn_audit_log_changes()` (`SECURITY DEFINER`) conectada vía `trg_audit_daily_rates`, `trg_audit_remittance_orders` y `trg_audit_cash_ledger` hacia `public.audit_logs` (solo lectura `admin`).

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/01-core-contable-opcion-a.test.sql` (bloque transaccional `BEGIN; ... ROLLBACK;` con `DO $$ ... ASSERT ... END $$;`).

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_seed_11_binance_accounts` | Esquema aplicado en PostgreSQL | `SELECT COUNT(*)` sobre `binance_accounts` | 11 cuentas activas y solo `COP` con `ves_operation = 'DIVIDE'` |
| `UT-BE-02` | `should_calculate_case1_cop_to_ves_with_4x1000` | Orden `3.200.000 COP -> VES` a `3.467` + `12.000 COP` (`4x1000`) + `334 COP` | Insert orden (`atencion_cliente`), egresos (`operador_control`), consulta vistas (`admin`) | Trigger genera `ORDEN_CLIENTE`; `usdt_in=914.2857`, `usdt_out=854.6187`, `fee=3.5240`, `net=56.1430 USDT` (`6.14%`) |
| `UT-BE-03` | `should_calculate_case2_pen_to_clp_fixed_fee_bancoestado` | Orden `352 PEN -> 94.500 CLP` (`FIXED_FEE`) | `register_order_payout(..., p_bank_fee_amount := 300)` (`operador_control`), consulta (`admin`) | Estado `COMPLETED`; `usdt_in=100`, `usdt_out=90`, `fee=0.2857`, `net=9.7143 USDT` (`9.71%`) |
| `UT-BE-04` | `should_calculate_case3_usd_to_brl_with_p2p_rate_572` | Pase P2P `5720 BRL / 1000 USDT` (`operador_control`) + orden `200 USD-USA -> 1081 BRL` | `register_p2p_conversion`, insert orden, consulta `get_effective_usdt_rate` y vista (`admin`) | Tasa efectiva `BRL = 5.7200` (prioridad sobre `5.75`); `net=11.0140 USDT` (`5.51%`) |
| `UT-BE-05` | `should_handle_partial_1n_payouts_and_reject_cancelled` | Orden `VES` pendiente + orden `CANCELLED` | 2 pagos parciales vía `register_order_payout` (`operador_bs`) + intento de pago en `CANCELLED` | Transición `PENDING -> PARTIAL -> COMPLETED`; pago en `CANCELLED` lanza `check_violation` |
| `UT-BE-06` | `should_reject_invalid_check_constraints` | Sesión `admin` | Inserts con monto `<= 0`, origen=destino, `GASTO_BANCARIO` como `INGRESO`, tasa negativa | Todos lanzan `check_violation` |
| `UT-BE-07` | `should_enforce_rls_and_role_segregation` | Sesiones `operador_bs`, `operador_control`, `atencion_cliente` | Consultas a vistas/audit_logs, `DELETE` en `cash_ledger`/`remittance_orders`, RPCs cruzados | 0 filas en vistas y `audit_logs`, 0 filas eliminadas en `DELETE`, `insufficient_privilege` en RPCs no autorizados |
| `UT-BE-08` | `should_append_audit_logs_automatically` | Mutaciones en `daily_rates`, `remittance_orders` y `cash_ledger` | Consulta `public.audit_logs` como `admin` | Filas `INSERT` registradas para las 3 tablas auditadas |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Entorno de ejecución:**
  - En el entorno local Windows no se dispone de motor PostgreSQL/`psql`/`supabase` CLI instalado localmente (`Get-Command psql, supabase, docker` sin binarios). Se ejecutó verificación estática de balance sintáctico SQL, presencia de los 18 objetos obligatorios y verificación aritmética exacta (redondeo `AwayFromZero` equivalente a `NUMERIC` de PostgreSQL) para los 3 casos contables.
  - Comando para ejecución directa en Supabase SQL Editor o `psql`:
    ```bash
    # 1) Aplicar esquema idempotente en Supabase SQL Editor o psql:
    psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -f supabase/schema.sql

    # 2) Ejecutar suite de Unit Tests SQL (AAA) en transacción aislada (ROLLBACK):
    psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/01-core-contable-opcion-a.test.sql
    ```
- **Resultados y Evidencias de Verificación Local:**
  - `supabase/schema.sql`: `dollar_quotes=18 (even=True)`, `parens=(356/356, balanced=True)`, `Missing required objects: 0`.
  - `supabase/tests/01-core-contable-opcion-a.test.sql`: `dollar_quotes=2 (even=True)`, `parens=(158/158, balanced=True)`.
  - Verificación aritmética exacta (precisión `NUMERIC(14,4)` / `ROUND(..., 4)` y `ROUND(..., 2)`):
    - **Caso 1 (`COP -> VES`):** `usdt_in=914.2857`, `usdt_out=854.6187`, `fee=3.5240`, `net=56.1430 USDT`, `pct=6.14%` (PASS).
    - **Caso 2 (`PEN -> CLP`):** `usdt_in=100.0000`, `usdt_out=90.0000`, `fee=0.2857`, `net=9.7143 USDT`, `pct=9.71%` (PASS).
    - **Caso 3 (`USD-USA -> BRL` con P2P `5.72`):** `p2p_rate=5.7200`, `usdt_in=200.0000`, `usdt_out=188.9860`, `net=11.0140 USDT`, `pct=5.51%` (PASS).
  - Criterios `CA-BE-01` a `CA-BE-08`: **8/8 cubiertos e implementados**.
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:**
    - Tablas: `binance_accounts`, `daily_rates`, `remittance_orders`, `cash_ledger`, `profiles`, `audit_logs`.
    - RPCs: `get_effective_usdt_rate`, `register_p2p_conversion`, `register_order_payout`.
    - Vistas Admin: `v_order_profitability`, `v_daily_net_profit`.
    - Roles oficiales en `profiles.role`: `'admin'`, `'atencion_cliente'`, `'operador_bs'`, `'operador_control'`.
  - **Puntos críticos que Frontend y QA deben ejercitar:**
    1. Nunca autocalcular impuestos/comisiones bancarias en UI; exponer campo explícito opcional `p_bank_fee_amount` al registrar pagos o egresos `GASTO_BANCARIO` sueltos en `Caja`.
    2. Replicar en `roleGuard` las fronteras exactas de RLS (`operador_bs` solo bandeja `VES`, `operador_control` caja/P2P/pagos `!= VES`, `admin` vistas de rentabilidad y `audit_logs`).
    3. Al ejecutar en una instancia Supabase real, correr `supabase/tests/01-core-contable-opcion-a.test.sql` en el SQL Editor y confirmar la salida `=== TODOS LOS UNIT TESTS (UT-BE-01 .. UT-BE-08) PASARON EXITOSAMENTE ===`.
