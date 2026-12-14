-- ============================================================================
-- UNIT TESTS SQL (Patrón AAA) — Feature 04: Cuentas por Dueño, Moneda ARS,
--                                Salidas Jefe/Control y Traspasos Internos
-- Archivo: supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql
-- Ejecución transaccional aislada: BEGIN; ... ROLLBACK;
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_admin_id      UUID := gen_random_uuid();
  v_control_id    UUID := gen_random_uuid();
  v_atencion_id   UUID := gen_random_uuid();
  v_op_bs_id      UUID := gen_random_uuid();

  v_test_date     DATE := CURRENT_DATE;
  v_cutoff_period DATE := DATE_TRUNC('month', CURRENT_DATE)::DATE;

  v_acc_ars_1     UUID;
  v_acc_ars_2     UUID;
  v_acc_cop       UUID;
  v_acc_ves       UUID;

  v_order_ars_id  UUID;
  v_order_sin_id  UUID;
  v_cutoff_id     UUID;
  v_cutoff_row    public.cutoffs;

  v_ars_op        TEXT;
  v_bal           NUMERIC(14, 4);
  v_cnt           INTEGER;
  v_net_profit_1  NUMERIC(14, 4);
  v_net_profit_2  NUMERIC(14, 4);
  v_unassigned    RECORD;
  v_p2p_rec       RECORD;
  v_payout_rec    RECORD;
  v_xfer_rec      RECORD;
  v_audit_cnt     INTEGER;
