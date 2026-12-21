# Etapa 1 Obligatoria — Auditoría Integral del Repositorio y Base de Datos Viva
**Feature:** `15-nucleo-multipago-multisalida-correccion-integral`  
**Fecha de auditoría:** `2026-12-21`  
**Metodología:** Organic-Driven Development (`AGENTS.md`) — Fase previa sin modificación ni eliminación de datos financieros.  
**Fuentes auditadas:** `AGENTS.md`, `.agents/skills/{backend-odd,frontend-odd,qa-functional}/SKILL.md`, `supabase/schema.sql` (4.066 líneas), `supabase/migrations/**` (10 archivos), `supabase/tests/**` (10 archivos), `src/app/**` (modelos, servicios, guards, componente compartido y 10 vistas), y metadatos en solo lectura del proyecto productivo Supabase (`wohkozjwkqgtzzufpzmt`).

---

## 1. Arquitectura Actual Real (Repositorio vs. Base de Datos Productiva)

### 1.1 Estado Cuantitativo de Producción (`wohkozjwkqgtzzufpzmt` — Solo Lectura)
| Objeto | Filas actuales | Observación crítica para migración |
| :--- | ---: | :--- |
| `public.binance_accounts` | **13** | 12 semillas del repo + `USD-EFE` (*Dolares En Efectivo*) creada en vivo el `2026-12-18`. |
| `public.owner_accounts` | **15** | Cuentas reales operativas (`Brasil` Andres, `Chile` Karla, `Colombia` Frank, `Mexico` Tsubasa, `Peru` Erick, `Ecuador` Tsubasa, `USD-PER` Erick, `Bofa-kerlin` Kerlin, `Capital One` Maria Rios, `Capital One USD` Kerlin, `Zelle Chase` Maria Rios, `Binance Jose`, `Binance Nile`, `USDT` Adolfo, `Bolivares` Adolfo). |
| `public.daily_rates` | **21** | Tasas manuales diarias (`UNIQUE (rate_date, account_code)`). |
| `public.remittance_orders` | **144** | Órdenes reales históricas registradas en producción. |
| `public.remittance_order_splits` | **0** | Tabla creada por MCP `15`, aún sin filas ni flujo UI completo. |
| `public.cash_ledger` | **337** | Movimientos reales de caja (`1` con `deleted_at IS NOT NULL`). |
| `public.cutoffs` | **0** | Tabla activa, aún sin cortes cerrados en producción. |
| `public.daily_cash_closings` | **0** | Tabla activa, aún sin arqueos guardados. |
| `public.rate_board_configs` | **10** | Configuración activa del tablero estilo Excel. |
| `public.rate_board_barinas` | **5** | Escala Barinas activa. |
| `public.rate_board_snapshots` | **3** | Fotos históricas guardadas del tablero de tasas. |
| `public.audit_logs` | **780** | Bitácora activa con trigger de inmutabilidad (`BEFORE UPDATE OR DELETE`). |

### 1.2 Mapa de Objetos Actuales (`schema.sql` vs `migrations/` vs BD Viva)
- **Modelo actual centrado en 1 orden = 1 entrada = 1 destino:**
  - `public.remittance_orders` acopla en una sola fila `origin_account`, `origin_owner_account_id`, `amount_received_origin`, `destination_account`, `amount_to_deliver_dest`, `bot_quote_mode`, `bot_quote_value` y `status`.
  -Al insertar en `remittance_orders` (cuando `calculation_mode = 'NORMAL'`), el trigger `trg_order_auto_cash_ingreso` (`fn_order_auto_cash_ingreso`) inserta automáticamente un único `INGRESO` (`ORDEN_CLIENTE`) en `public.cash_ledger` por el 100% de `amount_received_origin`.
  - Los pagos al beneficiario se insertan en `public.cash_ledger` mediante `register_order_payout` como `EGRESO` (`PAGO_VES` o `PAGO_PAIS`) con FK directa `N:1` `cash_ledger.order_id -> remittance_orders.id`, y el trigger `fn_cash_ledger_sync_order_status` suma `cl.amount` nominal contra `amount_to_deliver_dest`.
