# Context Brief: Salidas Bs y Envíos Control

## 1. Esquema de datos

### Tablas principales

**public.profiles** (schema.sql:19-32)
- `id UUID PK`, `email TEXT NOT NULL`, `full_name TEXT`, `role TEXT NOT NULL DEFAULT 'atencion_cliente'`
- Roles: `admin`, `atencion_cliente`, `operador_bs`, `operador_control`

**public.binance_accounts** (schema.sql:48-67)
- `code TEXT PK`, `name TEXT NOT NULL`, `ves_operation TEXT NOT NULL DEFAULT 'MULTIPLY' CHECK (ves_operation IN ('MULTIPLY', 'DIVIDE'))`, `default_usdt_rate NUMERIC(14, 4) NOT NULL CHECK (default_usdt_rate > 0)`, `is_active BOOLEAN NOT NULL DEFAULT TRUE`
- Seed: COP, VES, USDT, PEN, CLP, BRL, MXN, EUR, USD-USA, USD-PER, USD-ECU, ARS

**public.cash_ledger** (schema.sql:139-186)
- `id UUID PK`, `operation_date DATE`, `cutoff_period DATE`, `account_code TEXT FK binance_accounts`, `entry_type TEXT CHECK (entry_type IN ('INGRESO', 'EGRESO'))`, `category TEXT CHECK (category IN ('ORDEN_CLIENTE', 'PAGO_VES', 'PAGO_PAIS', 'P2P_USDT', 'GASTO_BANCARIO', 'AJUSTE', 'SALIDA_JEFE', 'SALIDA_CONTROL', 'ENTRADA_JEFE', 'TRASPASO_CUENTA'))`, `amount NUMERIC(14, 4) NOT NULL CHECK (amount > 0)`, `usdt_pair_amount NUMERIC(14, 4)`, `order_id UUID FK remittance_orders`, `owner_account_id UUID FK owner_accounts`

**public.owner_accounts** (schema.sql:539-568, 02_cierre_diario_y_cuentas_caja.sql:31-61)
- `id UUID PK`, `owner_name TEXT NOT NULL`, `account_name TEXT NOT NULL UNIQUE`, `account_code TEXT FK binance_accounts`, `opening_balance NUMERIC(14, 4) NOT NULL DEFAULT 0`, `is_active BOOLEAN NOT NULL DEFAULT TRUE`

**public.daily_cash_closings** (schema.sql:571-603, 02_cierre_diario_y_cuentas_caja.sql:86-126)
- `id UUID PK`, `closing_date DATE`, `cutoff_period DATE`, `owner_account_id UUID FK owner_accounts`, `account_code TEXT FK binance_accounts`, `expected_balance NUMERIC(14, 4)`, `actual_balance NUMERIC(14, 4)`, `difference NUMERIC(14, 4) GENERATED ALWAYS AS (ROUND(actual_balance - expected_balance, 4)) STORED`

**public.cutoffs** (schema.sql:734-769)
- `id UUID PK`, `name TEXT NOT NULL`, `start_date DATE NOT NULL`, `end_date DATE NOT NULL`, `status TEXT NOT NULL DEFAULT 'ABIERTO' CHECK (status IN ('ABIERTO', 'CERRADO', 'REABIERTO'))`, `snapshot_orders_count INTEGER`, `snapshot_volume_usdt NUMERIC(14, 4)`, `snapshot_gross_profit_usdt NUMERIC(14, 4)`, `snapshot_bank_fees_usdt NUMERIC(14, 4)`, `snapshot_net_profit_usdt NUMERIC(14, 4)`

### RPCs relevantes

