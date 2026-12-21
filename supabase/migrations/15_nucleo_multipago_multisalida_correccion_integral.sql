-- ============================================================================
-- MIGRACIÓN 15: Núcleo Contable Multipago, Multisalida y Corrección Integral
-- Feature: 15-nucleo-multipago-multisalida-correccion-integral
-- Idempotente, 100% aditiva sobre datos históricos, precisión NUMERIC(24,8)/(24,10)
-- ============================================================================

-- ============================================================================
-- 1. RECONCILIACIÓN DE DRIFT PREVIO Y PREPARACIÓN DE VISTAS DEPENDIENTES
-- ============================================================================

-- 1.1 Incorporar moneda USD-EFE detectada en producción
INSERT INTO public.binance_accounts (
  code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send
)
VALUES (
  'USD-EFE', 'Dólares En Efectivo (USD-EFE)', 'MULTIPLY', 1.0000, TRUE, TRUE, TRUE
)
ON CONFLICT (code) DO NOTHING;

-- 1.2 Retirar borrado físico de movimientos en cash_ledger
DROP FUNCTION IF EXISTS public.delete_cash_ledger_entry(UUID, TEXT);
DROP FUNCTION IF EXISTS public.delete_cash_ledger_entry(UUID);
DROP POLICY IF EXISTS "cash_ledger_delete_admin" ON public.cash_ledger;

-- 1.3 Eliminar sobrecarga ambigua de register_control_remittance (09 vs 14) y unificar firma
DROP FUNCTION IF EXISTS public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
);
DROP FUNCTION IF EXISTS public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT, UUID, NUMERIC
);

CREATE FUNCTION public.register_control_remittance(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_voucher_date DATE,
  p_origin_account TEXT,
  p_destination_account TEXT,
  p_origin_owner_account_id UUID,
  p_bot_quote_mode TEXT,
  p_bot_quote_value NUMERIC(24, 10),
  p_calculation_mode TEXT,
  p_amount_received_origin NUMERIC(24, 8),
  p_amount_to_deliver_dest NUMERIC(24, 8),
  p_notes TEXT
)
RETURNS TABLE (
  order_id UUID,
  amount_received_origin NUMERIC(24, 8),
  amount_to_deliver_dest NUMERIC(24, 8),
  calculation_mode TEXT,
  receivable_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_origin_ves_operation TEXT;
  v_owner_code TEXT;
  v_mode TEXT;
  v_amount_origin NUMERIC(24, 8);
  v_amount_dest NUMERIC(24, 8);
  v_order_id UUID;
  v_receivable_status TEXT;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar remesas Control.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_operation_date IS NULL OR p_cutoff_period IS NULL OR p_voucher_date IS NULL THEN
    RAISE EXCEPTION 'operation_date, cutoff_period y voucher_date son obligatorios.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_origin_account IS NULL OR p_destination_account IS NULL OR p_origin_account = p_destination_account THEN
    RAISE EXCEPTION 'Las cuentas origen y destino deben existir y ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT ba.ves_operation INTO v_origin_ves_operation
  FROM public.binance_accounts ba WHERE ba.code = p_origin_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_origin_account USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM 1 FROM public.binance_accounts ba WHERE ba.code = p_destination_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_destination_account USING ERRCODE = 'no_data_found';
  END IF;

  v_mode := UPPER(BTRIM(COALESCE(p_calculation_mode, '')));
  IF v_mode NOT IN ('NORMAL', 'INVERSE') THEN
    RAISE EXCEPTION 'calculation_mode debe ser NORMAL o INVERSE.' USING ERRCODE = 'check_violation';
  END IF;
  IF v_mode = 'INVERSE' AND p_destination_account <> 'VES' THEN
    RAISE EXCEPTION 'El modo INVERSE solo admite cuenta destino VES.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code FROM public.owner_accounts oa WHERE oa.id = p_origin_owner_account_id;
    IF NOT FOUND OR v_owner_code <> p_origin_account THEN
      RAISE EXCEPTION 'Cuenta receptora inválida o incompatible con %.', p_origin_account USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF v_mode = 'NORMAL' THEN
    v_amount_origin := p_amount_received_origin;
    IF p_bot_quote_mode = 'RATE' THEN
      IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
        v_amount_dest := ROUND(v_amount_origin / p_bot_quote_value, 8);
      ELSE
        v_amount_dest := ROUND(v_amount_origin * p_bot_quote_value, 8);
      END IF;
    ELSE
      v_amount_dest := p_amount_to_deliver_dest;
    END IF;
  ELSE
    v_amount_dest := p_amount_to_deliver_dest;
    IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
      v_amount_origin := ROUND(v_amount_dest * p_bot_quote_value, 8);
    ELSE
      v_amount_origin := ROUND(v_amount_dest / p_bot_quote_value, 8);
    END IF;
  END IF;

  IF v_amount_origin IS NULL OR v_amount_origin <= 0 OR v_amount_dest IS NULL OR v_amount_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos calculados deben ser mayores que cero.' USING ERRCODE = 'check_violation';
  END IF;

  v_receivable_status := CASE WHEN v_mode = 'INVERSE' THEN 'PENDING' ELSE 'NOT_APPLICABLE' END;

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    origin_account, destination_account, origin_owner_account_id, bot_quote_mode,
    bot_quote_value, calculation_mode, receivable_status, amount_received_origin,
    amount_to_deliver_dest, notes, created_by
  ) VALUES (
    p_operation_date, p_cutoff_period, p_voucher_date, CURRENT_DATE, NOW(), auth.uid(),
    p_origin_account, p_destination_account, p_origin_owner_account_id, p_bot_quote_mode,
    p_bot_quote_value, v_mode, v_receivable_status, v_amount_origin, v_amount_dest, p_notes, auth.uid()
  )
  RETURNING id INTO v_order_id;

  IF v_mode = 'INVERSE' THEN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
      account_code, entry_type, category, amount, order_id, notes, created_by
    ) VALUES (
      p_operation_date, p_cutoff_period, p_voucher_date, CURRENT_DATE, NOW(), auth.uid(),
      'VES', 'EGRESO', 'PAGO_VES', v_amount_dest, v_order_id,
      COALESCE(p_notes, 'Envío VES asociado a remesa inversa'), auth.uid()
    );
  END IF;

  RETURN QUERY SELECT v_order_id, v_amount_origin, v_amount_dest, v_mode, v_receivable_status;
END;
$$;

REVOKE ALL ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
) TO authenticated;

-- 1.4 Agregar snapshot_operating_expenses_usdt a cutoffs
ALTER TABLE public.cutoffs
  ADD COLUMN IF NOT EXISTS snapshot_operating_expenses_usdt NUMERIC(24, 8);

-- 1.5 Eliminar temporalmente vistas dependientes para ampliar NUMERIC(14,4) -> NUMERIC(24,8)/(24,10)
DROP VIEW IF EXISTS public.v_daily_net_profit CASCADE;
DROP VIEW IF EXISTS public.v_order_profitability CASCADE;
DROP VIEW IF EXISTS public.v_operation_profitability CASCADE;
DROP VIEW IF EXISTS public.v_disbursement_queue CASCADE;
DROP VIEW IF EXISTS public.v_payment_balances CASCADE;
DROP VIEW IF EXISTS public.v_owner_accounts_balance CASCADE;
DROP VIEW IF EXISTS public.v_daily_cash_closing CASCADE;
DROP VIEW IF EXISTS public.v_unassigned_account_summary CASCADE;
DROP VIEW IF EXISTS public.v_reporting_cutoffs CASCADE;
DROP VIEW IF EXISTS public.v_audit_logs_humanized CASCADE;

-- ============================================================================
-- 2. AMPLIACIÓN DE PRECISIÓN NUMÉRICA (NUMERIC(24,8) / NUMERIC(24,10))
-- ============================================================================

ALTER TABLE public.binance_accounts
  ALTER COLUMN default_usdt_rate TYPE NUMERIC(24, 10);

ALTER TABLE public.daily_rates
  ALTER COLUMN manual_usdt_rate TYPE NUMERIC(24, 10);

ALTER TABLE public.owner_accounts
  ALTER COLUMN opening_balance TYPE NUMERIC(24, 8);

ALTER TABLE public.remittance_orders
  ALTER COLUMN bot_quote_value TYPE NUMERIC(24, 10),
  ALTER COLUMN amount_received_origin TYPE NUMERIC(24, 8),
  ALTER COLUMN amount_to_deliver_dest TYPE NUMERIC(24, 8);

ALTER TABLE public.cash_ledger
  ALTER COLUMN amount TYPE NUMERIC(24, 8),
  ALTER COLUMN usdt_pair_amount TYPE NUMERIC(24, 8);

ALTER TABLE public.cutoffs
  ALTER COLUMN snapshot_volume_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_gross_profit_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_bank_fees_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_operating_expenses_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_net_profit_usdt TYPE NUMERIC(24, 8);

-- ============================================================================
-- 3. NUEVAS TABLAS NORMALIZADAS DEL NÚCLEO CONTABLE
-- ============================================================================

-- 3.1 Lotes inmutables de revisión financiera
CREATE TABLE IF NOT EXISTS public.financial_revisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  revision_type TEXT NOT NULL CHECK (
    revision_type IN (
      'PAYMENT_CORRECTION',
      'DISBURSEMENT_CORRECTION',
      'EXECUTION_CORRECTION',
      'CASH_LEDGER_CORRECTION',
      'CASH_LEDGER_REVERSAL',
      'OPENING_BALANCE_CORRECTION',
      'CLOSED_CUTOFF_ADJUSTMENT'
    )
  ),
  entity_table TEXT NOT NULL,
  entity_id UUID NOT NULL,
  reason TEXT NOT NULL CHECK (LENGTH(BTRIM(reason)) > 0),
  before_snapshot JSONB NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot JSONB NOT NULL DEFAULT '{}'::jsonb,
  balance_deltas JSONB NOT NULL DEFAULT '{}'::jsonb,
  actor_id UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_financial_revisions_entity
  ON public.financial_revisions (entity_table, entity_id, created_at DESC);

ALTER TABLE public.financial_revisions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "financial_revisions_select_admin_control" ON public.financial_revisions;
CREATE POLICY "financial_revisions_select_admin_control"
  ON public.financial_revisions FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

-- 3.2 Historial formal de apertura y ajuste de opening_balance
CREATE TABLE IF NOT EXISTS public.owner_account_opening_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_account_id UUID NOT NULL REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  previous_balance NUMERIC(24, 8) NOT NULL,
  new_balance NUMERIC(24, 8) NOT NULL,
  delta_amount NUMERIC(24, 8) NOT NULL,
  reason TEXT NOT NULL CHECK (LENGTH(BTRIM(reason)) > 0),
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  changed_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_owner_account_opening_history_account
  ON public.owner_account_opening_history (owner_account_id, created_at DESC);

ALTER TABLE public.owner_account_opening_history ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "owner_account_opening_history_select_admin_control" ON public.owner_account_opening_history;
CREATE POLICY "owner_account_opening_history_select_admin_control"
  ON public.owner_account_opening_history FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

-- 3.3 Expediente comercial del cliente (1:N pagos, 1:N salidas)
CREATE TABLE IF NOT EXISTS public.client_operations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_code TEXT NOT NULL UNIQUE,
  operation_date DATE NOT NULL DEFAULT CURRENT_DATE,
  cutoff_period DATE NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE,
  cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT,
  client_name TEXT,
  notes TEXT,
  status TEXT NOT NULL DEFAULT 'OPEN'
    CHECK (status IN ('OPEN', 'PARTIAL', 'COMPLETED', 'CANCELLED')),
  reconciliation_status TEXT NOT NULL DEFAULT 'OK'
    CHECK (reconciliation_status IN ('OK', 'PENDING_RECONCILIATION')),
  reconciliation_notes TEXT,
  legacy_order_id UUID UNIQUE REFERENCES public.remittance_orders(id) ON DELETE RESTRICT,
  idempotency_key TEXT UNIQUE,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_client_operations_date_status
  ON public.client_operations (operation_date DESC, status);

ALTER TABLE public.client_operations ENABLE ROW LEVEL SECURITY;

-- 3.4 Pagos recibidos del cliente (1..N por operación)
CREATE TABLE IF NOT EXISTS public.operation_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id UUID NOT NULL REFERENCES public.client_operations(id) ON DELETE RESTRICT,
  currency_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  amount_received NUMERIC(24, 8) NOT NULL CHECK (amount_received > 0),
  payment_date DATE NOT NULL DEFAULT CURRENT_DATE,
  voucher_date DATE NOT NULL DEFAULT CURRENT_DATE,
  accounting_usdt_rate NUMERIC(24, 10) NOT NULL CHECK (accounting_usdt_rate > 0),
  usdt_equivalent NUMERIC(24, 8) NOT NULL CHECK (usdt_equivalent > 0),
  rate_source TEXT NOT NULL DEFAULT 'FROZEN_EFFECTIVE',
  verification_status TEXT NOT NULL DEFAULT 'PENDING_VERIFICATION'
    CHECK (verification_status IN ('PENDING_VERIFICATION', 'CONFIRMED', 'CREDIT_RECEIVABLE')),
  verified_by UUID REFERENCES public.profiles(id),
  verified_at TIMESTAMPTZ,
  voucher_reference TEXT,
  notes TEXT,
  idempotency_key TEXT UNIQUE,
  cash_ledger_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVERSED')),
  reverses_payment_id UUID REFERENCES public.operation_payments(id) ON DELETE RESTRICT,
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_operation_payments_operation
  ON public.operation_payments (operation_id, status);
CREATE INDEX IF NOT EXISTS idx_operation_payments_verification
  ON public.operation_payments (verification_status, status);

ALTER TABLE public.operation_payments ENABLE ROW LEVEL SECURITY;

-- 3.5 Salidas solicitadas (1..N por operación, cualquier país/moneda)
CREATE TABLE IF NOT EXISTS public.operation_disbursements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id UUID NOT NULL REFERENCES public.client_operations(id) ON DELETE RESTRICT,
  dest_country TEXT NOT NULL DEFAULT 'General',
  dest_currency TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  delivery_method TEXT NOT NULL DEFAULT 'TRANSFERENCIA',
  beneficiary_info JSONB NOT NULL DEFAULT '{}'::jsonb,
  requested_amount_dest NUMERIC(24, 8) NOT NULL CHECK (requested_amount_dest > 0),
  commercial_quote_mode TEXT NOT NULL DEFAULT 'RATE'
    CHECK (commercial_quote_mode IN ('RATE', 'DIVIDE', 'MULTIPLY', 'FIXED_FEE', 'PERCENTAGE', 'DIRECT_AMOUNT')),
  commercial_rate NUMERIC(24, 10) NOT NULL DEFAULT 1 CHECK (commercial_rate >= 0),
  commercial_usdt_rate NUMERIC(24, 10) NOT NULL DEFAULT 1 CHECK (commercial_usdt_rate > 0),
  commercial_usdt_value NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (commercial_usdt_value >= 0),
  delivery_fee_amount NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (delivery_fee_amount >= 0),
  delivery_fee_currency TEXT REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  status TEXT NOT NULL DEFAULT 'PENDING'
    CHECK (status IN ('PENDING', 'PARTIAL', 'COMPLETED', 'CANCELLED')),
  requested_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMPTZ,
  notes TEXT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_operation_disbursements_operation_status
  ON public.operation_disbursements (operation_id, status);
