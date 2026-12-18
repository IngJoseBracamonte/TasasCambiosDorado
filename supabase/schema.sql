-- ============================================================================
-- TasasCambiosDorado — Esquema Contable Oficial Opción A (Supabase / PostgreSQL)
-- Arquitectura: Caja Binance + Costo Real Diario en USDT + Ingeniería Inversa
-- Idempotente y listo para ejecutar en el SQL Editor de Supabase.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ============================================================================
-- 1. PERFILES DE USUARIO Y ROLES (public.profiles)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  full_name TEXT,
  role TEXT NOT NULL DEFAULT 'atencion_cliente',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Migración idempotente de constraint de roles (compatibilidad con esquema previo)
DO $$
DECLARE
  v_conname TEXT;
BEGIN
  -- Migrar rol legado 'operador' si existiera
  UPDATE public.profiles
  SET role = 'atencion_cliente'
  WHERE role = 'operador';

  -- Eliminar cualquier CHECK previo sobre la columna role
  FOR v_conname IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY(c.conkey)
    WHERE c.conrelid = 'public.profiles'::regclass
      AND c.contype = 'c'
      AND a.attname = 'role'
  LOOP
    EXECUTE format('ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS %I', v_conname);
  END LOOP;

  ALTER TABLE public.profiles
    ALTER COLUMN role SET DEFAULT 'atencion_cliente';

  ALTER TABLE public.profiles
    ADD CONSTRAINT profiles_role_check
    CHECK (role IN ('admin', 'atencion_cliente', 'operador_bs', 'operador_control'));
END $$;

-- Función auxiliar sin recursión RLS para obtener el rol del usuario autenticado
CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.role
  FROM public.profiles p
  WHERE p.id = auth.uid();
$$;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Usuarios pueden ver su propio perfil" ON public.profiles;
DROP POLICY IF EXISTS "Admins pueden ver todos los perfiles" ON public.profiles;
DROP POLICY IF EXISTS "profiles_select_own_or_admin" ON public.profiles;
DROP POLICY IF EXISTS "profiles_insert_admin" ON public.profiles;
DROP POLICY IF EXISTS "profiles_update_admin" ON public.profiles;
DROP POLICY IF EXISTS "profiles_delete_admin" ON public.profiles;

CREATE POLICY "profiles_select_own_or_admin"
  ON public.profiles FOR SELECT
  TO authenticated
  USING (auth.uid() = id OR public.current_user_role() = 'admin');

CREATE POLICY "profiles_insert_admin"
  ON public.profiles FOR INSERT
  TO authenticated
  WITH CHECK (public.current_user_role() = 'admin');

CREATE POLICY "profiles_update_admin"
  ON public.profiles FOR UPDATE
  TO authenticated
  USING (public.current_user_role() = 'admin')
  WITH CHECK (public.current_user_role() = 'admin');

CREATE POLICY "profiles_delete_admin"
  ON public.profiles FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

-- ============================================================================
-- 2. CUENTAS / CAJAS BINANCE (public.binance_accounts)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.binance_accounts (
  code TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  ves_operation TEXT NOT NULL DEFAULT 'MULTIPLY'
    CHECK (ves_operation IN ('MULTIPLY', 'DIVIDE')),
  default_usdt_rate NUMERIC(14, 4) NOT NULL CHECK (default_usdt_rate > 0),
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  can_receive BOOLEAN NOT NULL DEFAULT TRUE,
  can_send BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Semillas iniciales oficiales de Binance (idempotentes)
INSERT INTO public.binance_accounts (code, name, ves_operation, default_usdt_rate)
VALUES
  ('USDT',    'Tether (USDT)',                 'MULTIPLY',    1.0000),
  ('VES',     'Bolívares (VES)',               'MULTIPLY', 1080.0000),
  ('COP',     'Pesos Colombianos (COP)',       'DIVIDE',   3500.0000),
  ('PEN',     'Soles Peruanos (PEN)',          'MULTIPLY',    3.5200),
  ('CLP',     'Pesos Chilenos (CLP)',          'MULTIPLY', 1050.0000),
  ('BRL',     'Reales Brasileños (BRL)',       'MULTIPLY',    5.7500),
  ('MXN',     'Pesos Mexicanos (MXN)',         'MULTIPLY',   25.0000),
  ('EUR',     'Euros (EUR)',                   'MULTIPLY',    1.0000),
  ('USD-USA', 'Dólares USA / Zelle (USD-USA)', 'MULTIPLY',    1.0000),
  ('USD-PER', 'Dólares Perú (USD-PER)',        'MULTIPLY',    1.0400),
  ('USD-ECU', 'Dólares Ecuador (USD-ECU)',     'MULTIPLY',    1.0000),
  ('ARS',     'Pesos Argentinos (ARS)',        'DIVIDE',   1200.0000)
ON CONFLICT (code) DO NOTHING;

ALTER TABLE public.binance_accounts ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "binance_accounts_select_authenticated" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_insert_admin" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_update_admin" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_insert_admin_control" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_update_admin_control" ON public.binance_accounts;
DROP POLICY IF EXISTS "binance_accounts_delete_admin" ON public.binance_accounts;

CREATE POLICY "binance_accounts_select_authenticated"
  ON public.binance_accounts FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'atencion_cliente', 'operador_bs', 'operador_control'));

CREATE POLICY "binance_accounts_insert_admin_control"
  ON public.binance_accounts FOR INSERT
  TO authenticated
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "binance_accounts_update_admin_control"
  ON public.binance_accounts FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "binance_accounts_delete_admin"
  ON public.binance_accounts FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

-- ============================================================================
-- 3. TASAS MANUALES DIARIAS DE RESPALDO (public.daily_rates)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.daily_rates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rate_date DATE NOT NULL DEFAULT CURRENT_DATE,
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  manual_usdt_rate NUMERIC(14, 4) NOT NULL CHECK (manual_usdt_rate > 0),
  updated_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT uq_daily_rates_date_account UNIQUE (rate_date, account_code)
);

CREATE INDEX IF NOT EXISTS idx_daily_rates_account_date
  ON public.daily_rates (account_code, rate_date DESC);

ALTER TABLE public.daily_rates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "daily_rates_select_authenticated" ON public.daily_rates;
DROP POLICY IF EXISTS "daily_rates_insert_admin_control" ON public.daily_rates;
DROP POLICY IF EXISTS "daily_rates_update_admin_control" ON public.daily_rates;
DROP POLICY IF EXISTS "daily_rates_delete_admin" ON public.daily_rates;

CREATE POLICY "daily_rates_select_authenticated"
  ON public.daily_rates FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'atencion_cliente', 'operador_bs', 'operador_control'));

CREATE POLICY "daily_rates_insert_admin_control"
  ON public.daily_rates FOR INSERT
  TO authenticated
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "daily_rates_update_admin_control"
  ON public.daily_rates FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "daily_rates_delete_admin"
  ON public.daily_rates FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

-- ============================================================================
-- 4. ÓRDENES DE REMESA (public.remittance_orders)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.remittance_orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_date DATE NOT NULL DEFAULT CURRENT_DATE,
  cutoff_period DATE NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE,
  origin_account TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  destination_account TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  bot_quote_mode TEXT NOT NULL CHECK (bot_quote_mode IN ('RATE', 'FIXED_FEE', 'PERCENTAGE')),
  bot_quote_value NUMERIC(14, 4) NOT NULL CHECK (bot_quote_value >= 0),
  amount_received_origin NUMERIC(14, 4) NOT NULL CHECK (amount_received_origin > 0),
  amount_to_deliver_dest NUMERIC(14, 4) NOT NULL CHECK (amount_to_deliver_dest > 0),
  status TEXT NOT NULL DEFAULT 'PENDING'
    CHECK (status IN ('PENDING', 'PARTIAL', 'COMPLETED', 'CANCELLED')),
  notes TEXT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chk_remittance_orders_diff_accounts CHECK (origin_account <> destination_account),
  CONSTRAINT chk_remittance_orders_rate_positive CHECK (bot_quote_mode <> 'RATE' OR bot_quote_value > 0)
);

CREATE INDEX IF NOT EXISTS idx_remittance_orders_date_cutoff
  ON public.remittance_orders (operation_date, cutoff_period);

CREATE INDEX IF NOT EXISTS idx_remittance_orders_dest_status
  ON public.remittance_orders (destination_account, status);

ALTER TABLE public.remittance_orders ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "remittance_orders_select_by_role" ON public.remittance_orders;
DROP POLICY IF EXISTS "remittance_orders_insert_atencion_admin" ON public.remittance_orders;
DROP POLICY IF EXISTS "remittance_orders_update_admin" ON public.remittance_orders;
DROP POLICY IF EXISTS "remittance_orders_delete_admin" ON public.remittance_orders;

CREATE POLICY "remittance_orders_select_by_role"
  ON public.remittance_orders FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'atencion_cliente', 'operador_control')
    OR (public.current_user_role() = 'operador_bs' AND destination_account = 'VES')
  );

CREATE POLICY "remittance_orders_insert_atencion_admin"
  ON public.remittance_orders FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'atencion_cliente' AND created_by = auth.uid())
  );

CREATE POLICY "remittance_orders_update_admin"
  ON public.remittance_orders FOR UPDATE
  TO authenticated
  USING (public.current_user_role() = 'admin')
  WITH CHECK (public.current_user_role() = 'admin');

-- DELETE bloqueado para todos los operadores; reservado exclusivamente a admin
CREATE POLICY "remittance_orders_delete_admin"
  ON public.remittance_orders FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

-- ============================================================================
-- 5. LIBRO DE CAJA ESTILO APPSHEET (public.cash_ledger)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.cash_ledger (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_date DATE NOT NULL DEFAULT CURRENT_DATE,
  cutoff_period DATE NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE,
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  entry_type TEXT NOT NULL CHECK (entry_type IN ('INGRESO', 'EGRESO')),
  category TEXT NOT NULL CHECK (
    category IN (
      'ORDEN_CLIENTE',
      'PAGO_VES',
      'PAGO_PAIS',
      'P2P_USDT',
      'GASTO_BANCARIO',
      'AJUSTE',
      'SALIDA_JEFE',
      'SALIDA_CONTROL',
      'ENTRADA_JEFE',
      'TRASPASO_CUENTA'
    )
  ),
  amount NUMERIC(14, 4) NOT NULL CHECK (amount > 0),
  usdt_pair_amount NUMERIC(14, 4),
  order_id UUID REFERENCES public.remittance_orders(id) ON DELETE RESTRICT,
  notes TEXT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chk_cash_ledger_usdt_pair
    CHECK (usdt_pair_amount IS NULL OR (category = 'P2P_USDT' AND usdt_pair_amount > 0)),
  CONSTRAINT chk_cash_ledger_bank_fee_egreso
    CHECK (category <> 'GASTO_BANCARIO' OR entry_type = 'EGRESO'),
  CONSTRAINT chk_cash_ledger_payout_egreso
    CHECK (category NOT IN ('PAGO_VES', 'PAGO_PAIS') OR (entry_type = 'EGRESO' AND order_id IS NOT NULL)),
  CONSTRAINT chk_cash_ledger_salidas_egreso
    CHECK (category NOT IN ('SALIDA_JEFE', 'SALIDA_CONTROL') OR entry_type = 'EGRESO'),
  CONSTRAINT chk_cash_ledger_entrada_jefe_ingreso
    CHECK (category <> 'ENTRADA_JEFE' OR entry_type = 'INGRESO')
);

CREATE INDEX IF NOT EXISTS idx_cash_ledger_date_cutoff
  ON public.cash_ledger (operation_date, cutoff_period);

CREATE INDEX IF NOT EXISTS idx_cash_ledger_p2p_lookup
  ON public.cash_ledger (account_code, operation_date, category);

CREATE INDEX IF NOT EXISTS idx_cash_ledger_order_id
  ON public.cash_ledger (order_id);

ALTER TABLE public.cash_ledger ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "cash_ledger_select_by_role" ON public.cash_ledger;
DROP POLICY IF EXISTS "cash_ledger_insert_by_role" ON public.cash_ledger;
DROP POLICY IF EXISTS "cash_ledger_update_admin" ON public.cash_ledger;
DROP POLICY IF EXISTS "cash_ledger_delete_admin" ON public.cash_ledger;

CREATE POLICY "cash_ledger_select_by_role"
  ON public.cash_ledger FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control')
    OR (public.current_user_role() = 'operador_bs' AND account_code = 'VES')
    OR (public.current_user_role() = 'atencion_cliente' AND category = 'ORDEN_CLIENTE')
  );

CREATE POLICY "cash_ledger_insert_by_role"
  ON public.cash_ledger FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'operador_control' AND created_by = auth.uid())
    OR (
      public.current_user_role() = 'operador_bs'
      AND created_by = auth.uid()
      AND account_code = 'VES'
      AND entry_type = 'EGRESO'
      AND category IN ('PAGO_VES', 'GASTO_BANCARIO')
    )
  );

CREATE POLICY "cash_ledger_update_admin"
  ON public.cash_ledger FOR UPDATE
  TO authenticated
  USING (public.current_user_role() = 'admin')
  WITH CHECK (public.current_user_role() = 'admin');

-- DELETE bloqueado para todos los operadores; reservado exclusivamente a admin
CREATE POLICY "cash_ledger_delete_admin"
  ON public.cash_ledger FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

-- ============================================================================
-- 6. AUDITORÍA INMUTABLE (public.audit_logs)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.audit_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID REFERENCES auth.users(id),
  tabla TEXT NOT NULL,
  accion TEXT NOT NULL,
  reason TEXT,
  datos_anteriores JSONB,
  datos_nuevos JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.audit_logs
  ADD COLUMN IF NOT EXISTS reason TEXT;

CREATE INDEX IF NOT EXISTS idx_audit_logs_tabla_created
  ON public.audit_logs (tabla, created_at DESC);

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Solo admins pueden ver los logs de auditoría" ON public.audit_logs;
DROP POLICY IF EXISTS "audit_logs_select_admin" ON public.audit_logs;

CREATE POLICY "audit_logs_select_admin"
  ON public.audit_logs FOR SELECT
  TO authenticated
  USING (public.current_user_role() = 'admin');

-- ============================================================================
-- 7. TRIGGERS AUTOMÁTICOS (Orden <-> Caja + Auditoría Universal)
-- ============================================================================

-- 7.1 Al insertar una remittance_order -> inserta INGRESO (ORDEN_CLIENTE) en cash_ledger
CREATE OR REPLACE FUNCTION public.fn_order_auto_cash_ingreso()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    entry_type,
    category,
    amount,
    order_id,
    notes,
    created_by
  ) VALUES (
    NEW.operation_date,
    NEW.cutoff_period,
    NEW.origin_account,
    'INGRESO',
    'ORDEN_CLIENTE',
    NEW.amount_received_origin,
    NEW.id,
    COALESCE(NEW.notes, 'Ingreso automático por orden de cliente'),
    NEW.created_by
  );

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_order_auto_cash_ingreso ON public.remittance_orders;
CREATE TRIGGER trg_order_auto_cash_ingreso
  AFTER INSERT ON public.remittance_orders
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_order_auto_cash_ingreso();

