-- ============================================================================
-- MIGRACIÓN 03: Tres Fechas, Huella de Auditoría Inmutable y Cortes Reales
-- Feature: 03-tres-fechas-y-cortes
-- Idempotente para aplicar sobre BD viva
-- ============================================================================

-- 1. Tabla public.cutoffs
CREATE TABLE IF NOT EXISTS public.cutoffs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  start_date DATE NOT NULL,
  end_date DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'ABIERTO' CHECK (status IN ('ABIERTO', 'CERRADO', 'REABIERTO')),
  closed_by UUID REFERENCES public.profiles(id),
  closed_at TIMESTAMPTZ,
  reopened_by UUID REFERENCES public.profiles(id),
  reopened_at TIMESTAMPTZ,
  notes TEXT,
  snapshot_orders_count INTEGER,
  snapshot_volume_usdt NUMERIC(14, 4),
  snapshot_gross_profit_usdt NUMERIC(14, 4),
  snapshot_bank_fees_usdt NUMERIC(14, 4),
  snapshot_net_profit_usdt NUMERIC(14, 4),
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chk_cutoffs_date_range CHECK (end_date >= start_date)
);

CREATE INDEX IF NOT EXISTS idx_cutoffs_status_dates
  ON public.cutoffs (status, start_date, end_date);

ALTER TABLE public.cutoffs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "cutoffs_select_admin_control" ON public.cutoffs;
DROP POLICY IF EXISTS "cutoffs_insert_admin_control" ON public.cutoffs;
DROP POLICY IF EXISTS "cutoffs_update_admin_control" ON public.cutoffs;
DROP POLICY IF EXISTS "cutoffs_delete_admin" ON public.cutoffs;

CREATE POLICY "cutoffs_select_admin_control"
  ON public.cutoffs FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "cutoffs_insert_admin_control"
  ON public.cutoffs FOR INSERT
  TO authenticated
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "cutoffs_update_admin_control"
  ON public.cutoffs FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "cutoffs_delete_admin"
  ON public.cutoffs FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

DROP TRIGGER IF EXISTS trg_audit_cutoffs ON public.cutoffs;
CREATE TRIGGER trg_audit_cutoffs
  AFTER INSERT OR UPDATE OR DELETE ON public.cutoffs
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- 2. Extensión de public.remittance_orders + backfill seguro
ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS voucher_date DATE,
  ADD COLUMN IF NOT EXISTS processed_date DATE,
  ADD COLUMN IF NOT EXISTS entered_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS entered_by UUID REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT;

UPDATE public.remittance_orders
SET
  voucher_date = COALESCE(voucher_date, operation_date),
  processed_date = COALESCE(processed_date, operation_date),
  entered_at = COALESCE(entered_at, created_at),
  entered_by = COALESCE(entered_by, created_by)
WHERE voucher_date IS NULL
   OR processed_date IS NULL
   OR entered_at IS NULL
   OR entered_by IS NULL;

ALTER TABLE public.remittance_orders
  ALTER COLUMN voucher_date SET DEFAULT CURRENT_DATE,
  ALTER COLUMN voucher_date SET NOT NULL,
  ALTER COLUMN processed_date SET DEFAULT CURRENT_DATE,
  ALTER COLUMN processed_date SET NOT NULL,
  ALTER COLUMN entered_at SET DEFAULT NOW(),
  ALTER COLUMN entered_at SET NOT NULL,
  ALTER COLUMN entered_by SET DEFAULT auth.uid(),
  ALTER COLUMN entered_by SET NOT NULL;

CREATE INDEX IF NOT EXISTS idx_remittance_orders_processed_cutoff
  ON public.remittance_orders (processed_date, cutoff_id);

-- Actualizar RLS UPDATE en remittance_orders para permitir operador_control
DROP POLICY IF EXISTS "remittance_orders_update_admin" ON public.remittance_orders;
DROP POLICY IF EXISTS "remittance_orders_update_admin_control" ON public.remittance_orders;
CREATE POLICY "remittance_orders_update_admin_control"
  ON public.remittance_orders FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

