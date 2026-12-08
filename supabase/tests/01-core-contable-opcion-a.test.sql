-- ============================================================================
-- Suite de Unit Tests SQL (Patrón AAA) — 01-core-contable-opcion-a
-- Ejecutar en Supabase SQL Editor o psql contra PostgreSQL con schema.sql aplicado.
-- Todo corre dentro de una transacción aislada (BEGIN ... ROLLBACK) sin ensuciar datos.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  -- Usuarios de prueba por rol
  v_admin_id      UUID := '11111111-1111-1111-1111-111111111111';
  v_atencion_id   UUID := '22222222-2222-2222-2222-222222222222';
  v_op_bs_id      UUID := '33333333-3333-3333-3333-333333333333';
  v_op_ctrl_id    UUID := '44444444-4444-4444-4444-444444444444';

  -- Fechas aisladas por caso para evitar interferencia en v_daily_net_profit
  v_date_case1    DATE := DATE '2026-12-01';
  v_date_case2    DATE := DATE '2026-12-02';
  v_date_case3    DATE := DATE '2026-12-03';
  v_cutoff        DATE := DATE '2026-12-01';

  -- IDs de órdenes
  v_order1_id     UUID;
  v_order2_id     UUID;
  v_order3_id     UUID;
  v_cancelled_id  UUID;

  -- Variables de verificación
  v_count         INTEGER;
  v_deleted       INTEGER;
  v_rate          NUMERIC(14, 4);
  v_rec_profit    RECORD;
  v_rec_daily     RECORD;
  v_rec_p2p       RECORD;
  v_rec_payout    RECORD;
  v_failed        BOOLEAN;
