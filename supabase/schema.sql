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
  ('USD-EFE', 'Dólares En Efectivo (USD-EFE)', 'MULTIPLY',    1.0000),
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

-- ===== MIGRACIÓN 15 (ver supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql) =====
-- Ver supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql para el detalle completo.
-- Este bloque sincroniza schema.sql con el Núcleo Multipago, Multisalida y Corrección Integral (NUMERIC(24,8)/(24,10)).

ALTER TABLE public.cutoffs
  ADD COLUMN IF NOT EXISTS snapshot_operating_expenses_usdt NUMERIC(24, 8);



-- ============================================================================
-- MIGRACIÃ“N 15: NÃºcleo Contable Multipago, Multisalida y CorrecciÃ³n Integral
-- Feature: 15-nucleo-multipago-multisalida-correccion-integral
-- Idempotente, 100% aditiva sobre datos histÃ³ricos, precisiÃ³n NUMERIC(24,8)/(24,10)
-- ============================================================================

-- ============================================================================
-- 1. RECONCILIACIÃ“N DE DRIFT PREVIO Y PREPARACIÃ“N DE VISTAS DEPENDIENTES
-- ============================================================================

-- 1.1 Incorporar moneda USD-EFE detectada en producciÃ³n
INSERT INTO public.binance_accounts (
  code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send
)
VALUES (
  'USD-EFE', 'DÃ³lares En Efectivo (USD-EFE)', 'MULTIPLY', 1.0000, TRUE, TRUE, TRUE
)
ON CONFLICT (code) DO NOTHING;

-- 1.2 Retirar borrado fÃ­sico de movimientos en cash_ledger
DROP FUNCTION IF EXISTS public.delete_cash_ledger_entry(UUID, TEXT);
DROP FUNCTION IF EXISTS public.delete_cash_ledger_entry(UUID);
DROP POLICY IF EXISTS "cash_ledger_delete_admin" ON public.cash_ledger;

-- 1.3 Eliminar sobrecarga ambigua de register_control_remittance (09 vs 14) y unificar firma
DROP FUNCTION IF EXISTS public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
);
DROP FUNCTION IF EXISTS public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT, UUID, NUMERIC
);

CREATE FUNCTION public.register_control_remittance(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_voucher_date DATE,
  p_origin_account TEXT,
  p_destination_account TEXT,
  p_origin_owner_account_id UUID,
  p_bot_quote_mode TEXT,
  p_bot_quote_value NUMERIC(24, 10),
  p_calculation_mode TEXT,
  p_amount_received_origin NUMERIC(24, 8),
  p_amount_to_deliver_dest NUMERIC(24, 8),
  p_notes TEXT
)
RETURNS TABLE (
  order_id UUID,
  amount_received_origin NUMERIC(24, 8),
  amount_to_deliver_dest NUMERIC(24, 8),
  calculation_mode TEXT,
  receivable_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_origin_ves_operation TEXT;
  v_owner_code TEXT;
  v_mode TEXT;
  v_amount_origin NUMERIC(24, 8);
  v_amount_dest NUMERIC(24, 8);
  v_order_id UUID;
  v_receivable_status TEXT;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Permiso denegado: solo admin u operador_control pueden registrar remesas Control.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_operation_date IS NULL OR p_cutoff_period IS NULL OR p_voucher_date IS NULL THEN
    RAISE EXCEPTION 'operation_date, cutoff_period y voucher_date son obligatorios.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_origin_account IS NULL OR p_destination_account IS NULL OR p_origin_account = p_destination_account THEN
    RAISE EXCEPTION 'Las cuentas origen y destino deben existir y ser distintas.'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT ba.ves_operation INTO v_origin_ves_operation
  FROM public.binance_accounts ba WHERE ba.code = p_origin_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_origin_account USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM 1 FROM public.binance_accounts ba WHERE ba.code = p_destination_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_destination_account USING ERRCODE = 'no_data_found';
  END IF;

  v_mode := UPPER(BTRIM(COALESCE(p_calculation_mode, '')));
  IF v_mode NOT IN ('NORMAL', 'INVERSE') THEN
    RAISE EXCEPTION 'calculation_mode debe ser NORMAL o INVERSE.' USING ERRCODE = 'check_violation';
  END IF;
  IF v_mode = 'INVERSE' AND p_destination_account <> 'VES' THEN
    RAISE EXCEPTION 'El modo INVERSE solo admite cuenta destino VES.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_origin_owner_account_id IS NOT NULL THEN
    SELECT oa.account_code INTO v_owner_code FROM public.owner_accounts oa WHERE oa.id = p_origin_owner_account_id;
    IF NOT FOUND OR v_owner_code <> p_origin_account THEN
      RAISE EXCEPTION 'Cuenta receptora invÃ¡lida o incompatible con %.', p_origin_account USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF v_mode = 'NORMAL' THEN
    v_amount_origin := p_amount_received_origin;
    IF p_bot_quote_mode = 'RATE' THEN
      IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
        v_amount_dest := ROUND(v_amount_origin / p_bot_quote_value, 8);
      ELSE
        v_amount_dest := ROUND(v_amount_origin * p_bot_quote_value, 8);
      END IF;
    ELSE
      v_amount_dest := p_amount_to_deliver_dest;
    END IF;
  ELSE
    v_amount_dest := p_amount_to_deliver_dest;
    IF p_destination_account = 'VES' AND v_origin_ves_operation = 'DIVIDE' THEN
      v_amount_origin := ROUND(v_amount_dest * p_bot_quote_value, 8);
    ELSE
      v_amount_origin := ROUND(v_amount_dest / p_bot_quote_value, 8);
    END IF;
  END IF;

  IF v_amount_origin IS NULL OR v_amount_origin <= 0 OR v_amount_dest IS NULL OR v_amount_dest <= 0 THEN
    RAISE EXCEPTION 'Los montos calculados deben ser mayores que cero.' USING ERRCODE = 'check_violation';
  END IF;

  v_receivable_status := CASE WHEN v_mode = 'INVERSE' THEN 'PENDING' ELSE 'NOT_APPLICABLE' END;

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
      COALESCE(p_notes, 'EnvÃ­o VES asociado a remesa inversa'), auth.uid()
    );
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

-- 1.4 Agregar snapshot_operating_expenses_usdt a cutoffs
ALTER TABLE public.cutoffs
  ADD COLUMN IF NOT EXISTS snapshot_operating_expenses_usdt NUMERIC(24, 8);

-- 1.5 Eliminar temporalmente vistas dependientes para ampliar NUMERIC(14,4) -> NUMERIC(24,8)/(24,10)
DROP VIEW IF EXISTS public.v_daily_net_profit CASCADE;
DROP VIEW IF EXISTS public.v_order_profitability CASCADE;
DROP VIEW IF EXISTS public.v_operation_profitability CASCADE;
DROP VIEW IF EXISTS public.v_disbursement_queue CASCADE;
DROP VIEW IF EXISTS public.v_payment_balances CASCADE;
DROP VIEW IF EXISTS public.v_owner_accounts_balance CASCADE;
DROP VIEW IF EXISTS public.v_daily_cash_closing CASCADE;
DROP VIEW IF EXISTS public.v_unassigned_account_summary CASCADE;
DROP VIEW IF EXISTS public.v_reporting_cutoffs CASCADE;
DROP VIEW IF EXISTS public.v_audit_logs_humanized CASCADE;

-- ============================================================================
-- 2. AMPLIACIÃ“N DE PRECISIÃ“N NUMÃ‰RICA (NUMERIC(24,8) / NUMERIC(24,10))
-- ============================================================================

ALTER TABLE public.binance_accounts
  ALTER COLUMN default_usdt_rate TYPE NUMERIC(24, 10);

ALTER TABLE public.daily_rates
  ALTER COLUMN usdt_rate TYPE NUMERIC(24, 10);

ALTER TABLE public.owner_accounts
  ALTER COLUMN opening_balance TYPE NUMERIC(24, 8);

ALTER TABLE public.remittance_orders
  ALTER COLUMN bot_quote_value TYPE NUMERIC(24, 10),
  ALTER COLUMN amount_received_origin TYPE NUMERIC(24, 8),
  ALTER COLUMN amount_to_deliver_dest TYPE NUMERIC(24, 8);

ALTER TABLE public.cash_ledger
  ALTER COLUMN amount TYPE NUMERIC(24, 8),
  ALTER COLUMN usdt_pair_amount TYPE NUMERIC(24, 8);

ALTER TABLE public.cutoffs
  ALTER COLUMN snapshot_volume_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_gross_profit_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_bank_fees_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_operating_expenses_usdt TYPE NUMERIC(24, 8),
  ALTER COLUMN snapshot_net_profit_usdt TYPE NUMERIC(24, 8);

-- ============================================================================
-- 3. NUEVAS TABLAS NORMALIZADAS DEL NÃšCLEO CONTABLE
-- ============================================================================

-- 3.1 Lotes inmutables de revisiÃ³n financiera
CREATE TABLE IF NOT EXISTS public.financial_revisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  revision_type TEXT NOT NULL CHECK (
    revision_type IN (
      'PAYMENT_CORRECTION',
      'DISBURSEMENT_CORRECTION',
      'EXECUTION_CORRECTION',
      'CASH_LEDGER_CORRECTION',
      'CASH_LEDGER_REVERSAL',
      'OPENING_BALANCE_CORRECTION',
      'CLOSED_CUTOFF_ADJUSTMENT'
    )
  ),
  entity_table TEXT NOT NULL,
  entity_id UUID NOT NULL,
  reason TEXT NOT NULL CHECK (LENGTH(BTRIM(reason)) > 0),
  before_snapshot JSONB NOT NULL DEFAULT '{}'::jsonb,
  after_snapshot JSONB NOT NULL DEFAULT '{}'::jsonb,
  balance_deltas JSONB NOT NULL DEFAULT '{}'::jsonb,
  actor_id UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_financial_revisions_entity
  ON public.financial_revisions (entity_table, entity_id, created_at DESC);

ALTER TABLE public.financial_revisions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "financial_revisions_select_admin_control" ON public.financial_revisions;
CREATE POLICY "financial_revisions_select_admin_control"
  ON public.financial_revisions FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

-- 3.2 Historial formal de apertura y ajuste de opening_balance
CREATE TABLE IF NOT EXISTS public.owner_account_opening_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_account_id UUID NOT NULL REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  previous_balance NUMERIC(24, 8) NOT NULL,
  new_balance NUMERIC(24, 8) NOT NULL,
  delta_amount NUMERIC(24, 8) NOT NULL,
  reason TEXT NOT NULL CHECK (LENGTH(BTRIM(reason)) > 0),
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  changed_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_owner_account_opening_history_account
  ON public.owner_account_opening_history (owner_account_id, created_at DESC);

ALTER TABLE public.owner_account_opening_history ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "owner_account_opening_history_select_admin_control" ON public.owner_account_opening_history;
CREATE POLICY "owner_account_opening_history_select_admin_control"
  ON public.owner_account_opening_history FOR SELECT
  TO authenticated
  USING (public.current_user_role() IN ('admin', 'operador_control'));

-- 3.3 Expediente comercial del cliente (1:N pagos, 1:N salidas)
CREATE TABLE IF NOT EXISTS public.client_operations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_code TEXT NOT NULL UNIQUE,
  operation_date DATE NOT NULL DEFAULT CURRENT_DATE,
  cutoff_period DATE NOT NULL DEFAULT DATE_TRUNC('month', CURRENT_DATE)::DATE,
  cutoff_id UUID REFERENCES public.cutoffs(id) ON DELETE RESTRICT,
  client_name TEXT,
  notes TEXT,
  status TEXT NOT NULL DEFAULT 'OPEN'
    CHECK (status IN ('OPEN', 'PARTIAL', 'COMPLETED', 'CANCELLED')),
  reconciliation_status TEXT NOT NULL DEFAULT 'OK'
    CHECK (reconciliation_status IN ('OK', 'PENDING_RECONCILIATION')),
  reconciliation_notes TEXT,
  legacy_order_id UUID UNIQUE REFERENCES public.remittance_orders(id) ON DELETE RESTRICT,
  idempotency_key TEXT UNIQUE,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_client_operations_date_status
  ON public.client_operations (operation_date DESC, status);

ALTER TABLE public.client_operations ENABLE ROW LEVEL SECURITY;

-- 3.4 Pagos recibidos del cliente (1..N por operaciÃ³n)
CREATE TABLE IF NOT EXISTS public.operation_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id UUID NOT NULL REFERENCES public.client_operations(id) ON DELETE RESTRICT,
  currency_code TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  amount_received NUMERIC(24, 8) NOT NULL CHECK (amount_received > 0),
  payment_date DATE NOT NULL DEFAULT CURRENT_DATE,
  voucher_date DATE NOT NULL DEFAULT CURRENT_DATE,
  accounting_usdt_rate NUMERIC(24, 10) NOT NULL CHECK (accounting_usdt_rate > 0),
  usdt_equivalent NUMERIC(24, 8) NOT NULL CHECK (usdt_equivalent > 0),
  rate_source TEXT NOT NULL DEFAULT 'FROZEN_EFFECTIVE',
  verification_status TEXT NOT NULL DEFAULT 'PENDING_VERIFICATION'
    CHECK (verification_status IN ('PENDING_VERIFICATION', 'CONFIRMED', 'CREDIT_RECEIVABLE')),
  verified_by UUID REFERENCES public.profiles(id),
  verified_at TIMESTAMPTZ,
  voucher_reference TEXT,
  notes TEXT,
  idempotency_key TEXT UNIQUE,
  cash_ledger_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVERSED')),
  reverses_payment_id UUID REFERENCES public.operation_payments(id) ON DELETE RESTRICT,
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_operation_payments_operation
  ON public.operation_payments (operation_id, status);
CREATE INDEX IF NOT EXISTS idx_operation_payments_verification
  ON public.operation_payments (verification_status, status);

ALTER TABLE public.operation_payments ENABLE ROW LEVEL SECURITY;

-- 3.5 Salidas solicitadas (1..N por operaciÃ³n, cualquier paÃ­s/moneda)
CREATE TABLE IF NOT EXISTS public.operation_disbursements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id UUID NOT NULL REFERENCES public.client_operations(id) ON DELETE RESTRICT,
  dest_country TEXT NOT NULL DEFAULT 'General',
  dest_currency TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  delivery_method TEXT NOT NULL DEFAULT 'TRANSFERENCIA',
  beneficiary_info JSONB NOT NULL DEFAULT '{}'::jsonb,
  requested_amount_dest NUMERIC(24, 8) NOT NULL CHECK (requested_amount_dest > 0),
  commercial_quote_mode TEXT NOT NULL DEFAULT 'RATE'
    CHECK (commercial_quote_mode IN ('RATE', 'DIVIDE', 'MULTIPLY', 'FIXED_FEE', 'PERCENTAGE', 'DIRECT_AMOUNT')),
  commercial_rate NUMERIC(24, 10) NOT NULL DEFAULT 1 CHECK (commercial_rate >= 0),
  commercial_usdt_rate NUMERIC(24, 10) NOT NULL DEFAULT 1 CHECK (commercial_usdt_rate > 0),
  commercial_usdt_value NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (commercial_usdt_value >= 0),
  delivery_fee_amount NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (delivery_fee_amount >= 0),
  delivery_fee_currency TEXT REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  status TEXT NOT NULL DEFAULT 'PENDING'
    CHECK (status IN ('PENDING', 'PARTIAL', 'COMPLETED', 'CANCELLED')),
  requested_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMPTZ,
  notes TEXT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_operation_disbursements_operation_status
  ON public.operation_disbursements (operation_id, status);