CREATE INDEX IF NOT EXISTS idx_operation_disbursements_currency_status
  ON public.operation_disbursements (dest_currency, status);

ALTER TABLE public.operation_disbursements ENABLE ROW LEVEL SECURITY;

-- 3.6 Asignaciones M:N entre operation_payments y operation_disbursements
CREATE TABLE IF NOT EXISTS public.payment_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_id UUID NOT NULL REFERENCES public.operation_payments(id) ON DELETE RESTRICT,
  disbursement_id UUID NOT NULL REFERENCES public.operation_disbursements(id) ON DELETE RESTRICT,
  allocated_amount_payment_currency NUMERIC(24, 8) NOT NULL CHECK (allocated_amount_payment_currency > 0),
  frozen_accounting_rate NUMERIC(24, 10) NOT NULL CHECK (frozen_accounting_rate > 0),
  allocated_usdt_equivalent NUMERIC(24, 8) NOT NULL CHECK (allocated_usdt_equivalent > 0),
  status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVERSED')),
  reverses_allocation_id UUID REFERENCES public.payment_allocations(id) ON DELETE RESTRICT,
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_payment_allocations_payment
  ON public.payment_allocations (payment_id, status);
CREATE INDEX IF NOT EXISTS idx_payment_allocations_disbursement
  ON public.payment_allocations (disbursement_id, status);

ALTER TABLE public.payment_allocations ENABLE ROW LEVEL SECURITY;

-- 3.7 Ejecuciones físicas de tesorería (soporta USDT -> COP/VES/...)
CREATE TABLE IF NOT EXISTS public.disbursement_executions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  disbursement_id UUID NOT NULL REFERENCES public.operation_disbursements(id) ON DELETE RESTRICT,
  paid_from_currency TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  paid_from_owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  debited_amount NUMERIC(24, 8) NOT NULL CHECK (debited_amount > 0),
  delivered_currency TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  delivered_amount NUMERIC(24, 8) NOT NULL CHECK (delivered_amount > 0),
  effective_rate NUMERIC(24, 10) NOT NULL CHECK (effective_rate > 0),
  debited_usdt_equivalent NUMERIC(24, 8) NOT NULL CHECK (debited_usdt_equivalent > 0),
  fee_amount NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (fee_amount >= 0),
  fee_currency TEXT REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  fee_usdt_equivalent NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (fee_usdt_equivalent >= 0),
  execution_date DATE NOT NULL DEFAULT CURRENT_DATE,
  bank_or_blockchain_ref TEXT,
  cash_ledger_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  fee_ledger_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  idempotency_key TEXT UNIQUE,
  status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVERSED')),
  reverses_execution_id UUID REFERENCES public.disbursement_executions(id) ON DELETE RESTRICT,
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  override_unverified BOOLEAN NOT NULL DEFAULT FALSE,
  override_reason TEXT,
  allow_overdraft BOOLEAN NOT NULL DEFAULT FALSE,
  overdraft_reason TEXT,
  executed_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_disbursement_executions_disbursement
  ON public.disbursement_executions (disbursement_id, status);

ALTER TABLE public.disbursement_executions ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- 4. EVOLUCIÓN DE cash_ledger A LEDGER APPEND-ONLY CON TASAS CONGELADAS
-- ============================================================================

ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS frozen_usdt_rate NUMERIC(24, 10),
  ADD COLUMN IF NOT EXISTS frozen_usdt_amount NUMERIC(24, 8),
  ADD COLUMN IF NOT EXISTS entry_status TEXT NOT NULL DEFAULT 'ACTIVE',
  ADD COLUMN IF NOT EXISTS reverses_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS replaced_by_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS employee_name TEXT,
  ADD COLUMN IF NOT EXISTS idempotency_key TEXT,
  ADD COLUMN IF NOT EXISTS operation_id UUID REFERENCES public.client_operations(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS payment_id UUID REFERENCES public.operation_payments(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS execution_id UUID REFERENCES public.disbursement_executions(id) ON DELETE RESTRICT;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.cash_ledger'::regclass AND conname = 'chk_cash_ledger_entry_status'
  ) THEN
    ALTER TABLE public.cash_ledger
      ADD CONSTRAINT chk_cash_ledger_entry_status
      CHECK (entry_status IN ('ACTIVE', 'REVERSED', 'REVERSAL_ENTRY'));
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS idx_cash_ledger_idempotency_key
  ON public.cash_ledger (idempotency_key)
  WHERE idempotency_key IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_cash_ledger_entry_status
  ON public.cash_ledger (entry_status, operation_date);

-- Actualizar constraints de dirección en cash_ledger para permitir REVERSAL_ENTRY y execution_id
ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_bank_fee_egreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_payout_egreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_salidas_egreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_entrada_jefe_ingreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_bs_outflow;

ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_bank_fee_egreso
    CHECK (entry_status = 'REVERSAL_ENTRY' OR category <> 'GASTO_BANCARIO' OR entry_type = 'EGRESO'),
  ADD CONSTRAINT chk_cash_ledger_payout_egreso
    CHECK (
      entry_status = 'REVERSAL_ENTRY'
      OR category NOT IN ('PAGO_VES', 'PAGO_PAIS')
      OR (entry_type = 'EGRESO' AND (order_id IS NOT NULL OR execution_id IS NOT NULL))
    ),
  ADD CONSTRAINT chk_cash_ledger_salidas_egreso
    CHECK (entry_status = 'REVERSAL_ENTRY' OR category NOT IN ('SALIDA_JEFE', 'SALIDA_CONTROL') OR entry_type = 'EGRESO'),
  ADD CONSTRAINT chk_cash_ledger_entrada_jefe_ingreso
    CHECK (entry_status = 'REVERSAL_ENTRY' OR category <> 'ENTRADA_JEFE' OR entry_type = 'INGRESO'),
  ADD CONSTRAINT chk_cash_ledger_bs_outflow
    CHECK (
      entry_status = 'REVERSAL_ENTRY'
      OR category NOT IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO')
      OR (entry_type = 'EGRESO' AND NULLIF(BTRIM(notes), '') IS NOT NULL)
    );

-- Corregir get_effective_usdt_rate para filtrar deleted_at IS NULL y entry_status = 'ACTIVE'
CREATE OR REPLACE FUNCTION public.get_effective_usdt_rate(
  p_account_code TEXT,
  p_date DATE DEFAULT CURRENT_DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_p2p_rate NUMERIC(24, 10);
  v_daily_rate NUMERIC(24, 10);
  v_default_rate NUMERIC(24, 10);
BEGIN
  IF p_account_code = 'USDT' THEN
    RETURN 1.0000000000;
  END IF;

  SELECT
    CASE
      WHEN COALESCE(SUM(cl.usdt_pair_amount), 0) > 0
      THEN ROUND(SUM(cl.amount) / SUM(cl.usdt_pair_amount), 10)
      ELSE NULL
    END
  INTO v_p2p_rate
  FROM public.cash_ledger cl
  WHERE cl.account_code = p_account_code
    AND cl.operation_date = p_date
    AND cl.category = 'P2P_USDT'
    AND cl.usdt_pair_amount > 0
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE';

  IF v_p2p_rate IS NOT NULL AND v_p2p_rate > 0 THEN
    RETURN v_p2p_rate;
  END IF;

  SELECT dr.manual_usdt_rate
  INTO v_daily_rate
  FROM public.daily_rates dr
  WHERE dr.account_code = p_account_code
    AND dr.rate_date <= p_date
  ORDER BY dr.rate_date DESC
  LIMIT 1;

  IF v_daily_rate IS NOT NULL AND v_daily_rate > 0 THEN
    RETURN v_daily_rate;
  END IF;

  SELECT ba.default_usdt_rate
  INTO v_default_rate
  FROM public.binance_accounts ba
  WHERE ba.code = p_account_code;

  IF v_default_rate IS NULL OR v_default_rate <= 0 THEN
    RAISE EXCEPTION 'No existe tasa USDT configurada para la moneda %.', p_account_code
      USING ERRCODE = 'no_data_found';
  END IF;

  RETURN v_default_rate;
END;
$$;

-- Trigger BEFORE INSERT en cash_ledger: congela frozen_usdt_rate y frozen_usdt_amount al nacer
CREATE OR REPLACE FUNCTION public.fn_cash_ledger_freeze_rate()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rate NUMERIC(24, 10);
BEGIN
  IF NEW.frozen_usdt_rate IS NULL OR NEW.frozen_usdt_rate <= 0 THEN
    v_rate := public.get_effective_usdt_rate(
      NEW.account_code,
      COALESCE(NEW.processed_date, NEW.operation_date, CURRENT_DATE)
    );
    NEW.frozen_usdt_rate := v_rate;
  END IF;

  IF NEW.frozen_usdt_amount IS NULL OR NEW.frozen_usdt_amount <= 0 THEN
    NEW.frozen_usdt_amount := ROUND(NEW.amount / NEW.frozen_usdt_rate, 8);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cash_ledger_freeze_rate ON public.cash_ledger;
CREATE TRIGGER trg_cash_ledger_freeze_rate
  BEFORE INSERT ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_cash_ledger_freeze_rate();

-- Trigger BEFORE DELETE en cash_ledger: prohibición absoluta de borrado físico
CREATE OR REPLACE FUNCTION public.fn_block_cash_ledger_physical_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Borrado físico prohibido en cash_ledger. Utilice reversión contable inmutable (CU-012).'
    USING ERRCODE = 'insufficient_privilege';
END;
$$;

DROP TRIGGER IF EXISTS trg_block_cash_ledger_physical_delete ON public.cash_ledger;
CREATE TRIGGER trg_block_cash_ledger_physical_delete
  BEFORE DELETE ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_block_cash_ledger_physical_delete();

-- Trigger en owner_accounts: bloquear edición directa de opening_balance / account_code fuera de RPC
CREATE OR REPLACE FUNCTION public.fn_protect_owner_accounts_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_allow_opening TEXT := COALESCE(current_setting('app.allow_opening_balance_rpc', true), '');
  v_has_movements BOOLEAN;
BEGIN
  IF NEW.opening_balance IS DISTINCT FROM OLD.opening_balance AND v_allow_opening <> 'true' THEN
    RAISE EXCEPTION 'Modificación directa de opening_balance prohibida. Use correct_owner_account_opening_balance().'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF NEW.account_code IS DISTINCT FROM OLD.account_code THEN
    SELECT EXISTS (
      SELECT 1 FROM public.cash_ledger cl
      WHERE cl.owner_account_id = OLD.id
    ) INTO v_has_movements;

    IF v_has_movements THEN
      RAISE EXCEPTION 'No se puede cambiar la moneda de una cuenta que ya tiene movimientos en cash_ledger (CU-018).'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_owner_accounts_mutation ON public.owner_accounts;
CREATE TRIGGER trg_protect_owner_accounts_mutation
  BEFORE UPDATE ON public.owner_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_protect_owner_accounts_mutation();

-- Triggers de auditoría automática en todas las nuevas tablas
DROP TRIGGER IF EXISTS trg_audit_client_operations ON public.client_operations;
CREATE TRIGGER trg_audit_client_operations
  AFTER INSERT OR UPDATE OR DELETE ON public.client_operations
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_operation_payments ON public.operation_payments;
CREATE TRIGGER trg_audit_operation_payments
  AFTER INSERT OR UPDATE OR DELETE ON public.operation_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_operation_disbursements ON public.operation_disbursements;
CREATE TRIGGER trg_audit_operation_disbursements
  AFTER INSERT OR UPDATE OR DELETE ON public.operation_disbursements
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_payment_allocations ON public.payment_allocations;
CREATE TRIGGER trg_audit_payment_allocations
  AFTER INSERT OR UPDATE OR DELETE ON public.payment_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_disbursement_executions ON public.disbursement_executions;
CREATE TRIGGER trg_audit_disbursement_executions
  AFTER INSERT OR UPDATE OR DELETE ON public.disbursement_executions
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_financial_revisions ON public.financial_revisions;
CREATE TRIGGER trg_audit_financial_revisions
  AFTER INSERT OR UPDATE OR DELETE ON public.financial_revisions
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_owner_account_opening_history ON public.owner_account_opening_history;
CREATE TRIGGER trg_audit_owner_account_opening_history
  AFTER INSERT OR UPDATE OR DELETE ON public.owner_account_opening_history
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

-- ============================================================================
-- 5. POLÍTICAS RLS EN NUEVAS TABLAS
-- ============================================================================

DROP POLICY IF EXISTS "client_operations_select_by_role" ON public.client_operations;
CREATE POLICY "client_operations_select_by_role"
  ON public.client_operations FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (
      public.current_user_role() = 'operador_bs'
      AND EXISTS (
        SELECT 1 FROM public.operation_disbursements od
        WHERE od.operation_id = client_operations.id
          AND od.dest_currency = 'VES'
      )
    )
  );

DROP POLICY IF EXISTS "operation_payments_select_by_role" ON public.operation_payments;
CREATE POLICY "operation_payments_select_by_role"
  ON public.operation_payments FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (
      public.current_user_role() = 'operador_bs'
      AND EXISTS (
        SELECT 1 FROM public.operation_disbursements od
        WHERE od.operation_id = operation_payments.operation_id
          AND od.dest_currency = 'VES'
      )
    )
  );

DROP POLICY IF EXISTS "operation_disbursements_select_by_role" ON public.operation_disbursements;
CREATE POLICY "operation_disbursements_select_by_role"
  ON public.operation_disbursements FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (public.current_user_role() = 'operador_bs' AND dest_currency = 'VES')
  );

DROP POLICY IF EXISTS "payment_allocations_select_by_role" ON public.payment_allocations;
CREATE POLICY "payment_allocations_select_by_role"
  ON public.payment_allocations FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (
      public.current_user_role() = 'operador_bs'
      AND EXISTS (
        SELECT 1 FROM public.operation_disbursements od
        WHERE od.id = payment_allocations.disbursement_id
          AND od.dest_currency = 'VES'
      )
    )
  );

DROP POLICY IF EXISTS "disbursement_executions_select_by_role" ON public.disbursement_executions;
CREATE POLICY "disbursement_executions_select_by_role"
  ON public.disbursement_executions FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (public.current_user_role() = 'operador_bs' AND delivered_currency = 'VES')
  );

-- ============================================================================
-- 6. FUNCIONES AUXILIARES DE CÁLCULO, SALDO Y ESTADO
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_get_owner_account_balance_locked(p_owner_account_id UUID)
RETURNS NUMERIC(24, 8)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_opening NUMERIC(24, 8);
  v_net_ledger NUMERIC(24, 8);
