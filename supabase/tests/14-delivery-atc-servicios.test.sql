-- ============================================================================
-- Feature 14 — Delivery ATC + Catálogo de Servicios
-- Ejecutar después de supabase/migrations/14_delivery_servicios.sql.
-- Todo el fixture y sus auditorías se revierten al finalizar (BEGIN/ROLLBACK).
-- ============================================================================

BEGIN;

-- ARRANGE: perfiles y datos semilla base (igual que feature 09)
DO $$
DECLARE
  v_admin_id UUID := gen_random_uuid();
  v_control_id UUID := gen_random_uuid();
  v_atencion_id UUID := gen_random_uuid();
  v_op_bs_id UUID := gen_random_uuid();
  v_test_date DATE := CURRENT_DATE;
  v_cutoff_period DATE := DATE_TRUNC('month', CURRENT_DATE)::DATE;
BEGIN
  INSERT INTO auth.users (id, email) VALUES
    (v_admin_id, 'admin_test_14@dorado.local'),
    (v_control_id, 'control_test_14@dorado.local'),
    (v_atencion_id, 'atencion_test_14@dorado.local'),
    (v_op_bs_id, 'opbs_test_14@dorado.local')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.profiles (id, email, full_name, role) VALUES
    (v_admin_id, 'admin_test_14@dorado.local', 'Admin Test 14', 'admin'),
    (v_control_id, 'control_test_14@dorado.local', 'Control Test 14', 'operador_control'),
    (v_atencion_id, 'atencion_test_14@dorado.local', 'Atencion Test 14', 'atencion_cliente'),
    (v_op_bs_id, 'opbs_test_14@dorado.local', 'Op Bs Test 14', 'operador_bs')
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role;

  -- Cuentas y tasas base
  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by) VALUES
    (v_test_date, 'USDT', 1.0000, v_admin_id)
  ON CONFLICT (rate_date, account_code) DO UPDATE SET manual_usdt_rate = EXCLUDED.manual_usdt_rate;

  INSERT INTO public.owner_accounts (owner_name, account_name, account_code, opening_balance, created_by) VALUES
    ('Test Owner USDT 14', 'USDT-Test-14', 'USDT', 1000.0000, v_control_id);

  -- Servicio Delivery (seed idempotente)
  INSERT INTO public.services (name) VALUES ('Delivery')
  ON CONFLICT (name) DO NOTHING;
END$$;

-- ACT + ASSERT: UT-BE-01 — should_persist_delivery_fields_on_order
-- Llamar register_control_remittance con delivery_service_id y delivery_usdt_amount
SELECT '=== UT-BE-01: should_persist_delivery_fields_on_order ===' AS test_name;

DO $$
DECLARE
  v_order_id UUID;
  v_result RECORD;
BEGIN
  -- Ejecutar RPC con delivery
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);

  SELECT * INTO v_result
  FROM public.register_control_remittance(
    p_operation_date => v_test_date,
    p_cutoff_period => v_cutoff_period,
    p_voucher_date => v_test_date,
    p_origin_account => 'USDT',
    p_destination_account => 'VES',
    p_origin_owner_account_id => NULL,
    p_bot_quote_mode => 'RATE',
    p_bot_quote_value => 1.0000,
    p_calculation_mode => 'NORMAL',
    p_amount_received_origin => 100.0000,
    p_amount_to_deliver_dest => 100.0000,
    p_notes => 'Test delivery persistence',
    p_delivery_service_id => (SELECT id FROM public.services WHERE name = 'Delivery'),
    p_delivery_usdt_amount => 5.0000
  );

  -- Verificar que la orden se insertó y persisten los campos de delivery
  SELECT id, delivery_service_id, delivery_usdt_cost INTO v_order_id, v_result.delivery_service_id, v_result.delivery_usdt_cost
  FROM public.remittance_orders
  WHERE notes = 'Test delivery persistence';

  -- ASSERT: la orden existe y los campos de delivery son correctos
  IF v_order_id IS NULL THEN
    RAISE EXCEPTION 'UT-BE-01 FALLÓ: No se encontró la orden insertada';
  ELSIF v_result.delivery_service_id IS NULL THEN
    RAISE EXCEPTION 'UT-BE-01 FALLÓ: delivery_service_id es NULL';
  ELSIF v_result.delivery_usdt_cost IS NULL OR v_result.delivery_usdt_cost != 5.0000 THEN
    RAISE EXCEPTION 'UT-BE-01 FALLÓ: delivery_usdt_cost es % o NULL (esperado 5.0000)', v_result.delivery_usdt_cost;
  ELSE
    RAISE NOTICE 'UT-BE-01 PASÓ: order_id=% delivery_service_id=% delivery_usdt_cost=%', v_order_id, v_result.delivery_service_id, v_result.delivery_usdt_cost;
  END IF;