-- 7.2 Validar pagos vinculados a orden antes de insertar en cash_ledger
CREATE OR REPLACE FUNCTION public.fn_cash_ledger_validate_payout()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.remittance_orders%ROWTYPE;
BEGIN
  IF NEW.category IN ('PAGO_VES', 'PAGO_PAIS') AND NEW.entry_type = 'EGRESO' THEN
    SELECT *
    INTO v_order
    FROM public.remittance_orders
    WHERE id = NEW.order_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'La orden especificada no existe (order_id=%).', NEW.order_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF v_order.status = 'CANCELLED' THEN
      RAISE EXCEPTION 'No se puede registrar un pago sobre una orden cancelada (order_id=%).', NEW.order_id
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.account_code <> v_order.destination_account THEN
      RAISE EXCEPTION 'La moneda del pago (%) debe coincidir con la moneda destino de la orden (%).',
        NEW.account_code, v_order.destination_account
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.category = 'PAGO_VES' AND NEW.account_code <> 'VES' THEN
      RAISE EXCEPTION 'La categoría PAGO_VES solo admite movimientos en cuenta VES.'
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.category = 'PAGO_PAIS' AND NEW.account_code = 'VES' THEN
      RAISE EXCEPTION 'La categoría PAGO_PAIS solo admite cuentas destino distintas de VES.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cash_ledger_validate_payout ON public.cash_ledger;
CREATE TRIGGER trg_cash_ledger_validate_payout
  BEFORE INSERT ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_cash_ledger_validate_payout();

-- 7.3 Recalcular total pagado y actualizar remittance_orders.status (PENDING -> PARTIAL -> COMPLETED)
CREATE OR REPLACE FUNCTION public.fn_cash_ledger_sync_order_status()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order_id UUID;
  v_order public.remittance_orders%ROWTYPE;
  v_total_paid NUMERIC(14, 4);
  v_new_status TEXT;
BEGIN
  v_order_id := COALESCE(NEW.order_id, OLD.order_id);

  IF v_order_id IS NULL THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  IF COALESCE(NEW.category, OLD.category) NOT IN ('PAGO_VES', 'PAGO_PAIS') THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  SELECT *
  INTO v_order
  FROM public.remittance_orders
  WHERE id = v_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_order.status = 'CANCELLED' THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  SELECT COALESCE(SUM(cl.amount), 0)
  INTO v_total_paid
  FROM public.cash_ledger cl
  WHERE cl.order_id = v_order_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN ('PAGO_VES', 'PAGO_PAIS');

  IF v_total_paid >= v_order.amount_to_deliver_dest THEN
    v_new_status := 'COMPLETED';
  ELSIF v_total_paid > 0 THEN
    v_new_status := 'PARTIAL';
  ELSE
    v_new_status := 'PENDING';
  END IF;

  IF v_order.status IS DISTINCT FROM v_new_status THEN
    UPDATE public.remittance_orders
    SET status = v_new_status
    WHERE id = v_order_id;
  END IF;

  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_cash_ledger_sync_order_status ON public.cash_ledger;
CREATE TRIGGER trg_cash_ledger_sync_order_status
  AFTER INSERT OR UPDATE OR DELETE ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_cash_ledger_sync_order_status();

-- 7.4 Trigger Universal de Auditoría sobre daily_rates, remittance_orders y cash_ledger
CREATE OR REPLACE FUNCTION public.fn_audit_log_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_reason TEXT;
BEGIN
  v_reason := NULLIF(TRIM(COALESCE(current_setting('app.audit_reason', true), '')), '');

  IF (TG_OP = 'INSERT') THEN
    INSERT INTO public.audit_logs (user_id, tabla, accion, reason, datos_anteriores, datos_nuevos)
    VALUES (auth.uid(), TG_TABLE_NAME, 'INSERT', v_reason, NULL, to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'UPDATE') THEN
    INSERT INTO public.audit_logs (user_id, tabla, accion, reason, datos_anteriores, datos_nuevos)
    VALUES (auth.uid(), TG_TABLE_NAME, 'UPDATE', v_reason, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'DELETE') THEN
    INSERT INTO public.audit_logs (user_id, tabla, accion, reason, datos_anteriores, datos_nuevos)
    VALUES (auth.uid(), TG_TABLE_NAME, 'DELETE', v_reason, to_jsonb(OLD), NULL);
    RETURN OLD;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_daily_rates ON public.daily_rates;
CREATE TRIGGER trg_audit_daily_rates
  AFTER INSERT OR UPDATE OR DELETE ON public.daily_rates
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_remittance_orders ON public.remittance_orders;
CREATE TRIGGER trg_audit_remittance_orders
  AFTER INSERT OR UPDATE OR DELETE ON public.remittance_orders
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_cash_ledger ON public.cash_ledger;
CREATE TRIGGER trg_audit_cash_ledger
  AFTER INSERT OR UPDATE OR DELETE ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- ============================================================================
-- 8. FUNCIONES CONTABLES Y RPCs TRANSACCIONALES (OPCIÓN A)
-- ============================================================================

-- 8.1 Costo Real en USDT del Día:
--     Prioridad 1: Promedio ponderado P2P del día (P2P_USDT con usdt_pair_amount > 0)
--     Prioridad 2: Última tasa manual en daily_rates con rate_date <= p_date
--     Prioridad 3: binance_accounts.default_usdt_rate
CREATE OR REPLACE FUNCTION public.get_effective_usdt_rate(
  p_account_code TEXT,
  p_date DATE DEFAULT CURRENT_DATE
)
RETURNS NUMERIC(14, 4)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rate NUMERIC(14, 4);
BEGIN
  IF p_account_code = 'USDT' THEN
    RETURN 1.0000;
  END IF;

  -- Prioridad 1: Promedio ponderado P2P del día
  SELECT ROUND(SUM(cl.amount) / NULLIF(SUM(cl.usdt_pair_amount), 0), 4)
  INTO v_rate
  FROM public.cash_ledger cl
  WHERE cl.account_code = p_account_code
    AND cl.operation_date = p_date
    AND cl.category = 'P2P_USDT'
    AND cl.usdt_pair_amount IS NOT NULL
    AND cl.usdt_pair_amount > 0;

  IF v_rate IS NOT NULL AND v_rate > 0 THEN
    RETURN v_rate;
  END IF;

  -- Prioridad 2: Última tasa manual registrada en daily_rates <= p_date
  SELECT dr.manual_usdt_rate
  INTO v_rate
  FROM public.daily_rates dr
  WHERE dr.account_code = p_account_code
    AND dr.rate_date <= p_date
  ORDER BY dr.rate_date DESC
  LIMIT 1;

  IF v_rate IS NOT NULL AND v_rate > 0 THEN
    RETURN v_rate;
  END IF;

  -- Prioridad 3: Tasa base en binance_accounts
  SELECT ba.default_usdt_rate
  INTO v_rate
  FROM public.binance_accounts ba
  WHERE ba.code = p_account_code;

  IF v_rate IS NULL THEN
    RAISE EXCEPTION 'Cuenta Binance no encontrada: %', p_account_code
      USING ERRCODE = 'no_data_found';
  END IF;

  RETURN v_rate;
END;
$$;

-- 8.2 RPC Transaccional: Registro atómico de conversión P2P (Moneda <-> USDT)
DROP FUNCTION IF EXISTS public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT);

CREATE OR REPLACE FUNCTION public.register_p2p_conversion(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_currency_account TEXT,
  p_direction TEXT,
  p_currency_amount NUMERIC(14, 4),
  p_usdt_amount NUMERIC(14, 4),
  p_notes TEXT DEFAULT NULL,
  p_owner_account_id UUID DEFAULT NULL,
  p_usdt_owner_account_id UUID DEFAULT NULL
)
RETURNS TABLE (
  currency_entry_id UUID,
  usdt_entry_id UUID,
  implied_usdt_rate NUMERIC(14, 4)
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_currency_entry_type TEXT;
  v_usdt_entry_type TEXT;
  v_currency_id UUID;
  v_usdt_id UUID;
  v_owner_code TEXT;
  v_usdt_owner_code TEXT;
BEGIN
  v_role := public.current_user_role();
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar conversiones P2P.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_currency_account IS NULL OR p_currency_account = 'USDT' THEN
    RAISE EXCEPTION 'p_currency_account debe ser una moneda operativa distinta de USDT.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_direction NOT IN ('TO_USDT', 'FROM_USDT') THEN
    RAISE EXCEPTION 'p_direction inválida (%): use TO_USDT o FROM_USDT.', p_direction
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_currency_amount IS NULL OR p_currency_amount <= 0 OR p_usdt_amount IS NULL OR p_usdt_amount <= 0 THEN
    RAISE EXCEPTION 'Los montos de conversión P2P deben ser estrictamente mayores que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_owner_account_id;

    IF v_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta por dueño no encontrada (p_owner_account_id=%).', p_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;

    IF v_owner_code <> p_currency_account
       AND NOT (v_owner_code = 'USD' AND p_currency_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta por dueño (%) pertenece a % y no coincide con %.',
        p_owner_account_id, v_owner_code, p_currency_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF p_usdt_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_usdt_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_usdt_owner_account_id;

    IF v_usdt_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta USDT por dueño no encontrada (p_usdt_owner_account_id=%).', p_usdt_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;

    IF v_usdt_owner_code <> 'USDT' THEN
      RAISE EXCEPTION 'La cuenta destino/origen USDT (%) pertenece a % y debe ser USDT.',
        p_usdt_owner_account_id, v_usdt_owner_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF p_direction = 'TO_USDT' THEN
    v_currency_entry_type := 'EGRESO';
    v_usdt_entry_type := 'INGRESO';
  ELSE
    v_currency_entry_type := 'INGRESO';
    v_usdt_entry_type := 'EGRESO';
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    usdt_pair_amount,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    p_cutoff_period,
    p_currency_account,
    p_owner_account_id,
    v_currency_entry_type,
    'P2P_USDT',
    p_currency_amount,
    p_usdt_amount,
    COALESCE(p_notes, format('Conversión P2P %s (%s)', p_currency_account, p_direction)),
    auth.uid()
  )
  RETURNING id INTO v_currency_id;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    usdt_pair_amount,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    p_cutoff_period,
    'USDT',
    p_usdt_owner_account_id,
    v_usdt_entry_type,
    'P2P_USDT',
    p_usdt_amount,
    NULL,
    COALESCE(p_notes, format('Contrapartida USDT P2P %s (%s)', p_currency_account, p_direction)),
    auth.uid()
  )
  RETURNING id INTO v_usdt_id;

  RETURN QUERY
  SELECT
    v_currency_id,
    v_usdt_id,
    ROUND(p_currency_amount / p_usdt_amount, 4);
END;
$$;

-- 8.3 RPC Transaccional: Pago de orden + gasto bancario explícito opcional (sin autocalcular)
DROP FUNCTION IF EXISTS public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT);

CREATE OR REPLACE FUNCTION public.register_order_payout(
  p_order_id UUID,
  p_payout_amount NUMERIC(14, 4),
  p_operation_date DATE DEFAULT CURRENT_DATE,
  p_cutoff_period DATE DEFAULT NULL,
  p_bank_fee_amount NUMERIC(14, 4) DEFAULT 0,
  p_bank_fee_account TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_bank_fee_notes TEXT DEFAULT NULL,
  p_owner_account_id UUID DEFAULT NULL
)
RETURNS TABLE (
  payout_entry_id UUID,
  bank_fee_entry_id UUID,
  new_order_status TEXT,
  total_paid_dest NUMERIC(14, 4)
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_order public.remittance_orders%ROWTYPE;
  v_category TEXT;
  v_cutoff DATE;
  v_fee_account TEXT;
  v_payout_id UUID;
  v_fee_id UUID;
  v_status TEXT;
  v_total_paid NUMERIC(14, 4);
  v_owner_code TEXT;
BEGIN
  v_role := public.current_user_role();

  IF v_role NOT IN ('admin', 'operador_bs', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: rol % no autorizado para registrar pagos de órdenes.', COALESCE(v_role, 'anon')
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_payout_amount IS NULL OR p_payout_amount <= 0 THEN
    RAISE EXCEPTION 'p_payout_amount debe ser mayor que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF COALESCE(p_bank_fee_amount, 0) < 0 THEN
    RAISE EXCEPTION 'p_bank_fee_amount no puede ser negativo.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
  INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (order_id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_order.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'No se puede registrar un pago sobre una orden cancelada (order_id=%).', p_order_id
      USING ERRCODE = 'check_violation';
  END IF;

  -- Segregación estricta por destino: operador_bs solo VES; operador_control solo != VES; admin todos
  IF v_role = 'operador_bs' AND v_order.destination_account <> 'VES' THEN
    RAISE EXCEPTION 'Permiso denegado: operador_bs solo puede pagar órdenes con destino VES.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF v_role = 'operador_control' AND v_order.destination_account = 'VES' THEN
    RAISE EXCEPTION 'Permiso denegado: operador_control solo puede pagar órdenes con destino distinto de VES.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_owner_account_id;

    IF v_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta pagadora por dueño no encontrada (p_owner_account_id=%).', p_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;

    IF v_owner_code <> v_order.destination_account
       AND NOT (v_owner_code = 'USD' AND v_order.destination_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta pagadora (%) pertenece a % y no coincide con la moneda destino (%).',
        p_owner_account_id, v_owner_code, v_order.destination_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_category := CASE WHEN v_order.destination_account = 'VES' THEN 'PAGO_VES' ELSE 'PAGO_PAIS' END;
  v_cutoff := COALESCE(p_cutoff_period, v_order.cutoff_period);
  v_fee_account := COALESCE(p_bank_fee_account, v_order.destination_account);

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    order_id,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    v_cutoff,
    v_order.destination_account,
    p_owner_account_id,
    'EGRESO',
    v_category,
    p_payout_amount,
    p_order_id,
    COALESCE(p_notes, format('Pago %s de orden', v_order.destination_account)),
    auth.uid()
  )
  RETURNING id INTO v_payout_id;

  IF COALESCE(p_bank_fee_amount, 0) > 0 THEN
    INSERT INTO public.cash_ledger (
      operation_date,
      cutoff_period,
      account_code,
      owner_account_id,
      entry_type,
      category,
      amount,
      order_id,
      notes,
      created_by
    ) VALUES (
      p_operation_date,
      v_cutoff,
      v_fee_account,
      p_owner_account_id,
      'EGRESO',
      'GASTO_BANCARIO',
      p_bank_fee_amount,
      p_order_id,
      COALESCE(p_bank_fee_notes, 'Gasto bancario explícito asociado al pago'),
      auth.uid()
    )
    RETURNING id INTO v_fee_id;
  END IF;

  SELECT o.status
  INTO v_status
  FROM public.remittance_orders o
  WHERE o.id = p_order_id;

  SELECT COALESCE(SUM(cl.amount), 0)
  INTO v_total_paid
  FROM public.cash_ledger cl
  WHERE cl.order_id = p_order_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN ('PAGO_VES', 'PAGO_PAIS');

  RETURN QUERY
  SELECT v_payout_id, v_fee_id, v_status, v_total_paid;
END;
$$;

-- Permisos de ejecución explícitos
REVOKE ALL ON FUNCTION public.current_user_role() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_user_role() TO authenticated;

REVOKE ALL ON FUNCTION public.get_effective_usdt_rate(TEXT, DATE) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_effective_usdt_rate(TEXT, DATE) TO authenticated;

REVOKE ALL ON FUNCTION public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT, UUID, UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT, UUID) TO authenticated;

-- ============================================================================
-- 9. VISTAS DE INGENIERÍA INVERSA Y UTILIDAD NETA (EXCLUSIVAS PARA ADMIN)
-- ============================================================================

-- 9.1 Rentabilidad por orden (Ingeniería Inversa en USDT)
CREATE OR REPLACE VIEW public.v_order_profitability
WITH (security_invoker = true)
AS
WITH order_calc AS (
  SELECT
    o.id AS order_id,
    o.operation_date,
    o.cutoff_period,
    o.origin_account,
    o.destination_account,
    o.bot_quote_mode,
    o.bot_quote_value,
    o.amount_received_origin,
    o.amount_to_deliver_dest,
    o.status,
    public.get_effective_usdt_rate(o.origin_account, o.operation_date) AS origin_usdt_rate,
    public.get_effective_usdt_rate(o.destination_account, o.operation_date) AS dest_usdt_rate,
    ROUND(
      o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.operation_date),
      4
    ) AS usdt_in,
    ROUND(
      o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.operation_date),
      4
    ) AS usdt_out,
    COALESCE((
      SELECT ROUND(
        SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.operation_date)),
        4
      )
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category = 'GASTO_BANCARIO'
    ), 0.0000) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() = 'admin'
)
SELECT
  oc.order_id,
  oc.operation_date,
  oc.cutoff_period,
  oc.origin_account,
  oc.destination_account,
  oc.bot_quote_mode,
  oc.bot_quote_value,
  oc.amount_received_origin,
  oc.amount_to_deliver_dest,
  oc.status,
  oc.origin_usdt_rate,
  oc.dest_usdt_rate,
  oc.usdt_in,
  oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 4) AS gross_profit_usdt,
  CASE
    WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2)
    ELSE 0.00
  END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 4) AS net_order_profit_usdt,
  CASE
    WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2)
    ELSE 0.00
  END AS net_order_margin_pct,
  oc.created_by,
  oc.created_at
