-- ============================================================================
-- Migración 14 — Delivery ATC + Catálogo de Servicios (feature 14-delivery-atc-servicios)
-- Modo KISS: sin vinculación por FK a monedas; el delivery se registra como
-- dato de la orden (cuenta por pagar, solo registro) + catálogo referencial.
-- Idempotente: puede re-ejecutarse sin efectos secundarios.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Capa de Dominio: catálogo público.services
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.services (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL UNIQUE,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.services ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 2. Capa de Seguridad (RLS): SELECT operativo, escritura solo admin
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "services_select_by_role" ON public.services;
CREATE POLICY "services_select_by_role"
  ON public.services FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'atencion_cliente', 'operador_bs', 'operador_control')
  );

DROP POLICY IF EXISTS "services_write_admin" ON public.services;
CREATE POLICY "services_write_admin"
  ON public.services FOR ALL
  TO authenticated
  USING (public.current_user_role() = 'admin')
  WITH CHECK (public.current_user_role() = 'admin');

-- ----------------------------------------------------------------------------
-- 3. Capa de Auditoría: trigger genérico sobre services
-- ----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_audit_services ON public.services;
CREATE TRIGGER trg_audit_services
  AFTER INSERT OR UPDATE OR DELETE ON public.services
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- ----------------------------------------------------------------------------
-- 4. Seed mínimo (idempotente): servicio Delivery
-- ----------------------------------------------------------------------------
INSERT INTO public.services (name)
VALUES ('Delivery')
ON CONFLICT (name) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 5. Capa de Dominio: columnas de delivery en remittance_orders
--    (cuenta por pagar = solo registro; sin tabla accounts_payable)
-- ----------------------------------------------------------------------------
ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS delivery_service_id UUID
    REFERENCES public.services(id) ON DELETE RESTRICT;

ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS delivery_usdt_cost NUMERIC(14, 4)
    CONSTRAINT chk_remittance_orders_delivery_cost_positive
    CHECK (delivery_usdt_cost IS NULL OR delivery_usdt_cost > 0);

