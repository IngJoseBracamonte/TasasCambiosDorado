# [Frontend ODD] — Salidas Bs Tipificadas y Envíos Control

- **Feature Slug:** `09-salidas-bs-y-envios-control`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** `01-backend-odd.md`, interpretado según el contrato definitivo entregado para esta implementación.
- **Fecha:** `2026-12-16`
- **Estado:** `READY_FOR_QA` (con build pendiente por dependencias ausentes en el entorno).

---

## Stage 1 — Authorize
- **Modo:** `READ_WRITE` en `src/**` y este documento solamente.
- **Archivos autorizados para este ajuste:** `src/app/pages/cortes/cortes.component.ts`, `src/app/pages/caja/caja.component.ts`, `src/app/services/supabase.service.ts` y este documento. El alcance previo de Feature 09 conserva sus artefactos documentados bajo `src/**`.
- **Fuera de alcance:** `supabase/**`, `01-backend-odd.md`, `03-qa-use-cases.md`, rutas y configuración (sin cambios previstos).

## Stage 2 — Explore
- Leídos `AGENTS.md`, `.agents/skills/frontend-odd/SKILL.md`, el contrato backend etapa 5, modelos contables, servicio, Cortes, Atención, Operador Bs, Caja, Rentabilidad y rutas.
- La etapa 5 del documento backend contiene firmas/retornos divergentes; prevalece el contrato definitivo actualizado: seis nuevas categorías; `register_bs_outflow` retorna `{entry_id}`; `register_control_remittance` incluye `p_voucher_date` y retorna `{order_id, amount_received_origin, amount_to_deliver_dest, calculation_mode, receivable_status}`. Para INVERSE/VES registra EGRESO/PAGO_VES inmediatamente, no crea ingreso y devuelve `PENDING`; NORMAL conserva su ingreso automático y devuelve `NOT_APPLICABLE`.
- Contrato de seguimiento acordado: `receivable_status: NOT_APPLICABLE | PENDING | COLLECTED`. Un registro ATC inverso sólo admite destino VES, crea salida `PAGO_VES` inmediata, omite el ingreso automático y deja un pendiente por el monto origen; el payout inicia como `COMPLETED`. El cobro posterior es una RPC distinta, autorizada sólo para `admin`/`operador_control`.
- Atención crea órdenes directamente y calcula preview con `DIVIDE` sólo al entregar en `VES`. Operador Bs mantiene cola y pagos actuales vía `register_order_payout`. Caja tiene pestañas y solo `/caja` admite `operador_control`; Rentabilidad consulta vistas de utilidad diaria y por orden.
- No hay tests frontend existentes ni `node_modules` en el checkout.

## Stage 3 — Resolve Uncertainty
- Se mantiene intacto el flujo actual de pagos VES y se añade un formulario independiente de salidas tipificadas en Operador Bs; todas las categorías del contrato usan la nueva RPC, no inserciones directas.
- Se añade pestaña de registro ATC en Caja, compartiendo el formulario de orden con Atención. La RPC nueva se invoca exclusivamente desde Caja; Atención conserva su método actual de creación.
- Modos: `NORMAL | INVERSE`; inverso permitido sólo con `RATE`. El preview sigue la regla vigente del par (destino VES + origen `DIVIDE`: `origen / tasa`; de otro modo `origen * tasa`); inverse usa la operación algebraica inversa y redondeo de 4 decimales. El servidor sigue siendo fuente de verdad.
- En Control inverso sólo se permite destino VES: el monto destino representa Bs ya enviados; el monto origen se muestra como pendiente por cobrar, no como dinero recibido. La sección de pendientes listará modo inverso + estado pendiente y permitirá registrar el cobro real una sola vez. Fechas de operación/comprobante y corte, cuenta de origen/dueño y nota se transmiten a las RPC correspondientes.
- Atención permanece normal y sin cambios en registro. Las órdenes inversas que se vean en listados deben mostrar el origen como «Por cobrar» y no «Recibido».
- La vista diaria debe exponer `total_operating_expenses_usdt`; si falta la migración o la columna no está disponible, se muestra el error en vez de presentar una utilidad desactualizada.
- Cortes conserva la selección/asignación existente de órdenes y ofrece una sección independiente para asignar las cuatro categorías de EGRESO/VES no asignadas mediante la RPC acordada. El destino debe ser ABIERTO/REABIERTO y la lista se actualiza al éxito o por acción explícita.

