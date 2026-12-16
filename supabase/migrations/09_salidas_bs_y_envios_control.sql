-- ============================================================================
-- MIGRACIÓN 09: Salidas Bs Tipificadas y Envíos Control con Modo Inverso
-- Idempotente para aplicar sobre una base que ya ejecutó las migraciones previas.
-- ============================================================================

-- 1. Categorías de salidas tipificadas: solo Egreso VES con comentario.
ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS cash_ledger_category_check,
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_category;

ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_category
  CHECK (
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
      'TRASPASO_CUENTA',
      'RECARGA_SALDO',
      'DELIVERY',
      'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE',
      'PRESTAMO',
      'PAGO_SOLICITADO'
    )
  );

ALTER TABLE public.cash_ledger
  DROP CONSTRAINT IF EXISTS chk_cash_ledger_bs_outflow;

ALTER TABLE public.cash_ledger
  ADD CONSTRAINT chk_cash_ledger_bs_outflow
  CHECK (
    category NOT IN (
      'RECARGA_SALDO',
      'DELIVERY',
      'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE',
      'PRESTAMO',
      'PAGO_SOLICITADO'
    )
    OR (
      account_code = 'VES'
      AND entry_type = 'EGRESO'
      AND NULLIF(BTRIM(notes), '') IS NOT NULL
    )
  );

-- La RPC es la ruta recomendada; RLS también conserva las restricciones para
-- cualquier INSERT autenticado directo de operador_bs.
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
        'PAGO_VES',
        'GASTO_BANCARIO',
        'RECARGA_SALDO',
        'DELIVERY',
        'PAGO_SUELDO_BS',
        'DIFERENCIA_AVANCE',
        'PRESTAMO',
        'PAGO_SOLICITADO'
      )
    )
  );

-- 2. Modo de cálculo persistente y auditado por trg_audit_remittance_orders.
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

-- Los inverse no son ingresos recibidos. Se preserva la validación del dueño,
-- pero se omite únicamente el ingreso automático; la RPC de Control registra
-- el egreso VES y la RPC de cobro registra después el ingreso real.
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

-- 3. Salidas de Operador Bs sin orden asociada.
-- p_notes tiene DEFAULT NULL por la regla sintáctica de PostgreSQL: una vez que
-- un argumento tiene DEFAULT, todos los argumentos siguientes también deben.
-- La validación funcional sigue haciendo obligatorio el texto no vacío.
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
    'RECARGA_SALDO',
    'DELIVERY',
    'PAGO_SUELDO_BS',
    'DIFERENCIA_AVANCE',
    'PRESTAMO',
    'PAGO_SOLICITADO'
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
    SELECT oa.account_code
    INTO v_owner_code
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
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_at,
    entered_by,
    account_code,
    owner_account_id,
    entry_type,
    category,
    amount,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    p_cutoff_period,
    p_operation_date,
    CURRENT_DATE,
    NOW(),
    auth.uid(),
    'VES',
    p_owner_account_id,
    'EGRESO',
    p_category,
    p_amount,
    BTRIM(p_notes),
    auth.uid()
  )
  RETURNING id INTO v_entry_id;

  RETURN QUERY SELECT v_entry_id;
END;
$$;

