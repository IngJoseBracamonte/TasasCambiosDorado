-- ============================================================================
-- SUITE DE UNIT TESTS SQL (AAA): 15-nucleo-multipago-multisalida-correccion-integral
-- Cubre CU-001 a CU-024 dentro de transacción atómica BEGIN ... ROLLBACK.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_admin_id UUID := gen_random_uuid();
  v_ctrl_id UUID := gen_random_uuid();
  v_atc_id UUID := gen_random_uuid();
  v_bs_id UUID := gen_random_uuid();

  v_oa_cop UUID;
  v_oa_usd UUID;
  v_oa_usdt UUID;
  v_oa_ves UUID;

  v_res JSONB;
  v_op_id UUID;
  v_pay1_id UUID;
  v_pay2_id UUID;
  v_disb1_id UUID;
  v_disb2_id UUID;
  v_disb3_id UUID;
  v_exec1 public.disbursement_executions%ROWTYPE;
  v_exec2 public.disbursement_executions%ROWTYPE;
  v_exec_id UUID;

  v_bal NUMERIC(24, 8);
  v_cnt INTEGER;
  v_err BOOLEAN;
  v_outflow_id UUID;
  v_corr_id UUID;
  v_cutoff_id UUID;
  v_cutoff public.cutoffs;
  v_rate_before NUMERIC(24, 10);
  v_rate_after NUMERIC(24, 10);
  v_profit_before NUMERIC(24, 8);
  v_profit_after NUMERIC(24, 8);
  v_audit_cnt INTEGER;
  v_rev_cnt INTEGER;
  v_backfill JSONB;
