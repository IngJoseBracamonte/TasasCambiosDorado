# [Backend ODD + Unit Tests] — Núcleo Contable Multipago, Multisalida y Corrección Integral

- **Feature Slug:** `15-nucleo-multipago-multisalida-correccion-integral`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-21`
- **Estado:** `READY_FOR_FRONTEND`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE` (exclusivamente en archivos locales versionados `supabase/**` y `odd/features/15-nucleo-multipago-multisalida-correccion-integral/01-backend-odd.md`; **prohibido** aplicar migraciones permanentes a producción o ejecutar `git commit/push`).
- **Tablas / Vistas / Funciones / Triggers autorizados a crear o modificar:**
  - **Reconciliación de drift previo:** `public.binance_accounts` (incluir `USD-EFE`), `public.cutoffs` (agregar `snapshot_operating_expenses_usdt`), eliminar sobrecarga ambigua de `public.register_control_remittance`, retirar `public.delete_cash_ledger_entry`.
  - **Nuevas tablas del núcleo normalizado:** `public.client_operations`, `public.operation_payments`, `public.operation_disbursements`, `public.payment_allocations`, `public.disbursement_executions`, `public.financial_revisions`, `public.owner_account_opening_history`.
  - **Evolución de tablas existentes:** `public.cash_ledger` (precisión `NUMERIC(24,8)` / `NUMERIC(24,10)`, columnas `frozen_usdt_rate`, `frozen_usdt_amount`, `entry_status`, `reverses_entry_id`, `replaced_by_entry_id`, `revision_id`, `employee_name`, `idempotency_key`, `operation_id`, `payment_id`, `execution_id`, bloqueo físico de `DELETE`), `public.owner_accounts` (`NUMERIC(24,8)`, bloqueo de edición directa de `opening_balance`/`account_code`), `public.remittance_orders` (`NUMERIC(24,8)`/`NUMERIC(24,10)`).
  - **Nuevas RPCs transaccionales (`SECURITY DEFINER`):** `create_client_operation`, `add_operation_payment`, `confirm_operation_payment`, `add_operation_disbursement`, `allocate_payment_to_disbursement`, `execute_disbursement`, `register_operating_outflow`, `correct_cash_ledger_entry_integral`, `reverse_cash_ledger_entry_integral`, `correct_operation_payment_integral`, `correct_operation_disbursement_integral`, `correct_disbursement_execution_integral`, `correct_owner_account_opening_balance`, `close_cutoff` (actualizada), `backfill_legacy_operations_v15`.
  - **Vistas financieras y operativas:** `v_payment_balances`, `v_disbursement_queue`, `v_operation_profitability`, `v_order_profitability`, `v_daily_net_profit`, `v_owner_accounts_balance`, `v_audit_logs_humanized`.