CREATE INDEX IF NOT EXISTS idx_operation_disbursements_currency_status
  ON public.operation_disbursements (dest_currency, status);

ALTER TABLE public.operation_disbursements ENABLE ROW LEVEL SECURITY;

-- 3.6 Asignaciones M:N entre operation_payments y operation_disbursements
CREATE TABLE IF NOT EXISTS public.payment_allocations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_id UUID NOT NULL REFERENCES public.operation_payments(id) ON DELETE RESTRICT,
  disbursement_id UUID NOT NULL REFERENCES public.operation_disbursements(id) ON DELETE RESTRICT,
  allocated_amount_payment_currency NUMERIC(24, 8) NOT NULL CHECK (allocated_amount_payment_currency > 0),
  frozen_accounting_rate NUMERIC(24, 10) NOT NULL CHECK (frozen_accounting_rate > 0),
  allocated_usdt_equivalent NUMERIC(24, 8) NOT NULL CHECK (allocated_usdt_equivalent > 0),
  status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVERSED')),
  reverses_allocation_id UUID REFERENCES public.payment_allocations(id) ON DELETE RESTRICT,
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  created_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_payment_allocations_payment
  ON public.payment_allocations (payment_id, status);
CREATE INDEX IF NOT EXISTS idx_payment_allocations_disbursement
  ON public.payment_allocations (disbursement_id, status);

ALTER TABLE public.payment_allocations ENABLE ROW LEVEL SECURITY;

-- 3.7 Ejecuciones fÃ­sicas de tesorerÃ­a (soporta USDT -> COP/VES/...)
CREATE TABLE IF NOT EXISTS public.disbursement_executions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  disbursement_id UUID NOT NULL REFERENCES public.operation_disbursements(id) ON DELETE RESTRICT,
  paid_from_currency TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  paid_from_owner_account_id UUID REFERENCES public.owner_accounts(id) ON DELETE RESTRICT,
  debited_amount NUMERIC(24, 8) NOT NULL CHECK (debited_amount > 0),
  delivered_currency TEXT NOT NULL REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  delivered_amount NUMERIC(24, 8) NOT NULL CHECK (delivered_amount > 0),
  effective_rate NUMERIC(24, 10) NOT NULL CHECK (effective_rate > 0),
  debited_usdt_equivalent NUMERIC(24, 8) NOT NULL CHECK (debited_usdt_equivalent > 0),
  fee_amount NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (fee_amount >= 0),
  fee_currency TEXT REFERENCES public.binance_accounts(code) ON UPDATE CASCADE,
  fee_usdt_equivalent NUMERIC(24, 8) NOT NULL DEFAULT 0 CHECK (fee_usdt_equivalent >= 0),
  execution_date DATE NOT NULL DEFAULT CURRENT_DATE,
  bank_or_blockchain_ref TEXT,
  cash_ledger_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  fee_ledger_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  idempotency_key TEXT UNIQUE,
  status TEXT NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'REVERSED')),
  reverses_execution_id UUID REFERENCES public.disbursement_executions(id) ON DELETE RESTRICT,
  revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  override_unverified BOOLEAN NOT NULL DEFAULT FALSE,
  override_reason TEXT,
  allow_overdraft BOOLEAN NOT NULL DEFAULT FALSE,
  overdraft_reason TEXT,
  executed_by UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_disbursement_executions_disbursement
  ON public.disbursement_executions (disbursement_id, status);

ALTER TABLE public.disbursement_executions ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- 4. EVOLUCIÃ“N DE cash_ledger A LEDGER APPEND-ONLY CON TASAS CONGELADAS
-- ============================================================================

ALTER TABLE public.cash_ledger
  ADD COLUMN IF NOT EXISTS frozen_usdt_rate NUMERIC(24, 10),
  ADD COLUMN IF NOT EXISTS frozen_usdt_amount NUMERIC(24, 8),
  ADD COLUMN IF NOT EXISTS entry_status TEXT NOT NULL DEFAULT 'ACTIVE',
  ADD COLUMN IF NOT EXISTS reverses_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS replaced_by_entry_id UUID REFERENCES public.cash_ledger(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS revision_id UUID REFERENCES public.financial_revisions(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS employee_name TEXT,
  ADD COLUMN IF NOT EXISTS idempotency_key TEXT,
  ADD COLUMN IF NOT EXISTS operation_id UUID REFERENCES public.client_operations(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS payment_id UUID REFERENCES public.operation_payments(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS execution_id UUID REFERENCES public.disbursement_executions(id) ON DELETE RESTRICT;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.cash_ledger'::regclass AND conname = 'chk_cash_ledger_entry_status'
  ) THEN
    ALTER TABLE public.cash_ledger
      ADD CONSTRAINT chk_cash_ledger_entry_status
      CHECK (entry_status IN ('ACTIVE', 'REVERSED', 'REVERSAL_ENTRY'));
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS idx_cash_ledger_idempotency_key
  ON public.cash_ledger (idempotency_key)
  WHERE idempotency_key IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_cash_ledger_entry_status
  ON public.cash_ledger (entry_status, operation_date);

-- Actualizar constraints de direcciÃ³n en cash_ledger para permitir REVERSAL_ENTRY y execution_id
ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_bank_fee_egreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_payout_egreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_salidas_egreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_entrada_jefe_ingreso,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_bs_outflow;

ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_bank_fee_egreso
    CHECK (entry_status = 'REVERSAL_ENTRY' OR category <> 'GASTO_BANCARIO' OR entry_type = 'EGRESO'),
  ADD CONSTRAINT chk_cash_ledger_payout_egreso
    CHECK (
      entry_status = 'REVERSAL_ENTRY'
      OR category NOT IN ('PAGO_VES', 'PAGO_PAIS')
      OR (entry_type = 'EGRESO' AND (order_id IS NOT NULL OR execution_id IS NOT NULL))
    ),
  ADD CONSTRAINT chk_cash_ledger_salidas_egreso
    CHECK (entry_status = 'REVERSAL_ENTRY' OR category NOT IN ('SALIDA_JEFE', 'SALIDA_CONTROL') OR entry_type = 'EGRESO'),
  ADD CONSTRAINT chk_cash_ledger_entrada_jefe_ingreso
    CHECK (entry_status = 'REVERSAL_ENTRY' OR category <> 'ENTRADA_JEFE' OR entry_type = 'INGRESO'),
  ADD CONSTRAINT chk_cash_ledger_bs_outflow
    CHECK (
      entry_status = 'REVERSAL_ENTRY'
      OR category NOT IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO')
      OR (entry_type = 'EGRESO' AND NULLIF(BTRIM(notes), '') IS NOT NULL)
    );

-- Corregir get_effective_usdt_rate para filtrar deleted_at IS NULL y entry_status = 'ACTIVE'
CREATE OR REPLACE FUNCTION public.get_effective_usdt_rate(
  p_account_code TEXT,
  p_date DATE DEFAULT CURRENT_DATE
)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_p2p_rate NUMERIC(24, 10);
  v_daily_rate NUMERIC(24, 10);
  v_default_rate NUMERIC(24, 10);
BEGIN
  IF p_account_code = 'USDT' THEN
    RETURN 1.0000000000;
  END IF;

  SELECT
    CASE
      WHEN COALESCE(SUM(cl.usdt_pair_amount), 0) > 0
      THEN ROUND(SUM(cl.amount) / SUM(cl.usdt_pair_amount), 10)
      ELSE NULL
    END
  INTO v_p2p_rate
  FROM public.cash_ledger cl
  WHERE cl.account_code = p_account_code
    AND cl.operation_date = p_date
    AND cl.category = 'P2P_USDT'
    AND cl.usdt_pair_amount > 0
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE';

  IF v_p2p_rate IS NOT NULL AND v_p2p_rate > 0 THEN
    RETURN v_p2p_rate;
  END IF;

  SELECT dr.usdt_rate
  INTO v_daily_rate
  FROM public.daily_rates dr
  WHERE dr.account_code = p_account_code
    AND dr.rate_date <= p_date
  ORDER BY dr.rate_date DESC
  LIMIT 1;

  IF v_daily_rate IS NOT NULL AND v_daily_rate > 0 THEN
    RETURN v_daily_rate;
  END IF;

  SELECT ba.default_usdt_rate
  INTO v_default_rate
  FROM public.binance_accounts ba
  WHERE ba.code = p_account_code;

  IF v_default_rate IS NULL OR v_default_rate <= 0 THEN
    RAISE EXCEPTION 'No existe tasa USDT configurada para la moneda %.', p_account_code
      USING ERRCODE = 'no_data_found';
  END IF;

  RETURN v_default_rate;
END;
$$;

-- Trigger BEFORE INSERT en cash_ledger: congela frozen_usdt_rate y frozen_usdt_amount al nacer
CREATE OR REPLACE FUNCTION public.fn_cash_ledger_freeze_rate()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rate NUMERIC(24, 10);
BEGIN
  IF NEW.frozen_usdt_rate IS NULL OR NEW.frozen_usdt_rate <= 0 THEN
    v_rate := public.get_effective_usdt_rate(
      NEW.account_code,
      COALESCE(NEW.processed_date, NEW.operation_date, CURRENT_DATE)
    );
    NEW.frozen_usdt_rate := v_rate;
  END IF;

  IF NEW.frozen_usdt_amount IS NULL OR NEW.frozen_usdt_amount <= 0 THEN
    NEW.frozen_usdt_amount := ROUND(NEW.amount / NEW.frozen_usdt_rate, 8);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cash_ledger_freeze_rate ON public.cash_ledger;
CREATE TRIGGER trg_cash_ledger_freeze_rate
  BEFORE INSERT ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_cash_ledger_freeze_rate();

-- Trigger BEFORE DELETE en cash_ledger: prohibiciÃ³n absoluta de borrado fÃ­sico
CREATE OR REPLACE FUNCTION public.fn_block_cash_ledger_physical_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'Borrado fÃ­sico prohibido en cash_ledger. Utilice reversiÃ³n contable inmutable (CU-012).'
    USING ERRCODE = 'insufficient_privilege';
END;
$$;

DROP TRIGGER IF EXISTS trg_block_cash_ledger_physical_delete ON public.cash_ledger;
CREATE TRIGGER trg_block_cash_ledger_physical_delete
  BEFORE DELETE ON public.cash_ledger
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_block_cash_ledger_physical_delete();

-- Trigger en owner_accounts: bloquear ediciÃ³n directa de opening_balance / account_code fuera de RPC
CREATE OR REPLACE FUNCTION public.fn_protect_owner_accounts_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_allow_opening TEXT := COALESCE(current_setting('app.allow_opening_balance_rpc', true), '');
  v_has_movements BOOLEAN;
BEGIN
  IF NEW.opening_balance IS DISTINCT FROM OLD.opening_balance AND v_allow_opening <> 'true' THEN
    RAISE EXCEPTION 'ModificaciÃ³n directa de opening_balance prohibida. Use correct_owner_account_opening_balance().'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF NEW.account_code IS DISTINCT FROM OLD.account_code THEN
    SELECT EXISTS (
      SELECT 1 FROM public.cash_ledger cl
      WHERE cl.owner_account_id = OLD.id
    ) INTO v_has_movements;

    IF v_has_movements THEN
      RAISE EXCEPTION 'No se puede cambiar la moneda de una cuenta que ya tiene movimientos en cash_ledger (CU-018).'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_owner_accounts_mutation ON public.owner_accounts;
CREATE TRIGGER trg_protect_owner_accounts_mutation
  BEFORE UPDATE ON public.owner_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_protect_owner_accounts_mutation();

-- Triggers de auditorÃ­a automÃ¡tica en todas las nuevas tablas
DROP TRIGGER IF EXISTS trg_audit_client_operations ON public.client_operations;
CREATE TRIGGER trg_audit_client_operations
  AFTER INSERT OR UPDATE OR DELETE ON public.client_operations
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_operation_payments ON public.operation_payments;
CREATE TRIGGER trg_audit_operation_payments
  AFTER INSERT OR UPDATE OR DELETE ON public.operation_payments
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_operation_disbursements ON public.operation_disbursements;
CREATE TRIGGER trg_audit_operation_disbursements
  AFTER INSERT OR UPDATE OR DELETE ON public.operation_disbursements
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_payment_allocations ON public.payment_allocations;
CREATE TRIGGER trg_audit_payment_allocations
  AFTER INSERT OR UPDATE OR DELETE ON public.payment_allocations
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_disbursement_executions ON public.disbursement_executions;
CREATE TRIGGER trg_audit_disbursement_executions
  AFTER INSERT OR UPDATE OR DELETE ON public.disbursement_executions
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_financial_revisions ON public.financial_revisions;
CREATE TRIGGER trg_audit_financial_revisions
  AFTER INSERT OR UPDATE OR DELETE ON public.financial_revisions
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

DROP TRIGGER IF EXISTS trg_audit_owner_account_opening_history ON public.owner_account_opening_history;
CREATE TRIGGER trg_audit_owner_account_opening_history
  AFTER INSERT OR UPDATE OR DELETE ON public.owner_account_opening_history
  FOR EACH ROW EXECUTE FUNCTION public.fn_audit_log_changes();

-- ============================================================================
-- 5. POLÃTICAS RLS EN NUEVAS TABLAS
-- ============================================================================

DROP POLICY IF EXISTS "client_operations_select_by_role" ON public.client_operations;
CREATE POLICY "client_operations_select_by_role"
  ON public.client_operations FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (
      public.current_user_role() = 'operador_bs'
      AND EXISTS (
        SELECT 1 FROM public.operation_disbursements od
        WHERE od.operation_id = client_operations.id
          AND od.dest_currency = 'VES'
      )
    )
  );

DROP POLICY IF EXISTS "operation_payments_select_by_role" ON public.operation_payments;
CREATE POLICY "operation_payments_select_by_role"
  ON public.operation_payments FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (
      public.current_user_role() = 'operador_bs'
      AND EXISTS (
        SELECT 1 FROM public.operation_disbursements od
        WHERE od.operation_id = operation_payments.operation_id
          AND od.dest_currency = 'VES'
      )
    )
  );

DROP POLICY IF EXISTS "operation_disbursements_select_by_role" ON public.operation_disbursements;
CREATE POLICY "operation_disbursements_select_by_role"
  ON public.operation_disbursements FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (public.current_user_role() = 'operador_bs' AND dest_currency = 'VES')
  );

DROP POLICY IF EXISTS "payment_allocations_select_by_role" ON public.payment_allocations;
CREATE POLICY "payment_allocations_select_by_role"
  ON public.payment_allocations FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (
      public.current_user_role() = 'operador_bs'
      AND EXISTS (
        SELECT 1 FROM public.operation_disbursements od
        WHERE od.id = payment_allocations.disbursement_id
          AND od.dest_currency = 'VES'
      )
    )
  );

DROP POLICY IF EXISTS "disbursement_executions_select_by_role" ON public.disbursement_executions;
CREATE POLICY "disbursement_executions_select_by_role"
  ON public.disbursement_executions FOR SELECT
  TO authenticated
  USING (
    public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
    OR (public.current_user_role() = 'operador_bs' AND delivered_currency = 'VES')
  );