## Stage 4 — Classify
- **Riesgo: High.** Afecta registros financieros, fórmula con redondeo y permisos por rol. Mitigaciones: RPC dedicada en vez de INSERT, validación de montos/pares/notas, preview de referencia, roles/rutas existentes, controles de carga y manejo de errores.

## Stage 5 — Track Before First Write

### Contratos TypeScript planeados
- `BsOutflowCategory`: `RECARGA_SALDO | DELIVERY | PAGO_SUELDO_BS | DIFERENCIA_AVANCE | PRESTAMO | PAGO_SOLICITADO`.
- `CalculationMode`: `NORMAL | INVERSE`.
- DTO de salida: `p_operation_date`, `p_cutoff_period`, `p_category`, `p_amount`, `p_owner_account_id`, `p_notes`; resultado `{ entry_id }`.
- DTO Control: `p_operation_date`, `p_cutoff_period`, `p_voucher_date`, `p_origin_account`, `p_destination_account`, `p_origin_owner_account_id`, `p_bot_quote_mode`, `p_bot_quote_value`, `p_calculation_mode`, `p_amount_received_origin`, `p_amount_to_deliver_dest`, `p_notes`; resultado `{ order_id, amount_received_origin, amount_to_deliver_dest, calculation_mode, receivable_status }`.
- `ReceivableStatus`: `NOT_APPLICABLE | PENDING | COLLECTED`, incluido en `RemittanceOrder`.
- DTO de cobro: `p_order_id`, `p_operation_date`, `p_cutoff_period`, `p_voucher_date`, `p_owner_account_id?`, `p_notes?`; resultado `{ order_id, collection_entry_id, receivable_status: 'COLLECTED' }`. El monto origen adeudado se cobra en su moneda (categoría `ORDEN_CLIENTE`) una sola vez.
- `getOrders` admite filtros por `calculation_mode` y `receivable_status`; Caja consulta `INVERSE`, `PENDING` y destino `VES`.
- Helper puro `calculateRemittanceAmount` conserva la fórmula normal y calcula inverso sólo con destino VES; redondeo de 4 decimales mediante `roundToDecimals`. `calculation_mode` y `receivable_status` se modelan y seleccionan según las columnas backend.
- `RemittanceOrder.calculation_mode` se incluye en selects de órdenes según la columna añadida por backend. `DailyNetProfit.total_operating_expenses_usdt` es obligatorio y se incluye en el select; no hay fallback que oculte una migración pendiente.

### Gateway
- `SupabaseService.registerBsOutflow(dto)` y `.registerControlRemittance(dto)` encapsulan RPCs y tipan retornos.
- Los selects/mapeos de órdenes incluyen `calculation_mode`; la consulta diaria requiere `total_operating_expenses_usdt` y propaga cualquier error de esquema.
- Para asignación manual de gastos operativos desde Cortes, `CashLedgerFilter.onlyUnassignedCutoff?: boolean` filtra `cutoff_id IS NULL` y es independiente de `onlyUnassigned`, que conserva `owner_account_id IS NULL`; `onlyStandalone?: boolean` filtra `order_id IS NULL`. La consulta especifica VES, EGRESO y las cuatro categorías operativas.
- `SupabaseService.assignOperatingExpensesToCutoff(cutoffId: string, cashLedgerIds: string[]): Promise<QueryResult<number>>` invoca `assign_operating_expenses_to_cutoff` con `p_cutoff_id` y `p_cash_ledger_ids`; el entero es la cantidad asignada.

### Acceso y estados
- `/operador-bs`: admin y operador_bs; `/caja` y `/cortes`: admin y operador_control; `/atencion`: admin y atencion_cliente. Sin cambios de rutas. PostgreSQL aplica la autorización definitiva.
- Salida Bs valida monto > 0 y nota no vacía, cuenta VES, loading/saving, éxito/error; préstamo y pago solicitado se explican como no operativos para utilidad.
- Control valida origen distinto del destino, tasa/montos > 0, inverse sólo RATE; loading/saving/error/success y fechas/corte/dueño se mantienen.
- Inverse exige destino VES; `register_control_remittance` registra los Bs salidos y no genera ingreso de origen. Caja lista sólo órdenes `INVERSE`/`PENDING`, muestra el importe y moneda pendientes y permite selección + cobro con fecha, corte, dueño origen compatible y nota opcional. Al cobrar, llama `register_control_receivable_collection`, informa el retorno y actualiza la lista. Operador de control y admin están habilitados; el RPC es autoridad de permisos.
- Rentabilidad expone total de gastos operativos cuando exista en el resultado; el net margin y net profit permanecen datos del backend.