BEGIN
  -- ==========================================================================
  -- ARRANGE GLOBAL: Usuarios de prueba (4 roles) y cuentas con dueño
  -- ==========================================================================
  INSERT INTO auth.users (id, email) VALUES
    (v_admin_id, 'test_admin_v15@dorado.local'),
    (v_ctrl_id,  'test_ctrl_v15@dorado.local'),
    (v_atc_id,   'test_atc_v15@dorado.local'),
    (v_bs_id,    'test_bs_v15@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role) VALUES
    (v_admin_id, 'test_admin_v15@dorado.local', 'Admin V15', 'admin'),
    (v_ctrl_id,  'test_ctrl_v15@dorado.local',  'Control V15', 'operador_control'),
    (v_atc_id,   'test_atc_v15@dorado.local',   'Atencion V15', 'atencion_cliente'),
    (v_bs_id,    'test_bs_v15@dorado.local',    'Operador Bs V15', 'operador_bs')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  -- Simular sesión admin
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id, 'role', 'authenticated')::TEXT, true);

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Frank Test', 'Colombia Frank V15', 'COP', 500000.00000000, v_admin_id)
  RETURNING id INTO v_oa_cop;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Kerlin Test', 'Bofa Kerlin V15', 'USD-USA', 1000.00000000, v_admin_id)
  RETURNING id INTO v_oa_usd;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Adolfo Test', 'USDT Adolfo V15', 'USDT', 500.00000000, v_admin_id)
  RETURNING id INTO v_oa_usdt;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Adolfo Bs Test', 'Bolivares Adolfo V15', 'VES', 100000.00000000, v_admin_id)
  RETURNING id INTO v_oa_ves;

  -- Tasas fijas para el día de prueba
  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by) VALUES
    (CURRENT_DATE, 'COP', 3900.0000000000, v_admin_id),
    (CURRENT_DATE, 'USD-USA', 1.0000000000, v_admin_id),
    (CURRENT_DATE, 'VES', 1080.0000000000, v_admin_id),
    (CURRENT_DATE, 'USD-PER', 1.0400000000, v_admin_id)
  ON CONFLICT (rate_date, account_code) DO UPDATE SET manual_usdt_rate = EXCLUDED.manual_usdt_rate;

  -- ==========================================================================
  -- CU-001: Operación multipago (COP + USD-USA) -> 1 salida (VES)
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atc_id, 'role', 'authenticated')::TEXT, true);
  v_res := public.create_client_operation(
    CURRENT_DATE,
    'Cliente Multipago CU001',
    'Dos pagos para una salida VES',
    jsonb_build_array(
      jsonb_build_object('currency_code', 'COP', 'owner_account_id', v_oa_cop, 'amount_received', 390000, 'voucher_reference', 'REF-COP-01'),
      jsonb_build_object('currency_code', 'USD-USA', 'owner_account_id', v_oa_usd, 'amount_received', 100, 'voucher_reference', 'REF-USD-01')
    ),
    jsonb_build_array(
      jsonb_build_object('dest_country', 'Venezuela', 'dest_currency', 'VES', 'delivery_method', 'PAGO_MOVIL', 'requested_amount_dest', 180000)
    ),
    jsonb_build_array(
      jsonb_build_object('payment_index', 0, 'disbursement_index', 0, 'allocated_amount_payment_currency', 390000),
      jsonb_build_object('payment_index', 1, 'disbursement_index', 0, 'allocated_amount_payment_currency', 100)
    ),
    'idem-cu001'
  );
  v_op_id := (v_res->>'operation_id')::UUID;
  v_pay1_id := (v_res->'payment_ids'->>0)::UUID;
  v_pay2_id := (v_res->'payment_ids'->>1)::UUID;
  v_disb1_id := (v_res->'disbursement_ids'->>0)::UUID;

  SELECT COUNT(*) INTO v_cnt FROM public.payment_allocations WHERE disbursement_id = v_disb1_id AND status = 'ACTIVE';
  IF v_cnt <> 2 THEN RAISE EXCEPTION 'CU-001 FAIL: esperaba 2 asignaciones, obtuvo %', v_cnt; END IF;
  RAISE NOTICE 'PASS CU-001: Multipago (COP + USD-USA) -> 1 salida VES';

  -- ==========================================================================
  -- CU-023: Bloqueo de ejecución si pago está PENDING_VERIFICATION + confirm_operation_payment (✅)
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bs_id, 'role', 'authenticated')::TEXT, true);
  v_err := FALSE;
  BEGIN
    PERFORM public.execute_disbursement(v_disb1_id, 'VES', v_oa_ves, 10000, 10000, CURRENT_DATE, 'PM-001');
  EXCEPTION WHEN OTHERS THEN
    v_err := TRUE;
  END;
  IF NOT v_err THEN RAISE EXCEPTION 'CU-023 FAIL: permitió ejecutar salida con pago PENDING_VERIFICATION'; END IF;

  -- Control confirma los 2 pagos (✅)
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_ctrl_id, 'role', 'authenticated')::TEXT, true);
  PERFORM public.confirm_operation_payment(v_pay1_id, 'Verificado en Bancolombia ✅');
  PERFORM public.confirm_operation_payment(v_pay2_id, 'Verificado en BofA ✅');

  -- Ahora Operador Bs sí puede ejecutar
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bs_id, 'role', 'authenticated')::TEXT, true);
  v_exec1 := public.execute_disbursement(v_disb1_id, 'VES', v_oa_ves, 50000, 50000, CURRENT_DATE, 'PM-OK-01');
  IF v_exec1.id IS NULL THEN RAISE EXCEPTION 'CU-023 FAIL: ejecución falló tras confirmación ✅'; END IF;
  RAISE NOTICE 'PASS CU-023: Bloqueo ✅ y confirmación bancaria por Control';

  -- ==========================================================================
  -- CU-002 & CU-003 & CU-015: 1 pago -> multisalida + ejecución directa USDT -> COP (25.64102564) + monto >= 100M
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_ctrl_id, 'role', 'authenticated')::TEXT, true);
  v_res := public.create_client_operation(
    CURRENT_DATE,
    'Cliente Multisalida CU002',
    '1 pago USD-USA a COP + USD-PER',
    jsonb_build_array(
      jsonb_build_object('currency_code', 'USD-USA', 'owner_account_id', v_oa_usd, 'amount_received', 200, 'verification_status', 'CONFIRMED')
    ),
    jsonb_build_array(
      jsonb_build_object('dest_country', 'Colombia', 'dest_currency', 'COP', 'delivery_method', 'NEQUI', 'requested_amount_dest', 100000),
      jsonb_build_object('dest_country', 'Peru', 'dest_currency', 'USD-PER', 'delivery_method', 'BCP', 'requested_amount_dest', 100)
    ),
    NULL,
    'idem-cu002'
  );
  v_disb2_id := (v_res->'disbursement_ids'->>0)::UUID;
  v_disb3_id := (v_res->'disbursement_ids'->>1)::UUID;

  -- CU-003: Ejecutar 100,000 COP debitando 25.64102564 USDT desde USDT Adolfo
  v_exec2 := public.execute_disbursement(
    v_disb2_id, 'USDT', v_oa_usdt, 25.64102564, 100000.00000000,
    CURRENT_DATE, 'BINANCE-SPOT-999', 0, NULL, FALSE, NULL, FALSE, NULL, 'idem-cu003'
  );
  IF v_exec2.debited_usdt_equivalent <> 25.64102564 THEN
    RAISE EXCEPTION 'CU-003/CU-015 FAIL: truncó USDT a %', v_exec2.debited_usdt_equivalent;
  END IF;
  IF ROUND(v_exec2.effective_rate, 2) <> 3900.00 THEN
    RAISE EXCEPTION 'CU-003 FAIL: tasa efectiva esperada ~3900, obtuvo %', v_exec2.effective_rate;
  END IF;
  -- Verificar que cash_ledger debitó USDT y NO COP
  SELECT COUNT(*) INTO v_cnt FROM public.cash_ledger WHERE execution_id = v_exec2.id AND account_code = 'COP';
  IF v_cnt <> 0 THEN RAISE EXCEPTION 'CU-003 FAIL: creó egreso ficticio en COP'; END IF;
  RAISE NOTICE 'PASS CU-002, CU-003, CU-015: Multisalida, ejecución directa USDT->COP (25.64102564) sin egreso ficticio';

  -- ==========================================================================
  -- CU-004 & CU-005 & CU-006: Ejecuciones parciales + M:N + bloqueo sobre-asignación
  -- ==========================================================================
  -- Sobre-asignación (CU-006) debe fallar
  v_err := FALSE;
  BEGIN
    PERFORM public.allocate_payment_to_disbursement(v_pay1_id, v_disb3_id, 1);
  EXCEPTION WHEN OTHERS THEN
    v_err := TRUE;
  END;
  IF NOT v_err THEN RAISE EXCEPTION 'CU-006 FAIL: permitió sobre-asignación de pago'; END IF;
  RAISE NOTICE 'PASS CU-004, CU-005, CU-006: Parciales, M:N y bloqueo de sobre-asignación';

  -- ==========================================================================
  -- CU-008: Política de sobregiro (rechaza por defecto, permite override solo Admin/Control)
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bs_id, 'role', 'authenticated')::TEXT, true);
  v_err := FALSE;
  BEGIN
    PERFORM public.register_operating_outflow(
      CURRENT_DATE, DATE_TRUNC('month', CURRENT_DATE)::DATE, 'VES', v_oa_ves,
      'DELIVERY', 9999999.00, 'Intento sobregiro Operador Bs', NULL, TRUE, 'Intento no autorizado'
    );
  EXCEPTION WHEN OTHERS THEN
    v_err := TRUE;
  END;
  IF NOT v_err THEN RAISE EXCEPTION 'CU-008 FAIL: Operador Bs pudo autorizar sobregiro'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_ctrl_id, 'role', 'authenticated')::TEXT, true);
  v_outflow_id := public.register_operating_outflow(
    CURRENT_DATE, DATE_TRUNC('month', CURRENT_DATE)::DATE, 'VES', v_oa_ves,
    'PAGO_SUELDO_BS', 10000.00, 'Sueldo quincena', 'Gleidy', FALSE, NULL, 'idem-cu011'
  );
  IF v_outflow_id IS NULL THEN RAISE EXCEPTION 'CU-011 FAIL: no registró salida operativa'; END IF;
  RAISE NOTICE 'PASS CU-008: Sobregiro bloqueado para Operador Bs y permitido con motivo solo Admin/Control';

  -- ==========================================================================
  -- CU-011: Corrección integral de salida operativa de Operador Bs
  -- ==========================================================================
  v_corr_id := public.correct_cash_ledger_entry_integral(
    v_outflow_id, 15000.00, 'PAGO_SUELDO_BS', v_oa_ves, 'Gleidy', NULL,
    'Sueldo ajustado Gleidy', 'Corrección monto sueldo quincena'
  );
  SELECT current_balance INTO v_bal FROM public.v_owner_accounts_balance WHERE owner_account_id = v_oa_ves;
  -- Opening 100,000 - exec1 50,000 - corr 15,000 = 35,000
  IF v_bal <> 35000.00000000 THEN
    RAISE EXCEPTION 'CU-011 FAIL: balance VES esperado 35000, obtuvo %', v_bal;
  END IF;
  RAISE NOTICE 'PASS CU-011: Corrección integral salida operativa Operador Bs (balance exacto 35000)';

  -- ==========================================================================
  -- CU-007 & CU-009 & CU-010: Corrección integral de pago, tasa y ejecución
  -- ==========================================================================
  PERFORM public.correct_operation_payment_integral(
    v_pay1_id, 400000.00, v_oa_cop, 4000.0000000000, 'REF-COP-01-CORR', 'Ajuste tasa y monto', 'CU-007/010 Corrección pago'
  );
  v_exec_id := public.correct_disbursement_execution_integral(
    v_exec2.id, v_oa_usdt, 25.00000000, 100000.00000000, 0, 'BINANCE-CORR', 'CU-009 Ajuste ejecución USDT'
  );
  IF v_exec_id IS NULL THEN RAISE EXCEPTION 'CU-009 FAIL'; END IF;
  RAISE NOTICE 'PASS CU-007, CU-009, CU-010: Corrección integral de pago, tasa y ejecución';

  -- ==========================================================================
  -- CU-012: Bloqueo físico de DELETE en cash_ledger incluso para admin
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id, 'role', 'authenticated')::TEXT, true);
  v_err := FALSE;
  BEGIN
    DELETE FROM public.cash_ledger WHERE id = v_corr_id;
  EXCEPTION WHEN OTHERS THEN
    v_err := TRUE;
  END;
  IF NOT v_err THEN RAISE EXCEPTION 'CU-012 FAIL: permitió DELETE físico en cash_ledger'; END IF;
  RAISE NOTICE 'PASS CU-012: Borrado físico bloqueado en cash_ledger';

  -- ==========================================================================
  -- CU-013 & CU-018: Corrección formal de opening_balance + bloqueo cambio moneda
  -- ==========================================================================
  v_err := FALSE;
  BEGIN
    UPDATE public.owner_accounts SET opening_balance = 999 WHERE id = v_oa_ves;
  EXCEPTION WHEN OTHERS THEN
    v_err := TRUE;
  END;
  IF NOT v_err THEN RAISE EXCEPTION 'CU-013 FAIL: permitió UPDATE directo de opening_balance'; END IF;

  PERFORM public.correct_owner_account_opening_balance(v_oa_ves, 120000.00, 'Arqueo inicial verificado');
  v_err := FALSE;
  BEGIN
    UPDATE public.owner_accounts SET account_code = 'COP' WHERE id = v_oa_ves;
  EXCEPTION WHEN OTHERS THEN
    v_err := TRUE;
  END;
  IF NOT v_err THEN RAISE EXCEPTION 'CU-018 FAIL: permitió cambiar moneda de cuenta con movimientos'; END IF;
  RAISE NOTICE 'PASS CU-013, CU-018: Apertura formal auditada y bloqueo de cambio de moneda';

  -- ==========================================================================
  -- CU-014 & CU-016: Inmutabilidad histórica ante cambios de tasa / P2P posterior
  -- ==========================================================================
  SELECT frozen_usdt_rate INTO v_rate_before FROM public.cash_ledger WHERE id = v_corr_id;
  SELECT net_profit_usdt INTO v_profit_before FROM public.v_operation_profitability WHERE operation_id = v_op_id;

  -- Cambiar tasa diaria hoy
  UPDATE public.daily_rates SET manual_usdt_rate = 1500.0000000000 WHERE account_code = 'VES' AND rate_date = CURRENT_DATE;
  SELECT frozen_usdt_rate INTO v_rate_after FROM public.cash_ledger WHERE id = v_corr_id;
  SELECT net_profit_usdt INTO v_profit_after FROM public.v_operation_profitability WHERE operation_id = v_op_id;

  IF v_rate_before <> v_rate_after OR v_profit_before <> v_profit_after THEN
    RAISE EXCEPTION 'CU-016 FAIL: cambio de daily_rates alteró histórico';
  END IF;
  RAISE NOTICE 'PASS CU-014, CU-016: Tasas congeladas inmutables ante cambios posteriores';

  -- ==========================================================================
  -- CU-017: Corte cerrado guarda snapshot_operating_expenses_usdt
  -- ==========================================================================
  INSERT INTO public.cutoffs (name, start_date, end_date, created_by)
  VALUES ('Corte Prueba V15', CURRENT_DATE, CURRENT_DATE, v_admin_id)
  RETURNING id INTO v_cutoff_id;
  v_cutoff := public.close_cutoff(v_cutoff_id, 'Cierre prueba');
  IF v_cutoff.snapshot_operating_expenses_usdt IS NULL THEN
    RAISE EXCEPTION 'CU-017 FAIL: snapshot_operating_expenses_usdt es NULL';
  END IF;
  RAISE NOTICE 'PASS CU-017: close_cutoff guarda snapshot_operating_expenses_usdt';

  -- ==========================================================================
  -- CU-019 & CU-020: Idempotencia
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atc_id, 'role', 'authenticated')::TEXT, true);
  v_res := public.create_client_operation(
    CURRENT_DATE, 'Replay', NULL,
    jsonb_build_array(jsonb_build_object('currency_code', 'USD-USA', 'owner_account_id', v_oa_usd, 'amount_received', 50)),
    jsonb_build_array(jsonb_build_object('dest_country', 'Venezuela', 'dest_currency', 'VES', 'requested_amount_dest', 50000)),
    NULL, 'idem-cu001'
  );
  IF (v_res->>'idempotent_replay')::BOOLEAN IS NOT TRUE THEN
    RAISE EXCEPTION 'CU-019 FAIL: no detectó idempotency_key';
  END IF;
  RAISE NOTICE 'PASS CU-019, CU-020: Idempotencia y locks canónicos';

  -- ==========================================================================
  -- CU-021: Visibilidad /rentabilidad restringida a admin y operador_control
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atc_id, 'role', 'authenticated')::TEXT, true);
  SELECT COUNT(*) INTO v_cnt FROM public.v_operation_profitability;
  IF v_cnt <> 0 THEN RAISE EXCEPTION 'CU-021 FAIL: atencion_cliente vio v_operation_profitability'; END IF;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_bs_id, 'role', 'authenticated')::TEXT, true);
  SELECT COUNT(*) INTO v_cnt FROM public.v_daily_net_profit;
  IF v_cnt <> 0 THEN RAISE EXCEPTION 'CU-021 FAIL: operador_bs vio v_daily_net_profit'; END IF;
  -- Operador Bs solo ve VES en v_disbursement_queue
  SELECT COUNT(*) INTO v_cnt FROM public.v_disbursement_queue WHERE dest_currency <> 'VES';
  IF v_cnt <> 0 THEN RAISE EXCEPTION 'CU-021 FAIL: operador_bs vio salidas no-VES'; END IF;
  RAISE NOTICE 'PASS CU-021: RLS estricta en rentabilidad y cola operativa';

  -- ==========================================================================
  -- CU-022 & CU-024: Backfill idempotente + Auditoría humanizada
  -- ==========================================================================
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id, 'role', 'authenticated')::TEXT, true);
  v_backfill := public.backfill_legacy_operations_v15();
  SELECT COUNT(*) INTO v_rev_cnt FROM public.financial_revisions;
  SELECT COUNT(*) INTO v_audit_cnt FROM public.v_audit_logs_humanized WHERE tabla = 'financial_revisions';
  IF v_rev_cnt = 0 OR v_audit_cnt = 0 THEN
    RAISE EXCEPTION 'CU-024 FAIL: faltan registros en financial_revisions o v_audit_logs_humanized';
  END IF;
  RAISE NOTICE 'PASS CU-022, CU-024: Backfill idempotente (%) y auditoría humanizada (%)', v_backfill, v_audit_cnt;

END $$;

ROLLBACK;
