-- ============================================================================
-- Feature 09 — Salidas Bs Tipificadas y Envíos Control
-- Ejecutar después de supabase/migrations/09_salidas_bs_y_envios_control.sql.
-- Todo el fixture y sus auditorías se revierten al finalizar.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_admin_id UUID := gen_random_uuid();
  v_control_id UUID := gen_random_uuid();
  v_atencion_id UUID := gen_random_uuid();
  v_op_bs_id UUID := gen_random_uuid();
  v_test_date DATE := CURRENT_DATE;
  v_cutoff_period DATE := DATE_TRUNC('month', CURRENT_DATE)::DATE;
  v_acc_ves UUID;
  v_acc_cop UUID;
  v_entry_id UUID;
  v_order_id UUID;
  v_normal_order_id UUID;
  v_inverse_order_id UUID;
  v_inverse_divide_order_id UUID;
  v_legacy_inverse_order_id UUID;
  v_closed_cutoff_inverse_order_id UUID;
  v_inverse_payout_entry_id UUID;
  v_collection_entry_id UUID;
  v_order_rec RECORD;
  v_cutoff_id UUID;
  v_cutoff_row public.cutoffs;
  v_expected_egresos NUMERIC(14, 4);
  v_cash_before NUMERIC(14, 4);
  v_cash_after NUMERIC(14, 4);
  v_profit_before_payout NUMERIC(14, 4);
  v_profit_after_operating NUMERIC(14, 4);
  v_profit_after_non_operating NUMERIC(14, 4);
  v_operating_before NUMERIC(14, 4);
  v_operating_after NUMERIC(14, 4);
  v_rejected BOOLEAN;
  v_audit_count INTEGER;
  v_assignment_count INTEGER;
