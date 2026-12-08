-- ============================================================================
-- Suite de Unit Tests SQL (Patrón AAA) — 02-cierre-diario-y-cuentas-caja
-- Ejecutar en Supabase SQL Editor o psql contra PostgreSQL con schema.sql
-- (o migración 02_cierre_diario_y_cuentas_caja.sql) aplicado.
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

  -- Fecha aislada para evitar colisiones con datos existentes
  v_test_date     DATE := DATE '2026-12-15';
  v_cutoff        DATE := DATE '2026-12-01';

  -- IDs de cuentas y cierres
  v_acc_col_id    UUID;
  v_acc_zelle_id  UUID;
  v_closing1_id   UUID;
  v_closing2_id   UUID;
  v_closing3_id   UUID;

  -- Variables de verificación
  v_rec_bal       RECORD;
  v_rec_daily     RECORD;
  v_rec_closing   RECORD;
  v_count         INTEGER;
  v_affected      INTEGER;
  v_failed        BOOLEAN;
BEGIN
  -- ==========================================================================
  -- ARRANGE GLOBAL: Crear usuarios de prueba en auth.users y public.profiles
  -- ==========================================================================
  INSERT INTO auth.users (id, email)
  VALUES
    (v_admin_id,    'admin.test02@cambiosdorado.local'),
    (v_atencion_id, 'atencion.test02@cambiosdorado.local'),
    (v_op_bs_id,    'opbs.test02@cambiosdorado.local'),
    (v_op_ctrl_id,  'opctrl.test02@cambiosdorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role)
  VALUES
    (v_admin_id,    'admin.test02@cambiosdorado.local',    'Admin Test 02',            'admin'),
    (v_atencion_id, 'atencion.test02@cambiosdorado.local', 'Atención Cliente Test 02', 'atencion_cliente'),
    (v_op_bs_id,    'opbs.test02@cambiosdorado.local',     'Operador Bs Test 02',      'operador_bs'),
    (v_op_ctrl_id,  'opctrl.test02@cambiosdorado.local',   'Operador Control Test 02', 'operador_control')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  -- ==========================================================================
  -- UT-BE-01: Alta de owner_accounts y cálculo automático en v_owner_accounts_balance
  -- Cuentas: Colombia / Frank / COP (opening 1.000.000) y Zelle-Churry / Angeles / USD-USA (opening 500)
  -- ==========================================================================
  -- Arrange & Act (como operador_control)
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated';

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES ('Frank', 'Colombia', 'COP', 1000000.0000, v_op_ctrl_id)
  RETURNING id INTO v_acc_col_id;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
  VALUES ('Angeles', 'Zelle-Churry', 'USD-USA', 500.0000, v_op_ctrl_id)
  RETURNING id INTO v_acc_zelle_id;

  -- Registrar ingresos y egresos vinculados en cash_ledger
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, account_code, owner_account_id,
    entry_type, category, amount, notes, created_by
  ) VALUES
    -- Colombia (COP): +3.200.000 ingreso, -12.000 gasto bancario (4x1000), -500.000 ajuste
    (v_test_date, v_cutoff, 'COP', v_acc_col_id, 'INGRESO', 'ORDEN_CLIENTE',  3200000.0000, 'Ingreso cliente COP', v_op_ctrl_id),
    (v_test_date, v_cutoff, 'COP', v_acc_col_id, 'EGRESO',  'GASTO_BANCARIO',   12000.0000, 'Impuesto 4x1000',     v_op_ctrl_id),
    (v_test_date, v_cutoff, 'COP', v_acc_col_id, 'EGRESO',  'AJUSTE',          500000.0000, 'Retiro operativo',    v_op_ctrl_id),
    -- Zelle-Churry (USD-USA): +250.50 ingreso, -50.25 egreso
    (v_test_date, v_cutoff, 'USD-USA', v_acc_zelle_id, 'INGRESO', 'ORDEN_CLIENTE', 250.5000, 'Zelle cliente',      v_op_ctrl_id),
    (v_test_date, v_cutoff, 'USD-USA', v_acc_zelle_id, 'EGRESO',  'AJUSTE',         50.2500, 'Salida Zelle',       v_op_ctrl_id);

  -- Assert: v_owner_accounts_balance para Colombia (1.000.000 + 3.200.000 - 512.000 = 3.688.000, 3 movs)
  SELECT * INTO v_rec_bal
  FROM public.v_owner_accounts_balance
  WHERE owner_account_id = v_acc_col_id;

  ASSERT v_rec_bal.account_name = 'Colombia' AND v_rec_bal.owner_name = 'Frank' AND v_rec_bal.account_code = 'COP',
    'UT-BE-01 FAIL: metadatos incorrectos para cuenta Colombia.';
  ASSERT v_rec_bal.total_ingresos = 3200000.0000,
    format('UT-BE-01 FAIL: total_ingresos Colombia esperado 3200000.0000, obtenido %s', v_rec_bal.total_ingresos);
  ASSERT v_rec_bal.total_egresos = 512000.0000,
    format('UT-BE-01 FAIL: total_egresos Colombia esperado 512000.0000, obtenido %s', v_rec_bal.total_egresos);
  ASSERT v_rec_bal.current_balance = 3688000.0000,
    format('UT-BE-01 FAIL: current_balance Colombia esperado 3688000.0000, obtenido %s', v_rec_bal.current_balance);
  ASSERT v_rec_bal.movements_count = 3,
    format('UT-BE-01 FAIL: movements_count Colombia esperado 3, obtenido %s', v_rec_bal.movements_count);

  -- Assert: v_owner_accounts_balance para Zelle-Churry (500 + 250.50 - 50.25 = 700.25, 2 movs)
  SELECT * INTO v_rec_bal
  FROM public.v_owner_accounts_balance
  WHERE owner_account_id = v_acc_zelle_id;

  ASSERT v_rec_bal.account_name = 'Zelle-Churry' AND v_rec_bal.owner_name = 'Angeles' AND v_rec_bal.account_code = 'USD-USA',
    'UT-BE-01 FAIL: metadatos incorrectos para cuenta Zelle-Churry.';
  ASSERT v_rec_bal.current_balance = 700.2500,
    format('UT-BE-01 FAIL: current_balance Zelle-Churry esperado 700.2500, obtenido %s', v_rec_bal.current_balance);
  ASSERT v_rec_bal.movements_count = 2,
    format('UT-BE-01 FAIL: movements_count Zelle-Churry esperado 2, obtenido %s', v_rec_bal.movements_count);

  RAISE NOTICE 'UT-BE-01 PASS: owner_accounts y v_owner_accounts_balance calculados exactamente.';

  -- ==========================================================================
  -- UT-BE-02: Resumen diario por fecha y moneda en v_daily_cash_closing
  -- ==========================================================================
  -- Assert: COP en v_test_date (ingresos 3.200.000, egresos 512.000, bank_fees 12.000, net 2.688.000, movs 3)
  SELECT * INTO v_rec_daily
  FROM public.v_daily_cash_closing
  WHERE operation_date = v_test_date
    AND cutoff_period = v_cutoff
    AND account_code = 'COP';

  ASSERT v_rec_daily.total_ingresos = 3200000.0000,
    format('UT-BE-02 FAIL: COP total_ingresos esperado 3200000.0000, obtenido %s', v_rec_daily.total_ingresos);
  ASSERT v_rec_daily.total_egresos = 512000.0000,
    format('UT-BE-02 FAIL: COP total_egresos esperado 512000.0000, obtenido %s', v_rec_daily.total_egresos);
  ASSERT v_rec_daily.total_bank_fees = 12000.0000,
    format('UT-BE-02 FAIL: COP total_bank_fees esperado 12000.0000, obtenido %s', v_rec_daily.total_bank_fees);
  ASSERT v_rec_daily.net_day_balance = 2688000.0000,
    format('UT-BE-02 FAIL: COP net_day_balance esperado 2688000.0000, obtenido %s', v_rec_daily.net_day_balance);
  ASSERT v_rec_daily.movements_count = 3,
    format('UT-BE-02 FAIL: COP movements_count esperado 3, obtenido %s', v_rec_daily.movements_count);

  -- Assert: USD-USA en v_test_date (ingresos 250.50, egresos 50.25, bank_fees 0, net 200.25, movs 2)
  SELECT * INTO v_rec_daily
  FROM public.v_daily_cash_closing
  WHERE operation_date = v_test_date
    AND cutoff_period = v_cutoff
    AND account_code = 'USD-USA';

  ASSERT v_rec_daily.total_ingresos = 250.5000 AND v_rec_daily.total_egresos = 50.2500
     AND v_rec_daily.total_bank_fees = 0.0000 AND v_rec_daily.net_day_balance = 200.2500
     AND v_rec_daily.movements_count = 2,
    'UT-BE-02 FAIL: resumen diario USD-USA no coincide con los valores esperados.';

  RAISE NOTICE 'UT-BE-02 PASS: v_daily_cash_closing agrupa y calcula exactamente por fecha y moneda.';

  -- ==========================================================================
  -- UT-BE-03: Registro en daily_cash_closings y columna generada difference
  -- ==========================================================================
  -- Act (como operador_control): sobrante (+2000 COP), faltante (-0.25 USD-USA), cuadre exacto (0)
  INSERT INTO public.daily_cash_closings (
    closing_date, cutoff_period, owner_account_id, account_code,
    expected_balance, actual_balance, notes, closed_by
  ) VALUES (
    v_test_date, v_cutoff, v_acc_col_id, 'COP',
    3688000.0000, 3690000.0000, 'Sobrante detectado en arqueo', v_op_ctrl_id
  )
  RETURNING id INTO v_closing1_id;

  INSERT INTO public.daily_cash_closings (
    closing_date, cutoff_period, owner_account_id, account_code,
    expected_balance, actual_balance, notes, closed_by
  ) VALUES (
    v_test_date, v_cutoff, v_acc_zelle_id, 'USD-USA',
    700.2500, 700.0000, 'Faltante menor en arqueo', v_op_ctrl_id
  )
  RETURNING id INTO v_closing2_id;

  INSERT INTO public.daily_cash_closings (
    closing_date, cutoff_period, owner_account_id, account_code,
    expected_balance, actual_balance, notes, closed_by
  ) VALUES (
    v_test_date, v_cutoff, NULL, 'COP',
    2688000.0000, 2688000.0000, 'Cierre global COP cuadrado', v_op_ctrl_id
  )
  RETURNING id INTO v_closing3_id;

  -- Assert: difference generada automáticamente
  SELECT * INTO v_rec_closing FROM public.daily_cash_closings WHERE id = v_closing1_id;
  ASSERT v_rec_closing.difference = 2000.0000,
    format('UT-BE-03 FAIL: difference sobrante esperado 2000.0000, obtenido %s', v_rec_closing.difference);

  SELECT * INTO v_rec_closing FROM public.daily_cash_closings WHERE id = v_closing2_id;
  ASSERT v_rec_closing.difference = -0.2500,
    format('UT-BE-03 FAIL: difference faltante esperado -0.2500, obtenido %s', v_rec_closing.difference);

  SELECT * INTO v_rec_closing FROM public.daily_cash_closings WHERE id = v_closing3_id;
  ASSERT v_rec_closing.difference = 0.0000,
    format('UT-BE-03 FAIL: difference cuadre esperado 0.0000, obtenido %s', v_rec_closing.difference);

  RAISE NOTICE 'UT-BE-03 PASS: columna generada daily_cash_closings.difference verificada (+, -, 0).';

  -- ==========================================================================
  -- UT-BE-04: Restricciones de integridad (UNIQUE, CHECK, FK, ON DELETE RESTRICT)
  -- ==========================================================================
  -- Cambiar a admin para aislar restricciones de esquema frente a RLS
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  -- 4.1 account_name duplicado -> unique_violation
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
    VALUES ('Karla', 'Colombia', 'COP', 0, v_admin_id);
  EXCEPTION WHEN unique_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-04 FAIL: debió rechazar account_name duplicado.';

  -- 4.2 owner_name en blanco -> check_violation
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
    VALUES ('   ', 'Cuenta Vacia', 'COP', 0, v_admin_id);
  EXCEPTION WHEN check_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-04 FAIL: debió rechazar owner_name en blanco.';

  -- 4.3 account_code inexistente -> foreign_key_violation
  v_failed := FALSE;
  BEGIN
    INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
    VALUES ('Karla', 'Cuenta Invalida', 'FAKE-COIN', 0, v_admin_id);
  EXCEPTION WHEN foreign_key_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-04 FAIL: debió rechazar account_code inexistente.';

  -- 4.4 Borrar owner_account con movimientos en cash_ledger -> foreign_key_violation (ON DELETE RESTRICT)
  v_failed := FALSE;
  BEGIN
    DELETE FROM public.owner_accounts WHERE id = v_acc_col_id;
  EXCEPTION WHEN foreign_key_violation THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-04 FAIL: debió impedir DELETE sobre owner_account con movimientos (ON DELETE RESTRICT).';

  RAISE NOTICE 'UT-BE-04 PASS: restricciones UNIQUE, CHECK, FK y ON DELETE RESTRICT verificadas.';

  -- ==========================================================================
  -- UT-BE-05: Políticas RLS por rol (operador_control, atencion_cliente, operador_bs, admin)
  -- ==========================================================================
  -- 5.1 operador_control: puede actualizar owner_accounts, pero NO eliminar owner_accounts ni modificar/eliminar daily_cash_closings
  PERFORM set_config('request.jwt.claim.sub', v_op_ctrl_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_ctrl_id::text, 'role', 'authenticated')::text, true);

  UPDATE public.owner_accounts SET opening_balance = 1000000.0000 WHERE id = v_acc_col_id;
  GET DIAGNOSTICS v_affected = ROW_COUNT;
  ASSERT v_affected = 1, 'UT-BE-05 FAIL: operador_control debería poder actualizar owner_accounts.';

  DELETE FROM public.owner_accounts WHERE id = v_acc_zelle_id;
  GET DIAGNOSTICS v_affected = ROW_COUNT;
  ASSERT v_affected = 0, 'UT-BE-05 FAIL: operador_control NO debe poder eliminar owner_accounts.';

  UPDATE public.daily_cash_closings SET notes = 'Intento no autorizado' WHERE id = v_closing1_id;
  GET DIAGNOSTICS v_affected = ROW_COUNT;
  ASSERT v_affected = 0, 'UT-BE-05 FAIL: operador_control NO debe poder actualizar daily_cash_closings.';

  DELETE FROM public.daily_cash_closings WHERE id = v_closing1_id;
  GET DIAGNOSTICS v_affected = ROW_COUNT;
  ASSERT v_affected = 0, 'UT-BE-05 FAIL: operador_control NO debe poder eliminar daily_cash_closings.';

  -- 5.2 atencion_cliente: 0 filas en vistas de cierre y daily_cash_closings; INSERT bloqueado en cuentas y cierres
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_atencion_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count FROM public.v_owner_accounts_balance;
  ASSERT v_count = 0, format('UT-BE-05 FAIL: atencion_cliente vio %s filas en v_owner_accounts_balance.', v_count);

  SELECT COUNT(*) INTO v_count FROM public.v_daily_cash_closing;
  ASSERT v_count = 0, format('UT-BE-05 FAIL: atencion_cliente vio %s filas en v_daily_cash_closing.', v_count);

  SELECT COUNT(*) INTO v_count FROM public.daily_cash_closings;
  ASSERT v_count = 0, format('UT-BE-05 FAIL: atencion_cliente vio %s filas en daily_cash_closings.', v_count);

  v_failed := FALSE;
  BEGIN
    INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
    VALUES ('Intruder', 'Cuenta No Autorizada', 'COP', 0, v_atencion_id);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-05 FAIL: atencion_cliente NO debe poder insertar en owner_accounts.';

  v_failed := FALSE;
  BEGIN
    INSERT INTO public.daily_cash_closings (closing_date, cutoff_period, account_code, expected_balance, actual_balance, closed_by)
    VALUES (v_test_date, v_cutoff, 'COP', 0, 0, v_atencion_id);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-05 FAIL: atencion_cliente NO debe poder insertar en daily_cash_closings.';

  -- 5.3 operador_bs: 0 filas en vistas de cierre y daily_cash_closings; INSERT bloqueado en cuentas y cierres
  PERFORM set_config('request.jwt.claim.sub', v_op_bs_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_op_bs_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count FROM public.v_owner_accounts_balance;
  ASSERT v_count = 0, format('UT-BE-05 FAIL: operador_bs vio %s filas en v_owner_accounts_balance.', v_count);

  SELECT COUNT(*) INTO v_count FROM public.v_daily_cash_closing;
  ASSERT v_count = 0, format('UT-BE-05 FAIL: operador_bs vio %s filas en v_daily_cash_closing.', v_count);

  SELECT COUNT(*) INTO v_count FROM public.daily_cash_closings;
  ASSERT v_count = 0, format('UT-BE-05 FAIL: operador_bs vio %s filas en daily_cash_closings.', v_count);

  v_failed := FALSE;
  BEGIN
    INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by)
    VALUES ('Intruder BS', 'Cuenta BS No Autorizada', 'VES', 0, v_op_bs_id);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-05 FAIL: operador_bs NO debe poder insertar en owner_accounts.';

  v_failed := FALSE;
  BEGIN
    INSERT INTO public.daily_cash_closings (closing_date, cutoff_period, account_code, expected_balance, actual_balance, closed_by)
    VALUES (v_test_date, v_cutoff, 'VES', 0, 0, v_op_bs_id);
  EXCEPTION WHEN insufficient_privilege THEN
    v_failed := TRUE;
  END;
  ASSERT v_failed, 'UT-BE-05 FAIL: operador_bs NO debe poder insertar en daily_cash_closings.';

  RAISE NOTICE 'UT-BE-05 PASS: políticas RLS por rol verificadas en tablas y vistas de cierre/cuentas.';

  -- ==========================================================================
  -- UT-BE-06: Auditoría automática en public.audit_logs para owner_accounts y daily_cash_closings
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::text, true);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin_id::text, 'role', 'authenticated')::text, true);

  SELECT COUNT(*) INTO v_count
  FROM public.audit_logs
  WHERE tabla = 'owner_accounts'
    AND accion = 'INSERT'
    AND (datos_nuevos->>'id')::UUID IN (v_acc_col_id, v_acc_zelle_id);
  ASSERT v_count = 2,
    format('UT-BE-06 FAIL: se esperaban 2 logs INSERT en owner_accounts, encontrados %s', v_count);

  SELECT COUNT(*) INTO v_count
  FROM public.audit_logs
  WHERE tabla = 'owner_accounts'
    AND accion = 'UPDATE'
    AND (datos_nuevos->>'id')::UUID = v_acc_col_id;
  ASSERT v_count >= 1,
    'UT-BE-06 FAIL: no se registró log UPDATE en audit_logs para owner_accounts.';

  SELECT COUNT(*) INTO v_count
  FROM public.audit_logs
  WHERE tabla = 'daily_cash_closings'
    AND accion = 'INSERT'
    AND (datos_nuevos->>'id')::UUID IN (v_closing1_id, v_closing2_id, v_closing3_id);
  ASSERT v_count = 3,
    format('UT-BE-06 FAIL: se esperaban 3 logs INSERT en daily_cash_closings, encontrados %s', v_count);

  RAISE NOTICE 'UT-BE-06 PASS: auditoría automática en audit_logs verificada para owner_accounts y daily_cash_closings.';
  RAISE NOTICE '=== TODOS LOS UNIT TESTS 02 (UT-BE-01 .. UT-BE-06) PASARON EXITOSAMENTE ===';
END $$;

ROLLBACK;