**register_order_payout** (schema.sql:262-333, 04_cuentas_duenos_y_salidas_jefe.sql:133-221)
```sql
CREATE OR REPLACE FUNCTION public.register_order_payout(
  p_order_id UUID,
  p_payout_amount NUMERIC(14, 4),
  p_operation_date DATE DEFAULT CURRENT_DATE,
  p_cutoff_period DATE DEFAULT NULL,
  p_bank_fee_amount NUMERIC(14, 4) DEFAULT 0,
  p_bank_fee_account TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_bank_fee_notes TEXT DEFAULT NULL,
  p_owner_account_id UUID DEFAULT NULL
) RETURNS TABLE (payout_entry_id UUID, bank_fee_entry_id UUID, new_order_status TEXT, total_paid_dest NUMERIC(14, 4))
```

**register_p2p_conversion** (schema.sql:230-260, 04_cuentas_duenos_y_salidas_jefe.sql:91-166)
```sql
CREATE OR REPLACE FUNCTION public.register_p2p_conversion(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_currency_account TEXT,
  p_direction TEXT,
  p_currency_amount NUMERIC(14, 4),
  p_usdt_amount NUMERIC(14, 4),
  p_notes TEXT DEFAULT NULL,
  p_owner_account_id UUID DEFAULT NULL,
  p_usdt_owner_account_id UUID DEFAULT NULL
) RETURNS TABLE (currency_entry_id UUID, usdt_entry_id UUID, implied_usdt_rate NUMERIC(14, 4))
```

**register_internal_account_transfer** (04_cuentas_duenos_y_salidas_jefe.sql:224-312)
```sql
CREATE OR REPLACE FUNCTION public.register_internal_account_transfer(
  p_from_owner_account_id UUID,
  p_to_owner_account_id UUID,
  p_amount NUMERIC(14, 4),
  p_processed_date DATE DEFAULT CURRENT_DATE,
  p_notes TEXT DEFAULT NULL,
  p_bank_fee_amount NUMERIC(14, 4) DEFAULT 0
) RETURNS TABLE (out_entry_id UUID, in_entry_id UUID, bank_fee_entry_id UUID)
```

**update_cash_ledger_entry** (schema.sql:475-519)
```sql
CREATE OR REPLACE FUNCTION public.update_cash_ledger_entry(
  p_entry_id UUID,
  p_amount NUMERIC(14,4),
  p_owner_account_id UUID DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
) RETURNS public.cash_ledger
```

**close_cutoff** (schema.sql:792-815)
```sql
CREATE OR REPLACE FUNCTION public.close_cutoff(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL) RETURNS public.cutoffs
```

### Políticas RLS

- `cash_ledger_insert_by_role`: operador_bs solo para `account_code = 'VES'` y `entry_type = 'EGRESO'` con categorías `PAGO_VES`, `GASTO_BANCARIO`
- `remittance_orders_select_by_role`: operador_bs solo ve `destination_account = 'VES'`
- `daily_cash_closings_select_admin_control`: solo admin y operador_control

### Triggers de auditoría

- `trg_audit_cash_ledger` (schema.sql:341-343) - AFTER INSERT/UPDATE/DELETE en cash_ledger
- `trg_audit_remittance_orders` (schema.sql:344-346)
- `trg_audit_daily_rates` (schema.sql:340)
- `trg_audit_owner_accounts` (02_cierre_diario_y_cuentas_caja.sql:75-77)
- `trg_audit_daily_cash_closings` (02_cierre_diario_y_cuentas_caja.sql:128-130)

### 04_cuentas_duenos_y_salidas_jefe.sql - Cómo funciona

1. **Cuentas de dueños**: `owner_accounts` vincula movimientos a personas/fondos específicos. Cada cuenta tiene `account_code` (moneda) y `opening_balance`.

2. **Salidas de jefe/control**: Categorías `SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE` son EGRESO/INGRESO que NO afectan la rentabilidad comercial. Se registran en `cash_ledger` con estas categorías.

3. **Vista v_unassigned_account_summary** (schema.sql:521-537): Muestra movimientos sin `owner_account_id` (fondos del jefe/externos) con columnas: `total_inflows`, `total_outflows`, `boss_outflows`, `net_balance`.

