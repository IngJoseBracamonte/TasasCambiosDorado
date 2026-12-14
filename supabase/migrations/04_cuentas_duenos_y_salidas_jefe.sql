-- ============================================================================
-- MIGRACIÓN 04: Cuentas por Dueño en Órdenes/Pagos/P2P, Moneda ARS,
--               Salidas Jefe/Control y Traspasos Internos
-- Feature: 04-cuentas-duenos-y-salidas-jefe-control
-- Idempotente para aplicar sobre BD viva
-- ============================================================================

-- 1. Seed idempotente de Pesos Argentinos (ARS) en public.binance_accounts
INSERT INTO public.binance_accounts (code, name, ves_operation, default_usdt_rate)
VALUES ('ARS', 'Pesos Argentinos (ARS)', 'DIVIDE', 1200.0000)
ON CONFLICT (code) DO NOTHING;

-- 2. Columna origin_owner_account_id en public.remittance_orders (nullable = Sin Dueño)
ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS origin_owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_remittance_orders_origin_owner_account
  ON public.remittance_orders (origin_owner_account_id);

-- 3. Actualizar fn_order_auto_cash_ingreso() para propagar origin_owner_account_id y validar moneda
CREATE OR REPLACE FUNCTION public.fn_order_auto_cash_ingreso()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_owner_account_code TEXT;
BEGIN
  IF NEW.origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code
    INTO v_owner_account_code
    FROM public.owner_accounts oa
    WHERE oa.id = NEW.origin_owner_account_id;

    IF v_owner_account_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta receptora por dueño no encontrada (origin_owner_account_id=%).', NEW.origin_owner_account_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF v_owner_account_code <> NEW.origin_account
       AND NOT (v_owner_account_code = 'USD' AND NEW.origin_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (%) pertenece a la moneda % y no coincide con la moneda origen de la orden (%).',
        NEW.origin_owner_account_id, v_owner_account_code, NEW.origin_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_at,
    entered_by,
    cutoff_id,
    account_code,
    owner_account_id,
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
    NEW.origin_owner_account_id,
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

REVOKE EXECUTE ON FUNCTION public.fn_order_auto_cash_ingreso() FROM PUBLIC, anon, authenticated;

-- 4. Ampliar categorías permitidas en public.cash_ledger (impacto 0 en utilidad comercial)
DO $$
DECLARE
  v_conname TEXT;
BEGIN
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.cash_ledger'::regclass
      AND c.contype = 'c'
      AND a.attname = 'category'
      AND c.conname NOT IN ('chk_cash_ledger_usdt_pair', 'chk_cash_ledger_bank_fee_egreso', 'chk_cash_ledger_payout_egreso')
  LOOP
    EXECUTE format('ALTER TABLE public.cash_ledger DROP CONSTRAINT IF EXISTS %I', v_conname);
  END LOOP;

  ALTER TABLE public.cash_ledger DROP CONSTRAINT IF EXISTS chk_cash_ledger_category;
  ALTER TABLE public.cash_ledger DROP CONSTRAINT IF EXISTS chk_cash_ledger_salidas_egreso;
  ALTER TABLE public.cash_ledger DROP CONSTRAINT IF EXISTS chk_cash_ledger_entrada_jefe_ingreso;

  ALTER TABLE public.cash_ledger
    ADD CONSTRAINT chk_cash_ledger_category
    CHECK (
      category IN (
        'ORDEN_CLIENTE',
        'PAGO_VES',
        'PAGO_PAIS',
        'P2P_USDT',
        'GASTO_BANCARIO',
        'AJUSTE',
        'SALIDA_JEFE',
        'SALIDA_CONTROL',
        'ENTRADA_JEFE',
        'TRASPASO_CUENTA'
      )
    );

  ALTER TABLE public.cash_ledger
    ADD CONSTRAINT chk_cash_ledger_salidas_egreso
    CHECK (category NOT IN ('SALIDA_JEFE', 'SALIDA_CONTROL') OR entry_type = 'EGRESO');

  ALTER TABLE public.cash_ledger
    ADD CONSTRAINT chk_cash_ledger_entrada_jefe_ingreso
    CHECK (category <> 'ENTRADA_JEFE' OR entry_type = 'INGRESO');
END $$;

-- 5. Actualizar public.register_p2p_conversion con p_owner_account_id y p_usdt_owner_account_id
DROP FUNCTION IF EXISTS public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT);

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
)
RETURNS TABLE (
  currency_entry_id UUID,
  usdt_entry_id UUID,
  implied_usdt_rate NUMERIC(14, 4)
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_currency_entry_type TEXT;
  v_usdt_entry_type TEXT;
  v_currency_id UUID;
  v_usdt_id UUID;
  v_owner_code TEXT;
  v_usdt_owner_code TEXT;
BEGIN
  v_role := public.current_user_role();
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar conversiones P2P.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_currency_account IS NULL OR p_currency_account = 'USDT' THEN
    RAISE EXCEPTION 'p_currency_account debe ser una moneda operativa distinta de USDT.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_direction NOT IN ('TO_USDT', 'FROM_USDT') THEN
    RAISE EXCEPTION 'p_direction inválida (%): use TO_USDT o FROM_USDT.', p_direction
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_currency_amount IS NULL OR p_currency_amount <= 0 OR p_usdt_amount IS NULL OR p_usdt_amount <= 0 THEN
    RAISE EXCEPTION 'Los montos de conversión P2P deben ser estrictamente mayores que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_owner_account_id;

    IF v_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta por dueño no encontrada (p_owner_account_id=%).', p_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;

    IF v_owner_code <> p_currency_account
       AND NOT (v_owner_code = 'USD' AND p_currency_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta por dueño (%) pertenece a % y no coincide con %.',
        p_owner_account_id, v_owner_code, p_currency_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF p_usdt_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_usdt_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_usdt_owner_account_id;

    IF v_usdt_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta USDT por dueño no encontrada (p_usdt_owner_account_id=%).', p_usdt_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;

    IF v_usdt_owner_code <> 'USDT' THEN
      RAISE EXCEPTION 'La cuenta destino/origen USDT (%) pertenece a % y debe ser USDT.',
        p_usdt_owner_account_id, v_usdt_owner_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF p_direction = 'TO_USDT' THEN
    v_currency_entry_type := 'EGRESO';
    v_usdt_entry_type := 'INGRESO';
  ELSE
    v_currency_entry_type := 'INGRESO';
    v_usdt_entry_type := 'EGRESO';
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    usdt_pair_amount,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    p_cutoff_period,
    p_currency_account,
    p_owner_account_id,
    v_currency_entry_type,
    'P2P_USDT',
    p_currency_amount,
    p_usdt_amount,
    COALESCE(p_notes, format('Conversión P2P %s (%s)', p_currency_account, p_direction)),
    auth.uid()
  )
  RETURNING id INTO v_currency_id;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    usdt_pair_amount,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    p_cutoff_period,
    'USDT',
    p_usdt_owner_account_id,
    v_usdt_entry_type,
    'P2P_USDT',
    p_usdt_amount,
    NULL,
    COALESCE(p_notes, format('Contrapartida USDT P2P %s (%s)', p_currency_account, p_direction)),
    auth.uid()
  )
  RETURNING id INTO v_usdt_id;

  RETURN QUERY
  SELECT
    v_currency_id,
    v_usdt_id,
    ROUND(p_currency_amount / p_usdt_amount, 4);