BEGIN
  SELECT oa.opening_balance INTO v_opening
  FROM public.owner_accounts oa
  WHERE oa.id = p_owner_account_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta con dueño % no encontrada.', p_owner_account_id
      USING ERRCODE = 'no_data_found';
  END IF;

  SELECT COALESCE(SUM(
    CASE
      WHEN cl.entry_type = 'INGRESO' THEN cl.amount
      WHEN cl.entry_type = 'EGRESO' THEN -cl.amount
      ELSE 0
    END
  ), 0)
  INTO v_net_ledger
  FROM public.cash_ledger cl
  WHERE cl.owner_account_id = p_owner_account_id
    AND cl.deleted_at IS NULL;

  RETURN ROUND(v_opening + v_net_ledger, 8);
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_recompute_disbursement_and_operation_status(
  p_disbursement_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_op_id UUID;
  v_requested NUMERIC(24, 8);
  v_delivered NUMERIC(24, 8);
  v_current_status TEXT;
  v_total_disb INTEGER;
  v_completed_disb INTEGER;
  v_partial_disb INTEGER;
BEGIN
  SELECT operation_id, requested_amount_dest, status
  INTO v_op_id, v_requested, v_current_status
  FROM public.operation_disbursements
  WHERE id = p_disbursement_id
  FOR UPDATE;

  IF NOT FOUND OR v_current_status = 'CANCELLED' THEN
    RETURN;
  END IF;

  SELECT COALESCE(SUM(de.delivered_amount), 0)
  INTO v_delivered
  FROM public.disbursement_executions de
  WHERE de.disbursement_id = p_disbursement_id
    AND de.status = 'ACTIVE';

  UPDATE public.operation_disbursements
  SET
    status = CASE
      WHEN v_delivered >= v_requested THEN 'COMPLETED'
      WHEN v_delivered > 0 THEN 'PARTIAL'
      ELSE 'PENDING'
    END,
    completed_at = CASE
      WHEN v_delivered >= v_requested THEN COALESCE(completed_at, NOW())
      ELSE NULL
    END
  WHERE id = p_disbursement_id;

  SELECT
    COUNT(*) FILTER (WHERE status <> 'CANCELLED'),
    COUNT(*) FILTER (WHERE status = 'COMPLETED'),
    COUNT(*) FILTER (WHERE status = 'PARTIAL')
  INTO v_total_disb, v_completed_disb, v_partial_disb
  FROM public.operation_disbursements
  WHERE operation_id = v_op_id;

  UPDATE public.client_operations
  SET
    status = CASE
      WHEN v_total_disb > 0 AND v_completed_disb = v_total_disb THEN 'COMPLETED'
      WHEN v_completed_disb > 0 OR v_partial_disb > 0 THEN 'PARTIAL'
      ELSE 'OPEN'
    END,
    updated_at = NOW()
  WHERE id = v_op_id
    AND status <> 'CANCELLED';
END;
$$;

-- ============================================================================
-- 7. MOTOR DE RPCs TRANSACCIONALES DEL NUEVO NÚCLEO
-- ============================================================================

-- 7.1 Crear operación multipago / multisalida atómica
CREATE OR REPLACE FUNCTION public.create_client_operation(
  p_operation_date DATE,
  p_client_name TEXT,
  p_notes TEXT,
  p_payments JSONB,
  p_disbursements JSONB,
  p_allocations JSONB DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing_op_id UUID;
  v_op_id UUID;
  v_op_code TEXT;
  v_cutoff_period DATE;
  v_pay JSONB;
  v_disb JSONB;
  v_alloc JSONB;
  v_pay_ids UUID[] := ARRAY[]::UUID[];
  v_disb_ids UUID[] := ARRAY[]::UUID[];
  v_pay_id UUID;
  v_disb_id UUID;
  v_ledger_id UUID;
  v_rate NUMERIC(24, 10);
  v_usdt_eq NUMERIC(24, 8);
  v_amount NUMERIC(24, 8);
  v_currency TEXT;
  v_owner_id UUID;
  v_owner_code TEXT;
  v_verif_status TEXT;
  v_dest_currency TEXT;
  v_req_amount NUMERIC(24, 8);
  v_comm_mode TEXT;
  v_comm_rate NUMERIC(24, 10);
  v_comm_usdt_rate NUMERIC(24, 10);
  v_comm_usdt_val NUMERIC(24, 8);
  v_pay_idx INTEGER;
  v_disb_idx INTEGER;
  v_alloc_amt NUMERIC(24, 8);
  v_total_pay_usdt NUMERIC(24, 8) := 0;
  v_total_disb_usdt NUMERIC(24, 8) := 0;
  v_share_amt NUMERIC(24, 8);
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para crear operaciones.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT id INTO v_existing_op_id
    FROM public.client_operations
    WHERE idempotency_key = p_idempotency_key;

    IF v_existing_op_id IS NOT NULL THEN
      RETURN jsonb_build_object(
        'operation_id', v_existing_op_id,
        'idempotent_replay', TRUE
      );
    END IF;
  END IF;

  IF p_payments IS NULL OR jsonb_array_length(p_payments) = 0 THEN
    RAISE EXCEPTION 'Debe registrar al menos un pago recibido.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_disbursements IS NULL OR jsonb_array_length(p_disbursements) = 0 THEN
    RAISE EXCEPTION 'Debe registrar al menos una salida solicitada.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_cutoff_period := DATE_TRUNC('month', COALESCE(p_operation_date, CURRENT_DATE))::DATE;
  v_op_code := 'OP-' || TO_CHAR(COALESCE(p_operation_date, CURRENT_DATE), 'YYYYMMDD') || '-' || UPPER(SUBSTRING(gen_random_uuid()::TEXT, 1, 6));

  INSERT INTO public.client_operations (
    operation_code, operation_date, cutoff_period, client_name, notes, idempotency_key, created_by
  ) VALUES (
    v_op_code, COALESCE(p_operation_date, CURRENT_DATE), v_cutoff_period,
    NULLIF(BTRIM(p_client_name), ''), NULLIF(BTRIM(p_notes), ''), p_idempotency_key, auth.uid()
  )
  RETURNING id INTO v_op_id;

  -- Insertar pagos
  FOR v_pay IN SELECT * FROM jsonb_array_elements(p_payments)
  LOOP
    v_currency := UPPER(BTRIM(v_pay->>'currency_code'));
    v_amount := (v_pay->>'amount_received')::NUMERIC(24, 8);
    v_owner_id := NULLIF(BTRIM(v_pay->>'owner_account_id'), '')::UUID;

    IF v_amount IS NULL OR v_amount <= 0 THEN
      RAISE EXCEPTION 'Monto recibido debe ser mayor que cero.' USING ERRCODE = 'check_violation';
    END IF;

    IF v_owner_id IS NOT NULL THEN
      SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = v_owner_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Cuenta receptora % no existe.', v_owner_id USING ERRCODE = 'no_data_found';
      END IF;
      IF v_owner_code <> v_currency THEN
        RAISE EXCEPTION 'La cuenta receptora pertenece a % y no coincide con %.', v_owner_code, v_currency
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

    v_rate := COALESCE(
      NULLIF((v_pay->>'accounting_usdt_rate')::NUMERIC(24, 10), 0),
      public.get_effective_usdt_rate(v_currency, COALESCE((v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE))
    );
    v_usdt_eq := ROUND(v_amount / v_rate, 8);

    v_verif_status := CASE
      WHEN COALESCE((v_pay->>'is_credit_receivable')::BOOLEAN, FALSE) THEN 'CREDIT_RECEIVABLE'
      WHEN COALESCE(v_pay->>'verification_status', '') IN ('CONFIRMED', 'PENDING_VERIFICATION', 'CREDIT_RECEIVABLE')
        AND v_role IN ('admin', 'operador_control') THEN v_pay->>'verification_status'
      ELSE 'PENDING_VERIFICATION'
    END;

    INSERT INTO public.operation_payments (
      operation_id, currency_code, owner_account_id, amount_received,
      payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
      rate_source, verification_status,
      verified_by, verified_at,
      voucher_reference, notes, created_by
    ) VALUES (
      v_op_id, v_currency, v_owner_id, v_amount,
      COALESCE((v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE),
      COALESCE((v_pay->>'voucher_date')::DATE, (v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE),
      v_rate, v_usdt_eq,
      'FROZEN_EFFECTIVE', v_verif_status,
      CASE WHEN v_verif_status = 'CONFIRMED' THEN auth.uid() ELSE NULL END,
      CASE WHEN v_verif_status = 'CONFIRMED' THEN NOW() ELSE NULL END,
      NULLIF(BTRIM(v_pay->>'voucher_reference'), ''),
      NULLIF(BTRIM(v_pay->>'notes'), ''),
      auth.uid()
    )
    RETURNING id INTO v_pay_id;

    -- Asiento en cash_ledger solo si no es CREDIT_RECEIVABLE
    IF v_verif_status <> 'CREDIT_RECEIVABLE' THEN
      INSERT INTO public.cash_ledger (
        operation_date, cutoff_period, voucher_date, processed_date,
        entered_at, entered_by, account_code, owner_account_id,
        entry_type, category, amount, notes, created_by,
        frozen_usdt_rate, frozen_usdt_amount, entry_status,
        operation_id, payment_id
      ) VALUES (
        COALESCE((v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE),
        v_cutoff_period,
        COALESCE((v_pay->>'voucher_date')::DATE, p_operation_date, CURRENT_DATE),
        CURRENT_DATE,
        NOW(), auth.uid(), v_currency, v_owner_id,
        'INGRESO', 'ORDEN_CLIENTE', v_amount,
        COALESCE(NULLIF(BTRIM(v_pay->>'voucher_reference'), ''), v_op_code),
        auth.uid(), v_rate, v_usdt_eq, 'ACTIVE',
        v_op_id, v_pay_id
      )
      RETURNING id INTO v_ledger_id;

      UPDATE public.operation_payments
      SET cash_ledger_entry_id = v_ledger_id
      WHERE id = v_pay_id;
    END IF;

    v_pay_ids := array_append(v_pay_ids, v_pay_id);
    v_total_pay_usdt := v_total_pay_usdt + v_usdt_eq;
  END LOOP;

  -- Insertar salidas
  FOR v_disb IN SELECT * FROM jsonb_array_elements(p_disbursements)
  LOOP
    v_dest_currency := UPPER(BTRIM(v_disb->>'dest_currency'));
    v_req_amount := (v_disb->>'requested_amount_dest')::NUMERIC(24, 8);
    v_comm_mode := COALESCE(NULLIF(BTRIM(v_disb->>'commercial_quote_mode'), ''), 'DIRECT_AMOUNT');
    v_comm_rate := COALESCE((v_disb->>'commercial_rate')::NUMERIC(24, 10), 1);

    IF v_req_amount IS NULL OR v_req_amount <= 0 THEN
      RAISE EXCEPTION 'El monto solicitado de salida debe ser mayor que cero.' USING ERRCODE = 'check_violation';
    END IF;

    v_comm_usdt_rate := public.get_effective_usdt_rate(v_dest_currency, COALESCE(p_operation_date, CURRENT_DATE));
    v_comm_usdt_val := ROUND(v_req_amount / v_comm_usdt_rate, 8);

    INSERT INTO public.operation_disbursements (
      operation_id, dest_country, dest_currency, delivery_method,
      beneficiary_info, requested_amount_dest, commercial_quote_mode,
      commercial_rate, commercial_usdt_rate, commercial_usdt_value,
      delivery_fee_amount, delivery_fee_currency, notes, created_by
    ) VALUES (
      v_op_id,
      COALESCE(NULLIF(BTRIM(v_disb->>'dest_country'), ''), v_dest_currency),
      v_dest_currency,
      COALESCE(NULLIF(BTRIM(v_disb->>'delivery_method'), ''), 'TRANSFERENCIA'),
      COALESCE(v_disb->'beneficiary_info', '{}'::jsonb),
      v_req_amount, v_comm_mode, v_comm_rate, v_comm_usdt_rate, v_comm_usdt_val,
      COALESCE((v_disb->>'delivery_fee_amount')::NUMERIC(24, 8), 0),
      NULLIF(BTRIM(v_disb->>'delivery_fee_currency'), ''),
      NULLIF(BTRIM(v_disb->>'notes'), ''),
      auth.uid()
    )
    RETURNING id INTO v_disb_id;

    v_disb_ids := array_append(v_disb_ids, v_disb_id);
    v_total_disb_usdt := v_total_disb_usdt + v_comm_usdt_val;
  END LOOP;

  -- Asignaciones explícitas o automáticas cuando hay 1 pago
  IF p_allocations IS NOT NULL AND jsonb_array_length(p_allocations) > 0 THEN
    FOR v_alloc IN SELECT * FROM jsonb_array_elements(p_allocations)
    LOOP
      v_pay_idx := COALESCE((v_alloc->>'payment_index')::INTEGER, 0) + 1;
      v_disb_idx := COALESCE((v_alloc->>'disbursement_index')::INTEGER, 0) + 1;
      v_alloc_amt := (v_alloc->>'allocated_amount_payment_currency')::NUMERIC(24, 8);

      IF v_pay_idx < 1 OR v_pay_idx > array_length(v_pay_ids, 1)
         OR v_disb_idx < 1 OR v_disb_idx > array_length(v_disb_ids, 1) THEN
        RAISE EXCEPTION 'Índice de asignación inválido.' USING ERRCODE = 'check_violation';
      END IF;

      PERFORM public.allocate_payment_to_disbursement(
        v_pay_ids[v_pay_idx],
        v_disb_ids[v_disb_idx],
        v_alloc_amt
      );
    END LOOP;
  ELSIF array_length(v_pay_ids, 1) = 1 THEN
    -- Caso simple: 1 pago financia automáticamente todas las salidas proporcionalmente o el 100% si es 1 salida
    SELECT amount_received INTO v_amount FROM public.operation_payments WHERE id = v_pay_ids[1];
    IF array_length(v_disb_ids, 1) = 1 THEN
      PERFORM public.allocate_payment_to_disbursement(v_pay_ids[1], v_disb_ids[1], v_amount);
    ELSE
      DECLARE
        v_remaining NUMERIC(24, 8) := v_amount;
        v_i INTEGER;
      BEGIN
        FOR v_i IN 1 .. array_length(v_disb_ids, 1)
        LOOP
          IF v_i = array_length(v_disb_ids, 1) THEN
            v_share_amt := v_remaining;
          ELSE
            SELECT commercial_usdt_value INTO v_comm_usdt_val FROM public.operation_disbursements WHERE id = v_disb_ids[v_i];
            v_share_amt := CASE
              WHEN v_total_disb_usdt > 0 THEN ROUND(v_amount * (v_comm_usdt_val / v_total_disb_usdt), 8)
              ELSE ROUND(v_amount / array_length(v_disb_ids, 1), 8)
            END;
            v_share_amt := LEAST(v_share_amt, v_remaining);
          END IF;
          IF v_share_amt > 0 THEN
            PERFORM public.allocate_payment_to_disbursement(v_pay_ids[1], v_disb_ids[v_i], v_share_amt);
            v_remaining := v_remaining - v_share_amt;
          END IF;
        END LOOP;
      END;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'operation_id', v_op_id,
    'operation_code', v_op_code,
    'payment_ids', to_jsonb(v_pay_ids),
    'disbursement_ids', to_jsonb(v_disb_ids),
    'idempotent_replay', FALSE
  );
END;
$$;

-- 7.2 Agregar un pago adicional a una operación existente
CREATE OR REPLACE FUNCTION public.add_operation_payment(
  p_operation_id UUID,
  p_currency_code TEXT,
  p_owner_account_id UUID,
  p_amount_received NUMERIC(24, 8),
  p_payment_date DATE DEFAULT CURRENT_DATE,
  p_voucher_date DATE DEFAULT CURRENT_DATE,
  p_voucher_reference TEXT DEFAULT NULL,
  p_is_credit_receivable BOOLEAN DEFAULT FALSE,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS public.operation_payments
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing public.operation_payments%ROWTYPE;
  v_op public.client_operations%ROWTYPE;
  v_owner_code TEXT;
  v_rate NUMERIC(24, 10);
  v_usdt_eq NUMERIC(24, 8);
  v_verif_status TEXT;
  v_pay public.operation_payments%ROWTYPE;
  v_ledger_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para registrar pagos.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT * INTO v_existing FROM public.operation_payments WHERE idempotency_key = p_idempotency_key;
    IF FOUND THEN RETURN v_existing; END IF;
  END IF;

  SELECT * INTO v_op FROM public.client_operations WHERE id = p_operation_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Operación % no encontrada.', p_operation_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_op.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'No se pueden agregar pagos a una operación cancelada.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount_received IS NULL OR p_amount_received <= 0 THEN
    RAISE EXCEPTION 'El monto recibido debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_owner_account_id;
    IF NOT FOUND OR v_owner_code <> UPPER(BTRIM(p_currency_code)) THEN
      RAISE EXCEPTION 'Cuenta receptora inválida o moneda incompatible.' USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_rate := public.get_effective_usdt_rate(UPPER(BTRIM(p_currency_code)), COALESCE(p_payment_date, CURRENT_DATE));
  v_usdt_eq := ROUND(p_amount_received / v_rate, 8);
  v_verif_status := CASE WHEN p_is_credit_receivable THEN 'CREDIT_RECEIVABLE' ELSE 'PENDING_VERIFICATION' END;

  INSERT INTO public.operation_payments (
    operation_id, currency_code, owner_account_id, amount_received,
    payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
    rate_source, verification_status, voucher_reference, idempotency_key, created_by
  ) VALUES (
    p_operation_id, UPPER(BTRIM(p_currency_code)), p_owner_account_id, p_amount_received,
    COALESCE(p_payment_date, CURRENT_DATE), COALESCE(p_voucher_date, p_payment_date, CURRENT_DATE),
    v_rate, v_usdt_eq, 'FROZEN_EFFECTIVE', v_verif_status,
    NULLIF(BTRIM(p_voucher_reference), ''), p_idempotency_key, auth.uid()
  )
  RETURNING * INTO v_pay;

  IF v_verif_status <> 'CREDIT_RECEIVABLE' THEN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, voucher_date, processed_date,
      entered_at, entered_by, account_code, owner_account_id,
      entry_type, category, amount, notes, created_by,
      frozen_usdt_rate, frozen_usdt_amount, entry_status,
      operation_id, payment_id
    ) VALUES (
      COALESCE(p_payment_date, CURRENT_DATE),
      DATE_TRUNC('month', COALESCE(p_payment_date, CURRENT_DATE))::DATE,
      COALESCE(p_voucher_date, p_payment_date, CURRENT_DATE),
      CURRENT_DATE, NOW(), auth.uid(),
      UPPER(BTRIM(p_currency_code)), p_owner_account_id,
      'INGRESO', 'ORDEN_CLIENTE', p_amount_received,
      COALESCE(NULLIF(BTRIM(p_voucher_reference), ''), v_op.operation_code),
      auth.uid(), v_rate, v_usdt_eq, 'ACTIVE',
      p_operation_id, v_pay.id
    )
    RETURNING id INTO v_ledger_id;

    UPDATE public.operation_payments
    SET cash_ledger_entry_id = v_ledger_id
    WHERE id = v_pay.id
    RETURNING * INTO v_pay;
  END IF;

  RETURN v_pay;
END;
$$;

-- 7.3 Confirmación bancaria (check ✅) por Control o Admin
CREATE OR REPLACE FUNCTION public.confirm_operation_payment(
  p_payment_id UUID,
  p_notes TEXT DEFAULT NULL
)
RETURNS public.operation_payments
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_pay public.operation_payments%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden confirmar pagos en banco (✅).'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_pay FROM public.operation_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pago % no encontrado.', p_payment_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_pay.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'No se puede confirmar un pago reversado.' USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', COALESCE(NULLIF(BTRIM(p_notes), ''), 'Confirmación bancaria ✅'), true);

  UPDATE public.operation_payments
  SET
    verification_status = 'CONFIRMED',
    verified_by = auth.uid(),
    verified_at = NOW(),
    notes = COALESCE(NULLIF(BTRIM(p_notes), ''), notes)
  WHERE id = p_payment_id
  RETURNING * INTO v_pay;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_pay;
END;
$$;

-- 7.4 Agregar una salida adicional a una operación existente
CREATE OR REPLACE FUNCTION public.add_operation_disbursement(
  p_operation_id UUID,
  p_dest_country TEXT,
  p_dest_currency TEXT,
  p_delivery_method TEXT,
  p_beneficiary_info JSONB,
  p_requested_amount_dest NUMERIC(24, 8),
  p_commercial_quote_mode TEXT DEFAULT 'DIRECT_AMOUNT',
  p_commercial_rate NUMERIC(24, 10) DEFAULT 1,
  p_delivery_fee_amount NUMERIC(24, 8) DEFAULT 0,
  p_delivery_fee_currency TEXT DEFAULT NULL
)
RETURNS public.operation_disbursements
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_op public.client_operations%ROWTYPE;
  v_comm_usdt_rate NUMERIC(24, 10);
  v_comm_usdt_val NUMERIC(24, 8);
  v_disb public.operation_disbursements%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para agregar salidas.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_op FROM public.client_operations WHERE id = p_operation_id FOR UPDATE;
  IF NOT FOUND OR v_op.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Operación no encontrada o cancelada.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_requested_amount_dest IS NULL OR p_requested_amount_dest <= 0 THEN
    RAISE EXCEPTION 'El monto solicitado debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  v_comm_usdt_rate := public.get_effective_usdt_rate(UPPER(BTRIM(p_dest_currency)), v_op.operation_date);
  v_comm_usdt_val := ROUND(p_requested_amount_dest / v_comm_usdt_rate, 8);

  INSERT INTO public.operation_disbursements (
    operation_id, dest_country, dest_currency, delivery_method,
    beneficiary_info, requested_amount_dest, commercial_quote_mode,
    commercial_rate, commercial_usdt_rate, commercial_usdt_value,
    delivery_fee_amount, delivery_fee_currency, created_by
  ) VALUES (
    p_operation_id,
    COALESCE(NULLIF(BTRIM(p_dest_country), ''), UPPER(BTRIM(p_dest_currency))),
    UPPER(BTRIM(p_dest_currency)),
    COALESCE(NULLIF(BTRIM(p_delivery_method), ''), 'TRANSFERENCIA'),
    COALESCE(p_beneficiary_info, '{}'::jsonb),
    p_requested_amount_dest,
    COALESCE(NULLIF(BTRIM(p_commercial_quote_mode), ''), 'DIRECT_AMOUNT'),
    COALESCE(p_commercial_rate, 1),
    v_comm_usdt_rate, v_comm_usdt_val,
    COALESCE(p_delivery_fee_amount, 0),
    NULLIF(BTRIM(p_delivery_fee_currency), ''),
    auth.uid()
  )
  RETURNING * INTO v_disb;

  RETURN v_disb;
END;
$$;

-- 7.5 Asignación M:N de pago hacia salida con bloqueo FOR UPDATE (CU-005, CU-006)
CREATE OR REPLACE FUNCTION public.allocate_payment_to_disbursement(
  p_payment_id UUID,
  p_disbursement_id UUID,
  p_allocated_amount_payment_currency NUMERIC(24, 8)
)
RETURNS public.payment_allocations
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_pay public.operation_payments%ROWTYPE;
  v_disb public.operation_disbursements%ROWTYPE;
  v_already_allocated NUMERIC(24, 8);
  v_available NUMERIC(24, 8);
  v_alloc_usdt NUMERIC(24, 8);
  v_alloc public.payment_allocations%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para asignar pagos.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_allocated_amount_payment_currency IS NULL OR p_allocated_amount_payment_currency <= 0 THEN
    RAISE EXCEPTION 'El monto a asignar debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  -- Orden canónico de bloqueo: payment_id, luego disbursement_id
  SELECT * INTO v_pay FROM public.operation_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND OR v_pay.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Pago % no existe o no está activo.', p_payment_id USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_disb FROM public.operation_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND OR v_disb.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Salida % no existe o está cancelada.', p_disbursement_id USING ERRCODE = 'check_violation';
  END IF;

  SELECT COALESCE(SUM(pa.allocated_amount_payment_currency), 0)
  INTO v_already_allocated
  FROM public.payment_allocations pa
  WHERE pa.payment_id = p_payment_id
    AND pa.status = 'ACTIVE';

  v_available := ROUND(v_pay.amount_received - v_already_allocated, 8);
  IF p_allocated_amount_payment_currency > v_available THEN
    RAISE EXCEPTION 'Sobre-asignación bloqueada (CU-006): solicitado %, disponible % en el pago %.',
      p_allocated_amount_payment_currency, v_available, p_payment_id
      USING ERRCODE = 'check_violation';
  END IF;

  v_alloc_usdt := ROUND(p_allocated_amount_payment_currency / v_pay.accounting_usdt_rate, 8);

  INSERT INTO public.payment_allocations (
    payment_id, disbursement_id, allocated_amount_payment_currency,
    frozen_accounting_rate, allocated_usdt_equivalent, status, created_by
  ) VALUES (
    p_payment_id, p_disbursement_id, p_allocated_amount_payment_currency,
    v_pay.accounting_usdt_rate, v_alloc_usdt, 'ACTIVE', auth.uid()
  )
  RETURNING * INTO v_alloc;

  RETURN v_alloc;
END;
$$;

-- 7.6 Ejecutar salida física (soporta USDT -> COP/VES/..., check ✅, sobregiro CU-008, idempotencia CU-019)
CREATE OR REPLACE FUNCTION public.execute_disbursement(
  p_disbursement_id UUID,
  p_paid_from_currency TEXT,
  p_paid_from_owner_account_id UUID,
  p_debited_amount NUMERIC(24, 8),
  p_delivered_amount NUMERIC(24, 8),
  p_execution_date DATE DEFAULT CURRENT_DATE,
  p_bank_or_blockchain_ref TEXT DEFAULT NULL,
  p_fee_amount NUMERIC(24, 8) DEFAULT 0,
  p_fee_currency TEXT DEFAULT NULL,
  p_override_unverified BOOLEAN DEFAULT FALSE,
  p_override_reason TEXT DEFAULT NULL,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS public.disbursement_executions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing public.disbursement_executions%ROWTYPE;
  v_disb public.operation_disbursements%ROWTYPE;
  v_paid_curr TEXT := UPPER(BTRIM(p_paid_from_currency));
  v_owner_code TEXT;
  v_already_delivered NUMERIC(24, 8);
  v_pending_deliver NUMERIC(24, 8);
  v_unverified_count INTEGER;
  v_balance_before NUMERIC(24, 8);
  v_total_debit_same_curr NUMERIC(24, 8);
  v_debit_rate NUMERIC(24, 10);
  v_debit_usdt NUMERIC(24, 8);
  v_eff_rate NUMERIC(24, 10);
  v_fee_curr TEXT;
  v_fee_rate NUMERIC(24, 10);
  v_fee_usdt NUMERIC(24, 8) := 0;
  v_cutoff_period DATE;
  v_ledger_id UUID;
  v_fee_ledger_id UUID;
  v_exec public.disbursement_executions%ROWTYPE;
  v_category TEXT;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'operador_bs') THEN
    RAISE EXCEPTION 'Permiso denegado para ejecutar salidas.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT * INTO v_existing FROM public.disbursement_executions WHERE idempotency_key = p_idempotency_key;
    IF FOUND THEN RETURN v_existing; END IF;
  END IF;

  IF p_debited_amount IS NULL OR p_debited_amount <= 0 OR p_delivered_amount IS NULL OR p_delivered_amount <= 0 THEN
    RAISE EXCEPTION 'Los montos debitado y entregado deben ser mayores que cero.' USING ERRCODE = 'check_violation';
  END IF;
  IF COALESCE(p_fee_amount, 0) < 0 THEN
    RAISE EXCEPTION 'La comisión no puede ser negativa.' USING ERRCODE = 'check_violation';
  END IF;

  -- Lock de salida
  SELECT * INTO v_disb FROM public.operation_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND OR v_disb.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Salida % no encontrada o cancelada.', p_disbursement_id USING ERRCODE = 'check_violation';
  END IF;

  IF v_role = 'operador_bs' AND v_disb.dest_currency <> 'VES' THEN
    RAISE EXCEPTION 'Operador Bs solo puede ejecutar salidas en VES.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Verificar saldo pendiente de entrega
  SELECT COALESCE(SUM(de.delivered_amount), 0)
  INTO v_already_delivered
  FROM public.disbursement_executions de
  WHERE de.disbursement_id = p_disbursement_id AND de.status = 'ACTIVE';

  v_pending_deliver := ROUND(v_disb.requested_amount_dest - v_already_delivered, 8);
  IF p_delivered_amount > v_pending_deliver THEN
    RAISE EXCEPTION 'El monto a entregar (%) excede el saldo pendiente de la salida (%).',
      p_delivered_amount, v_pending_deliver
      USING ERRCODE = 'check_violation';
  END IF;

  -- Verificar confirmación bancaria (✅) de los pagos asignados
  SELECT COUNT(*)
  INTO v_unverified_count
  FROM public.payment_allocations pa
  JOIN public.operation_payments op ON op.id = pa.payment_id
  WHERE pa.disbursement_id = p_disbursement_id
    AND pa.status = 'ACTIVE'
    AND op.status = 'ACTIVE'
    AND op.verification_status = 'PENDING_VERIFICATION';

  IF v_unverified_count > 0 THEN
    IF NOT p_override_unverified THEN
      RAISE EXCEPTION 'Bloqueo ✅ (CU-023): existen % pago(s) asignado(s) en PENDING_VERIFICATION.', v_unverified_count
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_role NOT IN ('admin', 'operador_control') THEN
      RAISE EXCEPTION 'Solo admin u operador_control pueden autorizar pagos sin verificación ✅.'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NULLIF(BTRIM(p_override_reason), '') IS NULL THEN
      RAISE EXCEPTION 'El motivo de override de verificación bancaria es obligatorio.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- Validar cuenta pagadora y política de sobregiro (CU-008)
  IF p_paid_from_owner_account_id IS NOT NULL THEN
    v_balance_before := public.fn_get_owner_account_balance_locked(p_paid_from_owner_account_id);
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_paid_from_owner_account_id;
    IF v_owner_code <> v_paid_curr THEN
      RAISE EXCEPTION 'La cuenta pagadora pertenece a % y no coincide con %.', v_owner_code, v_paid_curr
        USING ERRCODE = 'check_violation';
    END IF;

    v_fee_curr := COALESCE(NULLIF(UPPER(BTRIM(p_fee_currency)), ''), v_paid_curr);
    v_total_debit_same_curr := p_debited_amount + CASE WHEN v_fee_curr = v_paid_curr THEN COALESCE(p_fee_amount, 0) ELSE 0 END;

    IF (v_balance_before - v_total_debit_same_curr) < 0 THEN
      IF NOT p_allow_overdraft THEN
        RAISE EXCEPTION 'Sobregiro bloqueado (CU-008): saldo disponible %, débito requerido %.',
          v_balance_before, v_total_debit_same_curr
          USING ERRCODE = 'check_violation';
      END IF;
      IF v_role NOT IN ('admin', 'operador_control') THEN
        RAISE EXCEPTION 'Solo admin u operador_control pueden autorizar sobregiro.'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NULLIF(BTRIM(p_overdraft_reason), '') IS NULL THEN
        RAISE EXCEPTION 'El motivo de sobregiro es obligatorio.'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  v_cutoff_period := DATE_TRUNC('month', COALESCE(p_execution_date, CURRENT_DATE))::DATE;
  v_debit_rate := public.get_effective_usdt_rate(v_paid_curr, COALESCE(p_execution_date, CURRENT_DATE));
  v_debit_usdt := ROUND(p_debited_amount / v_debit_rate, 8);
  v_eff_rate := ROUND(p_delivered_amount / v_debit_usdt, 10);

  IF COALESCE(p_fee_amount, 0) > 0 THEN
    v_fee_curr := COALESCE(NULLIF(UPPER(BTRIM(p_fee_currency)), ''), v_paid_curr);
    v_fee_rate := public.get_effective_usdt_rate(v_fee_curr, COALESCE(p_execution_date, CURRENT_DATE));
    v_fee_usdt := ROUND(p_fee_amount / v_fee_rate, 8);
  END IF;

  v_category := CASE WHEN v_disb.dest_currency = 'VES' THEN 'PAGO_VES' ELSE 'PAGO_PAIS' END;

  INSERT INTO public.disbursement_executions (
    disbursement_id, paid_from_currency, paid_from_owner_account_id,
    debited_amount, delivered_currency, delivered_amount,
    effective_rate, debited_usdt_equivalent,
    fee_amount, fee_currency, fee_usdt_equivalent,
    execution_date, bank_or_blockchain_ref, idempotency_key,
    status, override_unverified, override_reason, allow_overdraft, overdraft_reason,
    executed_by
  ) VALUES (
    p_disbursement_id, v_paid_curr, p_paid_from_owner_account_id,
    p_debited_amount, v_disb.dest_currency, p_delivered_amount,
    v_eff_rate, v_debit_usdt,
    COALESCE(p_fee_amount, 0), v_fee_curr, v_fee_usdt,
    COALESCE(p_execution_date, CURRENT_DATE), NULLIF(BTRIM(p_bank_or_blockchain_ref), ''),
    p_idempotency_key, 'ACTIVE',
    p_override_unverified, NULLIF(BTRIM(p_override_reason), ''),
    p_allow_overdraft, NULLIF(BTRIM(p_overdraft_reason), ''),
    auth.uid()
  )
  RETURNING * INTO v_exec;

  -- Asiento de débito físico exacto en la moneda realmente debitada (ej. USDT)
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, notes, created_by,
    frozen_usdt_rate, frozen_usdt_amount, entry_status,
    operation_id, execution_id
  ) VALUES (
    COALESCE(p_execution_date, CURRENT_DATE), v_cutoff_period,
    COALESCE(p_execution_date, CURRENT_DATE), CURRENT_DATE,
    NOW(), auth.uid(), v_paid_curr, p_paid_from_owner_account_id,
    'EGRESO', v_category, p_debited_amount,
    COALESCE(NULLIF(BTRIM(p_bank_or_blockchain_ref), ''), 'Ejecución ' || v_disb.dest_currency),
    auth.uid(), v_debit_rate, v_debit_usdt, 'ACTIVE',
    v_disb.operation_id, v_exec.id
  )
  RETURNING id INTO v_ledger_id;

  IF COALESCE(p_fee_amount, 0) > 0 THEN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, voucher_date, processed_date,
      entered_at, entered_by, account_code, owner_account_id,
      entry_type, category, amount, notes, created_by,
      frozen_usdt_rate, frozen_usdt_amount, entry_status,
      operation_id, execution_id
    ) VALUES (
      COALESCE(p_execution_date, CURRENT_DATE), v_cutoff_period,
      COALESCE(p_execution_date, CURRENT_DATE), CURRENT_DATE,
      NOW(), auth.uid(), v_fee_curr,
      CASE WHEN v_fee_curr = v_paid_curr THEN p_paid_from_owner_account_id ELSE NULL END,
      'EGRESO', 'GASTO_BANCARIO', p_fee_amount,
      'Comisión ejecución ' || COALESCE(NULLIF(BTRIM(p_bank_or_blockchain_ref), ''), v_exec.id::TEXT),
      auth.uid(), v_fee_rate, v_fee_usdt, 'ACTIVE',
      v_disb.operation_id, v_exec.id
    )
    RETURNING id INTO v_fee_ledger_id;
  END IF;

  UPDATE public.disbursement_executions
  SET cash_ledger_entry_id = v_ledger_id, fee_ledger_entry_id = v_fee_ledger_id
  WHERE id = v_exec.id
  RETURNING * INTO v_exec;

  PERFORM public.fn_recompute_disbursement_and_operation_status(p_disbursement_id);

  RETURN v_exec;
END;
$$;

-- 7.7 Registro unificado de salidas operativas (Operador Bs / Control / Admin)
CREATE OR REPLACE FUNCTION public.register_operating_outflow(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_currency_code TEXT,
  p_owner_account_id UUID,
  p_category TEXT,
  p_amount NUMERIC(24, 8),
  p_notes TEXT,
  p_employee_name TEXT DEFAULT NULL,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing_id UUID;
  v_curr TEXT := UPPER(BTRIM(p_currency_code));
  v_owner_code TEXT;
  v_bal NUMERIC(24, 8);
  v_rate NUMERIC(24, 10);
  v_usdt NUMERIC(24, 8);
  v_entry_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'operador_bs') THEN
    RAISE EXCEPTION 'Permiso denegado para registrar salidas operativas.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT id INTO v_existing_id FROM public.cash_ledger WHERE idempotency_key = p_idempotency_key;
    IF FOUND THEN RETURN v_existing_id; END IF;
  END IF;

  IF v_role = 'operador_bs' AND v_curr <> 'VES' THEN
    RAISE EXCEPTION 'Operador Bs solo puede registrar salidas operativas en VES.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_category NOT IN (
    'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS',
    'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO',
    'GASTO_BANCARIO', 'SALIDA_JEFE', 'SALIDA_CONTROL'
  ) THEN
    RAISE EXCEPTION 'Categoría operativa inválida: %.', p_category USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 OR NULLIF(BTRIM(p_notes), '') IS NULL THEN
    RAISE EXCEPTION 'Monto > 0 y comentario son obligatorios.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    v_bal := public.fn_get_owner_account_balance_locked(p_owner_account_id);
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_owner_account_id;
    IF v_owner_code <> v_curr THEN
      RAISE EXCEPTION 'Cuenta % no corresponde a moneda %.', p_owner_account_id, v_curr USING ERRCODE = 'check_violation';
    END IF;
    IF (v_bal - p_amount) < 0 THEN
      IF NOT p_allow_overdraft THEN
        RAISE EXCEPTION 'Sobregiro bloqueado (CU-008): saldo %, egreso %.', v_bal, p_amount USING ERRCODE = 'check_violation';
      END IF;
      IF v_role NOT IN ('admin', 'operador_control') OR NULLIF(BTRIM(p_overdraft_reason), '') IS NULL THEN
        RAISE EXCEPTION 'Sobregiro requiere rol Admin/Control y motivo obligatorio.' USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  END IF;

  v_rate := public.get_effective_usdt_rate(v_curr, COALESCE(p_operation_date, CURRENT_DATE));
  v_usdt := ROUND(p_amount / v_rate, 8);

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, notes, employee_name,
    idempotency_key, created_by, frozen_usdt_rate, frozen_usdt_amount, entry_status
  ) VALUES (
    COALESCE(p_operation_date, CURRENT_DATE),
    COALESCE(p_cutoff_period, DATE_TRUNC('month', CURRENT_DATE)::DATE),
    COALESCE(p_operation_date, CURRENT_DATE),
    CURRENT_DATE, NOW(), auth.uid(), v_curr, p_owner_account_id,
    'EGRESO', p_category, p_amount, BTRIM(p_notes), NULLIF(BTRIM(p_employee_name), ''),
    p_idempotency_key, auth.uid(), v_rate, v_usdt, 'ACTIVE'
  )
  RETURNING id INTO v_entry_id;

  RETURN v_entry_id;
END;
$$;

-- 7.8 Corrección integral de movimiento en cash_ledger (incluye salidas de Operador Bs — CU-011)
CREATE OR REPLACE FUNCTION public.correct_cash_ledger_entry_integral(
  p_entry_id UUID,
  p_new_amount NUMERIC(24, 8),
  p_new_category TEXT,
  p_new_owner_account_id UUID,
  p_new_employee_name TEXT,
  p_new_frozen_usdt_rate NUMERIC(24, 10),
  p_new_notes TEXT,
  p_reason TEXT,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.cash_ledger%ROWTYPE;
  v_rev_id UUID;
  v_reversal_id UUID;
  v_new_id UUID;
  v_new_rate NUMERIC(24, 10);
  v_new_usdt NUMERIC(24, 8);
  v_bal_after NUMERIC(24, 8);
  v_owner_code TEXT;
  v_cutoff_status TEXT;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir movimientos integralmente.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de corrección es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.cash_ledger WHERE id = p_entry_id FOR UPDATE;
  IF NOT FOUND OR v_old.entry_status <> 'ACTIVE' OR v_old.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Movimiento % no existe o no está activo.', p_entry_id USING ERRCODE = 'check_violation';
  END IF;

  IF p_new_amount IS NULL OR p_new_amount <= 0 THEN
    RAISE EXCEPTION 'El nuevo monto debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_new_owner_account_id IS NOT NULL THEN
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_new_owner_account_id;
    IF NOT FOUND OR v_owner_code <> v_old.account_code THEN
      RAISE EXCEPTION 'La cuenta con dueño destino no coincide con la moneda %.', v_old.account_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF v_old.cutoff_id IS NOT NULL THEN
    SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = v_old.cutoff_id;
  END IF;

  v_new_rate := COALESCE(NULLIF(p_new_frozen_usdt_rate, 0), v_old.frozen_usdt_rate,
    public.get_effective_usdt_rate(v_old.account_code, v_old.processed_date));
  v_new_usdt := ROUND(p_new_amount / v_new_rate, 8);

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    CASE WHEN v_cutoff_status = 'CERRADO' THEN 'CLOSED_CUTOFF_ADJUSTMENT' ELSE 'CASH_LEDGER_CORRECTION' END,
    'cash_ledger', p_entry_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  -- 1) Contra-asiento de reversión
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, usdt_pair_amount, order_id, notes,
    employee_name, created_by, frozen_usdt_rate, frozen_usdt_amount,
    entry_status, reverses_entry_id, revision_id,
    operation_id, payment_id, execution_id
  ) VALUES (
    CURRENT_DATE,
    CASE WHEN v_cutoff_status = 'CERRADO' THEN DATE_TRUNC('month', CURRENT_DATE)::DATE ELSE v_old.cutoff_period END,
    v_old.voucher_date, CURRENT_DATE,
    NOW(), auth.uid(), v_old.account_code, v_old.owner_account_id,
    CASE WHEN v_old.entry_type = 'INGRESO' THEN 'EGRESO' ELSE 'INGRESO' END,
    v_old.category, v_old.amount, v_old.usdt_pair_amount, v_old.order_id,
    'REVERSIÓN: ' || COALESCE(v_old.notes, ''),
    v_old.employee_name, auth.uid(), v_old.frozen_usdt_rate, v_old.frozen_usdt_amount,
    'REVERSAL_ENTRY', v_old.id, v_rev_id,
    v_old.operation_id, v_old.payment_id, v_old.execution_id
  )
  RETURNING id INTO v_reversal_id;

  -- 2) Nuevo asiento ACTIVE
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, usdt_pair_amount, order_id, notes,
    employee_name, created_by, frozen_usdt_rate, frozen_usdt_amount,
    entry_status, revision_id,
    operation_id, payment_id, execution_id
  ) VALUES (
    CASE WHEN v_cutoff_status = 'CERRADO' THEN CURRENT_DATE ELSE v_old.operation_date END,
    CASE WHEN v_cutoff_status = 'CERRADO' THEN DATE_TRUNC('month', CURRENT_DATE)::DATE ELSE v_old.cutoff_period END,
    v_old.voucher_date, CURRENT_DATE,
    NOW(), auth.uid(), v_old.account_code, p_new_owner_account_id,
    v_old.entry_type, COALESCE(NULLIF(BTRIM(p_new_category), ''), v_old.category),
    p_new_amount, v_old.usdt_pair_amount, v_old.order_id,
    COALESCE(NULLIF(BTRIM(p_new_notes), ''), v_old.notes),
    COALESCE(NULLIF(BTRIM(p_new_employee_name), ''), v_old.employee_name),
    auth.uid(), v_new_rate, v_new_usdt,
    'ACTIVE', v_rev_id,
    v_old.operation_id, v_old.payment_id, v_old.execution_id
  )
  RETURNING id INTO v_new_id;

  UPDATE public.cash_ledger
  SET entry_status = 'REVERSED', replaced_by_entry_id = v_new_id, revision_id = v_rev_id
  WHERE id = p_entry_id;

  -- Validar saldo no negativo de la cuenta afectada
  IF p_new_owner_account_id IS NOT NULL THEN
    v_bal_after := public.fn_get_owner_account_balance_locked(p_new_owner_account_id);
    IF v_bal_after < 0 AND NOT p_allow_overdraft THEN
      RAISE EXCEPTION 'La corrección dejaría la cuenta en negativo (%).', v_bal_after USING ERRCODE = 'check_violation';
    END IF;
    IF v_bal_after < 0 AND p_allow_overdraft AND NULLIF(BTRIM(p_overdraft_reason), '') IS NULL THEN
      RAISE EXCEPTION 'El motivo de sobregiro es obligatorio.' USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('new_entry_id', v_new_id, 'reversal_entry_id', v_reversal_id, 'amount', p_new_amount, 'frozen_usdt_rate', v_new_rate, 'frozen_usdt_amount', v_new_usdt)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new_id;