BEGIN
  -- ==========================================================================
  -- ARRANGE GLOBAL: Crear usuarios de prueba en auth.users y public.profiles
  -- ==========================================================================
  INSERT INTO auth.users (id, email)
  VALUES
    (v_admin_id,    'admin.test@cambiosdorado.local'),
    (v_atencion_id, 'atencion.test@cambiosdorado.local'),
    (v_op_bs_id,    'opbs.test@cambiosdorado.local'),
    (v_op_ctrl_id,  'opctrl.test@cambiosdorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role)
  VALUES
    (v_admin_id,    'admin.test@cambiosdorado.local',    'Admin Test',            'admin'),
    (v_atencion_id, 'atencion.test@cambiosdorado.local', 'Atención Cliente Test', 'atencion_cliente'),
    (v_op_bs_id,    'opbs.test@cambiosdorado.local',     'Operador Bs Test',      'operador_bs'),
    (v_op_ctrl_id,  'opctrl.test@cambiosdorado.local',   'Operador Control Test', 'operador_control')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  -- ==========================================================================
  -- UT-BE-01: Semillas oficiales de public.binance_accounts
  -- ==========================================================================
  -- Assert
  SELECT COUNT(*) INTO v_count
  FROM public.binance_accounts
  WHERE code IN ('USDT','VES','COP','PEN','CLP','BRL','MXN','EUR','USD-USA','USD-PER','USD-ECU');
  ASSERT v_count = 11, format('UT-BE-01 FAIL: se esperaban 11 cuentas Binance, encontradas %s', v_count);

  SELECT COUNT(*) INTO v_count
  FROM public.binance_accounts
  WHERE ves_operation = 'DIVIDE';
  ASSERT v_count = 1, format('UT-BE-01 FAIL: solo COP debe tener ves_operation=DIVIDE, encontradas %s', v_count);

  RAISE NOTICE 'UT-BE-01 PASS: 11 cuentas Binance sembradas correctamente.';

  -- ==========================================================================
  -- UT-BE-02: Caso 1 — COP -> VES (3.200.000 COP a 3.467 + 12.000 4x1000 + 334 COP)
  -- Esperado: +56.1430 USDT neto / 6.14%
  -- ==========================================================================
  -- Arrange & Act (como atencion_cliente)
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::text, 'role', 'authenticated')::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated';

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, origin_account, destination_account,
    bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest,
    notes, created_by
  ) VALUES (
    v_date_case1, v_cutoff, 'COP', 'VES',
    'RATE', 3.4670, 3200000.0000, ROUND(3200000.0000 / 3.4670, 4),
    'Caso 1: COP -> VES', v_atencion_id
  )
  RETURNING id INTO v_order1_id;

  -- Assert trigger automático ORDEN_CLIENTE en cash_ledger
  SELECT COUNT(*) INTO v_count
  FROM public.cash_ledger
  WHERE order_id = v_order1_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE'
    AND account_code = 'COP'
    AND amount = 3200000.0000;
  ASSERT v_count = 1, 'UT-BE-02 FAIL: trigger no generó el INGRESO ORDEN_CLIENTE en cash_ledger.';

  -- Act (como operador_control): registrar egresos bancarios explícitos (4x1000 + comisión)
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, account_code, entry_type, category, amount, order_id, notes, created_by
  ) VALUES
    (v_date_case1, v_cutoff, 'COP', 'EGRESO', 'GASTO_BANCARIO', 12000.0000, v_order1_id, 'Impuesto 4x1000 explícito', v_op_ctrl_id),
    (v_date_case1, v_cutoff, 'COP', 'EGRESO', 'GASTO_BANCARIO',   334.0000, v_order1_id, 'Comisión bancaria COP',    v_op_ctrl_id);

  -- Assert (como admin): ingeniería inversa exacta
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  SELECT * INTO v_rec_profit
  FROM public.v_order_profitability
  WHERE order_id = v_order1_id;

  ASSERT v_rec_profit.usdt_in = 914.2857,
    format('UT-BE-02 FAIL: usdt_in esperado 914.2857, obtenido %s', v_rec_profit.usdt_in);
  ASSERT v_rec_profit.usdt_out = 854.6187,
    format('UT-BE-02 FAIL: usdt_out esperado 854.6187, obtenido %s', v_rec_profit.usdt_out);
  ASSERT v_rec_profit.gross_profit_usdt = 59.6670,
    format('UT-BE-02 FAIL: gross_profit_usdt esperado 59.6670, obtenido %s', v_rec_profit.gross_profit_usdt);
  ASSERT v_rec_profit.direct_bank_fee_usdt = 3.5240,
    format('UT-BE-02 FAIL: direct_bank_fee_usdt esperado 3.5240, obtenido %s', v_rec_profit.direct_bank_fee_usdt);
  ASSERT v_rec_profit.net_order_profit_usdt = 56.1430,
    format('UT-BE-02 FAIL: net_order_profit_usdt esperado 56.1430, obtenido %s', v_rec_profit.net_order_profit_usdt);
  ASSERT v_rec_profit.net_order_margin_pct = 6.14,
    format('UT-BE-02 FAIL: net_order_margin_pct esperado 6.14, obtenido %s', v_rec_profit.net_order_margin_pct);

  SELECT * INTO v_rec_daily
  FROM public.v_daily_net_profit
  WHERE operation_date = v_date_case1 AND cutoff_period = v_cutoff;

  ASSERT v_rec_daily.net_profit_usdt = 56.1430 AND v_rec_daily.net_margin_pct = 6.14,
    format('UT-BE-02 FAIL: v_daily_net_profit esperado 56.1430 / 6.14%%, obtenido %s / %s%%',
      v_rec_daily.net_profit_usdt, v_rec_daily.net_margin_pct);

  RAISE NOTICE 'UT-BE-02 PASS: Caso 1 COP->VES = +56.1430 USDT neto (6.14%%).';

  -- ==========================================================================
  -- UT-BE-03: Caso 2 — PEN -> CLP comisión fija (352 PEN -> 94.500 CLP + 300 CLP BancoEstado)
  -- Esperado: +9.7143 USDT neto / 9.71%
  -- ==========================================================================
  -- Arrange & Act (atencion_cliente registra la orden)
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::text, 'role', 'authenticated')::text, true);

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, origin_account, destination_account,
    bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest,
    notes, created_by
  ) VALUES (
    v_date_case2, v_cutoff, 'PEN', 'CLP',
    'FIXED_FEE', 10.0000, 352.0000, 94500.0000,
    'Caso 2: PEN -> CLP comisión fija', v_atencion_id
  )
  RETURNING id INTO v_order2_id;

  -- Act (operador_control paga orden != VES + 300 CLP explícitos de BancoEstado)
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);

  SELECT * INTO v_rec_payout
  FROM public.register_order_payout(
    p_order_id         := v_order2_id,
    p_payout_amount    := 94500.0000,
    p_operation_date   := v_date_case2,
    p_cutoff_period    := v_cutoff,
    p_bank_fee_amount  := 300.0000,
    p_bank_fee_account := 'CLP',
    p_notes            := 'Pago CLP cliente',
    p_bank_fee_notes   := 'Comisión transferencia BancoEstado 300 CLP'
  );

  ASSERT v_rec_payout.new_order_status = 'COMPLETED',
    format('UT-BE-03 FAIL: estado esperado COMPLETED, obtenido %s', v_rec_payout.new_order_status);
  ASSERT v_rec_payout.bank_fee_entry_id IS NOT NULL,
    'UT-BE-03 FAIL: no se creó el asiento GASTO_BANCARIO para los 300 CLP.';

  -- Assert (admin verifica rentabilidad)
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  SELECT * INTO v_rec_profit
  FROM public.v_order_profitability
  WHERE order_id = v_order2_id;

  ASSERT v_rec_profit.usdt_in = 100.0000 AND v_rec_profit.usdt_out = 90.0000,
    format('UT-BE-03 FAIL: usdt_in/out esperados 100/90, obtenidos %s/%s', v_rec_profit.usdt_in, v_rec_profit.usdt_out);
  ASSERT v_rec_profit.direct_bank_fee_usdt = 0.2857,
    format('UT-BE-03 FAIL: direct_bank_fee_usdt esperado 0.2857, obtenido %s', v_rec_profit.direct_bank_fee_usdt);
  ASSERT v_rec_profit.net_order_profit_usdt = 9.7143,
    format('UT-BE-03 FAIL: net_order_profit_usdt esperado 9.7143, obtenido %s', v_rec_profit.net_order_profit_usdt);
  ASSERT v_rec_profit.net_order_margin_pct = 9.71,
    format('UT-BE-03 FAIL: net_order_margin_pct esperado 9.71, obtenido %s', v_rec_profit.net_order_margin_pct);

  RAISE NOTICE 'UT-BE-03 PASS: Caso 2 PEN->CLP = +9.7143 USDT neto (9.71%%).';

  -- ==========================================================================
  -- UT-BE-04: Caso 3 — USD-USA -> BRL porcentaje con tasa P2P real 5.72
  -- Esperado: +11.0140 USDT / 5.51%
  -- ==========================================================================
  -- Arrange & Act (operador_control registra conversión P2P real 5720 BRL / 1000 USDT = 5.72)
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);

  SELECT * INTO v_rec_p2p
  FROM public.register_p2p_conversion(
    p_operation_date   := v_date_case3,
    p_cutoff_period    := v_cutoff,
    p_currency_account := 'BRL',
    p_direction        := 'FROM_USDT',
    p_currency_amount  := 5720.0000,
    p_usdt_amount      := 1000.0000,
    p_notes            := 'Fondeo BRL P2P tasa real 5.72'
  );

  ASSERT v_rec_p2p.implied_usdt_rate = 5.7200,
    format('UT-BE-04 FAIL: implied_usdt_rate esperado 5.7200, obtenido %s', v_rec_p2p.implied_usdt_rate);

  v_rate := public.get_effective_usdt_rate('BRL', v_date_case3);
  ASSERT v_rate = 5.7200,
    format('UT-BE-04 FAIL: get_effective_usdt_rate(BRL) esperado 5.7200, obtenido %s', v_rate);

  -- Act (atencion_cliente registra orden 200 USD-USA -> 1.081 BRL)
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::text, 'role', 'authenticated')::text, true);

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, origin_account, destination_account,
    bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest,
    notes, created_by
  ) VALUES (
    v_date_case3, v_cutoff, 'USD-USA', 'BRL',
    'PERCENTAGE', 5.5000, 200.0000, 1081.0000,
    'Caso 3: USD-USA -> BRL porcentaje', v_atencion_id
  )
  RETURNING id INTO v_order3_id;

  -- Assert (admin verifica rentabilidad)
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  SELECT * INTO v_rec_profit
  FROM public.v_order_profitability
  WHERE order_id = v_order3_id;

  ASSERT v_rec_profit.dest_usdt_rate = 5.7200,
    format('UT-BE-04 FAIL: dest_usdt_rate esperado 5.7200, obtenido %s', v_rec_profit.dest_usdt_rate);
  ASSERT v_rec_profit.usdt_in = 200.0000 AND v_rec_profit.usdt_out = 188.9860,
    format('UT-BE-04 FAIL: usdt_in/out esperados 200/188.9860, obtenidos %s/%s', v_rec_profit.usdt_in, v_rec_profit.usdt_out);
  ASSERT v_rec_profit.net_order_profit_usdt = 11.0140,
    format('UT-BE-04 FAIL: net_order_profit_usdt esperado 11.0140, obtenido %s', v_rec_profit.net_order_profit_usdt);
  ASSERT v_rec_profit.net_order_margin_pct = 5.51,
    format('UT-BE-04 FAIL: net_order_margin_pct esperado 5.51, obtenido %s', v_rec_profit.net_order_margin_pct);

  RAISE NOTICE 'UT-BE-04 PASS: Caso 3 USD-USA->BRL con P2P 5.72 = +11.0140 USDT (5.51%%).';

  -- ==========================================================================
  -- UT-BE-05: Pagos parciales 1:N en VES (PENDING -> PARTIAL -> COMPLETED) y rechazo CANCELLED
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_bs_id::text, 'role', 'authenticated')::text, true);

  -- Primer pago parcial
  SELECT * INTO v_rec_payout
  FROM public.register_order_payout(
    p_order_id       := v_order1_id,
    p_payout_amount  := 400000.0000,
    p_operation_date := v_date_case1,
    p_notes          := 'Pago Móvil 1/2'
  );
  ASSERT v_rec_payout.new_order_status = 'PARTIAL',
    format('UT-BE-05 FAIL: tras 1er pago se esperaba PARTIAL, obtenido %s', v_rec_payout.new_order_status);

  -- Segundo pago que completa el monto
  SELECT * INTO v_rec_payout
  FROM public.register_order_payout(
    p_order_id       := v_order1_id,
    p_payout_amount  := ROUND(3200000.0000 / 3.4670, 4) - 400000.0000,
    p_operation_date := v_date_case1,
    p_notes          := 'Pago Móvil 2/2'
  );
  ASSERT v_rec_payout.new_order_status = 'COMPLETED',
    format('UT-BE-05 FAIL: tras 2do pago se esperaba COMPLETED, obtenido %s', v_rec_payout.new_order_status);

  -- Crear orden cancelada como admin e intentar pagarla como operador_bs
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, origin_account, destination_account,
    bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest,
    status, created_by
  ) VALUES (
    v_date_case1, v_cutoff, 'COP', 'VES',
    'RATE', 3.5000, 100000.0000, 28571.4286,
    'CANCELLED', v_admin_id
  )
  RETURNING id INTO v_cancelled_id;

  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_bs_id::text, 'role', 'authenticated')::text, true);

  v_failed := FALSE;
  BEGIN
    PERFORM * FROM public.register_order_payout(v_cancelled_id, 1000.0000, v_date_case1);
  EXCEPTION WHEN check_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-05 FAIL: se permitió registrar pago sobre una orden CANCELLED.';

  RAISE NOTICE 'UT-BE-05 PASS: Transición 1:N PENDING->PARTIAL->COMPLETED y bloqueo CANCELLED.';

  -- ==========================================================================
  -- UT-BE-06: Rechazo de entradas inválidas (CHECK constraints)
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  -- 6.1 Monto <= 0 en remittance_orders
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.remittance_orders (
      origin_account, destination_account, bot_quote_mode, bot_quote_value,
      amount_received_origin, amount_to_deliver_dest, created_by
    ) VALUES ('COP', 'VES', 'RATE', 3.5, 0, 100, v_admin_id);
  EXCEPTION WHEN check_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-06 FAIL: amount_received_origin = 0 no fue rechazado.';

  -- 6.2 Misma moneda origen y destino
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.remittance_orders (
      origin_account, destination_account, bot_quote_mode, bot_quote_value,
      amount_received_origin, amount_to_deliver_dest, created_by
    ) VALUES ('VES', 'VES', 'RATE', 1.0, 100, 100, v_admin_id);
  EXCEPTION WHEN check_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-06 FAIL: origin_account = destination_account no fue rechazado.';

  -- 6.3 GASTO_BANCARIO como INGRESO
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.cash_ledger (
      account_code, entry_type, category, amount, created_by
    ) VALUES ('CLP', 'INGRESO', 'GASTO_BANCARIO', 300, v_admin_id);
  EXCEPTION WHEN check_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-06 FAIL: GASTO_BANCARIO como INGRESO no fue rechazado.';

  -- 6.4 manual_usdt_rate <= 0 en daily_rates
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
    VALUES (v_date_case1, 'CLP', -10.0000, v_admin_id);
  EXCEPTION WHEN check_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-06 FAIL: manual_usdt_rate negativo no fue rechazado.';

  RAISE NOTICE 'UT-BE-06 PASS: Todas las restricciones CHECK rechazaron entradas inválidas.';

  -- ==========================================================================
  -- UT-BE-07: Reglas RLS y segregación de roles
  -- ==========================================================================
  -- 7.1 operador_bs no ve utilidades, no ve audit_logs, no ve órdenes CLP, ni puede pagar CLP
  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_bs_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count FROM public.v_order_profitability;
  ASSERT v_count = 0, 'UT-BE-07 FAIL: operador_bs pudo leer v_order_profitability.';

  SELECT COUNT(*) INTO v_count FROM public.v_daily_net_profit;
  ASSERT v_count = 0, 'UT-BE-07 FAIL: operador_bs pudo leer v_daily_net_profit.';

  SELECT COUNT(*) INTO v_count FROM public.audit_logs;
  ASSERT v_count = 0, 'UT-BE-07 FAIL: operador_bs pudo leer audit_logs.';

  SELECT COUNT(*) INTO v_count FROM public.remittance_orders WHERE destination_account <> 'VES';
  ASSERT v_count = 0, 'UT-BE-07 FAIL: operador_bs vio órdenes con destino distinto de VES.';

  v_failed := FALSE;
  BEGIN
    PERFORM * FROM public.register_order_payout(v_order2_id, 1000.0000, v_date_case2);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-07 FAIL: operador_bs pudo pagar una orden destino CLP.';

  -- 7.2 operador_control no ve utilidades/audit_logs, no puede pagar VES, no puede hacer DELETE
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count FROM public.v_order_profitability;
  ASSERT v_count = 0, 'UT-BE-07 FAIL: operador_control pudo leer v_order_profitability.';

  SELECT COUNT(*) INTO v_count FROM public.audit_logs;
  ASSERT v_count = 0, 'UT-BE-07 FAIL: operador_control pudo leer audit_logs.';

  v_failed := FALSE;
  BEGIN
    PERFORM * FROM public.register_order_payout(v_order1_id, 100.0000, v_date_case1);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-07 FAIL: operador_control pudo pagar una orden destino VES.';

  DELETE FROM public.cash_ledger WHERE order_id = v_order1_id;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  ASSERT v_deleted = 0, 'UT-BE-07 FAIL: operador_control logró ejecutar DELETE en cash_ledger.';

  DELETE FROM public.remittance_orders WHERE id = v_order1_id;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  ASSERT v_deleted = 0, 'UT-BE-07 FAIL: operador_control logró ejecutar DELETE en remittance_orders.';

  -- 7.3 atencion_cliente no puede registrar conversiones P2P ni ver utilidades
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count FROM public.v_daily_net_profit;
  ASSERT v_count = 0, 'UT-BE-07 FAIL: atencion_cliente pudo leer v_daily_net_profit.';

  v_failed := FALSE;
  BEGIN
    PERFORM * FROM public.register_p2p_conversion(v_date_case3, v_cutoff, 'BRL', 'TO_USDT', 572.0000, 100.0000);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-07 FAIL: atencion_cliente pudo ejecutar register_p2p_conversion.';

  RAISE NOTICE 'UT-BE-07 PASS: Segregación RLS y permisos de roles verificados.';

  -- ==========================================================================
  -- UT-BE-08: Disparo automático de audit_logs en daily_rates, remittance_orders y cash_ledger
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  VALUES (v_date_case2, 'PEN', 3.5500, v_op_ctrl_id);

  -- Verificar como admin que audit_logs registró mutaciones de las 3 tablas
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count FROM public.audit_logs WHERE tabla = 'daily_rates' AND accion = 'INSERT';
  ASSERT v_count >= 1, 'UT-BE-08 FAIL: no se registró auditoría para daily_rates.';

  SELECT COUNT(*) INTO v_count FROM public.audit_logs WHERE tabla = 'remittance_orders' AND accion = 'INSERT';
  ASSERT v_count >= 3, format('UT-BE-08 FAIL: se esperaban >=3 registros INSERT de remittance_orders en audit_logs, encontrados %s', v_count);

  SELECT COUNT(*) INTO v_count FROM public.audit_logs WHERE tabla = 'cash_ledger' AND accion = 'INSERT';
  ASSERT v_count >= 6, format('UT-BE-08 FAIL: se esperaban >=6 registros INSERT de cash_ledger en audit_logs, encontrados %s', v_count);

  RAISE NOTICE 'UT-BE-08 PASS: Triggers de audit_logs verificados en daily_rates, remittance_orders y cash_ledger.';
  RAISE NOTICE '=== TODOS LOS UNIT TESTS (UT-BE-01 .. UT-BE-08) PASARON EXITOSAMENTE ===';
END $$;

ROLLBACK;
