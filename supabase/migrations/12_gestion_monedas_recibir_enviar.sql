-- ============================================================================
-- MIGRACIÓN 12: Gestión de Monedas Recibidas y Enviadas (Admin y Control)
-- Permite a admin y operador_control administrar public.binance_accounts,
-- definiendo qué monedas están habilitadas para Recibir (can_receive) y/o
-- Enviar (can_send), con validación en BD y auditoría automática.
-- ============================================================================

-- 1. Columnas de habilitación por dirección en public.binance_accounts
ALTER TABLE public.binance_accounts
  ADD COLUMN IF NOT EXISTS can_receive BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS can_send BOOLEAN NOT NULL DEFAULT TRUE;

UPDATE public.binance_accounts
SET
  can_receive = COALESCE(can_receive, TRUE),
  can_send = COALESCE(can_send, TRUE);

-- 2. Trigger de actualización automática de updated_at en public.binance_accounts
CREATE OR REPLACE FUNCTION public.fn_touch_binance_accounts_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.code := UPPER(BTRIM(NEW.code));
  NEW.name := BTRIM(NEW.name);
  NEW.updated_at := NOW();
  IF NEW.code = '' THEN
    RAISE EXCEPTION 'El código de la moneda es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.name = '' THEN
    RAISE EXCEPTION 'El nombre de la moneda es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_touch_binance_accounts_updated_at ON public.binance_accounts;
CREATE TRIGGER trg_touch_binance_accounts_updated_at
  BEFORE INSERT OR UPDATE ON public.binance_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_touch_binance_accounts_updated_at();

-- 3. Políticas RLS: permitir INSERT y UPDATE a admin y operador_control
--    (DELETE permanece restringido únicamente a admin para proteger integridad histórica)
DROP POLICY IF EXISTS "binance_accounts_insert_admin" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_update_admin" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_insert_admin_control" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_update_admin_control" ON public.binance_accounts;

CREATE POLICY "binance_accounts_insert_admin_control"
  ON public.binance_accounts FOR INSERT
  TO authenticated
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "binance_accounts_update_admin_control"
  ON public.binance_accounts FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

-- 4. Validación invariante al crear nuevas órdenes de remesa
--    Solo aplica en INSERT para no bloquear liquidación/actualización de órdenes históricas.
CREATE OR REPLACE FUNCTION public.fn_validate_remittance_order_currencies()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_origin_active BOOLEAN;
  v_origin_can_receive BOOLEAN;
  v_dest_active BOOLEAN;
  v_dest_can_send BOOLEAN;
BEGIN
  SELECT ba.is_active, ba.can_receive
  INTO v_origin_active, v_origin_can_receive
  FROM public.binance_accounts ba
  WHERE ba.code = NEW.origin_account;

  IF NOT FOUND OR NOT v_origin_active OR NOT v_origin_can_receive THEN
    RAISE EXCEPTION 'La moneda origen (%) no está habilitada para recibir.', NEW.origin_account
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT ba.is_active, ba.can_send
  INTO v_dest_active, v_dest_can_send
  FROM public.binance_accounts ba
  WHERE ba.code = NEW.destination_account;

  IF NOT FOUND OR NOT v_dest_active OR NOT v_dest_can_send THEN
    RAISE EXCEPTION 'La moneda destino (%) no está habilitada para enviar.', NEW.destination_account
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validate_remittance_order_currencies ON public.remittance_orders;
CREATE TRIGGER trg_validate_remittance_order_currencies
  BEFORE INSERT ON public.remittance_orders
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_validate_remittance_order_currencies();