END;
$$;

-- 7.9 Reversión pura (anulación contable inmutable sin reemplazo)
CREATE OR REPLACE FUNCTION public.reverse_cash_ledger_entry_integral(
  p_entry_id UUID,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.cash_ledger%ROWTYPE;
  v_rev_id UUID;
  v_reversal_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden revertir movimientos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de reversión es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.cash_ledger WHERE id = p_entry_id FOR UPDATE;
  IF NOT FOUND OR v_old.entry_status <> 'ACTIVE' OR v_old.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Movimiento % no encontrado o ya reversado.', p_entry_id USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'CASH_LEDGER_REVERSAL', 'cash_ledger', p_entry_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, usdt_pair_amount, order_id, notes,
    employee_name, created_by, frozen_usdt_rate, frozen_usdt_amount,
    entry_status, reverses_entry_id, revision_id,
    operation_id, payment_id, execution_id
  ) VALUES (
    CURRENT_DATE, DATE_TRUNC('month', CURRENT_DATE)::DATE,
    v_old.voucher_date, CURRENT_DATE,
    NOW(), auth.uid(), v_old.account_code, v_old.owner_account_id,
    CASE WHEN v_old.entry_type = 'INGRESO' THEN 'EGRESO' ELSE 'INGRESO' END,
    v_old.category, v_old.amount, v_old.usdt_pair_amount, v_old.order_id,
    'ANULACIÓN: ' || BTRIM(p_reason),
    v_old.employee_name, auth.uid(), v_old.frozen_usdt_rate, v_old.frozen_usdt_amount,
    'REVERSAL_ENTRY', v_old.id, v_rev_id,
    v_old.operation_id, v_old.payment_id, v_old.execution_id
  )
  RETURNING id INTO v_reversal_id;

  UPDATE public.cash_ledger
  SET entry_status = 'REVERSED', revision_id = v_rev_id
  WHERE id = p_entry_id;

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('reversal_entry_id', v_reversal_id)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_reversal_id;
END;
$$;

