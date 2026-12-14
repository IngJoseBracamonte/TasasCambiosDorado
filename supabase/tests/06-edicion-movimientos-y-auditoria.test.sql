-- ============================================================================
-- Unit Tests SQL (AAA) — 06-edicion-movimientos-y-auditoria-humanizada
-- Ejecutar dentro de transacción para no dejar residuos (BEGIN ... ROLLBACK).
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_admin_id UUID := gen_random_uuid();
  v_atencion_id UUID := gen_random_uuid();
  v_cutoff_open_id UUID := gen_random_uuid();
  v_cutoff_closed_id UUID := gen_random_uuid();
  v_entry_id UUID := gen_random_uuid();
  v_entry_closed_id UUID := gen_random_uuid();
  v_order_id UUID := gen_random_uuid();
  v_updated_entry public.cash_ledger%ROWTYPE;
  v_updated_order public.remittance_orders%ROWTYPE;
  v_synced_amount NUMERIC(14,4);
  v_audit_reason TEXT;
  v_humanized_count INT;
BEGIN
  -- --------------------------------------------------------------------------
  -- ARRANGE: Semillas de usuarios, perfiles, cortes, movimiento y orden
  -- --------------------------------------------------------------------------
  INSERT INTO auth.users (id, email)
  VALUES
    (v_admin_id, 'admin_test_06@dorado.local'),
    (v_atencion_id, 'atencion_test_06@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role)
  VALUES
    (v_admin_id, 'admin_test_06@dorado.local', 'Admin Test 06', 'admin'),
    (v_atencion_id, 'atencion_test_06@dorado.local', 'Atencion Test 06', 'atencion_cliente')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  INSERT INTO public.cutoffs (id, cutoff_date, cutoff_period, status)
  VALUES
    (v_cutoff_open_id, CURRENT_DATE, 'AM', 'ABIERTO'),
    (v_cutoff_closed_id, CURRENT_DATE - 1, 'PM', 'CERRADO');

  INSERT INTO public.cash_ledger (
    id, operation_date, cutoff_period, cutoff_id, account_code,
    entry_type, category, amount, notes, created_by
  ) VALUES
    (v_entry_id, CURRENT_DATE, 'AM', v_cutoff_open_id, 'VES',
     'INGRESO', 'AJUSTE_MANUAL', 100.0000, 'Nota inicial', v_admin_id),
    (v_entry_closed_id, CURRENT_DATE - 1, 'PM', v_cutoff_closed_id, 'VES',
     'INGRESO', 'AJUSTE_MANUAL', 200.0000, 'Corte cerrado', v_admin_id);

  INSERT INTO public.remittance_orders (
    id, operation_date, cutoff_period, cutoff_id, origin_account, dest_account,
    amount_received_origin, amount_to_deliver_dest, status, notes, created_by
  ) VALUES (
    v_order_id, CURRENT_DATE, 'AM', v_cutoff_open_id, 'USD-USA', 'VES',
    50.0000, 54000.0000, 'PENDING', 'Orden inicial', v_admin_id
  );

  -- Simular sesión autenticada como admin
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

  -- --------------------------------------------------------------------------
  -- UT-BE-01: Edición de cash_ledger con motivo y registro en audit_logs
  -- --------------------------------------------------------------------------
  SELECT * INTO v_updated_entry
  FROM public.update_cash_ledger_entry(
    p_entry_id := v_entry_id,
    p_amount := 150.5000,
    p_notes := 'Nota corregida',
    p_reason := 'Corrección de monto por comprobante'
  );

  ASSERT v_updated_entry.amount = 150.5000,
    'UT-BE-01 FALLÓ: El monto actualizado debe ser 150.5000';

  SELECT reason INTO v_audit_reason
  FROM public.audit_logs
  WHERE tabla = 'cash_ledger'
    AND accion = 'UPDATE'
    AND (datos_nuevos->>'id')::UUID = v_entry_id
  ORDER BY created_at DESC
  LIMIT 1;

  ASSERT v_audit_reason = 'Corrección de monto por comprobante',
    'UT-BE-01 FALLÓ: audit_logs.reason debe registrar el motivo exacto';

  -- --------------------------------------------------------------------------
  -- UT-BE-02: Bloqueo sin motivo (p_reason vacío)
  -- --------------------------------------------------------------------------
  BEGIN
    PERFORM public.update_cash_ledger_entry(
      p_entry_id := v_entry_id,
      p_amount := 160.0000,
      p_reason := '   '
    );
    RAISE EXCEPTION 'UT-BE-02 FALLÓ: Debió rechazar motivo vacío';
  EXCEPTION
    WHEN check_violation THEN
      NULL; -- Esperado
  END;

  -- --------------------------------------------------------------------------
  -- UT-BE-03: Bloqueo en corte CERRADO
  -- --------------------------------------------------------------------------
  BEGIN
    PERFORM public.update_cash_ledger_entry(
      p_entry_id := v_entry_closed_id,
      p_amount := 250.0000,
      p_reason := 'Intento en corte cerrado'
    );
    RAISE EXCEPTION 'UT-BE-03 FALLÓ: Debió bloquear edición en corte CERRADO';
  EXCEPTION
    WHEN check_violation THEN
      NULL; -- Esperado
  END;

  -- --------------------------------------------------------------------------
  -- UT-BE-04: Bloqueo para rol atencion_cliente
  -- --------------------------------------------------------------------------
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  BEGIN
    PERFORM public.update_cash_ledger_entry(
      p_entry_id := v_entry_id,
      p_amount := 175.0000,
      p_reason := 'Intento no autorizado'
    );
    RAISE EXCEPTION 'UT-BE-04 FALLÓ: Debió bloquear a atencion_cliente';
  EXCEPTION
    WHEN insufficient_privilege THEN
      NULL; -- Esperado
  END;

  -- Restaurar sesión admin
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);

  -- --------------------------------------------------------------------------
  -- UT-BE-05: Edición de remittance_orders con sincronización en cash_ledger
  -- --------------------------------------------------------------------------
  SELECT * INTO v_updated_order
  FROM public.update_remittance_order(
    p_order_id := v_order_id,
    p_amount_received_origin := 75.0000,
    p_amount_to_deliver_dest := 81000.0000,
    p_notes := 'Orden ajustada',
    p_reason := 'Cliente envió $75 en lugar de $50'
  );

  ASSERT v_updated_order.amount_received_origin = 75.0000,
    'UT-BE-05 FALLÓ: amount_received_origin debe ser 75.0000';

  SELECT amount INTO v_synced_amount
  FROM public.cash_ledger
  WHERE order_id = v_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE';

  ASSERT v_synced_amount = 75.0000,
    'UT-BE-05 FALLÓ: cash_ledger ORDEN_CLIENTE debe sincronizarse a 75.0000';

  -- --------------------------------------------------------------------------
  -- UT-BE-06: Lectura de v_audit_logs_humanized
  -- --------------------------------------------------------------------------
  SELECT COUNT(*) INTO v_humanized_count
  FROM public.v_audit_logs_humanized
  WHERE user_email = 'admin_test_06@dorado.local'
    AND user_full_name = 'Admin Test 06'
    AND user_role = 'admin'
    AND reason = 'Cliente envió $75 en lugar de $50';

  ASSERT v_humanized_count >= 1,
    'UT-BE-06 FALLÓ: v_audit_logs_humanized debe exponer perfil y reason';

  RAISE NOTICE 'ALL_TESTS_PASSED: 6/6 Unit Tests (06-edicion-movimientos-y-auditoria)';
END $$;

ROLLBACK;
