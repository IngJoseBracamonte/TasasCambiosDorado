-- ============================================================================
-- MIGRACION 10: Integridad financiera, auditoria, ingresos y reportes
-- Aditiva e idempotente. Preserva los snapshots historicos de cortes cerrados.
-- ============================================================================

-- 1. Completar las tablas del tablero que ya consume la aplicacion.
CREATE TABLE IF NOT EXISTS public.rate_board_configs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sort_order INTEGER NOT NULL,
  country_label TEXT NOT NULL,
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  row_group TEXT NOT NULL CHECK (row_group IN ('DIVISOR_LOCAL', 'DIRECT_BS', 'COLOMBIA_INVERTED')),
  margin_pct NUMERIC(14, 6) NOT NULL DEFAULT 0,
  rounding_mode TEXT NOT NULL DEFAULT 'ROUND' CHECK (rounding_mode IN ('ROUND', 'ROUNDDOWN')),
  decimals INTEGER NOT NULL DEFAULT 2 CHECK (decimals BETWEEN 0 AND 8),
  CONSTRAINT uq_rate_board_configs_account UNIQUE (account_code)
);

CREATE TABLE IF NOT EXISTS public.rate_board_barinas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sort_order INTEGER NOT NULL,
  tier_label TEXT NOT NULL UNIQUE,
  margin_pct NUMERIC(14, 6) NOT NULL DEFAULT 0,
  actual_rate NUMERIC(14, 4) NOT NULL DEFAULT 0 CHECK (actual_rate >= 0)
);

CREATE TABLE IF NOT EXISTS public.rate_board_snapshots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rate_date DATE NOT NULL,
  bs_rate NUMERIC(14, 4) NOT NULL CHECK (bs_rate > 0),
  countries_snapshot JSONB NOT NULL,
  barinas_snapshot JSONB NOT NULL,
  saved_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  saved_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.rate_board_configs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_board_barinas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_board_snapshots ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS rate_board_configs_select_authenticated ON public.rate_board_configs;
CREATE POLICY rate_board_configs_select_authenticated
  ON public.rate_board_configs FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs'));

DROP POLICY IF EXISTS rate_board_barinas_select_authenticated ON public.rate_board_barinas;
CREATE POLICY rate_board_barinas_select_authenticated
  ON public.rate_board_barinas FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs'));

DROP POLICY IF EXISTS rate_board_snapshots_select_authenticated ON public.rate_board_snapshots;
CREATE POLICY rate_board_snapshots_select_authenticated
  ON public.rate_board_snapshots FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs'));

REVOKE INSERT, UPDATE, DELETE ON public.rate_board_configs FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.rate_board_barinas FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.rate_board_snapshots FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.rate_board_configs, public.rate_board_barinas, public.rate_board_snapshots TO authenticated;

-- 2. Soft delete solo para ingresos manuales standalone.
ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS deleted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS deleted_reason TEXT;

ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_soft_delete_reason;
ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_soft_delete_reason
  CHECK (deleted_at IS NULL OR NULLIF(BTRIM(deleted_reason), '') IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_cash_ledger_active_date
  ON public.cash_ledger (operation_date DESC, created_at DESC)
  WHERE deleted_at IS NULL;

DROP POLICY IF EXISTS cash_ledger_select_by_role ON public.cash_ledger;
CREATE POLICY cash_ledger_select_by_role
  ON public.cash_ledger FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND (
      public.current_user_role() IN ('admin', 'operador_control')
      OR (public.current_user_role() = 'operador_bs' AND account_code = 'VES')
      OR (public.current_user_role() = 'atencion_cliente' AND category = 'ORDEN_CLIENTE')
    )
  );

DROP POLICY IF EXISTS cash_ledger_delete_admin ON public.cash_ledger;
REVOKE UPDATE, DELETE ON public.cash_ledger FROM PUBLIC, anon, authenticated;
REVOKE UPDATE ON public.remittance_orders FROM PUBLIC, anon, authenticated;
REVOKE UPDATE, DELETE ON public.cutoffs FROM PUBLIC, anon, authenticated;

-- Las lecturas de caja y saldos nunca cuentan ingresos anulados.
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
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (
    WHERE cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'
  ), 0), 4) AS total_bank_fees,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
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
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_inflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_outflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (
    WHERE cl.entry_type = 'EGRESO' AND cl.category = 'SALIDA_JEFE'
  ), 0), 4) AS boss_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.owner_account_id IS NULL
  AND cl.deleted_at IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.account_code;