-- 7.10 Corrección integral de un pago recibido (CU-007, CU-010)
CREATE OR REPLACE FUNCTION public.correct_operation_payment_integral(
  p_payment_id UUID,
  p_new_amount_received NUMERIC(24, 8),
  p_new_owner_account_id UUID,
  p_new_accounting_usdt_rate NUMERIC(24, 10),
  p_new_voucher_reference TEXT,
  p_new_notes TEXT,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old_pay public.operation_payments%ROWTYPE;
  v_total_allocated NUMERIC(24, 8);
  v_rev_id UUID;
  v_new_pay_id UUID;
  v_new_rate NUMERIC(24, 10);
  v_new_usdt NUMERIC(24, 8);
  v_new_ledger_id UUID;
  v_alloc RECORD;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir pagos integralmente.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de corrección es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old_pay FROM public.operation_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND OR v_old_pay.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Pago % no encontrado o ya reversado.', p_payment_id USING ERRCODE = 'check_violation';
  END IF;

  IF p_new_amount_received IS NULL OR p_new_amount_received <= 0 THEN
    RAISE EXCEPTION 'El nuevo monto debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT COALESCE(SUM(allocated_amount_payment_currency), 0)
  INTO v_total_allocated
  FROM public.payment_allocations
  WHERE payment_id = p_payment_id AND status = 'ACTIVE';

  IF p_new_amount_received < v_total_allocated THEN
    RAISE EXCEPTION 'El nuevo monto (%) es menor que lo ya asignado a salidas (%). Ajuste las asignaciones primero.',
      p_new_amount_received, v_total_allocated
      USING ERRCODE = 'check_violation';
  END IF;

  v_new_rate := COALESCE(NULLIF(p_new_accounting_usdt_rate, 0), v_old_pay.accounting_usdt_rate);
  v_new_usdt := ROUND(p_new_amount_received / v_new_rate, 8);

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'PAYMENT_CORRECTION', 'operation_payments', p_payment_id, BTRIM(p_reason), to_jsonb(v_old_pay), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  IF v_old_pay.cash_ledger_entry_id IS NOT NULL THEN
    v_new_ledger_id := public.correct_cash_ledger_entry_integral(
      v_old_pay.cash_ledger_entry_id,
      p_new_amount_received,
      'ORDEN_CLIENTE',
      p_new_owner_account_id,
      NULL,
      v_new_rate,
      COALESCE(NULLIF(BTRIM(p_new_voucher_reference), ''), v_old_pay.voucher_reference),
      BTRIM(p_reason),
      TRUE,
      BTRIM(p_reason)
    );
  END IF;

  INSERT INTO public.operation_payments (
    operation_id, currency_code, owner_account_id, amount_received,
    payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
    rate_source, verification_status, verified_by, verified_at,
    voucher_reference, notes, cash_ledger_entry_id, status,
    reverses_payment_id, revision_id, created_by
  ) VALUES (
    v_old_pay.operation_id, v_old_pay.currency_code, p_new_owner_account_id, p_new_amount_received,
    v_old_pay.payment_date, v_old_pay.voucher_date, v_new_rate, v_new_usdt,
    'MANUAL_CORRECTION', v_old_pay.verification_status, v_old_pay.verified_by, v_old_pay.verified_at,
    COALESCE(NULLIF(BTRIM(p_new_voucher_reference), ''), v_old_pay.voucher_reference),
    COALESCE(NULLIF(BTRIM(p_new_notes), ''), v_old_pay.notes),
    v_new_ledger_id, 'ACTIVE', p_payment_id, v_rev_id, auth.uid()
  )
  RETURNING id INTO v_new_pay_id;

  IF v_new_ledger_id IS NOT NULL THEN
    UPDATE public.cash_ledger SET payment_id = v_new_pay_id WHERE id = v_new_ledger_id;
  END IF;

  UPDATE public.operation_payments
  SET status = 'REVERSED', revision_id = v_rev_id
  WHERE id = p_payment_id;

  -- Reconstruir asignaciones activas hacia el nuevo pago con la nueva tasa congelada
  FOR v_alloc IN
    SELECT * FROM public.payment_allocations WHERE payment_id = p_payment_id AND status = 'ACTIVE' FOR UPDATE
  LOOP
    INSERT INTO public.payment_allocations (
      payment_id, disbursement_id, allocated_amount_payment_currency,
      frozen_accounting_rate, allocated_usdt_equivalent, status,
      reverses_allocation_id, revision_id, created_by
    ) VALUES (
      v_new_pay_id, v_alloc.disbursement_id, v_alloc.allocated_amount_payment_currency,
      v_new_rate, ROUND(v_alloc.allocated_amount_payment_currency / v_new_rate, 8),
      'ACTIVE', v_alloc.id, v_rev_id, auth.uid()
    );

    UPDATE public.payment_allocations
    SET status = 'REVERSED', revision_id = v_rev_id
    WHERE id = v_alloc.id;
  END LOOP;

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('new_payment_id', v_new_pay_id, 'amount_received', p_new_amount_received, 'accounting_usdt_rate', v_new_rate, 'usdt_equivalent', v_new_usdt)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new_pay_id;
END;
$$;

-- 7.11 Corrección integral de una salida solicitada
CREATE OR REPLACE FUNCTION public.correct_operation_disbursement_integral(
  p_disbursement_id UUID,
  p_new_requested_amount_dest NUMERIC(24, 8),
  p_new_commercial_rate NUMERIC(24, 10),
  p_new_beneficiary_info JSONB,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.operation_disbursements%ROWTYPE;
  v_delivered NUMERIC(24, 8);
  v_rev_id UUID;
  v_new_comm_val NUMERIC(24, 8);
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir salidas.' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.operation_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND OR v_old.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Salida no encontrada o cancelada.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT COALESCE(SUM(delivered_amount), 0) INTO v_delivered
  FROM public.disbursement_executions
  WHERE disbursement_id = p_disbursement_id AND status = 'ACTIVE';

  IF p_new_requested_amount_dest < v_delivered THEN
    RAISE EXCEPTION 'El nuevo monto solicitado (%) es menor al ya ejecutado (%).', p_new_requested_amount_dest, v_delivered
      USING ERRCODE = 'check_violation';
  END IF;

  v_new_comm_val := ROUND(p_new_requested_amount_dest / v_old.commercial_usdt_rate, 8);

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'DISBURSEMENT_CORRECTION', 'operation_disbursements', p_disbursement_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  UPDATE public.operation_disbursements
  SET
    requested_amount_dest = p_new_requested_amount_dest,
    commercial_rate = COALESCE(p_new_commercial_rate, commercial_rate),
    commercial_usdt_value = v_new_comm_val,
    beneficiary_info = COALESCE(p_new_beneficiary_info, beneficiary_info)
  WHERE id = p_disbursement_id;

  PERFORM public.fn_recompute_disbursement_and_operation_status(p_disbursement_id);

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('requested_amount_dest', p_new_requested_amount_dest, 'commercial_rate', p_new_commercial_rate, 'commercial_usdt_value', v_new_comm_val)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_rev_id;
END;
$$;

-- 7.12 Corrección integral de ejecución de salida (CU-009)
CREATE OR REPLACE FUNCTION public.correct_disbursement_execution_integral(
  p_execution_id UUID,
  p_new_paid_from_owner_account_id UUID,
  p_new_debited_amount NUMERIC(24, 8),
  p_new_delivered_amount NUMERIC(24, 8),
  p_new_fee_amount NUMERIC(24, 8),
  p_new_bank_ref TEXT,
  p_reason TEXT,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.disbursement_executions%ROWTYPE;
  v_rev_id UUID;
  v_new_exec public.disbursement_executions%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir ejecuciones.' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de corrección es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.disbursement_executions WHERE id = p_execution_id FOR UPDATE;
  IF NOT FOUND OR v_old.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Ejecución % no existe o ya fue reversada.', p_execution_id USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'EXECUTION_CORRECTION', 'disbursement_executions', p_execution_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  IF v_old.cash_ledger_entry_id IS NOT NULL THEN
    PERFORM public.reverse_cash_ledger_entry_integral(v_old.cash_ledger_entry_id, BTRIM(p_reason));
  END IF;
  IF v_old.fee_ledger_entry_id IS NOT NULL THEN
    PERFORM public.reverse_cash_ledger_entry_integral(v_old.fee_ledger_entry_id, BTRIM(p_reason));
  END IF;

  UPDATE public.disbursement_executions
  SET status = 'REVERSED', revision_id = v_rev_id
  WHERE id = p_execution_id;

  PERFORM public.fn_recompute_disbursement_and_operation_status(v_old.disbursement_id);

  v_new_exec := public.execute_disbursement(
    v_old.disbursement_id,
    v_old.paid_from_currency,
    p_new_paid_from_owner_account_id,
    p_new_debited_amount,
    p_new_delivered_amount,
    v_old.execution_date,
    COALESCE(NULLIF(BTRIM(p_new_bank_ref), ''), v_old.bank_or_blockchain_ref),
    COALESCE(p_new_fee_amount, 0),
    v_old.fee_currency,
    TRUE,
    BTRIM(p_reason),
    p_allow_overdraft,
    p_overdraft_reason,
    NULL
  );

  UPDATE public.disbursement_executions
  SET reverses_execution_id = p_execution_id, revision_id = v_rev_id
  WHERE id = v_new_exec.id;

  UPDATE public.financial_revisions
  SET after_snapshot = to_jsonb(v_new_exec)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new_exec.id;
END;
$$;

-- 7.13 Corrección formal de opening_balance de cuenta con dueño (CU-013)
CREATE OR REPLACE FUNCTION public.correct_owner_account_opening_balance(
  p_owner_account_id UUID,
  p_new_opening_balance NUMERIC(24, 8),
  p_reason TEXT
)
RETURNS public.owner_accounts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.owner_accounts%ROWTYPE;
  v_new public.owner_accounts%ROWTYPE;
  v_rev_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir el saldo de apertura.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de ajuste de apertura es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.owner_accounts WHERE id = p_owner_account_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta con dueño % no encontrada.', p_owner_account_id USING ERRCODE = 'no_data_found';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  PERFORM set_config('app.allow_opening_balance_rpc', 'true', true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'OPENING_BALANCE_CORRECTION', 'owner_accounts', p_owner_account_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  UPDATE public.owner_accounts
  SET opening_balance = p_new_opening_balance
  WHERE id = p_owner_account_id
  RETURNING * INTO v_new;

  INSERT INTO public.owner_account_opening_history (
    owner_account_id, previous_balance, new_balance, delta_amount, reason, revision_id, changed_by
  ) VALUES (
    p_owner_account_id, v_old.opening_balance, p_new_opening_balance,
    ROUND(p_new_opening_balance - v_old.opening_balance, 8),
    BTRIM(p_reason), v_rev_id, auth.uid()
  );

  UPDATE public.financial_revisions
  SET after_snapshot = to_jsonb(v_new),
      balance_deltas = jsonb_build_object('opening_balance_delta', ROUND(p_new_opening_balance - v_old.opening_balance, 8))
  WHERE id = v_rev_id;

  PERFORM set_config('app.allow_opening_balance_rpc', '', true);
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new;
END;
$$;

-- 7.14 Actualización de close_cutoff para guardar snapshot_operating_expenses_usdt y usar tasas congeladas
CREATE OR REPLACE FUNCTION public.close_cutoff(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL)
RETURNS public.cutoffs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff public.cutoffs;
  v_orders_count INTEGER := 0;
  v_volume_usdt NUMERIC(24, 8) := 0;
  v_gross_profit_usdt NUMERIC(24, 8) := 0;
  v_bank_fees_usdt NUMERIC(24, 8) := 0;
  v_operating_expenses_usdt NUMERIC(24, 8) := 0;
  v_net_profit_usdt NUMERIC(24, 8) := 0;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden cerrar cortes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_cutoff FROM public.cutoffs WHERE id = p_cutoff_id FOR UPDATE;
  IF v_cutoff.id IS NULL THEN
    RAISE EXCEPTION 'El corte % no existe.', p_cutoff_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_cutoff.status NOT IN ('ABIERTO', 'REABIERTO') THEN
    RAISE EXCEPTION 'El corte % ya se encuentra CERRADO.', p_cutoff_id USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*)::INTEGER,
    ROUND(COALESCE(SUM(o.amount_received_origin /
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)), 0), 8),
    ROUND(COALESCE(SUM(
      (o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date))
      - (o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date))
    ), 0), 8)
  INTO v_orders_count, v_volume_usdt, v_gross_profit_usdt
  FROM public.remittance_orders o
  WHERE o.cutoff_id = p_cutoff_id AND o.status <> 'CANCELLED';

  SELECT ROUND(COALESCE(SUM(
    COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
  ), 0), 8)
  INTO v_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE'
    AND cl.entry_type = 'EGRESO'
    AND cl.category = 'GASTO_BANCARIO';

  SELECT ROUND(COALESCE(SUM(
    COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
  ), 0), 8)
  INTO v_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE'
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE');

  v_net_profit_usdt := ROUND(v_gross_profit_usdt - v_bank_fees_usdt - v_operating_expenses_usdt, 8);

  UPDATE public.cutoffs
  SET
    status = 'CERRADO',
    closed_by = auth.uid(),
    closed_at = NOW(),
    notes = COALESCE(p_notes, notes),
    snapshot_orders_count = v_orders_count,
    snapshot_volume_usdt = v_volume_usdt,
    snapshot_gross_profit_usdt = v_gross_profit_usdt,
    snapshot_bank_fees_usdt = v_bank_fees_usdt,
    snapshot_operating_expenses_usdt = v_operating_expenses_usdt,
    snapshot_net_profit_usdt = v_net_profit_usdt
  WHERE id = p_cutoff_id
  RETURNING * INTO v_cutoff;

  RETURN v_cutoff;
