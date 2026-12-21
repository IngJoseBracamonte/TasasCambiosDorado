# [Frontend ODD] — Núcleo Contable Multipago, Multisalida y Corrección Integral

- **Feature Slug:** `15-nucleo-multipago-multisalida-correccion-integral`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-21`
- **Estado:** `READY_FOR_QA`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE` (exclusivamente en `src/**`, `package.json`, `angular.json`, `tailwind.config.js`, `tsconfig*.json` y `odd/features/15-nucleo-multipago-multisalida-correccion-integral/02-frontend-odd.md`).
- **Archivos y rutas Angular autorizados a tocar:**
  - `src/app/models/accounting.models.ts`
  - `src/app/services/supabase.service.ts`
  - `src/app/app.routes.ts`
  - `src/app/app.component.ts`
  - `src/app/pages/atencion/atencion.component.ts`
  - `src/app/pages/operador-bs/operador-bs.component.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`
  - `src/app/pages/rentabilidad/rentabilidad.component.ts`
  - `src/app/pages/cortes/cortes.component.ts`
  - `src/app/pages/audit/audit.component.ts`
  - `src/app/models/order-financial-detail.models.ts`
  - `src/app/models/order-financial-detail.models.spec.mjs`
  - `src/app/shared/order-financial-detail.component.ts`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`), reporte QA (`03-qa-use-cases.md`) y ejecución de `git commit/push`.

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md` y `supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql`:**
  - **Nuevas entidades:** `client_operations`, `operation_payments`, `operation_disbursements`, `payment_allocations`, `disbursement_executions`, `financial_revisions`, `owner_account_opening_history`.
  - **Vistas clave:** `v_payment_balances`, `v_disbursement_queue` (con `origin_accounts_summary`, `all_payments_confirmed`, `verification_badges`, `funded_usdt`, `executed_amount_dest`, `pending_amount_dest`), `v_operation_profitability`, `v_order_profitability` (ahora incluye `origin_owner_account_id`), `v_daily_net_profit`, `v_owner_accounts_balance`, `v_audit_logs_humanized` (incluye `summary_humanized`).
  - **RPCs transaccionales:** `create_client_operation`, `add_operation_payment`, `confirm_operation_payment`, `add_operation_disbursement`, `allocate_payment_to_disbursement`, `execute_disbursement`, `register_operating_outflow`, `correct_cash_ledger_entry_integral`, `reverse_cash_ledger_entry_integral`, `correct_operation_payment_integral`, `correct_operation_disbursement_integral`, `correct_disbursement_execution_integral`, `correct_owner_account_opening_balance`.
  - **Matriz RLS:** `v_operation_profitability`, `v_order_profitability` y `v_daily_net_profit` restringidas estrictamente a `admin` y `operador_control`. `v_disbursement_queue` filtra `dest_currency = 'VES'` para `operador_bs`.