- **Evidencia operativa real (5 capturas de operación de Cambios Dorado):**
  1. **Conversión/fondeo P2P y Spot Binance (`Foto 1`):** Transferencia local de `2.900.000 COP` liquidada contra envío Spot de `845 USDT` a `AdolfoCambiosD` (`adolfos19517@gmail.com`, Orden Binance `472200644717027328`), tasa implícita `3.431,95266272 COP/USDT`.
  2. **Nómina de empleados (`Foto 2`):** Control de sueldos en USD/USDT por empleado (`Gabriela`, `Gleidy: $50`, `José: $25`, `Kati`, `Nile`, `Robert: $15`, `Total: $90`), pagados total o parcialmente en `VES` (por `Operador Bs`) o en `USDT` (por `Jefe`/`Control`).
  3. **Fondeo / envío directo en USDT (`Foto 3`):** `Operador Bs` solicita `@Jefe pásame solo 11usdt` (`robertjfg1997@gmail.com`, `Farfan321`) y `Jefe` transfiere `11 USDT` por Binance Spot (`Id: 472324468476878848`).
  4. **Grupos por cuenta con saldo corrido y recepción ATC (`Foto 4`):** Grupos separados por cuenta con dueño (`Chile Karla`, `Zelle kerlin Capital one`, `Zelle Kerlin BOFA`, `Perú erick`, `Colombia`, `Billetera USDT`). En `Colombia` se publica saldo corrido (`Van en Colombia 73.816`) y tasa comercial (`Nueva tasa Colombia 3.47`), y `Atención al Cliente` envía comprobante Nequi/Bancolombia (`$52.000,00 COP` a cuenta de Frank `09400003320`, Ref `M03673856`) + datos Pago Móvil destino (`0102 24225055 04244686216 Yakelin Castro`).
  5. **Verificación de ingreso ✅ antes del pago en Bs (`Foto 5`):** El titular/Control verifica en el banco que los `52.000 COP` entraron realmente y responde con **`✅` (`10:44 a.m.`)**; recién entonces `Operador Bs` ejecuta el Pago Móvil BDV por **`14.985,59 Bs`** (`52.000 / 3,47 = 14.985,5907...`, Ref `008455828367`).

---

## 2. Problemas Encontrados (Resumen Ejecutivo)

1. **Acoplamiento 1:1 en `remittance_orders`:** Imposibilita registrar múltiples pagos de un cliente (en igual o distinta moneda/cuenta), distribuirlos M:N hacia múltiples salidas, o financiar una salida con remanentes de varios pagos.
2. **Mezcla entre compromiso comercial y ejecución física de tesorería:** El sistema obliga a que el egreso en `cash_ledger` tenga exactamente la misma moneda que `destination_account`, impidiendo ejecutar una salida de `100.000 COP` debitando `25,64102564 USDT` directamente desde Binance sin falsear egresos en `COP`.
3. **Mutabilidad retroactiva de tasas históricas (`get_effective_usdt_rate`):** Las vistas `v_order_profitability`, `v_daily_net_profit` y `close_cutoff` no leen tasas congeladas en cada transacción; recalculan el pasado si entra un `P2P_USDT` más tarde el mismo día o si cambia `daily_rates`.
4. **Ediciones destructivas (`UPDATE` directo y `DELETE` físico latente):** No existe contabilidad por reversión y reemplazo (`append-only` auditable con lote de revisión).
5. **Pérdida silenciosa de `origin_owner_account_id` al editar desde `/rentabilidad`:** Bug activo que desvincula el ingreso de la cuenta del dueño y descuadra su balance.
6. **Categorías inválidas en el modal de edición de `/caja`:** Impiden editar movimientos reales o corregir salidas operativas de `Operador Bs`.
7. **Ausencia de estado de confirmación bancaria (`✅`) y visibilidad de cuenta origen para `Operador Bs` y `Control`.**

---

## 3. Funcionalidades Duplicadas o Incompletas