-- 3. Extensión de public.cash_ledger + backfill seguro
ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS voucher_date DATE,
  ADD COLUMN IF NOT EXISTS processed_date DATE,
  ADD COLUMN IF NOT EXISTS entered_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS entered_by UUID REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT;

UPDATE public.cash_ledger
SET
  voucher_date = COALESCE(voucher_date, operation_date),
  processed_date = COALESCE(processed_date, operation_date),
  entered_at = COALESCE(entered_at, created_at),
  entered_by = COALESCE(entered_by, created_by)
WHERE voucher_date IS NULL
   OR processed_date IS NULL
   OR entered_at IS NULL
   OR entered_by IS NULL;

ALTER TABLE public.cash_ledger
  ALTER COLUMN voucher_date SET DEFAULT CURRENT_DATE,
  ALTER COLUMN voucher_date SET NOT NULL,
  ALTER COLUMN processed_date SET DEFAULT CURRENT_DATE,
  ALTER COLUMN processed_date SET NOT NULL,
  ALTER COLUMN entered_at SET DEFAULT NOW(),
  ALTER COLUMN entered_at SET NOT NULL,
  ALTER COLUMN entered_by SET DEFAULT auth.uid(),
  ALTER COLUMN entered_by SET NOT NULL;

CREATE INDEX IF NOT EXISTS idx_cash_ledger_processed_cutoff
  ON public.cash_ledger (processed_date, cutoff_id);

-- Actualizar RLS UPDATE en cash_ledger para permitir operador_control
DROP POLICY IF EXISTS "cash_ledger_update_admin" ON public.cash_ledger;
DROP POLICY IF EXISTS "cash_ledger_update_admin_control" ON public.cash_ledger;
CREATE POLICY "cash_ledger_update_admin_control"
  ON public.cash_ledger FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

-- 4. Actualizar fn_order_auto_cash_ingreso() para propagar tres fechas y huella
CREATE OR REPLACE FUNCTION public.fn_order_auto_cash_ingreso()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_at,
    entered_by,
    cutoff_id,
    account_code,
    entry_type,
    category,
    amount,
    order_id,
    notes,
    created_by
  ) VALUES (
    NEW.operation_date,
    NEW.cutoff_period,
    NEW.voucher_date,
    NEW.processed_date,
    NEW.entered_at,
    NEW.entered_by,
    NEW.cutoff_id,
    NEW.origin_account,
    'INGRESO',
    'ORDEN_CLIENTE',
    NEW.amount_received_origin,
    NEW.id,
    COALESCE(NEW.notes, 'Ingreso automático por orden de cliente'),
    NEW.created_by
  );

  RETURN NEW;
END;
$$;

-- 5. Trigger de protección para tres fechas, huella inmutable y cortes CERRADO
CREATE OR REPLACE FUNCTION public.fn_protect_dates_and_closed_cutoff()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff_status TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF v_role IN ('atencion_cliente', 'operador_bs') THEN
      IF NEW.cutoff_id IS NOT NULL THEN
        RAISE EXCEPTION 'El rol % no puede asignar cutoff_id al crear registros', v_role;
      END IF;
      IF NEW.processed_date IS DISTINCT FROM CURRENT_DATE THEN
        RAISE EXCEPTION 'El rol % no puede fijar processed_date distinto de CURRENT_DATE', v_role;
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status
      FROM public.cutoffs
      WHERE id = NEW.cutoff_id;

      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se pueden insertar registros en un corte CERRADO';
      END IF;
    END IF;

    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.entered_at IS DISTINCT FROM OLD.entered_at OR NEW.entered_by IS DISTINCT FROM OLD.entered_by THEN
      RAISE EXCEPTION 'entered_at y entered_by son inmutables';
    END IF;

    IF OLD.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status
      FROM public.cutoffs
      WHERE id = OLD.cutoff_id;

      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede editar un registro perteneciente a un corte CERRADO';
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL AND NEW.cutoff_id IS DISTINCT FROM OLD.cutoff_id THEN
      SELECT status INTO v_cutoff_status
      FROM public.cutoffs
      WHERE id = NEW.cutoff_id;

      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte destino % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede asignar un registro a un corte CERRADO';
      END IF;
    END IF;

    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_remittance_orders_dates_cutoff ON public.remittance_orders;