- **Estado actual de componentes, guards y servicios Angular:**
  - `src/app/app.routes.ts` y `src/app/app.component.ts` exponen `/rentabilidad` a los 4 roles (fuga de paridad RLS).
  - `src/app/pages/atencion/atencion.component.ts` solo soporta órdenes 1:1 legacy (`createOrder`) sin multipago, multisalida ni asignación M:N.
  - `src/app/pages/operador-bs/operador-bs.component.ts` consume `remittance_orders` directamente, no muestra cuenta origen ni badge de confirmación bancaria (`✅` / `⏳`), y usa `register_bs_outflow` sin `idempotency_key` ni historial de salidas operativas.
  - `src/app/pages/caja/caja.component.ts` tiene categorías fantasma en el modal de edición (`PAGO_PROVEEDOR`, `COMPRA_DIVISA`, `GASTO_OPERATIVO`, `AJUSTE_CAJA`, `RETIRO_SOCIO`, `APORTE_SOCIO`), no tiene bandeja de confirmación `✅`, no tiene ejecutor universal (`USDT -> Moneda`) ni asistente de corrección integral, y envía `getTodayIsoDate()` en `receivableCollectionCutoff`.
  - `src/app/pages/cierre-caja/cierre-caja.component.ts` usa `updateOwnerAccountOpeningBalance` directo (bloqueado por el nuevo trigger) sin motivo obligatorio ni historial de apertura.
  - `src/app/pages/rentabilidad/rentabilidad.component.ts` envía `p_clear_owner_account: true` silenciosamente porque `getOrderProfitability()` no seleccionaba `origin_owner_account_id`, y no muestra `v_operation_profitability`.
  - `src/app/pages/cortes/cortes.component.ts` no muestra `snapshot_operating_expenses_usdt` en las tarjetas de cortes cerrados.
  - `src/app/pages/audit/audit.component.ts` no incluye etiquetas humanas para `financial_revisions`, `client_operations`, `operation_payments`, `operation_disbursements`, `payment_allocations`, `disbursement_executions`, `owner_account_opening_history` ni `summary_humanized`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. **¿Cómo separar vista previa local de cálculo oficial?** Todo cálculo mostrado en Angular (`computed()` para totales asignados, equivalente USDT estimado o tasa efectiva en vivo) se etiqueta como vista previa referencial; los montos y tasas oficiales persistidos provienen siempre de la respuesta de PostgreSQL.
  2. **¿Cómo evitar exponer términos técnicos en UI?** Se prohíbe mostrar nombres de tablas (`cash_ledger`, `operation_payments`), RPCs (`register_control_remittance`), códigos crudos (`PENDING_VERIFICATION`) o mencionar `PostgreSQL`/`RLS` en textos visibles al usuario. Se usan etiquetas en español limpio (`⏳ Pendiente de confirmar`, `✅ Confirmado`, `Crédito por cobrar`).
  3. **¿Cómo prevenir doble envío en operaciones financieras?** Generación de `idempotency_key` única por intento (UUID v4 vía `crypto.randomUUID()` con fallback) en `create_client_operation`, `add_operation_payment`, `execute_disbursement` y `register_operating_outflow`, además de deshabilitar botones mientras `saving() === true`.
  4. **¿Cómo corregir el bug de `origin_owner_account_id` en `/rentabilidad`?** Seleccionar `origin_owner_account_id` en `getOrderProfitability()`, inicializar `initialOriginOwnerAccountId` al abrir el editor, y enviar `p_clear_owner_account: initialOriginOwnerAccountId !== '' && ownerId === ''`.
- **Decisiones tomadas:**
  1. Mantener compatibilidad de métodos legacy vigentes (`tasas`, `monedas`, `P2P`, `traspasos`, `cierre-caja` diario) mientras se habilitan los flujos del nuevo núcleo en `/atencion`, `/operador-bs`, `/caja`, `/cierre-caja`, `/rentabilidad`, `/cortes` y `/audit`.
  2. Restringir `/rentabilidad` en `app.routes.ts` y `app.component.ts` a `['admin', 'operador_control']` en paridad 1:1 con RLS.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Alta. Múltiples tablas, vistas y 13 RPCs con precisión decimal alta y parámetros estrictos.
  - **Control de Acceso en Rutas (`roleGuard`):** Alta. Cierre de acceso a `/rentabilidad` para `atencion_cliente` y `operador_bs`.
  - **Reactividad y Estados UI (`Signals`):** Alta. Formularios dinámicos multipago/multisalida/M:N, ejecutor universal multi-moneda, y asistente de corrección integral con manejo explícito de `loading`, `error`, `empty` y `success`.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