FROM order_calc oc;

-- 9.2 Utilidad Neta Diaria Consolidada (agrupada por operation_date y cutoff_period)
CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
AS
WITH daily_orders AS (
  SELECT
    v.operation_date,
    v.cutoff_period,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.operation_date, v.cutoff_period
),
daily_fees AS (
  SELECT
    cl.operation_date,
    cl.cutoff_period,
    ROUND(
      COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.operation_date)), 0),
      4
    ) AS total_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE public.current_user_role() = 'admin'
    AND cl.entry_type = 'EGRESO'
    AND cl.category = 'GASTO_BANCARIO'
  GROUP BY cl.operation_date, cl.cutoff_period
),
combined AS (
  SELECT
    COALESCE(o.operation_date, f.operation_date) AS operation_date,
    COALESCE(o.cutoff_period, f.cutoff_period) AS cutoff_period,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0.0000) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0.0000) AS gross_profit_usdt,
    COALESCE(f.total_bank_fees_usdt, 0.0000) AS total_bank_fees_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_fees f
    ON o.operation_date = f.operation_date
   AND o.cutoff_period = f.cutoff_period
)
SELECT
  c.operation_date,
  c.cutoff_period,
  c.orders_count,
  c.volume_usdt,
  c.gross_profit_usdt,
  c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt, 4) AS net_profit_usdt,
  CASE
    WHEN c.volume_usdt > 0 THEN ROUND(((c.gross_profit_usdt - c.total_bank_fees_usdt) / c.volume_usdt) * 100, 2)
    ELSE 0.00
  END AS net_margin_pct
FROM combined c
WHERE public.current_user_role() = 'admin';

REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;

REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

-- ============================================================================
-- 10. CUENTAS POR DUEÑO Y CIERRE DIARIO DE CAJA (02-cierre-diario-y-cuentas-caja)
-- ============================================================================

-- 10.1 Cuentas operativas por dueño (public.owner_accounts)
CREATE TABLE IF NOT EXISTS public.owner_accounts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_name TEXT NOT NULL CHECK (LENGTH(TRIM(owner_name)) > 0),
  account_name TEXT NOT NULL UNIQUE CHECK (LENGTH(TRIM(account_name)) > 0),
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  opening_balance NUMERIC(14, 4) NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_owner_accounts_account_code
  ON public.owner_accounts (account_code);

CREATE INDEX IF NOT EXISTS idx_owner_accounts_owner_name
  ON public.owner_accounts (owner_name);

ALTER TABLE public.owner_accounts ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "owner_accounts_select_authenticated" ON public.owner_accounts;
DROP POLICY IF EXISTS "owner_accounts_insert_admin_control" ON public.owner_accounts;
DROP POLICY IF EXISTS "owner_accounts_update_admin_control" ON public.owner_accounts;
DROP POLICY IF EXISTS "owner_accounts_delete_admin" ON public.owner_accounts;

CREATE POLICY "owner_accounts_select_authenticated"
  ON public.owner_accounts FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'atencion_cliente', 'operador_bs', 'operador_control'));

CREATE POLICY "owner_accounts_insert_admin_control"
  ON public.owner_accounts FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'operador_control' AND created_by = auth.uid())
  );

CREATE POLICY "owner_accounts_update_admin_control"
  ON public.owner_accounts FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "owner_accounts_delete_admin"
  ON public.owner_accounts FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

DROP TRIGGER IF EXISTS trg_audit_owner_accounts ON public.owner_accounts;
CREATE TRIGGER trg_audit_owner_accounts
  AFTER INSERT OR UPDATE OR DELETE ON public.owner_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- 10.2 Extensión aditiva de public.cash_ledger: vínculo opcional a cuenta por dueño
ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_cash_ledger_owner_account
  ON public.cash_ledger (owner_account_id);

-- 10.3 Arqueos y cierres diarios de caja (public.daily_cash_closings)
CREATE TABLE IF NOT EXISTS public.daily_cash_closings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  closing_date DATE NOT NULL DEFAULT CURRENT_DATE,
  cutoff_period DATE NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE,
  owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  expected_balance NUMERIC(14, 4) NOT NULL,
  actual_balance NUMERIC(14, 4) NOT NULL,
  difference NUMERIC(14, 4) GENERATED ALWAYS AS (ROUND(actual_balance - expected_balance, 4)) STORED,
  notes TEXT,
  closed_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_daily_cash_closings_date_cutoff
  ON public.daily_cash_closings (closing_date, cutoff_period);

CREATE INDEX IF NOT EXISTS idx_daily_cash_closings_owner_account
  ON public.daily_cash_closings (owner_account_id);

CREATE INDEX IF NOT EXISTS idx_daily_cash_closings_account_code
  ON public.daily_cash_closings (account_code);

ALTER TABLE public.daily_cash_closings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "daily_cash_closings_select_admin_control" ON public.daily_cash_closings;
DROP POLICY IF EXISTS "daily_cash_closings_insert_admin_control" ON public.daily_cash_closings;
DROP POLICY IF EXISTS "daily_cash_closings_update_admin" ON public.daily_cash_closings;
DROP POLICY IF EXISTS "daily_cash_closings_delete_admin" ON public.daily_cash_closings;

CREATE POLICY "daily_cash_closings_select_admin_control"
  ON public.daily_cash_closings FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "daily_cash_closings_insert_admin_control"
  ON public.daily_cash_closings FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'operador_control' AND closed_by = auth.uid())
  );

CREATE POLICY "daily_cash_closings_update_admin"
  ON public.daily_cash_closings FOR UPDATE
  TO authenticated
  USING (public.current_user_role() = 'admin')
  WITH CHECK (public.current_user_role() = 'admin');

CREATE POLICY "daily_cash_closings_delete_admin"
  ON public.daily_cash_closings FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

DROP TRIGGER IF EXISTS trg_audit_daily_cash_closings ON public.daily_cash_closings;
CREATE TRIGGER trg_audit_daily_cash_closings
  AFTER INSERT OR UPDATE OR DELETE ON public.daily_cash_closings
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

-- 10.4 Vista de saldos por cuenta y dueño (admin y operador_control)
CREATE OR REPLACE VIEW public.v_owner_accounts_balance
WITH (security_invoker = true)
AS
SELECT
  oa.id AS owner_account_id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(
    oa.opening_balance
    + COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS current_balance,
  COUNT(cl.id)::INTEGER AS movements_count,
  oa.is_active
FROM public.owner_accounts oa
LEFT JOIN public.cash_ledger cl
  ON cl.owner_account_id = oa.id
WHERE public.current_user_role() IN ('admin', 'operador_control')
GROUP BY
  oa.id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  oa.is_active;

-- 10.5 Vista de cierre diario de caja por fecha, corte y moneda (admin y operador_control)
CREATE OR REPLACE VIEW public.v_daily_cash_closing
WITH (security_invoker = true)
AS
SELECT
  cl.operation_date,
  cl.cutoff_period,
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(
    COALESCE(
      SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'),
      0
    ),
    4
  ) AS total_bank_fees,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_day_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE public.current_user_role() IN ('admin', 'operador_control')
GROUP BY
  cl.operation_date,
  cl.cutoff_period,
  cl.account_code;

REVOKE ALL ON public.v_owner_accounts_balance FROM PUBLIC, anon;
GRANT SELECT ON public.v_owner_accounts_balance TO authenticated;

REVOKE ALL ON public.v_daily_cash_closing FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_cash_closing TO authenticated;

-- ============================================================================
-- 11. ENDURECIMIENTO DE PRIVILEGIOS (0 WARNINGS EN SUPABASE SECURITY ADVISOR)
-- ============================================================================

-- Revocar ejecución directa de funciones trigger para PUBLIC, anon y authenticated
REVOKE EXECUTE ON FUNCTION public.fn_order_auto_cash_ingreso() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.fn_cash_ledger_validate_payout() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.fn_cash_ledger_sync_order_status() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.fn_audit_log_changes() FROM PUBLIC, anon, authenticated;

-- Asegurar revocación explícita de anon en funciones RPC / helper
REVOKE EXECUTE ON FUNCTION public.current_user_role() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.get_effective_usdt_rate(TEXT, DATE) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.register_p2p_conversion(DATE, DATE, TEXT, TEXT, NUMERIC, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.register_order_payout(UUID, NUMERIC, DATE, DATE, NUMERIC, TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon;

-- ============================================================================
-- 11. TRES FECHAS, HUELLA INMUTABLE Y CORTES REALES (Feature 03)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.cutoffs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  start_date DATE NOT NULL,
  end_date DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'ABIERTO' CHECK (status IN ('ABIERTO', 'CERRADO', 'REABIERTO')),
  closed_by UUID REFERENCES public.profiles(id),
  closed_at TIMESTAMPTZ,
  reopened_by UUID REFERENCES public.profiles(id),
  reopened_at TIMESTAMPTZ,
  notes TEXT,
  snapshot_orders_count INTEGER,
  snapshot_volume_usdt NUMERIC(14, 4),
  snapshot_gross_profit_usdt NUMERIC(14, 4),
  snapshot_bank_fees_usdt NUMERIC(14, 4),
  snapshot_net_profit_usdt NUMERIC(14, 4),
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT chk_cutoffs_date_range CHECK (end_date >= start_date)
);

CREATE INDEX IF NOT EXISTS idx_cutoffs_status_dates
  ON public.cutoffs (status, start_date, end_date);

ALTER TABLE public.cutoffs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "cutoffs_select_admin_control" ON public.cutoffs;
DROP POLICY IF EXISTS "cutoffs_insert_admin_control" ON public.cutoffs;
DROP POLICY IF EXISTS "cutoffs_update_admin_control" ON public.cutoffs;
DROP POLICY IF EXISTS "cutoffs_delete_admin" ON public.cutoffs;

CREATE POLICY "cutoffs_select_admin_control"
  ON public.cutoffs FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "cutoffs_insert_admin_control"
  ON public.cutoffs FOR INSERT
  TO authenticated
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "cutoffs_update_admin_control"
  ON public.cutoffs FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE POLICY "cutoffs_delete_admin"
  ON public.cutoffs FOR DELETE
  TO authenticated
  USING (public.current_user_role() = 'admin');

DROP TRIGGER IF EXISTS trg_audit_cutoffs ON public.cutoffs;
CREATE TRIGGER trg_audit_cutoffs
  AFTER INSERT OR UPDATE OR DELETE ON public.cutoffs
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_audit_log_changes();

ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS voucher_date DATE DEFAULT CURRENT_DATE NOT NULL,
  ADD COLUMN IF NOT EXISTS processed_date DATE DEFAULT CURRENT_DATE NOT NULL,
  ADD COLUMN IF NOT EXISTS entered_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  ADD COLUMN IF NOT EXISTS entered_by UUID DEFAULT auth.uid() NOT NULL REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT;

ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS voucher_date DATE DEFAULT CURRENT_DATE NOT NULL,
  ADD COLUMN IF NOT EXISTS processed_date DATE DEFAULT CURRENT_DATE NOT NULL,
  ADD COLUMN IF NOT EXISTS entered_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  ADD COLUMN IF NOT EXISTS entered_by UUID DEFAULT auth.uid() NOT NULL REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT;

DROP POLICY IF EXISTS "remittance_orders_update_admin" ON public.remittance_orders;
DROP POLICY IF EXISTS "remittance_orders_update_admin_control" ON public.remittance_orders;
CREATE POLICY "remittance_orders_update_admin_control"
  ON public.remittance_orders FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

DROP POLICY IF EXISTS "cash_ledger_update_admin" ON public.cash_ledger;
DROP POLICY IF EXISTS "cash_ledger_update_admin_control" ON public.cash_ledger;
CREATE POLICY "cash_ledger_update_admin_control"
  ON public.cash_ledger FOR UPDATE
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'))
  WITH CHECK (public.current_user_role() IN ('admin', 'operador_control'));

CREATE OR REPLACE FUNCTION public.fn_order_auto_cash_ingreso()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_owner_account_code TEXT;
BEGIN
  IF NEW.origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code
    INTO v_owner_account_code
    FROM public.owner_accounts oa
    WHERE oa.id = NEW.origin_owner_account_id;

    IF v_owner_account_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta receptora por dueño no encontrada (origin_owner_account_id=%).', NEW.origin_owner_account_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF v_owner_account_code <> NEW.origin_account
       AND NOT (v_owner_account_code = 'USD' AND NEW.origin_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (%) pertenece a la moneda % y no coincide con la moneda origen de la orden (%).',
        NEW.origin_owner_account_id, v_owner_account_code, NEW.origin_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_at,
    entered_by,
    cutoff_id,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    order_id,
    notes,
    created_by
  ) VALUES (
    NEW.operation_date,
    NEW.cutoff_period,
    NEW.voucher_date,
    NEW.processed_date,
    NEW.entered_at,
    NEW.entered_by,
    NEW.cutoff_id,
    NEW.origin_account,
    NEW.origin_owner_account_id,
    'INGRESO',
    'ORDEN_CLIENTE',
    NEW.amount_received_origin,
    NEW.id,
    COALESCE(NEW.notes, 'Ingreso automático por orden de cliente'),
    NEW.created_by
  );

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_protect_dates_and_closed_cutoff()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff_status TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF v_role IN ('atencion_cliente', 'operador_bs') THEN
      IF NEW.cutoff_id IS NOT NULL THEN
        RAISE EXCEPTION 'El rol % no puede asignar cutoff_id al crear registros', v_role;
      END IF;
      IF NEW.processed_date IS DISTINCT FROM CURRENT_DATE THEN
        RAISE EXCEPTION 'El rol % no puede fijar processed_date distinto de CURRENT_DATE', v_role;
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se pueden insertar registros en un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.entered_at IS DISTINCT FROM OLD.entered_at OR NEW.entered_by IS DISTINCT FROM OLD.entered_by THEN
      RAISE EXCEPTION 'entered_at y entered_by son inmutables';
    END IF;

    IF OLD.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = OLD.cutoff_id;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede editar un registro perteneciente a un corte CERRADO';
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL AND NEW.cutoff_id IS DISTINCT FROM OLD.cutoff_id THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte destino % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede asignar un registro a un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_remittance_orders_dates_cutoff ON public.remittance_orders;
CREATE TRIGGER trg_protect_remittance_orders_dates_cutoff
  BEFORE INSERT OR UPDATE ON public.remittance_orders
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_protect_dates_and_closed_cutoff();

DROP TRIGGER IF EXISTS trg_protect_cash_ledger_dates_cutoff ON public.cash_ledger;
CREATE TRIGGER trg_protect_cash_ledger_dates_cutoff
  BEFORE INSERT OR UPDATE ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_protect_dates_and_closed_cutoff();

DROP VIEW IF EXISTS public.v_daily_net_profit;
DROP VIEW IF EXISTS public.v_order_profitability;

CREATE OR REPLACE VIEW public.v_order_profitability
WITH (security_invoker = true)
AS
WITH order_calc AS (
  SELECT
    o.id AS order_id,
    o.operation_date,
    o.cutoff_period,
    o.voucher_date,
    o.processed_date,
    o.entered_at,
    o.cutoff_id,
    o.origin_account,
    o.destination_account,
    o.bot_quote_mode,
    o.bot_quote_value,
    o.amount_received_origin,
    o.amount_to_deliver_dest,
    o.status,
    public.get_effective_usdt_rate(o.origin_account, o.processed_date) AS origin_usdt_rate,
    public.get_effective_usdt_rate(o.destination_account, o.processed_date) AS dest_usdt_rate,
    ROUND(o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date), 4) AS usdt_in,
    ROUND(o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date), 4) AS usdt_out,
    COALESCE((
      SELECT ROUND(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 4)
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id AND cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'
    ), 0.0000) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() = 'admin'
)
SELECT
  oc.order_id, oc.operation_date, oc.cutoff_period, oc.voucher_date, oc.processed_date,
  oc.entered_at, oc.cutoff_id, oc.origin_account, oc.destination_account,
  oc.bot_quote_mode, oc.bot_quote_value, oc.amount_received_origin, oc.amount_to_deliver_dest,
  oc.status, oc.origin_usdt_rate, oc.dest_usdt_rate, oc.usdt_in, oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 4) AS gross_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 4) AS net_order_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS net_order_margin_pct,
  oc.created_by, oc.created_at