END;
$$;

-- ============================================================================
-- 8. VISTAS FINANCIERAS, OPERATIVAS Y DE RENTABILIDAD RESTRINGIDAS POR ROL
-- ============================================================================

-- 8.1 Saldo de pagos recibidos
CREATE OR REPLACE VIEW public.v_payment_balances
WITH (security_invoker = true)
AS
SELECT
  op.id AS payment_id,
  op.operation_id,
  co.operation_code,
  op.currency_code,
  op.owner_account_id,
  oa.account_name AS owner_account_name,
  oa.owner_name,
  op.amount_received,
  op.accounting_usdt_rate,
  op.usdt_equivalent,
  op.verification_status,
  op.verified_by,
  op.verified_at,
  op.voucher_reference,
  op.payment_date,
  op.voucher_date,
  op.status,
  ROUND(COALESCE(SUM(pa.allocated_amount_payment_currency) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS allocated_amount,
  ROUND(COALESCE(SUM(pa.allocated_usdt_equivalent) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS allocated_usdt,
  ROUND(op.amount_received - COALESCE(SUM(pa.allocated_amount_payment_currency) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS available_amount,
  ROUND(op.usdt_equivalent - COALESCE(SUM(pa.allocated_usdt_equivalent) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS available_usdt
FROM public.operation_payments op
JOIN public.client_operations co ON co.id = op.operation_id
LEFT JOIN public.owner_accounts oa ON oa.id = op.owner_account_id
LEFT JOIN public.payment_allocations pa ON pa.payment_id = op.id
GROUP BY op.id, co.operation_code, oa.account_name, oa.owner_name;

-- 8.2 Cola operativa de salidas con cuenta origen y estado de verificación ✅
CREATE OR REPLACE VIEW public.v_disbursement_queue
WITH (security_invoker = true)
AS
WITH disb_alloc AS (
  SELECT
    pa.disbursement_id,
    STRING_AGG(
      DISTINCT COALESCE(oa.account_name, op.currency_code) || ' (' || op.currency_code || COALESCE(' · Ref ' || op.voucher_reference, '') || ')',
      ' + '
    ) AS origin_accounts_summary,
    BOOL_AND(op.verification_status IN ('CONFIRMED', 'CREDIT_RECEIVABLE')) AS all_payments_confirmed,
    JSONB_AGG(
      DISTINCT jsonb_build_object(
        'payment_id', op.id,
        'currency_code', op.currency_code,
        'owner_account_name', oa.account_name,
        'verification_status', op.verification_status,
        'voucher_reference', op.voucher_reference
      )
    ) AS verification_badges,
    ROUND(COALESCE(SUM(pa.allocated_usdt_equivalent), 0), 8) AS funded_usdt
  FROM public.payment_allocations pa
  JOIN public.operation_payments op ON op.id = pa.payment_id AND op.status = 'ACTIVE'
  LEFT JOIN public.owner_accounts oa ON oa.id = op.owner_account_id
  WHERE pa.status = 'ACTIVE'
  GROUP BY pa.disbursement_id
),
disb_exec AS (
  SELECT
    de.disbursement_id,
    ROUND(COALESCE(SUM(de.delivered_amount), 0), 8) AS executed_amount_dest,
    ROUND(COALESCE(SUM(de.debited_usdt_equivalent), 0), 8) AS executed_cost_usdt,
    ROUND(COALESCE(SUM(de.fee_usdt_equivalent), 0), 8) AS executed_fee_usdt
  FROM public.disbursement_executions de
  WHERE de.status = 'ACTIVE'
  GROUP BY de.disbursement_id
)
SELECT
  od.id AS disbursement_id,
  od.operation_id,
  co.operation_code,
  co.operation_date,
  co.client_name,
  od.dest_country,
  od.dest_currency,
  od.delivery_method,
  od.beneficiary_info,
  od.requested_amount_dest,
  od.commercial_quote_mode,
  od.commercial_rate,
  od.commercial_usdt_value,
  od.status,
  od.requested_at,
  od.completed_at,
  COALESCE(da.origin_accounts_summary, 'Sin pago asignado') AS origin_accounts_summary,
  COALESCE(da.all_payments_confirmed, FALSE) AS all_payments_confirmed,
  COALESCE(da.verification_badges, '[]'::jsonb) AS verification_badges,
  COALESCE(da.funded_usdt, 0) AS funded_usdt,
  COALESCE(de.executed_amount_dest, 0) AS executed_amount_dest,
  ROUND(od.requested_amount_dest - COALESCE(de.executed_amount_dest, 0), 8) AS pending_amount_dest,
  COALESCE(de.executed_cost_usdt, 0) AS executed_cost_usdt,
  COALESCE(de.executed_fee_usdt, 0) AS executed_fee_usdt
FROM public.operation_disbursements od
JOIN public.client_operations co ON co.id = od.operation_id
LEFT JOIN disb_alloc da ON da.disbursement_id = od.id
LEFT JOIN disb_exec de ON de.disbursement_id = od.id
WHERE (
  public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
  OR (public.current_user_role() = 'operador_bs' AND od.dest_currency = 'VES')
);

-- 8.3 Rentabilidad por operación (restringida estrictamente a admin y operador_control)
CREATE OR REPLACE VIEW public.v_operation_profitability
WITH (security_invoker = true)
AS
WITH op_pay AS (
  SELECT
    operation_id,
    ROUND(COALESCE(SUM(usdt_equivalent), 0), 8) AS received_usdt
  FROM public.operation_payments
  WHERE status = 'ACTIVE'
  GROUP BY operation_id
),
op_alloc AS (
  SELECT
    op.operation_id,
    ROUND(COALESCE(SUM(pa.allocated_usdt_equivalent), 0), 8) AS allocated_usdt
  FROM public.payment_allocations pa
  JOIN public.operation_payments op ON op.id = pa.payment_id
  WHERE pa.status = 'ACTIVE' AND op.status = 'ACTIVE'
  GROUP BY op.operation_id
),
op_exec AS (
  SELECT
    od.operation_id,
    ROUND(COALESCE(SUM(de.debited_usdt_equivalent), 0), 8) AS executed_cost_usdt,
    ROUND(COALESCE(SUM(de.fee_usdt_equivalent), 0), 8) AS bank_fees_usdt
  FROM public.disbursement_executions de
  JOIN public.operation_disbursements od ON od.id = de.disbursement_id
  WHERE de.status = 'ACTIVE'
  GROUP BY od.operation_id
)
SELECT
  co.id AS operation_id,
  co.operation_code,
  co.operation_date,
  co.cutoff_period,
  co.cutoff_id,
  co.client_name,
  co.status,
  co.reconciliation_status,
  co.legacy_order_id,
  COALESCE(p.received_usdt, 0) AS received_usdt,
  COALESCE(a.allocated_usdt, 0) AS allocated_usdt,
  ROUND(COALESCE(p.received_usdt, 0) - COALESCE(a.allocated_usdt, 0), 8) AS unallocated_usdt,
  COALESCE(e.executed_cost_usdt, 0) AS executed_cost_usdt,
  COALESCE(e.bank_fees_usdt, 0) AS bank_fees_usdt,
  ROUND(COALESCE(p.received_usdt, 0) - COALESCE(e.executed_cost_usdt, 0), 8) AS gross_profit_usdt,
  ROUND(COALESCE(p.received_usdt, 0) - COALESCE(e.executed_cost_usdt, 0) - COALESCE(e.bank_fees_usdt, 0), 8) AS net_profit_usdt,
  CASE
    WHEN COALESCE(p.received_usdt, 0) > 0
    THEN ROUND(((COALESCE(p.received_usdt, 0) - COALESCE(e.executed_cost_usdt, 0) - COALESCE(e.bank_fees_usdt, 0)) / p.received_usdt) * 100, 2)
    ELSE 0.00
  END AS net_margin_pct
FROM public.client_operations co
LEFT JOIN op_pay p ON p.operation_id = co.id
LEFT JOIN op_alloc a ON a.operation_id = co.id
LEFT JOIN op_exec e ON e.operation_id = co.id
WHERE public.current_user_role() IN ('admin', 'operador_control');

-- 8.4 Rentabilidad por orden legacy (restringida estrictamente a admin y operador_control, con origin_owner_account_id)
CREATE OR REPLACE VIEW public.v_order_profitability
WITH (security_invoker = true)
AS
WITH order_calc AS (
  SELECT
    o.id AS order_id,
    o.operation_date,
    o.cutoff_period,
    o.voucher_date,
    o.processed_date,
    o.entered_at,
    o.cutoff_id,
    o.origin_account,
    o.origin_owner_account_id,
    o.destination_account,
    o.bot_quote_mode,
    o.bot_quote_value,
    o.amount_received_origin,
    o.amount_to_deliver_dest,
    o.status,
    COALESCE(
      (SELECT cl.frozen_usdt_rate FROM public.cash_ledger cl
       WHERE cl.order_id = o.id AND cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE'
         AND cl.entry_status = 'ACTIVE' AND cl.deleted_at IS NULL
       ORDER BY cl.created_at DESC LIMIT 1),
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)
    ) AS origin_usdt_rate,
    public.get_effective_usdt_rate(o.destination_account, o.processed_date) AS dest_usdt_rate,
    ROUND(o.amount_received_origin / COALESCE(
      (SELECT cl.frozen_usdt_rate FROM public.cash_ledger cl
       WHERE cl.order_id = o.id AND cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE'
         AND cl.entry_status = 'ACTIVE' AND cl.deleted_at IS NULL
       ORDER BY cl.created_at DESC LIMIT 1),
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)
    ), 8) AS usdt_in,
    ROUND(o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date), 8) AS usdt_out,
    COALESCE((
      SELECT ROUND(SUM(COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))), 8)
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category = 'GASTO_BANCARIO'
        AND cl.entry_status = 'ACTIVE'
        AND cl.deleted_at IS NULL
    ), 0) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() IN ('admin', 'operador_control')
)
SELECT
  oc.order_id, oc.operation_date, oc.cutoff_period, oc.voucher_date, oc.processed_date,
  oc.entered_at, oc.cutoff_id, oc.origin_account, oc.origin_owner_account_id, oc.destination_account,
  oc.bot_quote_mode, oc.bot_quote_value, oc.amount_received_origin, oc.amount_to_deliver_dest,
  oc.status, oc.origin_usdt_rate, oc.dest_usdt_rate, oc.usdt_in, oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 8) AS gross_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 8) AS net_order_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS net_order_margin_pct,
  oc.created_by, oc.created_at
FROM order_calc oc;

-- 8.5 Rentabilidad neta diaria (restringida estrictamente a admin y operador_control, usa frozen_usdt_amount)
CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
AS
WITH daily_orders AS (
  SELECT v.processed_date AS operation_date, v.processed_date, v.cutoff_period, v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 8) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 8) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT cl.processed_date AS operation_date, cl.processed_date, cl.cutoff_period, cl.cutoff_id,
    ROUND(COALESCE(SUM(COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)))
      FILTER (WHERE cl.category = 'GASTO_BANCARIO'), 0), 8) AS total_bank_fees_usdt,
    ROUND(COALESCE(SUM(COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)))
      FILTER (WHERE cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')), 0), 8) AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.entry_type = 'EGRESO'
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE'
    AND cl.category IN ('GASTO_BANCARIO', 'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT COALESCE(o.operation_date, e.operation_date) AS operation_date,
    COALESCE(o.processed_date, e.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, e.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, e.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0) AS gross_profit_usdt,
    COALESCE(e.total_bank_fees_usdt, 0) AS total_bank_fees_usdt,
    COALESCE(e.total_operating_expenses_usdt, 0) AS total_operating_expenses_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_expenses e
    ON o.processed_date = e.processed_date
   AND o.cutoff_period = e.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM e.cutoff_id
)
SELECT c.operation_date, c.processed_date, c.cutoff_period, c.cutoff_id,
  c.orders_count, c.volume_usdt, c.gross_profit_usdt, c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt, 8) AS net_profit_usdt,
  CASE WHEN c.volume_usdt > 0 THEN ROUND(
    ((c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt) / c.volume_usdt) * 100, 2
  ) ELSE 0.00 END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() IN ('admin', 'operador_control');