BEGIN
  -- ARRANGE: perfiles de negocio, tasas y cuentas por dueño.
  INSERT INTO auth.users (id, email) VALUES
    (v_admin_id, 'admin_test_09@dorado.local'),
    (v_control_id, 'control_test_09@dorado.local'),
    (v_atencion_id, 'atencion_test_09@dorado.local'),
    (v_op_bs_id, 'opbs_test_09@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role) VALUES
    (v_admin_id, 'admin_test_09@dorado.local', 'Admin Test 09', 'admin'),
    (v_control_id, 'control_test_09@dorado.local', 'Control Test 09', 'operador_control'),
    (v_atencion_id, 'atencion_test_09@dorado.local', 'Atencion Test 09', 'atencion_cliente'),
    (v_op_bs_id, 'opbs_test_09@dorado.local', 'Op Bs Test 09', 'operador_bs')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by) VALUES
    (v_test_date, 'VES', 40.0000, v_admin_id),
    (v_test_date, 'COP', 4000.0000, v_admin_id)
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET manual_usdt_rate = EXCLUDED.manual_usdt_rate;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES ('Test Owner VES 09', 'VES-Test-09', 'VES', 0.0000, v_control_id)
  RETURNING id INTO v_acc_ves;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES ('Test Owner COP 09', 'COP-Test-09', 'COP', 0.0000, v_control_id)
  RETURNING id INTO v_acc_cop;

  ASSERT has_function_privilege(
    'authenticated',
    'public.register_bs_outflow(date,date,text,numeric,uuid,text)',
    'EXECUTE'
  ), 'authenticated debe poder ejecutar register_bs_outflow';
  ASSERT NOT has_function_privilege(
    'anon',
    'public.register_bs_outflow(date,date,text,numeric,uuid,text)',
    'EXECUTE'
  ), 'anon no debe poder ejecutar register_bs_outflow';
  ASSERT has_function_privilege(
    'authenticated',
    'public.register_control_remittance(date,date,date,text,text,uuid,text,numeric,text,numeric,numeric,text)',
    'EXECUTE'
  ), 'authenticated debe poder ejecutar register_control_remittance';
  ASSERT NOT has_function_privilege(
    'anon',
    'public.register_control_remittance(date,date,date,text,text,uuid,text,numeric,text,numeric,numeric,text)',
    'EXECUTE'
  ), 'anon no debe poder ejecutar register_control_remittance';
  ASSERT has_function_privilege(
    'authenticated',
    'public.register_control_receivable_collection(uuid,date,date,date,uuid,text)',
    'EXECUTE'
  ), 'authenticated debe poder ejecutar register_control_receivable_collection';
  ASSERT NOT has_function_privilege(
    'anon',
    'public.register_control_receivable_collection(uuid,date,date,date,uuid,text)',
    'EXECUTE'
  ), 'anon no debe poder ejecutar register_control_receivable_collection';

  -- Arrange de rentabilidad y caja antes de las salidas de prueba.
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';

  SELECT COALESCE(total_egresos, 0)
  INTO v_cash_before
  FROM public.v_daily_cash_closing
  WHERE operation_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND account_code = 'VES';
  v_cash_before := COALESCE(v_cash_before, 0);

  SELECT COALESCE(total_operating_expenses_usdt, 0)
  INTO v_operating_before
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND cutoff_id IS NULL;
  v_operating_before := COALESCE(v_operating_before, 0);
  EXECUTE 'RESET ROLE';

  -- UT-09-01: las categorías tienen que cumplir categoría, tipo, cuenta y comentario.
  v_rejected := FALSE;
  BEGIN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, account_code, entry_type, category, amount, notes, created_by, entered_by
    ) VALUES (
      v_test_date, v_cutoff_period, 'VES', 'EGRESO', 'INVALIDA_09', 1, 'test', v_admin_id, v_admin_id
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-01: una categoría ajena al contrato debe violar CHECK';

  v_rejected := FALSE;
  BEGIN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, account_code, entry_type, category, amount, notes, created_by, entered_by
    ) VALUES (
      v_test_date, v_cutoff_period, 'COP', 'EGRESO', 'DELIVERY', 1, 'test', v_admin_id, v_admin_id
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-01: una categoría nueva no admite moneda distinta de VES';

  v_rejected := FALSE;
  BEGIN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, account_code, entry_type, category, amount, notes, created_by, entered_by
    ) VALUES (
      v_test_date, v_cutoff_period, 'VES', 'INGRESO', 'PRESTAMO', 1, 'test', v_admin_id, v_admin_id
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-01: las categorías nuevas son siempre EGRESO';

  v_rejected := FALSE;
  BEGIN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, account_code, entry_type, category, amount, notes, created_by, entered_by
    ) VALUES (
      v_test_date, v_cutoff_period, 'VES', 'EGRESO', 'RECARGA_SALDO', 1, '   ', v_admin_id, v_admin_id
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-01: las categorías nuevas requieren comentario no vacío';

  -- UT-09-02: autoridad de register_bs_outflow proviene de profiles.role.
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_atencion_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_bs_outflow(
      v_test_date, v_cutoff_period, 'RECARGA_SALDO', 10.0000, NULL, 'debe denegarse'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-02: atencion_cliente no puede registrar salidas Bs';
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_bs_outflow(
      v_test_date, v_cutoff_period, 'GASTO_BANCARIO', 10.0000, NULL, 'categoría heredada no aceptada aquí'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-02: register_bs_outflow acepta solo las seis categorías nuevas';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_bs_outflow(
      v_test_date, v_cutoff_period, 'RECARGA_SALDO', 0.0000, NULL, 'monto inválido'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-02: no se aceptan montos cero';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_bs_outflow(
      v_test_date, v_cutoff_period, 'RECARGA_SALDO', 1.0000, NULL, '  '
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-02: no se acepta comentario vacío';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_bs_outflow(
      v_test_date, v_cutoff_period, 'RECARGA_SALDO', 1.0000, v_acc_cop, 'cuenta no VES'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-02: la cuenta de propietario debe ser VES';

  -- UT-09-03: registrar las cuatro categorías operativas más préstamo/pago solicitado.
  SELECT entry_id INTO v_entry_id
  FROM public.register_bs_outflow(v_test_date, v_cutoff_period, 'RECARGA_SALDO', 40, v_acc_ves, 'Test 09 recarga');
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE id = v_entry_id AND account_code = 'VES' AND entry_type = 'EGRESO'
      AND category = 'RECARGA_SALDO' AND owner_account_id = v_acc_ves
      AND notes = 'Test 09 recarga' AND voucher_date = v_test_date
      AND processed_date = CURRENT_DATE AND entered_by = v_op_bs_id
  ), 'UT-09-03: metadatos/propietario de RECARGA_SALDO incorrectos';

  PERFORM * FROM public.register_bs_outflow(v_test_date, v_cutoff_period, 'DELIVERY', 40, NULL, 'Test 09 delivery');
  PERFORM * FROM public.register_bs_outflow(v_test_date, v_cutoff_period, 'PAGO_SUELDO_BS', 40, NULL, 'Test 09 sueldo');
  PERFORM * FROM public.register_bs_outflow(v_test_date, v_cutoff_period, 'DIFERENCIA_AVANCE', 40, NULL, 'Test 09 diferencia');

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
      'RATE', 40.0000, 'NORMAL', 1.0000, NULL, 'rol operador_bs'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-03: operador_bs no puede registrar remesas Control';

  EXECUTE 'RESET ROLE';
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM * FROM public.register_bs_outflow(
    v_test_date, v_cutoff_period, 'PAGO_SOLICITADO', 1.0000, NULL, 'Test 09 admin outflow'
  );

  SELECT total_operating_expenses_usdt, net_profit_usdt
  INTO v_operating_after, v_profit_after_operating
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND cutoff_id IS NULL;
  ASSERT v_operating_after - v_operating_before = 4.0000,
    format('UT-09-03: gastos operativos USDT deben subir 4; subieron %s', v_operating_after - v_operating_before);

  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM * FROM public.register_bs_outflow(v_test_date, v_cutoff_period, 'PRESTAMO', 20, v_acc_ves, 'Test 09 prestamo');
  PERFORM * FROM public.register_bs_outflow(v_test_date, v_cutoff_period, 'PAGO_SOLICITADO', 10, NULL, 'Test 09 pago solicitado');
  EXECUTE 'RESET ROLE';

  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT net_profit_usdt INTO v_profit_after_non_operating
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND cutoff_id IS NULL;
  ASSERT v_profit_after_non_operating = v_profit_after_operating,
    'UT-09-03: PRESTAMO y PAGO_SOLICITADO no deben afectar rentabilidad';
  EXECUTE 'RESET ROLE';

  -- UT-09-04: remesas normales RATE (DIVIDE y MULTIPLY) con redondeo servidor,
  -- modo normal no RATE, owner/currency, fechas y asiento INGRESO automáticos.
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';

  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'COP', 'VES', v_acc_cop,
    'RATE', 3.0000, 'NORMAL', 1.0000, 999.0000, 'Test normal divide rounding'
  );
  v_normal_order_id := v_order_rec.order_id;
  ASSERT v_order_rec.amount_to_deliver_dest = 0.3333,
    format('UT-09-04: normal DIVIDE debía redondear 1/3 a 0.3333; obtuvo %s', v_order_rec.amount_to_deliver_dest);
  ASSERT v_order_rec.receivable_status = 'NOT_APPLICABLE',
    'UT-09-04: remesa NORMAL no debe crear cuenta por cobrar';
  ASSERT EXISTS (
    SELECT 1 FROM public.remittance_orders o
    WHERE o.id = v_order_rec.order_id AND o.operation_date = v_test_date
      AND o.cutoff_period = v_cutoff_period AND o.voucher_date = v_test_date
      AND o.processed_date = CURRENT_DATE AND o.entered_by = v_control_id
      AND o.calculation_mode = 'NORMAL' AND o.origin_owner_account_id = v_acc_cop
  ), 'UT-09-04: remittance_orders no guardó fechas, actor, propietario y modo';
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger cl
    WHERE cl.order_id = v_order_rec.order_id AND cl.entry_type = 'INGRESO'
      AND cl.category = 'ORDEN_CLIENTE' AND cl.account_code = 'COP'
      AND cl.amount = 1.0000 AND cl.owner_account_id = v_acc_cop
  ), 'UT-09-04: trigger no creó el ingreso ORDEN_CLIENTE correcto';
  ASSERT NOT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE order_id = v_order_rec.order_id AND entry_type = 'EGRESO'
  ), 'UT-09-04: la remesa no debe crear egresos';

  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'RATE', 3.0000, 'NORMAL', 1.2345, 0.0000, 'Test normal multiply'
  );
  ASSERT v_order_rec.amount_to_deliver_dest = 3.7035,
    format('UT-09-04: normal MULTIPLY debía dar 3.7035; obtuvo %s', v_order_rec.amount_to_deliver_dest);

  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'PERCENTAGE', 0.0500, 'NORMAL', 5.0000, 4.7500, 'Test normal percentage'
  );
  ASSERT v_order_rec.amount_to_deliver_dest = 4.7500,
    'UT-09-04: el modo NORMAL no RATE debe aceptar el monto destino explícito';

  -- UT-09-05: modo inverso RATE, ambas operaciones inversas y validación de modo.
  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'RATE', 3.0000, 'INVERSE', NULL, 1.0000, 'Test inverse multiply rounding'
  );
  ASSERT v_order_rec.amount_received_origin = 0.3333
    AND v_order_rec.calculation_mode = 'INVERSE',
    format('UT-09-05: inverse MULTIPLY debía redondear 1/3 a 0.3333; obtuvo %s', v_order_rec.amount_received_origin);
  v_inverse_order_id := v_order_rec.order_id;
  ASSERT v_order_rec.receivable_status = 'PENDING',
    'UT-09-05: remesa inverse debe crear cuenta por cobrar pendiente';
  ASSERT EXISTS (
    SELECT 1 FROM public.remittance_orders o
    WHERE o.id = v_inverse_order_id AND o.status = 'COMPLETED'
      AND o.receivable_status = 'PENDING'
  ), 'UT-09-05: el envío inverse debe quedar COMPLETED pero por cobrar';
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger cl
    WHERE cl.order_id = v_inverse_order_id AND cl.account_code = 'VES'
      AND cl.entry_type = 'EGRESO' AND cl.category = 'PAGO_VES' AND cl.amount = 1.0000
  ), 'UT-09-05: inverse debe registrar el VES realmente enviado';
  ASSERT NOT EXISTS (
    SELECT 1 FROM public.cash_ledger cl
    WHERE cl.order_id = v_inverse_order_id AND cl.entry_type = 'INGRESO'
      AND cl.category = 'ORDEN_CLIENTE'
  ), 'UT-09-05: inverse no debe registrar ingreso antes del cobro';

  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'COP', 'VES', v_acc_cop,
    'RATE', 3.0000, 'INVERSE', NULL, 1.0000, 'Test inverse divide'
  );
  ASSERT v_order_rec.amount_received_origin = 3.0000,
    format('UT-09-05: inverse DIVIDE debía dar 3.0000; obtuvo %s', v_order_rec.amount_received_origin);
  v_inverse_divide_order_id := v_order_rec.order_id;
  ASSERT v_order_rec.receivable_status = 'PENDING'
    AND EXISTS (
      SELECT 1 FROM public.remittance_orders o
      WHERE o.id = v_inverse_divide_order_id AND o.status = 'COMPLETED'
        AND o.receivable_status = 'PENDING'
    ), 'UT-09-05: inverse DIVIDE debe quedar enviado y pendiente de cobro';
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger cl
    WHERE cl.order_id = v_inverse_divide_order_id AND cl.category = 'PAGO_VES'
      AND cl.entry_type = 'EGRESO' AND cl.amount = 1.0000
  ) AND NOT EXISTS (
    SELECT 1 FROM public.cash_ledger cl
    WHERE cl.order_id = v_inverse_divide_order_id AND cl.category = 'ORDEN_CLIENTE'
      AND cl.entry_type = 'INGRESO'
  ), 'UT-09-05: inverse DIVIDE no debe recibir ingreso hasta su cobro';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'USDT', 'COP', NULL,
      'RATE', 3.0000, 'INVERSE', NULL, 1.0000, 'inverse destino no VES'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: INVERSE requiere cuenta destino VES';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
      'PERCENTAGE', 0.0500, 'INVERSE', NULL, 1.0000, 'inverse no RATE'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: INVERSE no admite FIXED_FEE ni PERCENTAGE';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'COP', 'VES', v_acc_cop,
      'RATE', 0.0000, 'NORMAL', 1.0000, NULL, 'rate cero'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: RATE debe ser positivo';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'COP', 'VES', v_acc_cop,
      'RATE', 3.0000, 'INVERSE', NULL, 0.0000, 'destino cero'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: INVERSE requiere monto destino positivo';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'COP', 'VES', v_acc_ves,
      'RATE', 3.0000, 'NORMAL', 1.0000, NULL, 'propietario incompatible'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: la cuenta propietaria debe coincidir con la moneda origen';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_remittance(
      v_test_date, v_cutoff_period, v_test_date, 'COP', 'COP', v_acc_cop,
      'RATE', 3.0000, 'NORMAL', 1.0000, NULL, 'cuentas iguales'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: origen y destino deben ser distintos';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_receivable_collection(
      v_normal_order_id, v_test_date, v_cutoff_period, v_test_date, NULL, 'normal no cobrable'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: una orden NORMAL no genera cuenta por cobrar';

  v_rejected := FALSE;
  BEGIN
    UPDATE public.remittance_orders
    SET receivable_status = 'PENDING'
    WHERE id = v_normal_order_id;
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: consistency CHECK no permite normal con receivable_status PENDING';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_receivable_collection(
      v_inverse_divide_order_id, v_test_date, v_cutoff_period, v_test_date, v_acc_ves, 'owner incorrecto'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-05: el propietario de cobro debe coincidir con la moneda origen';

  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'RATE', 40.0000, 'INVERSE', NULL, 4.0000, 'Legacy income reconciliation guard'
  );
  v_legacy_inverse_order_id := v_order_rec.order_id;
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    account_code, entry_type, category, amount, order_id, notes, created_by
  ) VALUES (
    v_test_date, v_cutoff_period, v_test_date, CURRENT_DATE, NOW(), v_control_id,
    'USDT', 'INGRESO', 'ORDEN_CLIENTE', v_order_rec.amount_received_origin,
    v_legacy_inverse_order_id, 'Simulated pre-migration automatic income', v_control_id
  );

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_receivable_collection(
      v_legacy_inverse_order_id, v_test_date, v_cutoff_period, v_test_date, NULL,
      'Must reconcile legacy income first'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected,
    'UT-09-05: collection must be blocked until a legacy automatic income is reconciled';
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT * INTO v_order_rec
  FROM public.register_control_receivable_collection(
    v_inverse_order_id, v_test_date, v_cutoff_period, v_test_date, NULL, 'Test collection admin'
  );
  ASSERT v_order_rec.receivable_status = 'COLLECTED',
    'UT-09-05: admin debe poder cobrar una remesa inverse pendiente';
  EXECUTE 'RESET ROLE';

  -- UT-09-06: solo Control/Admin puede cobrar; cobro completo y duplicado rechazado.
  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_receivable_collection(
      v_inverse_order_id, v_test_date, v_cutoff_period, v_test_date, NULL, 'rol incorrecto'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-06: operador_bs no puede cobrar cuentas por cobrar';
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT * INTO v_order_rec
  FROM public.register_control_receivable_collection(
    v_inverse_divide_order_id, v_test_date, v_cutoff_period, v_test_date,
    v_acc_cop, 'Test collection COP'
  );
  v_collection_entry_id := v_order_rec.collection_entry_id;
  ASSERT v_order_rec.order_id = v_inverse_divide_order_id
    AND v_order_rec.receivable_status = 'COLLECTED',
    'UT-09-06: cobro debe devolver la orden y estado COLLECTED';
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger cl
    WHERE cl.id = v_collection_entry_id AND cl.order_id = v_inverse_divide_order_id
      AND cl.account_code = 'COP' AND cl.owner_account_id = v_acc_cop
      AND cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE'
      AND cl.amount = 3.0000 AND cl.operation_date = v_test_date
      AND cl.cutoff_period = v_cutoff_period AND cl.voucher_date = v_test_date
      AND cl.processed_date = CURRENT_DATE AND cl.entered_by = v_control_id
  ), 'UT-09-06: cobro debe registrar el total adeudado con fechas/owner correctos';
  ASSERT (
    SELECT receivable_status FROM public.remittance_orders WHERE id = v_inverse_divide_order_id
  ) = 'COLLECTED', 'UT-09-06: orden debe quedar marcada COLLECTED';
  ASSERT (
    SELECT COUNT(*) FROM public.cash_ledger
    WHERE order_id = v_inverse_divide_order_id
      AND entry_type = 'INGRESO' AND category = 'ORDEN_CLIENTE'
  ) = 1, 'UT-09-06: debe existir exactamente un ingreso al cobrar';

  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_control_receivable_collection(
      v_inverse_divide_order_id, v_test_date, v_cutoff_period, v_test_date,
      v_acc_cop, 'cobro duplicado'
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-06: un cobro duplicado debe rechazarse';
  EXECUTE 'RESET ROLE';

  -- Control no puede usar la RPC de salidas Bs.
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  v_rejected := FALSE;
  BEGIN
    PERFORM * FROM public.register_bs_outflow(
      v_test_date, v_cutoff_period, 'DELIVERY', 1.0000, NULL, 'rol incorrecto'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-07: operador_control no puede registrar salidas Bs';
  EXECUTE 'RESET ROLE';

  -- UT-09-07: operador_bs conserva compatibilidad con PAGO_VES + GASTO_BANCARIO.
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'RATE', 40.0000, 'NORMAL', 1.0000, NULL, 'Order payout compatibility'
  );
  v_order_id := v_order_rec.order_id;
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT net_profit_usdt INTO v_profit_before_payout
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND cutoff_id IS NULL;
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM * FROM public.register_order_payout(
    v_order_id, 10.0000, v_test_date, v_cutoff_period, 1.0000, 'VES',
    'Test payout VES', 'Test bank fee', v_acc_ves
  );
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE order_id = v_order_id AND category = 'PAGO_VES' AND entry_type = 'EGRESO'
  ), 'UT-09-07: PAGO_VES existente dejó de funcionar';
  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE order_id = v_order_id AND category = 'GASTO_BANCARIO' AND entry_type = 'EGRESO' AND amount = 1.0000
  ), 'UT-09-07: la comisión bancaria asociada al pago debe conservarse';
  EXECUTE 'RESET ROLE';

  -- Rentabilidad por orden sigue contando exclusivamente GASTO_BANCARIO.
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  ASSERT (
    SELECT direct_bank_fee_usdt
    FROM public.v_order_profitability
    WHERE order_id = v_order_id
  ) = 0.0250, 'UT-09-08: rentabilidad por orden debe mantener solo GASTO_BANCARIO';
  EXECUTE 'RESET ROLE';

  -- UT-09-09: la vista diaria refleja egresos y exclusión financiera correcta.
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT COALESCE(total_egresos, 0)
  INTO v_cash_after
  FROM public.v_daily_cash_closing
  WHERE operation_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND account_code = 'VES';
  v_cash_after := COALESCE(v_cash_after, 0);
  v_expected_egresos := 40.0000 * 4 + 20.0000 + 10.0000 + 1.0000
    + 1.0000 + 1.0000 + 10.0000 + 1.0000;
  ASSERT v_cash_after - v_cash_before = v_expected_egresos,
    format('UT-09-09: egresos VES debían aumentar %s, aumentaron %s',
      v_expected_egresos, v_cash_after - v_cash_before);

  SELECT total_operating_expenses_usdt, net_profit_usdt
  INTO v_operating_after, v_profit_after_non_operating
  FROM public.v_daily_net_profit
  WHERE processed_date = v_test_date
    AND cutoff_period = v_cutoff_period
    AND cutoff_id IS NULL;
  ASSERT v_operating_after - v_operating_before = 4.0000,
    'UT-09-09: solo las cuatro categorías operativas reducen rentabilidad';
  ASSERT v_profit_after_non_operating = v_profit_before_payout - 0.0250,
    'UT-09-09: préstamo/pago solicitado excluidos; comisión bancaria sigue reduciendo rentabilidad';
  EXECUTE 'RESET ROLE';

  -- admin también tiene permiso explícito para crear remesas Control.
  EXECUTE 'SET LOCAL ROLE authenticated';
  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'RATE', 40.0000, 'NORMAL', 2.0000, NULL, 'Test 09 admin remittance'
  );
  ASSERT v_order_rec.order_id IS NOT NULL AND v_order_rec.amount_to_deliver_dest = 80.0000,
    'UT-09-09: admin debe poder registrar remesas Control';
  EXECUTE 'RESET ROLE';

  -- UT-09-10: trigger de auditoría conserva calculation_mode y category.
  SELECT COUNT(*) INTO v_audit_count
  FROM public.audit_logs al
  WHERE al.tabla = 'remittance_orders'
    AND al.accion = 'INSERT'
    AND (al.datos_nuevos->>'id')::UUID = v_inverse_order_id
    AND al.datos_nuevos->>'calculation_mode' = 'INVERSE'
    AND al.datos_nuevos->>'receivable_status' = 'PENDING';
  ASSERT v_audit_count = 1, 'UT-09-10: audit_logs debe registrar modo inverse y cuenta por cobrar pendiente';

  SELECT id INTO v_inverse_payout_entry_id
  FROM public.cash_ledger
  WHERE order_id = v_inverse_order_id AND category = 'PAGO_VES' AND entry_type = 'EGRESO';
  ASSERT (
    SELECT COUNT(*) FROM public.audit_logs al
    WHERE al.tabla = 'cash_ledger' AND al.accion = 'INSERT'
      AND (al.datos_nuevos->>'id')::UUID = v_inverse_payout_entry_id
      AND al.datos_nuevos->>'category' = 'PAGO_VES'
  ) = 1, 'UT-09-10: audit_logs debe registrar el egreso PAGO_VES inverse';

  ASSERT (
    SELECT COUNT(*) FROM public.audit_logs al
    WHERE al.tabla = 'cash_ledger' AND al.accion = 'INSERT'
      AND (al.datos_nuevos->>'id')::UUID = v_collection_entry_id
      AND al.datos_nuevos->>'category' = 'ORDEN_CLIENTE'
  ) = 1, 'UT-09-10: audit_logs debe registrar el ingreso cobrado';

  ASSERT (
    SELECT COUNT(*) FROM public.audit_logs al
    WHERE al.tabla = 'remittance_orders' AND al.accion = 'UPDATE'
      AND (al.datos_nuevos->>'id')::UUID = v_inverse_divide_order_id
      AND al.datos_nuevos->>'receivable_status' = 'COLLECTED'
  ) = 1, 'UT-09-10: audit_logs debe registrar el cambio a COLLECTED';

  SELECT COUNT(*) INTO v_audit_count
  FROM public.audit_logs al
  WHERE al.tabla = 'cash_ledger'
    AND al.accion = 'INSERT'
    AND (al.datos_nuevos->>'id')::UUID = v_entry_id
    AND al.datos_nuevos->>'category' = 'RECARGA_SALDO';
  ASSERT v_audit_count = 1, 'UT-09-10: audit_logs debe registrar category RECARGA_SALDO';

  -- UT-09-11: cierre del cutoff resta gastos operativos, no duplica comisiones.
  INSERT INTO public.cutoffs (name, start_date, end_date, created_by)
  VALUES ('Feature 09 test cutoff', v_test_date, v_test_date, v_admin_id)
  RETURNING id INTO v_cutoff_id;

  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_op_bs_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  v_rejected := FALSE;
  BEGIN
    PERFORM public.assign_operating_expenses_to_cutoff(v_cutoff_id, ARRAY[v_entry_id]);
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-11: operador_bs no puede asignar gastos operativos a cortes';
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  v_rejected := FALSE;
  BEGIN
    PERFORM public.assign_operating_expenses_to_cutoff(
      v_cutoff_id, ARRAY[v_entry_id, gen_random_uuid()]
    );
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected
    AND (SELECT cutoff_id IS NULL FROM public.cash_ledger WHERE id = v_entry_id),
    'UT-09-11: una selección inválida debe rechazarse sin asignación parcial';

  SELECT public.assign_operating_expenses_to_cutoff(v_cutoff_id, ARRAY[v_entry_id])
  INTO v_assignment_count;
  ASSERT v_assignment_count = 1
    AND (SELECT cutoff_id = v_cutoff_id FROM public.cash_ledger WHERE id = v_entry_id),
    'UT-09-11: el egreso operativo debe asignarse al corte indicado';

  v_rejected := FALSE;
  BEGIN
    PERFORM public.assign_operating_expenses_to_cutoff(v_cutoff_id, ARRAY[v_entry_id]);
  EXCEPTION WHEN check_violation THEN
    v_rejected := TRUE;
  END;
  ASSERT v_rejected, 'UT-09-11: un egreso ya asignado no se puede reasignar';

  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_control_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  SELECT * INTO v_order_rec
  FROM public.register_control_remittance(
    v_test_date, v_cutoff_period, v_test_date, 'USDT', 'VES', NULL,
    'RATE', 40.0000, 'INVERSE', NULL, 4.0000, 'Pending across cutoff closure'
  );
  v_closed_cutoff_inverse_order_id := v_order_rec.order_id;
  EXECUTE 'RESET ROLE';

  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin_id::TEXT, 'role', 'authenticated')::TEXT,
    true
  );
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM public.assign_to_cutoff(v_cutoff_id, ARRAY[v_closed_cutoff_inverse_order_id]);

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by, cutoff_id,
    account_code, entry_type, category, amount, notes, created_by
  ) VALUES
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, NOW(), v_admin_id, v_cutoff_id,
     'VES', 'EGRESO', 'GASTO_BANCARIO', 4.0000, 'Test cutoff bank fee', v_admin_id),
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, NOW(), v_admin_id, v_cutoff_id,
     'VES', 'EGRESO', 'PRESTAMO', 400.0000, 'Test cutoff loan', v_admin_id),
    (v_test_date, v_cutoff_period, v_test_date, v_test_date, NOW(), v_admin_id, v_cutoff_id,
     'VES', 'EGRESO', 'PAGO_SOLICITADO', 200.0000, 'Test cutoff requested payment', v_admin_id);

  SELECT * INTO v_cutoff_row
  FROM public.close_cutoff(v_cutoff_id, 'Feature 09 cutoff test');
  ASSERT v_cutoff_row.snapshot_bank_fees_usdt = 0.1000,
    format('UT-09-11: snapshot_bank_fees_usdt debía ser 0.1000; obtuvo %s', v_cutoff_row.snapshot_bank_fees_usdt);
  ASSERT v_cutoff_row.snapshot_net_profit_usdt = -1.1000,
    format('UT-09-11: snapshot_net_profit_usdt debía restar 1.0000 operativo + 0.1000 comisión; obtuvo %s',
      v_cutoff_row.snapshot_net_profit_usdt);

  SELECT * INTO v_order_rec
  FROM public.register_control_receivable_collection(
    v_closed_cutoff_inverse_order_id, v_test_date, v_cutoff_period, v_test_date, NULL,
    'Collect after source cutoff closed'
  );
  ASSERT v_order_rec.receivable_status = 'COLLECTED'
    AND (
      SELECT cutoff_id = v_cutoff_id
        AND receivable_status = 'COLLECTED'
      FROM public.remittance_orders
      WHERE id = v_closed_cutoff_inverse_order_id
    ), 'UT-09-11: cobrar después del cierre solo cambia el estado, conserva cutoff original';
  EXECUTE 'RESET ROLE';

  RAISE NOTICE 'Feature 09 assertions completadas.';
END;
$$;

ROLLBACK;