FROM order_calc oc;

CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
AS
WITH daily_orders AS (
  SELECT v.processed_date AS operation_date, v.processed_date, v.cutoff_period, v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_fees AS (
  SELECT cl.processed_date AS operation_date, cl.processed_date, cl.cutoff_period, cl.cutoff_id,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 0), 4) AS total_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE public.current_user_role() = 'admin' AND cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT
    COALESCE(o.operation_date, f.operation_date) AS operation_date,
    COALESCE(o.processed_date, f.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, f.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, f.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0.0000) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0.0000) AS gross_profit_usdt,
    COALESCE(f.total_bank_fees_usdt, 0.0000) AS total_bank_fees_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_fees f
    ON o.processed_date = f.processed_date AND o.cutoff_period = f.cutoff_period AND o.cutoff_id IS NOT DISTINCT FROM f.cutoff_id
)
SELECT c.operation_date, c.processed_date, c.cutoff_period, c.cutoff_id,
  c.orders_count, c.volume_usdt, c.gross_profit_usdt, c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt, 4) AS net_profit_usdt,
  CASE WHEN c.volume_usdt > 0 THEN ROUND(((c.gross_profit_usdt - c.total_bank_fees_usdt) / c.volume_usdt) * 100, 2) ELSE 0.00 END AS net_margin_pct
FROM combined c
WHERE public.current_user_role() = 'admin';

REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

CREATE OR REPLACE FUNCTION public.assign_to_cutoff(p_cutoff_id UUID, p_order_ids UUID[], p_notes TEXT DEFAULT NULL)
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_role TEXT := public.current_user_role(); v_status TEXT; v_updated INTEGER := 0;
BEGIN
  IF v_role NOT IN ('admin', 'operador_control') THEN RAISE EXCEPTION 'Solo admin u operador_control pueden asignar órdenes a un corte'; END IF;
  SELECT status INTO v_status FROM public.cutoffs WHERE id = p_cutoff_id;
  IF v_status IS NULL THEN RAISE EXCEPTION 'El corte % no existe', p_cutoff_id; END IF;
  IF v_status NOT IN ('ABIERTO', 'REABIERTO') THEN RAISE EXCEPTION 'El corte % está CERRADO y no admite asignaciones', p_cutoff_id; END IF;
  UPDATE public.remittance_orders SET cutoff_id = p_cutoff_id, notes = COALESCE(p_notes, notes) WHERE id = ANY(p_order_ids);
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  UPDATE public.cash_ledger SET cutoff_id = p_cutoff_id WHERE order_id = ANY(p_order_ids);
  RETURN v_updated;
END; $$;

CREATE OR REPLACE FUNCTION public.close_cutoff(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL)
RETURNS public.cutoffs LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_role TEXT := public.current_user_role(); v_cutoff public.cutoffs;
  v_orders_count INTEGER := 0; v_volume_usdt NUMERIC(14,4) := 0; v_gross_profit_usdt NUMERIC(14,4) := 0;
  v_bank_fees_usdt NUMERIC(14,4) := 0; v_net_profit_usdt NUMERIC(14,4) := 0;
BEGIN
  IF v_role NOT IN ('admin', 'operador_control') THEN RAISE EXCEPTION 'Solo admin u operador_control pueden cerrar cortes'; END IF;
  SELECT * INTO v_cutoff FROM public.cutoffs WHERE id = p_cutoff_id;
  IF v_cutoff.id IS NULL THEN RAISE EXCEPTION 'El corte % no existe', p_cutoff_id; END IF;
  IF v_cutoff.status NOT IN ('ABIERTO', 'REABIERTO') THEN RAISE EXCEPTION 'El corte % ya se encuentra CERRADO', p_cutoff_id; END IF;
  SELECT COUNT(*)::INTEGER,
    ROUND(COALESCE(SUM(o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date)), 0), 4),
    ROUND(COALESCE(SUM((o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date)) - (o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date))), 0), 4)
  INTO v_orders_count, v_volume_usdt, v_gross_profit_usdt
  FROM public.remittance_orders o WHERE o.cutoff_id = p_cutoff_id AND o.status <> 'CANCELLED';
  SELECT ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 0), 4)
  INTO v_bank_fees_usdt FROM public.cash_ledger cl WHERE cl.cutoff_id = p_cutoff_id AND cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO';
  v_net_profit_usdt := ROUND(v_gross_profit_usdt - v_bank_fees_usdt, 4);
  UPDATE public.cutoffs SET status = 'CERRADO', closed_by = auth.uid(), closed_at = NOW(), notes = COALESCE(p_notes, notes),
    snapshot_orders_count = v_orders_count, snapshot_volume_usdt = v_volume_usdt, snapshot_gross_profit_usdt = v_gross_profit_usdt,
    snapshot_bank_fees_usdt = v_bank_fees_usdt, snapshot_net_profit_usdt = v_net_profit_usdt
  WHERE id = p_cutoff_id RETURNING * INTO v_cutoff;
  RETURN v_cutoff;
END; $$;

CREATE OR REPLACE FUNCTION public.reopen_cutoff(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL)
RETURNS public.cutoffs LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_role TEXT := public.current_user_role(); v_cutoff public.cutoffs;
BEGIN
  IF v_role NOT IN ('admin', 'operador_control') THEN RAISE EXCEPTION 'Solo admin u operador_control pueden reabrir cortes'; END IF;
  SELECT * INTO v_cutoff FROM public.cutoffs WHERE id = p_cutoff_id;
  IF v_cutoff.id IS NULL THEN RAISE EXCEPTION 'El corte % no existe', p_cutoff_id; END IF;
  IF v_cutoff.status <> 'CERRADO' THEN RAISE EXCEPTION 'Solo se pueden reabrir cortes en estado CERRADO'; END IF;
  UPDATE public.cutoffs SET status = 'REABIERTO', reopened_by = auth.uid(), reopened_at = NOW(), notes = COALESCE(p_notes, notes)
  WHERE id = p_cutoff_id RETURNING * INTO v_cutoff;
  RETURN v_cutoff;
END; $$;

