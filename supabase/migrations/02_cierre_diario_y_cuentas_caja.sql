-- ============================================================================
-- Migración Incremental 02 — Cierre Diario de Caja y Cuentas por Dueño
-- Feature Slug: 02-cierre-diario-y-cuentas-caja
-- Prerrequisito: supabase/schema.sql (01-core-contable-opcion-a) aplicado.
-- 100% idempotente y lista para ejecutar en Supabase SQL Editor o psql.
-- ============================================================================

-- ============================================================================
-- 1. CUENTAS OPERATIVAS POR DUEÑO (public.owner_accounts)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.owner_accounts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_name TEXT NOT NULL CHECK (LENGTH(TRIM(owner_name)) > 0),
  account_name TEXT NOT NULL UNIQUE CHECK (LENGTH(TRIM(account_name)) > 0),
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  opening_balance NUMERIC(14, 4) NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_owner_accounts_account_code
  ON public.owner_accounts (account_code);

CREATE INDEX IF NOT EXISTS idx_owner_accounts_owner_name
  ON public.owner_accounts (owner_name);

ALTER TABLE public.owner_accounts ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "owner_accounts_select_authenticated" ON public.owner_accounts;
DROP POLICY IF EXISTS "owner_accounts_insert_admin_control" ON public.owner_accounts;
DROP POLICY IF EXISTS "owner_accounts_update_admin_control" ON public.owner_accounts;
DROP POLICY IF EXISTS "owner_accounts_delete_admin" ON public.owner_accounts;

CREATE POLICY "owner_accounts_select_authenticated"
  ON public.owner_accounts FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'atencion_cliente', 'operador_bs', 'operador_control'));

CREATE POLICY "owner_accounts_insert_admin_control"
  ON public.owner_accounts FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'operador_control' AND created_by = auth.uid())
  );

CREATE POLICY "owner_accounts_update_admin_control"
  ON public.owner_accounts FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "owner_accounts_delete_admin"
  ON public.owner_accounts FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

DROP TRIGGER IF EXISTS trg_audit_owner_accounts ON public.owner_accounts;
CREATE TRIGGER trg_audit_owner_accounts
  AFTER INSERT OR UPDATE OR DELETE ON public.owner_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- ============================================================================
-- 2. EXTENSIÓN ADITIVA DE public.cash_ledger (owner_account_id)
-- ============================================================================

ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_cash_ledger_owner_account
  ON public.cash_ledger (owner_account_id);

-- ============================================================================
-- 3. ARQUEOS Y CIERRES DIARIOS DE CAJA (public.daily_cash_closings)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.daily_cash_closings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  closing_date DATE NOT NULL DEFAULT CURRENT_DATE,
  cutoff_period DATE NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE,
  owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  expected_balance NUMERIC(14, 4) NOT NULL,
  actual_balance NUMERIC(14, 4) NOT NULL,
  difference NUMERIC(14, 4) GENERATED ALWAYS AS (ROUND(actual_balance - expected_balance, 4)) STORED,
  notes TEXT,
  closed_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_daily_cash_closings_date_cutoff
  ON public.daily_cash_closings (closing_date, cutoff_period);

CREATE INDEX IF NOT EXISTS idx_daily_cash_closings_owner_account
  ON public.daily_cash_closings (owner_account_id);

CREATE INDEX IF NOT EXISTS idx_daily_cash_closings_account_code
  ON public.daily_cash_closings (account_code);

ALTER TABLE public.daily_cash_closings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "daily_cash_closings_select_admin_control" ON public.daily_cash_closings;
DROP POLICY IF EXISTS "daily_cash_closings_insert_admin_control" ON public.daily_cash_closings;
DROP POLICY IF EXISTS "daily_cash_closings_update_admin" ON public.daily_cash_closings;
DROP POLICY IF EXISTS "daily_cash_closings_delete_admin" ON public.daily_cash_closings;

CREATE POLICY "daily_cash_closings_select_admin_control"
  ON public.daily_cash_closings FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "daily_cash_closings_insert_admin_control"
  ON public.daily_cash_closings FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'operador_control' AND closed_by = auth.uid())
  );

CREATE POLICY "daily_cash_closings_update_admin"
  ON public.daily_cash_closings FOR UPDATE
  TO authenticated
  USING (public.current_user_role() = 'admin')
  WITH CHECK (public.current_user_role() = 'admin');

CREATE POLICY "daily_cash_closings_delete_admin"
  ON public.daily_cash_closings FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

DROP TRIGGER IF EXISTS trg_audit_daily_cash_closings ON public.daily_cash_closings;
CREATE TRIGGER trg_audit_daily_cash_closings
  AFTER INSERT OR UPDATE OR DELETE ON public.daily_cash_closings
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- ============================================================================
-- 4. VISTAS DE SALDOS POR CUENTA Y CIERRE DIARIO (admin y operador_control)
-- ============================================================================

CREATE OR REPLACE VIEW public.v_owner_accounts_balance
WITH (security_invoker = true)
AS
SELECT
  oa.id AS owner_account_id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(
    oa.opening_balance
    + COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS current_balance,
  COUNT(cl.id)::INTEGER AS movements_count,
  oa.is_active
FROM public.owner_accounts oa
LEFT JOIN public.cash_ledger cl
  ON cl.owner_account_id = oa.id
WHERE public.current_user_role() IN ('admin', 'operador_control')
GROUP BY
  oa.id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  oa.is_active;

CREATE OR REPLACE VIEW public.v_daily_cash_closing
WITH (security_invoker = true)
AS
SELECT
  cl.operation_date,
  cl.cutoff_period,
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(
    COALESCE(
      SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'),
      0
    ),
    4
  ) AS total_bank_fees,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_day_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE public.current_user_role() IN ('admin', 'operador_control')
GROUP BY
  cl.operation_date,
  cl.cutoff_period,
  cl.account_code;

REVOKE ALL ON public.v_owner_accounts_balance FROM PUBLIC, anon;
GRANT SELECT ON public.v_owner_accounts_balance TO authenticated;

REVOKE ALL ON public.v_daily_cash_closing FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_cash_closing TO authenticated;

-- ============================================================================
-- 5. ENDURECIMIENTO DE PRIVILEGIOS (0 WARNINGS EN SUPABASE SECURITY ADVISOR)
-- ============================================================================

REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;

REVOKE EXECUTE ON FUNCTION public.fn_order_auto_cash_ingreso() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.fn_cash_ledger_validate_payout() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.fn_cash_ledger_sync_order_status() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.fn_audit_log_changes() FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.current_user_role() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.get_effective_usdt_rate(TEXT, DATE) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