-- 3. Auditoria inmutable y trazabilidad de cambios en tasas y cortes.
CREATE OR REPLACE FUNCTION public.fn_prevent_audit_log_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Los registros de auditoria son inmutables.'
    USING ERRCODE = 'insufficient_privilege';
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_audit_log_mutation ON public.audit_logs;
CREATE TRIGGER trg_prevent_audit_log_mutation
  BEFORE UPDATE OR DELETE ON public.audit_logs
  FOR EACH ROW EXECUTE FUNCTION public.fn_prevent_audit_log_mutation();
REVOKE EXECUTE ON FUNCTION public.fn_prevent_audit_log_mutation() FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.audit_logs FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_audit_binance_accounts ON public.binance_accounts;
CREATE TRIGGER trg_audit_binance_accounts
  AFTER INSERT OR UPDATE OR DELETE ON public.binance_accounts
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_rate_board_configs ON public.rate_board_configs;
CREATE TRIGGER trg_audit_rate_board_configs
  AFTER INSERT OR UPDATE OR DELETE ON public.rate_board_configs
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_rate_board_barinas ON public.rate_board_barinas;
CREATE TRIGGER trg_audit_rate_board_barinas
  AFTER INSERT OR UPDATE OR DELETE ON public.rate_board_barinas
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_rate_board_snapshots ON public.rate_board_snapshots;
CREATE TRIGGER trg_audit_rate_board_snapshots
  AFTER INSERT OR UPDATE OR DELETE ON public.rate_board_snapshots
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

CREATE OR REPLACE FUNCTION public.fn_audit_cutoff_transition_reason()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status
     AND NULLIF(BTRIM(COALESCE(current_setting('app.audit_reason', true), '')), '') IS NULL THEN
    PERFORM set_config(
      'app.audit_reason',
      CASE NEW.status
        WHEN 'CERRADO' THEN 'Cierre de corte'
        WHEN 'REABIERTO' THEN 'Reapertura de corte'
        ELSE 'Cambio de estado del corte'
      END,
      true
    );
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_cutoff_transition_reason ON public.cutoffs;
CREATE TRIGGER trg_audit_cutoff_transition_reason
  BEFORE UPDATE ON public.cutoffs
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_cutoff_transition_reason();
REVOKE EXECUTE ON FUNCTION public.fn_audit_cutoff_transition_reason() FROM PUBLIC, anon, authenticated;

-- 4. Todas las escrituras manuales de tasas pasan por RPC y exigen motivo.
REVOKE INSERT, UPDATE, DELETE ON public.daily_rates FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.daily_rates TO authenticated;

CREATE OR REPLACE FUNCTION public.upsert_daily_rate(
  p_rate_date DATE,
  p_account_code TEXT,
  p_manual_usdt_rate NUMERIC(14, 4),
  p_reason TEXT
)
RETURNS public.daily_rates
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_rate public.daily_rates%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden modificar tasas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_rate_date IS NULL OR NULLIF(BTRIM(p_account_code), '') IS NULL
     OR p_manual_usdt_rate IS NULL OR p_manual_usdt_rate <= 0 THEN
    RAISE EXCEPTION 'Fecha, cuenta y tasa mayor que cero son obligatorias.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo del cambio de tasa es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.binance_accounts
    WHERE code = p_account_code AND is_active
  ) THEN
    RAISE EXCEPTION 'La cuenta % no existe o esta inactiva.', p_account_code
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  VALUES (p_rate_date, p_account_code, p_manual_usdt_rate, auth.uid())
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET
    manual_usdt_rate = EXCLUDED.manual_usdt_rate,
    updated_by = auth.uid(),
    updated_at = NOW()
  RETURNING * INTO v_rate;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_rate;
END;
$$;

