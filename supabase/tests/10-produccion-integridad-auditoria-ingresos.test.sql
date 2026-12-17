-- ============================================================================
-- Unit Tests SQL (AAA) — 10-produccion-integridad-auditoria-ingresos
-- Ejecutar con el esquema Supabase aplicado; no deja datos persistentes.
-- ============================================================================

BEGIN;

SET LOCAL plpgsql.check_asserts = on;

DO $$
DECLARE
  v_admin_id UUID := gen_random_uuid();
  v_control_id UUID := gen_random_uuid();
  v_atencion_id UUID := gen_random_uuid();
  v_operador_bs_id UUID := gen_random_uuid();
  v_cutoff_id UUID := gen_random_uuid();
  v_income_id UUID := gen_random_uuid();
  v_edit_income_id UUID := gen_random_uuid();
  v_order_id UUID := gen_random_uuid();
  v_zero_quote_order_id UUID := gen_random_uuid();
  v_before_snapshot NUMERIC(14,4) := 77.2500;
  v_after_snapshot NUMERIC(14,4);
  v_after_amount NUMERIC(14,4);
  v_audit_reason TEXT;
  v_visible_orders INTEGER;
  v_deleted_edit_rejected BOOLEAN := FALSE;
BEGIN
  -- ARRANGE: perfiles, corte cerrado e ingreso manual standalone.
  INSERT INTO auth.users (id, aud, role, email)
  VALUES
    (v_admin_id, 'authenticated', 'authenticated', 'admin_test_10@dorado.local'),
    (v_control_id, 'authenticated', 'authenticated', 'control_test_10@dorado.local'),
    (v_atencion_id, 'authenticated', 'authenticated', 'atencion_test_10@dorado.local'),
    (v_operador_bs_id, 'authenticated', 'authenticated', 'operador_bs_test_10@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role)
  VALUES
    (v_admin_id, 'admin_test_10@dorado.local', 'Admin Test 10', 'admin'),
    (v_control_id, 'control_test_10@dorado.local', 'Control Test 10', 'operador_control'),
    (v_atencion_id, 'atencion_test_10@dorado.local', 'Atencion Test 10', 'atencion_cliente'),
    (v_operador_bs_id, 'operador_bs_test_10@dorado.local', 'Operador Bs Test 10', 'operador_bs')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  INSERT INTO public.cutoffs (
    id, name, start_date, end_date, status, snapshot_net_profit_usdt, created_by
  ) VALUES (
    v_cutoff_id, 'Corte Test 10', CURRENT_DATE - 1, CURRENT_DATE - 1,
    'ABIERTO', v_before_snapshot, v_admin_id
  );

  INSERT INTO public.cash_ledger (
    id, operation_date, cutoff_period, cutoff_id, account_code,
    entry_type, category, amount, notes, created_by
  ) VALUES (
    v_income_id, CURRENT_DATE - 1, DATE_TRUNC('month', CURRENT_DATE)::DATE, v_cutoff_id,
    'VES', 'INGRESO', 'AJUSTE', 125.7500, 'Ingreso manual de prueba', v_admin_id
  ), (
    v_edit_income_id, CURRENT_DATE - 1, DATE_TRUNC('month', CURRENT_DATE)::DATE, v_cutoff_id,
    'VES', 'INGRESO', 'AJUSTE', 200.0000, 'Ingreso editable de prueba', v_admin_id
  );

  INSERT INTO public.remittance_orders (
    id, operation_date, cutoff_period, cutoff_id, origin_account, destination_account,
    bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest,
    status, created_by
  ) VALUES (
    v_order_id, CURRENT_DATE - 1, DATE_TRUNC('month', CURRENT_DATE)::DATE, v_cutoff_id,
    'USD-USA', 'VES', 'RATE', 1000.0000, 50.0000, 50000.0000, 'PENDING', v_admin_id
  );

  INSERT INTO public.remittance_orders (
    id, operation_date, cutoff_period, cutoff_id, origin_account, destination_account,
    bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest,
    status, created_by
  ) VALUES (
    v_zero_quote_order_id, CURRENT_DATE - 1, DATE_TRUNC('month', CURRENT_DATE)::DATE,
    v_cutoff_id, 'USD-USA', 'VES', 'FIXED_FEE', 0, 50.0000, 50000.0000, 'PENDING', v_admin_id
  );

  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  UPDATE public.cutoffs SET status = 'CERRADO' WHERE id = v_cutoff_id;

  -- ACT: soft delete, corrección post-cierre, orden y tasa.
  ASSERT public.soft_delete_cash_income(v_income_id, 'Ingreso duplicado de prueba') IS TRUE,
    'UT-10-01: soft delete debe confirmar la operación';
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE id = v_income_id
      AND deleted_at IS NOT NULL
      AND deleted_reason = 'Ingreso duplicado de prueba'
  ), 'UT-10-01a: el ingreso se conserva marcado como anulado';

  BEGIN
    PERFORM public.update_cash_ledger_entry(
      p_entry_id := v_income_id,
      p_amount := 130.2500,
      p_reason := 'Corrección posterior al cierre'
    );
  EXCEPTION WHEN no_data_found THEN
    v_deleted_edit_rejected := TRUE;
  END;
  ASSERT v_deleted_edit_rejected,
    'UT-10-02: no se debe editar un ingreso ya anulado';

  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  SELECT (public.update_cash_ledger_entry(
    p_entry_id := v_edit_income_id,
    p_amount := 225.5000,
    p_reason := 'Corrección posterior al cierre'
  )).amount INTO v_after_amount;
  ASSERT v_after_amount = 225.5000,
    'UT-10-03: Control/Admin debe corregir ingresos post-cierre con motivo';

  PERFORM public.update_remittance_order(
    p_order_id := v_order_id,
    p_amount_received_origin := 55.0000,
    p_amount_to_deliver_dest := 55000.0000,
    p_bot_quote_value := 1100.0000,
    p_reason := 'Corrección de monto de prueba'
  );
  SELECT amount_received_origin INTO v_after_amount
  FROM public.remittance_orders WHERE id = v_order_id;
  ASSERT v_after_amount = 55.0000,
    'UT-10-04: debe actualizarse el monto fuente de la orden';

  PERFORM public.update_remittance_order(
    p_order_id := v_zero_quote_order_id,
    p_amount_received_origin := 50.0000,
    p_amount_to_deliver_dest := 50000.0000,
    p_bot_quote_value := 0,
    p_reason := 'Corrección de tarifa cero válida'
  );
  ASSERT (SELECT bot_quote_value = 0 FROM public.remittance_orders WHERE id = v_zero_quote_order_id),
    'UT-10-05: FIXED_FEE acepta valor cero al editar la orden';

  SELECT snapshot_net_profit_usdt INTO v_after_snapshot
  FROM public.cutoffs WHERE id = v_cutoff_id;
  ASSERT v_after_snapshot = v_before_snapshot,
    'UT-10-06: correcciones post-cierre no deben modificar el snapshot';

  PERFORM public.upsert_daily_rate(CURRENT_DATE, 'VES', 1200.0000, 'Tasa de prueba');
  SELECT reason INTO v_audit_reason
  FROM public.audit_logs
  WHERE tabla = 'daily_rates' AND accion IN ('INSERT', 'UPDATE')
    AND reason = 'Tasa de prueba'
  ORDER BY created_at DESC LIMIT 1;
  ASSERT v_audit_reason = 'Tasa de prueba',
    'UT-10-07: el cambio de tasa debe registrar motivo de auditoría';

  SELECT reason INTO v_audit_reason
  FROM public.audit_logs
  WHERE tabla = 'cash_ledger' AND accion = 'UPDATE'
    AND datos_nuevos->>'id' = v_income_id::TEXT
    AND datos_nuevos->>'deleted_at' IS NOT NULL
  ORDER BY created_at DESC LIMIT 1;
  ASSERT v_audit_reason = 'Ingreso duplicado de prueba',
    'UT-10-08: el soft delete debe quedar auditado con motivo';

  -- ASSERT: los cuatro roles autenticados pueden leer el reporte.
  SELECT COUNT(*) INTO v_visible_orders
  FROM public.v_order_profitability WHERE order_id = v_order_id;
  ASSERT v_visible_orders = 1,
    'UT-10-09: admin debe poder leer rentabilidad';

  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  SELECT COUNT(*) INTO v_visible_orders
  FROM public.v_order_profitability WHERE order_id = v_order_id;
  ASSERT v_visible_orders = 1,
    'UT-10-10: operador_control debe poder leer rentabilidad';

  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  SELECT COUNT(*) INTO v_visible_orders
  FROM public.v_order_profitability WHERE order_id = v_order_id;
  ASSERT v_visible_orders = 1,
    'UT-10-11: atencion_cliente debe poder leer rentabilidad';

  v_deleted_edit_rejected := FALSE;
  BEGIN
    PERFORM public.soft_delete_cash_income(v_edit_income_id, 'No autorizado');
  EXCEPTION WHEN insufficient_privilege THEN
    v_deleted_edit_rejected := TRUE;
  END;
  ASSERT v_deleted_edit_rejected,
    'UT-10-12: atencion_cliente no puede anular ingresos';

  PERFORM set_config('request.jwt.claim.sub', v_operador_bs_id::TEXT, true);
  SELECT COUNT(*) INTO v_visible_orders
  FROM public.v_order_profitability WHERE order_id = v_order_id;
  ASSERT v_visible_orders = 1,
    'UT-10-13: operador_bs debe poder leer rentabilidad';

  ASSERT NOT has_table_privilege('authenticated', 'public.cash_ledger', 'DELETE'),
    'UT-10-14: authenticated no debe tener DELETE físico en cash_ledger';
  ASSERT NOT has_table_privilege('anon', 'public.v_order_profitability', 'SELECT'),
    'UT-10-15: anon no debe leer el reporte de rentabilidad';
  ASSERT NOT has_function_privilege('anon', 'public.soft_delete_cash_income(uuid, text)', 'EXECUTE'),
    'UT-10-16: anon no debe ejecutar la RPC de anulación';
  ASSERT NOT has_table_privilege('authenticated', 'public.audit_logs', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.audit_logs', 'DELETE'),
    'UT-10-17: los roles de aplicación no deben alterar ni borrar auditoría';
  ASSERT NOT has_table_privilege('authenticated', 'public.cash_ledger', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.remittance_orders', 'UPDATE'),
    'UT-10-18: las correcciones financieras deben pasar por RPC auditadas';
  ASSERT NOT has_table_privilege('authenticated', 'public.cutoffs', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.cutoffs', 'DELETE'),
    'UT-10-19: los snapshots de cortes no deben editarse ni borrarse directamente';
END
$$;

ROLLBACK;