-- 8.6 Saldos por cuenta con dueño, cierre diario, sin dueño y cortes
CREATE OR REPLACE VIEW public.v_owner_accounts_balance
WITH (security_invoker = true)
AS
SELECT
  oa.id AS owner_account_id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 8) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 8) AS total_egresos,
  ROUND(
    oa.opening_balance
    + COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    8
  ) AS current_balance,
  COUNT(cl.id)::INTEGER AS movements_count,
  oa.is_active
FROM public.owner_accounts oa
LEFT JOIN public.cash_ledger cl
  ON cl.owner_account_id = oa.id
 AND cl.deleted_at IS NULL
WHERE public.current_user_role() IN ('admin', 'operador_control')
GROUP BY oa.id, oa.account_name, oa.owner_name, oa.account_code, oa.opening_balance, oa.is_active;

CREATE OR REPLACE VIEW public.v_daily_cash_closing
WITH (security_invoker = true)
AS
SELECT
  cl.operation_date,
  cl.cutoff_period,
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 8) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 8) AS total_egresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'), 0), 8) AS total_bank_fees,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    8
  ) AS net_day_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.deleted_at IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.operation_date, cl.cutoff_period, cl.account_code;

CREATE OR REPLACE VIEW public.v_unassigned_account_summary
WITH (security_invoker = true)
AS
SELECT
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 8) AS total_inflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 8) AS total_outflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'SALIDA_JEFE'), 0), 8) AS boss_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    8
  ) AS net_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.owner_account_id IS NULL
  AND cl.deleted_at IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.account_code;

