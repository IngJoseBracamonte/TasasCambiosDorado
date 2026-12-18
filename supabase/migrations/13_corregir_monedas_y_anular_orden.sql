-- ============================================================================
-- MIGRACIÓN 13: Corrección de monedas (origen/destino) y anulación de órdenes
-- Permite a admin y operador_control:
--   1. Cambiar la moneda origen y/o destino de una orden mal registrada.
--   2. Anular (eliminar lógicamente) una orden registrada por error.
-- Todo con motivo obligatorio y auditoría automática (trg_audit_*).
-- Regla de integridad: solo se permite si la orden no tiene movimientos de caja
-- adicionales al ingreso automático (pagos, cobros, gastos).
-- ============================================================================

DROP FUNCTION IF EXISTS public.update_remittance_order(
  UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT
);

CREATE OR REPLACE FUNCTION public.update_remittance_order(
  p_order_id UUID,
  p_origin_owner_account_id UUID DEFAULT NULL,
  p_amount_received_origin NUMERIC(14,4) DEFAULT NULL,
  p_amount_to_deliver_dest NUMERIC(14,4) DEFAULT NULL,
  p_bot_quote_value NUMERIC(14,6) DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_origin_account TEXT DEFAULT NULL,
  p_destination_account TEXT DEFAULT NULL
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
  v_new_origin TEXT;
  v_new_dest TEXT;
  v_owner_id UUID;
  v_owner_code TEXT;
  v_other_ledger_rows INTEGER;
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
  IF v_order.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'La orden esta anulada y no puede editarse.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_bot_quote_value IS NOT NULL
     AND (p_bot_quote_value < 0 OR (v_order.bot_quote_mode = 'RATE' AND p_bot_quote_value <= 0)) THEN
    RAISE EXCEPTION 'El valor no puede ser negativo y una tasa debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_new_origin := COALESCE(NULLIF(UPPER(BTRIM(p_origin_account)), ''), v_order.origin_account);
  v_new_dest := COALESCE(NULLIF(UPPER(BTRIM(p_destination_account)), ''), v_order.destination_account);

  IF v_new_origin = v_new_dest THEN
    RAISE EXCEPTION 'La moneda origen y destino deben ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_new_origin <> v_order.origin_account OR v_new_dest <> v_order.destination_account THEN
    IF v_order.calculation_mode = 'INVERSE' AND v_new_dest <> 'VES' THEN
      RAISE EXCEPTION 'Una orden en modo INVERSE solo admite destino VES.'
        USING ERRCODE = 'check_violation';
    END IF;

    SELECT COUNT(*) INTO v_other_ledger_rows
    FROM public.cash_ledger cl
    WHERE cl.order_id = p_order_id
      AND cl.deleted_at IS NULL
      AND NOT (cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE');
    IF v_other_ledger_rows > 0 THEN
      RAISE EXCEPTION 'No se puede cambiar la moneda: la orden ya tiene % movimiento(s) de caja (pagos/cobros). Anule esos movimientos primero.', v_other_ledger_rows
        USING ERRCODE = 'check_violation';
    END IF;

    IF v_new_origin <> v_order.origin_account THEN
      PERFORM 1 FROM public.binance_accounts ba
      WHERE ba.code = v_new_origin AND ba.is_active AND ba.can_receive;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'La moneda origen (%) no existe o no esta habilitada para recibir.', v_new_origin
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF v_new_dest <> v_order.destination_account THEN
      PERFORM 1 FROM public.binance_accounts ba
      WHERE ba.code = v_new_dest AND ba.is_active AND ba.can_send;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'La moneda destino (%) no existe o no esta habilitada para enviar.', v_new_dest
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  v_owner_id := COALESCE(p_origin_owner_account_id, v_order.origin_owner_account_id);
  IF v_owner_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa WHERE oa.id = v_owner_id;
    IF v_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta receptora no encontrada (id=%).', v_owner_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_owner_code <> v_new_origin
       AND NOT (v_owner_code = 'USD' AND v_new_origin LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (moneda %) no coincide con la moneda origen (%). Seleccione una cuenta receptora compatible.', v_owner_code, v_new_origin
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.remittance_orders
  SET
    origin_account = v_new_origin,
    destination_account = v_new_dest,
    origin_owner_account_id = v_owner_id,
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
    account_code = v_updated.origin_account,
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

REVOKE ALL ON FUNCTION public.update_remittance_order(
  UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT, TEXT, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_remittance_order(
  UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT, TEXT, TEXT
) TO authenticated;

-- Anulación lógica de una orden registrada por error
CREATE OR REPLACE FUNCTION public.cancel_remittance_order(
  p_order_id UUID,
  p_reason TEXT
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
  v_other_ledger_rows INTEGER;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden anular ordenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de anulacion es obligatorio.'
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
  IF v_order.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'La orden ya esta anulada.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*) INTO v_other_ledger_rows
  FROM public.cash_ledger cl
  WHERE cl.order_id = p_order_id
    AND cl.deleted_at IS NULL
    AND NOT (cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE');
  IF v_other_ledger_rows > 0 THEN
    RAISE EXCEPTION 'No se puede anular: la orden ya tiene % movimiento(s) de caja (pagos/cobros). Anule esos movimientos primero.', v_other_ledger_rows
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  UPDATE public.cash_ledger
  SET deleted_at = NOW(), deleted_by = auth.uid(), deleted_reason = BTRIM(p_reason)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE'
    AND deleted_at IS NULL;

  UPDATE public.remittance_orders
  SET status = 'CANCELLED'
  WHERE id = p_order_id
  RETURNING * INTO v_updated;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.cancel_remittance_order(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_remittance_order(UUID, TEXT) TO authenticated;
