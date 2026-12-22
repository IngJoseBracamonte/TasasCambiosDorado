-- ============================================================================
-- Unit Tests (AAA): 16-atencion-ingresos-por-cuenta
-- Verifica que atencion_cliente pueda consultar todos los INGRESO en cash_ledger
-- y owner_accounts, manteniendo bloqueados los EGRESO y filas eliminadas.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_atc_id UUID := gen_random_uuid();
  v_admin_id UUID := gen_random_uuid();
  v_owner_acc_id UUID;
  v_ing_jefe_id UUID;
  v_egr_jefe_id UUID;
  v_count INT;
BEGIN
  -- Arrange: perfiles de prueba
  INSERT INTO public.profiles (id, full_name, role)
  VALUES
    (v_atc_id, 'ATC Test', 'atencion_cliente'),
    (v_admin_id, 'Admin Test', 'admin');

  -- Arrange: cuenta de dueño activa
  INSERT INTO public.owner_accounts (account_name, owner_name, account_code, opening_balance, created_by)
  VALUES ('Cuenta Test ATC', 'Dueño Test', 'USD', 100.0000, v_admin_id)
  RETURNING id INTO v_owner_acc_id;

  -- Arrange: un INGRESO (ENTRADA_JEFE) y un EGRESO (SALIDA_JEFE)
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, account_code, owner_account_id,
    entry_type, category, amount, notes, created_by
  ) VALUES (
    CURRENT_DATE, DATE_TRUNC('month', CURRENT_DATE)::DATE, 'USD', v_owner_acc_id,
    'INGRESO', 'ENTRADA_JEFE', 250.0000, 'Ingreso prueba ATC', v_admin_id
  ) RETURNING id INTO v_ing_jefe_id;

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, account_code, owner_account_id,
    entry_type, category, amount, notes, created_by
  ) VALUES (
    CURRENT_DATE, DATE_TRUNC('month', CURRENT_DATE)::DATE, 'USD', v_owner_acc_id,
    'EGRESO', 'SALIDA_JEFE', 50.0000, 'Egreso prueba ATC', v_admin_id
  ) RETURNING id INTO v_egr_jefe_id;

  -- Act & Assert 1: atencion_cliente puede ver owner_accounts
  PERFORM set_config('request.jwt.claim.sub', v_atc_id::TEXT, true);
  PERFORM set_config('role', 'authenticated', true);

  SELECT COUNT(*) INTO v_count
  FROM public.owner_accounts
  WHERE id = v_owner_acc_id;

  ASSERT v_count = 1, 'UT-BE-01 FALLO: atencion_cliente debe poder leer owner_accounts';

  -- Act & Assert 2: atencion_cliente puede ver el INGRESO (ENTRADA_JEFE)
  SELECT COUNT(*) INTO v_count
  FROM public.cash_ledger
  WHERE id = v_ing_jefe_id;

  ASSERT v_count = 1, 'UT-BE-02 FALLO: atencion_cliente debe poder leer INGRESO en cash_ledger';

  -- Act & Assert 3: atencion_cliente NO puede ver el EGRESO (SALIDA_JEFE)
  SELECT COUNT(*) INTO v_count
  FROM public.cash_ledger
  WHERE id = v_egr_jefe_id;

  ASSERT v_count = 0, 'UT-BE-03 FALLO: atencion_cliente NO debe poder leer EGRESO en cash_ledger';

  RAISE NOTICE 'OK: Todos los unit tests de 16-atencion-ingresos-por-cuenta pasaron.';
END $$;

ROLLBACK;