REVOKE ALL ON FUNCTION public.assign_to_cutoff(UUID, UUID[], TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_to_cutoff(UUID, UUID[], TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.close_cutoff(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_cutoff(UUID, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.reopen_cutoff(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_cutoff(UUID, TEXT) TO authenticated;

-- ============================================================================
-- 12. CUENTAS POR DUEÑO EN ÓRDENES/PAGOS/P2P, SALIDAS JEFE/CONTROL Y TRASPASOS (Feature 04)
-- ============================================================================

ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS origin_owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_remittance_orders_origin_owner_account
  ON public.remittance_orders (origin_owner_account_id);

CREATE OR REPLACE FUNCTION public.register_internal_account_transfer(
  p_from_owner_account_id UUID,
  p_to_owner_account_id UUID,
  p_amount NUMERIC(14, 4),
  p_processed_date DATE DEFAULT CURRENT_DATE,
  p_notes TEXT DEFAULT NULL,
  p_bank_fee_amount NUMERIC(14, 4) DEFAULT 0
)
RETURNS TABLE (
  out_entry_id UUID,
  in_entry_id UUID,
  bank_fee_entry_id UUID
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_from_acc public.owner_accounts%ROWTYPE;
  v_to_acc public.owner_accounts%ROWTYPE;
  v_date DATE;
  v_cutoff DATE;
  v_out_id UUID;
  v_in_id UUID;
  v_fee_id UUID;
BEGIN
  v_role := public.current_user_role();
  IF v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar traspasos internos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_from_owner_account_id IS NULL OR p_to_owner_account_id IS NULL THEN
    RAISE EXCEPTION 'Debe especificar cuenta origen y cuenta destino.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_from_owner_account_id = p_to_owner_account_id THEN
    RAISE EXCEPTION 'La cuenta origen y destino del traspaso deben ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto del traspaso debe ser mayor que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF COALESCE(p_bank_fee_amount, 0) < 0 THEN
    RAISE EXCEPTION 'p_bank_fee_amount no puede ser negativo.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_from_acc FROM public.owner_accounts WHERE id = p_from_owner_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_from_owner_account_id
      USING ERRCODE = 'no_data_found';
  END IF;

  SELECT * INTO v_to_acc FROM public.owner_accounts WHERE id = p_to_owner_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_to_owner_account_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_from_acc.account_code <> v_to_acc.account_code THEN
    RAISE EXCEPTION 'El traspaso interno requiere la misma moneda: origen=% vs destino=%.',
      v_from_acc.account_code, v_to_acc.account_code
      USING ERRCODE = 'check_violation';
  END IF;

  v_date := COALESCE(p_processed_date, CURRENT_DATE);
  v_cutoff := DATE_TRUNC('month', v_date)::DATE;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_by,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    notes,
    created_by
  ) VALUES (
    v_date,
    v_cutoff,
    v_date,
    v_date,
    auth.uid(),
    v_from_acc.account_code,
    p_from_owner_account_id,
    'EGRESO',
    'TRASPASO_CUENTA',
    p_amount,
    COALESCE(p_notes, format('Traspaso hacia %s (%s)', v_to_acc.account_name, v_to_acc.owner_name)),
    auth.uid()
  )
  RETURNING id INTO v_out_id;

  INSERT INTO public.cash_ledger (
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_by,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    notes,
    created_by
  ) VALUES (
    v_date,
    v_cutoff,
    v_date,
    v_date,
    auth.uid(),
    v_to_acc.account_code,
    p_to_owner_account_id,
    'INGRESO',
    'TRASPASO_CUENTA',
    p_amount,
    COALESCE(p_notes, format('Traspaso desde %s (%s)', v_from_acc.account_name, v_from_acc.owner_name)),
    auth.uid()
  )
  RETURNING id INTO v_in_id;

  IF COALESCE(p_bank_fee_amount, 0) > 0 THEN
    INSERT INTO public.cash_ledger (
      operation_date,
      cutoff_period,
      voucher_date,
      processed_date,
      entered_by,
      account_code,
      owner_account_id,
      entry_type,
      category,
      amount,
      notes,
      created_by
    ) VALUES (
      v_date,
      v_cutoff,
      v_date,
      v_date,
      auth.uid(),
      v_from_acc.account_code,
      p_from_owner_account_id,
      'EGRESO',
      'GASTO_BANCARIO',
      p_bank_fee_amount,
      COALESCE(p_notes, format('Comisión bancaria por traspaso hacia %s', v_to_acc.account_name)),
      auth.uid()
    )
    RETURNING id INTO v_fee_id;
  END IF;

  RETURN QUERY
  SELECT v_out_id, v_in_id, v_fee_id;
END;
$$;

REVOKE ALL ON FUNCTION public.register_internal_account_transfer(UUID, UUID, NUMERIC, DATE, TEXT, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_internal_account_transfer(UUID, UUID, NUMERIC, DATE, TEXT, NUMERIC) TO authenticated;

CREATE OR REPLACE VIEW public.v_unassigned_account_summary
WITH (security_invoker = true)
AS
SELECT
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_inflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'SALIDA_JEFE'), 0),
    4
  ) AS boss_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.owner_account_id IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.account_code;

REVOKE ALL ON public.v_unassigned_account_summary FROM PUBLIC, anon;
GRANT SELECT ON public.v_unassigned_account_summary TO authenticated;

-- ============================================================================
-- 15. EDICIÓN DE MOVIMIENTOS Y AUDITORÍA HUMANIZADA (Migración 06)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.update_cash_ledger_entry(
  p_entry_id UUID,
  p_amount NUMERIC(14,4),
  p_owner_account_id UUID DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.cash_ledger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_entry public.cash_ledger%ROWTYPE;
  v_cutoff_status TEXT;
  v_updated public.cash_ledger%ROWTYPE;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden editar movimientos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF TRIM(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'El motivo de edición (p_reason) es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
  INTO v_entry
  FROM public.cash_ledger
  WHERE id = p_entry_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Movimiento no encontrado (id=%).', p_entry_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_entry.cutoff_id IS NOT NULL THEN
    SELECT status
    INTO v_cutoff_status
    FROM public.cutoffs
    WHERE id = v_entry.cutoff_id;

    IF v_cutoff_status = 'CERRADO' THEN
      RAISE EXCEPTION 'No se puede editar un movimiento perteneciente a un corte CERRADO.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  PERFORM set_config('app.audit_reason', TRIM(p_reason), true);

  UPDATE public.cash_ledger
  SET
    amount = p_amount,
    owner_account_id = COALESCE(p_owner_account_id, owner_account_id),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    category = COALESCE(NULLIF(TRIM(p_category), ''), category),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_entry_id
  RETURNING * INTO v_updated;

  PERFORM set_config('app.audit_reason', '', true);

  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.update_remittance_order(
  p_order_id UUID,
  p_origin_owner_account_id UUID DEFAULT NULL,
  p_amount_received_origin NUMERIC(14,4) DEFAULT NULL,
  p_amount_to_deliver_dest NUMERIC(14,4) DEFAULT NULL,
  p_bot_quote_value NUMERIC(14,6) DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.remittance_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_order public.remittance_orders%ROWTYPE;
  v_cutoff_status TEXT;
  v_updated public.remittance_orders%ROWTYPE;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden editar órdenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0 THEN
    RAISE EXCEPTION 'El monto recibido en origen debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
    RAISE EXCEPTION 'El monto a entregar en destino debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF TRIM(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'El motivo de edición (p_reason) es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
  INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF v_order.cutoff_id IS NOT NULL THEN
    SELECT status
    INTO v_cutoff_status
    FROM public.cutoffs
    WHERE id = v_order.cutoff_id;

    IF v_cutoff_status = 'CERRADO' THEN
      RAISE EXCEPTION 'No se puede editar una orden perteneciente a un corte CERRADO.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  PERFORM set_config('app.audit_reason', TRIM(p_reason), true);

  UPDATE public.remittance_orders
  SET
    origin_owner_account_id = COALESCE(p_origin_owner_account_id, origin_owner_account_id),
    amount_received_origin = p_amount_received_origin,
    amount_to_deliver_dest = p_amount_to_deliver_dest,
    bot_quote_value = COALESCE(p_bot_quote_value, bot_quote_value),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_order_id
  RETURNING * INTO v_updated;

  UPDATE public.cash_ledger
  SET
    amount = v_updated.amount_received_origin,
    owner_account_id = v_updated.origin_owner_account_id,
    voucher_date = v_updated.voucher_date,
    processed_date = v_updated.processed_date,
    notes = COALESCE(v_updated.notes, notes)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE';

  PERFORM set_config('app.audit_reason', '', true);

  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE VIEW public.v_audit_logs_humanized
WITH (security_invoker = true) AS
SELECT
  al.id,
  al.user_id,
  p.email AS user_email,
  p.full_name AS user_full_name,
  p.role AS user_role,
  al.tabla,
  al.accion,
  al.reason,
  al.datos_anteriores,
  al.datos_nuevos,
  al.created_at
FROM public.audit_logs al
LEFT JOIN public.profiles p ON p.id = al.user_id;

REVOKE ALL ON public.v_audit_logs_humanized FROM PUBLIC, anon;
GRANT SELECT ON public.v_audit_logs_humanized TO authenticated;

-- ============================================================================
-- 16. SALIDAS BS TIPIFICADAS Y ENVÍOS CONTROL CON MODO INVERSO (Feature 09)
-- Mantener este bloque alineado con migrations/09_salidas_bs_y_envios_control.sql.
-- ============================================================================

ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS cash_ledger_category_check,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_category;

ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_category
  CHECK (
    category IN (
      'ORDEN_CLIENTE', 'PAGO_VES', 'PAGO_PAIS', 'P2P_USDT', 'GASTO_BANCARIO',
      'AJUSTE', 'SALIDA_JEFE', 'SALIDA_CONTROL', 'ENTRADA_JEFE', 'TRASPASO_CUENTA',
      'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE',
      'PRESTAMO', 'PAGO_SOLICITADO'
    )
  );

ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_bs_outflow;

ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_bs_outflow
  CHECK (
    category NOT IN (
      'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO'
    )
    OR (
      account_code = 'VES'
      AND entry_type = 'EGRESO'
      AND NULLIF(BTRIM(notes), '') IS NOT NULL
    )
  );

DROP POLICY IF EXISTS "cash_ledger_insert_by_role" ON public.cash_ledger;
CREATE POLICY "cash_ledger_insert_by_role"
  ON public.cash_ledger FOR INSERT
  TO authenticated
  WITH CHECK (
    public.current_user_role() = 'admin'
    OR (public.current_user_role() = 'operador_control' AND created_by = auth.uid())
    OR (
      public.current_user_role() = 'operador_bs'
      AND created_by = auth.uid()
      AND account_code = 'VES'
      AND entry_type = 'EGRESO'
      AND category IN (
        'PAGO_VES', 'GASTO_BANCARIO', 'RECARGA_SALDO', 'DELIVERY',
        'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO'
      )
    )
  );

ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS calculation_mode TEXT NOT NULL DEFAULT 'NORMAL';

UPDATE public.remittance_orders
SET calculation_mode = 'NORMAL'
WHERE calculation_mode IS NULL;

ALTER TABLE public.remittance_orders
  ALTER COLUMN calculation_mode SET DEFAULT 'NORMAL',
  ALTER COLUMN calculation_mode SET NOT NULL;

ALTER TABLE public.remittance_orders
  DROP CONSTRAINT IF EXISTS chk_remittance_orders_calculation_mode;

ALTER TABLE public.remittance_orders
  ADD CONSTRAINT chk_remittance_orders_calculation_mode
  CHECK (calculation_mode IN ('NORMAL', 'INVERSE'));

ALTER TABLE public.remittance_orders
  ADD COLUMN IF NOT EXISTS receivable_status TEXT NOT NULL DEFAULT 'NOT_APPLICABLE';

ALTER TABLE public.remittance_orders
  DISABLE TRIGGER trg_protect_remittance_orders_dates_cutoff;

UPDATE public.remittance_orders
SET receivable_status = 'NOT_APPLICABLE'
WHERE calculation_mode = 'NORMAL'
  AND receivable_status IS DISTINCT FROM 'NOT_APPLICABLE';

DO $$
DECLARE
  v_backfill_marker TEXT;
BEGIN
  SELECT col_description(
    'public.remittance_orders'::REGCLASS,
    a.attnum
  )
  INTO v_backfill_marker
  FROM pg_attribute a
  WHERE a.attrelid = 'public.remittance_orders'::REGCLASS
    AND a.attname = 'receivable_status'
    AND NOT a.attisdropped;

  IF v_backfill_marker IS DISTINCT FROM 'feature09_inverse_pending_backfill_v1' THEN
    UPDATE public.remittance_orders
    SET receivable_status = 'PENDING'
    WHERE calculation_mode = 'INVERSE';

    EXECUTE 'COMMENT ON COLUMN public.remittance_orders.receivable_status IS ''feature09_inverse_pending_backfill_v1''';
  END IF;
END;
$$;

ALTER TABLE public.remittance_orders
  ENABLE TRIGGER trg_protect_remittance_orders_dates_cutoff;

ALTER TABLE public.remittance_orders
  ALTER COLUMN receivable_status SET DEFAULT 'NOT_APPLICABLE',
  ALTER COLUMN receivable_status SET NOT NULL;

ALTER TABLE public.remittance_orders
  DROP CONSTRAINT IF EXISTS chk_remittance_orders_receivable_status,
  DROP CONSTRAINT IF EXISTS chk_remittance_orders_receivable_consistency;

ALTER TABLE public.remittance_orders
  ADD CONSTRAINT chk_remittance_orders_receivable_status
  CHECK (receivable_status IN ('NOT_APPLICABLE', 'PENDING', 'COLLECTED')),
  ADD CONSTRAINT chk_remittance_orders_receivable_consistency
  CHECK (
    (calculation_mode = 'NORMAL' AND receivable_status = 'NOT_APPLICABLE')
    OR (
      calculation_mode = 'INVERSE'
      AND receivable_status IN ('PENDING', 'COLLECTED')
    )
  );

CREATE OR REPLACE FUNCTION public.fn_protect_dates_and_closed_cutoff()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff_status TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF v_role IN ('atencion_cliente', 'operador_bs') THEN
      IF NEW.cutoff_id IS NOT NULL THEN
        RAISE EXCEPTION 'El rol % no puede asignar cutoff_id al crear registros', v_role;
      END IF;
      IF NEW.processed_date IS DISTINCT FROM CURRENT_DATE THEN
        RAISE EXCEPTION 'El rol % no puede fijar processed_date distinto de CURRENT_DATE', v_role;
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se pueden insertar registros en un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.entered_at IS DISTINCT FROM OLD.entered_at OR NEW.entered_by IS DISTINCT FROM OLD.entered_by THEN
      RAISE EXCEPTION 'entered_at y entered_by son inmutables';
    END IF;

    IF OLD.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = OLD.cutoff_id;
      IF v_cutoff_status = 'CERRADO' THEN
        IF TG_TABLE_NAME = 'remittance_orders' THEN
          IF OLD.receivable_status = 'PENDING'
             AND NEW.receivable_status = 'COLLECTED'
             AND (to_jsonb(NEW) - 'receivable_status') = (to_jsonb(OLD) - 'receivable_status') THEN
            RETURN NEW;
          END IF;
        END IF;
        RAISE EXCEPTION 'No se puede editar un registro perteneciente a un corte CERRADO';
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL AND NEW.cutoff_id IS DISTINCT FROM OLD.cutoff_id THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte destino % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede asignar un registro a un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_order_auto_cash_ingreso()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_owner_account_code TEXT;
BEGIN
  IF NEW.origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code
    INTO v_owner_account_code
    FROM public.owner_accounts oa
    WHERE oa.id = NEW.origin_owner_account_id;

    IF v_owner_account_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta receptora por dueño no encontrada (origin_owner_account_id=%).', NEW.origin_owner_account_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF v_owner_account_code <> NEW.origin_account
       AND NOT (v_owner_account_code = 'USD' AND NEW.origin_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (%) pertenece a la moneda % y no coincide con la moneda origen de la orden (%).',
        NEW.origin_owner_account_id, v_owner_account_code, NEW.origin_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.calculation_mode = 'INVERSE' THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    cutoff_id, account_code, owner_account_id, entry_type, category, amount, order_id, notes, created_by
  ) VALUES (
    NEW.operation_date, NEW.cutoff_period, NEW.voucher_date, NEW.processed_date, NEW.entered_at, NEW.entered_by,
    NEW.cutoff_id, NEW.origin_account, NEW.origin_owner_account_id, 'INGRESO', 'ORDEN_CLIENTE',
    NEW.amount_received_origin, NEW.id,
    COALESCE(NEW.notes, 'Ingreso automático por orden de cliente'), NEW.created_by
  );

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.register_bs_outflow(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_category TEXT,
  p_amount NUMERIC(14, 4),
  p_owner_account_id UUID DEFAULT NULL,
  p_notes TEXT DEFAULT NULL
)
RETURNS TABLE (entry_id UUID)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_owner_code TEXT;
  v_entry_id UUID;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_bs') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_bs pueden registrar salidas Bs.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_operation_date IS NULL OR p_cutoff_period IS NULL THEN
    RAISE EXCEPTION 'operation_date y cutoff_period son obligatorios.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_category IS NULL OR p_category NOT IN (
    'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS',
    'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO'
  ) THEN
    RAISE EXCEPTION 'Categoría de salida Bs inválida: %.', p_category
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto de la salida Bs debe ser mayor que cero.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_notes), '') IS NULL THEN
    RAISE EXCEPTION 'El comentario de la salida Bs es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_owner_account_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Cuenta por dueño no encontrada (%).', p_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;
    IF v_owner_code <> 'VES' THEN
      RAISE EXCEPTION 'La cuenta por dueño debe ser VES; la cuenta % pertenece a %.',
        p_owner_account_id, v_owner_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    account_code, owner_account_id, entry_type, category, amount, notes, created_by
  ) VALUES (
    p_operation_date, p_cutoff_period, p_operation_date, CURRENT_DATE, NOW(), auth.uid(),
    'VES', p_owner_account_id, 'EGRESO', p_category, p_amount, BTRIM(p_notes), auth.uid()
  )
  RETURNING id INTO v_entry_id;
  RETURN QUERY SELECT v_entry_id;
END;
$$;

REVOKE ALL ON FUNCTION public.register_bs_outflow(DATE, DATE, TEXT, NUMERIC, UUID, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_bs_outflow(DATE, DATE, TEXT, NUMERIC, UUID, TEXT)
  TO authenticated;

DROP FUNCTION IF EXISTS public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
);

CREATE FUNCTION public.register_control_remittance(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_voucher_date DATE,
  p_origin_account TEXT,
  p_destination_account TEXT,
  p_origin_owner_account_id UUID,
  p_bot_quote_mode TEXT,
  p_bot_quote_value NUMERIC(14, 4),
  p_calculation_mode TEXT,
  p_amount_received_origin NUMERIC(14, 4),
  p_amount_to_deliver_dest NUMERIC(14, 4),
  p_notes TEXT
)
RETURNS TABLE (
  order_id UUID,
  amount_received_origin NUMERIC(14, 4),
  amount_to_deliver_dest NUMERIC(14, 4),
  calculation_mode TEXT,
  receivable_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_origin_ves_operation TEXT;
  v_owner_code TEXT;
  v_mode TEXT;
  v_amount_origin NUMERIC(14, 4);
  v_amount_dest NUMERIC(14, 4);
  v_order_id UUID;
  v_receivable_status TEXT;
  v_payout_entry_id UUID;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar remesas Control.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_operation_date IS NULL OR p_cutoff_period IS NULL OR p_voucher_date IS NULL THEN
    RAISE EXCEPTION 'operation_date, cutoff_period y voucher_date son obligatorios.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_origin_account IS NULL OR p_destination_account IS NULL
     OR p_origin_account = p_destination_account THEN
    RAISE EXCEPTION 'Las cuentas origen y destino deben existir y ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT ba.ves_operation INTO v_origin_ves_operation
  FROM public.binance_accounts ba
  WHERE ba.code = p_origin_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_origin_account
      USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM 1 FROM public.binance_accounts ba WHERE ba.code = p_destination_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_destination_account
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_bot_quote_mode IS NULL OR p_bot_quote_mode NOT IN ('RATE', 'FIXED_FEE', 'PERCENTAGE') THEN
    RAISE EXCEPTION 'Modo de cotización inválido: %.', p_bot_quote_mode
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_bot_quote_value IS NULL OR p_bot_quote_value < 0
     OR (p_bot_quote_mode = 'RATE' AND p_bot_quote_value <= 0) THEN
    RAISE EXCEPTION 'El valor de RATE debe ser mayor que cero; los demás modos no pueden ser negativos.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_mode := UPPER(BTRIM(COALESCE(p_calculation_mode, '')));
  IF v_mode NOT IN ('NORMAL', 'INVERSE') THEN
    RAISE EXCEPTION 'calculation_mode debe ser NORMAL o INVERSE.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_mode = 'INVERSE' AND p_destination_account <> 'VES' THEN
    RAISE EXCEPTION 'El modo INVERSE solo admite cuenta destino VES.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_origin_owner_account_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Cuenta receptora por dueño no encontrada (%).', p_origin_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;
    IF v_owner_code <> p_origin_account
       AND NOT (v_owner_code = 'USD' AND p_origin_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (%) pertenece a % y no coincide con la moneda origen (%).',
        p_origin_owner_account_id, v_owner_code, p_origin_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF v_mode = 'NORMAL' THEN
    IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0 THEN
      RAISE EXCEPTION 'El monto recibido en origen debe ser mayor que cero.'
        USING ERRCODE = 'check_violation';
    END IF;
    v_amount_origin := p_amount_received_origin;
    IF p_bot_quote_mode = 'RATE' THEN
      IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
        v_amount_dest := ROUND(v_amount_origin / p_bot_quote_value, 4);
      ELSE
        v_amount_dest := ROUND(v_amount_origin * p_bot_quote_value, 4);
      END IF;
    ELSE
      IF p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
        RAISE EXCEPTION 'El monto a entregar en destino debe ser mayor que cero.'
          USING ERRCODE = 'check_violation';
      END IF;
      v_amount_dest := p_amount_to_deliver_dest;
    END IF;
  ELSE
    IF p_bot_quote_mode <> 'RATE' THEN
      RAISE EXCEPTION 'El modo INVERSE solo es válido para RATE.'
        USING ERRCODE = 'check_violation';
    END IF;
    IF p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
      RAISE EXCEPTION 'El monto a entregar en destino debe ser mayor que cero.'
        USING ERRCODE = 'check_violation';
    END IF;
    v_amount_dest := p_amount_to_deliver_dest;
    IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
      v_amount_origin := ROUND(v_amount_dest * p_bot_quote_value, 4);
    ELSE
      v_amount_origin := ROUND(v_amount_dest / p_bot_quote_value, 4);
    END IF;
  END IF;
  IF v_amount_origin IS NULL OR v_amount_origin <= 0
     OR v_amount_dest IS NULL OR v_amount_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos calculados deben ser mayores que cero.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_receivable_status := CASE
    WHEN v_mode = 'INVERSE' THEN 'PENDING'
    ELSE 'NOT_APPLICABLE'
  END;

  INSERT INTO public.remittance_orders (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    origin_account, destination_account, origin_owner_account_id, bot_quote_mode,
    bot_quote_value, calculation_mode, receivable_status, amount_received_origin,
    amount_to_deliver_dest, notes, created_by
  ) VALUES (
    p_operation_date, p_cutoff_period, p_voucher_date, CURRENT_DATE, NOW(), auth.uid(),
    p_origin_account, p_destination_account, p_origin_owner_account_id, p_bot_quote_mode,
    p_bot_quote_value, v_mode, v_receivable_status, v_amount_origin, v_amount_dest, p_notes, auth.uid()
  )
  RETURNING id INTO v_order_id;

  IF v_mode = 'INVERSE' THEN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
      account_code, entry_type, category, amount, order_id, notes, created_by
    ) VALUES (
      p_operation_date, p_cutoff_period, p_voucher_date, CURRENT_DATE, NOW(), auth.uid(),
      'VES', 'EGRESO', 'PAGO_VES', v_amount_dest, v_order_id,
      COALESCE(p_notes, 'Envío VES asociado a remesa inversa'), auth.uid()
    )
    RETURNING id INTO v_payout_entry_id;
  END IF;

  RETURN QUERY SELECT v_order_id, v_amount_origin, v_amount_dest, v_mode, v_receivable_status;
END;
$$;

REVOKE ALL ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
) TO authenticated;

CREATE OR REPLACE FUNCTION public.register_control_receivable_collection(
  p_order_id UUID,
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_voucher_date DATE,
  p_owner_account_id UUID DEFAULT NULL,
  p_notes TEXT DEFAULT NULL
)
RETURNS TABLE (
  order_id UUID,
  collection_entry_id UUID,
  receivable_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_order public.remittance_orders%ROWTYPE;
  v_owner_code TEXT;
  v_entry_id UUID;
BEGIN
  v_role := public.current_user_role();
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden cobrar remesas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_order_id IS NULL OR p_operation_date IS NULL
     OR p_cutoff_period IS NULL OR p_voucher_date IS NULL THEN
    RAISE EXCEPTION 'Orden y fechas de cobro son obligatorias.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_order
  FROM public.remittance_orders o
  WHERE o.id = p_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_order.calculation_mode <> 'INVERSE'
     OR v_order.receivable_status <> 'PENDING' THEN
    RAISE EXCEPTION 'Solo se pueden cobrar remesas INVERSE con receivable_status PENDING.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_order.destination_account <> 'VES' THEN
    RAISE EXCEPTION 'La cuenta por cobrar de una remesa INVERSE debe tener destino VES.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.cash_ledger cl
    WHERE cl.order_id = v_order.id
      AND cl.entry_type = 'INGRESO'
      AND cl.category = 'ORDEN_CLIENTE'
  ) THEN
    RAISE EXCEPTION 'La orden tiene un ingreso histórico pendiente de conciliación manual.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa
    WHERE oa.id = p_owner_account_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Cuenta receptora por dueño no encontrada (%).', p_owner_account_id
        USING ERRCODE = 'no_data_found';
    END IF;
    IF v_owner_code <> v_order.origin_account
       AND NOT (v_owner_code = 'USD' AND v_order.origin_account LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (%) pertenece a % y no coincide con la moneda origen (%).',
        p_owner_account_id, v_owner_code, v_order.origin_account
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date, entered_at, entered_by,
    account_code, owner_account_id, entry_type, category, amount, order_id, notes, created_by
  ) VALUES (
    p_operation_date, p_cutoff_period, p_voucher_date, CURRENT_DATE, NOW(), auth.uid(),
    v_order.origin_account, p_owner_account_id, 'INGRESO', 'ORDEN_CLIENTE',
    v_order.amount_received_origin, v_order.id,
    COALESCE(p_notes, 'Cobro de cuenta por cobrar de remesa inverse'), auth.uid()
  )
  RETURNING id INTO v_entry_id;

  UPDATE public.remittance_orders
  SET receivable_status = 'COLLECTED'
  WHERE id = v_order.id;

  RETURN QUERY SELECT v_order.id, v_entry_id, 'COLLECTED'::TEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.register_control_receivable_collection(
  UUID, DATE, DATE, DATE, UUID, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_control_receivable_collection(
  UUID, DATE, DATE, DATE, UUID, TEXT
) TO authenticated;

CREATE OR REPLACE FUNCTION public.assign_operating_expenses_to_cutoff(
  p_cutoff_id UUID,
  p_cash_ledger_ids UUID[]
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff_status TEXT;
  v_expected_count INTEGER;
  v_unique_count INTEGER;
  v_valid_count INTEGER;
  v_updated_count INTEGER;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden asignar gastos a cortes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_cutoff_id IS NULL OR p_cash_ledger_ids IS NULL
     OR cardinality(p_cash_ledger_ids) = 0 THEN
    RAISE EXCEPTION 'El corte y al menos un movimiento son obligatorios.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_expected_count := cardinality(p_cash_ledger_ids);
  SELECT COUNT(DISTINCT id)
  INTO v_unique_count
  FROM unnest(p_cash_ledger_ids) AS selected(id);
  IF v_unique_count <> v_expected_count THEN
    RAISE EXCEPTION 'La lista contiene IDs duplicados o nulos.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT status
  INTO v_cutoff_status
  FROM public.cutoffs
  WHERE id = p_cutoff_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'El corte % no existe.', p_cutoff_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_cutoff_status NOT IN ('ABIERTO', 'REABIERTO') THEN
    RAISE EXCEPTION 'Solo se pueden asignar gastos a un corte ABIERTO o REABIERTO.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM cl.id
  FROM public.cash_ledger cl
  WHERE cl.id = ANY(p_cash_ledger_ids)
  ORDER BY cl.id
  FOR UPDATE;

  SELECT COUNT(*)
  INTO v_valid_count
  FROM public.cash_ledger cl
  WHERE cl.id = ANY(p_cash_ledger_ids)
    AND cl.cutoff_id IS NULL
    AND cl.order_id IS NULL
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN (
      'RECARGA_SALDO',
      'DELIVERY',
      'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE'
    );
  IF v_valid_count <> v_expected_count THEN
    RAISE EXCEPTION 'Todos los movimientos deben ser egresos operativos standalone sin cutoff previo.'
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE public.cash_ledger
  SET cutoff_id = p_cutoff_id
  WHERE id = ANY(p_cash_ledger_ids)
    AND cutoff_id IS NULL;
  GET DIAGNOSTICS v_updated_count = ROW_COUNT;
  IF v_updated_count <> v_expected_count THEN
    RAISE EXCEPTION 'No se pudieron asignar todos los movimientos; no se aplicó una asignación parcial.'
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN v_updated_count;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_operating_expenses_to_cutoff(UUID, UUID[])
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_operating_expenses_to_cutoff(UUID, UUID[])
  TO authenticated;

CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
AS
WITH daily_orders AS (
  SELECT v.processed_date AS operation_date, v.processed_date, v.cutoff_period, v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT cl.processed_date AS operation_date, cl.processed_date, cl.cutoff_period, cl.cutoff_id,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
      FILTER (WHERE cl.category = 'GASTO_BANCARIO'), 0), 4) AS total_bank_fees_usdt,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
      FILTER (WHERE cl.category IN (
        'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE'
      )), 0), 4) AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE public.current_user_role() = 'admin'
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN (
      'GASTO_BANCARIO', 'RECARGA_SALDO', 'DELIVERY',
      'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE'
    )
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT COALESCE(o.operation_date, e.operation_date) AS operation_date,
    COALESCE(o.processed_date, e.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, e.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, e.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0.0000) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0.0000) AS gross_profit_usdt,
    COALESCE(e.total_bank_fees_usdt, 0.0000) AS total_bank_fees_usdt,
    COALESCE(e.total_operating_expenses_usdt, 0.0000) AS total_operating_expenses_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_expenses e
    ON o.processed_date = e.processed_date
   AND o.cutoff_period = e.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM e.cutoff_id
)
SELECT c.operation_date, c.processed_date, c.cutoff_period, c.cutoff_id,
  c.orders_count, c.volume_usdt, c.gross_profit_usdt, c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt, 4) AS net_profit_usdt,
  CASE WHEN c.volume_usdt > 0 THEN ROUND(
    ((c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt) / c.volume_usdt) * 100,
    2
  ) ELSE 0.00 END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() = 'admin';

REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

CREATE OR REPLACE FUNCTION public.close_cutoff(p_cutoff_id UUID, p_notes TEXT DEFAULT NULL)
RETURNS public.cutoffs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff public.cutoffs;
  v_orders_count INTEGER := 0;
  v_volume_usdt NUMERIC(14, 4) := 0.0000;
  v_gross_profit_usdt NUMERIC(14, 4) := 0.0000;
  v_bank_fees_usdt NUMERIC(14, 4) := 0.0000;
  v_operating_expenses_usdt NUMERIC(14, 4) := 0.0000;
  v_net_profit_usdt NUMERIC(14, 4) := 0.0000;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden cerrar cortes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_cutoff
  FROM public.cutoffs
  WHERE id = p_cutoff_id
  FOR UPDATE;
  IF v_cutoff.id IS NULL THEN
    RAISE EXCEPTION 'El corte % no existe.', p_cutoff_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_cutoff.status NOT IN ('ABIERTO', 'REABIERTO') THEN
    RAISE EXCEPTION 'El corte % ya se encuentra CERRADO.', p_cutoff_id
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*)::INTEGER,
    ROUND(COALESCE(SUM(o.amount_received_origin /
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)), 0), 4),
    ROUND(COALESCE(SUM(
      (o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date))
      - (o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date))
    ), 0), 4)
  INTO v_orders_count, v_volume_usdt, v_gross_profit_usdt
  FROM public.remittance_orders o
  WHERE o.cutoff_id = p_cutoff_id AND o.status <> 'CANCELLED';

  SELECT ROUND(COALESCE(SUM(
    cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)
  ), 0), 4)
  INTO v_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO';

  SELECT ROUND(COALESCE(SUM(
    cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)
  ), 0), 4)
  INTO v_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE');

  v_net_profit_usdt := ROUND(
    v_gross_profit_usdt - v_bank_fees_usdt - v_operating_expenses_usdt, 4
  );
  UPDATE public.cutoffs
  SET status = 'CERRADO', closed_by = auth.uid(), closed_at = NOW(),
    notes = COALESCE(p_notes, notes), snapshot_orders_count = v_orders_count,
    snapshot_volume_usdt = v_volume_usdt, snapshot_gross_profit_usdt = v_gross_profit_usdt,
    snapshot_bank_fees_usdt = v_bank_fees_usdt, snapshot_net_profit_usdt = v_net_profit_usdt
  WHERE id = p_cutoff_id
  RETURNING * INTO v_cutoff;
  RETURN v_cutoff;
END;
$$;

REVOKE ALL ON FUNCTION public.close_cutoff(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_cutoff(UUID, TEXT) TO authenticated;


-- ============================================================================

-- ============================================================================

-- ============================================================================
-- Esquema consolidado: aplicar además la migración 10.
-- Mantener este bloque sincronizado con migrations/10-produccion-integridad-auditoria-ingresos.sql.
-- ============================================================================
-- ============================================================================
-- MIGRACION 10: Integridad financiera, auditoria, ingresos y reportes
-- Aditiva e idempotente. Preserva los snapshots historicos de cortes cerrados.
-- ============================================================================

-- 1. Completar las tablas del tablero que ya consume la aplicacion.
CREATE TABLE IF NOT EXISTS public.rate_board_configs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sort_order INTEGER NOT NULL,
  country_label TEXT NOT NULL,
  account_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  row_group TEXT NOT NULL CHECK (row_group IN ('DIVISOR_LOCAL', 'DIRECT_BS', 'COLOMBIA_INVERTED')),
  margin_pct NUMERIC(14, 6) NOT NULL DEFAULT 0,
  rounding_mode TEXT NOT NULL DEFAULT 'ROUND' CHECK (rounding_mode IN ('ROUND', 'ROUNDDOWN')),
  decimals INTEGER NOT NULL DEFAULT 2 CHECK (decimals BETWEEN 0 AND 8),
  CONSTRAINT uq_rate_board_configs_account UNIQUE (account_code)
);

CREATE TABLE IF NOT EXISTS public.rate_board_barinas (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sort_order INTEGER NOT NULL,
  tier_label TEXT NOT NULL UNIQUE,
  margin_pct NUMERIC(14, 6) NOT NULL DEFAULT 0,
  actual_rate NUMERIC(14, 4) NOT NULL DEFAULT 0 CHECK (actual_rate >= 0)
);

CREATE TABLE IF NOT EXISTS public.rate_board_snapshots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rate_date DATE NOT NULL,
  bs_rate NUMERIC(14, 4) NOT NULL CHECK (bs_rate > 0),
  countries_snapshot JSONB NOT NULL,
  barinas_snapshot JSONB NOT NULL,
  saved_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  saved_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.rate_board_configs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_board_barinas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_board_snapshots ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS rate_board_configs_select_authenticated ON public.rate_board_configs;