END;
$$;

REVOKE ALL ON FUNCTION public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT, UUID, UUID) TO authenticated;

-- 6. Actualizar public.register_order_payout con p_owner_account_id
DROP FUNCTION IF EXISTS public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT);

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
)
RETURNS TABLE (
  payout_entry_id UUID,
  bank_fee_entry_id UUID,
  new_order_status TEXT,
  total_paid_dest NUMERIC(14, 4)
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_order public.remittance_orders%ROWTYPE;
  v_category TEXT;
  v_cutoff DATE;
  v_fee_account TEXT;
  v_payout_id UUID;
  v_fee_id UUID;
  v_status TEXT;
  v_total_paid NUMERIC(14, 4);
  v_owner_code TEXT;
BEGIN
  v_role := public.current_user_role();

  IF v_role NOT IN ('admin', 'operador_bs', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: rol % no autorizado para registrar pagos de órdenes.', COALESCE(v_role, 'anon')
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_payout_amount IS NULL OR p_payout_amount <= 0 THEN
    RAISE EXCEPTION 'p_payout_amount debe ser mayor que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF COALESCE(p_bank_fee_amount, 0) < 0 THEN
    RAISE EXCEPTION 'p_bank_fee_amount no puede ser negativo.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
  INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (order_id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_order.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'No se puede registrar un pago sobre una orden cancelada (order_id=%).', p_order_id
      USING ERRCODE = 'check_violation';
  END IF;

  -- Segregación estricta por destino: operador_bs solo VES; operador_control solo != VES; admin todos
  IF v_role = 'operador_bs' AND v_order.destination_account <> 'VES' THEN
    RAISE EXCEPTION 'Permiso denegado: operador_bs solo puede pagar órdenes con destino VES.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF v_role = 'operador_control' AND v_order.destination_account = 'VES' THEN
    RAISE EXCEPTION 'Permiso denegado: operador_control solo puede pagar órdenes con destino distinto de VES.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_owner_account_id;

    IF v_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta pagadora por dueño no encontrada (p_owner_account_id=%).', p_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;

    IF v_owner_code <> v_order.destination_account
       AND NOT (v_owner_code = 'USD' AND v_order.destination_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta pagadora (%) pertenece a % y no coincide con la moneda destino (%).',
        p_owner_account_id, v_owner_code, v_order.destination_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_category := CASE WHEN v_order.destination_account = 'VES' THEN 'PAGO_VES' ELSE 'PAGO_PAIS' END;
  v_cutoff := COALESCE(p_cutoff_period, v_order.cutoff_period);
  v_fee_account := COALESCE(p_bank_fee_account, v_order.destination_account);

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    order_id,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    v_cutoff,
    v_order.destination_account,
    p_owner_account_id,
    'EGRESO',
    v_category,
    p_payout_amount,
    p_order_id,
    COALESCE(p_notes, format('Pago %s de orden', v_order.destination_account)),
    auth.uid()
  )
  RETURNING id INTO v_payout_id;

  IF COALESCE(p_bank_fee_amount, 0) > 0 THEN
    INSERT INTO public.cash_ledger (
      operation_date,
      cutoff_period,
      account_code,
      owner_account_id,
      entry_type,
      category,
      amount,
      order_id,
      notes,
      created_by
    ) VALUES (
      p_operation_date,
      v_cutoff,
      v_fee_account,
      p_owner_account_id,
      'EGRESO',
      'GASTO_BANCARIO',
      p_bank_fee_amount,
      p_order_id,
      COALESCE(p_bank_fee_notes, 'Gasto bancario explícito asociado al pago'),
      auth.uid()
    )
    RETURNING id INTO v_fee_id;
  END IF;

  SELECT o.status
  INTO v_status
  FROM public.remittance_orders o
  WHERE o.id = p_order_id;

  SELECT COALESCE(SUM(cl.amount), 0)
  INTO v_total_paid
  FROM public.cash_ledger cl
  WHERE cl.order_id = p_order_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN ('PAGO_VES', 'PAGO_PAIS');

  RETURN QUERY
  SELECT v_payout_id, v_fee_id, v_status, v_total_paid;
END;
$$;

REVOKE ALL ON FUNCTION public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT, UUID) TO authenticated;

-- 7. Nueva RPC: public.register_internal_account_transfer (solo admin y operador_control)
CREATE OR REPLACE FUNCTION public.register_internal_account_transfer(
  p_from_owner_account_id UUID,
  p_to_owner_account_id UUID,
  p_amount NUMERIC(14, 4),
  p_processed_date DATE DEFAULT CURRENT_DATE,
  p_notes TEXT DEFAULT NULL,
  p_bank_fee_amount NUMERIC(14, 4) DEFAULT 0
)
RETURNS TABLE (
  out_entry_id UUID,
  in_entry_id UUID,
  bank_fee_entry_id UUID
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_from_acc public.owner_accounts%ROWTYPE;
  v_to_acc public.owner_accounts%ROWTYPE;
  v_date DATE;
  v_cutoff DATE;
  v_out_id UUID;
  v_in_id UUID;
  v_fee_id UUID;
BEGIN
  v_role := public.current_user_role();
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar traspasos internos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_from_owner_account_id IS NULL OR p_to_owner_account_id IS NULL THEN
    RAISE EXCEPTION 'Debe especificar cuenta origen y cuenta destino.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_from_owner_account_id = p_to_owner_account_id THEN
    RAISE EXCEPTION 'La cuenta origen y destino del traspaso deben ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto del traspaso debe ser mayor que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF COALESCE(p_bank_fee_amount, 0) < 0 THEN
    RAISE EXCEPTION 'p_bank_fee_amount no puede ser negativo.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_from_acc FROM public.owner_accounts WHERE id = p_from_owner_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_from_owner_account_id
      USING ERRCODE = 'no_data_found';
  END IF;

  SELECT * INTO v_to_acc FROM public.owner_accounts WHERE id = p_to_owner_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_to_owner_account_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_from_acc.account_code <> v_to_acc.account_code THEN
    RAISE EXCEPTION 'El traspaso interno requiere la misma moneda: origen=% vs destino=%.',
      v_from_acc.account_code, v_to_acc.account_code
      USING ERRCODE = 'check_violation';
  END IF;

  v_date := COALESCE(p_processed_date, CURRENT_DATE);
  v_cutoff := DATE_TRUNC('month', v_date)::DATE;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_by,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    notes,
    created_by
  ) VALUES (
    v_date,
    v_cutoff,
    v_date,
    v_date,
    auth.uid(),
    v_from_acc.account_code,
    p_from_owner_account_id,
    'EGRESO',
    'TRASPASO_CUENTA',
    p_amount,
    COALESCE(p_notes, format('Traspaso hacia %s (%s)', v_to_acc.account_name, v_to_acc.owner_name)),
    auth.uid()
  )
  RETURNING id INTO v_out_id;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_by,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    notes,
    created_by
  ) VALUES (
    v_date,
    v_cutoff,
    v_date,
    v_date,
    auth.uid(),
    v_to_acc.account_code,
    p_to_owner_account_id,
    'INGRESO',
    'TRASPASO_CUENTA',
    p_amount,
    COALESCE(p_notes, format('Traspaso desde %s (%s)', v_from_acc.account_name, v_from_acc.owner_name)),
    auth.uid()
  )
  RETURNING id INTO v_in_id;

  IF COALESCE(p_bank_fee_amount, 0) > 0 THEN
    INSERT INTO public.cash_ledger (
      operation_date,
      cutoff_period,
      voucher_date,
      processed_date,
      entered_by,
      account_code,
      owner_account_id,
      entry_type,
      category,
      amount,
      notes,
      created_by
    ) VALUES (
      v_date,
      v_cutoff,
      v_date,
      v_date,
      auth.uid(),
      v_from_acc.account_code,
      p_from_owner_account_id,
      'EGRESO',
      'GASTO_BANCARIO',
      p_bank_fee_amount,
      COALESCE(p_notes, format('Comisión bancaria por traspaso hacia %s', v_to_acc.account_name)),
      auth.uid()
    )
    RETURNING id INTO v_fee_id;
  END IF;

  RETURN QUERY
  SELECT v_out_id, v_in_id, v_fee_id;
END;
$$;

REVOKE ALL ON FUNCTION public.register_internal_account_transfer(UUID, UUID, NUMERIC, DATE, TEXT, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_internal_account_transfer(UUID, UUID, NUMERIC, DATE, TEXT, NUMERIC) TO authenticated;

-- 8. Nueva vista: public.v_unassigned_account_summary (Movimientos Sin Dueño / Fondos Jefe)
CREATE OR REPLACE VIEW public.v_unassigned_account_summary
WITH (security_invoker = true)
AS
SELECT
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_inflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'SALIDA_JEFE'), 0),
    4
  ) AS boss_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.owner_account_id IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.account_code;

REVOKE ALL ON public.v_unassigned_account_summary FROM PUBLIC, anon;
GRANT SELECT ON public.v_unassigned_account_summary TO authenticated;
