# [Backend ODD + Unit Tests] — Auditoría Financiera, Ingresos y Producción

- **Feature Slug:** `10-produccion-integridad-auditoria-ingresos`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-16`
- **Estado:** `IMPLEMENTED_PENDING_DATABASE_VERIFICATION`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Vistas autorizados a tocar:**
  - `public.cash_ledger` (marcas de soft delete y lectura activa)
  - `public.daily_rates`, `public.rate_board_configs`, `public.rate_board_barinas`, `public.rate_board_snapshots`
  - `public.audit_logs`, `public.remittance_orders`, `public.cutoffs`
  - `public.update_cash_ledger_entry(...)`, `public.update_remittance_order(...)`, `public.fn_protect_dates_and_closed_cutoff()`
  - `public.soft_delete_cash_income(...)`, `public.upsert_daily_rate(...)`, `public.save_rate_board(...)`
  - `public.v_order_profitability`, `public.v_daily_net_profit`, `public.v_reporting_cutoffs`
- **Archivos autorizados:**
  - `supabase/migrations/10-produccion-integridad-auditoria-ingresos.sql`
  - `supabase/schema.sql`
  - `supabase/tests/10-produccion-integridad-auditoria-ingresos.test.sql`
  - `odd/features/10-produccion-integridad-auditoria-ingresos/01-backend-odd.md`
- **Fuera de alcance explícito:**
  - Crear un modelo alternativo de cuentas por cobrar; se conserva `remittance_orders.receivable_status` y `register_control_receivable_collection`.
  - Borrar físicamente ingresos o alterar snapshots de cortes ya cerrados.

---

## Stage 2 — Explore (Exploración del Estado Actual)
- `cash_ledger` tiene trigger de auditoría, pero no marca de borrado lógico; la UI llama `delete_cash_ledger_entry`, RPC que no está en el esquema versionado.
- Las ediciones de `cash_ledger` y `remittance_orders` exigen motivo y audit log, pero las RPCs y el trigger de protección rechazan operaciones sobre cortes cerrados.
- `daily_rates` se modifica directamente desde el cliente; el trigger guarda valores anteriores/nuevos, pero no hay motivo obligatorio.
- La UI consume `rate_board_configs`, `rate_board_barinas`, `rate_board_snapshots` y `save_rate_board`; esos objetos no están en `supabase/schema.sql` ni en las migraciones versionadas.
- Las vistas de rentabilidad usan `security_invoker` y limitan filas a `admin`; `cutoffs` solo permite lectura a `admin`/`operador_control`.
- Las cuentas por cobrar existentes son remesas `INVERSE` con estados `PENDING`/`COLLECTED`, y se cobran atómicamente mediante `register_control_receivable_collection`.
- El despliegue existente es Angular en Cloudflare Pages y Supabase como backend; el workflow instala con `npm install` y no hay lockfile versionado.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Decisiones confirmadas:**
  1. No se crea otro modelo de datos de cuentas por cobrar; se completa el flujo existente de remesas inversas.
  2. Soft delete aplica solo a ingresos `AJUSTE` o `ENTRADA_JEFE` sin `order_id`; ingresos de órdenes, cobros y conversiones P2P no se anulan desde Caja.
  3. Solo `admin` y `operador_control` pueden editar montos/tasas, eliminar lógicamente ingresos y guardar tasas; cada mutación requiere motivo.
  4. `admin`/`operador_control` pueden corregir movimientos incluso si el corte está cerrado. El snapshot se conserva como evidencia original; cada corrección queda en `audit_logs`.
  5. Todos los roles autenticados pueden leer el reporte de rentabilidad; las vistas exponen solo campos del reporte y no se abre acceso general a las tablas financieras.
  6. Se conserva Cloudflare Pages para frontend y Supabase para backend. La migración de base de datos se aplica antes del despliegue del frontend; no se automatiza con credenciales privilegiadas.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `High`
- **Impacto financiero:** alto; las bajas lógicas cambian saldos derivados y las ediciones posteriores al cierre no reescriben el snapshot.
- **Seguridad/RLS:** alto; escrituras se validan en RPC por rol y no se conceden permisos directos de borrado.
- **Auditoría:** alto; cambios guardan actor, razón, estado anterior y nuevo. La bitácora no debe poder editarse ni borrarse desde roles de aplicación.
- **Mitigación:** migración aditiva/idempotente, RPCs transaccionales y snapshot de corte inmutable. Reversión de una baja mediante corrección auditada, no borrado de logs.

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC
| Objeto | Contrato |
| :--- | :--- |
| `cash_ledger.deleted_at` | `TIMESTAMPTZ NULL`; `NULL` significa activo |
| `cash_ledger.deleted_by` | `UUID NULL` → `profiles(id)` |
| `cash_ledger.deleted_reason` | `TEXT NULL`; requerido por la RPC al borrar |
| `soft_delete_cash_income(p_entry_id UUID, p_reason TEXT)` | `RETURNS BOOLEAN`; solo ingresos activos `AJUSTE`/`ENTRADA_JEFE` sin `order_id`, rol Control/Admin y motivo no vacío; soft delete auditable |
| `update_cash_ledger_entry(p_entry_id, p_amount NUMERIC(14,4), ..., p_reason TEXT)` | Conserva firma existente; permite corte cerrado solo para roles autorizados; snapshot no se modifica |
| `update_remittance_order(p_order_id, ..., p_reason TEXT)` | Conserva firma existente; sincroniza el ingreso asociado y audita ambas filas |
| `upsert_daily_rate(p_rate_date DATE, p_account_code TEXT, p_manual_usdt_rate NUMERIC(14,4), p_reason TEXT)` | Solo Control/Admin; tasa `> 0`; motivo requerido |
| `save_rate_board(p_rate_date DATE, p_bs_rate NUMERIC(14,4), p_countries JSONB, p_barinas JSONB, p_reason TEXT)` | Operación atómica; persiste tasas, configuración y snapshot; rol Control/Admin y motivo requerido |
| `v_order_profitability`, `v_daily_net_profit` | Lectura del reporte para los cuatro roles autenticados; datos calculados en PostgreSQL |
| `v_reporting_cutoffs` | `id`, `name`, `start_date`, `end_date`, `status`; lectura autenticada para filtrar el reporte |
| `audit_logs` | Inserción solo por triggers; `UPDATE`/`DELETE` bloqueados; conserva `user_id`, `tabla`, `accion`, `reason`, `datos_anteriores`, `datos_nuevos`, `created_at` |

### 5.2 Matriz de Permisos
| Rol | Reporte | Editar movimientos/tasas | Soft delete ingreso manual | `anon` |
| :--- | :---: | :---: | :---: | :---: |
| `admin` | Sí | Sí | Sí | No aplica |
| `operador_control` | Sí | Sí | Sí | No aplica |
| `atencion_cliente` | Sí | No | No | No aplica |
| `operador_bs` | Sí | No | No | No aplica |
| `anon` | No | No | No | Sin acceso |

### 5.3 Criterios de Aceptación Backend
- [ ] `soft_delete_cash_income` no elimina filas físicamente, exige motivo y rechaza órdenes/cobros vinculados.
- [ ] Las vistas de caja y saldos excluyen ingresos con `deleted_at IS NOT NULL`.
- [ ] Cualquier edición posterior al cierre guarda su razón y conserva intactos los snapshots originales.
- [ ] Tasas diarias y tablero de tasas se guardan solo por RPC, con motivo y trigger de auditoría.
- [ ] Los cuatro roles leen el reporte completo, pero solo Control/Admin pueden cambiar los datos fuente.
- [ ] El flujo existente de remesas por cobrar mantiene cobro único, consistencia de estado y auditoría.
- [ ] Los logs de auditoría no admiten UPDATE/DELETE desde ningún rol de aplicación.
- [ ] En un proyecto nuevo, las tablas de configuración del tablero requieren datos comerciales aprobados; no se siembran márgenes inventados.
- [ ] Cambios de órdenes/movimientos/cortes no pueden saltarse sus RPCs auditadas mediante UPDATE/DELETE directo.

---

## Stage 6 — Implement + Unit Testing (AAA)
- `supabase/migrations/10-produccion-integridad-auditoria-ingresos.sql` implementa columnas de borrado lógico, restricciones/grants/RLS del tablero, RPCs con motivo, revocación de UPDATE/DELETE directos para movimientos/cortes, correcciones post-cierre con snapshots preservados y vistas de rentabilidad legibles por los cuatro roles autenticados.
- `public.soft_delete_cash_income` devuelve `BOOLEAN`, no una fila de `cash_ledger`; el contrato de la Etapa 5 queda corregido.
- `public.update_remittance_order` valida tasas positivas solo para el modo `RATE`; `FIXED_FEE`/`PERCENTAGE` conservan valores cero permitidos por el esquema existente.
- `supabase/schema.sql` incorpora el mismo bloque de migración 10 para instalaciones nuevas. Los datos comerciales de `rate_board_configs` y `rate_board_barinas` deben migrarse desde la fuente aprobada por el negocio.
- `supabase/tests/10-produccion-integridad-auditoria-ingresos.test.sql` contiene aserciones AAA para soft delete, rechazo de edición de filas borradas, corrección post-cierre, edición de órdenes/tasas, motivo de auditoría, snapshot inmutable, lectura del reporte por rol y privilegios directos.

## Stage 7 — Verify & Evidence
- La sincronización `supabase/schema.sql` ↔ migración 10 fue comparada byte por byte y coincide.
- El test SQL está preparado, pero no se ejecutó: no hay cliente `psql`/Supabase CLI disponible ni se aplicó la migración a una base local o remota.
- No se aplicó la migración contra Supabase y no hay evidencia de despliegue en producción. Validar en un entorno de staging antes de liberar.