-- ============================================================================
-- 6. FUNCIONES AUXILIARES DE CÃLCULO, SALDO Y ESTADO
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_get_owner_account_balance_locked(p_owner_account_id UUID)
RETURNS NUMERIC(24, 8)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_opening NUMERIC(24, 8);
  v_net_ledger NUMERIC(24, 8);
BEGIN
  SELECT oa.opening_balance INTO v_opening
  FROM public.owner_accounts oa
  WHERE oa.id = p_owner_account_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta con dueÃ±o % no encontrada.', p_owner_account_id
      USING ERRCODE = 'no_data_found';
  END IF;

  SELECT COALESCE(SUM(
    CASE
      WHEN cl.entry_type = 'INGRESO' THEN cl.amount
      WHEN cl.entry_type = 'EGRESO' THEN -cl.amount
      ELSE 0
    END
  ), 0)
  INTO v_net_ledger
  FROM public.cash_ledger cl
  WHERE cl.owner_account_id = p_owner_account_id
    AND cl.deleted_at IS NULL;

  RETURN ROUND(v_opening + v_net_ledger, 8);
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_recompute_disbursement_and_operation_status(
  p_disbursement_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_op_id UUID;
  v_requested NUMERIC(24, 8);
  v_delivered NUMERIC(24, 8);
  v_current_status TEXT;
  v_total_disb INTEGER;
  v_completed_disb INTEGER;
  v_partial_disb INTEGER;
BEGIN
  SELECT operation_id, requested_amount_dest, status
  INTO v_op_id, v_requested, v_current_status
  FROM public.operation_disbursements
  WHERE id = p_disbursement_id
  FOR UPDATE;

  IF NOT FOUND OR v_current_status = 'CANCELLED' THEN
    RETURN;
  END IF;

  SELECT COALESCE(SUM(de.delivered_amount), 0)
  INTO v_delivered
  FROM public.disbursement_executions de
  WHERE de.disbursement_id = p_disbursement_id
    AND de.status = 'ACTIVE';

  UPDATE public.operation_disbursements
  SET
    status = CASE
      WHEN v_delivered >= v_requested THEN 'COMPLETED'
      WHEN v_delivered > 0 THEN 'PARTIAL'
      ELSE 'PENDING'
    END,
    completed_at = CASE
      WHEN v_delivered >= v_requested THEN COALESCE(completed_at, NOW())
      ELSE NULL
    END
  WHERE id = p_disbursement_id;

  SELECT
    COUNT(*) FILTER (WHERE status <> 'CANCELLED'),
    COUNT(*) FILTER (WHERE status = 'COMPLETED'),
    COUNT(*) FILTER (WHERE status = 'PARTIAL')
  INTO v_total_disb, v_completed_disb, v_partial_disb
  FROM public.operation_disbursements
  WHERE operation_id = v_op_id;

  UPDATE public.client_operations
  SET
    status = CASE
      WHEN v_total_disb > 0 AND v_completed_disb = v_total_disb THEN 'COMPLETED'
      WHEN v_completed_disb > 0 OR v_partial_disb > 0 THEN 'PARTIAL'
      ELSE 'OPEN'
    END,
    updated_at = NOW()
  WHERE id = v_op_id
    AND status <> 'CANCELLED';
END;
$$;

-- ============================================================================
-- 7. MOTOR DE RPCs TRANSACCIONALES DEL NUEVO NÃšCLEO
-- ============================================================================

-- 7.1 Crear operaciÃ³n multipago / multisalida atÃ³mica
CREATE OR REPLACE FUNCTION public.create_client_operation(
  p_operation_date DATE,
  p_client_name TEXT,
  p_notes TEXT,
  p_payments JSONB,
  p_disbursements JSONB,
  p_allocations JSONB DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing_op_id UUID;
  v_op_id UUID;
  v_op_code TEXT;
  v_cutoff_period DATE;
  v_pay JSONB;
  v_disb JSONB;
  v_alloc JSONB;
  v_pay_ids UUID[] := ARRAY[]::UUID[];
  v_disb_ids UUID[] := ARRAY[]::UUID[];
  v_pay_id UUID;
  v_disb_id UUID;
  v_ledger_id UUID;
  v_rate NUMERIC(24, 10);
  v_usdt_eq NUMERIC(24, 8);
  v_amount NUMERIC(24, 8);
  v_currency TEXT;
  v_owner_id UUID;
  v_owner_code TEXT;
  v_verif_status TEXT;
  v_dest_currency TEXT;
  v_req_amount NUMERIC(24, 8);
  v_comm_mode TEXT;
  v_comm_rate NUMERIC(24, 10);
  v_comm_usdt_rate NUMERIC(24, 10);
  v_comm_usdt_val NUMERIC(24, 8);
  v_pay_idx INTEGER;
  v_disb_idx INTEGER;
  v_alloc_amt NUMERIC(24, 8);
  v_total_pay_usdt NUMERIC(24, 8) := 0;
  v_total_disb_usdt NUMERIC(24, 8) := 0;
  v_share_amt NUMERIC(24, 8);
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para crear operaciones.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT id INTO v_existing_op_id
    FROM public.client_operations
    WHERE idempotency_key = p_idempotency_key;

    IF v_existing_op_id IS NOT NULL THEN
      RETURN jsonb_build_object(
        'operation_id', v_existing_op_id,
        'idempotent_replay', TRUE
      );
    END IF;
  END IF;

  IF p_payments IS NULL OR jsonb_array_length(p_payments) = 0 THEN
    RAISE EXCEPTION 'Debe registrar al menos un pago recibido.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_disbursements IS NULL OR jsonb_array_length(p_disbursements) = 0 THEN
    RAISE EXCEPTION 'Debe registrar al menos una salida solicitada.'
      USING ERRCODE = 'check_violation';
  END IF;

  v_cutoff_period := DATE_TRUNC('month', COALESCE(p_operation_date, CURRENT_DATE))::DATE;
  v_op_code := 'OP-' || TO_CHAR(COALESCE(p_operation_date, CURRENT_DATE), 'YYYYMMDD') || '-' || UPPER(SUBSTRING(gen_random_uuid()::TEXT, 1, 6));

  INSERT INTO public.client_operations (
    operation_code, operation_date, cutoff_period, client_name, notes, idempotency_key, created_by
  ) VALUES (
    v_op_code, COALESCE(p_operation_date, CURRENT_DATE), v_cutoff_period,
    NULLIF(BTRIM(p_client_name), ''), NULLIF(BTRIM(p_notes), ''), p_idempotency_key, auth.uid()
  )
  RETURNING id INTO v_op_id;

  -- Insertar pagos
  FOR v_pay IN SELECT * FROM jsonb_array_elements(p_payments)
  LOOP
    v_currency := UPPER(BTRIM(v_pay->>'currency_code'));
    v_amount := (v_pay->>'amount_received')::NUMERIC(24, 8);
    v_owner_id := NULLIF(BTRIM(v_pay->>'owner_account_id'), '')::UUID;

    IF v_amount IS NULL OR v_amount <= 0 THEN
      RAISE EXCEPTION 'Monto recibido debe ser mayor que cero.' USING ERRCODE = 'check_violation';
    END IF;

    IF v_owner_id IS NOT NULL THEN
      SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = v_owner_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Cuenta receptora % no existe.', v_owner_id USING ERRCODE = 'no_data_found';
      END IF;
      IF v_owner_code <> v_currency THEN
        RAISE EXCEPTION 'La cuenta receptora pertenece a % y no coincide con %.', v_owner_code, v_currency
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

    v_rate := COALESCE(
      NULLIF((v_pay->>'accounting_usdt_rate')::NUMERIC(24, 10), 0),
      public.get_effective_usdt_rate(v_currency, COALESCE((v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE))
    );
    v_usdt_eq := ROUND(v_amount / v_rate, 8);

    v_verif_status := CASE
      WHEN COALESCE((v_pay->>'is_credit_receivable')::BOOLEAN, FALSE) THEN 'CREDIT_RECEIVABLE'
      WHEN COALESCE(v_pay->>'verification_status', '') IN ('CONFIRMED', 'PENDING_VERIFICATION', 'CREDIT_RECEIVABLE')
        AND v_role IN ('admin', 'operador_control') THEN v_pay->>'verification_status'
      ELSE 'PENDING_VERIFICATION'
    END;

    INSERT INTO public.operation_payments (
      operation_id, currency_code, owner_account_id, amount_received,
      payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
      rate_source, verification_status,
      verified_by, verified_at,
      voucher_reference, notes, created_by
    ) VALUES (
      v_op_id, v_currency, v_owner_id, v_amount,
      COALESCE((v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE),
      COALESCE((v_pay->>'voucher_date')::DATE, (v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE),
      v_rate, v_usdt_eq,
      'FROZEN_EFFECTIVE', v_verif_status,
      CASE WHEN v_verif_status = 'CONFIRMED' THEN auth.uid() ELSE NULL END,
      CASE WHEN v_verif_status = 'CONFIRMED' THEN NOW() ELSE NULL END,
      NULLIF(BTRIM(v_pay->>'voucher_reference'), ''),
      NULLIF(BTRIM(v_pay->>'notes'), ''),
      auth.uid()
    )
    RETURNING id INTO v_pay_id;

    -- Asiento en cash_ledger solo si no es CREDIT_RECEIVABLE
    IF v_verif_status <> 'CREDIT_RECEIVABLE' THEN
      INSERT INTO public.cash_ledger (
        operation_date, cutoff_period, voucher_date, processed_date,
        entered_at, entered_by, account_code, owner_account_id,
        entry_type, category, amount, notes, created_by,
        frozen_usdt_rate, frozen_usdt_amount, entry_status,
        operation_id, payment_id
      ) VALUES (
        COALESCE((v_pay->>'payment_date')::DATE, p_operation_date, CURRENT_DATE),
        v_cutoff_period,
        COALESCE((v_pay->>'voucher_date')::DATE, p_operation_date, CURRENT_DATE),
        CURRENT_DATE,
        NOW(), auth.uid(), v_currency, v_owner_id,
        'INGRESO', 'ORDEN_CLIENTE', v_amount,
        COALESCE(NULLIF(BTRIM(v_pay->>'voucher_reference'), ''), v_op_code),
        auth.uid(), v_rate, v_usdt_eq, 'ACTIVE',
        v_op_id, v_pay_id
      )
      RETURNING id INTO v_ledger_id;

      UPDATE public.operation_payments
      SET cash_ledger_entry_id = v_ledger_id
      WHERE id = v_pay_id;
    END IF;

    v_pay_ids := array_append(v_pay_ids, v_pay_id);
    v_total_pay_usdt := v_total_pay_usdt + v_usdt_eq;
  END LOOP;

  -- Insertar salidas
  FOR v_disb IN SELECT * FROM jsonb_array_elements(p_disbursements)
  LOOP
    v_dest_currency := UPPER(BTRIM(v_disb->>'dest_currency'));
    v_req_amount := (v_disb->>'requested_amount_dest')::NUMERIC(24, 8);
    v_comm_mode := COALESCE(NULLIF(BTRIM(v_disb->>'commercial_quote_mode'), ''), 'DIRECT_AMOUNT');
    v_comm_rate := COALESCE((v_disb->>'commercial_rate')::NUMERIC(24, 10), 1);

    IF v_req_amount IS NULL OR v_req_amount <= 0 THEN
      RAISE EXCEPTION 'El monto solicitado de salida debe ser mayor que cero.' USING ERRCODE = 'check_violation';
    END IF;

    v_comm_usdt_rate := public.get_effective_usdt_rate(v_dest_currency, COALESCE(p_operation_date, CURRENT_DATE));
    v_comm_usdt_val := ROUND(v_req_amount / v_comm_usdt_rate, 8);

    INSERT INTO public.operation_disbursements (
      operation_id, dest_country, dest_currency, delivery_method,
      beneficiary_info, requested_amount_dest, commercial_quote_mode,
      commercial_rate, commercial_usdt_rate, commercial_usdt_value,
      delivery_fee_amount, delivery_fee_currency, notes, created_by
    ) VALUES (
      v_op_id,
      COALESCE(NULLIF(BTRIM(v_disb->>'dest_country'), ''), v_dest_currency),
      v_dest_currency,
      COALESCE(NULLIF(BTRIM(v_disb->>'delivery_method'), ''), 'TRANSFERENCIA'),
      COALESCE(v_disb->'beneficiary_info', '{}'::jsonb),
      v_req_amount, v_comm_mode, v_comm_rate, v_comm_usdt_rate, v_comm_usdt_val,
      COALESCE((v_disb->>'delivery_fee_amount')::NUMERIC(24, 8), 0),
      NULLIF(BTRIM(v_disb->>'delivery_fee_currency'), ''),
      NULLIF(BTRIM(v_disb->>'notes'), ''),
      auth.uid()
    )
    RETURNING id INTO v_disb_id;

    v_disb_ids := array_append(v_disb_ids, v_disb_id);
    v_total_disb_usdt := v_total_disb_usdt + v_comm_usdt_val;
  END LOOP;

  -- Asignaciones explÃ­citas o automÃ¡ticas cuando hay 1 pago
  IF p_allocations IS NOT NULL AND jsonb_array_length(p_allocations) > 0 THEN
    FOR v_alloc IN SELECT * FROM jsonb_array_elements(p_allocations)
    LOOP
      v_pay_idx := COALESCE((v_alloc->>'payment_index')::INTEGER, 0) + 1;
      v_disb_idx := COALESCE((v_alloc->>'disbursement_index')::INTEGER, 0) + 1;
      v_alloc_amt := (v_alloc->>'allocated_amount_payment_currency')::NUMERIC(24, 8);

      IF v_pay_idx < 1 OR v_pay_idx > array_length(v_pay_ids, 1)
         OR v_disb_idx < 1 OR v_disb_idx > array_length(v_disb_ids, 1) THEN
        RAISE EXCEPTION 'Ãndice de asignaciÃ³n invÃ¡lido.' USING ERRCODE = 'check_violation';
      END IF;

      PERFORM public.allocate_payment_to_disbursement(
        v_pay_ids[v_pay_idx],
        v_disb_ids[v_disb_idx],
        v_alloc_amt
      );
    END LOOP;
  ELSIF array_length(v_pay_ids, 1) = 1 THEN
    -- Caso simple: 1 pago financia automÃ¡ticamente todas las salidas proporcionalmente o el 100% si es 1 salida
    SELECT amount_received INTO v_amount FROM public.operation_payments WHERE id = v_pay_ids[1];
    IF array_length(v_disb_ids, 1) = 1 THEN
      PERFORM public.allocate_payment_to_disbursement(v_pay_ids[1], v_disb_ids[1], v_amount);
    ELSE
      DECLARE
        v_remaining NUMERIC(24, 8) := v_amount;
        v_i INTEGER;
      BEGIN
        FOR v_i IN 1 .. array_length(v_disb_ids, 1)
        LOOP
          IF v_i = array_length(v_disb_ids, 1) THEN
            v_share_amt := v_remaining;
          ELSE
            SELECT commercial_usdt_value INTO v_comm_usdt_val FROM public.operation_disbursements WHERE id = v_disb_ids[v_i];
            v_share_amt := CASE
              WHEN v_total_disb_usdt > 0 THEN ROUND(v_amount * (v_comm_usdt_val / v_total_disb_usdt), 8)
              ELSE ROUND(v_amount / array_length(v_disb_ids, 1), 8)
            END;
            v_share_amt := LEAST(v_share_amt, v_remaining);
          END IF;
          IF v_share_amt > 0 THEN
            PERFORM public.allocate_payment_to_disbursement(v_pay_ids[1], v_disb_ids[v_i], v_share_amt);
            v_remaining := v_remaining - v_share_amt;
          END IF;
        END LOOP;
      END;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'operation_id', v_op_id,
    'operation_code', v_op_code,
    'payment_ids', to_jsonb(v_pay_ids),
    'disbursement_ids', to_jsonb(v_disb_ids),
    'idempotent_replay', FALSE
  );
END;
$$;

-- 7.2 Agregar un pago adicional a una operaciÃ³n existente
CREATE OR REPLACE FUNCTION public.add_operation_payment(
  p_operation_id UUID,
  p_currency_code TEXT,
  p_owner_account_id UUID,
  p_amount_received NUMERIC(24, 8),
  p_payment_date DATE DEFAULT CURRENT_DATE,
  p_voucher_date DATE DEFAULT CURRENT_DATE,
  p_voucher_reference TEXT DEFAULT NULL,
  p_is_credit_receivable BOOLEAN DEFAULT FALSE,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS public.operation_payments
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing public.operation_payments%ROWTYPE;
  v_op public.client_operations%ROWTYPE;
  v_owner_code TEXT;
  v_rate NUMERIC(24, 10);
  v_usdt_eq NUMERIC(24, 8);
  v_verif_status TEXT;
  v_pay public.operation_payments%ROWTYPE;
  v_ledger_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para registrar pagos.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT * INTO v_existing FROM public.operation_payments WHERE idempotency_key = p_idempotency_key;
    IF FOUND THEN RETURN v_existing; END IF;
  END IF;

  SELECT * INTO v_op FROM public.client_operations WHERE id = p_operation_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'OperaciÃ³n % no encontrada.', p_operation_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_op.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'No se pueden agregar pagos a una operaciÃ³n cancelada.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount_received IS NULL OR p_amount_received <= 0 THEN
    RAISE EXCEPTION 'El monto recibido debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_owner_account_id;
    IF NOT FOUND OR v_owner_code <> UPPER(BTRIM(p_currency_code)) THEN
      RAISE EXCEPTION 'Cuenta receptora invÃ¡lida o moneda incompatible.' USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_rate := public.get_effective_usdt_rate(UPPER(BTRIM(p_currency_code)), COALESCE(p_payment_date, CURRENT_DATE));
  v_usdt_eq := ROUND(p_amount_received / v_rate, 8);
  v_verif_status := CASE WHEN p_is_credit_receivable THEN 'CREDIT_RECEIVABLE' ELSE 'PENDING_VERIFICATION' END;

  INSERT INTO public.operation_payments (
    operation_id, currency_code, owner_account_id, amount_received,
    payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
    rate_source, verification_status, voucher_reference, idempotency_key, created_by
  ) VALUES (
    p_operation_id, UPPER(BTRIM(p_currency_code)), p_owner_account_id, p_amount_received,
    COALESCE(p_payment_date, CURRENT_DATE), COALESCE(p_voucher_date, p_payment_date, CURRENT_DATE),
    v_rate, v_usdt_eq, 'FROZEN_EFFECTIVE', v_verif_status,
    NULLIF(BTRIM(p_voucher_reference), ''), p_idempotency_key, auth.uid()
  )
  RETURNING * INTO v_pay;

  IF v_verif_status <> 'CREDIT_RECEIVABLE' THEN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, voucher_date, processed_date,
      entered_at, entered_by, account_code, owner_account_id,
      entry_type, category, amount, notes, created_by,
      frozen_usdt_rate, frozen_usdt_amount, entry_status,
      operation_id, payment_id
    ) VALUES (
      COALESCE(p_payment_date, CURRENT_DATE),
      DATE_TRUNC('month', COALESCE(p_payment_date, CURRENT_DATE))::DATE,
      COALESCE(p_voucher_date, p_payment_date, CURRENT_DATE),
      CURRENT_DATE, NOW(), auth.uid(),
      UPPER(BTRIM(p_currency_code)), p_owner_account_id,
      'INGRESO', 'ORDEN_CLIENTE', p_amount_received,
      COALESCE(NULLIF(BTRIM(p_voucher_reference), ''), v_op.operation_code),
      auth.uid(), v_rate, v_usdt_eq, 'ACTIVE',
      p_operation_id, v_pay.id
    )
    RETURNING id INTO v_ledger_id;

    UPDATE public.operation_payments
    SET cash_ledger_entry_id = v_ledger_id
    WHERE id = v_pay.id
    RETURNING * INTO v_pay;
  END IF;

  RETURN v_pay;
END;
$$;

-- 7.3 ConfirmaciÃ³n bancaria (check âœ…) por Control o Admin
CREATE OR REPLACE FUNCTION public.confirm_operation_payment(
  p_payment_id UUID,
  p_notes TEXT DEFAULT NULL
)
RETURNS public.operation_payments
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_pay public.operation_payments%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden confirmar pagos en banco (âœ…).'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_pay FROM public.operation_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pago % no encontrado.', p_payment_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_pay.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'No se puede confirmar un pago reversado.' USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', COALESCE(NULLIF(BTRIM(p_notes), ''), 'ConfirmaciÃ³n bancaria âœ…'), true);

  UPDATE public.operation_payments
  SET
    verification_status = 'CONFIRMED',
    verified_by = auth.uid(),
    verified_at = NOW(),
    notes = COALESCE(NULLIF(BTRIM(p_notes), ''), notes)
  WHERE id = p_payment_id
  RETURNING * INTO v_pay;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_pay;
END;
$$;

-- 7.4 Agregar una salida adicional a una operaciÃ³n existente
CREATE OR REPLACE FUNCTION public.add_operation_disbursement(
  p_operation_id UUID,
  p_dest_country TEXT,
  p_dest_currency TEXT,
  p_delivery_method TEXT,
  p_beneficiary_info JSONB,
  p_requested_amount_dest NUMERIC(24, 8),
  p_commercial_quote_mode TEXT DEFAULT 'DIRECT_AMOUNT',
  p_commercial_rate NUMERIC(24, 10) DEFAULT 1,
  p_delivery_fee_amount NUMERIC(24, 8) DEFAULT 0,
  p_delivery_fee_currency TEXT DEFAULT NULL
)
RETURNS public.operation_disbursements
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_op public.client_operations%ROWTYPE;
  v_comm_usdt_rate NUMERIC(24, 10);
  v_comm_usdt_val NUMERIC(24, 8);
  v_disb public.operation_disbursements%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para agregar salidas.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_op FROM public.client_operations WHERE id = p_operation_id FOR UPDATE;
  IF NOT FOUND OR v_op.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'OperaciÃ³n no encontrada o cancelada.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_requested_amount_dest IS NULL OR p_requested_amount_dest <= 0 THEN
    RAISE EXCEPTION 'El monto solicitado debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  v_comm_usdt_rate := public.get_effective_usdt_rate(UPPER(BTRIM(p_dest_currency)), v_op.operation_date);
  v_comm_usdt_val := ROUND(p_requested_amount_dest / v_comm_usdt_rate, 8);

  INSERT INTO public.operation_disbursements (
    operation_id, dest_country, dest_currency, delivery_method,
    beneficiary_info, requested_amount_dest, commercial_quote_mode,
    commercial_rate, commercial_usdt_rate, commercial_usdt_value,
    delivery_fee_amount, delivery_fee_currency, created_by
  ) VALUES (
    p_operation_id,
    COALESCE(NULLIF(BTRIM(p_dest_country), ''), UPPER(BTRIM(p_dest_currency))),
    UPPER(BTRIM(p_dest_currency)),
    COALESCE(NULLIF(BTRIM(p_delivery_method), ''), 'TRANSFERENCIA'),
    COALESCE(p_beneficiary_info, '{}'::jsonb),
    p_requested_amount_dest,
    COALESCE(NULLIF(BTRIM(p_commercial_quote_mode), ''), 'DIRECT_AMOUNT'),
    COALESCE(p_commercial_rate, 1),
    v_comm_usdt_rate, v_comm_usdt_val,
    COALESCE(p_delivery_fee_amount, 0),
    NULLIF(BTRIM(p_delivery_fee_currency), ''),
    auth.uid()
  )
  RETURNING * INTO v_disb;

  RETURN v_disb;
END;
$$;

-- 7.5 AsignaciÃ³n M:N de pago hacia salida con bloqueo FOR UPDATE (CU-005, CU-006)
CREATE OR REPLACE FUNCTION public.allocate_payment_to_disbursement(
  p_payment_id UUID,
  p_disbursement_id UUID,
  p_allocated_amount_payment_currency NUMERIC(24, 8)
)
RETURNS public.payment_allocations
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_pay public.operation_payments%ROWTYPE;
  v_disb public.operation_disbursements%ROWTYPE;
  v_already_allocated NUMERIC(24, 8);
  v_available NUMERIC(24, 8);
  v_alloc_usdt NUMERIC(24, 8);
  v_alloc public.payment_allocations%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'atencion_cliente') THEN
    RAISE EXCEPTION 'Permiso denegado para asignar pagos.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_allocated_amount_payment_currency IS NULL OR p_allocated_amount_payment_currency <= 0 THEN
    RAISE EXCEPTION 'El monto a asignar debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  -- Orden canÃ³nico de bloqueo: payment_id, luego disbursement_id
  SELECT * INTO v_pay FROM public.operation_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND OR v_pay.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Pago % no existe o no estÃ¡ activo.', p_payment_id USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_disb FROM public.operation_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND OR v_disb.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Salida % no existe o estÃ¡ cancelada.', p_disbursement_id USING ERRCODE = 'check_violation';
  END IF;

  SELECT COALESCE(SUM(pa.allocated_amount_payment_currency), 0)
  INTO v_already_allocated
  FROM public.payment_allocations pa
  WHERE pa.payment_id = p_payment_id
    AND pa.status = 'ACTIVE';

  v_available := ROUND(v_pay.amount_received - v_already_allocated, 8);
  IF p_allocated_amount_payment_currency > v_available THEN
    RAISE EXCEPTION 'Sobre-asignaciÃ³n bloqueada (CU-006): solicitado %, disponible % en el pago %.',
      p_allocated_amount_payment_currency, v_available, p_payment_id
      USING ERRCODE = 'check_violation';
  END IF;

  v_alloc_usdt := ROUND(p_allocated_amount_payment_currency / v_pay.accounting_usdt_rate, 8);

  INSERT INTO public.payment_allocations (
    payment_id, disbursement_id, allocated_amount_payment_currency,
    frozen_accounting_rate, allocated_usdt_equivalent, status, created_by
  ) VALUES (
    p_payment_id, p_disbursement_id, p_allocated_amount_payment_currency,
    v_pay.accounting_usdt_rate, v_alloc_usdt, 'ACTIVE', auth.uid()
  )
  RETURNING * INTO v_alloc;

  RETURN v_alloc;
END;
$$;

-- 7.6 Ejecutar salida fÃ­sica (soporta USDT -> COP/VES/..., check âœ…, sobregiro CU-008, idempotencia CU-019)
CREATE OR REPLACE FUNCTION public.execute_disbursement(
  p_disbursement_id UUID,
  p_paid_from_currency TEXT,
  p_paid_from_owner_account_id UUID,
  p_debited_amount NUMERIC(24, 8),
  p_delivered_amount NUMERIC(24, 8),
  p_execution_date DATE DEFAULT CURRENT_DATE,
  p_bank_or_blockchain_ref TEXT DEFAULT NULL,
  p_fee_amount NUMERIC(24, 8) DEFAULT 0,
  p_fee_currency TEXT DEFAULT NULL,
  p_override_unverified BOOLEAN DEFAULT FALSE,
  p_override_reason TEXT DEFAULT NULL,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS public.disbursement_executions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing public.disbursement_executions%ROWTYPE;
  v_disb public.operation_disbursements%ROWTYPE;
  v_paid_curr TEXT := UPPER(BTRIM(p_paid_from_currency));
  v_owner_code TEXT;
  v_already_delivered NUMERIC(24, 8);
  v_pending_deliver NUMERIC(24, 8);
  v_unverified_count INTEGER;
  v_balance_before NUMERIC(24, 8);
  v_total_debit_same_curr NUMERIC(24, 8);
  v_debit_rate NUMERIC(24, 10);
  v_debit_usdt NUMERIC(24, 8);
  v_eff_rate NUMERIC(24, 10);
  v_fee_curr TEXT;
  v_fee_rate NUMERIC(24, 10);
  v_fee_usdt NUMERIC(24, 8) := 0;
  v_cutoff_period DATE;
  v_ledger_id UUID;
  v_fee_ledger_id UUID;
  v_exec public.disbursement_executions%ROWTYPE;
  v_category TEXT;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'operador_bs') THEN
    RAISE EXCEPTION 'Permiso denegado para ejecutar salidas.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT * INTO v_existing FROM public.disbursement_executions WHERE idempotency_key = p_idempotency_key;
    IF FOUND THEN RETURN v_existing; END IF;
  END IF;

  IF p_debited_amount IS NULL OR p_debited_amount <= 0 OR p_delivered_amount IS NULL OR p_delivered_amount <= 0 THEN
    RAISE EXCEPTION 'Los montos debitado y entregado deben ser mayores que cero.' USING ERRCODE = 'check_violation';
  END IF;
  IF COALESCE(p_fee_amount, 0) < 0 THEN
    RAISE EXCEPTION 'La comisiÃ³n no puede ser negativa.' USING ERRCODE = 'check_violation';
  END IF;

  -- Lock de salida
  SELECT * INTO v_disb FROM public.operation_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND OR v_disb.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Salida % no encontrada o cancelada.', p_disbursement_id USING ERRCODE = 'check_violation';
  END IF;

  IF v_role = 'operador_bs' AND v_disb.dest_currency <> 'VES' THEN
    RAISE EXCEPTION 'Operador Bs solo puede ejecutar salidas en VES.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Verificar saldo pendiente de entrega
  SELECT COALESCE(SUM(de.delivered_amount), 0)
  INTO v_already_delivered
  FROM public.disbursement_executions de
  WHERE de.disbursement_id = p_disbursement_id AND de.status = 'ACTIVE';

  v_pending_deliver := ROUND(v_disb.requested_amount_dest - v_already_delivered, 8);
  IF p_delivered_amount > v_pending_deliver THEN
    RAISE EXCEPTION 'El monto a entregar (%) excede el saldo pendiente de la salida (%).',
      p_delivered_amount, v_pending_deliver
      USING ERRCODE = 'check_violation';
  END IF;

  -- Verificar confirmaciÃ³n bancaria (âœ…) de los pagos asignados
  SELECT COUNT(*)
  INTO v_unverified_count
  FROM public.payment_allocations pa
  JOIN public.operation_payments op ON op.id = pa.payment_id
  WHERE pa.disbursement_id = p_disbursement_id
    AND pa.status = 'ACTIVE'
    AND op.status = 'ACTIVE'
    AND op.verification_status = 'PENDING_VERIFICATION';

  IF v_unverified_count > 0 THEN
    IF NOT p_override_unverified THEN
      RAISE EXCEPTION 'Bloqueo âœ… (CU-023): existen % pago(s) asignado(s) en PENDING_VERIFICATION.', v_unverified_count
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_role NOT IN ('admin', 'operador_control') THEN
      RAISE EXCEPTION 'Solo admin u operador_control pueden autorizar pagos sin verificaciÃ³n âœ….'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NULLIF(BTRIM(p_override_reason), '') IS NULL THEN
      RAISE EXCEPTION 'El motivo de override de verificaciÃ³n bancaria es obligatorio.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- Validar cuenta pagadora y polÃ­tica de sobregiro (CU-008)
  IF p_paid_from_owner_account_id IS NOT NULL THEN
    v_balance_before := public.fn_get_owner_account_balance_locked(p_paid_from_owner_account_id);
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_paid_from_owner_account_id;
    IF v_owner_code <> v_paid_curr THEN
      RAISE EXCEPTION 'La cuenta pagadora pertenece a % y no coincide con %.', v_owner_code, v_paid_curr
        USING ERRCODE = 'check_violation';
    END IF;

    v_fee_curr := COALESCE(NULLIF(UPPER(BTRIM(p_fee_currency)), ''), v_paid_curr);
    v_total_debit_same_curr := p_debited_amount + CASE WHEN v_fee_curr = v_paid_curr THEN COALESCE(p_fee_amount, 0) ELSE 0 END;

    IF (v_balance_before - v_total_debit_same_curr) < 0 THEN
      IF NOT p_allow_overdraft THEN
        RAISE EXCEPTION 'Sobregiro bloqueado (CU-008): saldo disponible %, dÃ©bito requerido %.',
          v_balance_before, v_total_debit_same_curr
          USING ERRCODE = 'check_violation';
      END IF;
      IF v_role NOT IN ('admin', 'operador_control') THEN
        RAISE EXCEPTION 'Solo admin u operador_control pueden autorizar sobregiro.'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NULLIF(BTRIM(p_overdraft_reason), '') IS NULL THEN
        RAISE EXCEPTION 'El motivo de sobregiro es obligatorio.'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  v_cutoff_period := DATE_TRUNC('month', COALESCE(p_execution_date, CURRENT_DATE))::DATE;
  v_debit_rate := public.get_effective_usdt_rate(v_paid_curr, COALESCE(p_execution_date, CURRENT_DATE));
  v_debit_usdt := ROUND(p_debited_amount / v_debit_rate, 8);
  v_eff_rate := ROUND(p_delivered_amount / v_debit_usdt, 10);

  IF COALESCE(p_fee_amount, 0) > 0 THEN
    v_fee_curr := COALESCE(NULLIF(UPPER(BTRIM(p_fee_currency)), ''), v_paid_curr);
    v_fee_rate := public.get_effective_usdt_rate(v_fee_curr, COALESCE(p_execution_date, CURRENT_DATE));
    v_fee_usdt := ROUND(p_fee_amount / v_fee_rate, 8);
  END IF;

  v_category := CASE WHEN v_disb.dest_currency = 'VES' THEN 'PAGO_VES' ELSE 'PAGO_PAIS' END;

  INSERT INTO public.disbursement_executions (
    disbursement_id, paid_from_currency, paid_from_owner_account_id,
    debited_amount, delivered_currency, delivered_amount,
    effective_rate, debited_usdt_equivalent,
    fee_amount, fee_currency, fee_usdt_equivalent,
    execution_date, bank_or_blockchain_ref, idempotency_key,
    status, override_unverified, override_reason, allow_overdraft, overdraft_reason,
    executed_by
  ) VALUES (
    p_disbursement_id, v_paid_curr, p_paid_from_owner_account_id,
    p_debited_amount, v_disb.dest_currency, p_delivered_amount,
    v_eff_rate, v_debit_usdt,
    COALESCE(p_fee_amount, 0), v_fee_curr, v_fee_usdt,
    COALESCE(p_execution_date, CURRENT_DATE), NULLIF(BTRIM(p_bank_or_blockchain_ref), ''),
    p_idempotency_key, 'ACTIVE',
    p_override_unverified, NULLIF(BTRIM(p_override_reason), ''),
    p_allow_overdraft, NULLIF(BTRIM(p_overdraft_reason), ''),
    auth.uid()
  )
  RETURNING * INTO v_exec;

  -- Asiento de dÃ©bito fÃ­sico exacto en la moneda realmente debitada (ej. USDT)
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, notes, created_by,
    frozen_usdt_rate, frozen_usdt_amount, entry_status,
    operation_id, execution_id
  ) VALUES (
    COALESCE(p_execution_date, CURRENT_DATE), v_cutoff_period,
    COALESCE(p_execution_date, CURRENT_DATE), CURRENT_DATE,
    NOW(), auth.uid(), v_paid_curr, p_paid_from_owner_account_id,
    'EGRESO', v_category, p_debited_amount,
    COALESCE(NULLIF(BTRIM(p_bank_or_blockchain_ref), ''), 'EjecuciÃ³n ' || v_disb.dest_currency),
    auth.uid(), v_debit_rate, v_debit_usdt, 'ACTIVE',
    v_disb.operation_id, v_exec.id
  )
  RETURNING id INTO v_ledger_id;

  IF COALESCE(p_fee_amount, 0) > 0 THEN
    INSERT INTO public.cash_ledger (
      operation_date, cutoff_period, voucher_date, processed_date,
      entered_at, entered_by, account_code, owner_account_id,
      entry_type, category, amount, notes, created_by,
      frozen_usdt_rate, frozen_usdt_amount, entry_status,
      operation_id, execution_id
    ) VALUES (
      COALESCE(p_execution_date, CURRENT_DATE), v_cutoff_period,
      COALESCE(p_execution_date, CURRENT_DATE), CURRENT_DATE,
      NOW(), auth.uid(), v_fee_curr,
      CASE WHEN v_fee_curr = v_paid_curr THEN p_paid_from_owner_account_id ELSE NULL END,
      'EGRESO', 'GASTO_BANCARIO', p_fee_amount,
      'ComisiÃ³n ejecuciÃ³n ' || COALESCE(NULLIF(BTRIM(p_bank_or_blockchain_ref), ''), v_exec.id::TEXT),
      auth.uid(), v_fee_rate, v_fee_usdt, 'ACTIVE',
      v_disb.operation_id, v_exec.id
    )
    RETURNING id INTO v_fee_ledger_id;
  END IF;

  UPDATE public.disbursement_executions
  SET cash_ledger_entry_id = v_ledger_id, fee_ledger_entry_id = v_fee_ledger_id
  WHERE id = v_exec.id
  RETURNING * INTO v_exec;

  PERFORM public.fn_recompute_disbursement_and_operation_status(p_disbursement_id);

  RETURN v_exec;
END;
$$;

-- 7.7 Registro unificado de salidas operativas (Operador Bs / Control / Admin)
CREATE OR REPLACE FUNCTION public.register_operating_outflow(
  p_operation_date DATE,
  p_cutoff_period DATE,
  p_currency_code TEXT,
  p_owner_account_id UUID,
  p_category TEXT,
  p_amount NUMERIC(24, 8),
  p_notes TEXT,
  p_employee_name TEXT DEFAULT NULL,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_existing_id UUID;
  v_curr TEXT := UPPER(BTRIM(p_currency_code));
  v_owner_code TEXT;
  v_bal NUMERIC(24, 8);
  v_rate NUMERIC(24, 10);
  v_usdt NUMERIC(24, 8);
  v_entry_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control', 'operador_bs') THEN
    RAISE EXCEPTION 'Permiso denegado para registrar salidas operativas.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT id INTO v_existing_id FROM public.cash_ledger WHERE idempotency_key = p_idempotency_key;
    IF FOUND THEN RETURN v_existing_id; END IF;
  END IF;

  IF v_role = 'operador_bs' AND v_curr <> 'VES' THEN
    RAISE EXCEPTION 'Operador Bs solo puede registrar salidas operativas en VES.' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_category NOT IN (
    'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS',
    'DIFERENCIA_AVANCE', 'PRESTAMO', 'PAGO_SOLICITADO',
    'GASTO_BANCARIO', 'SALIDA_JEFE', 'SALIDA_CONTROL'
  ) THEN
    RAISE EXCEPTION 'CategorÃ­a operativa invÃ¡lida: %.', p_category USING ERRCODE = 'check_violation';
  END IF;

  IF p_amount IS NULL OR p_amount <= 0 OR NULLIF(BTRIM(p_notes), '') IS NULL THEN
    RAISE EXCEPTION 'Monto > 0 y comentario son obligatorios.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_owner_account_id IS NOT NULL THEN
    v_bal := public.fn_get_owner_account_balance_locked(p_owner_account_id);
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_owner_account_id;
    IF v_owner_code <> v_curr THEN
      RAISE EXCEPTION 'Cuenta % no corresponde a moneda %.', p_owner_account_id, v_curr USING ERRCODE = 'check_violation';
    END IF;
    IF (v_bal - p_amount) < 0 THEN
      IF NOT p_allow_overdraft THEN
        RAISE EXCEPTION 'Sobregiro bloqueado (CU-008): saldo %, egreso %.', v_bal, p_amount USING ERRCODE = 'check_violation';
      END IF;
      IF v_role NOT IN ('admin', 'operador_control') OR NULLIF(BTRIM(p_overdraft_reason), '') IS NULL THEN
        RAISE EXCEPTION 'Sobregiro requiere rol Admin/Control y motivo obligatorio.' USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  END IF;

  v_rate := public.get_effective_usdt_rate(v_curr, COALESCE(p_operation_date, CURRENT_DATE));
  v_usdt := ROUND(p_amount / v_rate, 8);

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, notes, employee_name,
    idempotency_key, created_by, frozen_usdt_rate, frozen_usdt_amount, entry_status
  ) VALUES (
    COALESCE(p_operation_date, CURRENT_DATE),
    COALESCE(p_cutoff_period, DATE_TRUNC('month', CURRENT_DATE)::DATE),
    COALESCE(p_operation_date, CURRENT_DATE),
    CURRENT_DATE, NOW(), auth.uid(), v_curr, p_owner_account_id,
    'EGRESO', p_category, p_amount, BTRIM(p_notes), NULLIF(BTRIM(p_employee_name), ''),
    p_idempotency_key, auth.uid(), v_rate, v_usdt, 'ACTIVE'
  )
  RETURNING id INTO v_entry_id;

  RETURN v_entry_id;
END;
$$;

-- 7.8 CorrecciÃ³n integral de movimiento en cash_ledger (incluye salidas de Operador Bs â€” CU-011)
CREATE OR REPLACE FUNCTION public.correct_cash_ledger_entry_integral(
  p_entry_id UUID,
  p_new_amount NUMERIC(24, 8),
  p_new_category TEXT,
  p_new_owner_account_id UUID,
  p_new_employee_name TEXT,
  p_new_frozen_usdt_rate NUMERIC(24, 10),
  p_new_notes TEXT,
  p_reason TEXT,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.cash_ledger%ROWTYPE;
  v_rev_id UUID;
  v_reversal_id UUID;
  v_new_id UUID;
  v_new_rate NUMERIC(24, 10);
  v_new_usdt NUMERIC(24, 8);
  v_bal_after NUMERIC(24, 8);
  v_owner_code TEXT;
  v_cutoff_status TEXT;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir movimientos integralmente.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de correcciÃ³n es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.cash_ledger WHERE id = p_entry_id FOR UPDATE;
  IF NOT FOUND OR v_old.entry_status <> 'ACTIVE' OR v_old.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Movimiento % no existe o no estÃ¡ activo.', p_entry_id USING ERRCODE = 'check_violation';
  END IF;

  IF p_new_amount IS NULL OR p_new_amount <= 0 THEN
    RAISE EXCEPTION 'El nuevo monto debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  IF p_new_owner_account_id IS NOT NULL THEN
    SELECT account_code INTO v_owner_code FROM public.owner_accounts WHERE id = p_new_owner_account_id;
    IF NOT FOUND OR v_owner_code <> v_old.account_code THEN
      RAISE EXCEPTION 'La cuenta con dueÃ±o destino no coincide con la moneda %.', v_old.account_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF v_old.cutoff_id IS NOT NULL THEN
    SELECT status INTO v_cutoff_status FROM public.cutoffs WHERE id = v_old.cutoff_id;
  END IF;

  v_new_rate := COALESCE(NULLIF(p_new_frozen_usdt_rate, 0), v_old.frozen_usdt_rate,
    public.get_effective_usdt_rate(v_old.account_code, v_old.processed_date));
  v_new_usdt := ROUND(p_new_amount / v_new_rate, 8);

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    CASE WHEN v_cutoff_status = 'CERRADO' THEN 'CLOSED_CUTOFF_ADJUSTMENT' ELSE 'CASH_LEDGER_CORRECTION' END,
    'cash_ledger', p_entry_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  -- 1) Contra-asiento de reversiÃ³n
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, usdt_pair_amount, order_id, notes,
    employee_name, created_by, frozen_usdt_rate, frozen_usdt_amount,
    entry_status, reverses_entry_id, revision_id,
    operation_id, payment_id, execution_id
  ) VALUES (
    CURRENT_DATE,
    CASE WHEN v_cutoff_status = 'CERRADO' THEN DATE_TRUNC('month', CURRENT_DATE)::DATE ELSE v_old.cutoff_period END,
    v_old.voucher_date, CURRENT_DATE,
    NOW(), auth.uid(), v_old.account_code, v_old.owner_account_id,
    CASE WHEN v_old.entry_type = 'INGRESO' THEN 'EGRESO' ELSE 'INGRESO' END,
    v_old.category, v_old.amount, v_old.usdt_pair_amount, v_old.order_id,
    'REVERSIÃ“N: ' || COALESCE(v_old.notes, ''),
    v_old.employee_name, auth.uid(), v_old.frozen_usdt_rate, v_old.frozen_usdt_amount,
    'REVERSAL_ENTRY', v_old.id, v_rev_id,
    v_old.operation_id, v_old.payment_id, v_old.execution_id
  )
  RETURNING id INTO v_reversal_id;

  -- 2) Nuevo asiento ACTIVE
  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, usdt_pair_amount, order_id, notes,
    employee_name, created_by, frozen_usdt_rate, frozen_usdt_amount,
    entry_status, revision_id,
    operation_id, payment_id, execution_id
  ) VALUES (
    CASE WHEN v_cutoff_status = 'CERRADO' THEN CURRENT_DATE ELSE v_old.operation_date END,
    CASE WHEN v_cutoff_status = 'CERRADO' THEN DATE_TRUNC('month', CURRENT_DATE)::DATE ELSE v_old.cutoff_period END,
    v_old.voucher_date, CURRENT_DATE,
    NOW(), auth.uid(), v_old.account_code, p_new_owner_account_id,
    v_old.entry_type, COALESCE(NULLIF(BTRIM(p_new_category), ''), v_old.category),
    p_new_amount, v_old.usdt_pair_amount, v_old.order_id,
    COALESCE(NULLIF(BTRIM(p_new_notes), ''), v_old.notes),
    COALESCE(NULLIF(BTRIM(p_new_employee_name), ''), v_old.employee_name),
    auth.uid(), v_new_rate, v_new_usdt,
    'ACTIVE', v_rev_id,
    v_old.operation_id, v_old.payment_id, v_old.execution_id
  )
  RETURNING id INTO v_new_id;

  UPDATE public.cash_ledger
  SET entry_status = 'REVERSED', replaced_by_entry_id = v_new_id, revision_id = v_rev_id
  WHERE id = p_entry_id;

  -- Validar saldo no negativo de la cuenta afectada
  IF p_new_owner_account_id IS NOT NULL THEN
    v_bal_after := public.fn_get_owner_account_balance_locked(p_new_owner_account_id);
    IF v_bal_after < 0 AND NOT p_allow_overdraft THEN
      RAISE EXCEPTION 'La correcciÃ³n dejarÃ­a la cuenta en negativo (%).', v_bal_after USING ERRCODE = 'check_violation';
    END IF;
    IF v_bal_after < 0 AND p_allow_overdraft AND NULLIF(BTRIM(p_overdraft_reason), '') IS NULL THEN
      RAISE EXCEPTION 'El motivo de sobregiro es obligatorio.' USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('new_entry_id', v_new_id, 'reversal_entry_id', v_reversal_id, 'amount', p_new_amount, 'frozen_usdt_rate', v_new_rate, 'frozen_usdt_amount', v_new_usdt)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new_id;