CREATE POLICY rate_board_configs_select_authenticated
  ON public.rate_board_configs FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs'));

DROP POLICY IF EXISTS rate_board_barinas_select_authenticated ON public.rate_board_barinas;
CREATE POLICY rate_board_barinas_select_authenticated
  ON public.rate_board_barinas FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs'));

DROP POLICY IF EXISTS rate_board_snapshots_select_authenticated ON public.rate_board_snapshots;
CREATE POLICY rate_board_snapshots_select_authenticated
  ON public.rate_board_snapshots FOR SELECT TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs'));

REVOKE INSERT, UPDATE, DELETE ON public.rate_board_configs FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.rate_board_barinas FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.rate_board_snapshots FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.rate_board_configs, public.rate_board_barinas, public.rate_board_snapshots TO authenticated;

-- 2. Soft delete solo para ingresos manuales standalone.
ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS deleted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS deleted_reason TEXT;

ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_soft_delete_reason;
ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_soft_delete_reason
  CHECK (deleted_at IS NULL OR NULLIF(BTRIM(deleted_reason), '') IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_cash_ledger_active_date
  ON public.cash_ledger (operation_date DESC, created_at DESC)
  WHERE deleted_at IS NULL;

DROP POLICY IF EXISTS cash_ledger_select_by_role ON public.cash_ledger;
CREATE POLICY cash_ledger_select_by_role
  ON public.cash_ledger FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND (
      public.current_user_role() IN ('admin', 'operador_control')
      OR (public.current_user_role() = 'operador_bs' AND account_code = 'VES')
      OR (public.current_user_role() = 'atencion_cliente' AND category = 'ORDEN_CLIENTE')
    )
  );

DROP POLICY IF EXISTS cash_ledger_delete_admin ON public.cash_ledger;
REVOKE UPDATE, DELETE ON public.cash_ledger FROM PUBLIC, anon, authenticated;
REVOKE UPDATE ON public.remittance_orders FROM PUBLIC, anon, authenticated;
REVOKE UPDATE, DELETE ON public.cutoffs FROM PUBLIC, anon, authenticated;

-- Las lecturas de caja y saldos nunca cuentan ingresos anulados.
CREATE OR REPLACE VIEW public.v_owner_accounts_balance
WITH (security_invoker = true)
AS
SELECT
  oa.id AS owner_account_id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(
    oa.opening_balance
    + COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS current_balance,
  COUNT(cl.id)::INTEGER AS movements_count,
  oa.is_active
FROM public.owner_accounts oa
LEFT JOIN public.cash_ledger cl
  ON cl.owner_account_id = oa.id
 AND cl.deleted_at IS NULL
WHERE public.current_user_role() IN ('admin', 'operador_control')
GROUP BY oa.id, oa.account_name, oa.owner_name, oa.account_code, oa.opening_balance, oa.is_active;

CREATE OR REPLACE VIEW public.v_daily_cash_closing
WITH (security_invoker = true)
AS
SELECT
  cl.operation_date,
  cl.cutoff_period,
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_egresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (
    WHERE cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'
  ), 0), 4) AS total_bank_fees,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_day_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.deleted_at IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.operation_date, cl.cutoff_period, cl.account_code;

CREATE OR REPLACE VIEW public.v_unassigned_account_summary
WITH (security_invoker = true)
AS
SELECT
  cl.account_code,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 4) AS total_inflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 4) AS total_outflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (
    WHERE cl.entry_type = 'EGRESO' AND cl.category = 'SALIDA_JEFE'
  ), 0), 4) AS boss_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    4
  ) AS net_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.owner_account_id IS NULL
  AND cl.deleted_at IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.account_code;

-- 3. Auditoria inmutable y trazabilidad de cambios en tasas y cortes.
CREATE OR REPLACE FUNCTION public.fn_prevent_audit_log_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Los registros de auditoria son inmutables.'
    USING ERRCODE = 'insufficient_privilege';
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_audit_log_mutation ON public.audit_logs;
CREATE TRIGGER trg_prevent_audit_log_mutation
  BEFORE UPDATE OR DELETE ON public.audit_logs
  FOR EACH ROW EXECUTE FUNCTION public.fn_prevent_audit_log_mutation();
REVOKE EXECUTE ON FUNCTION public.fn_prevent_audit_log_mutation() FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.audit_logs FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_audit_binance_accounts ON public.binance_accounts;
CREATE TRIGGER trg_audit_binance_accounts
  AFTER INSERT OR UPDATE OR DELETE ON public.binance_accounts
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_rate_board_configs ON public.rate_board_configs;
CREATE TRIGGER trg_audit_rate_board_configs
  AFTER INSERT OR UPDATE OR DELETE ON public.rate_board_configs
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_rate_board_barinas ON public.rate_board_barinas;
CREATE TRIGGER trg_audit_rate_board_barinas
  AFTER INSERT OR UPDATE OR DELETE ON public.rate_board_barinas
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_rate_board_snapshots ON public.rate_board_snapshots;
CREATE TRIGGER trg_audit_rate_board_snapshots
  AFTER INSERT OR UPDATE OR DELETE ON public.rate_board_snapshots
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

CREATE OR REPLACE FUNCTION public.fn_audit_cutoff_transition_reason()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status
     AND NULLIF(BTRIM(COALESCE(current_setting('app.audit_reason', true), '')), '') IS NULL THEN
    PERFORM set_config(
      'app.audit_reason',
      CASE NEW.status
        WHEN 'CERRADO' THEN 'Cierre de corte'
        WHEN 'REABIERTO' THEN 'Reapertura de corte'
        ELSE 'Cambio de estado del corte'
      END,
      true
    );
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_cutoff_transition_reason ON public.cutoffs;
CREATE TRIGGER trg_audit_cutoff_transition_reason
  BEFORE UPDATE ON public.cutoffs
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_cutoff_transition_reason();
REVOKE EXECUTE ON FUNCTION public.fn_audit_cutoff_transition_reason() FROM PUBLIC, anon, authenticated;

-- 4. Todas las escrituras manuales de tasas pasan por RPC y exigen motivo.
REVOKE INSERT, UPDATE, DELETE ON public.daily_rates FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.daily_rates TO authenticated;

CREATE OR REPLACE FUNCTION public.upsert_daily_rate(
  p_rate_date DATE,
  p_account_code TEXT,
  p_manual_usdt_rate NUMERIC(14, 4),
  p_reason TEXT
)
RETURNS public.daily_rates
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_rate public.daily_rates%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden modificar tasas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_rate_date IS NULL OR NULLIF(BTRIM(p_account_code), '') IS NULL
     OR p_manual_usdt_rate IS NULL OR p_manual_usdt_rate <= 0 THEN
    RAISE EXCEPTION 'Fecha, cuenta y tasa mayor que cero son obligatorias.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo del cambio de tasa es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.binance_accounts
    WHERE code = p_account_code AND is_active
  ) THEN
    RAISE EXCEPTION 'La cuenta % no existe o esta inactiva.', p_account_code
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  VALUES (p_rate_date, p_account_code, p_manual_usdt_rate, auth.uid())
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET
    manual_usdt_rate = EXCLUDED.manual_usdt_rate,
    updated_by = auth.uid(),
    updated_at = NOW()
  RETURNING * INTO v_rate;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_rate;
END;
$$;

REVOKE ALL ON FUNCTION public.upsert_daily_rate(DATE, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsert_daily_rate(DATE, TEXT, NUMERIC, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.save_rate_board(
  p_rate_date DATE,
  p_bs_rate NUMERIC(14, 4),
  p_countries JSONB,
  p_barinas JSONB,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_snapshot_id UUID;
  v_country_count INTEGER;
  v_barinas_count INTEGER;
  v_expected_countries INTEGER;
  v_expected_barinas INTEGER;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden guardar el tablero de tasas.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_rate_date IS NULL OR p_bs_rate IS NULL OR p_bs_rate <= 0 THEN
    RAISE EXCEPTION 'La fecha y la tasa Bs mayor que cero son obligatorias.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_countries IS NULL OR p_barinas IS NULL
     OR jsonb_typeof(p_countries) <> 'array'
     OR jsonb_typeof(p_barinas) <> 'array' THEN
    RAISE EXCEPTION 'Los datos de paises y Barinas deben ser arreglos JSON.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo del cambio de tasas es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*) INTO v_country_count
  FROM jsonb_to_recordset(p_countries) AS x(
    id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
  );
  SELECT COUNT(*) INTO v_barinas_count
  FROM jsonb_to_recordset(p_barinas) AS x(id UUID, margin_pct NUMERIC, actual_rate NUMERIC);
  SELECT COUNT(*) INTO v_expected_countries FROM public.rate_board_configs;
  SELECT COUNT(*) INTO v_expected_barinas FROM public.rate_board_barinas;

  IF v_country_count <> v_expected_countries OR v_barinas_count <> v_expected_barinas
     OR (SELECT COUNT(DISTINCT id) FROM jsonb_to_recordset(p_countries) AS x(id UUID)) <> v_country_count
     OR (SELECT COUNT(DISTINCT id) FROM jsonb_to_recordset(p_barinas) AS x(id UUID)) <> v_barinas_count THEN
    RAISE EXCEPTION 'El tablero enviado no coincide con la configuracion vigente.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(p_countries) AS x(
      id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
    )
    LEFT JOIN public.rate_board_configs c ON c.id = x.id AND c.account_code = x.account_code
    WHERE c.id IS NULL OR x.margin_pct IS NULL
      OR (c.row_group <> 'DIRECT_BS' AND (x.usdt_rate IS NULL OR x.usdt_rate <= 0))
  ) OR EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(p_barinas) AS x(id UUID, margin_pct NUMERIC, actual_rate NUMERIC)
    LEFT JOIN public.rate_board_barinas b ON b.id = x.id
    WHERE b.id IS NULL OR x.margin_pct IS NULL OR x.actual_rate IS NULL OR x.actual_rate < 0
  ) THEN
    RAISE EXCEPTION 'El tablero contiene identificadores o valores invalidos.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  VALUES (p_rate_date, 'VES', p_bs_rate, auth.uid())
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET
    manual_usdt_rate = EXCLUDED.manual_usdt_rate,
    updated_by = auth.uid(),
    updated_at = NOW();

  INSERT INTO public.daily_rates (rate_date, account_code, manual_usdt_rate, updated_by)
  SELECT p_rate_date, x.account_code, x.usdt_rate, auth.uid()
  FROM jsonb_to_recordset(p_countries) AS x(
    id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
  )
  JOIN public.rate_board_configs c ON c.id = x.id
  WHERE c.row_group <> 'DIRECT_BS'
  ON CONFLICT (rate_date, account_code)
  DO UPDATE SET
    manual_usdt_rate = EXCLUDED.manual_usdt_rate,
    updated_by = auth.uid(),
    updated_at = NOW();

  UPDATE public.rate_board_configs c
  SET margin_pct = x.margin_pct
  FROM jsonb_to_recordset(p_countries) AS x(
    id UUID, account_code TEXT, margin_pct NUMERIC, usdt_rate NUMERIC
  )
  WHERE c.id = x.id AND c.account_code = x.account_code;

  UPDATE public.rate_board_barinas b
  SET margin_pct = x.margin_pct, actual_rate = x.actual_rate
  FROM jsonb_to_recordset(p_barinas) AS x(id UUID, margin_pct NUMERIC, actual_rate NUMERIC)
  WHERE b.id = x.id;

  INSERT INTO public.rate_board_snapshots (
    rate_date, bs_rate, countries_snapshot, barinas_snapshot, saved_by
  ) VALUES (
    p_rate_date, p_bs_rate, p_countries, p_barinas, auth.uid()
  )
  RETURNING id INTO v_snapshot_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_snapshot_id;
END;
$$;