REVOKE ALL ON FUNCTION public.register_bs_outflow(DATE, DATE, TEXT, NUMERIC, UUID, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_bs_outflow(DATE, DATE, TEXT, NUMERIC, UUID, TEXT)
  TO authenticated;

-- 4. Registro Control. El ingreso ORDEN_CLIENTE solo se registra al cobrar el
--    origen; un inverse registra inmediatamente el egreso VES PAGO_VES.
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

  SELECT ba.ves_operation
  INTO v_origin_ves_operation
  FROM public.binance_accounts ba
  WHERE ba.code = p_origin_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta origen no encontrada (%).', p_origin_account
      USING ERRCODE = 'no_data_found';
  END IF;

  PERFORM 1
  FROM public.binance_accounts ba
  WHERE ba.code = p_destination_account;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cuenta destino no encontrada (%).', p_destination_account
      USING ERRCODE = 'no_data_found';
  END IF;

  IF p_bot_quote_mode IS NULL
     OR p_bot_quote_mode NOT IN ('RATE', 'FIXED_FEE', 'PERCENTAGE') THEN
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
    SELECT oa.account_code
    INTO v_owner_code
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
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_at,
    entered_by,
    origin_account,
    destination_account,
    origin_owner_account_id,
    bot_quote_mode,
    bot_quote_value,
    calculation_mode,
    receivable_status,
    amount_received_origin,
    amount_to_deliver_dest,
    notes,
    created_by
  ) VALUES (
    p_operation_date,
    p_cutoff_period,
    p_voucher_date,
    CURRENT_DATE,
    NOW(),
    auth.uid(),
    p_origin_account,
    p_destination_account,
    p_origin_owner_account_id,
    p_bot_quote_mode,
    p_bot_quote_value,
    v_mode,
    v_receivable_status,
    v_amount_origin,
    v_amount_dest,
    p_notes,
    auth.uid()
  )
  RETURNING id INTO v_order_id;

  IF v_mode = 'INVERSE' THEN
    INSERT INTO public.cash_ledger (
      operation_date,
      cutoff_period,
      voucher_date,
      processed_date,
      entered_at,
      entered_by,
      account_code,
      entry_type,
      category,
      amount,
      order_id,
      notes,
      created_by
    ) VALUES (
      p_operation_date,
      p_cutoff_period,
      p_voucher_date,
      CURRENT_DATE,
      NOW(),
      auth.uid(),
      'VES',
      'EGRESO',
      'PAGO_VES',
      v_amount_dest,
      v_order_id,
      COALESCE(p_notes, 'Envío VES asociado a remesa inversa'),
      auth.uid()
    )
    RETURNING id INTO v_payout_entry_id;
  END IF;

  RETURN QUERY
  SELECT v_order_id, v_amount_origin, v_amount_dest, v_mode, v_receivable_status;
END;
$$;

REVOKE ALL ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_control_remittance(
  DATE, DATE, DATE, TEXT, TEXT, UUID, TEXT, NUMERIC, TEXT, NUMERIC, NUMERIC, TEXT
) TO authenticated;

-- 5. Cobro posterior de la cuenta por cobrar creada por una remesa inverse.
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

  SELECT *
  INTO v_order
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
    SELECT oa.account_code
    INTO v_owner_code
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
    operation_date,
    cutoff_period,
    voucher_date,
    processed_date,
    entered_at,
    entered_by,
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
    p_cutoff_period,
    p_voucher_date,
    CURRENT_DATE,
    NOW(),
    auth.uid(),
    v_order.origin_account,
    p_owner_account_id,
    'INGRESO',
    'ORDEN_CLIENTE',
    v_order.amount_received_origin,
    v_order.id,
    COALESCE(p_notes, 'Cobro de cuenta por cobrar de remesa inverse'),
    auth.uid()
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

-- 6. Asignación manual de salidas operativas standalone a un cutoff.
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