### Criterios de aceptación
- CA-FE-01: las seis categorías se registran sólo mediante la RPC de salida, con monto positivo y nota obligatoria.
- CA-FE-02: no cambia el flujo existente de pagos de órdenes VES.
- CA-FE-03: Caja registra órdenes normal/inversas con validaciones, preview de 4 decimales y RPC únicamente para Control.
- CA-FE-04: rentabilidad muestra gastos operativos si el campo se recibe sin recalcular el neto.
- CA-FE-05: rutas/roles existentes no cambian; errores RPC y estados de carga son visibles.
- CA-FE-06: una orden inverse ATC sólo puede tener destino VES y se informa como Bs enviados + origen por cobrar, no como origen recibido.
- CA-FE-07: Caja muestra pendientes inverse y registra una colección con RPC, incluyendo cuenta origen opcional compatible; un resultado `COLLECTED` sale de la lista tras refrescar.
- CA-FE-08: se asignan egresos operativos mediante el contrato RPC sin alterar el flujo de asignación de órdenes.
- CA-FE-09: la cobranza posterior usa la fecha/período actual como defecto.

### Seguimiento pre-implementación para Cortes
- Añadir a `CashLedgerFilter` `onlyUnassignedCutoff?: boolean`, `onlyStandalone?: boolean` y `entryType?: CashEntryType`; los filtros por corte, orden y dueño son ortogonales (`cutoff_id IS NULL`, `order_id IS NULL`, `owner_account_id IS NULL`).
- `getCashLedger` consulta en `cash_ledger` sólo `account_code = 'VES'`, `entry_type = 'EGRESO'`, `cutoff_id IS NULL`, `order_id IS NULL` y las categorías `RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS`, `DIFERENCIA_AVANCE`.
- Estado local: `CashLedgerEntry[]`, set de IDs seleccionados, ID destino independiente de órdenes, carga y error específicos. La lista muestra estados de carga/error/vacío/datos; asignar deshabilitado sin destino válido o sin selección. Tras éxito se informa el conteo, se limpia la selección y se refrescan órdenes, cortes y egresos.
- Visibilidad de controles de asignación alineada a la ruta `/cortes` existente (admin/operador_control); el backend/RPC sigue siendo autoridad de autorización y valida corte/cuentas.
- No cambiar `onlyUnassigned` usado para cuentas sin propietario ni el flujo existente `assign_to_cutoff` de órdenes.

---

## Stage 6 — Implement
- **Modelos/helpers (`src/app/models/accounting.models.ts`):** se tiparon categorías BS, modos, estado de cobro, tres DTO/resultados RPC y el campo requerido de gastos. `calculateRemittanceAmount` mantiene la regla normal para VES/DIVIDE y aplica la inversa sólo a VES con `roundToDecimals(..., 4)`.
- **Gateway (`src/app/services/supabase.service.ts`):** se agregaron las RPCs de salida Bs, remesa Control, cobro de cuentas por cobrar y asignación manual a cortes con argumentos/retornos tipados; el resultado de registro Control incluye `receivable_status`; selects y filtros de órdenes incluyen `calculation_mode` y `receivable_status`. La consulta diaria requiere `total_operating_expenses_usdt` sin fallback a esquemas antiguos. `CashLedgerFilter` distingue los filtros por corte, orden y dueño, filtra por tipo de entrada y categorías; `assignOperatingExpensesToCutoff` encapsula la RPC acordada y retorna el conteo.
- **Formulario reutilizable (`src/app/shared/remittance-order-form.component.ts`):** estructura de orden compartida entre Atención y Caja; incluye fechas, dueño, tasa y preview. Inverso filtra destino a VES, describe Bs enviados y muestra monto origen «Por cobrar»; fuente oficial sigue siendo SQL.
- **Atención (`src/app/pages/atencion/atencion.component.ts`):** conserva creación normal vía `createOrder`; si una fila inversa pendiente aparece, etiqueta el importe origen como «Por cobrar».
- **Operador Bs (`src/app/pages/operador-bs/operador-bs.component.ts`):** se conserva cola y formulario de pagos, y se añade formulario independiente para las seis categorías. Éste valida monto > 0 y nota no vacía, sólo llama a `registerBsOutflow`, informa el resultado y bloquea mientras guarda. PRESTAMO/PAGO_SOLICITADO indican explícitamente que no afectan utilidad comercial.
- **Caja (`src/app/pages/caja/caja.component.ts`):** nueva pestaña ATC, invoca la RPC de Control y describe inverse como Bs enviados + origen por cobrar. Lista sólo pendientes inverse VES y registra su ingreso real por la RPC de cobro; compatible selector opcional de cuenta origen, fechas/notas, estados de carga/error y refresh. Las fechas/período por defecto de cobro posterior usan la fecha actual, no `order.cutoff_period`.
- **Cortes (`src/app/pages/cortes/cortes.component.ts`):** cambia la etiqueta del importe origen a «Recibido / Por cobrar» y marca como pendiente las filas inversas aún no cobradas. Se conserva asignación de órdenes y se añade una lista separada de egresos operativos VES no asignados, con selección y corte destino abiertos/reabiertos independientes, estados loading/error/empty y asignación por RPC. Tras éxito, refresca cortes, órdenes y egresos.
- **Auditoría (`src/app/pages/audit/audit.component.ts`):** usa etiquetas genéricas de monto origen/destino que no implican que una cuenta por cobrar ya se recibió.
- **Rentabilidad (`src/app/pages/rentabilidad/rentabilidad.component.ts`):** KPI y columna diaria de `total_operating_expenses_usdt`; neto y margen siguen siendo los valores netos del backend y no se recalculan en cliente.
- **Tests unitarios de repositorio:** no hay script ni runner frontend configurado; no se añadieron dependencias ni se creó infraestructura de pruebas.