END;
$$;

-- 7.9 ReversiÃ³n pura (anulaciÃ³n contable inmutable sin reemplazo)
CREATE OR REPLACE FUNCTION public.reverse_cash_ledger_entry_integral(
  p_entry_id UUID,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.cash_ledger%ROWTYPE;
  v_rev_id UUID;
  v_reversal_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden revertir movimientos.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de reversiÃ³n es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.cash_ledger WHERE id = p_entry_id FOR UPDATE;
  IF NOT FOUND OR v_old.entry_status <> 'ACTIVE' OR v_old.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Movimiento % no encontrado o ya reversado.', p_entry_id USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'CASH_LEDGER_REVERSAL', 'cash_ledger', p_entry_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  INSERT INTO public.cash_ledger (
    operation_date, cutoff_period, voucher_date, processed_date,
    entered_at, entered_by, account_code, owner_account_id,
    entry_type, category, amount, usdt_pair_amount, order_id, notes,
    employee_name, created_by, frozen_usdt_rate, frozen_usdt_amount,
    entry_status, reverses_entry_id, revision_id,
    operation_id, payment_id, execution_id
  ) VALUES (
    CURRENT_DATE, DATE_TRUNC('month', CURRENT_DATE)::DATE,
    v_old.voucher_date, CURRENT_DATE,
    NOW(), auth.uid(), v_old.account_code, v_old.owner_account_id,
    CASE WHEN v_old.entry_type = 'INGRESO' THEN 'EGRESO' ELSE 'INGRESO' END,
    v_old.category, v_old.amount, v_old.usdt_pair_amount, v_old.order_id,
    'ANULACIÃ“N: ' || BTRIM(p_reason),
    v_old.employee_name, auth.uid(), v_old.frozen_usdt_rate, v_old.frozen_usdt_amount,
    'REVERSAL_ENTRY', v_old.id, v_rev_id,
    v_old.operation_id, v_old.payment_id, v_old.execution_id
  )
  RETURNING id INTO v_reversal_id;

  UPDATE public.cash_ledger
  SET entry_status = 'REVERSED', revision_id = v_rev_id
  WHERE id = p_entry_id;

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('reversal_entry_id', v_reversal_id)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_reversal_id;
END;
$$;