-- ----------------------------------------------------------------------------
-- 6. RPC extendida: register_control_remittance con delivery opcional.
--    Parámetros nuevos al final con DEFAULT NULL → compatibilidad hacia atrás.
-- ----------------------------------------------------------------------------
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
  p_bot_quote_value NUMERIC(14, 4),
  p_calculation_mode TEXT,
  p_amount_received_origin NUMERIC(14, 4),
  p_amount_to_deliver_dest NUMERIC(14, 4),
  p_notes TEXT,
  p_delivery_service_id UUID DEFAULT NULL,
  p_delivery_usdt_amount NUMERIC(14, 4) DEFAULT NULL
)
RETURNS TABLE (
  order_id UUID,
  amount_received_origin NUMERIC(14, 4),
  amount_to_deliver_dest NUMERIC(14, 4),
  calculation_mode TEXT,
  receivable_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_origin_ves_operation TEXT;
  v_owner_code TEXT;
  v_mode TEXT;
  v_amount_origin NUMERIC(14, 4);
  v_amount_dest NUMERIC(14, 4);
  v_order_id UUID;
  v_receivable_status TEXT;
  v_payout_entry_id UUID;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar remesas Control.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_operation_date IS NULL OR p_cutoff_period IS NULL OR p_voucher_date IS NULL THEN
    RAISE EXCEPTION 'operation_date, cutoff_period y voucher_date son obligatorios.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_origin_account IS NULL OR p_destination_account IS NULL
     OR p_origin_account = p_destination_account THEN
    RAISE EXCEPTION 'Las cuentas origen y destino deben existir y ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT ba.ves_operation INTO v_origin_ves_operation
  FROM public.binance_accounts ba
  WHERE ba.code = p_origin_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_origin_account
      USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM 1 FROM public.binance_accounts ba WHERE ba.code = p_destination_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_destination_account
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_bot_quote_mode IS NULL OR p_bot_quote_mode NOT IN ('RATE', 'FIXED_FEE', 'PERCENTAGE') THEN
    RAISE EXCEPTION 'Modo de cotización inválido: %.', p_bot_quote_mode
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_bot_quote_value IS NULL OR p_bot_quote_value < 0
     OR (p_bot_quote_mode = 'RATE' AND p_bot_quote_value <= 0) THEN
    RAISE EXCEPTION 'El valor de RATE debe ser mayor que cero; los demás modos no pueden ser negativos.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_mode := UPPER(BTRIM(COALESCE(p_calculation_mode, '')));
  IF v_mode NOT IN ('NORMAL', 'INVERSE') THEN
    RAISE EXCEPTION 'calculation_mode debe ser NORMAL o INVERSE.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_mode = 'INVERSE' AND p_destination_account <> 'VES' THEN
    RAISE EXCEPTION 'El modo INVERSE solo admite cuenta destino VES.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_origin_owner_account_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Cuenta receptora por dueño no encontrada (%).', p_origin_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;
    IF v_owner_code <> p_origin_account
       AND NOT (v_owner_code = 'USD' AND p_origin_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (%) pertenece a % y no coincide con la moneda origen (%).',
        p_origin_owner_account_id, v_owner_code, p_origin_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- Validación de delivery (opcional, KISS: sin vinculación a monedas)
  IF p_delivery_service_id IS NOT NULL OR p_delivery_usdt_amount IS NOT NULL THEN
    IF p_delivery_usdt_amount IS NULL OR p_delivery_usdt_amount <= 0 THEN
      RAISE EXCEPTION 'El costo USDT del delivery debe ser mayor que cero cuando se indica delivery.'
        USING ERRCODE = 'check_violation';
    END IF;
    IF p_delivery_service_id IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM public.services s
        WHERE s.id = p_delivery_service_id AND s.is_active
      ) THEN
        RAISE EXCEPTION 'Servicio de delivery no encontrado o inactivo (%).', p_delivery_service_id
          USING ERRCODE = 'no_data_found';
      END IF;
    END IF;
  END IF;

  IF v_mode = 'NORMAL' THEN
    IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0 THEN
      RAISE EXCEPTION 'El monto recibido en origen debe ser mayor que cero.'
        USING ERRCODE = 'check_violation';
    END IF;
    v_amount_origin := p_amount_received_origin;
    IF p_bot_quote_mode = 'RATE' THEN
      IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
        v_amount_dest := ROUND(v_amount_origin / p_bot_quote_value, 4);
      ELSE
        v_amount_dest := ROUND(v_amount_origin * p_bot_quote_value, 4);
      END IF;
    ELSE
      IF p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
        RAISE EXCEPTION 'El monto a entregar en destino debe ser mayor que cero.'
          USING ERRCODE = 'check_violation';
      END IF;
      v_amount_dest := p_amount_to_deliver_dest;
    END IF;
  ELSE
    IF p_bot_quote_mode <> 'RATE' THEN
      RAISE EXCEPTION 'El modo INVERSE solo es válido para RATE.'
        USING ERRCODE = 'check_violation';
    END IF;
    IF p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
      RAISE EXCEPTION 'El monto a entregar en destino debe ser mayor que cero.'
        USING ERRCODE = 'check_violation';
    END IF;
    v_amount_dest := p_amount_to_deliver_dest;
    IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
      v_amount_origin := ROUND(v_amount_dest * p_bot_quote_value, 4);
    ELSE
      v_amount_origin := ROUND(v_amount_dest / p_bot_quote_value, 4);
    END IF;
  END IF;
  IF v_amount_origin IS NULL OR v_amount_origin <= 0
     OR v_amount_dest IS NULL OR v_amount_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos calculados deben ser mayores que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_receivable_status := CASE
    WHEN v_mode = 'INVERSE' THEN 'PENDING'
    ELSE 'NOT_APPLICABLE'
  END;

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    origin_account, destination_account, origin_owner_account_id, bot_quote_mode,
    bot_quote_value, calculation_mode, receivable_status, amount_received_origin,
    amount_to_deliver_dest, notes, delivery_service_id, delivery_usdt_cost, created_by
  ) VALUES (
    p_operation_date, p_cutoff_period, p_voucher_date, CURRENT_DATE, NOW(), auth.uid(),
    p_origin_account, p_destination_account, p_origin_owner_account_id, p_bot_quote_mode,
    p_bot_quote_value, v_mode, v_receivable_status, v_amount_origin, v_amount_dest, p_notes,
    p_delivery_service_id, p_delivery_usdt_amount, auth.uid()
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
    )
    RETURNING id INTO v_payout_entry_id;
  END IF;

  RETURN QUERY SELECT v_order_id, v_amount_origin, v_amount_dest, v_mode, v_receivable_status;
END;
$$;

REVOKE ALL ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT, UUID, NUMERIC
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT, UUID, NUMERIC
) TO authenticated;

-- ----------------------------------------------------------------------------
-- Rollback (referencial, ejecutar manualmente si se requiere revertir):
--   DROP FUNCTION IF EXISTS public.register_control_remittance(
--     DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT, UUID, NUMERIC);
--   -- re-crear la firma de 12 parámetros desde la migración 09
--   ALTER TABLE public.remittance_orders DROP COLUMN IF EXISTS delivery_usdt_cost;
--   ALTER TABLE public.remittance_orders DROP COLUMN IF EXISTS delivery_service_id;
--   DROP TABLE IF EXISTS public.services;
-- ----------------------------------------------------------------------------