# [Frontend ODD] — Núcleo Contable Multipago, Multisalida y Corrección Integral

- **Feature Slug:** `15-nucleo-multipago-multisalida-correccion-integral`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-21`
- **Estado:** `IMPLEMENTED_PENDING_QA`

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
  - `src/app/shared/financial-correction-workspace.component.ts`
  - `src/app/app.routes.ts`
  - `src/app/app.component.ts`
  - `src/app/pages/movimientos/movimientos.component.ts`
  - `src/app/models/financial-movements.models.ts`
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
  - `src/app/pages/operador-bs/operador-bs.component.ts` consume `v_disbursement_queue` y tiene historial de salidas, pero solo consulta las últimas 40; no permite filtrar categorías ni ofrece acceso directo a la edición integral desde cada fila.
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
  3. Mostrar todo el historial de categorías de salida Bs; permitir corrección entre las seis categorías de Operador Bs solo a Admin/Control, manteniendo el motivo obligatorio y la auditoría integral. No ampliar permisos RPC para el rol Operador Bs.
  4. Crear `/movimientos` como pantalla independiente de consulta financiera para Admin/Control, con libro y resumen filtrables. Por decisión posterior del usuario, concentrar toda edición/corrección financiera transaccional en `/cortes`; `/movimientos`, Caja y demás pantallas conservan solo las acciones operativas no correctivas.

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
- El modal de edición conserva los grupos de categorías para movimientos normales/operativos generales. Excepción auditada: si el egreso pertenece a las seis categorías del Operador Bs, se permite corregirlo entre ellas (incluye sueldo → pago solicitado/préstamo); el cálculo de gasto operativo sigue contando solo las cuatro categorías operativas.
- `/cortes` abre y corrige el movimiento operativo pendiente dentro del propio centro de control, mediante la RPC integral existente.
- La edición central consulta cada movimiento por ID directamente, sin depender de límites/paginación, y muestra el error si ya no está disponible.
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

### 5.8 Historial y Corrección de Pagos Solicitados y Préstamos
- **Contrato Backend:** `register_operating_outflow` acepta las seis categorías de salida Bs (`RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS`, `DIFERENCIA_AVANCE`, `PRESTAMO`, `PAGO_SOLICITADO`). La clasificación contable operativa sigue limitada a las primeras cuatro; `PRESTAMO` y `PAGO_SOLICITADO` permanecen como egresos no operativos.
- **Gateway:** `CashLedgerFilter.offset` permite paginar `getCashLedger()` y `getAllCashLedger()` recupera todas las páginas ordenadas de forma estable. `/operador-bs` consulta el historial VES para cualquiera de las seis categorías y ofrece filtro `Todas / categoría`.
- **Presentación:** el historial distingue los estados loading/error/empty/data y mantiene los registros reversados visibles sin duplicar los contra-asientos. Un filtro por categoría facilita encontrar `Pago solicitado` y `Préstamo`; por defecto muestra las seis categorías, incluso cuando el asiento incorrecto todavía figure como sueldo.
- **Corrección y permisos:** la consulta de historial VES en `/operador-bs` es de solo lectura y no enlaza a un formulario de Caja. Admin/Control corrige desde el espacio centralizado de `/cortes`, que permite reclasificar entre las seis categorías de egresos Bs (incluye `PAGO_SUELDO_BS` → `PAGO_SOLICITADO`); exige motivo y usa `correct_cash_ledger_entry_integral`. Operador Bs no recibe acceso de edición.
- [x] **CA-FE-10:** el historial VES permite filtrar y consultar todas las páginas de egresos activos/reversados de `PRESTAMO` y `PAGO_SOLICITADO`, además de identificar registros aún categorizados como sueldo.
- [x] **CA-FE-11:** Admin/Control puede abrir una salida de Bs desde su ID, cambiar `PAGO_SUELDO_BS` a `PAGO_SOLICITADO` o `PRESTAMO` con motivo obligatorio y recibir el resultado/error del RPC; Operador Bs no recibe acción de edición.

### 5.9 Centro Financiero en `/movimientos`
- **Acceso:** ruta nueva restringida a `admin` y `operador_control`, en paridad con los permisos de rentabilidad y las RPCs de corrección.
- **Vistas:** `Libro de movimientos` (un renglón por pago, solicitud, ejecución o asiento ledger) y `Resumen por orden/operación` (rentabilidad oficial con detalle expandible). Los registros normalizados no se duplican con sus asientos ledger vinculados.
- **Búsqueda y filtros:** búsqueda por identificador/código/nota/referencia/beneficiario, fecha desde/hasta, moneda, cuenta dueña, categoría y tipo/estado; filtros funcionan sobre el conjunto completo cargado, con consultas paginadas.
- **Datos por renglón:** fecha, orden/operación, movimiento y dirección, moneda, monto, cuenta receptora/pagadora, tasa aplicada, equivalente USDT congelado, comisión/entrega cuando aplique, tasa de orden y ganancia neta oficial. Las ganancias y tasas oficiales se consumen de `v_order_profitability`/`v_operation_profitability`; no se recalculan en Angular.
- **Acciones por tipo:** esta pantalla es de consulta; mantiene confirmar pago y ejecutar salida, pero no ofrece acciones de edición/corrección. Las correcciones se realizan exclusivamente desde `/cortes`, con motivo, permisos y auditoría del backend.
- **Exportación:** Excel exporta la vista activa y su subconjunto filtrado (libro o resumen); cada archivo identifica moneda, cuenta, tasas, montos y utilidades oficiales.
- **Estados:** loading, error visible, vacío y data; botones quedan bloqueados mientras se actualiza/exporta; filtros se pueden limpiar.
- [ ] **CA-FE-12:** la tabla no duplica pagos/ejecuciones normalizados con los asientos asociados, pagina todo el historial y cada filtro reduce correctamente los resultados.
- [ ] **CA-FE-13:** ambas vistas presentan importes/tasas/cuentas y ganancia oficial; Excel exporta el subconjunto filtrado con encabezados legibles.
- [x] **CA-FE-14:** confirmar y ejecutar permanecen disponibles desde sus flujos operativos; las correcciones no se ofrecen desde `/movimientos` y se centralizan en `/cortes`.

### 5.10 Edición y Corrección Financiera Centralizada en `/cortes`
- **Decisión confirmada por el usuario:** la sección `Detalle de ingresos y envíos por orden` de `/cortes` será el único lugar para editar o corregir movimientos financieros, incluyendo registros independientes y ajustes de saldo inicial. Quitar formularios y acciones de corrección de `/caja`, `/rentabilidad`, `/movimientos`, `/operador-bs` y `/cierre-caja`. Mantener operaciones no correctivas (confirmar pagos, ejecutar envíos, asignar/crear/cerrar cortes, configurar monedas y cuentas).
- **Datos visibles por orden:** ruta, fecha, monto recibido, cuenta dueña receptora (desde `origin_owner_account_id`/`OwnerAccount`), gastos/enlaces y utilidad neta oficial desde `v_order_profitability`; no recalcular utilidad en Angular.
- **Edición de orden:** desde cada fila del detalle se abre el formulario individual reutilizando `update_remittance_order_full`, se exigen validaciones y motivo; tras guardar, recargar órdenes, detalle de ledger y rentabilidad oficial.
- **Recálculo:** permitir recálculo de una orden mediante `recalculate_order_rates(p_order_id)` y recálculo masivo del corte actualmente filtrado mediante `recalculate_order_rates(p_cutoff_id)`. Confirmar explícitamente; el backend sigue definiendo tasas/utilidades. Quitar los botones de recálculo de `/rentabilidad` y tarjetas de cortes, dejando las acciones en el detalle.
- **Movimientos independientes:** agregar en `/cortes` un libro de movimientos sin orden que incluya asientos legacy, pagos, salidas solicitadas, ejecuciones y reversas normalizadas sin duplicar asientos activos vinculados. Agregar corrección por fila con el RPC integral correspondiente (`correct_cash_ledger_entry_integral`, `reverse_cash_ledger_entry_integral`, `correct_operation_payment_integral`, `correct_operation_disbursement_integral`, `correct_disbursement_execution_integral`).
- **Balances iniciales:** mostrar cuentas dueñas y balance de apertura; la corrección se hace desde `/cortes` con `correct_owner_account_opening_balance` y motivo obligatorio. `/cierre-caja` conserva el historial y la consulta de balances, sin el formulario de edición.
- **Acceso:** únicamente `admin` y `operador_control`, en paridad con los guards y permisos RPC/RLS existentes. No ampliar permisos backend.
- **Estados:** loading/error/empty/data por sección; errores de RPC visibles; formularios bloqueados durante guardado; motivo obligatorio; refresh tras éxito.
- [x] **CA-FE-15:** el detalle de `/cortes` muestra cuenta receptora y utilidad oficial, permite editar una orden y recalcular una orden o un corte con confirmación.
- [x] **CA-FE-16:** la sección independiente permite corregir/revertir movimientos y balances iniciales desde `/cortes`, conserva las RPCs auditadas y evita duplicar registros normalizados.
- [x] **CA-FE-17:** los controles de corrección se retiraron de las demás pantallas; siguen disponibles confirmación/ejecución y configuración no correctiva; el acceso está limitado por la ruta existente a Admin/Control.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Modelos (`src/app/models/accounting.models.ts`):**
  - Tipado estricto (sin `any`) de `ClientOperation`, `OperationPayment`, `OperationDisbursement`, `PaymentAllocation`, `DisbursementExecution`, `FinancialRevision`, `OwnerAccountOpeningHistory`, `PaymentBalanceView`, `DisbursementQueueItem`, `OperationProfitabilityView`, `VALID_CASH_LEDGER_CATEGORIES`, `generateIdempotencyKey()`, y todos los DTOs de las 13 RPCs del nuevo núcleo.
  - Ampliación de `Cutoff` (`snapshot_operating_expenses_usdt`), `CashLedgerEntry` (`frozen_usdt_rate`, `frozen_usdt_amount`, `entry_status`, `employee_name`, etc.) y `HumanizedAuditLog` (`summary_humanized`).
- **Cambios en Acceso a Datos (`src/app/services/supabase.service.ts`):**
  - Nuevos métodos de consulta (`getClientOperations`, `getPaymentBalances`, `getDisbursementQueue`, `getDisbursementExecutions`, `getOperationProfitability`, `getFinancialRevisions`, `getOwnerAccountOpeningHistory`) y RPCs (`createClientOperation`, `addOperationPayment`, `confirmOperationPayment`, `addOperationDisbursement`, `allocatePaymentToDisbursement`, `executeDisbursement`, `registerOperatingOutflow`, `correctCashLedgerEntryIntegral`, `reverseCashLedgerEntryIntegral`, `correctOperationPaymentIntegral`, `correctOperationDisbursementIntegral`, `correctDisbursementExecutionIntegral`, `correctOwnerAccountOpeningBalance`).
  - Las lecturas de `disbursement_executions` seleccionan `executed_by` (columna real de la tabla) en vez de `created_by`.
  - Corrección de `getOrderProfitability()` para seleccionar `origin_owner_account_id`, `getCutoffs()`/`createCutoff()` para seleccionar `snapshot_operating_expenses_usdt`, `getAuditLogs()` para seleccionar `summary_humanized`, y `getCashLedger()` para filtrar `entry_status = 'ACTIVE'` por defecto.
- **Cambios en Guards / Rutas (`src/app/app.routes.ts`, `src/app/app.component.ts`):**
  - Restricción estricta de `/rentabilidad` a `['admin', 'operador_control']` en `roleGuard` y en `NAV_ITEMS`.
- **Cambios en Componentes Standalone (`src/app/pages/`):**
  - `atencion/atencion.component.ts`: Nuevo flujo multipago + multisalida + asignación M:N con disponibilidad en vivo (`computed()`), idempotencia y tabla de verificación bancaria (`⏳` / `✅` / `Crédito por cobrar`).
  - `operador-bs/operador-bs.component.ts`: Consumo de `v_disbursement_queue` mostrando `origin_accounts_summary` y badge `✅`/`⏳`, bloqueo de pagos sin confirmar, ejecución parcial/total `VES` vía `executeDisbursement`, salidas operativas vía `registerOperatingOutflow` con campo opcional de empleado e historial (`Activa` / `Reversada`).
  - `caja/caja.component.ts`: Se conservan las pestañas `✅ Confirmar Pagos` y `🌐 Ejecutor Universal` (soporta `USDT -> Moneda`, tasa efectiva en vivo, sobregiro/override exclusivo Admin/Control). Se retiran las acciones y entradas por query param de corrección; las operaciones de confirmar y ejecutar permanecen disponibles.
  - `cierre-caja/cierre-caja.component.ts`: Se conserva la consulta de balances e historial formal (`owner_account_opening_history`); la edición del saldo inicial queda centralizada en `/cortes`.
  - `rentabilidad/rentabilidad.component.ts`: La pantalla permanece de solo lectura para correcciones, conserva la tabla consolidada de `v_operation_profitability` y el detalle por orden; edición, anulación y recálculo se trasladan a `/cortes`.
  - `caja/caja.component.ts` (corrección QA `BUG-01`): Eliminación de mención visible a `PostgreSQL` en nota referencial de vista previa.
  - `cortes/cortes.component.ts`: Incorpora `snapshot_operating_expenses_usdt`, separa gastos operativos pendientes de otros egresos y añade el reporte filtrable por corte, detalle expandible, cuenta receptora, utilidad oficial y exportación Excel.
    - Centraliza edición, anulación y recálculo individual de órdenes, recálculo del corte filtrado y apertura de correcciones de asientos vinculados.
    - Integra el espacio de corrección independiente y actualiza datos de órdenes y movimientos tras una mutación.
  - `shared/financial-correction-workspace.component.ts`: Libro filtrable de movimientos independientes y balances de apertura; corrige o revierte asientos, pagos, salidas y ejecuciones con motivo obligatorio y los RPCs integrales existentes. Deduplica las entidades normalizadas y sus asientos activos asociados.
  - `models/order-financial-detail.models.ts` y `shared/order-financial-detail.component.ts`: Mapeo tipado de ingresos, envíos y gastos bancarios; resumen de valores USDT disponibles/faltantes; tabla de detalle compartida por Rentabilidad y Cortes.
  - `rentabilidad/rentabilidad.component.ts`: Detalle financiero expandible por orden y libro Excel con resumen y movimientos.
  - `supabase.service.ts`: Consultas paginadas de órdenes, rentabilidad y ledger por lotes de IDs; orden estable para evitar omisiones entre páginas.
  - `models/order-financial-detail.models.spec.mjs`: Pruebas AAA de movimientos vinculados y no vinculados, orden envío/comisión y USDT ausente.
  - `models/accounting.models.ts`: Catálogo compartido de las seis categorías de egreso del Operador Bs, clasificación de las cuatro categorías operativas y reglas de categorías permitidas al corregir movimientos.
  - `supabase.service.ts`: `getCashLedger()` admite `offset` con orden estable y `getAllCashLedger()` recupera todos los registros en páginas de 500.
  - `operador-bs/operador-bs.component.ts`: Historial completo VES filtrable por categoría para identificar préstamos/pagos solicitados y registros aún mal clasificados; se retira el enlace de corrección. Operador Bs conserva sus flujos operativos sin acceso de edición.
  - `caja/caja.component.ts`: Se conservan confirmación, ejecución y configuración; se retiran de la interfaz los formularios y acciones de corrección, incluidas ediciones de asientos y reversión de ingresos.
  - `models/accounting.models.spec.mjs`: Pruebas de corrección sueldo → pago solicitado/préstamo y preservación de la separación para categorías ajenas al Operador Bs.
  - `audit/audit.component.ts`: Etiquetas en español para módulos del nuevo núcleo e interpretación clara de `financial_revisions`, confirmaciones `✅` y reversiones.
  - `models/financial-movements.models.ts` y `models/financial-movements.models.spec.mjs`: Mapeo tipado de pagos, solicitudes, ejecuciones y asientos legacy; deduplicación del asiento activo ya representado por la entidad normalizada; resumen con ganancias oficiales y pruebas unitarias.
  - `supabase.service.ts`: Consultas paginadas completas para libro, pagos, salidas, ejecuciones y rentabilidad de operaciones, además de filtros por ID para abrir registros fuera de las listas iniciales.
  - `pages/movimientos/movimientos.component.ts`: Centro financiero con tabla y resumen, búsqueda, filtros por fechas, moneda, cuenta, categoría, tipo y estado; detalle expandible y exportación Excel de la vista activa filtrada, sin acciones de corrección.
  - `app.routes.ts` y `app.component.ts`: Ruta y navegación `/movimientos` protegidas para Admin/Control.
  - `caja/caja.component.ts`: Los query params de ejecución universal se conservan; se retiran los query params que abrían formularios de edición y corrección.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas:**
  ```powershell
  Set-Location "C:\Users\J_Bra\.gemini\antigravity\scratch\TasasCambiosDorado"
  npm.cmd run build
  # Exit code: 0
  # Application bundle generation complete. [4.779 seconds]
  # Initial total: 1.33 MB | 0 errores ni advertencias de compilación Angular/TypeScript

  node --experimental-strip-types --test src/app/models/accounting.models.spec.mjs src/app/models/order-financial-detail.models.spec.mjs src/app/models/financial-movements.models.spec.mjs
  # tests 8 | pass 8 | fail 0

  git diff --check
  # Exit code: 0
  ```
- **Evidencias de cumplimiento:**
  - Compilación de producción exitosa sin errores ni advertencias Angular/TypeScript.
  - Las 8 pruebas de modelos pasan: categorías de gastos, detalle por orden, asociación de comisiones, ausencia de tasas congeladas, deduplicación de pagos/ejecuciones y uso de utilidad oficial.
  - `git diff --check` pasa.
  - Correcciones de orden y movimientos tienen como destino visible `/cortes`; `/rentabilidad`, `/caja`, `/movimientos`, `/operador-bs` y `/cierre-caja` ya no exponen acciones de corrección.
  - La autenticación local redirige a `/login`; no se validó visualmente el flujo con sesión Admin/Control. Mantener pendiente el smoke test autenticado.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    1. `/atencion`: Crear operación con 2 pagos (`COP` + `USD-USA`) y 2 salidas con asignación M:N; verificar estado `⏳ Pendiente de confirmar`.
    2. `/caja` (pestaña `✅ Confirmar Pagos`): Confirmar pagos en 1 clic (`✅ Confirmado`).
    3. `/operador-bs`: Verificar que la cola VES muestra `origin_accounts_summary` y badge `✅`/`⏳`, probar bloqueo sin confirmación, ejecutar abono parcial/total VES y registrar salida operativa (`PAGO_SUELDO_BS` con empleado) verificando historial (`Activa`/`Reversada`).
    4. `/caja` (pestaña `🌐 Ejecutor Universal`): Ejecutar salida `100,000 COP` desde cuenta `USDT` verificando tasa efectiva en vivo y sobregiro/override exclusivo Admin/Control.
    5. `/cortes`: En una orden con varios ingresos/envíos, revisar fechas, importes, cuenta receptora y utilidad oficial; editar la orden y un movimiento desde el detalle usando motivo obligatorio; recalcular una orden y luego un corte concreto; validar refresco de datos y exportación Excel.
    6. `/cortes`: Buscar movimientos independientes, corregir un asiento/pago/salida/ejecución y reversar un asiento; comprobar que las reversas quedan visibles y no se duplican los asientos normalizados.
    7. `/cortes`: Corregir el balance inicial de una cuenta con motivo obligatorio y verificar el historial.
    8. `/caja`, `/movimientos`, `/operador-bs`, `/cierre-caja` y `/rentabilidad`: comprobar que no aparecen controles de corrección, y que siguen disponibles confirmar pagos, ejecutar salidas, consultar balances e historial y las demás operaciones no correctivas.
    9. `/cortes` y `/audit`: verificar gastos operativos de cortes cerrados y trazabilidad humanizada de revisiones, confirmaciones y reversiones.
    10. `/movimientos`: comprobar búsqueda, filtros, exportación y deduplicación; confirmar un pago y abrir una salida para ejecución sin ofrecer formularios de corrección.