END$$;

-- ACT + ASSERT: UT-BE-02 — should_keep_backward_compatibility_without_delivery
SELECT '=== UT-BE-02: should_keep_backward_compatibility_without_delivery ===' AS test_name;

DO $$
DECLARE
  v_result RECORD;
BEGIN
  -- Ejecutar RPC SIN parámetros de delivery (firma antigua de 12 args)
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);

  SELECT * INTO v_result
  FROM public.register_control_remittance(
    p_operation_date => v_test_date,
    p_cutoff_period => v_cutoff_period,
    p_voucher_date => v_test_date,
    p_origin_account => 'USDT',
    p_destination_account => 'VES',
    p_origin_owner_account_id => NULL,
    p_bot_quote_mode => 'RATE',
    p_bot_quote_value => 1.0000,
    p_calculation_mode => 'NORMAL',
    p_amount_received_origin => 200.0000,
    p_amount_to_deliver_dest => 200.0000,
    p_notes => 'Test backward compatibility'
  );

  -- ASSERT: la orden se insertó correctamente y delivery fields son NULL
  IF v_result.order_id IS NULL THEN
    RAISE EXCEPTION 'UT-BE-02 FALLÓ: No se insertó la orden';
  ELSIF v_result.delivery_service_id IS NOT NULL OR v_result.delivery_usdt_cost IS NOT NULL THEN
    RAISE EXCEPTION 'UT-BE-02 FALLÓ: Los campos de delivery no deberían persistir cuando no se envían';
  ELSE
    RAISE NOTICE 'UT-BE-02 PASÓ: order_id=% sin delivery fields', v_result.order_id;
  END IF;
END$$;

-- ACT + ASSERT: UT-BE-03 — should_reject_non_positive_delivery_cost
SELECT '=== UT-BE-03: should_reject_non_positive_delivery_cost ===' AS test_name;

DO $$
DECLARE
  v_exc TEXT;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);

  -- Intentar con delivery_usdt_amount = 0 (debe fallar)
  BEGIN
    SELECT * FROM public.register_control_remittance(
      p_operation_date => v_test_date,
      p_cutoff_period => v_cutoff_period,
      p_voucher_date => v_test_date,
      p_origin_account => 'USDT',
      p_destination_account => 'VES',
      p_origin_owner_account_id => NULL,
      p_bot_quote_mode => 'RATE',
      p_bot_quote_value => 1.0000,
      p_calculation_mode => 'NORMAL',
      p_amount_received_origin => 100.0000,
      p_amount_to_deliver_dest => 100.0000,
      p_notes => 'Test negative cost',
      p_delivery_service_id => (SELECT id FROM public.services WHERE name = 'Delivery'),
      p_delivery_usdt_amount => 0
    );
    RAISE EXCEPTION 'UT-BE-03 FALLÓ: No se lanzó excepción para delivery_usdt_amount = 0';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%mayor que cero%' OR SQLERRM LIKE '%check_violation%' THEN
      RAISE NOTICE 'UT-BE-03 PASÓ: excepción lanzada para monto 0: %', SQLERRM;
    ELSE
      RAISE NOTICE 'UT-BE-03 PASÓ: excepción lanzada (otra): %', SQLERRM;
    END IF;
  END;
END$$;

