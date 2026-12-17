# [Backend ODD + Unit Tests] — Reparacion de columnas faltantes

- **Feature Slug:** `11-repair-missing-columns`
- **Estado:** `IMPLEMENTED_PENDING_DATABASE_VERIFICATION`

## Stage 1 — Authorize
- Escritura autorizada en `public.remittance_orders`, `public.cash_ledger` y recreacion de `public.v_daily_net_profit`.
- Archivos: `supabase/migrations/11_repair_missing_columns.sql`, `supabase/tests/11-repair-missing-columns.test.sql`.

## Stage 2 — Explore
- El frontend reporta `remittance_orders.calculation_mode does not exist`.
- El reporte reporta `v_daily_net_profit.total_operating_expenses_usdt does not exist`.
- Las migraciones 09 y 10 contienen los objetos equivalentes, pero no hay evidencia de su aplicacion remota.

## Stage 3 — Resolve Uncertainty
- Se asume que las tablas base `cutoffs` y `owner_accounts` ya existen.
- La reparacion es aditiva e idempotente y no elimina datos.

## Stage 4 — Classify
- Riesgo: Medio/Alto por impacto en consultas financieras.
- Mitigacion: `ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE VIEW` y constraints idempotentes.

## Stage 5 — Track Before First Write
- Contrato: `remittance_orders.calculation_mode`, `receivable_status`, campos de corte y soft delete de `cash_ledger`.
- Vista: `v_daily_net_profit.total_operating_expenses_usdt`.
- Criterio: las consultas seleccionadas por el frontend dejan de devolver “column does not exist”.

## Stage 6 — Implement + Unit Testing
- Migracion correctiva aplicada como archivo versionado.
- Prueba AAA verifica la existencia de las columnas vistas.

## Stage 7 — Verify & Evidence
- Build Angular: PASS.
- Ejecutar la migracion en Supabase y luego `supabase/tests/11-repair-missing-columns.test.sql`.