-- 7.10 CorrecciÃ³n integral de un pago recibido (CU-007, CU-010)
CREATE OR REPLACE FUNCTION public.correct_operation_payment_integral(
  p_payment_id UUID,
  p_new_amount_received NUMERIC(24, 8),
  p_new_owner_account_id UUID,
  p_new_accounting_usdt_rate NUMERIC(24, 10),
  p_new_voucher_reference TEXT,
  p_new_notes TEXT,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old_pay public.operation_payments%ROWTYPE;
  v_total_allocated NUMERIC(24, 8);
  v_rev_id UUID;
  v_new_pay_id UUID;
  v_new_rate NUMERIC(24, 10);
  v_new_usdt NUMERIC(24, 8);
  v_new_ledger_id UUID;
  v_alloc RECORD;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir pagos integralmente.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de correcciÃ³n es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old_pay FROM public.operation_payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND OR v_old_pay.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'Pago % no encontrado o ya reversado.', p_payment_id USING ERRCODE = 'check_violation';
  END IF;

  IF p_new_amount_received IS NULL OR p_new_amount_received <= 0 THEN
    RAISE EXCEPTION 'El nuevo monto debe ser mayor que cero.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT COALESCE(SUM(allocated_amount_payment_currency), 0)
  INTO v_total_allocated
  FROM public.payment_allocations
  WHERE payment_id = p_payment_id AND status = 'ACTIVE';

  IF p_new_amount_received < v_total_allocated THEN
    RAISE EXCEPTION 'El nuevo monto (%) es menor que lo ya asignado a salidas (%). Ajuste las asignaciones primero.',
      p_new_amount_received, v_total_allocated
      USING ERRCODE = 'check_violation';
  END IF;

  v_new_rate := COALESCE(NULLIF(p_new_accounting_usdt_rate, 0), v_old_pay.accounting_usdt_rate);
  v_new_usdt := ROUND(p_new_amount_received / v_new_rate, 8);

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'PAYMENT_CORRECTION', 'operation_payments', p_payment_id, BTRIM(p_reason), to_jsonb(v_old_pay), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  IF v_old_pay.cash_ledger_entry_id IS NOT NULL THEN
    v_new_ledger_id := public.correct_cash_ledger_entry_integral(
      v_old_pay.cash_ledger_entry_id,
      p_new_amount_received,
      'ORDEN_CLIENTE',
      p_new_owner_account_id,
      NULL,
      v_new_rate,
      COALESCE(NULLIF(BTRIM(p_new_voucher_reference), ''), v_old_pay.voucher_reference),
      BTRIM(p_reason),
      TRUE,
      BTRIM(p_reason)
    );
  END IF;

  INSERT INTO public.operation_payments (
    operation_id, currency_code, owner_account_id, amount_received,
    payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
    rate_source, verification_status, verified_by, verified_at,
    voucher_reference, notes, cash_ledger_entry_id, status,
    reverses_payment_id, revision_id, created_by
  ) VALUES (
    v_old_pay.operation_id, v_old_pay.currency_code, p_new_owner_account_id, p_new_amount_received,
    v_old_pay.payment_date, v_old_pay.voucher_date, v_new_rate, v_new_usdt,
    'MANUAL_CORRECTION', v_old_pay.verification_status, v_old_pay.verified_by, v_old_pay.verified_at,
    COALESCE(NULLIF(BTRIM(p_new_voucher_reference), ''), v_old_pay.voucher_reference),
    COALESCE(NULLIF(BTRIM(p_new_notes), ''), v_old_pay.notes),
    v_new_ledger_id, 'ACTIVE', p_payment_id, v_rev_id, auth.uid()
  )
  RETURNING id INTO v_new_pay_id;

  IF v_new_ledger_id IS NOT NULL THEN
    UPDATE public.cash_ledger SET payment_id = v_new_pay_id WHERE id = v_new_ledger_id;
  END IF;

  UPDATE public.operation_payments
  SET status = 'REVERSED', revision_id = v_rev_id
  WHERE id = p_payment_id;

  -- Reconstruir asignaciones activas hacia el nuevo pago con la nueva tasa congelada
  FOR v_alloc IN
    SELECT * FROM public.payment_allocations WHERE payment_id = p_payment_id AND status = 'ACTIVE' FOR UPDATE
  LOOP
    INSERT INTO public.payment_allocations (
      payment_id, disbursement_id, allocated_amount_payment_currency,
      frozen_accounting_rate, allocated_usdt_equivalent, status,
      reverses_allocation_id, revision_id, created_by
    ) VALUES (
      v_new_pay_id, v_alloc.disbursement_id, v_alloc.allocated_amount_payment_currency,
      v_new_rate, ROUND(v_alloc.allocated_amount_payment_currency / v_new_rate, 8),
      'ACTIVE', v_alloc.id, v_rev_id, auth.uid()
    );

    UPDATE public.payment_allocations
    SET status = 'REVERSED', revision_id = v_rev_id
    WHERE id = v_alloc.id;
  END LOOP;

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('new_payment_id', v_new_pay_id, 'amount_received', p_new_amount_received, 'accounting_usdt_rate', v_new_rate, 'usdt_equivalent', v_new_usdt)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new_pay_id;
END;
$$;

-- 7.11 CorrecciÃ³n integral de una salida solicitada
CREATE OR REPLACE FUNCTION public.correct_operation_disbursement_integral(
  p_disbursement_id UUID,
  p_new_requested_amount_dest NUMERIC(24, 8),
  p_new_commercial_rate NUMERIC(24, 10),
  p_new_beneficiary_info JSONB,
  p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.operation_disbursements%ROWTYPE;
  v_delivered NUMERIC(24, 8);
  v_rev_id UUID;
  v_new_comm_val NUMERIC(24, 8);
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir salidas.' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.operation_disbursements WHERE id = p_disbursement_id FOR UPDATE;
  IF NOT FOUND OR v_old.status = 'CANCELLED' THEN
    RAISE EXCEPTION 'Salida no encontrada o cancelada.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT COALESCE(SUM(delivered_amount), 0) INTO v_delivered
  FROM public.disbursement_executions
  WHERE disbursement_id = p_disbursement_id AND status = 'ACTIVE';

  IF p_new_requested_amount_dest < v_delivered THEN
    RAISE EXCEPTION 'El nuevo monto solicitado (%) es menor al ya ejecutado (%).', p_new_requested_amount_dest, v_delivered
      USING ERRCODE = 'check_violation';
  END IF;

  v_new_comm_val := ROUND(p_new_requested_amount_dest / v_old.commercial_usdt_rate, 8);

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'DISBURSEMENT_CORRECTION', 'operation_disbursements', p_disbursement_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  UPDATE public.operation_disbursements
  SET
    requested_amount_dest = p_new_requested_amount_dest,
    commercial_rate = COALESCE(p_new_commercial_rate, commercial_rate),
    commercial_usdt_value = v_new_comm_val,
    beneficiary_info = COALESCE(p_new_beneficiary_info, beneficiary_info)
  WHERE id = p_disbursement_id;

  PERFORM public.fn_recompute_disbursement_and_operation_status(p_disbursement_id);

  UPDATE public.financial_revisions
  SET after_snapshot = jsonb_build_object('requested_amount_dest', p_new_requested_amount_dest, 'commercial_rate', p_new_commercial_rate, 'commercial_usdt_value', v_new_comm_val)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_rev_id;
END;
$$;

-- 7.12 CorrecciÃ³n integral de ejecuciÃ³n de salida (CU-009)
CREATE OR REPLACE FUNCTION public.correct_disbursement_execution_integral(
  p_execution_id UUID,
  p_new_paid_from_owner_account_id UUID,
  p_new_debited_amount NUMERIC(24, 8),
  p_new_delivered_amount NUMERIC(24, 8),
  p_new_fee_amount NUMERIC(24, 8),
  p_new_bank_ref TEXT,
  p_reason TEXT,
  p_allow_overdraft BOOLEAN DEFAULT FALSE,
  p_overdraft_reason TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.disbursement_executions%ROWTYPE;
  v_rev_id UUID;
  v_new_exec public.disbursement_executions%ROWTYPE;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir ejecuciones.' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de correcciÃ³n es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.disbursement_executions WHERE id = p_execution_id FOR UPDATE;
  IF NOT FOUND OR v_old.status <> 'ACTIVE' THEN
    RAISE EXCEPTION 'EjecuciÃ³n % no existe o ya fue reversada.', p_execution_id USING ERRCODE = 'check_violation';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'EXECUTION_CORRECTION', 'disbursement_executions', p_execution_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  IF v_old.cash_ledger_entry_id IS NOT NULL THEN
    PERFORM public.reverse_cash_ledger_entry_integral(v_old.cash_ledger_entry_id, BTRIM(p_reason));
  END IF;
  IF v_old.fee_ledger_entry_id IS NOT NULL THEN
    PERFORM public.reverse_cash_ledger_entry_integral(v_old.fee_ledger_entry_id, BTRIM(p_reason));
  END IF;

  UPDATE public.disbursement_executions
  SET status = 'REVERSED', revision_id = v_rev_id
  WHERE id = p_execution_id;

  PERFORM public.fn_recompute_disbursement_and_operation_status(v_old.disbursement_id);

  v_new_exec := public.execute_disbursement(
    v_old.disbursement_id,
    v_old.paid_from_currency,
    p_new_paid_from_owner_account_id,
    p_new_debited_amount,
    p_new_delivered_amount,
    v_old.execution_date,
    COALESCE(NULLIF(BTRIM(p_new_bank_ref), ''), v_old.bank_or_blockchain_ref),
    COALESCE(p_new_fee_amount, 0),
    v_old.fee_currency,
    TRUE,
    BTRIM(p_reason),
    p_allow_overdraft,
    p_overdraft_reason,
    NULL
  );

  UPDATE public.disbursement_executions
  SET reverses_execution_id = p_execution_id, revision_id = v_rev_id
  WHERE id = v_new_exec.id;

  UPDATE public.financial_revisions
  SET after_snapshot = to_jsonb(v_new_exec)
  WHERE id = v_rev_id;

  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new_exec.id;
END;
$$;

-- 7.13 CorrecciÃ³n formal de opening_balance de cuenta con dueÃ±o (CU-013)
CREATE OR REPLACE FUNCTION public.correct_owner_account_opening_balance(
  p_owner_account_id UUID,
  p_new_opening_balance NUMERIC(24, 8),
  p_reason TEXT
)
RETURNS public.owner_accounts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT := public.current_user_role();
  v_old public.owner_accounts%ROWTYPE;
  v_new public.owner_accounts%ROWTYPE;
  v_rev_id UUID;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden corregir el saldo de apertura.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NULLIF(BTRIM(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'El motivo de ajuste de apertura es obligatorio.' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_old FROM public.owner_accounts WHERE id = p_owner_account_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta con dueÃ±o % no encontrada.', p_owner_account_id USING ERRCODE = 'no_data_found';
  END IF;

  PERFORM set_config('app.audit_reason', BTRIM(p_reason), true);
  PERFORM set_config('app.allow_opening_balance_rpc', 'true', true);

  INSERT INTO public.financial_revisions (
    revision_type, entity_table, entity_id, reason, before_snapshot, actor_id
  ) VALUES (
    'OPENING_BALANCE_CORRECTION', 'owner_accounts', p_owner_account_id, BTRIM(p_reason), to_jsonb(v_old), auth.uid()
  )
  RETURNING id INTO v_rev_id;

  UPDATE public.owner_accounts
  SET opening_balance = p_new_opening_balance
  WHERE id = p_owner_account_id
  RETURNING * INTO v_new;

  INSERT INTO public.owner_account_opening_history (
    owner_account_id, previous_balance, new_balance, delta_amount, reason, revision_id, changed_by
  ) VALUES (
    p_owner_account_id, v_old.opening_balance, p_new_opening_balance,
    ROUND(p_new_opening_balance - v_old.opening_balance, 8),
    BTRIM(p_reason), v_rev_id, auth.uid()
  );

  UPDATE public.financial_revisions
  SET after_snapshot = to_jsonb(v_new),
      balance_deltas = jsonb_build_object('opening_balance_delta', ROUND(p_new_opening_balance - v_old.opening_balance, 8))
  WHERE id = v_rev_id;

  PERFORM set_config('app.allow_opening_balance_rpc', '', true);
  PERFORM set_config('app.audit_reason', '', true);
  RETURN v_new;
END;
$$;

-- 7.14 ActualizaciÃ³n de close_cutoff para guardar snapshot_operating_expenses_usdt y usar tasas congeladas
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
  v_volume_usdt NUMERIC(24, 8) := 0;
  v_gross_profit_usdt NUMERIC(24, 8) := 0;
  v_bank_fees_usdt NUMERIC(24, 8) := 0;
  v_operating_expenses_usdt NUMERIC(24, 8) := 0;
  v_net_profit_usdt NUMERIC(24, 8) := 0;
BEGIN
  IF v_role IS NULL OR v_role NOT IN ('admin', 'operador_control') THEN
    RAISE EXCEPTION 'Solo admin u operador_control pueden cerrar cortes.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_cutoff FROM public.cutoffs WHERE id = p_cutoff_id FOR UPDATE;
  IF v_cutoff.id IS NULL THEN
    RAISE EXCEPTION 'El corte % no existe.', p_cutoff_id USING ERRCODE = 'no_data_found';
  END IF;
  IF v_cutoff.status NOT IN ('ABIERTO', 'REABIERTO') THEN
    RAISE EXCEPTION 'El corte % ya se encuentra CERRADO.', p_cutoff_id USING ERRCODE = 'check_violation';
  END IF;

  SELECT COUNT(*)::INTEGER,
    ROUND(COALESCE(SUM(o.amount_received_origin /
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)), 0), 8),
    ROUND(COALESCE(SUM(
      (o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date))
      - (o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date))
    ), 0), 8)
  INTO v_orders_count, v_volume_usdt, v_gross_profit_usdt
  FROM public.remittance_orders o
  WHERE o.cutoff_id = p_cutoff_id AND o.status <> 'CANCELLED';

  SELECT ROUND(COALESCE(SUM(
    COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
  ), 0), 8)
  INTO v_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE'
    AND cl.entry_type = 'EGRESO'
    AND cl.category = 'GASTO_BANCARIO';

  SELECT ROUND(COALESCE(SUM(
    COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
  ), 0), 8)
  INTO v_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE'
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE');

  v_net_profit_usdt := ROUND(v_gross_profit_usdt - v_bank_fees_usdt - v_operating_expenses_usdt, 8);

  UPDATE public.cutoffs
  SET
    status = 'CERRADO',
    closed_by = auth.uid(),
    closed_at = NOW(),
    notes = COALESCE(p_notes, notes),
    snapshot_orders_count = v_orders_count,
    snapshot_volume_usdt = v_volume_usdt,
    snapshot_gross_profit_usdt = v_gross_profit_usdt,
    snapshot_bank_fees_usdt = v_bank_fees_usdt,
    snapshot_operating_expenses_usdt = v_operating_expenses_usdt,
    snapshot_net_profit_usdt = v_net_profit_usdt
  WHERE id = p_cutoff_id
  RETURNING * INTO v_cutoff;

  RETURN v_cutoff;
END;
$$;

-- ============================================================================
-- 8. VISTAS FINANCIERAS, OPERATIVAS Y DE RENTABILIDAD RESTRINGIDAS POR ROL
-- ============================================================================

-- 8.1 Saldo de pagos recibidos
CREATE OR REPLACE VIEW public.v_payment_balances
WITH (security_invoker = true)
AS
SELECT
  op.id AS payment_id,
  op.operation_id,
  co.operation_code,
  op.currency_code,
  op.owner_account_id,
  oa.account_name AS owner_account_name,
  oa.owner_name,
  op.amount_received,
  op.accounting_usdt_rate,
  op.usdt_equivalent,
  op.verification_status,
  op.verified_by,
  op.verified_at,
  op.voucher_reference,
  op.payment_date,
  op.voucher_date,
  op.status,
  ROUND(COALESCE(SUM(pa.allocated_amount_payment_currency) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS allocated_amount,
  ROUND(COALESCE(SUM(pa.allocated_usdt_equivalent) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS allocated_usdt,
  ROUND(op.amount_received - COALESCE(SUM(pa.allocated_amount_payment_currency) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS available_amount,
  ROUND(op.usdt_equivalent - COALESCE(SUM(pa.allocated_usdt_equivalent) FILTER (WHERE pa.status = 'ACTIVE'), 0), 8) AS available_usdt
FROM public.operation_payments op
JOIN public.client_operations co ON co.id = op.operation_id
LEFT JOIN public.owner_accounts oa ON oa.id = op.owner_account_id
LEFT JOIN public.payment_allocations pa ON pa.payment_id = op.id
GROUP BY op.id, co.operation_code, oa.account_name, oa.owner_name;

-- 8.2 Cola operativa de salidas con cuenta origen y estado de verificaciÃ³n âœ…
CREATE OR REPLACE VIEW public.v_disbursement_queue
WITH (security_invoker = true)
AS
WITH disb_alloc AS (
  SELECT
    pa.disbursement_id,
    STRING_AGG(
      DISTINCT COALESCE(oa.account_name, op.currency_code) || ' (' || op.currency_code || COALESCE(' Â· Ref ' || op.voucher_reference, '') || ')',
      ' + '
    ) AS origin_accounts_summary,
    BOOL_AND(op.verification_status IN ('CONFIRMED', 'CREDIT_RECEIVABLE')) AS all_payments_confirmed,
    JSONB_AGG(
      DISTINCT jsonb_build_object(
        'payment_id', op.id,
        'currency_code', op.currency_code,
        'owner_account_name', oa.account_name,
        'verification_status', op.verification_status,
        'voucher_reference', op.voucher_reference
      )
    ) AS verification_badges,
    ROUND(COALESCE(SUM(pa.allocated_usdt_equivalent), 0), 8) AS funded_usdt
  FROM public.payment_allocations pa
  JOIN public.operation_payments op ON op.id = pa.payment_id AND op.status = 'ACTIVE'
  LEFT JOIN public.owner_accounts oa ON oa.id = op.owner_account_id
  WHERE pa.status = 'ACTIVE'
  GROUP BY pa.disbursement_id
),
disb_exec AS (
  SELECT
    de.disbursement_id,
    ROUND(COALESCE(SUM(de.delivered_amount), 0), 8) AS executed_amount_dest,
    ROUND(COALESCE(SUM(de.debited_usdt_equivalent), 0), 8) AS executed_cost_usdt,
    ROUND(COALESCE(SUM(de.fee_usdt_equivalent), 0), 8) AS executed_fee_usdt
  FROM public.disbursement_executions de
  WHERE de.status = 'ACTIVE'
  GROUP BY de.disbursement_id
)
SELECT
  od.id AS disbursement_id,
  od.operation_id,
  co.operation_code,
  co.operation_date,
  co.client_name,
  od.dest_country,
  od.dest_currency,
  od.delivery_method,
  od.beneficiary_info,
  od.requested_amount_dest,
  od.commercial_quote_mode,
  od.commercial_rate,
  od.commercial_usdt_value,
  od.status,
  od.requested_at,
  od.completed_at,
  COALESCE(da.origin_accounts_summary, 'Sin pago asignado') AS origin_accounts_summary,
  COALESCE(da.all_payments_confirmed, FALSE) AS all_payments_confirmed,
  COALESCE(da.verification_badges, '[]'::jsonb) AS verification_badges,
  COALESCE(da.funded_usdt, 0) AS funded_usdt,
  COALESCE(de.executed_amount_dest, 0) AS executed_amount_dest,
  ROUND(od.requested_amount_dest - COALESCE(de.executed_amount_dest, 0), 8) AS pending_amount_dest,
  COALESCE(de.executed_cost_usdt, 0) AS executed_cost_usdt,
  COALESCE(de.executed_fee_usdt, 0) AS executed_fee_usdt
FROM public.operation_disbursements od
JOIN public.client_operations co ON co.id = od.operation_id
LEFT JOIN disb_alloc da ON da.disbursement_id = od.id
LEFT JOIN disb_exec de ON de.disbursement_id = od.id
WHERE (
  public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente')
  OR (public.current_user_role() = 'operador_bs' AND od.dest_currency = 'VES')
);

-- 8.3 Rentabilidad por operaciÃ³n (restringida estrictamente a admin y operador_control)
CREATE OR REPLACE VIEW public.v_operation_profitability
WITH (security_invoker = true)
AS
WITH op_pay AS (
  SELECT
    operation_id,
    ROUND(COALESCE(SUM(usdt_equivalent), 0), 8) AS received_usdt
  FROM public.operation_payments
  WHERE status = 'ACTIVE'
  GROUP BY operation_id
),
op_alloc AS (
  SELECT
    op.operation_id,
    ROUND(COALESCE(SUM(pa.allocated_usdt_equivalent), 0), 8) AS allocated_usdt
  FROM public.payment_allocations pa
  JOIN public.operation_payments op ON op.id = pa.payment_id
  WHERE pa.status = 'ACTIVE' AND op.status = 'ACTIVE'
  GROUP BY op.operation_id
),
op_exec AS (
  SELECT
    od.operation_id,
    ROUND(COALESCE(SUM(de.debited_usdt_equivalent), 0), 8) AS executed_cost_usdt,
    ROUND(COALESCE(SUM(de.fee_usdt_equivalent), 0), 8) AS bank_fees_usdt
  FROM public.disbursement_executions de
  JOIN public.operation_disbursements od ON od.id = de.disbursement_id
  WHERE de.status = 'ACTIVE'
  GROUP BY od.operation_id
)
SELECT
  co.id AS operation_id,
  co.operation_code,
  co.operation_date,
  co.cutoff_period,
  co.cutoff_id,
  co.client_name,
  co.status,
  co.reconciliation_status,
  co.legacy_order_id,
  COALESCE(p.received_usdt, 0) AS received_usdt,
  COALESCE(a.allocated_usdt, 0) AS allocated_usdt,
  ROUND(COALESCE(p.received_usdt, 0) - COALESCE(a.allocated_usdt, 0), 8) AS unallocated_usdt,
  COALESCE(e.executed_cost_usdt, 0) AS executed_cost_usdt,
  COALESCE(e.bank_fees_usdt, 0) AS bank_fees_usdt,
  ROUND(COALESCE(p.received_usdt, 0) - COALESCE(e.executed_cost_usdt, 0), 8) AS gross_profit_usdt,
  ROUND(COALESCE(p.received_usdt, 0) - COALESCE(e.executed_cost_usdt, 0) - COALESCE(e.bank_fees_usdt, 0), 8) AS net_profit_usdt,
  CASE
    WHEN COALESCE(p.received_usdt, 0) > 0
    THEN ROUND(((COALESCE(p.received_usdt, 0) - COALESCE(e.executed_cost_usdt, 0) - COALESCE(e.bank_fees_usdt, 0)) / p.received_usdt) * 100, 2)
    ELSE 0.00
  END AS net_margin_pct
FROM public.client_operations co
LEFT JOIN op_pay p ON p.operation_id = co.id
LEFT JOIN op_alloc a ON a.operation_id = co.id
LEFT JOIN op_exec e ON e.operation_id = co.id
WHERE public.current_user_role() IN ('admin', 'operador_control');

-- 8.4 Rentabilidad por orden legacy (restringida estrictamente a admin y operador_control, con origin_owner_account_id)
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
    o.origin_owner_account_id,
    o.destination_account,
    o.bot_quote_mode,
    o.bot_quote_value,
    o.amount_received_origin,
    o.amount_to_deliver_dest,
    o.status,
    COALESCE(
      (SELECT cl.frozen_usdt_rate FROM public.cash_ledger cl
       WHERE cl.order_id = o.id AND cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE'
         AND cl.entry_status = 'ACTIVE' AND cl.deleted_at IS NULL
       ORDER BY cl.created_at DESC LIMIT 1),
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)
    ) AS origin_usdt_rate,
    public.get_effective_usdt_rate(o.destination_account, o.processed_date) AS dest_usdt_rate,
    ROUND(o.amount_received_origin / COALESCE(
      (SELECT cl.frozen_usdt_rate FROM public.cash_ledger cl
       WHERE cl.order_id = o.id AND cl.entry_type = 'INGRESO' AND cl.category = 'ORDEN_CLIENTE'
         AND cl.entry_status = 'ACTIVE' AND cl.deleted_at IS NULL
       ORDER BY cl.created_at DESC LIMIT 1),
      public.get_effective_usdt_rate(o.origin_account, o.processed_date)
    ), 8) AS usdt_in,
    ROUND(o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date), 8) AS usdt_out,
    COALESCE((
      SELECT ROUND(SUM(COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))), 8)
      FROM public.cash_ledger cl
      WHERE cl.order_id = o.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category = 'GASTO_BANCARIO'
        AND cl.entry_status = 'ACTIVE'
        AND cl.deleted_at IS NULL
    ), 0) AS direct_bank_fee_usdt,
    o.created_by,
    o.created_at
  FROM public.remittance_orders o
  WHERE public.current_user_role() IN ('admin', 'operador_control')
)
SELECT
  oc.order_id, oc.operation_date, oc.cutoff_period, oc.voucher_date, oc.processed_date,
  oc.entered_at, oc.cutoff_id, oc.origin_account, oc.origin_owner_account_id, oc.destination_account,
  oc.bot_quote_mode, oc.bot_quote_value, oc.amount_received_origin, oc.amount_to_deliver_dest,
  oc.status, oc.origin_usdt_rate, oc.dest_usdt_rate, oc.usdt_in, oc.usdt_out,
  ROUND(oc.usdt_in - oc.usdt_out, 8) AS gross_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND(((oc.usdt_in - oc.usdt_out) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS gross_margin_pct,
  oc.direct_bank_fee_usdt,
  ROUND((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt, 8) AS net_order_profit_usdt,
  CASE WHEN oc.usdt_in > 0 THEN ROUND((((oc.usdt_in - oc.usdt_out) - oc.direct_bank_fee_usdt) / oc.usdt_in) * 100, 2) ELSE 0.00 END AS net_order_margin_pct,
  oc.created_by, oc.created_at
FROM order_calc oc;

-- 8.5 Rentabilidad neta diaria (restringida estrictamente a admin y operador_control, usa frozen_usdt_amount)
CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
AS
WITH daily_orders AS (
  SELECT v.processed_date AS operation_date, v.processed_date, v.cutoff_period, v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 8) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 8) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT cl.processed_date AS operation_date, cl.processed_date, cl.cutoff_period, cl.cutoff_id,
    ROUND(COALESCE(SUM(COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)))
      FILTER (WHERE cl.category = 'GASTO_BANCARIO'), 0), 8) AS total_bank_fees_usdt,
    ROUND(COALESCE(SUM(COALESCE(cl.frozen_usdt_amount, cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)))
      FILTER (WHERE cl.category IN ('RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')), 0), 8) AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.entry_type = 'EGRESO'
    AND cl.deleted_at IS NULL
    AND cl.entry_status = 'ACTIVE'
    AND cl.category IN ('GASTO_BANCARIO', 'RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE')
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT COALESCE(o.operation_date, e.operation_date) AS operation_date,
    COALESCE(o.processed_date, e.processed_date) AS processed_date,
    COALESCE(o.cutoff_period, e.cutoff_period) AS cutoff_period,
    COALESCE(o.cutoff_id, e.cutoff_id) AS cutoff_id,
    COALESCE(o.orders_count, 0) AS orders_count,
    COALESCE(o.volume_usdt, 0) AS volume_usdt,
    COALESCE(o.gross_profit_usdt, 0) AS gross_profit_usdt,
    COALESCE(e.total_bank_fees_usdt, 0) AS total_bank_fees_usdt,
    COALESCE(e.total_operating_expenses_usdt, 0) AS total_operating_expenses_usdt
  FROM daily_orders o
  FULL OUTER JOIN daily_expenses e
    ON o.processed_date = e.processed_date
   AND o.cutoff_period = e.cutoff_period
   AND o.cutoff_id IS NOT DISTINCT FROM e.cutoff_id
)
SELECT c.operation_date, c.processed_date, c.cutoff_period, c.cutoff_id,
  c.orders_count, c.volume_usdt, c.gross_profit_usdt, c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt, 8) AS net_profit_usdt,
  CASE WHEN c.volume_usdt > 0 THEN ROUND(
    ((c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt) / c.volume_usdt) * 100, 2
  ) ELSE 0.00 END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() IN ('admin', 'operador_control');