## Stage 7 — Verify & Evidence
- **`node --experimental-strip-types --input-type=module -e "import { calculateRemittanceAmount } from './src/app/models/accounting.models.ts'; import assert from 'node:assert/strict'; assert.equal(calculateRemittanceAmount(120000, 'NORMAL', 1200, 'DIVIDE', 'VES'), 100); assert.equal(calculateRemittanceAmount(5000, 'INVERSE', 36, 'MULTIPLY', 'VES'), 138.8889); assert.equal(calculateRemittanceAmount(5000, 'INVERSE', 1200, 'DIVIDE', 'VES'), 6000000); assert.equal(calculateRemittanceAmount(5, 'NORMAL', 2, 'DIVIDE', 'USD'), 10); assert.equal(calculateRemittanceAmount(5, 'INVERSE', 2, 'MULTIPLY', 'USD'), null); assert.equal(calculateRemittanceAmount(0, 'NORMAL', 10, 'MULTIPLY', 'VES'), null); console.log('6 calculation assertions passed');"`** — PASS, seis aserciones del helper.
- **`git diff --check`** — PASS, sin errores de whitespace.
- **`npm run build`** — bloqueado por la política de ejecución de PowerShell (`npm.ps1`).
- **`npm.cmd run build`** — intentado; `ng` no se reconoce porque no existe `node_modules`. No se instalaron dependencias.
- **Criterios revisados:** CA-FE-01 a CA-FE-09 implementados; el build Angular queda pendiente por entorno sin `node_modules`.
- **Hand-off QA:** `/operador-bs`: pagos existentes y seis categorías, monto inválido, nota vacía, cuenta VES y rol. `/caja` → ATC: normal y inverse sólo destino VES, inverse MULTIPLY/DIVIDE, importe origen por cobrar y Bs enviados; comprobar que `NOT_APPLICABLE`/normal no crea un pendiente. Cobrar un pendiente y confirmar que las tres fechas/período aparecen con el día actual aunque `order.cutoff_period` sea distinto; registrar el cobro, verificar un solo ingreso `ORDEN_CLIENTE`, cambio a `COLLECTED` y desaparición tras refresh; intentar repetir el cobro y verificar error del servidor. `/cortes`: revisar bandeja de órdenes intacta; elegir egresos de las cuatro categorías permitidas, asignar varios a un corte abierto/reabierto, confirmar que desaparecen al refrescar; comprobar ausencia de PRESTAMO/PAGO_SOLICITADO, ingresos, cuentas no VES y ya asignados; validar carga/error/vacío y que un corte cerrado no pueda seleccionarse. `/atencion` y `/cortes`: inverse pendiente muestra «Por cobrar». `/rentabilidad`: confirmar neto/margen backend. Los permisos RPC del servidor son autoridad final.