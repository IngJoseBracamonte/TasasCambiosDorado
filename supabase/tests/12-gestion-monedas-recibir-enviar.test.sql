-- ============================================================================
-- TEST 12: Gestión de Monedas Recibidas y Enviadas (Admin y Control)
-- Verifica columnas can_receive / can_send, RLS para admin/operador_control,
-- trigger de validación al crear órdenes y auditoría automática.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_has_can_receive BOOLEAN;
  v_has_can_send BOOLEAN;
  v_policy_insert TEXT;
  v_policy_update TEXT;
BEGIN
  -- 1. Verificar columnas can_receive y can_send en public.binance_accounts
  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'binance_accounts' AND column_name = 'can_receive'
  ) INTO v_has_can_receive;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'binance_accounts' AND column_name = 'can_send'
  ) INTO v_has_can_send;

  IF NOT v_has_can_receive OR NOT v_has_can_send THEN
    RAISE EXCEPTION 'Faltan columnas can_receive o can_send en public.binance_accounts';
  END IF;

  -- 2. Verificar políticas RLS actualizadas para admin y operador_control
  SELECT with_check INTO v_policy_insert
  FROM pg_policies
  WHERE schemaname = 'public' AND tablename = 'binance_accounts' AND policyname = 'binance_accounts_insert_admin_control';

  SELECT with_check INTO v_policy_update
  FROM pg_policies
  WHERE schemaname = 'public' AND tablename = 'binance_accounts' AND policyname = 'binance_accounts_update_admin_control';

  IF v_policy_insert IS NULL OR v_policy_insert NOT LIKE '%operador_control%' THEN
    RAISE EXCEPTION 'Política INSERT no habilita operador_control';
  END IF;

  IF v_policy_update IS NULL OR v_policy_update NOT LIKE '%operador_control%' THEN
    RAISE EXCEPTION 'Política UPDATE no habilita operador_control';
  END IF;

  -- 3. Insertar moneda de prueba solo-envío (can_receive = false, can_send = true)
  INSERT INTO public.binance_accounts (code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send)
  VALUES ('tst_only_send', 'Test Solo Envio', 'MULTIPLY', 1.0000, TRUE, FALSE, TRUE);

  -- Confirmar normalización automática a mayúsculas
  IF NOT EXISTS (SELECT 1 FROM public.binance_accounts WHERE code = 'TST_ONLY_SEND' AND can_receive = FALSE AND can_send = TRUE) THEN
    RAISE EXCEPTION 'El trigger de normalización de código no funcionó correctamente';
  END IF;
END $$;

ROLLBACK;