REVOKE ALL ON FUNCTION public.upsert_daily_rate(DATE, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsert_daily_rate(DATE, TEXT, NUMERIC, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.save_rate_board(
  p_rate_date DATE,
  p_bs_rate NUMERIC(14, 4),
  p_countries JSONB,
  p_barinas JSONB,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_snapshot_id UUID;
  v_country_count INTEGER;
  v_barinas_count INTEGER;
  v_expected_countries INTEGER;
  v_expected_barinas INTEGER;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden guardar el tablero de tasas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_rate_date IS NULL OR p_bs_rate IS NULL OR p_bs_rate <= 0 THEN
    RAISE EXCEPTION 'La fecha y la tasa Bs mayor que cero son obligatorias.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_countries IS NULL OR p_barinas IS NULL
     OR jsonb_typeof(p_countries) <> 'array'
     OR jsonb_typeof(p_barinas) <> 'array' THEN
    RAISE EXCEPTION 'Los datos de paises y Barinas deben ser arreglos JSON.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo del cambio de tasas es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*) INTO v_country_count
  FROM jsonb_to_recordset(p_countries) AS x(
    id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
  );
  SELECT COUNT(*) INTO v_barinas_count
  FROM jsonb_to_recordset(p_barinas) AS x(id UUID, margin_pct NUMERIC, actual_rate NUMERIC);
  SELECT COUNT(*) INTO v_expected_countries FROM public.rate_board_configs;
  SELECT COUNT(*) INTO v_expected_barinas FROM public.rate_board_barinas;

  IF v_country_count <> v_expected_countries OR v_barinas_count <> v_expected_barinas
     OR (SELECT COUNT(DISTINCT id) FROM jsonb_to_recordset(p_countries) AS x(id UUID)) <> v_country_count
     OR (SELECT COUNT(DISTINCT id) FROM jsonb_to_recordset(p_barinas) AS x(id UUID)) <> v_barinas_count THEN
    RAISE EXCEPTION 'El tablero enviado no coincide con la configuracion vigente.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(p_countries) AS x(
      id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
    )
    LEFT JOIN public.rate_board_configs c ON c.id = x.id AND c.account_code = x.account_code
    WHERE c.id IS NULL OR x.margin_pct IS NULL
      OR (c.row_group <> 'DIRECT_BS' AND (x.usdt_rate IS NULL OR x.usdt_rate <= 0))
  ) OR EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(p_barinas) AS x(id UUID, margin_pct NUMERIC, actual_rate NUMERIC)
    LEFT JOIN public.rate_board_barinas b ON b.id = x.id
    WHERE b.id IS NULL OR x.margin_pct IS NULL OR x.actual_rate IS NULL OR x.actual_rate < 0
  ) THEN
    RAISE EXCEPTION 'El tablero contiene identificadores o valores invalidos.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  VALUES (p_rate_date, 'VES', p_bs_rate, auth.uid())
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET
    manual_usdt_rate = EXCLUDED.manual_usdt_rate,
    updated_by = auth.uid(),
    updated_at = NOW();

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  SELECT p_rate_date, x.account_code, x.usdt_rate, auth.uid()
  FROM jsonb_to_recordset(p_countries) AS x(
    id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
  )
  JOIN public.rate_board_configs c ON c.id = x.id
  WHERE c.row_group <> 'DIRECT_BS'
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET
    manual_usdt_rate = EXCLUDED.manual_usdt_rate,
    updated_by = auth.uid(),
    updated_at = NOW();

  UPDATE public.rate_board_configs c
  SET margin_pct = x.margin_pct
  FROM jsonb_to_recordset(p_countries) AS x(
    id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
  )
  WHERE c.id = x.id AND c.account_code = x.account_code;

  UPDATE public.rate_board_barinas b
  SET margin_pct = x.margin_pct, actual_rate = x.actual_rate
  FROM jsonb_to_recordset(p_barinas) AS x(id UUID, margin_pct NUMERIC, actual_rate NUMERIC)
  WHERE b.id = x.id;

  INSERT INTO public.rate_board_snapshots (
    rate_date, bs_rate, countries_snapshot, barinas_snapshot, saved_by
  ) VALUES (
    p_rate_date, p_bs_rate, p_countries, p_barinas, auth.uid()
  )
  RETURNING id INTO v_snapshot_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_snapshot_id;
END;
$$;