Interfaces estrictas sin `any` en `src/app/models/accounting.models.ts`:
- `PaymentVerificationStatus = 'PENDING_VERIFICATION' | 'CONFIRMED' | 'CREDIT_RECEIVABLE'`
- `ClientOperationStatus = 'OPEN' | 'PARTIAL' | 'COMPLETED' | 'CANCELLED'`
- `ClientOperation`, `OperationPayment`, `OperationDisbursement`, `PaymentAllocation`, `DisbursementExecution`, `FinancialRevision`, `OwnerAccountOpeningHistory`
- Vistas: `PaymentBalanceView` (`v_payment_balances`), `DisbursementQueueItem` (`v_disbursement_queue`), `OperationProfitabilityView` (`v_operation_profitability`)
- DTOs de RPCs: `CreateClientOperationDto`, `AddOperationPaymentDto`, `ConfirmOperationPaymentDto`, `AddOperationDisbursementDto`, `AllocatePaymentToDisbursementDto`, `ExecuteDisbursementDto`, `RegisterOperatingOutflowDto`, `CorrectCashLedgerEntryIntegralDto`, `ReverseCashLedgerEntryIntegralDto`, `CorrectOperationPaymentIntegralDto`, `CorrectOperationDisbursementIntegralDto`, `CorrectDisbursementExecutionIntegralDto`, `CorrectOwnerAccountOpeningBalanceDto`.
- Actualización de `Cutoff` (`snapshot_operating_expenses_usdt?: number | null`), `CashLedgerEntry` (`frozen_usdt_rate`, `frozen_usdt_amount`, `entry_status`, `employee_name`, etc.) y `HumanizedAuditLog` (`summary_humanized?: string | null`).

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
Métodos en `src/app/services/supabase.service.ts` encapsulando `@supabase/supabase-js`:
- Lecturas: `getClientOperations`, `getPaymentBalances`, `getDisbursementQueue`, `getOperationProfitability`, `getFinancialRevisions`, `getOwnerAccountOpeningHistory`, `getRecentOperatingOutflows`.
- RPCs: `createClientOperation`, `addOperationPayment`, `confirmOperationPayment`, `addOperationDisbursement`, `allocatePaymentToDisbursement`, `executeDisbursement`, `registerOperatingOutflow`, `correctCashLedgerEntryIntegral`, `reverseCashLedgerEntryIntegral`, `correctOperationPaymentIntegral`, `correctOperationDisbursementIntegral`, `correctDisbursementExecutionIntegral`, `correctOwnerAccountOpeningBalance`.
- Corrección de `getOrderProfitability()` para incluir `origin_owner_account_id`, y `getCutoffs()`/`createCutoff()` para incluir `snapshot_operating_expenses_usdt`, y `getAuditLogs()` para incluir `summary_humanized`.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/atencion` | `AtencionComponent` | `admin`, `atencion_cliente` | Redirige a ruta por defecto del rol |
| `/operador-bs` | `OperadorBsComponent` | `admin`, `operador_bs` | Redirige a ruta por defecto del rol |
| `/caja` | `CajaComponent` | `admin`, `operador_control` | Redirige a ruta por defecto del rol |
| `/cierre-caja` | `CierreCajaComponent` | `admin`, `operador_control` | Redirige a ruta por defecto del rol |
| `/cortes` | `CortesComponent` | `admin`, `operador_control` | Redirige a ruta por defecto del rol |
| `/rentabilidad` | `RentabilidadComponent` | `admin`, `operador_control` | Redirige a ruta por defecto del rol |
| `/audit` | `AuditComponent` | `admin` | Redirige a ruta por defecto del rol |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:** Uso de `signal()` para formularios, filtros y modales; `computed()` para vistas previas (saldo disponible por pago, saldo pendiente por salida, tasa efectiva en vivo, cuadre de gastos en cortes).
- **Estados obligatorios cubiertos en todas las vistas:**
  - `loading`: spinners/textos de carga y deshabilitado de botones en envío.
  - `error`: banner rojo con mensaje legible en español sin nombres técnicos.
  - `empty`: mensajes claros cuando no hay operaciones, pagos pendientes o registros.
  - `success / data`: recarga reactiva inmediata desde PostgreSQL tras cada mutación exitosa.

### 5.5 Criterios de Aceptación Frontend
- [x] **CA-FE-01:** 0 usos de `any` en código nuevo/editado y 100% español limpio en UI sin fugas de nombres SQL/RPC/RLS.
- [x] **CA-FE-02:** `/rentabilidad` inaccesible para `atencion_cliente` y `operador_bs` tanto en menú como en `roleGuard`.
- [x] **CA-FE-03:** `/atencion` permite registrar operación multipago + multisalida + asignación M:N y muestra historial con estado de verificación (`⏳` / `✅` / `Crédito por cobrar`).
- [x] **CA-FE-04:** `/operador-bs` consume `v_disbursement_queue`, muestra `origin_accounts_summary` y badge `✅`/`⏳`, bloquea/alerta pagos sin confirmar, y registra salidas operativas con `idempotency_key`, campo opcional `employee_name` e historial (`Activa` / `Reversada`).
- [x] **CA-FE-05:** `/caja` incluye bandeja de confirmación `✅`, ejecutor universal multi-moneda (`USDT -> Moneda` con tasa efectiva y overrides exclusivos Admin/Control), categorías reales en modal de edición y Asistente de Corrección Integral.
- [x] **CA-FE-06:** `/cierre-caja` edita saldo de apertura vía `correct_owner_account_opening_balance` con motivo obligatorio y muestra historial de apertura; `/rentabilidad` corrige el bug de `p_clear_owner_account` y muestra `v_operation_profitability`; `/cortes` muestra `snapshot_operating_expenses_usdt`; `/audit` humaniza `financial_revisions`, `✅` y reversiones.
- [x] **CA-FE-07:** `npm run build` compila con 0 errores.

### 5.6 Corrección Solicitada: Separación y Edición de Gastos
- Las categorías operativas son exclusivamente `RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS` y `DIFERENCIA_AVANCE`.
- Las demás categorías disponibles para movimientos normales permanecen fuera de la clasificación operativa.
- `/caja` ofrece un filtro visible `Todos / Gastos operativos / Gastos normales`.
- El modal de edición muestra categorías compatibles con la clasificación original del movimiento: un gasto operativo solo puede corregirse entre categorías operativas; un gasto normal no puede cambiarse a una categoría operativa.
- `/cortes` permite abrir el movimiento operativo pendiente directamente en `/caja` y editarlo mediante la corrección integral existente.
- La navegación de edición consulta el movimiento por ID directamente, sin depender del límite/paginación de la tabla de Caja, y muestra el error de consulta si ya no está disponible.
- El backend sigue siendo autoridad final y el corte cerrado continúa protegido por las reglas contables existentes.

### 5.7 Detalle Financiero por Orden y Exportación
- **Contratos consumidos:** `OrderProfitability[]` desde `v_order_profitability`, `RemittanceOrder[]` desde `remittance_orders`, `CashLedgerEntry[]` enlazados por `order_id`, y cuentas `OwnerAccount[]` para identificar dónde se recibió el ingreso.
- **Gateway:** `SupabaseService.getCashLedgerForOrders(orderIds)` devuelve todos los movimientos `ACTIVE` y no eliminados de las órdenes; las consultas paginan y agrupan IDs para no truncar el detalle.
- **Reglas del detalle:** se muestran por separado cada ingreso y cada envío (`PAGO_VES`/`PAGO_PAIS`), fecha, moneda/cuenta, dueño, monto, nota y equivalente USDT congelado. Los gastos `GASTO_BANCARIO` se vinculan a un envío solo cuando el backend permite identificar un único evento (`execution_id` idéntico o, si falta alguno, `created_at` idéntico con un único envío candidato); IDs de ejecución contradictorios o marcas de tiempo ambiguas nunca se asocian. Si no se puede demostrar relación individual, se presentan como gasto de la orden sin asociación, sin inventar el vínculo. El equivalente individual proviene de `frozen_usdt_amount`; si no existe, UI/Excel lo marca como no disponible y no recalcula tasas.
- **Presentación:** expandir una fila en `/rentabilidad` o en el reporte de órdenes `/cortes` muestra el detalle. `/cortes` filtra por todos, sin corte o un corte específico.
- **Excel:** un archivo por reporte con hojas `Resumen por orden` y `Movimientos`, incluyendo todos los órdenes de la selección/filtro y cada asiento individual; roles `admin`/`operador_control` según guards vigentes.
- **Estados / aceptación:** loading, error visible y estado vacío; el Excel queda deshabilitado mientras carga o si no hay órdenes. Cada orden debe mostrar sus ingresos, múltiples envíos, gastos individualmente atribuibles, gastos no atribuibles por separado, cuenta de ingreso y equivalentes USDT persistidos.
- [x] **CA-FE-08:** `/rentabilidad` y `/cortes` muestran los movimientos financieros por orden, con comisiones asociadas únicamente cuando existe una relación verificable y USDT congelado sin recalcular tasas.
- [x] **CA-FE-09:** Ambas pantallas exportan el filtro actual a Excel en hojas `Resumen por orden` y `Movimientos`, con paginación completa, cuenta receptora y estado de equivalentes ausentes.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Modelos (`src/app/models/accounting.models.ts`):**
  - Tipado estricto (sin `any`) de `ClientOperation`, `OperationPayment`, `OperationDisbursement`, `PaymentAllocation`, `DisbursementExecution`, `FinancialRevision`, `OwnerAccountOpeningHistory`, `PaymentBalanceView`, `DisbursementQueueItem`, `OperationProfitabilityView`, `VALID_CASH_LEDGER_CATEGORIES`, `generateIdempotencyKey()`, y todos los DTOs de las 13 RPCs del nuevo núcleo.
  - Ampliación de `Cutoff` (`snapshot_operating_expenses_usdt`), `CashLedgerEntry` (`frozen_usdt_rate`, `frozen_usdt_amount`, `entry_status`, `employee_name`, etc.) y `HumanizedAuditLog` (`summary_humanized`).
- **Cambios en Acceso a Datos (`src/app/services/supabase.service.ts`):**
  - Nuevos métodos de consulta (`getClientOperations`, `getPaymentBalances`, `getDisbursementQueue`, `getDisbursementExecutions`, `getOperationProfitability`, `getFinancialRevisions`, `getOwnerAccountOpeningHistory`) y RPCs (`createClientOperation`, `addOperationPayment`, `confirmOperationPayment`, `addOperationDisbursement`, `allocatePaymentToDisbursement`, `executeDisbursement`, `registerOperatingOutflow`, `correctCashLedgerEntryIntegral`, `reverseCashLedgerEntryIntegral`, `correctOperationPaymentIntegral`, `correctOperationDisbursementIntegral`, `correctDisbursementExecutionIntegral`, `correctOwnerAccountOpeningBalance`).
  - Corrección de `getOrderProfitability()` para seleccionar `origin_owner_account_id`, `getCutoffs()`/`createCutoff()` para seleccionar `snapshot_operating_expenses_usdt`, `getAuditLogs()` para seleccionar `summary_humanized`, y `getCashLedger()` para filtrar `entry_status = 'ACTIVE'` por defecto.
- **Cambios en Guards / Rutas (`src/app/app.routes.ts`, `src/app/app.component.ts`):**
  - Restricción estricta de `/rentabilidad` a `['admin', 'operador_control']` en `roleGuard` y en `NAV_ITEMS`.
- **Cambios en Componentes Standalone (`src/app/pages/`):**
  - `atencion/atencion.component.ts`: Nuevo flujo multipago + multisalida + asignación M:N con disponibilidad en vivo (`computed()`), idempotencia y tabla de verificación bancaria (`⏳` / `✅` / `Crédito por cobrar`).
  - `operador-bs/operador-bs.component.ts`: Consumo de `v_disbursement_queue` mostrando `origin_accounts_summary` y badge `✅`/`⏳`, bloqueo de pagos sin confirmar, ejecución parcial/total `VES` vía `executeDisbursement`, salidas operativas vía `registerOperatingOutflow` con campo opcional de empleado e historial (`Activa` / `Reversada`).
  - `caja/caja.component.ts`: Pestañas `✅ Confirmar Pagos`, `🌐 Ejecutor Universal` (soporta `USDT -> Moneda`, tasa efectiva en vivo, sobregiro/override exclusivo Admin/Control) y `🛡️ Corrección Integral` (pagos, salidas y ejecuciones). Modal de edición de movimientos corregido con `VALID_CASH_LEDGER_CATEGORIES` y conectado a `correctCashLedgerEntryIntegral` y `reverseCashLedgerEntryIntegral`. Corrección de `receivableCollectionCutoff` a `getCurrentCutoffPeriod()`.
  - `cierre-caja/cierre-caja.component.ts`: Modal de corrección de balance inicial conectado a `correctOwnerAccountOpeningBalance` con motivo obligatorio y tabla de historial formal (`owner_account_opening_history`).
  - `rentabilidad/rentabilidad.component.ts`: Corrección del bug `p_clear_owner_account` usando `initialOriginOwnerAccountId`, nueva tabla consolidada de `v_operation_profitability`, eliminación de mención visible a `PostgreSQL` (`BUG-01`) y uso de `getRoleLabel()` en `currentRoleLabel` (`BUG-02`).
  - `caja/caja.component.ts` (corrección QA `BUG-01`): Eliminación de mención visible a `PostgreSQL` en nota referencial de vista previa.
  - `cortes/cortes.component.ts`: Incorporación de `snapshot_operating_expenses_usdt` en tarjetas de cortes cerrados y exportación Excel.
    - Separa gastos operativos pendientes de otros egresos y agrega navegación directa a Caja para corregir un gasto operativo pendiente.
    - Añade reporte de órdenes filtrable por todos los cortes, órdenes sin corte o un corte específico, con detalle expandible y exportación Excel.
  - `models/order-financial-detail.models.ts` y `shared/order-financial-detail.component.ts`: Mapeo tipado de ingresos, envíos y gastos bancarios; resumen de valores USDT disponibles/faltantes; tabla de detalle compartida por Rentabilidad y Cortes.
  - `rentabilidad/rentabilidad.component.ts`: Detalle financiero expandible por orden y libro Excel con resumen y movimientos.
  - `supabase.service.ts`: Consultas paginadas de órdenes, rentabilidad y ledger por lotes de IDs; orden estable para evitar omisiones entre páginas.
  - `models/order-financial-detail.models.spec.mjs`: Pruebas AAA de movimientos vinculados y no vinculados, orden envío/comisión y USDT ausente.
  - `audit/audit.component.ts`: Etiquetas en español para módulos del nuevo núcleo e interpretación clara de `financial_revisions`, confirmaciones `✅` y reversiones.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas (`ng build` / chequeo de tipos / barrido UI):**
  ```powershell
  Set-Location "C:\Users\J_Bra\.gemini\antigravity\scratch\TasasCambiosDorado"
  npm.cmd run build
  # Exit code: 0
  # Application bundle generation complete. [6.142 seconds]
  # Initial total: 1.25 MB | 0 errores de compilación TypeScript/Angular

  node --experimental-strip-types --test src/app/models/order-financial-detail.models.spec.mjs
  # tests 3 | pass 3 | fail 0

  Get-ChildItem -Path "src/app" -Recurse -Filter "*.ts" | Select-String -Pattern "PostgreSQL|RLS"
  # 0 coincidencias en plantillas UI (únicamente comentario JSDoc interno en accounting.models.ts:639)
  ```
- **Evidencias de cumplimiento de CA-FE-01..CA-FE-09:**
  - Compilación de producción `ng build` exitosa sin errores ni advertencias bloqueantes.
  - Paridad 1:1 verificada entre `01-backend-odd.md`, `15_nucleo_multipago_multisalida_correccion_integral.sql`, `accounting.models.ts` y `supabase.service.ts`.
  - Separación visible implementada en `/caja`: filtros `Todos`, `Gastos operativos` y `Gastos normales`.
  - Modal de corrección limita las categorías de un gasto operativo a las cuatro categorías operativas y excluye esas categorías de los movimientos normales.
  - `/cortes` permite editar directamente desde la bandeja de gastos operativos pendientes mediante navegación a `/caja?editEntryId=<id>`.
  - `/rentabilidad` y `/cortes` exponen el detalle por orden y exportan un libro con resumen y movimientos; las pruebas del mapeo pasan (3/3), incluidas asociaciones ambiguas y ejecución contradictoria.
  - `npm.cmd run build`: PASS con aplicación Angular compilada.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    1. `/atencion`: Crear operación con 2 pagos (`COP` + `USD-USA`) y 2 salidas con asignación M:N; verificar estado `⏳ Pendiente de confirmar`.
    2. `/caja` (pestaña `✅ Confirmar Pagos`): Confirmar pagos en 1 clic (`✅ Confirmado`).
    3. `/operador-bs`: Verificar que la cola VES muestra `origin_accounts_summary` y badge `✅`/`⏳`, probar bloqueo sin confirmación, ejecutar abono parcial/total VES y registrar salida operativa (`PAGO_SUELDO_BS` con empleado) verificando historial (`Activa`/`Reversada`).
    4. `/caja` (pestaña `🌐 Ejecutor Universal`): Ejecutar salida `100,000 COP` desde cuenta `USDT` verificando tasa efectiva en vivo y sobregiro/override exclusivo Admin/Control.
    5. `/caja` (modal de edición y pestaña `🛡️ Corrección Integral`): Verificar categorías reales válidas, corrección integral y reversión sin borrado físico.
    6. `/cierre-caja`: Editar balance inicial con motivo obligatorio y validar historial formal de apertura.
    7. `/rentabilidad`: Verificar bloqueo de ruta para `atencion_cliente`/`operador_bs`, conservación de `origin_owner_account_id` al editar órdenes y tabla consolidada de operaciones.
    8. `/cortes` y `/audit`: Verificar `Gastos Operativos` en cortes cerrados y trazabilidad humanizada de revisiones, confirmaciones `✅` y reversiones.
    9. `/rentabilidad` y `/cortes`: Abrir una orden con varios ingresos/envíos, validar montos, fechas, cuenta receptora y comisiones asociadas/no asociadas; exportar a Excel y comprobar las hojas `Resumen por orden` y `Movimientos`, incluyendo el filtro de corte seleccionado.