1. **`remittance_order_splits` y `create_split_remittance_order` (MCP `15`):**
   - Implementación parcial e inoperante: existe en BD remota, en `accounting.models.ts:L739-769` y `supabase.service.ts:L829-869`, pero **no tiene UI en ningún componente**, **no existe en `supabase/schema.sql` ni en `supabase/migrations/**`**, copia solo el primer tramo (`p_splits->0`) a `remittance_orders`, `register_order_payout` y `fn_cash_ledger_validate_payout` bloquean cualquier pago en la moneda del segundo tramo, `Operador Bs` no ve la orden por RLS si el primer tramo no es `VES`, y `fn_cash_ledger_sync_order_status` marca toda la orden `COMPLETED` al cubrir solo el primer tramo.
2. **`14_delivery_servicios.sql` (`public.services`, `delivery_service_id`, `delivery_usdt_cost`):**
   - Existe en `supabase/migrations/14_delivery_servicios.sql` y `supabase/tests/14-delivery-atc-servicios.test.sql`, pero **nunca se aplicó en Supabase**, no está en `schema.sql`, no existe en `src/app/**` y su costo en USDT no se descuenta en ninguna vista de rentabilidad ni corte.
3. **Doble vía de edición y borrado:**
   - Coexisten `update_cash_ledger_entry` (`06`/`10`) y `update_cash_ledger_entry_full` (MCP `15`).
   - Coexisten `update_remittance_order` (`06`/`10`/`13`) y `update_remittance_order_full` (MCP `15`).
   - Coexisten `delete_cash_ledger_entry` (borrado físico `DELETE` de MCP `07`, aún activo en BD remota) y `soft_delete_cash_income` (`10`, que solo permite anular `INGRESO` manuales `AJUSTE`/`ENTRADA_JEFE` y bloquea el 100% de los `EGRESO`).

---

## 4. Funciones SQL Conflictivas

1. **`register_control_remittance` (Colisión de sobrecarga `09` vs `14`):**
   - `09_salidas_bs_y_envios_control.sql:L418` crea la firma de 12 parámetros.
   - `14_delivery_servicios.sql:L71-90` hace `DROP` de la firma de 14 parámetros (no de la de 12) y crea una segunda función de 14 parámetros con `DEFAULT NULL` en los últimos 2. Si se ejecuta `14`, PostgreSQL lanza `ERROR 42725: function public.register_control_remittance(...) is not unique` al invocarla con 12 argumentos desde Angular (`supabase.service.ts:L538`).
2. **`update_remittance_order_full` (MCP `15`) vs `update_remittance_order` (`13`):**
   - Migración `13` (`schema.sql:L3841-3988`) validaba órdenes no canceladas, `origin <> dest`, `INVERSE -> VES`, bloqueo de cambio de moneda con pagos previos, `can_receive`/`can_send` y compatibilidad de moneda con `owner_accounts`.
   - `update_remittance_order_full` (llamada por `rentabilidad.component.ts:L676`) omitió todas esas validaciones y tampoco recalcula `status` al cambiar `amount_to_deliver_dest`.
3. **`update_cash_ledger_entry_full` (MCP `15`) vs `update_cash_ledger_entry` (`10`):**
   - Permite modificar un `INGRESO` automático `ORDEN_CLIENTE` desincronizándolo de `remittance_orders.amount_received_origin`, no valida que `account_code` coincida con `owner_accounts.account_code`, y rompe la simetría de asientos dobles (`P2P_USDT` y `TRASPASO_CUENTA`).
4. **`recalculate_order_rates` (MCP `15`) vs `close_cutoff` / `fn_protect_dates_and_closed_cutoff` (`10`):**
   - Sobrescribe `cutoffs.snapshot_*` directamente sobre cortes en estado `CERRADO`, destruyendo el snapshot histórico auditado.
5. **`save_rate_board` y `upsert_daily_rate` (`10` vs MCP `12_motivo_opcional_tasas`):**
   - En `schema.sql:L3260, L3323` exigen `p_reason` obligatorio no vacío; en BD remota `12_motivo_opcional_tasas` lo hizo opcional para no fallar con `tasas.component.ts:L670` (que envía `""`).

---

## 5. Discrepancias Frontend / Backend / Esquema Consolidado

