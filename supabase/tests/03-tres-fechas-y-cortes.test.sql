-- ============================================================================
-- UNIT TESTS SQL (Patrón AAA) — Feature 03: Tres Fechas y Cortes Reales
-- Archivo: supabase/tests/03-tres-fechas-y-cortes.test.sql
-- Ejecución transaccional: BEGIN; ... ROLLBACK;
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_admin_id UUID := gen_random_uuid();
  v_control_id UUID := gen_random_uuid();
  v_atencion_id UUID := gen_random_uuid();
  v_order_id UUID;
  v_cutoff_id UUID;
  v_cutoff_row public.cutoffs;
  v_assigned_count INTEGER;
  v_origin_rate NUMERIC(14, 4);
  v_cutoffs_visible INTEGER;
  v_audit_count INTEGER;
BEGIN
  -- ==========================================================================
  -- ARRANGE GLOBAL: Usuarios y perfiles de prueba
  -- ==========================================================================
  INSERT INTO auth.users (id, email) VALUES
    (v_admin_id, 'admin_test_03@dorado.local'),
    (v_control_id, 'control_test_03@dorado.local'),
    (v_atencion_id, 'atencion_test_03@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, full_name, role) VALUES
    (v_admin_id, 'Admin Test 03', 'admin'),
    (v_control_id, 'Control Test 03', 'operador_control'),
    (v_atencion_id, 'Atencion Test 03', 'atencion_cliente')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  -- Tasas distintas para ayer (voucher_date) y hoy (processed_date)
  INSERT INTO public.daily_rates (rate_date, account_code, usdt_rate, updated_by) VALUES
    (CURRENT_DATE - 1, 'COP', 4000.0000, v_admin_id),
    (CURRENT_DATE,     'COP', 4200.0000, v_admin_id),
    (CURRENT_DATE - 1, 'VES',   40.0000, v_admin_id),
    (CURRENT_DATE,     'VES',   42.0000, v_admin_id)
  ON CONFLICT (rate_date, account_code) DO UPDATE SET usdt_rate = EXCLUDED.usdt_rate;

  -- ==========================================================================
  -- UT-BE-06a: Bloqueo a atencion_cliente si intenta fijar processed_date <> CURRENT_DATE
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

  BEGIN
    INSERT INTO public.remittance_orders (
      operation_date, voucher_date, processed_date,
      origin_account, destination_account,
      bot_quote_mode, bot_quote_value,
      amount_received_origin, amount_to_deliver_dest, created_by
    ) VALUES (
      CURRENT_DATE, CURRENT_DATE - 1, CURRENT_DATE - 1,
      'COP', 'VES',
      'RATE', 0.0100,
      420000.0000, 4000.0000, v_atencion_id
    );
    RAISE EXCEPTION 'FALLO UT-BE-06a: atencion_cliente no debería poder fijar processed_date <> CURRENT_DATE';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%no puede fijar processed_date%' THEN
      RAISE;
    END IF;
  END;

  -- ==========================================================================
  -- UT-BE-01: Crear orden válida y verificar inmutabilidad de entered_at/entered_by
  -- ==========================================================================
  INSERT INTO public.remittance_orders (
    operation_date, voucher_date, processed_date,
    origin_account, destination_account,
    bot_quote_mode, bot_quote_value,
    amount_received_origin, amount_to_deliver_dest,
    created_by, entered_by
  ) VALUES (
    CURRENT_DATE, CURRENT_DATE - 1, CURRENT_DATE,
    'COP', 'VES',
    'RATE', 0.0100,
    420000.0000, 4000.0000,
    v_atencion_id, v_atencion_id
  )
  RETURNING id INTO v_order_id;

  -- Cambiar a operador_control e intentar alterar entered_at
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);
  BEGIN
    UPDATE public.remittance_orders
    SET entered_at = NOW() - INTERVAL '5 days'
    WHERE id = v_order_id;
    RAISE EXCEPTION 'FALLO UT-BE-01: entered_at no debería poder modificarse';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%inmutables%' THEN
      RAISE;
    END IF;
  END;

  -- ==========================================================================
  -- UT-BE-02: Asignación en bloque por operador_control (assign_to_cutoff)
  -- ==========================================================================
  INSERT INTO public.cutoffs (name, start_date, end_date, created_by)
  VALUES ('Quincena Test 03', CURRENT_DATE - 7, CURRENT_DATE, v_control_id)
  RETURNING id INTO v_cutoff_id;

  SELECT public.assign_to_cutoff(v_cutoff_id, ARRAY[v_order_id], 'Asignación inicial')
  INTO v_assigned_count;

  ASSERT v_assigned_count = 1, 'FALLO UT-BE-02: assign_to_cutoff debe asignar 1 orden';

  ASSERT EXISTS (
    SELECT 1 FROM public.cash_ledger
    WHERE order_id = v_order_id AND cutoff_id = v_cutoff_id
  ), 'FALLO UT-BE-02: cash_ledger debe heredar cutoff_id';

  -- ==========================================================================
  -- UT-BE-03: Cierre de corte (close_cutoff) y bloqueo de edición en corte CERRADO
  -- ==========================================================================
  SELECT * INTO v_cutoff_row
  FROM public.close_cutoff(v_cutoff_id, 'Cierre de prueba');

  ASSERT v_cutoff_row.status = 'CERRADO', 'FALLO UT-BE-03: status debe ser CERRADO';
  ASSERT v_cutoff_row.snapshot_orders_count = 1, 'FALLO UT-BE-03: snapshot_orders_count debe ser 1';
  ASSERT v_cutoff_row.snapshot_volume_usdt = 100.0000, 'FALLO UT-BE-03: snapshot_volume_usdt debe ser 100.0000';

  BEGIN
    UPDATE public.remittance_orders
    SET notes = 'Intento edición en corte cerrado'
    WHERE id = v_order_id;
    RAISE EXCEPTION 'FALLO UT-BE-03: No debería permitir editar orden en corte CERRADO';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%corte CERRADO%' THEN
      RAISE;
    END IF;
  END;

  -- ==========================================================================
  -- UT-BE-04: Reapertura por operador_control (reopen_cutoff) y desbloqueo
  -- ==========================================================================
  SELECT * INTO v_cutoff_row
  FROM public.reopen_cutoff(v_cutoff_id, 'Reapertura por ajuste');

  ASSERT v_cutoff_row.status = 'REABIERTO', 'FALLO UT-BE-04: status debe ser REABIERTO';

  UPDATE public.remittance_orders
  SET notes = 'Editado tras reapertura'
  WHERE id = v_order_id;

  -- ==========================================================================
  -- UT-BE-05: Cálculo de tasa por processed_date en v_order_profitability
  -- ==========================================================================
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);

  SELECT origin_usdt_rate INTO v_origin_rate
  FROM public.v_order_profitability
  WHERE order_id = v_order_id;

  ASSERT v_origin_rate = 4200.0000,
    'FALLO UT-BE-05: Debe usar tasa de processed_date (4200.0000), no voucher_date (4000.0000)';

  -- ==========================================================================
  -- UT-BE-06b: RLS en public.cutoffs para atencion_cliente + audit_logs
  -- ==========================================================================
  SELECT COUNT(*) INTO v_audit_count
  FROM public.audit_logs
  WHERE table_name = 'cutoffs' AND record_id = v_cutoff_id;

  ASSERT v_audit_count >= 3, 'FALLO UT-BE-06b: audit_logs debe registrar INSERT y UPDATEs de cutoffs';

  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);
  SELECT COUNT(*) INTO v_cutoffs_visible FROM public.cutoffs;
  ASSERT v_cutoffs_visible = 0, 'FALLO UT-BE-06b: atencion_cliente no debe ver filas en cutoffs';

  RAISE NOTICE 'TODOS LOS UNIT TESTS (UT-BE-01 .. UT-BE-06) PASARON EXITOSAMENTE.';
END;
$$;

ROLLBACK;