-- 7. Rentabilidad diaria: conserva las columnas históricas y añade al final
--    total_operating_expenses_usdt. v_order_profitability permanece sin cambios.
CREATE OR REPLACE VIEW public.v_daily_net_profit
WITH (security_invoker = true)
AS
WITH daily_orders AS (
  SELECT
    v.processed_date AS operation_date,
    v.processed_date,
    v.cutoff_period,
    v.cutoff_id,
    COUNT(*)::INTEGER AS orders_count,
    ROUND(COALESCE(SUM(v.usdt_in), 0), 4) AS volume_usdt,
    ROUND(COALESCE(SUM(v.gross_profit_usdt), 0), 4) AS gross_profit_usdt
  FROM public.v_order_profitability v
  WHERE v.status <> 'CANCELLED'
  GROUP BY v.processed_date, v.cutoff_period, v.cutoff_id
),
daily_expenses AS (
  SELECT
    cl.processed_date AS operation_date,
    cl.processed_date,
    cl.cutoff_period,
    cl.cutoff_id,
    ROUND(
      COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
        FILTER (WHERE cl.category = 'GASTO_BANCARIO'), 0),
      4
    ) AS total_bank_fees_usdt,
    ROUND(
      COALESCE(SUM(cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date))
        FILTER (WHERE cl.category IN (
          'RECARGA_SALDO',
          'DELIVERY',
          'PAGO_SUELDO_BS',
          'DIFERENCIA_AVANCE'
        )), 0),
      4
    ) AS total_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE public.current_user_role() = 'admin'
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN (
      'GASTO_BANCARIO',
      'RECARGA_SALDO',
      'DELIVERY',
      'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE'
    )
  GROUP BY cl.processed_date, cl.cutoff_period, cl.cutoff_id
),
combined AS (
  SELECT
    COALESCE(o.operation_date, e.operation_date) AS operation_date,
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
SELECT
  c.operation_date,
  c.processed_date,
  c.cutoff_period,
  c.cutoff_id,
  c.orders_count,
  c.volume_usdt,
  c.gross_profit_usdt,
  c.total_bank_fees_usdt,
  ROUND(c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt, 4) AS net_profit_usdt,
  CASE
    WHEN c.volume_usdt > 0 THEN ROUND(
      ((c.gross_profit_usdt - c.total_bank_fees_usdt - c.total_operating_expenses_usdt) / c.volume_usdt) * 100,
      2
    )
    ELSE 0.00
  END AS net_margin_pct,
  c.total_operating_expenses_usdt
FROM combined c
WHERE public.current_user_role() = 'admin';

REVOKE ALL ON public.v_daily_net_profit FROM PUBLIC, anon;
GRANT SELECT ON public.v_daily_net_profit TO authenticated;

-- 8. El cierre conserva snapshot_bank_fees_usdt y resta además los gastos
--    operativos del mismo cutoff_id, sin volver a contar las comisiones.
CREATE OR REPLACE FUNCTION public.close_cutoff(
  p_cutoff_id UUID,
  p_notes TEXT DEFAULT NULL
)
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

  SELECT
    COUNT(*)::INTEGER,
    ROUND(COALESCE(SUM(
      o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date)
    ), 0), 4),
    ROUND(COALESCE(SUM(
      (o.amount_received_origin / public.get_effective_usdt_rate(o.origin_account, o.processed_date))
      - (o.amount_to_deliver_dest / public.get_effective_usdt_rate(o.destination_account, o.processed_date))
    ), 0), 4)
  INTO v_orders_count, v_volume_usdt, v_gross_profit_usdt
  FROM public.remittance_orders o
  WHERE o.cutoff_id = p_cutoff_id
    AND o.status <> 'CANCELLED';

  SELECT ROUND(COALESCE(SUM(
    cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)
  ), 0), 4)
  INTO v_bank_fees_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category = 'GASTO_BANCARIO';

  SELECT ROUND(COALESCE(SUM(
    cl.amount / public.get_effective_usdt_rate(cl.account_code, cl.processed_date)
  ), 0), 4)
  INTO v_operating_expenses_usdt
  FROM public.cash_ledger cl
  WHERE cl.cutoff_id = p_cutoff_id
    AND cl.entry_type = 'EGRESO'
    AND cl.category IN (
      'RECARGA_SALDO',
      'DELIVERY',
      'PAGO_SUELDO_BS',
      'DIFERENCIA_AVANCE'
    );

  v_net_profit_usdt := ROUND(
    v_gross_profit_usdt - v_bank_fees_usdt - v_operating_expenses_usdt,
    4
  );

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
    snapshot_net_profit_usdt = v_net_profit_usdt
  WHERE id = p_cutoff_id
  RETURNING * INTO v_cutoff;

  RETURN v_cutoff;
END;
$$;

REVOKE ALL ON FUNCTION public.close_cutoff(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_cutoff(UUID, TEXT) TO authenticated;