1. **7 migraciones aplicadas por MCP en BD remota sin archivo `.sql` en `supabase/migrations/`:**
   - `auto_create_profile_on_signup`, `07_eliminar_movimiento_y_edicion_corte_cerrado`, `08_tablero_tasas_excel`, `09_historial_y_auditoria_tasas`, `fix_v_daily_net_profit_full_join`, `12_motivo_opcional_tasas`, `15_control_total_recalculo_y_splits`.
2. **Bug destructivo en `/rentabilidad` (`rentabilidad.component.ts:L570, L675-679`):**
   - `v_order_profitability` no devuelve `origin_owner_account_id`, por lo que `openOrderEditor()` carga `""` y `saveOrderChanges()` envía `p_clear_owner_account: true`, borrando el dueño de la cuenta receptora tanto en `remittance_orders` como en `cash_ledger`.
3. **Modal de edición de `/caja` roto (`caja.component.ts:L1378-1391`):**
   - Ofrece categorías inexistentes en BD (`PAGO_PROVEEDOR`, `COMPRA_DIVISA`, `GASTO_OPERATIVO`, `AJUSTE_CAJA`, `RETIRO_SOCIO`, `APORTE_SOCIO`) que disparan `check_violation`, y omite las categorías reales (`GASTO_BANCARIO`, `RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS`, `DIFERENCIA_AVANCE`, `PRESTAMO`, `PAGO_SOLICITADO`, `SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE`, `AJUSTE`).
4. **Drift de columnas/restricciones en `rate_board_configs` y `rate_board_barinas`:**
   - `schema.sql:L3004-3023` difiere de la tabla real creada por MCP `08` (`margin_pct NUMERIC(8,4)` vs `NUMERIC(14,6)`, `UNIQUE(country_label)` vs `UNIQUE(account_code)`, presencia de `updated_by`/`updated_at`).
5. **`cutoff_period` inconsistente en cobro de cuentas por cobrar (`caja.component.ts:L2070`):**
   - Envía la fecha del día (`getTodayIsoDate()`) en vez del primer día del mes (`getCurrentCutoffPeriod()`).
6. **4 archivos en `supabase/tests/**` desactualizados o con errores de sintaxis:** `01`, `03`, `06` y `14`.

---

## 6. Problemas de Precisión Matemática y Motor de Tasas

1. **`NUMERIC(14,4)` insuficiente en monto y precisión:**
   - **Riesgo de overflow:** Máximo `99.999.999,9999` (< 100 millones). Cualquier acumulado u operación de `100.000.000 COP / VES / ARS / CLP` aborta con `numeric field overflow`.
   - **Truncamiento de criptoactivos y tasas:** `100.000 COP / 3.900 = 25,64102564 USDT` pierde 4 decimales significativos al guardarse en `NUMERIC(14,4)` (`25,6410`), generando descuadres acumulados contra el saldo Spot real de Binance.
2. **Inexistencia de tasas congeladas por movimiento:**
   - `get_effective_usdt_rate(account_code, date)` (`schema.sql:L609-666`) recalcula dinámicamente:
     - Su Prioridad 1 promedia todos los `P2P_USDT` del día mezclando compras y ventas y **sin filtrar `AND cl.deleted_at IS NULL`** (`L629-634`).
     - Su Prioridad 2 (`rate_date <= p_date`) propaga hacia adelante cualquier edición pasada en `daily_rates`.
3. **Dependencia de `ves_operation` (`MULTIPLY` / `DIVIDE`) y cálculos oficiales en JavaScript:**
   - `ves_operation` falla en pares cruzados donde el destino no es `VES` (ej. `COP -> USD-USA` o `COP -> PEN`).
   - `AtencionComponent.submitOrder` (`atencion.component.ts:L194-206`) calcula `amount_to_deliver_dest` con `number` (IEEE-754) en el navegador y lo inserta directo en `remittance_orders` sin cálculo autoritativo en PostgreSQL.
4. **Falta de `snapshot_operating_expenses_usdt` en `public.cutoffs`:**
   - `close_cutoff` resta gastos operativos del `snapshot_net_profit_usdt`, pero no guarda la columna en `cutoffs`, dejando descuadrada visualmente la resta en la tarjeta del corte cerrado.

---

## 7. Problemas de Permisos RLS, Concurrencia e Idempotencia