-- 8.6 Saldos por cuenta con dueÃ±o, cierre diario, sin dueÃ±o y cortes
CREATE OR REPLACE VIEW public.v_owner_accounts_balance
WITH (security_invoker = true)
AS
SELECT
  oa.id AS owner_account_id,
  oa.account_name,
  oa.owner_name,
  oa.account_code,
  oa.opening_balance,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 8) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 8) AS total_egresos,
  ROUND(
    oa.opening_balance
    + COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    8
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
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 8) AS total_ingresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 8) AS total_egresos,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'GASTO_BANCARIO'), 0), 8) AS total_bank_fees,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    8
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
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0), 8) AS total_inflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0), 8) AS total_outflows,
  ROUND(COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO' AND cl.category = 'SALIDA_JEFE'), 0), 8) AS boss_outflows,
  ROUND(
    COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'INGRESO'), 0)
    - COALESCE(SUM(cl.amount) FILTER (WHERE cl.entry_type = 'EGRESO'), 0),
    8
  ) AS net_balance,
  COUNT(cl.id)::INTEGER AS movements_count
FROM public.cash_ledger cl
WHERE cl.owner_account_id IS NULL
  AND cl.deleted_at IS NULL
  AND public.current_user_role() IN ('admin', 'operador_control')