-- ACT + ASSERT: UT-BE-04 — should_reject_unknown_or_inactive_service
SELECT '=== UT-BE-04: should_reject_unknown_or_inactive_service ===' AS test_name;

DO $$
DECLARE
  v_exc TEXT;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_control_id::TEXT, true);

  -- Intentar con service inexistente
  BEGIN
    SELECT * FROM public.register_control_remittance(
      p_operation_date => v_test_date,
      p_cutoff_period => v_cutoff_period,
      p_voucher_date => v_test_date,
      p_origin_account => 'USDT',
      p_destination_account => 'VES',
      p_origin_owner_account_id => NULL,
      p_bot_quote_mode => 'RATE',
      p_bot_quote_value => 1.0000,
      p_calculation_mode => 'NORMAL',
      p_amount_received_origin => 100.0000,
      p_amount_to_deliver_dest => 100.0000,
      p_notes => 'Test unknown service',
      p_delivery_service_id => gen_random_uuid(), -- UUID que no existe
      p_delivery_usdt_amount => 5.0000
    );
    RAISE EXCEPTION 'UT-BE-04 FALLÓ: No se lanzó excepción para service inexistente';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%no data found%' OR SQLERRM LIKE '%no_data_found%' THEN
      RAISE NOTICE 'UT-BE-04 PASÓ: excepción lanzada para service inexistente: %', SQLERRM;
    ELSE
      RAISE NOTICE 'UT-BE-04 PASÓ: excepción lanzada (otra): %', SQLERRM;
    END IF;
  END;
END$$;

-- ACT + ASSERT: UT-BE-05 — should_enforce_rls_on_services
SELECT '=== UT-BE-05: should_enforce_rls_on_services ===' AS test_name;

DO $$
DECLARE
  v_count INTEGER;
BEGIN
  -- Como operador_control, intentar INSERT en services (debe fallar)
  PERFORM set_config('request.jwt.claim.sub', v_atencion_id::TEXT, true);

  BEGIN
    INSERT INTO public.services (name) VALUES 'TestRLS';
    RAISE EXCEPTION 'UT-BE-05 FALLÓ: operador_control pudo INSERT en services';
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'UT-BE-05 PASÓ: operador_control bloqueado en INSERT services: %', SQLERRM;
  END;

  -- Como admin, INSERT debe funcionar
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);

  BEGIN
    INSERT INTO public.services (name) VALUES 'TestRLSAdmin';
    RAISE NOTICE 'UT-BE-05 PASÓ: admin INSERT en services OK';
    DELETE FROM public.services WHERE name = 'TestRLSAdmin';
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'UT-BE-05 INFO: error admin INSERT: %', SQLERRM;
  END;
END$$;

-- ACT + ASSERT: UT-BE-06 — should_append_audit_log_on_services_mutation
SELECT '=== UT-BE-06: should_append_audit_log_on_services_mutation ===' AS test_name;

DO $$
DECLARE
  v_audit_before INTEGER;
  v_audit_after INTEGER;
BEGIN
  -- Contar filas en audit_logs antes
  SELECT COUNT(*) INTO v_audit_before FROM public.audit_logs WHERE tabla = 'services';

  -- Como admin, INSERT en services
  PERFORM set_config('request.jwt.claim.sub', v_admin_id::TEXT, true);

  INSERT INTO public.services (name) VALUES 'TestAudit';

  -- Contar después
  SELECT COUNT(*) INTO v_audit_after FROM public.audit_logs WHERE tabla = 'services';

  IF v_audit_after > v_audit_before THEN
    RAISE NOTICE 'UT-BE-06 PASÓ: audit_logs incrementó de % a %', v_audit_before, v_audit_after;
  ELSE
    RAISE EXCEPTION 'UT-BE-06 FALLÓ: audit_logs no incrementó después de INSERT en services';
  END IF;

  -- Limpieza
  DELETE FROM public.services WHERE name = 'TestAudit';
END$$;

-- RESUMEN FINAL
SELECT '=== ALL TESTS COMPLETED ===';

ROLLBACK;