REVOKE ALL ON FUNCTION public.save_rate_board(DATE, NUMERIC, JSONB, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_rate_board(DATE, NUMERIC, JSONB, JSONB, TEXT) TO authenticated;
DROP FUNCTION IF EXISTS public.save_rate_board(DATE, NUMERIC, JSONB, JSONB);

-- 5. Permitir correcciones autorizadas después del cierre, sin alterar snapshots.
CREATE OR REPLACE FUNCTION public.fn_protect_dates_and_closed_cutoff()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff_status TEXT;
  v_reason TEXT;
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
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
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
    IF NEW.entered_at IS DISTINCT FROM OLD.entered_at
       OR NEW.entered_by IS DISTINCT FROM OLD.entered_by THEN
      RAISE EXCEPTION 'entered_at y entered_by son inmutables';
    END IF;
    v_reason := NULLIF(BTRIM(COALESCE(current_setting('app.audit_reason', true), '')), '');

    IF OLD.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = OLD.cutoff_id;
      IF v_cutoff_status = 'CERRADO' THEN
        IF v_role IN ('admin', 'operador_control') AND v_reason IS NOT NULL THEN
          RETURN NEW;
        END IF;
        IF TG_TABLE_NAME = 'remittance_orders'
           AND OLD.receivable_status = 'PENDING'
           AND NEW.receivable_status = 'COLLECTED'
           AND (to_jsonb(NEW) - 'receivable_status') = (to_jsonb(OLD) - 'receivable_status') THEN
          RETURN NEW;
        END IF;
        RAISE EXCEPTION 'Para corregir un registro de corte CERRADO se requiere motivo y rol Control/Admin';
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL AND NEW.cutoff_id IS DISTINCT FROM OLD.cutoff_id THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte destino % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede asignar un registro a un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.fn_protect_dates_and_closed_cutoff() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.update_cash_ledger_entry(
  p_entry_id UUID,
  p_amount NUMERIC(14,4),
  p_owner_account_id UUID DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.cash_ledger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_entry public.cash_ledger%ROWTYPE;
  v_updated public.cash_ledger%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden editar movimientos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de edicion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_entry
  FROM public.cash_ledger
  WHERE id = p_entry_id
  FOR UPDATE;
  IF NOT FOUND OR v_entry.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Movimiento activo no encontrado (id=%).', p_entry_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_entry.entry_type = 'INGRESO' AND v_entry.order_id IS NOT NULL THEN
    RAISE EXCEPTION 'Edite el monto de una orden desde la orden vinculada.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.cash_ledger
  SET
    amount = p_amount,
    owner_account_id = COALESCE(p_owner_account_id, owner_account_id),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    category = COALESCE(NULLIF(BTRIM(p_category), ''), category),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_entry_id
  RETURNING * INTO v_updated;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.update_remittance_order(
  p_order_id UUID,
  p_origin_owner_account_id UUID DEFAULT NULL,
  p_amount_received_origin NUMERIC(14,4) DEFAULT NULL,
  p_amount_to_deliver_dest NUMERIC(14,4) DEFAULT NULL,
  p_bot_quote_value NUMERIC(14,6) DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.remittance_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_order public.remittance_orders%ROWTYPE;
  v_updated public.remittance_orders%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden editar ordenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0
     OR p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos de origen y destino deben ser mayores a 0.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de edicion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_bot_quote_value IS NOT NULL
     AND (p_bot_quote_value < 0 OR (v_order.bot_quote_mode = 'RATE' AND p_bot_quote_value <= 0)) THEN
    RAISE EXCEPTION 'El valor no puede ser negativo y una tasa debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.remittance_orders
  SET
    origin_owner_account_id = COALESCE(p_origin_owner_account_id, origin_owner_account_id),
    amount_received_origin = p_amount_received_origin,
    amount_to_deliver_dest = p_amount_to_deliver_dest,
    bot_quote_value = COALESCE(p_bot_quote_value, bot_quote_value),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_order_id
  RETURNING * INTO v_updated;

  UPDATE public.cash_ledger
  SET
    amount = v_updated.amount_received_origin,
    owner_account_id = v_updated.origin_owner_account_id,
    voucher_date = v_updated.voucher_date,
    processed_date = v_updated.processed_date,
    notes = COALESCE(v_updated.notes, notes)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE'
    AND deleted_at IS NULL;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.soft_delete_cash_income(
  p_entry_id UUID,
  p_reason TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_entry public.cash_ledger%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden anular ingresos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de anulacion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_entry
  FROM public.cash_ledger
  WHERE id = p_entry_id
  FOR UPDATE;
  IF NOT FOUND OR v_entry.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Ingreso activo no encontrado (id=%).', p_entry_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_entry.entry_type <> 'INGRESO'
     OR v_entry.order_id IS NOT NULL
     OR v_entry.category NOT IN ('AJUSTE', 'ENTRADA_JEFE') THEN
    RAISE EXCEPTION 'Solo se pueden anular ingresos manuales no vinculados.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.cash_ledger
  SET deleted_at = NOW(), deleted_by = auth.uid(), deleted_reason = BTRIM(p_reason)
  WHERE id = p_entry_id;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.soft_delete_cash_income(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.soft_delete_cash_income(UUID, TEXT) TO authenticated;

-- 6. El ciclo existente de cuentas por cobrar mantiene actor/razon en la bitacora.
CREATE OR REPLACE FUNCTION public.fn_audit_receivable_transition_reason()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.receivable_status IS DISTINCT FROM OLD.receivable_status
     AND NULLIF(BTRIM(COALESCE(current_setting('app.audit_reason', true), '')), '') IS NULL THEN
    PERFORM set_config('app.audit_reason', 'Cobro de cuenta por cobrar', true);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_receivable_transition_reason ON public.remittance_orders;
CREATE TRIGGER trg_audit_receivable_transition_reason
  BEFORE UPDATE ON public.remittance_orders
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_receivable_transition_reason();
REVOKE EXECUTE ON FUNCTION public.fn_audit_receivable_transition_reason() FROM PUBLIC, anon, authenticated;

-- 7. Reportes de rentabilidad: lectura autenticada completa, solo lectura.
CREATE OR REPLACE VIEW public.v_order_profitability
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
    ROUND(o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date), 4) AS usdt_in,
    ROUND(o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date), 4) AS usdt_out,
    COALESCE((
      SELECT ROUND(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 4)
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category = 'GASTO_BANCARIO'
        AND cl.deleted_at IS NULL
    ), 0.0000) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs')
)
SELECT
  oc.order_id, oc.operation_date, oc.cutoff_period, oc.voucher_date, oc.processed_date,
  oc.entered_at, oc.cutoff_id, oc.origin_account, oc.destination_account,
  oc.bot_quote_mode, oc.bot_quote_value, oc.amount_received_origin, oc.amount_to_deliver_dest,
  oc.status, oc.origin_usdt_rate, oc.dest_usdt_rate, oc.usdt_in, oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 4) AS gross_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 4) AS net_order_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS net_order_margin_pct,
  oc.created_by, oc.created_at