GROUP BY cl.account_code;

CREATE OR REPLACE VIEW public.v_reporting_cutoffs
WITH (security_invoker = true)
AS
SELECT id, name, start_date, end_date, status
FROM public.cutoffs
WHERE public.current_user_role() IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs');

-- 8.7 AuditorÃ­a humanizada combinando audit_logs y financial_revisions
CREATE OR REPLACE VIEW public.v_audit_logs_humanized
WITH (security_invoker = true)
AS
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
  al.created_at,
  CASE
    WHEN al.tabla = 'financial_revisions' THEN 'RevisiÃ³n contable integral: ' || COALESCE(al.datos_nuevos->>'revision_type', '') || ' â€” ' || COALESCE(al.datos_nuevos->>'reason', al.reason, '')
    WHEN al.tabla = 'operation_payments' AND al.accion = 'UPDATE' AND (al.datos_nuevos->>'verification_status') = 'CONFIRMED' THEN 'ConfirmaciÃ³n bancaria âœ… de pago'
    WHEN al.tabla = 'cash_ledger' AND (al.datos_nuevos->>'entry_status') = 'REVERSAL_ENTRY' THEN 'Contra-asiento de reversiÃ³n contable'
    ELSE al.accion || ' en ' || al.tabla
  END AS summary_humanized
