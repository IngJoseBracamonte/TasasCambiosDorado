-- ============================================================================
-- Migración 16: Permitir a atencion_cliente consultar todos los INGRESOS
-- por cuenta en public.cash_ledger (feature: atencion-ingresos-por-cuenta)
-- ============================================================================

DROP POLICY IF EXISTS cash_ledger_select_by_role ON public.cash_ledger;

CREATE POLICY cash_ledger_select_by_role
  ON public.cash_ledger FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND (
      public.current_user_role() IN ('admin', 'operador_control')
      OR (public.current_user_role() = 'operador_bs' AND account_code = 'VES')
      OR (
        public.current_user_role() = 'atencion_cliente'
        AND (entry_type = 'INGRESO' OR category = 'ORDEN_CLIENTE')
      )
    )
  );