FROM order_calc oc;

ALTER VIEW public.v_order_profitability SET (security_invoker = false);
REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;

CREATE OR REPLACE VIEW public.v_daily_net_profit
AS
WITH daily_orders AS (
  SELECT v.processed_date AS operation_date, v.processed_date, v.cutoff_period, v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT cl.processed_date AS operation_date, cl.processed_date, cl.cutoff_period, cl.cutoff_id,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
      FILTER (WHERE cl.category = 'GASTO_BANCARIO'), 0), 4) AS total_bank_fees_usdt,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
      FILTER (WHERE cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')), 0), 4)
      AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.entry_type = 'EGRESO'
    AND cl.deleted_at IS NULL
    AND cl.category IN ('GASTO_BANCARIO', 'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT COALESCE(o.operation_date, e.operation_date) AS operation_date,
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
    ON o.processed_date = e.processed_date
   AND o.cutoff_period = e.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM e.cutoff_id
)
SELECT c.operation_date, c.processed_date, c.cutoff_period, c.cutoff_id,
  c.orders_count, c.volume_usdt, c.gross_profit_usdt, c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt, 4) AS net_profit_usdt,
  CASE WHEN c.volume_usdt > 0 THEN ROUND(
    ((c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt) / c.volume_usdt) * 100, 2
  ) ELSE 0.00 END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs');

ALTER VIEW public.v_daily_net_profit SET (security_invoker = false);
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

CREATE OR REPLACE VIEW public.v_reporting_cutoffs
AS
SELECT id, name, start_date, end_date, status
FROM public.cutoffs
WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs');

ALTER VIEW public.v_reporting_cutoffs SET (security_invoker = false);
REVOKE ALL ON public.v_reporting_cutoffs FROM PUBLIC, anon;
GRANT SELECT ON public.v_reporting_cutoffs TO authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_audit_log_changes() FROM PUBLIC, anon, authenticated;
