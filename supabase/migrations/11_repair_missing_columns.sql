-- ============================================================================
-- MIGRACION 11: Reparacion del esquema publicado
-- Corrige columnas y vistas introducidas por las caracteristicas 09 y 10
-- cuando las migraciones no fueron ejecutadas en el proyecto remoto.
-- ============================================================================

ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS calculation_mode TEXT NOT NULL DEFAULT 'NORMAL',
  ADD COLUMN IF NOT EXISTS receivable_status TEXT NOT NULL DEFAULT 'NOT_APPLICABLE',
  ADD COLUMN IF NOT EXISTS voucher_date DATE,
  ADD COLUMN IF NOT EXISTS processed_date DATE,
  ADD COLUMN IF NOT EXISTS entered_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS entered_by UUID REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS origin_owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT;

UPDATE public.remittance_orders
SET calculation_mode = 'NORMAL'
WHERE calculation_mode IS NULL;

UPDATE public.remittance_orders
SET receivable_status = 'NOT_APPLICABLE'
WHERE receivable_status IS NULL
   OR (calculation_mode = 'NORMAL' AND receivable_status <> 'NOT_APPLICABLE');

ALTER TABLE public.remittance_orders
  ALTER COLUMN calculation_mode SET DEFAULT 'NORMAL',
  ALTER COLUMN calculation_mode SET NOT NULL,
  ALTER COLUMN receivable_status SET DEFAULT 'NOT_APPLICABLE',
  ALTER COLUMN receivable_status SET NOT NULL;

ALTER TABLE public.remittance_orders
  DROP CONSTRAINT IF EXISTS chk_remittance_orders_calculation_mode,
  DROP CONSTRAINT IF EXISTS chk_remittance_orders_receivable_status,
  DROP CONSTRAINT IF EXISTS chk_remittance_orders_receivable_consistency;

ALTER TABLE public.remittance_orders
  ADD CONSTRAINT chk_remittance_orders_calculation_mode
  CHECK (calculation_mode IN ('NORMAL', 'INVERSE')),
  ADD CONSTRAINT chk_remittance_orders_receivable_status
  CHECK (receivable_status IN ('NOT_APPLICABLE', 'PENDING', 'COLLECTED')),
  ADD CONSTRAINT chk_remittance_orders_receivable_consistency
  CHECK (
    (calculation_mode = 'NORMAL' AND receivable_status = 'NOT_APPLICABLE')
    OR
    (calculation_mode = 'INVERSE' AND receivable_status IN ('PENDING', 'COLLECTED'))
  );

ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS voucher_date DATE,
  ADD COLUMN IF NOT EXISTS processed_date DATE,
  ADD COLUMN IF NOT EXISTS entered_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS entered_by UUID REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS deleted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS deleted_reason TEXT;

CREATE OR REPLACE VIEW public.v_daily_net_profit
AS
WITH daily_orders AS (
  SELECT
    v.processed_date AS operation_date,
    v.processed_date,
    v.cutoff_period,
    v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT
    cl.processed_date AS operation_date,
    cl.processed_date,
    cl.cutoff_period,
    cl.cutoff_id,
    ROUND(COALESCE(SUM(
      cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)
    ) FILTER (
      WHERE cl.category = 'GASTO_BANCARIO'
    ), 0), 4) AS total_bank_fees_usdt,
    ROUND(COALESCE(SUM(
      cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)
    ) FILTER (
      WHERE cl.category IN (
        'RECARGA_SALDO',
        'DELIVERY',
        'PAGO_SUELDO_BS',
        'DIFERENCIA_AVANCE'
      )
    ), 0), 4) AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.entry_type = 'EGRESO'
    AND cl.deleted_at IS NULL
    AND cl.category IN (
      'GASTO_BANCARIO',
      'RECARGA_SALDO',
      'DELIVERY',
      'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE'
    )
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT
    COALESCE(o.operation_date, e.operation_date) AS operation_date,
    COALESCE(o.processed_date, e.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, e.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, e.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0.0000) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0.0000) AS gross_profit_usdt,
    COALESCE(e.total_bank_fees_usdt, 0.0000) AS total_bank_fees_usdt,
    COALESCE(e.total_operating_expenses_usdt, 0.0000) AS total_operating_expenses_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_expenses e
    ON o.processed_date IS NOT DISTINCT FROM e.processed_date
   AND o.cutoff_period IS NOT DISTINCT FROM e.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM e.cutoff_id
)
SELECT
  c.operation_date,
  c.processed_date,
  c.cutoff_period,
  c.cutoff_id,
  c.orders_count,
  c.volume_usdt,
  c.gross_profit_usdt,
  c.total_bank_fees_usdt,
  ROUND(
    c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt,
    4
  ) AS net_profit_usdt,
  CASE
    WHEN c.volume_usdt > 0 THEN ROUND(
      (
        c.gross_profit_usdt
        - c.total_bank_fees_usdt
        - c.total_operating_expenses_usdt
      ) / c.volume_usdt * 100,
      2
    )
    ELSE 0.00
  END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() IN (
  'admin',
  'operador_control',
  'atencion_cliente',
  'operador_bs'
);

ALTER VIEW public.v_daily_net_profit SET (security_invoker = false);
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