BEGIN
  -- ==========================================================================
  -- ARRANGE GLOBAL: Usuarios, perfiles, tasas y cuentas por dueño
  -- ==========================================================================
  INSERT INTO auth.users (id, email) VALUES
    (v_admin_id,    'admin_test_04@dorado.local'),
    (v_control_id,  'control_test_04@dorado.local'),
    (v_atencion_id, 'atencion_test_04@dorado.local'),
    (v_op_bs_id,    'opbs_test_04@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role) VALUES
    (v_admin_id,    'admin_test_04@dorado.local',    'Admin Test 04',    'admin'),
    (v_control_id,  'control_test_04@dorado.local',  'Control Test 04',  'operador_control'),
    (v_atencion_id, 'atencion_test_04@dorado.local', 'Atencion Test 04', 'atencion_cliente'),
    (v_op_bs_id,    'opbs_test_04@dorado.local',     'Op Bs Test 04',    'operador_bs')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by) VALUES
    (v_test_date, 'ARS', 1200.0000, v_admin_id),
    (v_test_date, 'COP', 4000.0000, v_admin_id),
    (v_test_date, 'VES',   40.0000, v_admin_id)
  ON CONFLICT (rate_date, account_code) DO UPDATE SET manual_usdt_rate = EXCLUDED.manual_usdt_rate;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Mateo',  'ARS-Mateo-04',  'ARS', 100000.0000, v_control_id)
  RETURNING id INTO v_acc_ars_1;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Lucas',  'ARS-Lucas-04',  'ARS', 50000.0000, v_control_id)
  RETURNING id INTO v_acc_ars_2;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Frank',  'COP-Frank-04',  'COP', 0.0000, v_control_id)
  RETURNING id INTO v_acc_cop;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES
    ('Elena',  'VES-Elena-04',  'VES', 10000.0000, v_control_id)
  RETURNING id INTO v_acc_ves;

  -- ==========================================================================
  -- UT-BE-01: Verificar seed de 'ARS' en binance_accounts con ves_operation = 'DIVIDE'
  -- ==========================================================================
  SELECT ves_operation INTO v_ars_op
  FROM public.binance_accounts
  WHERE code = 'ARS';

  ASSERT v_ars_op = 'DIVIDE',
    format('FALLO UT-BE-01: Se esperaba ARS con ves_operation=DIVIDE, obtenido=%s', v_ars_op);

  -- ==========================================================================
  -- UT-BE-02: Orden con origin_owner_account_id suma automáticamente al saldo
  --           y rechaza cuenta de moneda incompatible
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::TEXT, 'role', 'authenticated')::TEXT, true);
  EXECUTE 'SET LOCAL ROLE authenticated';

  -- Act negativo: intentar crear orden ARS apuntando a cuenta COP
  BEGIN
    INSERT INTO public.remittance_orders (
      operation_date, voucher_date, processed_date,
      origin_account, destination_account, origin_owner_account_id,
      bot_quote_mode, bot_quote_value,
      amount_received_origin, amount_to_deliver_dest,
      created_by, entered_by
    ) VALUES (
      v_test_date, v_test_date, v_test_date,
      'ARS', 'VES', v_acc_cop,
      'RATE', 0.0300,
      120000.0000, 3600.0000,
      v_atencion_id, v_atencion_id
    );
    RAISE EXCEPTION 'FALLO UT-BE-02: No debe permitir origin_owner_account_id de moneda distinta';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%no coincide con la moneda origen%' THEN
      RAISE;
    END IF;
  END;

  -- Act positivo: crear orden ARS con v_acc_ars_1 (120,000 ARS -> 100 USDT in; 3,600 VES -> 90 USDT out)
  INSERT INTO public.remittance_orders (
    operation_date, voucher_date, processed_date,
    origin_account, destination_account, origin_owner_account_id,
    bot_quote_mode, bot_quote_value,
    amount_received_origin, amount_to_deliver_dest,
    created_by, entered_by
  ) VALUES (
    v_test_date, v_test_date, v_test_date,
    'ARS', 'VES', v_acc_ars_1,
    'RATE', 0.0300,
    120000.0000, 3600.0000,
    v_atencion_id, v_atencion_id
  )
  RETURNING id INTO v_order_ars_id;

  -- Assert como operador_control: saldo ARS-Mateo-04 = 100,000 + 120,000 = 220,000
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT, true);

  SELECT current_balance, movements_count INTO v_bal, v_cnt
  FROM public.v_owner_accounts_balance
  WHERE owner_account_id = v_acc_ars_1;

  ASSERT v_bal = 220000.0000 AND v_cnt = 1,
    format('FALLO UT-BE-02: Saldo esperado=220000.0000 (cnt=1), obtenido=%s (cnt=%s)', v_bal, v_cnt);

  -- ==========================================================================
  -- UT-BE-03: register_p2p_conversion con p_owner_account_id (TO_USDT resta, FROM_USDT suma)
  -- ==========================================================================
  SELECT * INTO v_p2p_rec
  FROM public.register_p2p_conversion(
    v_test_date, v_cutoff_period, 'ARS', 'TO_USDT',
    60000.0000, 50.0000, 'Venta ARS a USDT', v_acc_ars_1
  );

  ASSERT v_p2p_rec.implied_usdt_rate = 1200.0000,
    format('FALLO UT-BE-03: Tasa implícita esperada=1200.0000, obtenida=%s', v_p2p_rec.implied_usdt_rate);

  SELECT current_balance INTO v_bal
  FROM public.v_owner_accounts_balance
  WHERE owner_account_id = v_acc_ars_1;

  ASSERT v_bal = 160000.0000,
    format('FALLO UT-BE-03: Tras TO_USDT saldo esperado=160000.0000, obtenido=%s', v_bal);

  -- Pata USDT debe quedar sin dueño (owner_account_id IS NULL)
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE id = v_p2p_rec.usdt_entry_id AND owner_account_id IS NULL AND account_code = 'USDT'
  ), 'FALLO UT-BE-03: La pata USDT por defecto debe tener owner_account_id IS NULL';

  -- ==========================================================================
  -- UT-BE-04: register_order_payout con p_owner_account_id + gasto bancario
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT, true);

  SELECT * INTO v_payout_rec
  FROM public.register_order_payout(
    v_order_ars_id, 3600.0000, v_test_date, v_cutoff_period,
    40.0000, 'VES', 'Pago orden ARS->VES', 'Comisión pago VES', v_acc_ves
  );

  ASSERT v_payout_rec.new_order_status = 'COMPLETED',
    format('FALLO UT-BE-04: Status esperado=COMPLETED, obtenido=%s', v_payout_rec.new_order_status);

  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT, true);

  -- Saldo VES-Elena-04 = 10,000 - 3,600 - 40 = 6,360.0000
  SELECT current_balance INTO v_bal
  FROM public.v_owner_accounts_balance
  WHERE owner_account_id = v_acc_ves;

  ASSERT v_bal = 6360.0000,
    format('FALLO UT-BE-04: Saldo VES esperado=6360.0000, obtenido=%s', v_bal);

  -- ==========================================================================
  -- UT-BE-05: Pago "Sin Dueño" (p_owner_account_id IS NULL) liquida orden y calcula utilidad
  --           sin afectar saldo de owner_accounts
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::TEXT, 'role', 'authenticated')::TEXT, true);

  INSERT INTO public.remittance_orders (
    operation_date, voucher_date, processed_date,
    origin_account, destination_account, origin_owner_account_id,
    bot_quote_mode, bot_quote_value,
    amount_received_origin, amount_to_deliver_dest,
    created_by, entered_by
  ) VALUES (
    v_test_date, v_test_date, v_test_date,
    'COP', 'VES', NULL,
    'RATE', 0.0100,
    400000.0000, 3600.0000,
    v_atencion_id, v_atencion_id
  )
  RETURNING id INTO v_order_sin_id;

  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT, true);

  SELECT * INTO v_payout_rec
  FROM public.register_order_payout(
    v_order_sin_id, 3600.0000, v_test_date, v_cutoff_period,
    0, NULL, 'Pago Sin Dueño (Fondos Jefe)', NULL, NULL
  );

  ASSERT v_payout_rec.new_order_status = 'COMPLETED', 'FALLO UT-BE-05: Orden sin dueño debe quedar COMPLETED';

  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT, true);

  -- Saldo VES-Elena-04 sigue intacto en 6,360.0000
  SELECT current_balance INTO v_bal
  FROM public.v_owner_accounts_balance
  WHERE owner_account_id = v_acc_ves;

  ASSERT v_bal = 6360.0000,
    format('FALLO UT-BE-05: Pago Sin Dueño no debe alterar VES-Elena-04 (esperado=6360.0000, obtenido=%s)', v_bal);

  -- ==========================================================================
  -- UT-BE-06: SALIDA_JEFE, SALIDA_CONTROL y ENTRADA_JEFE afectan saldos y
  --           v_unassigned_account_summary, con IMPACTO 0 en utilidad comercial y corte
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT, true);

  SELECT net_profit_usdt INTO v_net_profit_1
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date;

  -- Registrar SALIDA_JEFE sobre cuenta con dueño (ARS-Mateo-04: -10,000), SALIDA_JEFE sin dueño (COP: -50,000),
  -- SALIDA_CONTROL (VES: -360) y ENTRADA_JEFE (ARS-Lucas-04: +25,000)
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    account_code, owner_account_id, entry_type, category, amount, notes, created_by, entered_by
  ) VALUES
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, 'ARS', v_acc_ars_1, 'EGRESO',  'SALIDA_JEFE',    10000.0000, 'Retiro Jefe ARS',     v_admin_id, v_admin_id),
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, 'COP', NULL,        'EGRESO',  'SALIDA_JEFE',    50000.0000, 'Retiro Jefe COP',     v_admin_id, v_admin_id),
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, 'VES', v_acc_ves,   'EGRESO',  'SALIDA_CONTROL',   360.0000, 'Salida Control VES',  v_admin_id, v_admin_id),
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, 'ARS', v_acc_ars_2, 'INGRESO', 'ENTRADA_JEFE',   25000.0000, 'Fondeo Jefe ARS',     v_admin_id, v_admin_id);

  SELECT net_profit_usdt INTO v_net_profit_2
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date;

  ASSERT v_net_profit_1 = v_net_profit_2,
    format('FALLO UT-BE-06: Utilidad comercial no debe cambiar (%s vs %s)', v_net_profit_1, v_net_profit_2);

  -- Verificar close_cutoff tampoco incluye SALIDA_JEFE / SALIDA_CONTROL / ENTRADA_JEFE
  INSERT INTO public.cutoffs (name, start_date, end_date, created_by)
  VALUES ('Corte Test 04', v_test_date, v_test_date, v_admin_id)
  RETURNING id INTO v_cutoff_id;

  PERFORM public.assign_to_cutoff(v_cutoff_id, ARRAY[v_order_ars_id], 'Asignar orden ARS');
  SELECT * INTO v_cutoff_row FROM public.close_cutoff(v_cutoff_id, 'Cierre Test 04');
  -- Orden ARS: 100 in - 90 out - 1 VES fee (40/40 = 1 USDT) = 9.0000 USDT neto
  ASSERT v_cutoff_row.snapshot_net_profit_usdt = 9.0000,
    format('FALLO UT-BE-06: snapshot_net_profit_usdt esperado=9.0000, obtenido=%s', v_cutoff_row.snapshot_net_profit_usdt);

  -- Verificar v_unassigned_account_summary para COP (400,000 ingreso orden sin dueño, 50,000 SALIDA_JEFE)
  SELECT * INTO v_unassigned
  FROM public.v_unassigned_account_summary
  WHERE account_code = 'COP';

  ASSERT v_unassigned.total_inflows >= 400000.0000 AND v_unassigned.boss_outflows >= 50000.0000,
    'FALLO UT-BE-06: v_unassigned_account_summary debe reflejar ingresos sin dueño y boss_outflows';

  -- ==========================================================================
  -- UT-BE-07: register_internal_account_transfer (misma moneda + GASTO_BANCARIO)
  --           y rechazo entre monedas distintas
  -- ==========================================================================
  -- Act negativo: traspaso ARS -> COP
  BEGIN
    PERFORM public.register_internal_account_transfer(
      v_acc_ars_1, v_acc_cop, 5000.0000, v_test_date, 'Traspaso inválido', 0
    );
    RAISE EXCEPTION 'FALLO UT-BE-07: No debe permitir traspaso entre monedas distintas';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%requiere la misma moneda%' THEN
      RAISE;
    END IF;
  END;

  -- Act positivo: ARS-Mateo-04 (150,000) -> ARS-Lucas-04 (75,000) traspasa 20,000 + fee 500
  SELECT * INTO v_xfer_rec
  FROM public.register_internal_account_transfer(
    v_acc_ars_1, v_acc_ars_2, 20000.0000, v_test_date, 'Traspaso interno ARS', 500.0000
  );

  ASSERT v_xfer_rec.out_entry_id IS NOT NULL AND v_xfer_rec.in_entry_id IS NOT NULL AND v_xfer_rec.bank_fee_entry_id IS NOT NULL,
    'FALLO UT-BE-07: Debe retornar los 3 IDs del traspaso con comisión';

  SELECT current_balance INTO v_bal FROM public.v_owner_accounts_balance WHERE owner_account_id = v_acc_ars_1;
  ASSERT v_bal = 129500.0000,
    format('FALLO UT-BE-07: Saldo ARS-Mateo-04 esperado=129500.0000, obtenido=%s', v_bal);

  SELECT current_balance INTO v_bal FROM public.v_owner_accounts_balance WHERE owner_account_id = v_acc_ars_2;
  ASSERT v_bal = 95000.0000,
    format('FALLO UT-BE-07: Saldo ARS-Lucas-04 esperado=95000.0000, obtenido=%s', v_bal);

  -- ==========================================================================
  -- UT-BE-08: Seguridad RLS por rol y auditoría en public.audit_logs (tabla)
  -- ==========================================================================
  SELECT COUNT(*) INTO v_audit_cnt
  FROM public.audit_logs
  WHERE tabla = 'remittance_orders'
    AND accion = 'INSERT'
    AND (datos_nuevos->>'id')::UUID = v_order_ars_id;

  ASSERT v_audit_cnt = 1,
    format('FALLO UT-BE-08: Se esperaba 1 registro en audit_logs para orden ARS, obtenido=%s', v_audit_cnt);

  -- atencion_cliente no puede ejecutar register_internal_account_transfer ni ver v_unassigned_account_summary
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::TEXT, 'role', 'authenticated')::TEXT, true);

  BEGIN
    PERFORM public.register_internal_account_transfer(
      v_acc_ars_1, v_acc_ars_2, 100.0000, v_test_date, 'Intento no autorizado', 0
    );
    RAISE EXCEPTION 'FALLO UT-BE-08: atencion_cliente no debería poder ejecutar register_internal_account_transfer';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%Permiso denegado%' THEN
      RAISE;
    END IF;
  END;

  SELECT COUNT(*) INTO v_cnt FROM public.v_unassigned_account_summary;
  ASSERT v_cnt = 0,
    format('FALLO UT-BE-08: atencion_cliente no debe ver filas en v_unassigned_account_summary (visto=%s)', v_cnt);

  RAISE NOTICE 'TODOS LOS UNIT TESTS FEATURE 04 (UT-BE-01 .. UT-BE-08) PASARON EXITOSAMENTE.';
END;
$$;

ROLLBACK;