FROM public.audit_logs al
LEFT JOIN public.profiles p ON p.id = al.user_id;

-- Permisos de vistas
REVOKE ALL ON public.v_payment_balances FROM PUBLIC, anon;
GRANT SELECT ON public.v_payment_balances TO authenticated;
REVOKE ALL ON public.v_disbursement_queue FROM PUBLIC, anon;
GRANT SELECT ON public.v_disbursement_queue TO authenticated;
REVOKE ALL ON public.v_operation_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_operation_profitability TO authenticated;
REVOKE ALL ON public.v_order_profitability FROM PUBLIC, anon;
GRANT SELECT ON public.v_order_profitability TO authenticated;
REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;
REVOKE ALL ON public.v_owner_accounts_balance FROM PUBLIC, anon;
GRANT SELECT ON public.v_owner_accounts_balance TO authenticated;
REVOKE ALL ON public.v_daily_cash_closing FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_cash_closing TO authenticated;
REVOKE ALL ON public.v_unassigned_account_summary FROM PUBLIC, anon;
GRANT SELECT ON public.v_unassigned_account_summary TO authenticated;
REVOKE ALL ON public.v_reporting_cutoffs FROM PUBLIC, anon;
GRANT SELECT ON public.v_reporting_cutoffs TO authenticated;
REVOKE ALL ON public.v_audit_logs_humanized FROM PUBLIC, anon;
GRANT SELECT ON public.v_audit_logs_humanized TO authenticated;

-- Permisos de RPCs
REVOKE ALL ON FUNCTION public.create_client_operation(DATE, TEXT, TEXT, JSONB, JSONB, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_client_operation(DATE, TEXT, TEXT, JSONB, JSONB, JSONB, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.add_operation_payment(UUID, TEXT, UUID, NUMERIC, DATE, DATE, TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_operation_payment(UUID, TEXT, UUID, NUMERIC, DATE, DATE, TEXT, BOOLEAN, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.confirm_operation_payment(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_operation_payment(UUID, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.add_operation_disbursement(UUID, TEXT, TEXT, TEXT, JSONB, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_operation_disbursement(UUID, TEXT, TEXT, TEXT, JSONB, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.allocate_payment_to_disbursement(UUID, UUID, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.allocate_payment_to_disbursement(UUID, UUID, NUMERIC) TO authenticated;
REVOKE ALL ON FUNCTION public.execute_disbursement(UUID, TEXT, UUID, NUMERIC, NUMERIC, DATE, TEXT, NUMERIC, TEXT, BOOLEAN, TEXT, BOOLEAN, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.execute_disbursement(UUID, TEXT, UUID, NUMERIC, NUMERIC, DATE, TEXT, NUMERIC, TEXT, BOOLEAN, TEXT, BOOLEAN, TEXT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.register_operating_outflow(DATE, DATE, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_operating_outflow(DATE, DATE, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_cash_ledger_entry_integral(UUID, NUMERIC, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_cash_ledger_entry_integral(UUID, NUMERIC, TEXT, UUID, TEXT, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.reverse_cash_ledger_entry_integral(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reverse_cash_ledger_entry_integral(UUID, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_operation_payment_integral(UUID, NUMERIC, UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_operation_payment_integral(UUID, NUMERIC, UUID, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_operation_disbursement_integral(UUID, NUMERIC, NUMERIC, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_operation_disbursement_integral(UUID, NUMERIC, NUMERIC, JSONB, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_disbursement_execution_integral(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_disbursement_execution_integral(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, TEXT, TEXT, BOOLEAN, TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.correct_owner_account_opening_balance(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_owner_account_opening_balance(UUID, NUMERIC, TEXT) TO authenticated;

-- ============================================================================
-- 9. BACKFILL ADITIVO DETERMINÃSTICO (144 Ã“RDENES Y 337 MOVIMIENTOS)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.backfill_legacy_operations_v15()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_op_id UUID;
  v_pay_id UUID;
  v_disb_id UUID;
  v_ingreso RECORD;
  v_payout RECORD;
  v_rate NUMERIC(24, 10);
  v_usdt_eq NUMERIC(24, 8);
  v_reconcil_status TEXT;
  v_reconcil_notes TEXT;
  v_migrated_ops INTEGER := 0;
  v_flagged_ops INTEGER := 0;
  v_frozen_ledger INTEGER := 0;
  v_cl RECORD;
BEGIN
  -- 1. Congelar tasas en cash_ledger histÃ³rico donde falte
  FOR v_cl IN
    SELECT id, account_code, amount, COALESCE(processed_date, operation_date, CURRENT_DATE) AS eff_date
    FROM public.cash_ledger
    WHERE frozen_usdt_rate IS NULL OR frozen_usdt_amount IS NULL
  LOOP
    v_rate := public.get_effective_usdt_rate(v_cl.account_code, v_cl.eff_date);
    UPDATE public.cash_ledger
    SET
      frozen_usdt_rate = v_rate,
      frozen_usdt_amount = ROUND(v_cl.amount / v_rate, 8)
    WHERE id = v_cl.id;
    v_frozen_ledger := v_frozen_ledger + 1;
  END LOOP;

  -- 2. Migrar Ã³rdenes legacy de forma idempotente
  FOR v_order IN
    SELECT o.*
    FROM public.remittance_orders o
    WHERE NOT EXISTS (
      SELECT 1 FROM public.client_operations co WHERE co.legacy_order_id = o.id
    )
    ORDER BY o.created_at ASC
  LOOP
    v_reconcil_status := 'OK';
    v_reconcil_notes := NULL;

    SELECT * INTO v_ingreso
    FROM public.cash_ledger cl
    WHERE cl.order_id = v_order.id
      AND cl.entry_type = 'INGRESO'
      AND cl.category = 'ORDEN_CLIENTE'
      AND cl.deleted_at IS NULL
    ORDER BY cl.created_at ASC
    LIMIT 1;

    IF v_order.status <> 'CANCELLED' AND v_ingreso.id IS NULL AND COALESCE(v_order.receivable_status, 'COLLECTED') <> 'PENDING' THEN
      v_reconcil_status := 'PENDING_RECONCILIATION';
      v_reconcil_notes := 'Orden sin asiento INGRESO ORDEN_CLIENTE en cash_ledger';
      v_flagged_ops := v_flagged_ops + 1;
    ELSIF v_ingreso.id IS NOT NULL AND v_ingreso.amount <> v_order.amount_received_origin THEN
      v_reconcil_status := 'PENDING_RECONCILIATION';
      v_reconcil_notes := 'Discrepancia entre amount_received_origin y cash_ledger.amount';
      v_flagged_ops := v_flagged_ops + 1;
    END IF;

    INSERT INTO public.client_operations (
      operation_code, operation_date, cutoff_period, cutoff_id,
      notes, status, reconciliation_status, reconciliation_notes,
      legacy_order_id, created_by, created_at
    ) VALUES (
      'LEG-' || UPPER(SUBSTRING(v_order.id::TEXT, 1, 8)),
      v_order.operation_date, v_order.cutoff_period, v_order.cutoff_id,
      v_order.notes,
      CASE v_order.status
        WHEN 'COMPLETED' THEN 'COMPLETED'
        WHEN 'PARTIAL' THEN 'PARTIAL'
        WHEN 'CANCELLED' THEN 'CANCELLED'
        ELSE 'OPEN'
      END,
      v_reconcil_status, v_reconcil_notes,
      v_order.id, v_order.created_by, v_order.created_at
    )
    RETURNING id INTO v_op_id;

    v_rate := COALESCE(
      v_ingreso.frozen_usdt_rate,
      public.get_effective_usdt_rate(v_order.origin_account, COALESCE(v_order.processed_date, v_order.operation_date))
    );
    v_usdt_eq := ROUND(v_order.amount_received_origin / v_rate, 8);

    INSERT INTO public.operation_payments (
      operation_id, currency_code, owner_account_id, amount_received,
      payment_date, voucher_date, accounting_usdt_rate, usdt_equivalent,
      rate_source, verification_status, verified_by, verified_at,
      cash_ledger_entry_id, status, created_by, created_at
    ) VALUES (
      v_op_id, v_order.origin_account,
      COALESCE(v_order.origin_owner_account_id, v_ingreso.owner_account_id),
      v_order.amount_received_origin,
      v_order.operation_date, v_order.voucher_date,
      v_rate, v_usdt_eq, 'LEGACY_BACKFILL',
      CASE
        WHEN COALESCE(v_order.receivable_status, '') = 'PENDING' THEN 'CREDIT_RECEIVABLE'
        ELSE 'CONFIRMED'
      END,
      CASE WHEN COALESCE(v_order.receivable_status, '') = 'PENDING' THEN NULL ELSE v_order.created_by END,
      CASE WHEN COALESCE(v_order.receivable_status, '') = 'PENDING' THEN NULL ELSE v_order.created_at END,
      v_ingreso.id,
      CASE WHEN v_order.status = 'CANCELLED' THEN 'REVERSED' ELSE 'ACTIVE' END,
      v_order.created_by, v_order.created_at
    )
    RETURNING id INTO v_pay_id;

    INSERT INTO public.operation_disbursements (
      operation_id, dest_country, dest_currency, requested_amount_dest,
      commercial_quote_mode, commercial_rate, commercial_usdt_rate, commercial_usdt_value,
      status, requested_at, completed_at, notes, created_by, created_at
    ) VALUES (
      v_op_id, v_order.destination_account, v_order.destination_account,
      v_order.amount_to_deliver_dest, v_order.bot_quote_mode, v_order.bot_quote_value,
      public.get_effective_usdt_rate(v_order.destination_account, COALESCE(v_order.processed_date, v_order.operation_date)),
      ROUND(v_order.amount_to_deliver_dest / public.get_effective_usdt_rate(v_order.destination_account, COALESCE(v_order.processed_date, v_order.operation_date)), 8),
      v_order.status, v_order.created_at,
      CASE WHEN v_order.status = 'COMPLETED' THEN v_order.created_at ELSE NULL END,
      v_order.notes, v_order.created_by, v_order.created_at
    )
    RETURNING id INTO v_disb_id;

    IF v_order.status <> 'CANCELLED' THEN
      INSERT INTO public.payment_allocations (
        payment_id, disbursement_id, allocated_amount_payment_currency,
        frozen_accounting_rate, allocated_usdt_equivalent, status, created_by, created_at
      ) VALUES (
        v_pay_id, v_disb_id, v_order.amount_received_origin,
        v_rate, v_usdt_eq, 'ACTIVE', v_order.created_by, v_order.created_at
      );
    END IF;

    -- Migrar ejecuciones (egresos PAGO_VES / PAGO_PAIS)
    FOR v_payout IN
      SELECT * FROM public.cash_ledger cl
      WHERE cl.order_id = v_order.id
        AND cl.entry_type = 'EGRESO'
        AND cl.category IN ('PAGO_VES', 'PAGO_PAIS')
        AND cl.deleted_at IS NULL
    LOOP
      INSERT INTO public.disbursement_executions (
        disbursement_id, paid_from_currency, paid_from_owner_account_id,
        debited_amount, delivered_currency, delivered_amount,
        effective_rate, debited_usdt_equivalent,
        execution_date, bank_or_blockchain_ref, cash_ledger_entry_id,
        status, executed_by, created_at
      ) VALUES (
        v_disb_id, v_payout.account_code, v_payout.owner_account_id,
        v_payout.amount, v_order.destination_account, v_payout.amount,
        COALESCE(v_payout.frozen_usdt_rate, 1),
        COALESCE(v_payout.frozen_usdt_amount, v_payout.amount),
        v_payout.operation_date, v_payout.notes, v_payout.id,
        'ACTIVE', v_payout.created_by, v_payout.created_at
      );
    END LOOP;

    v_migrated_ops := v_migrated_ops + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'frozen_ledger_rows', v_frozen_ledger,
    'migrated_operations', v_migrated_ops,
    'pending_reconciliation_operations', v_flagged_ops
  );
END;
$$;

-- Ejecutar backfill idempotente si hay Ã³rdenes previas sin migrar
SELECT public.backfill_legacy_operations_v15();