4. **Validación**: `chk_cash_ledger_salidas_egreso` y `chk_cash_ledger_entrada_jefe_ingreso` aseguran que SALIDA_JEFE/SALIDA_CONTROL sean EGRESO y ENTRADA_JEFE sea INGRESO.

## 2. Fórmula de cálculo de tasas

**Archivo**: `src/app/models/accounting.models.ts:175-195`

```typescript
export function calculatePreviewDeliveryAmount(
  amountReceivedOrigin: number,
  botQuoteMode: BotQuoteMode,
  botQuoteValue: number,
  originVesOperation: VesOperation,
  destinationAccount: string
): number | null {
  if (botQuoteMode !== 'RATE') {
    return null;
  }
  if (!Number.isFinite(amountReceivedOrigin) || !Number.isFinite(botQuoteValue) || amountReceivedOrigin <= 0 || botQuoteValue <= 0) {
    return null;
  }
  if (destinationAccount === 'VES' && originVesOperation === 'DIVIDE') {
    return roundToDecimals(amountReceivedOrigin / botQuoteValue, 4);
  }
  return roundToDecimals(amountReceivedOrigin * botQuoteValue, 4);
}
```

**roundToDecimals** (accounting.models.ts:166-172):
```typescript
export function roundToDecimals(value: number, decimals = 4): number {
  const factor = Math.pow(10, decimals);
  return Math.round((value + Number.EPSILON) * factor) / factor;
}
```

**Lógica**:
- `RATE`: `amount * tasa` (MULTIPLY) o `amount / tasa` (DIVIDE, solo COP→VES)
- `FIXED_FEE`: Comisión fija directa
- `PERCENTAGE`: `amount * (bot_quote_value / 100)`
- Redondeo: 4 decimales, Math.round con EPSILON

## 3. Estructura UI

### Tailwind classes usados

**atencion.component.ts**:
- Inputs: `class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"`
- Selects: `class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"`
- Botón submit: `class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"`
- Botón actualizar: `class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"`

**operador-bs.component.ts**:
- Botón cola: `class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"`
- Botón pago: `class="w-full bg-amber-600 hover:bg-amber-700 text-white font-semibold py-2.5 rounded-lg text-sm transition disabled:opacity-50"`
- Card: `class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-4"`

**caja.component.ts**:
- Tabs: `class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"` (active: `bg-white border-amber-600 text-amber-700`)
- Formularios: `class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"`
- Botón guardar: `class="px-5 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"`

### Creación de operación ATC

**Método submitOrder()** (atencion.component.ts:233-281):
1. Validaciones: origen≠destino, montos>0, tasa>0 para RATE
2. Llamada a `supabase.createOrder()` con `operation_date`, `voucher_date`, `cutoff_period`, `origin_account`, `destination_account`, `origin_owner_account_id`, `bot_quote_mode`, `bot_quote_value`, `amount_received_origin`, `amount_to_deliver_dest`, `notes`
3. Trigger `trg_order_auto_cash_ingreso` crea INGRESO `ORDEN_CLIENTE` en `cash_ledger` automáticamente

## 4. Roles y permisos

### Roles definidos (accounting.models.ts:1-2)
```typescript
export type UserRole = 'admin' | 'atencion_cliente' | 'operador_bs' | 'operador_control';
```

### Rutas protegidas (app.routes.ts:1-35)

| Ruta | Roles permitidos |
|------|------------------|
| `/atencion` | admin, atencion_cliente |
| `/operador-bs` | admin, operador_bs |
| `/caja` | admin, operador_control |
| `/cierre-caja` | admin, operador_control |
| `/cortes` | admin, operador_control |
| `/rentabilidad` | admin |
| `/audit` | admin |
| `/tasas` | admin, operador_control, atencion_cliente, operador_bs |

### Módulo Control vs Atención vs Operador Bs