CREATE OR REPLACE VIEW public.v_reporting_cutoffs
WITH (security_invoker = true)
AS
SELECT id, name, start_date, end_date, status
FROM public.cutoffs
WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs');

-- 8.7 Auditoría humanizada combinando audit_logs y financial_revisions
CREATE OR REPLACE VIEW public.v_audit_logs_humanized
WITH (security_invoker = true)
AS
SELECT
  al.id,
  al.user_id,
  p.email AS user_email,
  p.full_name AS user_full_name,
  p.role AS user_role,
  al.tabla,
  al.accion,
  al.reason,
  al.datos_anteriores,
  al.datos_nuevos,
  al.created_at,
  CASE
    WHEN al.tabla = 'financial_revisions' THEN 'Revisión contable integral: ' || COALESCE(al.datos_nuevos->>'revision_type', '') || ' — ' || COALESCE(al.datos_nuevos->>'reason', al.reason, '')
    WHEN al.tabla = 'operation_payments' AND al.accion = 'UPDATE' AND (al.datos_nuevos->>'verification_status') = 'CONFIRMED' THEN 'Confirmación bancaria ✅ de pago'
    WHEN al.tabla = 'cash_ledger' AND (al.datos_nuevos->>'entry_status') = 'REVERSAL_ENTRY' THEN 'Contra-asiento de reversión contable'
    ELSE al.accion || ' en ' || al.tabla
  END AS summary_humanized
FROM public.audit_logs al
LEFT JOIN public.profiles p ON p.id = al.user_id;

-- Permisos de vistas
REVOKE ALL ON public.v_payment_balances FROM PUBLIC, anon;
GRANT SELECT ON public.v_payment_balances TO authenticated;
REVOKE ALL ON public.v_disbursement_queue FROM PUBLIC, anon;
GRANT SELECT ON public.v_disbursement_queue TO authenticated;
REVOKE ALL ON public.v_operation_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_operation_profitability TO authenticated;
REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;
REVOKE ALL ON public.v_owner_accounts_balance FROM PUBLIC, anon;
GRANT SELECT ON public.v_owner_accounts_balance TO authenticated;
REVOKE ALL ON public.v_daily_cash_closing FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_cash_closing TO authenticated;
REVOKE ALL ON public.v_unassigned_account_summary FROM PUBLIC, anon;
GRANT SELECT ON public.v_unassigned_account_summary TO authenticated;
REVOKE ALL ON public.v_reporting_cutoffs FROM PUBLIC, anon;
GRANT SELECT ON public.v_reporting_cutoffs TO authenticated;
REVOKE ALL ON public.v_audit_logs_humanized FROM PUBLIC, anon;
GRANT SELECT ON public.v_audit_logs_humanized TO authenticated;

-- Permisos de RPCs
REVOKE ALL ON FUNCTION public.create_client_operation(DATE, TEXT, TEXT, JSONB, JSONB, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_client_operation(DATE, TEXT, TEXT, JSONB, JSONB, JSONB, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.add_operation_payment(UUID, TEXT, UUID, NUMERIC, DATE, DATE, TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_operation_payment(UUID, TEXT, UUID, NUMERIC, DATE, DATE, TEXT, BOOLEAN, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.confirm_operation_payment(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_operation_payment(UUID, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.add_operation_disbursement(UUID, TEXT, TEXT, TEXT, JSONB, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_operation_disbursement(UUID, TEXT, TEXT, TEXT, JSONB, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.allocate_payment_to_disbursement(UUID, UUID, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.allocate_payment_to_disbursement(UUID, UUID, NUMERIC) TO authenticated;
REVOKE ALL ON FUNCTION public.execute_disbursement(UUID, TEXT, UUID, NUMERIC, NUMERIC, DATE, TEXT, NUMERIC, TEXT, BOOLEAN, TEXT, BOOLEAN, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.execute_disbursement(UUID, TEXT, UUID, NUMERIC, NUMERIC, DATE, TEXT, NUMERIC, TEXT, BOOLEAN, TEXT, BOOLEAN, TEXT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.register_operating_outflow(DATE, DATE, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_operating_outflow(DATE, DATE, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_cash_ledger_entry_integral(UUID, NUMERIC, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_cash_ledger_entry_integral(UUID, NUMERIC, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.reverse_cash_ledger_entry_integral(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reverse_cash_ledger_entry_integral(UUID, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_operation_payment_integral(UUID, NUMERIC, UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_operation_payment_integral(UUID, NUMERIC, UUID, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_operation_disbursement_integral(UUID, NUMERIC, NUMERIC, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_operation_disbursement_integral(UUID, NUMERIC, NUMERIC, JSONB, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_disbursement_execution_integral(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_disbursement_execution_integral(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_owner_account_opening_balance(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_owner_account_opening_balance(UUID, NUMERIC, TEXT) TO authenticated;

-- ============================================================================
-- 9. BACKFILL ADITIVO DETERMINÍSTICO (144 ÓRDENES Y 337 MOVIMIENTOS)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.backfill_legacy_operations_v15()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_op_id UUID;
  v_pay_id UUID;
  v_disb_id UUID;
  v_ingreso RECORD;
  v_payout RECORD;
  v_rate NUMERIC(24, 10);
  v_usdt_eq NUMERIC(24, 8);
  v_reconcil_status TEXT;
  v_reconcil_notes TEXT;
  v_migrated_ops INTEGER := 0;
  v_flagged_ops INTEGER := 0;
  v_frozen_ledger INTEGER := 0;
  v_cl RECORD;
BEGIN
  -- 1. Congelar tasas en cash_ledger histórico donde falte
  FOR v_cl IN
    SELECT id, account_code, amount, COALESCE(processed_date, operation_date, CURRENT_DATE) AS eff_date
    FROM public.cash_ledger
    WHERE frozen_usdt_rate IS NULL OR frozen_usdt_amount IS NULL
  LOOP
    v_rate := public.get_effective_usdt_rate(v_cl.account_code, v_cl.eff_date);
    UPDATE public.cash_ledger
    SET
      frozen_usdt_rate = v_rate,
      frozen_usdt_amount = ROUND(v_cl.amount / v_rate, 8)
    WHERE id = v_cl.id;
    v_frozen_ledger := v_frozen_ledger + 1;
  END LOOP;

  -- 2. Migrar órdenes legacy de forma idempotente
  FOR v_order IN
    SELECT o.*
    FROM public.remittance_orders o
    WHERE NOT EXISTS (
      SELECT 1 FROM public.client_operations co WHERE co.legacy_order_id = o.id
    )
    ORDER BY o.created_at ASC
  LOOP
    v_reconcil_status := 'OK';
    v_reconcil_notes := NULL;

    SELECT * INTO v_ingreso
    FROM public.cash_ledger cl
    WHERE cl.order_id = v_order.id
      AND cl.entry_type = 'INGRESO'
      AND cl.category = 'ORDEN_CLIENTE'
      AND cl.deleted_at IS NULL
    ORDER BY cl.created_at ASC
    LIMIT 1;

    IF v_order.status <> 'CANCELLED' AND v_ingreso.id IS NULL AND COALESCE(v_order.receivable_status, 'COLLECTED') <> 'PENDING' THEN
      v_reconcil_status := 'PENDING_RECONCILIATION';
      v_reconcil_notes := 'Orden sin asiento INGRESO ORDEN_CLIENTE en cash_ledger';
      v_flagged_ops := v_flagged_ops + 1;
    ELSIF v_ingreso.id IS NOT NULL AND v_ingreso.amount <> v_order.amount_received_origin THEN
      v_reconcil_status := 'PENDING_RECONCILIATION';
      v_reconcil_notes := 'Discrepancia entre amount_received_origin y cash_ledger.amount';
      v_flagged_ops := v_flagged_ops + 1;
    END IF;

    INSERT INTO public.client_operations (
      operation_code, operation_date, cutoff_period, cutoff_id,
      notes, status, reconciliation_status, reconciliation_notes,
      legacy_order_id, created_by, created_at
    ) VALUES (
      'LEG-' || UPPER(SUBSTRING(v_order.id::TEXT, 1, 8)),
      v_order.operation_date, v_order.cutoff_period, v_order.cutoff_id,
      v_order.notes,
      CASE v_order.status
        WHEN 'COMPLETED' THEN 'COMPLETED'
        WHEN 'PARTIAL' THEN 'PARTIAL'
        WHEN 'CANCELLED' THEN 'CANCELLED'
        ELSE 'OPEN'
      END,
      v_reconcil_status, v_reconcil_notes,
      v_order.id, v_order.created_by, v_order.created_at
    )
    RETURNING id INTO v_op_id;

    v_rate := COALESCE(
      v_ingreso.frozen_usdt_rate,
      public.get_effective_usdt_rate(v_order.origin_account, COALESCE(v_order.processed_date, v_order.operation_date))
    );
    v_usdt_eq := ROUND(v_order.amount_received_origin / v_rate, 8);

    INSERT INTO public.operation_payments (
      operation_id, currency_code, owner_account_id, amount_received,
      payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
      rate_source, verification_status, verified_by, verified_at,
      cash_ledger_entry_id, status, created_by, created_at
    ) VALUES (
      v_op_id, v_order.origin_account,
      COALESCE(v_order.origin_owner_account_id, v_ingreso.owner_account_id),
      v_order.amount_received_origin,
      v_order.operation_date, v_order.voucher_date,
      v_rate, v_usdt_eq, 'LEGACY_BACKFILL',
      CASE
        WHEN COALESCE(v_order.receivable_status, '') = 'PENDING' THEN 'CREDIT_RECEIVABLE'
        ELSE 'CONFIRMED'
      END,
      CASE WHEN COALESCE(v_order.receivable_status, '') = 'PENDING' THEN NULL ELSE v_order.created_by END,
      CASE WHEN COALESCE(v_order.receivable_status, '') = 'PENDING' THEN NULL ELSE v_order.created_at END,
      v_ingreso.id,
      CASE WHEN v_order.status = 'CANCELLED' THEN 'REVERSED' ELSE 'ACTIVE' END,
      v_order.created_by, v_order.created_at
    )
    RETURNING id INTO v_pay_id;

    INSERT INTO public.operation_disbursements (
      operation_id, dest_country, dest_currency, requested_amount_dest,
      commercial_quote_mode, commercial_rate, commercial_usdt_rate, commercial_usdt_value,
      status, requested_at, completed_at, notes, created_by, created_at
    ) VALUES (
      v_op_id, v_order.destination_account, v_order.destination_account,
      v_order.amount_to_deliver_dest, v_order.bot_quote_mode, v_order.bot_quote_value,
      public.get_effective_usdt_rate(v_order.destination_account, COALESCE(v_order.processed_date, v_order.operation_date)),
      ROUND(v_order.amount_to_deliver_dest / public.get_effective_usdt_rate(v_order.destination_account, COALESCE(v_order.processed_date, v_order.operation_date)), 8),
      v_order.status, v_order.created_at,
      CASE WHEN v_order.status = 'COMPLETED' THEN v_order.created_at ELSE NULL END,
      v_order.notes, v_order.created_by, v_order.created_at
    )
    RETURNING id INTO v_disb_id;

    IF v_order.status <> 'CANCELLED' THEN
      INSERT INTO public.payment_allocations (
        payment_id, disbursement_id, allocated_amount_payment_currency,
        frozen_accounting_rate, allocated_usdt_equivalent, status, created_by, created_at
      ) VALUES (
        v_pay_id, v_disb_id, v_order.amount_received_origin,
        v_rate, v_usdt_eq, 'ACTIVE', v_order.created_by, v_order.created_at
      );
    END IF;

    -- Migrar ejecuciones (egresos PAGO_VES / PAGO_PAIS)
    FOR v_payout IN
      SELECT * FROM public.cash_ledger cl
      WHERE cl.order_id = v_order.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category IN ('PAGO_VES', 'PAGO_PAIS')
        AND cl.deleted_at IS NULL
    LOOP
      INSERT INTO public.disbursement_executions (
        disbursement_id, paid_from_currency, paid_from_owner_account_id,
        debited_amount, delivered_currency, delivered_amount,
        effective_rate, debited_usdt_equivalent,
        execution_date, bank_or_blockchain_ref, cash_ledger_entry_id,
        status, executed_by, created_at
      ) VALUES (
        v_disb_id, v_payout.account_code, v_payout.owner_account_id,
        v_payout.amount, v_order.destination_account, v_payout.amount,
        COALESCE(v_payout.frozen_usdt_rate, 1),
        COALESCE(v_payout.frozen_usdt_amount, v_payout.amount),
        v_payout.operation_date, v_payout.notes, v_payout.id,
        'ACTIVE', v_payout.created_by, v_payout.created_at
      );
    END LOOP;

    v_migrated_ops := v_migrated_ops + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'frozen_ledger_rows', v_frozen_ledger,
    'migrated_operations', v_migrated_ops,
    'pending_reconciliation_operations', v_flagged_ops
  );
END;
$$;

-- Ejecutar backfill idempotente si hay órdenes previas sin migrar
SELECT public.backfill_legacy_operations_v15();


-- ============================================================================
-- 10. COMPATIBILIDAD DE TRIGGER fn_cash_ledger_validate_payout CON execution_id
-- ============================================================================
CREATE OR REPLACE FUNCTION public.fn_cash_ledger_validate_payout()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.remittance_orders%ROWTYPE;
BEGIN
  IF COALESCE(NEW.entry_status, 'ACTIVE') = 'REVERSAL_ENTRY' THEN
    RETURN NEW;
  END IF;

  IF NEW.execution_id IS NOT NULL THEN
    PERFORM 1 FROM public.disbursement_executions WHERE id = NEW.execution_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'La ejecución especificada no existe (execution_id=%).', NEW.execution_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.category IN ('PAGO_VES', 'PAGO_PAIS') AND NEW.entry_type = 'EGRESO' THEN
    SELECT *
    INTO v_order
    FROM public.remittance_orders
    WHERE id = NEW.order_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'La orden especificada no existe (order_id=%).', NEW.order_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF v_order.status = 'CANCELLED' THEN
      RAISE EXCEPTION 'No se puede registrar un pago sobre una orden cancelada (order_id=%).', NEW.order_id
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.account_code <> v_order.destination_account THEN
      RAISE EXCEPTION 'La moneda del pago (%) debe coincidir con la moneda destino de la orden (%).',
        NEW.account_code, v_order.destination_account
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.category = 'PAGO_VES' AND NEW.account_code <> 'VES' THEN
      RAISE EXCEPTION 'La categoría PAGO_VES solo admite movimientos en cuenta VES.'
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.category = 'PAGO_PAIS' AND NEW.account_code = 'VES' THEN
      RAISE EXCEPTION 'La categoría PAGO_PAIS solo admite cuentas destino distintas de VES.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
