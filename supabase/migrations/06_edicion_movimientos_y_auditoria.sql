-- ============================================================================
-- Migración 06: Edición de Movimientos y Auditoría Humanizada
-- Idempotente y segura para re-ejecución.
-- ============================================================================

-- 1. Columna reason en public.audit_logs
ALTER TABLE public.audit_logs
  ADD COLUMN IF NOT EXISTS reason TEXT;

-- 2. Actualizar trigger universal de auditoría para capturar app.audit_reason
CREATE OR REPLACE FUNCTION public.fn_audit_log_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_reason TEXT;
BEGIN
  v_reason := NULLIF(TRIM(COALESCE(current_setting('app.audit_reason', true), '')), '');

  IF (TG_OP = 'INSERT') THEN
    INSERT INTO public.audit_logs (user_id, tabla, accion, reason, datos_anteriores, datos_nuevos)
    VALUES (auth.uid(), TG_TABLE_NAME, 'INSERT', v_reason, NULL, to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'UPDATE') THEN
    INSERT INTO public.audit_logs (user_id, tabla, accion, reason, datos_anteriores, datos_nuevos)
    VALUES (auth.uid(), TG_TABLE_NAME, 'UPDATE', v_reason, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'DELETE') THEN
    INSERT INTO public.audit_logs (user_id, tabla, accion, reason, datos_anteriores, datos_nuevos)
    VALUES (auth.uid(), TG_TABLE_NAME, 'DELETE', v_reason, to_jsonb(OLD), NULL);
    RETURN OLD;
  END IF;
  RETURN NULL;
END;
$$;

-- 3. RPC: public.update_cash_ledger_entry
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
  v_role TEXT;
  v_entry public.cash_ledger%ROWTYPE;
  v_cutoff_status TEXT;
  v_updated public.cash_ledger%ROWTYPE;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden editar movimientos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF TRIM(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'El motivo de edición (p_reason) es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
  INTO v_entry
  FROM public.cash_ledger
  WHERE id = p_entry_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Movimiento no encontrado (id=%).', p_entry_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_entry.cutoff_id IS NOT NULL THEN
    SELECT status
    INTO v_cutoff_status
    FROM public.cutoffs
    WHERE id = v_entry.cutoff_id;

    IF v_cutoff_status = 'CERRADO' THEN
      RAISE EXCEPTION 'No se puede editar un movimiento perteneciente a un corte CERRADO.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  PERFORM set_config('app.audit_reason', TRIM(p_reason), true);

  UPDATE public.cash_ledger
  SET
    amount = p_amount,
    owner_account_id = COALESCE(p_owner_account_id, owner_account_id),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    category = COALESCE(NULLIF(TRIM(p_category), ''), category),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_entry_id
  RETURNING * INTO v_updated;

  PERFORM set_config('app.audit_reason', '', true);

  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT) TO authenticated;

-- 4. RPC: public.update_remittance_order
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
  v_role TEXT;
  v_order public.remittance_orders%ROWTYPE;
  v_cutoff_status TEXT;
  v_updated public.remittance_orders%ROWTYPE;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden editar órdenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0 THEN
    RAISE EXCEPTION 'El monto recibido en origen debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
    RAISE EXCEPTION 'El monto a entregar en destino debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF TRIM(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'El motivo de edición (p_reason) es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
  INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_order.cutoff_id IS NOT NULL THEN
    SELECT status
    INTO v_cutoff_status
    FROM public.cutoffs
    WHERE id = v_order.cutoff_id;

    IF v_cutoff_status = 'CERRADO' THEN
      RAISE EXCEPTION 'No se puede editar una orden perteneciente a un corte CERRADO.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  PERFORM set_config('app.audit_reason', TRIM(p_reason), true);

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

  -- Sincronizar el movimiento automático ORDEN_CLIENTE (INGRESO) en cash_ledger
  UPDATE public.cash_ledger
  SET
    amount = v_updated.amount_received_origin,
    owner_account_id = v_updated.origin_owner_account_id,
    voucher_date = v_updated.voucher_date,
    processed_date = v_updated.processed_date,
    notes = COALESCE(v_updated.notes, notes)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE';

  PERFORM set_config('app.audit_reason', '', true);

  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT) TO authenticated;

-- 5. Vista humanizada de auditoría: public.v_audit_logs_humanized
CREATE OR REPLACE VIEW public.v_audit_logs_humanized
WITH (security_invoker = true) AS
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
  al.created_at
FROM public.audit_logs al
LEFT JOIN public.profiles p ON p.id = al.user_id;

REVOKE ALL ON public.v_audit_logs_humanized FROM PUBLIC, anon;
GRANT SELECT ON public.v_audit_logs_humanized TO authenticated;