- **Atención al Cliente**: Crea órdenes (`remittance_orders`), ve solo órdenes con `destination_account = 'VES'`
- **Operador Bs**: Paga órdenes VES (`register_order_payout`), ve cola VES, NO ve rentabilidad ni audit_logs
- **Operador Control**: Gestiona cuentas, cortes, cierres, ve vistas de rentabilidad, NO puede pagar VES ni hacer DELETE

## 5. Rentabilidad/cierre

### Cálculo de rentabilidad

**Vista v_order_profitability** (schema.sql:417-471):
```sql
SELECT
  o.amount_received_origin / get_effective_usdt_rate(o.origin_account, o.processed_date) AS usdt_in,
  o.amount_to_deliver_dest / get_effective_usdt_rate(o.destination_account, o.processed_date) AS usdt_out,
  ROUND(usdt_in - usdt_out, 4) AS gross_profit_usdt,
  COALESCE(SUM(cl.amount / get_effective_usdt_rate(cl.account_code, cl.processed_date)), 0) AS direct_bank_fee_usdt,
  ROUND((usdt_in - usdt_out) - direct_bank_fee_usdt, 4) AS net_order_profit_usdt
FROM remittance_orders o
LEFT JOIN cash_ledger cl ON cl.order_id = o.id AND cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'
```

**Vista v_daily_net_profit** (schema.sql:473-519):
- Agrupa por `processed_date`, `cutoff_period`, `cutoff_id`
- Suma: `gross_profit_usdt`, `total_bank_fees_usdt`
- Calcula: `net_profit_usdt = gross_profit_usdt - total_bank_fees_usdt`

### Cierre de caja

**Vista v_daily_cash_closing** (02_cierre_diario_y_cuentas_caja.sql:128-155):
```sql
SELECT
  SUM(amount) FILTER (WHERE entry_type = 'INGRESO') AS total_ingresos,
  SUM(amount) FILTER (WHERE entry_type = 'EGRESO') AS total_egresos,
  SUM(amount) FILTER (WHERE entry_type = 'EGRESO' AND category = 'GASTO_BANCARIO') AS total_bank_fees,
  SUM(amount) FILTER (WHERE entry_type = 'INGRESO') - SUM(amount) FILTER (WHERE entry_type = 'EGRESO') AS net_day_balance
FROM cash_ledger
```

**getEffectiveUsdtRate** (schema.sql:295-329):
1. P2P ponderado del día (category='P2P_USDT')
2. Tasa manual más reciente en `daily_rates`
3. `default_usdt_rate` de `binance_accounts`

## 6. Inventario de tests existentes

### Tests SQL (supabase/tests/*.sql)

| Archivo | Formato | Tests |
|---------|---------|-------|
| 01-core-contable-opcion-a.test.sql | pgTAP (BEGIN/ROLLBACK) | UT-BE-01 a UT-BE-08 |
| 02-cierre-diario-y-cuentas-caja.test.sql | pgTAP | UT-BE-01 a UT-BE-06 |
| 03-tres-fechas-y-cortes.test.sql | pgTAP | UT-BE-01 a UT-BE-06 |
| 04-cuentas-duenos-y-salidas-jefe.test.sql | pgTAP | UT-BE-01 a UT-BE-08 |
| 06-edicion-movimientos-y-auditoria.test.sql | pgTAP | UT-BE-01 a UT-BE-06 |

### Tests QA (tests/qa/)

| Archivo | Formato | Propósito |
|---------|---------|-----------|
| verify-01-core-contable-opcion-a.ps1 | PowerShell | Verifica paridad SQL/Service/Model, aritmética exacta, RLS, auditoría |

### Características de los tests

- **Transaccionales**: Todos usan `BEGIN; ... ROLLBACK;` para aislamiento
- **AAA Pattern**: Arrange-Act-Assert con comentarios
- **Verificaciones RLS**: Cada rol prueba acceso restringido a vistas y tablas
- **Verificaciones CHECK**: Constraint violations esperados
- **Verificaciones audit_logs**: Triggers de auditoría validados
- **Verificaciones rentabilidad**: Cálculos USDT exactos con valores esperados