CREATE TRIGGER trg_protect_remittance_orders_dates_cutoff
  BEFORE INSERT OR UPDATE ON public.remittance_orders
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_protect_dates_and_closed_cutoff();

DROP TRIGGER IF EXISTS trg_protect_cash_ledger_dates_cutoff ON public.cash_ledger;
CREATE TRIGGER trg_protect_cash_ledger_dates_cutoff
  BEFORE INSERT OR UPDATE ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_protect_dates_and_closed_cutoff();

-- 6. Vistas actualizadas para usar processed_date y exponer tres fechas + cutoff_id
DROP VIEW IF EXISTS public.v_daily_net_profit;
DROP VIEW IF EXISTS public.v_order_profitability;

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
    o.destination_account,
    o.bot_quote_mode,
    o.bot_quote_value,
    o.amount_received_origin,
    o.amount_to_deliver_dest,
    o.status,
    public.get_effective_usdt_rate(o.origin_account, o.processed_date) AS origin_usdt_rate,
    public.get_effective_usdt_rate(o.destination_account, o.processed_date) AS dest_usdt_rate,
    ROUND(
      o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date),
      4
    ) AS usdt_in,
    ROUND(
      o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date),
      4
    ) AS usdt_out,
    COALESCE((
      SELECT ROUND(
        SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)),
        4
      )
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category = 'GASTO_BANCARIO'
    ), 0.0000) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() = 'admin'
)
SELECT
  oc.order_id,
  oc.operation_date,
  oc.cutoff_period,
  oc.voucher_date,
  oc.processed_date,
  oc.entered_at,
  oc.cutoff_id,
  oc.origin_account,
  oc.destination_account,
  oc.bot_quote_mode,
  oc.bot_quote_value,
  oc.amount_received_origin,
  oc.amount_to_deliver_dest,
  oc.status,
  oc.origin_usdt_rate,
  oc.dest_usdt_rate,
  oc.usdt_in,
  oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 4) AS gross_profit_usdt,
  CASE
    WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2)
    ELSE 0.00
  END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 4) AS net_order_profit_usdt,
  CASE
    WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2)
    ELSE 0.00
  END AS net_order_margin_pct,
  oc.created_by,
  oc.created_at
FROM order_calc oc;

CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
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
daily_fees AS (
  SELECT
    cl.processed_date AS operation_date,
    cl.processed_date,
    cl.cutoff_period,
    cl.cutoff_id,
    ROUND(
      COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 0),
      4
    ) AS total_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE public.current_user_role() = 'admin'
    AND cl.entry_type = 'EGRESO'
    AND cl.category = 'GASTO_BANCARIO'
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT
    COALESCE(o.operation_date, f.operation_date) AS operation_date,
    COALESCE(o.processed_date, f.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, f.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, f.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0.0000) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0.0000) AS gross_profit_usdt,
    COALESCE(f.total_bank_fees_usdt, 0.0000) AS total_bank_fees_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_fees f
    ON o.processed_date = f.processed_date
   AND o.cutoff_period = f.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM f.cutoff_id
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
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt, 4) AS net_profit_usdt,
  CASE
    WHEN c.volume_usdt > 0 THEN ROUND(((c.gross_profit_usdt - c.total_bank_fees_usdt) / c.volume_usdt) * 100, 2)
    ELSE 0.00
  END AS net_margin_pct
FROM combined c
WHERE public.current_user_role() = 'admin';

REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