REVOKE ALL ON FUNCTION public.save_rate_board(DATE, NUMERIC, JSONB, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_rate_board(DATE, NUMERIC, JSONB, JSONB, TEXT) TO authenticated;
DROP FUNCTION IF EXISTS public.save_rate_board(DATE, NUMERIC, JSONB, JSONB);

-- 5. Permitir correcciones autorizadas después del cierre, sin alterar snapshots.
CREATE OR REPLACE FUNCTION public.fn_protect_dates_and_closed_cutoff()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_cutoff_status TEXT;
  v_reason TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF v_role IN ('atencion_cliente', 'operador_bs') THEN
      IF NEW.cutoff_id IS NOT NULL THEN
        RAISE EXCEPTION 'El rol % no puede asignar cutoff_id al crear registros', v_role;
      END IF;
      IF NEW.processed_date IS DISTINCT FROM CURRENT_DATE THEN
        RAISE EXCEPTION 'El rol % no puede fijar processed_date distinto de CURRENT_DATE', v_role;
      END IF;
    END IF;
    IF NEW.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se pueden insertar registros en un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.entered_at IS DISTINCT FROM OLD.entered_at
       OR NEW.entered_by IS DISTINCT FROM OLD.entered_by THEN
      RAISE EXCEPTION 'entered_at y entered_by son inmutables';
    END IF;
    v_reason := NULLIF(BTRIM(COALESCE(current_setting('app.audit_reason', true), '')), '');

    IF OLD.cutoff_id IS NOT NULL THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = OLD.cutoff_id;
      IF v_cutoff_status = 'CERRADO' THEN
        IF v_role IN ('admin', 'operador_control') AND v_reason IS NOT NULL THEN
          RETURN NEW;
        END IF;
        IF TG_TABLE_NAME = 'remittance_orders'
           AND OLD.receivable_status = 'PENDING'
           AND NEW.receivable_status = 'COLLECTED'
           AND (to_jsonb(NEW) - 'receivable_status') = (to_jsonb(OLD) - 'receivable_status') THEN
          RETURN NEW;
        END IF;
        RAISE EXCEPTION 'Para corregir un registro de corte CERRADO se requiere motivo y rol Control/Admin';
      END IF;
    END IF;

    IF NEW.cutoff_id IS NOT NULL AND NEW.cutoff_id IS DISTINCT FROM OLD.cutoff_id THEN
      SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = NEW.cutoff_id;
      IF v_cutoff_status IS NULL THEN
        RAISE EXCEPTION 'El corte destino % no existe', NEW.cutoff_id;
      END IF;
      IF v_cutoff_status = 'CERRADO' THEN
        RAISE EXCEPTION 'No se puede asignar un registro a un corte CERRADO';
      END IF;
    END IF;
    RETURN NEW;
  END IF;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.fn_protect_dates_and_closed_cutoff() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.update_cash_ledger_entry(
  p_entry_id UUID,
  p_amount NUMERIC(14,4),
  p_owner_account_id UUID DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.cash_ledger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_entry public.cash_ledger%ROWTYPE;
  v_updated public.cash_ledger%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden editar movimientos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'El monto debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de edicion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_entry
  FROM public.cash_ledger
  WHERE id = p_entry_id
  FOR UPDATE;
  IF NOT FOUND OR v_entry.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Movimiento activo no encontrado (id=%).', p_entry_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_entry.entry_type = 'INGRESO' AND v_entry.order_id IS NOT NULL THEN
    RAISE EXCEPTION 'Edite el monto de una orden desde la orden vinculada.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.cash_ledger
  SET
    amount = p_amount,
    owner_account_id = COALESCE(p_owner_account_id, owner_account_id),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    category = COALESCE(NULLIF(BTRIM(p_category), ''), category),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_entry_id
  RETURNING * INTO v_updated;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_cash_ledger_entry(UUID, NUMERIC, UUID, DATE, DATE, TEXT, TEXT, TEXT)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.update_remittance_order(
  p_order_id UUID,
  p_origin_owner_account_id UUID DEFAULT NULL,
  p_amount_received_origin NUMERIC(14,4) DEFAULT NULL,
  p_amount_to_deliver_dest NUMERIC(14,4) DEFAULT NULL,
  p_bot_quote_value NUMERIC(14,6) DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.remittance_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_order public.remittance_orders%ROWTYPE;
  v_updated public.remittance_orders%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden editar ordenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0
     OR p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos de origen y destino deben ser mayores a 0.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de edicion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_bot_quote_value IS NOT NULL
     AND (p_bot_quote_value < 0 OR (v_order.bot_quote_mode = 'RATE' AND p_bot_quote_value <= 0)) THEN
    RAISE EXCEPTION 'El valor no puede ser negativo y una tasa debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.remittance_orders
  SET
    origin_owner_account_id = COALESCE(p_origin_owner_account_id, origin_owner_account_id),
    amount_received_origin = p_amount_received_origin,
    amount_to_deliver_dest = p_amount_to_deliver_dest,
    bot_quote_value = COALESCE(p_bot_quote_value, bot_quote_value),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_order_id
  RETURNING * INTO v_updated;

  UPDATE public.cash_ledger
  SET
    amount = v_updated.amount_received_origin,
    owner_account_id = v_updated.origin_owner_account_id,
    voucher_date = v_updated.voucher_date,
    processed_date = v_updated.processed_date,
    notes = COALESCE(v_updated.notes, notes)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE'
    AND deleted_at IS NULL;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_remittance_order(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.soft_delete_cash_income(
  p_entry_id UUID,
  p_reason TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_entry public.cash_ledger%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden anular ingresos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de anulacion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_entry
  FROM public.cash_ledger
  WHERE id = p_entry_id
  FOR UPDATE;
  IF NOT FOUND OR v_entry.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Ingreso activo no encontrado (id=%).', p_entry_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_entry.entry_type <> 'INGRESO'
     OR v_entry.order_id IS NOT NULL
     OR v_entry.category NOT IN ('AJUSTE', 'ENTRADA_JEFE') THEN
    RAISE EXCEPTION 'Solo se pueden anular ingresos manuales no vinculados.'
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.cash_ledger
  SET deleted_at = NOW(), deleted_by = auth.uid(), deleted_reason = BTRIM(p_reason)
  WHERE id = p_entry_id;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.soft_delete_cash_income(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.soft_delete_cash_income(UUID, TEXT) TO authenticated;

-- 6. El ciclo existente de cuentas por cobrar mantiene actor/razon en la bitacora.
CREATE OR REPLACE FUNCTION public.fn_audit_receivable_transition_reason()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.receivable_status IS DISTINCT FROM OLD.receivable_status
     AND NULLIF(BTRIM(COALESCE(current_setting('app.audit_reason', true), '')), '') IS NULL THEN
    PERFORM set_config('app.audit_reason', 'Cobro de cuenta por cobrar', true);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_receivable_transition_reason ON public.remittance_orders;
CREATE TRIGGER trg_audit_receivable_transition_reason
  BEFORE UPDATE ON public.remittance_orders
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_receivable_transition_reason();
REVOKE EXECUTE ON FUNCTION public.fn_audit_receivable_transition_reason() FROM PUBLIC, anon, authenticated;

-- 7. Reportes de rentabilidad: lectura autenticada completa, solo lectura.
CREATE OR REPLACE VIEW public.v_order_profitability
AS
WITH order_calc AS (
  SELECT
    o.id AS order_id,
    o.operation_date,
    o.cutoff_period,
    o.voucher_date,
    o.processed_date,
    o.entered_at,
    o.cutoff_id,
    o.origin_account,
    o.destination_account,
    o.bot_quote_mode,
    o.bot_quote_value,
    o.amount_received_origin,
    o.amount_to_deliver_dest,
    o.status,
    public.get_effective_usdt_rate(o.origin_account, o.processed_date) AS origin_usdt_rate,
    public.get_effective_usdt_rate(o.destination_account, o.processed_date) AS dest_usdt_rate,
    ROUND(o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date), 4) AS usdt_in,
    ROUND(o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date), 4) AS usdt_out,
    COALESCE((
      SELECT ROUND(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)), 4)
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category = 'GASTO_BANCARIO'
        AND cl.deleted_at IS NULL
    ), 0.0000) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs')
)
SELECT
  oc.order_id, oc.operation_date, oc.cutoff_period, oc.voucher_date, oc.processed_date,
  oc.entered_at, oc.cutoff_id, oc.origin_account, oc.destination_account,
  oc.bot_quote_mode, oc.bot_quote_value, oc.amount_received_origin, oc.amount_to_deliver_dest,
  oc.status, oc.origin_usdt_rate, oc.dest_usdt_rate, oc.usdt_in, oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 4) AS gross_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 4) AS net_order_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS net_order_margin_pct,
  oc.created_by, oc.created_at
FROM order_calc oc;

ALTER VIEW public.v_order_profitability SET (security_invoker = false);
REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;

CREATE OR REPLACE VIEW public.v_daily_net_profit
AS
WITH daily_orders AS (
  SELECT v.processed_date AS operation_date, v.processed_date, v.cutoff_period, v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT cl.processed_date AS operation_date, cl.processed_date, cl.cutoff_period, cl.cutoff_id,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
      FILTER (WHERE cl.category = 'GASTO_BANCARIO'), 0), 4) AS total_bank_fees_usdt,
    ROUND(COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
      FILTER (WHERE cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')), 0), 4)
      AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.entry_type = 'EGRESO'
    AND cl.deleted_at IS NULL
    AND cl.category IN ('GASTO_BANCARIO', 'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT COALESCE(o.operation_date, e.operation_date) AS operation_date,
    COALESCE(o.processed_date, e.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, e.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, e.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0.0000) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0.0000) AS gross_profit_usdt,
    COALESCE(e.total_bank_fees_usdt, 0.0000) AS total_bank_fees_usdt,
    COALESCE(e.total_operating_expenses_usdt, 0.0000) AS total_operating_expenses_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_expenses e
    ON o.processed_date = e.processed_date
   AND o.cutoff_period = e.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM e.cutoff_id
)
SELECT c.operation_date, c.processed_date, c.cutoff_period, c.cutoff_id,
  c.orders_count, c.volume_usdt, c.gross_profit_usdt, c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt, 4) AS net_profit_usdt,
  CASE WHEN c.volume_usdt > 0 THEN ROUND(
    ((c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt) / c.volume_usdt) * 100, 2
  ) ELSE 0.00 END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs');

ALTER VIEW public.v_daily_net_profit SET (security_invoker = false);
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

CREATE OR REPLACE VIEW public.v_reporting_cutoffs
AS
SELECT id, name, start_date, end_date, status
FROM public.cutoffs
WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs');

ALTER VIEW public.v_reporting_cutoffs SET (security_invoker = false);
REVOKE ALL ON public.v_reporting_cutoffs FROM PUBLIC, anon;
GRANT SELECT ON public.v_reporting_cutoffs TO authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_audit_log_changes() FROM PUBLIC, anon, authenticated;

-- ===== MIGRACIÓN 13 (ver supabase/migrations/13_corregir_monedas_y_anular_orden.sql) =====

-- ============================================================================
-- MIGRACIÃ“N 13: CorrecciÃ³n de monedas (origen/destino) y anulaciÃ³n de Ã³rdenes
-- Permite a admin y operador_control:
--   1. Cambiar la moneda origen y/o destino de una orden mal registrada.
--   2. Anular (eliminar lÃ³gicamente) una orden registrada por error.
-- Todo con motivo obligatorio y auditorÃ­a automÃ¡tica (trg_audit_*).
-- Regla de integridad: solo se permite si la orden no tiene movimientos de caja
-- adicionales al ingreso automÃ¡tico (pagos, cobros, gastos).
-- ============================================================================

DROP FUNCTION IF EXISTS public.update_remittance_order(
  UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT
);

CREATE OR REPLACE FUNCTION public.update_remittance_order(
  p_order_id UUID,
  p_origin_owner_account_id UUID DEFAULT NULL,
  p_amount_received_origin NUMERIC(14,4) DEFAULT NULL,
  p_amount_to_deliver_dest NUMERIC(14,4) DEFAULT NULL,
  p_bot_quote_value NUMERIC(14,6) DEFAULT NULL,
  p_voucher_date DATE DEFAULT NULL,
  p_processed_date DATE DEFAULT NULL,
  p_notes TEXT DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_origin_account TEXT DEFAULT NULL,
  p_destination_account TEXT DEFAULT NULL
)
RETURNS public.remittance_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_order public.remittance_orders%ROWTYPE;
  v_updated public.remittance_orders%ROWTYPE;
  v_new_origin TEXT;
  v_new_dest TEXT;
  v_owner_id UUID;
  v_owner_code TEXT;
  v_other_ledger_rows INTEGER;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden editar ordenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_amount_received_origin IS NULL OR p_amount_received_origin <= 0
     OR p_amount_to_deliver_dest IS NULL OR p_amount_to_deliver_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos de origen y destino deben ser mayores a 0.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de edicion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_order.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'La orden esta anulada y no puede editarse.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_bot_quote_value IS NOT NULL
     AND (p_bot_quote_value < 0 OR (v_order.bot_quote_mode = 'RATE' AND p_bot_quote_value <= 0)) THEN
    RAISE EXCEPTION 'El valor no puede ser negativo y una tasa debe ser mayor a 0.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_new_origin := COALESCE(NULLIF(UPPER(BTRIM(p_origin_account)), ''), v_order.origin_account);
  v_new_dest := COALESCE(NULLIF(UPPER(BTRIM(p_destination_account)), ''), v_order.destination_account);

  IF v_new_origin = v_new_dest THEN
    RAISE EXCEPTION 'La moneda origen y destino deben ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_new_origin <> v_order.origin_account OR v_new_dest <> v_order.destination_account THEN
    IF v_order.calculation_mode = 'INVERSE' AND v_new_dest <> 'VES' THEN
      RAISE EXCEPTION 'Una orden en modo INVERSE solo admite destino VES.'
        USING ERRCODE = 'check_violation';
    END IF;

    SELECT COUNT(*) INTO v_other_ledger_rows
    FROM public.cash_ledger cl
    WHERE cl.order_id = p_order_id
      AND cl.deleted_at IS NULL
      AND NOT (cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE');
    IF v_other_ledger_rows > 0 THEN
      RAISE EXCEPTION 'No se puede cambiar la moneda: la orden ya tiene % movimiento(s) de caja (pagos/cobros). Anule esos movimientos primero.', v_other_ledger_rows
        USING ERRCODE = 'check_violation';
    END IF;

    IF v_new_origin <> v_order.origin_account THEN
      PERFORM 1 FROM public.binance_accounts ba
      WHERE ba.code = v_new_origin AND ba.is_active AND ba.can_receive;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'La moneda origen (%) no existe o no esta habilitada para recibir.', v_new_origin
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF v_new_dest <> v_order.destination_account THEN
      PERFORM 1 FROM public.binance_accounts ba
      WHERE ba.code = v_new_dest AND ba.is_active AND ba.can_send;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'La moneda destino (%) no existe o no esta habilitada para enviar.', v_new_dest
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  v_owner_id := COALESCE(p_origin_owner_account_id, v_order.origin_owner_account_id);
  IF v_owner_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code
    FROM public.owner_accounts oa WHERE oa.id = v_owner_id;
    IF v_owner_code IS NULL THEN
      RAISE EXCEPTION 'Cuenta receptora no encontrada (id=%).', v_owner_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_owner_code <> v_new_origin
       AND NOT (v_owner_code = 'USD' AND v_new_origin LIKE 'USD-%') THEN
      RAISE EXCEPTION 'La cuenta receptora (moneda %) no coincide con la moneda origen (%). Seleccione una cuenta receptora compatible.', v_owner_code, v_new_origin
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  UPDATE public.remittance_orders
  SET
    origin_account = v_new_origin,
    destination_account = v_new_dest,
    origin_owner_account_id = v_owner_id,
    amount_received_origin = p_amount_received_origin,
    amount_to_deliver_dest = p_amount_to_deliver_dest,
    bot_quote_value = COALESCE(p_bot_quote_value, bot_quote_value),
    voucher_date = COALESCE(p_voucher_date, voucher_date),
    processed_date = COALESCE(p_processed_date, processed_date),
    notes = COALESCE(p_notes, notes)
  WHERE id = p_order_id
  RETURNING * INTO v_updated;

  UPDATE public.cash_ledger
  SET
    account_code = v_updated.origin_account,
    amount = v_updated.amount_received_origin,
    owner_account_id = v_updated.origin_owner_account_id,
    voucher_date = v_updated.voucher_date,
    processed_date = v_updated.processed_date,
    notes = COALESCE(v_updated.notes, notes)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE'
    AND deleted_at IS NULL;
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.update_remittance_order(
  UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT, TEXT, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_remittance_order(
  UUID, UUID, NUMERIC, NUMERIC, NUMERIC, DATE, DATE, TEXT, TEXT, TEXT, TEXT
) TO authenticated;

-- AnulaciÃ³n lÃ³gica de una orden registrada por error
CREATE OR REPLACE FUNCTION public.cancel_remittance_order(
  p_order_id UUID,
  p_reason TEXT
)
RETURNS public.remittance_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_order public.remittance_orders%ROWTYPE;
  v_updated public.remittance_orders%ROWTYPE;
  v_other_ledger_rows INTEGER;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden anular ordenes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de anulacion es obligatorio.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_order
  FROM public.remittance_orders
  WHERE id = p_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Orden no encontrada (id=%).', p_order_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_order.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'La orden ya esta anulada.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*) INTO v_other_ledger_rows
  FROM public.cash_ledger cl
  WHERE cl.order_id = p_order_id
    AND cl.deleted_at IS NULL
    AND NOT (cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE');
  IF v_other_ledger_rows > 0 THEN
    RAISE EXCEPTION 'No se puede anular: la orden ya tiene % movimiento(s) de caja (pagos/cobros). Anule esos movimientos primero.', v_other_ledger_rows
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  UPDATE public.cash_ledger
  SET deleted_at = NOW(), deleted_by = auth.uid(), deleted_reason = BTRIM(p_reason)
  WHERE order_id = p_order_id
    AND entry_type = 'INGRESO'
    AND category = 'ORDEN_CLIENTE'
    AND deleted_at IS NULL;

  UPDATE public.remittance_orders
  SET status = 'CANCELLED'
  WHERE id = p_order_id
  RETURNING * INTO v_updated;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_updated;
END;
$$;

REVOKE ALL ON FUNCTION public.cancel_remittance_order(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_remittance_order(UUID, TEXT) TO authenticated;

