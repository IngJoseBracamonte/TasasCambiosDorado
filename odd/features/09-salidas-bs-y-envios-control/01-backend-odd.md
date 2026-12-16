# Backend ODD + Unit Tests — Salidas Bs Tipificadas y Envíos Control

- **Feature Slug:** `09-salidas-bs-y-envios-control`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-16`
- **Estado:** Implementado; ejecución SQL pendiente por falta de Supabase/psql local.

---

## Stage 1 — Authorize

- **Autorización:** lectura y escritura acotadas al backend de Feature 09.
- **Archivos modificados/autorizados:** `supabase/migrations/09_salidas_bs_y_envios_control.sql`, `supabase/schema.sql`, `supabase/tests/09-salidas-bs-y-envios-control.test.sql` y este documento.
- **Fuera de alcance y sin cambios:** `src/**`, `02-frontend-odd.md`, `03-qa-use-cases.md` y migraciones 02–06.
- **Objetos:** `cash_ledger`, `remittance_orders`, trigger `fn_order_auto_cash_ingreso`, políticas de inserción ya existentes, RPCs `register_bs_outflow`, `register_control_remittance`, `register_control_receivable_collection` y `assign_operating_expenses_to_cutoff`, vista `v_daily_net_profit` y `close_cutoff`. No se altera `v_order_profitability`.

## Stage 2 — Explore

- Se revisaron `supabase/schema.sql`, migraciones 03, 04 y 06 y el test preliminar de Feature 09.
- `cash_ledger` ya conserva las tres fechas, `entered_at`, `entered_by`, `cutoff_id` y `owner_account_id`; la auditoría universal ya observa INSERT de `cash_ledger` y `remittance_orders`.
- `fn_order_auto_cash_ingreso` crea el `INGRESO / ORDEN_CLIENTE` para remesas normales. `register_order_payout` mantiene el flujo `PAGO_VES` y el gasto bancario opcional.
- `v_order_profitability` calcula gasto por orden únicamente con `GASTO_BANCARIO`. `v_daily_net_profit` también restaba solo comisiones; `close_cutoff` guardaba el neto después de comisiones.
- El test preliminar intentaba `ROLLBACK`/`BEGIN` dentro de un bloque `DO`, usaba valores que no respetaban algunos contratos actuales y reutilizaba el registro de orden al probar otra RPC. Se reemplazó por una sola transacción con aserciones y bloques de excepción.

## Stage 3 — Resolve Uncertainty

- Se usan las seis nuevas categorías de `cash_ledger.category`; no se agrega una columna semántica adicional.
- Las seis categorías son solo `EGRESO` de `VES` y requieren comentario no vacío. Las cuatro categorías operativas son `RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS` y `DIFERENCIA_AVANCE`; `PRESTAMO` y `PAGO_SOLICITADO` afectan caja, no rentabilidad.
- Decisión de usuario: las cuatro categorías operativas se asignan manualmente a un cutoff abierto/reabierto desde la pantalla Cortes; no se infiere la asignación por fechas. Los préstamos y pagos solicitados no se incluyen en el snapshot de rentabilidad.
- Se mantiene `PAGO_VES` + `GASTO_BANCARIO` opcional de `register_order_payout`.
- Normal `RATE`: el servidor ignora el destino enviado y lo recalcula. Si destino es `VES` y `origin_account.ves_operation = 'DIVIDE'`, usa `ROUND(origen / tasa, 4)`; en otro caso `ROUND(origen * tasa, 4)`. Normal sin `RATE` conserva el monto destino positivo recibido.
- Inverse se permite solo para `RATE`; el origen se calcula con la operación inversa (DIVIDE: destino × tasa; MULTIPLY: destino ÷ tasa), redondeando a cuatro decimales. El campo `ves_operation` de la cuenta origen determina la operación cuando el destino es VES.
- Una remesa inverse solo puede tener destino `VES`. En su alta no se registra ingreso de origen: queda `receivable_status = 'PENDING'`, conserva `amount_received_origin` como deuda y registra el egreso `PAGO_VES` completo. Ese pago deja la orden `COMPLETED` para que Operador Bs no vuelva a intentar pagarla. El cobro posterior registra un solo ingreso y cambia el estado a `COLLECTED`.
- Decisión de usuario para remesas históricas: todas las inverse quedan `PENDING`, sin inferir cobro por un `ORDEN_CLIENTE` antiguo. Se exige conciliación manual de esos ingresos antes de registrar un cobro nuevo; la RPC no debe duplicar un ingreso histórico pendiente de conciliación.
- El cobro de una remesa inverse puede ocurrir después del cierre de su cutoff. En ese caso solo se permite la transición auditada `PENDING → COLLECTED`; el resto de datos del registro cerrado permanece inmutable.
- **Ajuste necesario de firma PostgreSQL:** el orden solicitado pone `p_notes` sin default después de `p_owner_account_id DEFAULT NULL`, combinación no válida en PostgreSQL. Se conserva el orden y se declara también `p_notes DEFAULT NULL`; la RPC rechaza `NULL` y texto vacío, por lo que el comentario sigue siendo obligatorio en ejecución.
- Los perfiles de negocio son `profiles.role`; los únicos roles PostgreSQL concedidos son `authenticated` (sí) y `anon`/`PUBLIC` (no). La autorización de rol también se verifica dentro de cada `SECURITY DEFINER`.

## Stage 4 — Classify

- **Riesgo:** High.
- **Riesgos principales:** permisos elevados por `SECURITY DEFINER`, integridad de salidas financieras, precisión/redondeo y mantener consistentes la vista diaria y los snapshots de cierres.
- **Mitigaciones:** `search_path = public`, verificación explícita de `current_user_role()`, validación de moneda/propietario/montos, constraints de base, ACL explícita, trigger de auditoría existente y prueba de redondeos/categorías.

## Stage 5 — Track Before First Write

### Contratos SQL

```sql
public.register_bs_outflow(
  p_operation_date date,
  p_cutoff_period date,
  p_category text,
  p_amount numeric(14,4),
  p_owner_account_id uuid default null,
  p_notes text default null
) RETURNS TABLE(entry_id uuid)
```

- Solo `admin`/`operador_bs`; categoría exclusivamente una de las seis nuevas; monto > 0; comentario `trim` no vacío; propietario opcional, existente y VES si se indica.
- Crea `EGRESO/VES`, `voucher_date = p_operation_date`, `processed_date = CURRENT_DATE`, `entered_at = NOW()`, `entered_by = auth.uid()`, `created_by = auth.uid()` y propietario indicado.
- `p_notes` tiene default únicamente por la limitación sintáctica descrita arriba; la validación no permite omitirlo efectivamente.

```sql
public.register_control_remittance(
  p_operation_date date,
  p_cutoff_period date,
  p_voucher_date date,
  p_origin_account text,
  p_destination_account text,
  p_origin_owner_account_id uuid,
  p_bot_quote_mode text,
  p_bot_quote_value numeric(14,4),
  p_calculation_mode text,
  p_amount_received_origin numeric(14,4),
  p_amount_to_deliver_dest numeric(14,4),
  p_notes text
) RETURNS TABLE(
  order_id uuid,
  amount_received_origin numeric(14,4),
  amount_to_deliver_dest numeric(14,4),
  calculation_mode text,
  receivable_status text
)
```

- Solo `admin`/`operador_control`; cuentas existentes y distintas; el propietario origen debe coincidir con la moneda (se conserva la equivalencia USD heredada); valores de cotización válidos; montos persistidos positivos.
- NORMAL `RATE` requiere origen positivo y calcula destino en PostgreSQL. NORMAL no `RATE` requiere destino positivo explícito. INVERSE solo `RATE`, requiere destino positivo y calcula origen. La RPC almacena modo normalizado a mayúsculas.
- Inserta `operation_date`, `cutoff_period`, `voucher_date`, `processed_date = CURRENT_DATE`, `entered_at = NOW()`, `entered_by = auth.uid()`, `origin_owner_account_id`, `calculation_mode`, `receivable_status` y `created_by = auth.uid()`.
- Normal crea el ingreso de origen mediante trigger y devuelve `NOT_APPLICABLE`. Inverse no crea ingreso automático; crea el egreso completo `PAGO_VES`, devuelve `PENDING` y queda `COMPLETED` por el trigger de pagos.

```sql
public.register_control_receivable_collection(
  p_order_id uuid,
  p_operation_date date,
  p_cutoff_period date,
  p_voucher_date date,
  p_owner_account_id uuid default null,
  p_notes text default null
) RETURNS TABLE(
  order_id uuid,
  collection_entry_id uuid,
  receivable_status text
)
```

- Solo `admin`/`operador_control`. Bloquea la orden con `FOR UPDATE`; permite únicamente `INVERSE/PENDING`. Rechaza normales, estado ya cobrado y cobros duplicados.
- Registra el total de `amount_received_origin` como `INGRESO/ORDEN_CLIENTE` vinculado a la orden, validando propietario con moneda origen y equivalencia USD heredada; luego cambia el estado a `COLLECTED`. No admite cobros parciales.
- Rechaza cobrar si aún existe un `INGRESO/ORDEN_CLIENTE` histórico vinculado a la orden; el usuario debe conciliarlo primero para evitar duplicar caja.

```sql
public.assign_operating_expenses_to_cutoff(
  p_cutoff_id uuid,
  p_cash_ledger_ids uuid[]
) RETURNS integer
```

- Solo `admin`/`operador_control`; exige cutoff abierto/reabierto, lista no vacía y sin IDs repetidos.
- Asigna de forma atómica únicamente filas `EGRESO` de `RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS` o `DIFERENCIA_AVANCE` que no tengan `cutoff_id` ni `order_id`. Rechaza la operación completa si falta un ID, ya está asignado o no pertenece a esas categorías.
- La asignación actualiza solo `cutoff_id`, queda auditada y hace que `close_cutoff` descuente esos gastos del snapshot.

### Integridad y permisos

| Rol de perfil | `register_bs_outflow` | `register_control_remittance` | `register_control_receivable_collection` |
|---|---:|---:|---:|
| `admin` | Sí | Sí | Sí |
| `operador_bs` | Sí | No | No |
| `operador_control` | No | Sí | Sí |
| `atencion_cliente` | No | No | No |
| anónimo / sin perfil | No | No | No |

- RLS de INSERT de `cash_ledger` conserva admin/control y permite al operador Bs exclusivamente sus egresos VES, incluidas las categorías nuevas. CHECKs no permiten categorías nuevas en otra cuenta/tipo ni sin nota. Las RPCs vuelven a validar los roles y valores; la seguridad no depende solo de RLS.
- `calculation_mode TEXT NOT NULL DEFAULT 'NORMAL' CHECK (calculation_mode IN ('NORMAL','INVERSE'))` y `receivable_status TEXT NOT NULL DEFAULT 'NOT_APPLICABLE' CHECK (receivable_status IN ('NOT_APPLICABLE','PENDING','COLLECTED'))`, con constraint de consistencia: normal ↔ `NOT_APPLICABLE`; inverse ↔ `PENDING` o `COLLECTED`.
- Triggers existentes auditan altas de orden, egreso VES, cobro y cambio de estado. El trigger de ingreso automático omite inverse; los cobros se registran solo por la RPC de collection.
- `v_daily_net_profit` conserva columnas previas y agrega al final `total_operating_expenses_usdt`. `net_profit_usdt` resta comisiones y las cuatro categorías operativas convertidas mediante `get_effective_usdt_rate(account_code, processed_date)`. Préstamo y pago solicitado quedan excluidos.
- `v_order_profitability` sigue per-order y solo descuenta `GASTO_BANCARIO`. `close_cutoff` conserva `snapshot_bank_fees_usdt` y además resta gastos operativos ligados al mismo `cutoff_id`.

### Criterios de aceptación

1. Constraint permite las seis categorías y fuerza Egreso VES con comentario; RPCs solo aceptan su ámbito definido.
2. Salidas registran fechas, auditoría y propietario correctamente, bajo los roles indicados.
3. Envíos Control recalculan correctamente NORMAL/INVERSE, para operaciones MULTIPLY/DIVIDE y con redondeo de 4 decimales.
4. Remesa normal conserva ingreso automático. Inverse destino VES genera `PAGO_VES` completo, queda `COMPLETED/PENDING` y no recibe ingreso hasta el cobro.
5. El cobro solo permite inverse pendiente, valida propietario, registra exactamente el total adeudado, cambia a `COLLECTED` y rechaza duplicados/normales.
6. Rentabilidad diaria y snapshot restan solo las categorías operativas, además de gastos bancarios; préstamo y pago solicitado no cuentan como gasto.
7. Pago VES y comisión bancaria existentes continúan funcionando; cierre diario agrega correctamente egresos.
8. La asignación manual de egresos operativos es atómica y los snapshots solo descuentan los que se asignaron al cutoff.

## Stage 6 — Implement + Unit Testing

- `supabase/migrations/09_salidas_bs_y_envios_control.sql`: migración aditiva idempotente para constraints, estados, RLS, RPCs, trigger, vista de rentabilidad y cierre. El backfill inverse usa un marcador en el comentario de columna para no reiniciar estados `COLLECTED` al reejecutar.
- `supabase/schema.sql`: definiciones finales equivalentes para instalaciones desde esquema completo.
- `supabase/tests/09-salidas-bs-y-envios-control.test.sql`: prueba transaccional con creación/cobro inverse, cierre anterior al cobro, asignación atómica de gastos a corte, rechazo de duplicados/normales/IDs inválidos, auditoría, ACL/roles, cálculos, rentabilidad y caja. Usa `BEGIN; DO $$ ... ASSERT ... EXCEPTION ... $$; ROLLBACK;`.
- Los grupos de aserciones se identifican `UT-09-01` (constraints), `UT-09-02` (salida Bs/roles), `UT-09-03` (rentabilidad), `UT-09-04` (normal), `UT-09-05` (inverse/validaciones/conciliación legacy), `UT-09-06` (cobro/duplicados), `UT-09-07` (compatibilidad pago), `UT-09-08` (rentabilidad por orden), `UT-09-09` (rentabilidad diaria/caja), `UT-09-10` (auditoría) y `UT-09-11` (asignación/cierre).
- El backfill marca todas las remesas inverse históricas como `PENDING`. Un ingreso `ORDEN_CLIENTE` previo requiere conciliación manual y bloquea un cobro nuevo hasta resolverlo; no se revierte automáticamente.
- No se modificaron las migraciones 02–06 ni los archivos de frontend/QA.

## Stage 7 — Verify & Evidence

- **Resultado real:** no se ejecutó el script SQL en una base PostgreSQL. En este entorno no están disponibles los comandos `psql` ni `supabase`; por tanto, los asserts no se declaran PASS.
- **Comando previsto en un entorno Supabase:** aplicar `supabase/migrations/09_salidas_bs_y_envios_control.sql` y luego ejecutar `supabase/tests/09-salidas-bs-y-envios-control.test.sql` en la misma base de pruebas.
- **Contrato para Frontend:** `register_control_remittance` devuelve ahora también `receivable_status`; en inverse se devuelve `PENDING` y no existe ingreso de origen hasta usar `register_control_receivable_collection`. La nueva RPC de collection retorna el ID de asiento y `COLLECTED`.
- **Hand-off QA:** verificar los seis tipos de salida, rechazo de roles/valores inválidos, fórmulas normales e inversas con ambos `ves_operation`, envío VES inverse y estado `COMPLETED/PENDING`, cobro único del total adeudado con auditoría y propietario, rentabilidad, caja diaria y compatibilidad de pagos.