- **Archivos autorizados:**
  - `supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql`
  - `supabase/schema.sql`
  - `supabase/tests/15-nucleo-multipago-multisalida.test.sql`
  - `odd/features/15-nucleo-multipago-multisalida-correccion-integral/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Código Angular en `src/**`, `package.json`, `02-frontend-odd.md` y `03-qa-use-cases.md`.

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `odd/features/15-nucleo-multipago-multisalida-correccion-integral/00-auditoria-integral.md`: inventario completo de producción (`144` órdenes, `337` movimientos en `cash_ledger`, `15` cuentas en `owner_accounts`, `13` monedas en `binance_accounts` incluyendo `USD-EFE`).
  - `supabase/schema.sql` (4,066 líneas): esquema consolidado actual con `NUMERIC(14,4)`, acoplamiento 1:1 en `remittance_orders`, `get_effective_usdt_rate()` recalculando históricos dinámicamente, `v_order_profitability` y `v_daily_net_profit` con `security_invoker = false` abiertas a los 4 roles, `delete_cash_ledger_entry` activa en BD remota, `cutoffs` sin `snapshot_operating_expenses_usdt`.
  - `supabase/migrations/14_delivery_servicios.sql`: sobrecarga de 14 parámetros de `register_control_remittance` colisionando con la de 12 parámetros.
  - `supabase/tests/12-gestion-monedas-recibir-enviar.test.sql`: patrón `BEGIN; DO $$ ... $$; ROLLBACK;` usado en el repositorio.
- **Dependencias e invariantes detectadas:**
  - `public.profiles.role` restringido a `('admin', 'atencion_cliente', 'operador_bs', 'operador_control')`.
  - `public.audit_logs` es inmutable (`trg_prevent_audit_log_mutation` bloquea `UPDATE`/`DELETE`) y recibe trazas vía `fn_audit_log_changes()`.
  - `public.v_owner_accounts_balance`, `v_daily_cash_closing`, `v_unassigned_account_summary` usan `cash_ledger` filtrando `deleted_at IS NULL`; deberán además excluir asientos anulados si aplica o sumar algebraicamente `ACTIVE` + `REVERSED` + `REVERSAL_ENTRY` (que se netean a 0 exactamente).

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas y decisiones aprobadas:**
  1. **Confirmación bancaria (`✅`) de cuenta origen:** Por defecto los pagos ingresan en `PENDING_VERIFICATION` (salvo `CREDIT_RECEIVABLE` o migrados históricos ya cobrados en `CONFIRMED`). `execute_disbursement` **bloquea estrictamente** si algún pago asignado que financia la salida está en `PENDING_VERIFICATION`, permitiendo `p_override_unverified := true` con `p_override_reason` obligatorio únicamente a `admin` y `operador_control` (auditado). `operador_control` y `admin` disponen de `confirm_operation_payment(p_payment_id, p_notes)` para marcar `CONFIRMED` (`✅`) con `verified_by` y `verified_at`.
  2. **Política de sobregiro (`CU-008`):** Rechazar por defecto cualquier ejecución o egreso que deje el saldo físico de la `owner_account` en negativo, permitiendo `p_allow_overdraft := true` con `p_overdraft_reason` obligatorio **únicamente para `admin` y `operador_control`**.
  3. **Visibilidad `/rentabilidad`:** Restringir `v_operation_profitability`, `v_order_profitability` y `v_daily_net_profit` con `security_invoker = true` y filtro `current_user_role() IN ('admin', 'operador_control')` exclusivamente.
  4. **Precisión y convención contable:** `NUMERIC(24, 8)` para montos, saldos y equivalentes USDT; `NUMERIC(24, 10)` para tasas (`unidades_moneda_local / 1 USDT`). Así `100,000 COP / 3,900 = 25.64102564 USDT` exactos sin truncamiento y montos `>= 100,000,000` sin overflow.
  5. **Inmutabilidad histórica (`CU-016`) y cortes cerrados (`CU-017`):** Cada movimiento nuevo en `cash_ledger` y cada `operation_payment` congela su tasa al nacer; cambios posteriores en `daily_rates` o nuevos `P2P_USDT` jamás alteran históricos. Los ajustes sobre cortes `CERRADO` no destruyen el snapshot histórico: generan asiento compensatorio en el período abierto o requieren reapertura formal.
  6. **Suma algebraica en Ledger Append-Only:** Un asiento original `ACTIVE` (`+100`) que se corrige pasa a `entry_status = 'REVERSED'`, se inserta su contra-asiento `REVERSAL_ENTRY` (mismo `amount` con `entry_type` opuesto, ej. `EGRESO 100`), y se inserta el nuevo asiento `ACTIVE` (`+120`). La suma algebraica (`INGRESO - EGRESO`) de `ACTIVE + REVERSED + REVERSAL_ENTRY` da exactamente `120` sin borrar ni mutar montos históricos.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** Cambio estructural del núcleo contable (de 1:1 a M:N multipago/multisalida), ampliación de precisión a `NUMERIC(24,8)`/`(24,10)`, soporte nativo `USDT -> Moneda`, congelamiento de tasas y motor de reversión/reemplazo.
  - **Seguridad / RLS:** Cierre de fuga de rentabilidad hacia `atencion_cliente` y `operador_bs`, bloqueo estricto de `DELETE` físico en `cash_ledger`, bloqueo de sobregiro y pagos no verificados con override exclusivo `admin`/`operador_control`.
  - **Auditoría / Trazabilidad:** Nueva tabla `financial_revisions` con snapshots `before_snapshot`, `after_snapshot`, `balance_deltas`, `reason` obligatorio, más `owner_account_opening_history` y triggers `trg_audit_*` en todas las tablas nuevas.
- **Estrategia de mitigación / Rollback:**
  - Migración 100% aditiva e idempotente (`IF NOT EXISTS`, `ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE`).
  - Backfill determinístico sin borrado de `remittance_orders` ni `cash_ledger`, marcando `reconciliation_status = 'PENDING_RECONCILIATION'` ante cualquier inconsistencia histórica sin inventar datos.
  - Validación previa completa dentro de `BEGIN; ... ROLLBACK;` antes de cualquier aplicación definitiva.

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend

#### Tablas Principales del Núcleo
| Tabla | Columnas Clave y Tipos | Restricciones | Descripción |
| :--- | :--- | :--- | :--- |
| `public.client_operations` | `id UUID PK`, `operation_code TEXT UNIQUE`, `operation_date DATE`, `cutoff_period DATE`, `cutoff_id UUID`, `client_name TEXT`, `notes TEXT`, `status TEXT`, `reconciliation_status TEXT`, `legacy_order_id UUID UNIQUE`, `created_by UUID` | `status IN ('OPEN','PARTIAL','COMPLETED','CANCELLED')`, `reconciliation_status IN ('OK','PENDING_RECONCILIATION')` | Expediente comercial 1:N pagos y 1:N salidas |
| `public.operation_payments` | `id UUID PK`, `operation_id UUID FK`, `currency_code TEXT FK`, `owner_account_id UUID FK`, `amount_received NUMERIC(24,8)`, `payment_date DATE`, `voucher_date DATE`, `accounting_usdt_rate NUMERIC(24,10)`, `usdt_equivalent NUMERIC(24,8)`, `rate_source TEXT`, `verification_status TEXT`, `verified_by UUID`, `verified_at TIMESTAMPTZ`, `voucher_reference TEXT`, `idempotency_key TEXT UNIQUE`, `cash_ledger_entry_id UUID`, `status TEXT`, `reverses_payment_id UUID`, `revision_id UUID` | `amount_received > 0`, `accounting_usdt_rate > 0`, `verification_status IN ('PENDING_VERIFICATION','CONFIRMED','CREDIT_RECEIVABLE')`, `status IN ('ACTIVE','REVERSED')` | Pagos recibidos del cliente con tasa congelada y estado `✅` |
| `public.operation_disbursements` | `id UUID PK`, `operation_id UUID FK`, `dest_country TEXT`, `dest_currency TEXT FK`, `delivery_method TEXT`, `beneficiary_info JSONB`, `requested_amount_dest NUMERIC(24,8)`, `commercial_quote_mode TEXT`, `commercial_rate NUMERIC(24,10)`, `commercial_usdt_rate NUMERIC(24,10)`, `commercial_usdt_value NUMERIC(24,8)`, `delivery_fee_amount NUMERIC(24,8)`, `delivery_fee_currency TEXT`, `status TEXT`, `requested_at TIMESTAMPTZ`, `completed_at TIMESTAMPTZ` | `requested_amount_dest > 0`, `commercial_rate >= 0`, `status IN ('PENDING','PARTIAL','COMPLETED','CANCELLED')` | Salidas solicitadas en cualquier país/moneda |
| `public.payment_allocations` | `id UUID PK`, `payment_id UUID FK`, `disbursement_id UUID FK`, `allocated_amount_payment_currency NUMERIC(24,8)`, `frozen_accounting_rate NUMERIC(24,10)`, `allocated_usdt_equivalent NUMERIC(24,8)`, `status TEXT`, `reverses_allocation_id UUID`, `revision_id UUID` | `allocated_amount_payment_currency > 0`, `status IN ('ACTIVE','REVERSED')` | Distribución M:N entre pagos y salidas |
| `public.disbursement_executions` | `id UUID PK`, `disbursement_id UUID FK`, `paid_from_currency TEXT FK`, `paid_from_owner_account_id UUID FK`, `debited_amount NUMERIC(24,8)`, `delivered_currency TEXT FK`, `delivered_amount NUMERIC(24,8)`, `effective_rate NUMERIC(24,10)`, `debited_usdt_equivalent NUMERIC(24,8)`, `fee_amount NUMERIC(24,8)`, `fee_currency TEXT`, `fee_usdt_equivalent NUMERIC(24,8)`, `execution_date DATE`, `bank_or_blockchain_ref TEXT`, `cash_ledger_entry_id UUID`, `fee_ledger_entry_id UUID`, `idempotency_key TEXT UNIQUE`, `status TEXT`, `reverses_execution_id UUID`, `revision_id UUID` | `debited_amount > 0`, `delivered_amount > 0`, `effective_rate > 0`, `fee_amount >= 0`, `status IN ('ACTIVE','REVERSED')` | Ejecución física de tesorería (soporta `USDT -> COP/VES/...`) |
| `public.financial_revisions` | `id UUID PK`, `revision_type TEXT`, `entity_table TEXT`, `entity_id UUID`, `reason TEXT NOT NULL`, `before_snapshot JSONB`, `after_snapshot JSONB`, `balance_deltas JSONB`, `actor_id UUID`, `created_at TIMESTAMPTZ` | `LENGTH(BTRIM(reason)) > 0` | Lote inmutable de corrección integral |
| `public.owner_account_opening_history` | `id UUID PK`, `owner_account_id UUID FK`, `previous_balance NUMERIC(24,8)`, `new_balance NUMERIC(24,8)`, `delta_amount NUMERIC(24,8)`, `reason TEXT NOT NULL`, `changed_by UUID`, `created_at TIMESTAMPTZ` | `LENGTH(BTRIM(reason)) > 0` | Historial formal de apertura/ajustes |

#### RPCs Transaccionales Principales
- `create_client_operation(p_operation_date, p_client_name, p_notes, p_payments JSONB, p_disbursements JSONB, p_allocations JSONB DEFAULT NULL, p_idempotency_key TEXT DEFAULT NULL) RETURNS JSONB`
- `add_operation_payment(p_operation_id, p_currency_code, p_owner_account_id, p_amount_received, p_payment_date, p_voucher_date, p_voucher_reference, p_is_credit_receivable DEFAULT FALSE, p_idempotency_key TEXT DEFAULT NULL) RETURNS public.operation_payments`
- `confirm_operation_payment(p_payment_id UUID, p_notes TEXT DEFAULT NULL) RETURNS public.operation_payments`
- `add_operation_disbursement(p_operation_id, p_dest_country, p_dest_currency, p_delivery_method, p_beneficiary_info, p_requested_amount_dest, p_commercial_quote_mode, p_commercial_rate, p_delivery_fee_amount DEFAULT 0, p_delivery_fee_currency DEFAULT NULL) RETURNS public.operation_disbursements`
- `allocate_payment_to_disbursement(p_payment_id UUID, p_disbursement_id UUID, p_allocated_amount_payment_currency NUMERIC) RETURNS public.payment_allocations`
- `execute_disbursement(p_disbursement_id UUID, p_paid_from_currency TEXT, p_paid_from_owner_account_id UUID, p_debited_amount NUMERIC, p_delivered_amount NUMERIC, p_execution_date DATE, p_bank_or_blockchain_ref TEXT DEFAULT NULL, p_fee_amount NUMERIC DEFAULT 0, p_fee_currency TEXT DEFAULT NULL, p_override_unverified BOOLEAN DEFAULT FALSE, p_override_reason TEXT DEFAULT NULL, p_allow_overdraft BOOLEAN DEFAULT FALSE, p_overdraft_reason TEXT DEFAULT NULL, p_idempotency_key TEXT DEFAULT NULL) RETURNS public.disbursement_executions`
- `register_operating_outflow(p_operation_date DATE, p_cutoff_period DATE, p_currency_code TEXT, p_owner_account_id UUID, p_category TEXT, p_amount NUMERIC, p_notes TEXT, p_employee_name TEXT DEFAULT NULL, p_allow_overdraft BOOLEAN DEFAULT FALSE, p_overdraft_reason TEXT DEFAULT NULL, p_idempotency_key TEXT DEFAULT NULL) RETURNS UUID`
- `correct_cash_ledger_entry_integral(p_entry_id UUID, p_new_amount NUMERIC, p_new_category TEXT, p_new_owner_account_id UUID, p_new_employee_name TEXT, p_new_frozen_usdt_rate NUMERIC, p_new_notes TEXT, p_reason TEXT, p_allow_overdraft BOOLEAN DEFAULT FALSE, p_overdraft_reason TEXT DEFAULT NULL) RETURNS UUID`
- `reverse_cash_ledger_entry_integral(p_entry_id UUID, p_reason TEXT) RETURNS UUID`
- `correct_operation_payment_integral(p_payment_id UUID, p_new_amount_received NUMERIC, p_new_owner_account_id UUID, p_new_accounting_usdt_rate NUMERIC, p_new_voucher_reference TEXT, p_new_notes TEXT, p_reason TEXT) RETURNS UUID`
- `correct_operation_disbursement_integral(p_disbursement_id UUID, p_new_requested_amount_dest NUMERIC, p_new_commercial_rate NUMERIC, p_new_beneficiary_info JSONB, p_reason TEXT) RETURNS UUID`
- `correct_disbursement_execution_integral(p_execution_id UUID, p_new_paid_from_owner_account_id UUID, p_new_debited_amount NUMERIC, p_new_delivered_amount NUMERIC, p_new_fee_amount NUMERIC, p_new_bank_ref TEXT, p_reason TEXT, p_allow_overdraft BOOLEAN DEFAULT FALSE, p_overdraft_reason TEXT DEFAULT NULL) RETURNS UUID`
- `correct_owner_account_opening_balance(p_owner_account_id UUID, p_new_opening_balance NUMERIC, p_reason TEXT) RETURNS public.owner_accounts`

### 5.2 Matriz de Seguridad RLS
| Rol | `client_operations` / `operation_payments` | `operation_disbursements` / `v_disbursement_queue` | `v_operation_profitability` / `v_order_profitability` / `v_daily_net_profit` | `financial_revisions` |
| :--- | :---: | :---: | :---: | :---: |
| `admin` | Total (`SELECT`, `INSERT`, RPCs) | Total | **Sí** (`SELECT`) | **Sí** (`SELECT`, RPCs) |
| `operador_control` | Total (`SELECT`, `INSERT`, `confirm_operation_payment`, RPCs) | Total (`execute_disbursement` todas monedas, overrides) | **Sí** (`SELECT`) | **Sí** (`SELECT`, RPCs) |
| `atencion_cliente` | `SELECT`/`INSERT` propios o expedientes | `SELECT`/`INSERT` expedientes (sin ejecutar) | **No (Bloqueado)** | **No** |
| `operador_bs` | `SELECT` solo contexto de salidas `VES` | `SELECT`/`execute_disbursement` solo `VES` | **No (Bloqueado)** | **No** |
| `anon` | No | No | No | No |

### 5.3 Criterios de Aceptación Backend
- [x] **CA-BE-01:** Precisión `NUMERIC(24,8)` y `NUMERIC(24,10)` sin overflow en `>= 100,000,000` ni truncamiento en `25.64102564 USDT`.
- [x] **CA-BE-02:** Ejecución `USDT -> COP/VES/...` debita únicamente `USDT` en `cash_ledger` y reduce `amount_delivered` en la salida destino.
- [x] **CA-BE-03:** Bloqueo estricto de sobregiro (`CU-008`) y de pagos `PENDING_VERIFICATION` (`CU-023`), con override auditado exclusivo para `admin` y `operador_control`.
- [x] **CA-BE-04:** `DELETE` físico imposible en `cash_ledger`; toda corrección usa `financial_revisions` + `REVERSAL_ENTRY` + `ACTIVE`.
- [x] **CA-BE-05:** `v_operation_profitability`, `v_order_profitability` y `v_daily_net_profit` inaccesibles para `atencion_cliente`, `operador_bs` y `anon`.
- [x] **CA-BE-06:** Unit Tests `CU-001` .. `CU-024` definidos en patrón AAA dentro de `BEGIN; ... ROLLBACK;`.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Archivo de migración:** `supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql` (idempotente y aditiva).
- **Esquema consolidado:** `supabase/schema.sql` actualizado con `USD-EFE` y la Migración 15 completa.
- **Capa de Dominio e Invariantes:**
  - Reconciliación de drift previo: `USD-EFE` en `binance_accounts`, firma única de `register_control_remittance`, `snapshot_operating_expenses_usdt` en `cutoffs`, retiro de `delete_cash_ledger_entry`.
  - Ampliación de tipos a `NUMERIC(24,8)` y `NUMERIC(24,10)`.
  - 7 nuevas tablas (`financial_revisions`, `owner_account_opening_history`, `client_operations`, `operation_payments`, `operation_disbursements`, `payment_allocations`, `disbursement_executions`) + evolución de `cash_ledger` a ledger append-only con `frozen_usdt_rate` y `frozen_usdt_amount`.
  - 15 RPCs transaccionales con `SECURITY DEFINER`, `SET search_path = public`, `SELECT ... FOR UPDATE` e `idempotency_key`.
  - Backfill aditivo `backfill_legacy_operations_v15()` preservando las 144 órdenes y 337 movimientos sin inventar datos.
- **Capa de Seguridad (RLS):**
  - `v_operation_profitability`, `v_order_profitability` y `v_daily_net_profit` con `security_invoker = true` restringidas exclusivamente a `admin` y `operador_control`.
  - `v_disbursement_queue` filtrada a `VES` para `operador_bs`, exponiendo `origin_accounts_summary`, `all_payments_confirmed` y `verification_badges`.
  - Bloqueo físico de `DELETE` en `cash_ledger` (`trg_block_cash_ledger_physical_delete`) y de edición directa de `opening_balance`/`account_code` en `owner_accounts` (`trg_protect_owner_accounts_mutation`).
- **Capa de Auditoría (Triggers):**
  - `trg_audit_*` conectado a `public.fn_audit_log_changes()` en todas las nuevas tablas y `v_audit_logs_humanized` ampliada para `financial_revisions` y confirmaciones `✅`.

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo de pruebas: `supabase/tests/15-nucleo-multipago-multisalida.test.sql`

| ID Test | Casos Cubiertos | Arrange | Act | Assert |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `CU-001`, `CU-023` | 2 pagos (`COP` + `USD-USA`) en `PENDING_VERIFICATION` | `create_client_operation`, intento `execute_disbursement`, `confirm_operation_payment` (`✅`), `execute_disbursement` | Bloquea sin `✅`, permite tras confirmación `✅` |
| `UT-BE-02` | `CU-002`, `CU-003`, `CU-015` | 1 pago `USD-USA`, salida `100,000 COP` | `execute_disbursement` desde `USDT` (`25.64102564 USDT`) | `debited_usdt_equivalent = 25.64102564`, `0` egresos ficticios en `COP` |
| `UT-BE-03` | `CU-004`, `CU-005`, `CU-006` | Pago ya asignado al 100% | `allocate_payment_to_disbursement` excedente | Rechaza sobre-asignación |
| `UT-BE-04` | `CU-008`, `CU-011` | Cuenta `VES` con saldo limitado | Sobregiro por `operador_bs`, `register_operating_outflow` + `correct_cash_ledger_entry_integral` por `Control` | Sobregiro `operador_bs` rechazado; balance `VES` exacto (`35000.00000000`) |
| `UT-BE-05` | `CU-007`, `CU-009`, `CU-010` | Pago y ejecución `ACTIVE` | `correct_operation_payment_integral` y `correct_disbursement_execution_integral` | Reversados + nuevos `ACTIVE` + registro en `financial_revisions` |
| `UT-BE-06` | `CU-012`, `CU-013`, `CU-018` | Asiento en `cash_ledger` y `owner_accounts` | `DELETE` físico, `UPDATE` directo de `opening_balance` / `account_code`, `correct_owner_account_opening_balance` | Bloquea mutación directa y `DELETE`; registra `owner_account_opening_history` |
| `UT-BE-07` | `CU-014`, `CU-016`, `CU-017` | Movimiento congelado y corte abierto | Cambio de `daily_rates` + `close_cutoff` | Tasa/rentabilidad histórica intacta; `snapshot_operating_expenses_usdt` guardado |
| `UT-BE-08` | `CU-019`..`CU-022`, `CU-024` | `idempotency_key`, 4 roles, `backfill_legacy_operations_v15` | Replay idempotente, `SELECT` por rol en vistas, `v_audit_logs_humanized` | Replay sin duplicados, RLS bloqueada a `atencion_cliente`/`operador_bs`, auditoría legible |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Comandos de verificación ejecutados localmente:**
  - Chequeo estático de sintaxis SQL (balanceo de `$$`, ausencia de `FLOAT`, tipos `NUMERIC(24,8)`/`(24,10)`) mediante `node` sobre `15_nucleo_multipago_multisalida_correccion_integral.sql` (2,986 líneas, `dollarsEven: true`, `hasFloat: false`) y `15-nucleo-multipago-multisalida.test.sql` (353 líneas, `dollarsEven: true`, `hasFloat: false`).
  - **Nota de entorno:** En este subagente no están disponibles `psql`, `supabase` CLI ni `supabase_mcp:execute_sql`; por ello, la ejecución en vivo contra PostgreSQL dentro de `BEGIN; ... <migración 15> ... <test 15> ... ROLLBACK;` debe ser ejecutada por el **Orquestador** vía `supabase_mcp:execute_sql`.
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:** Ver Stage 5 (`client_operations`, `operation_payments`, `operation_disbursements`, `payment_allocations`, `disbursement_executions`, `financial_revisions`, `owner_account_opening_history`, vistas `v_payment_balances`, `v_disbursement_queue`, `v_operation_profitability`, `v_order_profitability`, `v_daily_net_profit`, `v_owner_accounts_balance`, `v_audit_logs_humanized` y las 13 RPCs principales).
  - **Puntos críticos para Frontend y QA:** Mostrar `origin_accounts_summary` y badge `✅` en `/operador-bs` y `/caja`; habilitar `confirm_operation_payment` en `/caja`; soportar ejecución `USDT -> Moneda` en `execute_disbursement`; restringir `/rentabilidad` en UI a `admin` y `operador_control` en paridad con PostgreSQL.