-- 7. RPCs transaccionales de Cortes
CREATE OR REPLACE FUNCTION public.assign_to_cutoff(
  p_cutoff_id UUID,
  p_order_ids UUID[],
  p_notes TEXT DEFAULT NULL
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_status TEXT;
  v_updated INTEGER := 0;
BEGIN
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden asignar órdenes a un corte';
  END IF;

  SELECT status INTO v_status
  FROM public.cutoffs
  WHERE id = p_cutoff_id;

  IF v_status IS NULL THEN
    RAISE EXCEPTION 'El corte % no existe', p_cutoff_id;
  END IF;

  IF v_status NOT IN ('ABIERTO', 'REABIERTO') THEN
    RAISE EXCEPTION 'El corte % está CERRADO y no admite asignaciones', p_cutoff_id;
  END IF;

  UPDATE public.remittance_orders
  SET
    cutoff_id = p_cutoff_id,
    notes = COALESCE(p_notes, notes)
  WHERE id = ANY(p_order_ids);

  GET DIAGNOSTICS v_updated = ROW_COUNT;

  UPDATE public.cash_ledger
  SET cutoff_id = p_cutoff_id
  WHERE order_id = ANY(p_order_ids);

  RETURN v_updated;
END;
$$;

CREATE OR REPLACE FUNCTION public.close_cutoff(
  p_cutoff_id UUID,
  p_notes TEXT DEFAULT NULL
)
RETURNS public.cutoffs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff public.cutoffs;
  v_orders_count INTEGER := 0;
  v_volume_usdt NUMERIC(14, 4) := 0.0000;
  v_gross_profit_usdt NUMERIC(14, 4) := 0.0000;
  v_bank_fees_usdt NUMERIC(14, 4) := 0.0000;
  v_net_profit_usdt NUMERIC(14, 4) := 0.0000;
BEGIN
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden cerrar cortes';
  END IF;

  SELECT * INTO v_cutoff
  FROM public.cutoffs
  WHERE id = p_cutoff_id;

  IF v_cutoff.id IS NULL THEN
    RAISE EXCEPTION 'El corte % no existe', p_cutoff_id;
  END IF;

  IF v_cutoff.status NOT IN ('ABIERTO', 'REABIERTO') THEN
    RAISE EXCEPTION 'El corte % ya se encuentra CERRADO', p_cutoff_id;
  END IF;

  SELECT
    COUNT(*)::INTEGER,
    ROUND(COALESCE(SUM(o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date)), 0), 4),
    ROUND(COALESCE(SUM(
      (o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date))
      - (o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date))
    ), 0), 4)
  INTO v_orders_count, v_volume_usdt, v_gross_profit_usdt
  FROM public.remittance_orders o
  WHERE o.cutoff_id = p_cutoff_id
    AND o.status <> 'CANCELLED';

  SELECT
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 0), 4)
  INTO v_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category = 'GASTO_BANCARIO';

  v_net_profit_usdt := ROUND(v_gross_profit_usdt - v_bank_fees_usdt, 4);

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
    snapshot_net_profit_usdt = v_net_profit_usdt
  WHERE id = p_cutoff_id
  RETURNING * INTO v_cutoff;

  RETURN v_cutoff;
END;
$$;

CREATE OR REPLACE FUNCTION public.reopen_cutoff(
  p_cutoff_id UUID,
  p_notes TEXT DEFAULT NULL
)
RETURNS public.cutoffs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff public.cutoffs;
BEGIN
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden reabrir cortes';
  END IF;

  SELECT * INTO v_cutoff
  FROM public.cutoffs
  WHERE id = p_cutoff_id;

  IF v_cutoff.id IS NULL THEN
    RAISE EXCEPTION 'El corte % no existe', p_cutoff_id;
  END IF;

  IF v_cutoff.status <> 'CERRADO' THEN
    RAISE EXCEPTION 'Solo se pueden reabrir cortes en estado CERRADO';
  END IF;

  UPDATE public.cutoffs
  SET
    status = 'REABIERTO',
    reopened_by = auth.uid(),
    reopened_at = NOW(),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_cutoff_id
  RETURNING * INTO v_cutoff;

  RETURN v_cutoff;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_to_cutoff(UUID, UUID[], TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_to_cutoff(UUID, UUID[], TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.close_cutoff(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_cutoff(UUID, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.reopen_cutoff(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_cutoff(UUID, TEXT) TO authenticated;