1. **Exposición de rentabilidad global a todos los roles:**
   - En Migración `10` (`schema.sql:L3755, L3809`), `v_order_profitability` y `v_daily_net_profit` se configuraron con `security_invoker = false` y filtro `IN ('admin', 'operador_control', 'atencion_cliente', 'operador_bs')`, permitiendo por API REST que `atencion_cliente` y `operador_bs` lean todas las órdenes de todos los países y sus márgenes en USDT (incluso saltándose la política RLS de `remittance_orders` que limitaba `operador_bs` a `destination_account = 'VES'`).
2. **Borrado físico aún ejecutable:**
   - `public.delete_cash_ledger_entry(uuid, text)` (`SECURITY DEFINER`) permanece activa con `GRANT EXECUTE TO authenticated` para `admin` y `operador_control`.
3. **Mutación directa de `owner_accounts.opening_balance` y `binance_accounts`:**
   - `owner_accounts_update_admin_control` permite `UPDATE` directo de `opening_balance` y `account_code` desde el cliente sin motivo obligatorio, sin historial de apertura y aunque la cuenta ya tenga movimientos históricos.
4. **Doble pago y ausencia de idempotencia / control de sobregiro:**
   - `register_order_payout` no bloquea órdenes ya `COMPLETED`, no valida `total_paid + nuevo_pago <= monto_comprometido`, no valida saldo disponible en la `owner_account` pagadora (`CU-008`), y ninguna RPC implementa `idempotency_key` (`CU-019`).

---

## 8. Riesgos de Migración

1. **144 órdenes y 337 movimientos reales en producción:** No se puede truncar ni recrear tablas destructivamente; toda migración debe ser **100% aditiva**, preservando `remittance_orders` y `cash_ledger` intactos y vinculándolos mediante claves foráneas de linaje (`legacy_order_id`, `cash_ledger_entry_id`).
2. **Congelamiento retroactivo de tasas históricas:** Al migrar las 144 órdenes y 337 movimientos existentes al nuevo modelo con tasas congeladas, debemos capturar exactamente el valor que `get_effective_usdt_rate` arroja en el instante previo a la migración (comparando snapshot `ANTES == DESPUÉS` al centésimo/diezmilésimo) para que ningún balance ni utilidad histórica cambie silenciosamente.
3. **Órdenes históricas sin relación unívoca o con ediciones previas:** Si alguna orden histórica presenta discrepancia entre `amount_received_origin` y su asiento en `cash_ledger`, o pagos superiores/inferiores sin cerrar, no debe inventarse información: debe migrarse con bandera `reconciliation_status = 'PENDING_RECONCILIATION'` y listarse en una vista/reporte de excepciones.

---

## 9. Dependencias que Deben Conservarse

1. **Autenticación y 4 roles actuales (`public.profiles` + `handle_new_auth_user`):** `admin`, `operador_control`, `atencion_cliente`, `operador_bs`.
2. **Catálogo de monedas (`public.binance_accounts`):** incluyendo las 13 monedas activas en producción (`ARS`, `BRL`, `CLP`, `COP`, `EUR`, `MXN`, `PEN`, `USD-ECU`, `USD-EFE`, `USD-PER`, `USD-USA`, `USDT`, `VES`) y banderas `can_receive` / `can_send`.
3. **Cuentas con dueño (`public.owner_accounts`) y sus 15 cuentas reales actuales.**
4. **Cierre diario (`daily_cash_closings`, `v_daily_cash_closing`, `v_owner_accounts_balance`, `v_unassigned_account_summary`).**
5. **Cortes contables (`public.cutoffs`), Tablero de Tasas estilo Excel (`/tasas`, `rate_board_*`) y Exportaciones Excel (`ExcelExportService`).**
6. **Flujo ágil de `Operador Bs` (`/operador-bs`):** cola de pagos `VES` y registro de salidas operativas en `VES`, enriquecido ahora con visibilidad de cuenta receptora, badge de confirmación `✅` e historial propio.

---

## 10. Arquitectura Propuesta (Nuevo Núcleo Financiero Normalizado)

