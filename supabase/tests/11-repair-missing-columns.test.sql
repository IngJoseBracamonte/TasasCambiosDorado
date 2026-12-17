-- Unit Test SQL (AAA) - Reparacion de columnas faltantes
BEGIN;

DO $$
DECLARE
  v_calculation_mode TEXT;
  v_expense_column BOOLEAN;
  v_deleted_column BOOLEAN;
BEGIN
  -- ARRANGE
  v_calculation_mode := NULL;
  v_expense_column := FALSE;
  v_deleted_column := FALSE;

  -- ACT
  SELECT calculation_mode
  INTO v_calculation_mode
  FROM public.remittance_orders
  LIMIT 1;

  SELECT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'v_daily_net_profit'
      AND column_name = 'total_operating_expenses_usdt'
  ) INTO v_expense_column;

  SELECT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'cash_ledger'
      AND column_name = 'deleted_at'
  ) INTO v_deleted_column;

  -- ASSERT
  ASSERT v_calculation_mode IS NOT NULL
    OR NOT EXISTS (SELECT 1 FROM public.remittance_orders),
    'UT-11-01: calculation_mode debe existir y ser utilizable';
  ASSERT v_expense_column,
    'UT-11-02: v_daily_net_profit debe exponer total_operating_expenses_usdt';
  ASSERT v_deleted_column,
    'UT-11-03: cash_ledger debe exponer deleted_at';
END;
$$;

ROLLBACK;