1. **Expediente Comercial (`public.client_operations`):** Cabecera de la solicitud del cliente (compatible 1:1 con `legacy_order_id`).
2. **Pagos Recibidos (`public.operation_payments`):** `1:N` por operación; soporta múltiples pagos en distintas monedas y cuentas receptoras, guarda tasa contable congelada (`unidades / 1 USDT`), equivalencia USDT exacta, estado de verificación bancaria (`PENDING_VERIFICATION` / `CONFIRMED` ✅ / `CREDIT_RECEIVABLE`) y vínculo a su asiento en `cash_ledger`.
3. **Salidas Solicitadas (`public.operation_disbursements`):** `1:N` por operación; país, moneda destino, modalidad/beneficiario, tasa comercial pactada y monto exacto a entregar al beneficiario.
4. **Asignaciones M:N (`public.payment_allocations`):** Imputa cuánto monto original (y su equivalente USDT congelado) de cada `operation_payment` financia cada `operation_disbursement`, bloqueando con `SELECT ... FOR UPDATE` que jamás se asigne más del crédito disponible del pago.
5. **Ejecuciones Reales de Tesorería (`public.disbursement_executions`):** `1:N` por salida; separa estrictamente **moneda/cuenta/monto realmente debitado** (ej. `25,64102564 USDT` desde `USDT (Adolfo)`) de **moneda/monto entregado al beneficiario** (`100.000 COP`), registrando en `cash_ledger` únicamente el débito real en `USDT` (y su comisión real si existe, sin doble descuento).
6. **Motor de Corrección Integral por Reversión y Reemplazo (`public.financial_revisions` + `cash_ledger` append-only):**
   - Prohibición total de borrado físico.
   - Toda corrección (de pago, salida, ejecución, salida operativa de `Operador Bs`, P2P, traspaso o balance inicial) genera un lote en `financial_revisions`, inserta contra-asientos `REVERSAL_ENTRY`, crea los nuevos asientos `ACTIVE`, reconstruye asignaciones y valida no-negatividad de saldos en una única transacción `ACID`.
   - En cortes `CERRADO`, preserva intacto el snapshot histórico y registra el ajuste en el período abierto (o exige reapertura formal versionada).
7. **Historial y Asiento Formal de Apertura (`public.owner_account_opening_history`):** Bloquea la edición arbitraria de `opening_balance` / `account_code` y canaliza toda corrección de apertura mediante RPC justificada y auditada.

---

## 11. Decisiones Técnicas Justificadas

1. **Precisión `NUMERIC(24, 8)` en importes/saldos y `NUMERIC(24, 10)` en tasas:** Elimina el overflow de `100.000.000` de `NUMERIC(14,4)` en `COP`/`VES`/`ARS`/`CLP` y conserva los 8 decimales exactos de `USDT` (`25.64102564`) sin errores de redondeo intermedio.
2. **Convención contable única `tasa_contable = unidades_moneda_local / 1 USDT` (`USDT = 1`):** Unifica toda valoración interna a una sola operación matemática (`equivalente_usdt = monto / tasa_contable`), aislando las convenciones comerciales al público (`commercial_quote_mode`: `DIVIDE` para `COP/Bs`, `MULTIPLY` para `PEN/Bs`, etc.) exclusivamente para calcular `amount_to_deliver` de la salida.
3. **Separación en BD entre Crédito del Cliente (`operation_payments` − `payment_allocations`) y Liquidez Física de Cuentas (`v_owner_accounts_balance` derivado de `cash_ledger`):** Impide confundir cuánto saldo tiene a favor un cliente para pedir envíos con cuánto dinero físico hay realmente en `Colombia (Frank)` o `USDT (Adolfo)`.
4. **Control de concurrencia e idempotencia en PostgreSQL:** Bloqueos pesimistas `SELECT ... FOR UPDATE` ordenados por UUID sobre pagos, salidas y cuentas pagadoras + `idempotency_key UNIQUE` en todas las RPCs transaccionales (`CU-019`, `CU-020`).
5. **Reconciliación total del repositorio SQL:** Consolidar todas las migraciones fantasma de MCP dentro de migraciones versionadas limpias y sincronizar `supabase/schema.sql` al 100% con la base instalada.
