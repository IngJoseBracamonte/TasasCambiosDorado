# [Frontend ODD] — Tres Fechas, Huella Inmutable y Cortes Reales

- **Feature Slug:** `03-tres-fechas-y-cortes`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-14`
- **Estado:** `READY_FOR_QA`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Archivos y rutas Angular autorizados a tocar:**
  - `src/app/models/accounting.models.ts`
  - `src/app/services/supabase.service.ts`
  - `src/app/app.routes.ts`
  - `src/app/app.component.ts`
  - `src/app/pages/atencion/atencion.component.ts`
  - `src/app/pages/cortes/cortes.component.ts` *(nuevo componente)*
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/rentabilidad/rentabilidad.component.ts`
  - `odd/features/03-tres-fechas-y-cortes/02-frontend-odd.md`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`) y reporte QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - Tabla `public.cutoffs` (`id`, `name`, `start_date`, `end_date`, `status` IN `ABIERTO | CERRADO | REABIERTO`, `closed_by`, `closed_at`, `reopened_by`, `reopened_at`, `notes`, `snapshot_*`, `created_by`, `created_at`).
  - Columnas nuevas en `remittance_orders`, `cash_ledger`, `v_order_profitability`, `v_daily_net_profit`: `voucher_date`, `processed_date`, `entered_at`, `cutoff_id`.
  - RPCs nuevas: `assign_to_cutoff(p_cutoff_id, p_order_ids, p_notes)`, `close_cutoff(p_cutoff_id, p_notes)`, `reopen_cutoff(p_cutoff_id, p_notes)`.
  - RLS: `cutoffs` accesible solo para `admin` y `operador_control`. `atencion_cliente` y `operador_bs` no ven cortes ni pueden fijar `cutoff_id` ni `processed_date <> CURRENT_DATE`.
- **Estado actual de componentes, guards y servicios Angular:**
  - `accounting.models.ts`: modela `RemittanceOrder`, `CashLedgerEntry`, `OrderProfitability`, `DailyNetProfit` con `operation_date` y `cutoff_period`.
  - `supabase.service.ts`: `getOrders`, `createOrder`, `getCashLedger`, `getOrderProfitability`, `getDailyNetProfit` aún no seleccionan las 3 fechas ni `cutoff_id`.
  - `atencion.component.ts`: muestra campo editable "Fecha de Corte" (`cutoff_period`) y "Fecha Operación" (`operation_date`).
  - `caja.component.ts`: muestra `operation_date` en el libro de caja.
  - `rentabilidad.component.ts`: muestra rentabilidad diaria y por orden sin filtro por Corte real.
  - `app.routes.ts` y `app.component.ts`: no tienen ruta ni enlace para `/cortes`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. ¿Qué debe ver Atención al Cliente en lugar de "Fecha de Corte"?
  2. ¿Cómo se muestra la hora corta de `entered_at` ("Ingresado el") sin exponer términos técnicos?
  3. ¿Cómo se filtra Rentabilidad por Corte cuando `v_daily_net_profit` es un agregado diario y `v_order_profitability` tiene `cutoff_id`?
- **Decisiones tomadas:**
  1. En `AtencionComponent` se elimina el campo "Fecha de Corte", se deja **Fecha del Comprobante** (`voucher_date`, editable) y se muestra **Fecha de Proceso** (hoy, solo lectura). Al enviar `createOrder`, se envía `voucher_date` (y `operation_date` igual a `voucher_date` para compatibilidad), sin enviar `cutoff_id`.
  2. Se agrega un helper puro `formatShortDateTime(iso)` en `accounting.models.ts` para formatear `entered_at` en español limpio (`dd/mm HH:mm`).
  3. En `RentabilidadComponent` se carga la lista de cortes (`getCutoffs()`) y se agrega un selector **Filtrar por Corte** (`Todos los cortes` o un corte específico) que filtra `orderRows` por `cutoff_id` y recalcula/muestra las métricas del corte seleccionado.
  4. Toda la interfaz visible se mantiene **100% en español limpio**, sin mencionar términos técnicos internos (`PostgreSQL`, `RLS`, `cutoff_id`, `processed_date`, `entered_at`, etc.).

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Alta; requiere paridad 1:1 en modelos, RPCs y vistas.
  - **Control de Acceso en Rutas (`roleGuard`):** `/cortes` protegido con `roleGuard(['admin', 'operador_control'])`.
  - **Reactividad y Estados UI (`Signals`):** Manejo de selección múltiple en bandeja de órdenes pendientes, estados `loading`, `error`, `empty`, `success` en Cortes y formularios.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
- `CutoffStatus = 'ABIERTO' | 'CERRADO' | 'REABIERTO'`
- `Cutoff` y `CreateCutoffDto`
- Extensión de `RemittanceOrder`, `CreateRemittanceOrderDto`, `CashLedgerEntry`, `CreateCashEntryDto`, `OrderProfitability`, `DailyNetProfit` con `voucher_date?: string`, `processed_date?: string`, `entered_at?: string`, `cutoff_id?: string | null`.
- Helpers puros: `getCutoffStatusLabel(status)` y `formatShortDateTime(iso)`.

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- `SupabaseService`:
  - `getCutoffs(): Promise<QueryResult<Cutoff[]>>`
  - `createCutoff(dto: CreateCutoffDto): Promise<QueryResult<Cutoff>>`
  - `assignToCutoff(cutoffId: string, orderIds: string[], notes?: string | null): Promise<QueryResult<number>>`
  - `closeCutoff(cutoffId: string, notes?: string | null): Promise<QueryResult<Cutoff>>`
  - `reopenCutoff(cutoffId: string, notes?: string | null): Promise<QueryResult<Cutoff>>`
  - Actualizar `getOrders`, `createOrder`, `getCashLedger`, `getOrderProfitability`, `getDailyNetProfit` para incluir `voucher_date`, `processed_date`, `entered_at`, `cutoff_id`.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/cortes` | `CortesComponent` | `admin`, `operador_control` | Redirige a ruta por defecto del rol o `/login` |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:**
  - `CortesComponent`: `cutoffs`, `pendingOrders`, `selectedOrderIds`, `selectedCutoffId`, `loading`, `submitting`, `errorMessage`, `successMessage`.
- **Estados obligatorios cubiertos:**
  - `loading`: spinners/mensajes de carga y deshabilitado de botones durante acciones RPC.
  - `error`: banner rojo con mensaje claro en español.
  - `empty`: mensajes amigables cuando no hay cortes o no hay órdenes pendientes de asignar.
  - `success / data`: confirmación visual tras crear, asignar, cerrar o reabrir corte.

### 5.5 Criterios de Aceptación Frontend
- [ ] **CA-FE-01:** `AtencionComponent` no muestra "Fecha de Corte", permite editar "Fecha del Comprobante", muestra "Fecha de Proceso" (hoy, solo lectura) y muestra `Comprobante`, `Proceso` e `Ingresado el` en la tabla.
- [ ] **CA-FE-02:** `CortesComponent` (`/cortes`) solo es accesible para `admin` y `operador_control`, permite crear cortes, asignar órdenes pendientes en bloque, cerrar corte (mostrando totales congelados) y reabrir corte.
- [ ] **CA-FE-03:** `CajaComponent` muestra `Comprobante`, `Proceso` e `Ingresado el` en el libro de Caja.
- [ ] **CA-FE-04:** `RentabilidadComponent` incluye filtro por **Corte** en el panel de rentabilidad.
- [ ] **CA-FE-05:** 100% de la UI está en español limpio sin términos técnicos internos y sin `any` en TypeScript.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Modelos (`src/app/models/accounting.models.ts`):**
  - Agregados `CutoffStatus`, `Cutoff`, `CreateCutoffDto`.
  - Extendidos `RemittanceOrder`, `CreateRemittanceOrderDto`, `CashLedgerEntry`, `CreateCashEntryDto`, `OrderProfitability`, `DailyNetProfit` con `voucher_date`, `processed_date`, `entered_at`, `cutoff_id`.
  - Agregados helpers puros `getCutoffStatusLabel(status)` y `formatShortDateTime(iso)`.
- **Cambios en Servicios (`src/app/services/supabase.service.ts`):**
  - Agregados `getCutoffs()`, `createCutoff(dto)`, `assignToCutoff(cutoffId, orderIds, notes?)`, `closeCutoff(cutoffId, notes?)`, `reopenCutoff(cutoffId, notes?)`.
  - Actualizado `createOrder` para enviar `voucher_date` sin `cutoff_id`.
  - Actualizados `getOrders`, `getCashLedger`, `getOrderProfitability`, `getDailyNetProfit` para seleccionar `voucher_date`, `processed_date`, `entered_at`, `cutoff_id`.
- **Cambios en Rutas y Navegación (`src/app/app.routes.ts`, `src/app/app.component.ts`):**
  - Agregada ruta `/cortes` protegida con `roleGuard(['admin', 'operador_control'])`.
  - Agregado enlace `Cortes` en `NAV_ITEMS` para `admin` y `operador_control`.
- **Cambios en Componentes Standalone (`src/app/pages/`):**
  - `atencion/atencion.component.ts`: eliminado campo "Fecha de Corte", agregado "Fecha del Comprobante" editable y "Fecha de Proceso" (hoy, solo lectura), y columnas `Comprobante`, `Proceso`, `Ingresado el` en la tabla.
  - `cortes/cortes.component.ts`: nueva pantalla de Cortes Contables con creación de corte, listado con estados y totales congelados cuando está `CERRADO`, bandeja de órdenes pendientes con selección múltiple, botón `Asignar al Corte`, `Cerrar Corte` y `Reabrir Corte`.
  - `caja/caja.component.ts`: agregadas columnas `Comprobante`, `Proceso` e `Ingresado el` en el libro de Caja.
  - `rentabilidad/rentabilidad.component.ts`: agregado selector de filtro por **Corte** en el panel de rentabilidad.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas:**
  - Verificación estática de tipos sin `any` (`Select-String ... -Pattern "\bany\b"` → 0 coincidencias).
  - Nota: `npx` / Node.js no está disponible en el PATH de este entorno; la compilación `npm run build` debe ejecutarse en el entorno con Node.js.
- **Evidencias de cumplimiento de CA-FE-01..05:**
  - **CA-FE-01:** `AtencionComponent` actualizado con `Fecha del Comprobante`, `Fecha de Proceso` (solo lectura) y columnas `Comprobante`, `Proceso`, `Ingresado el`.
  - **CA-FE-02:** `CortesComponent` en `/cortes` protegido por `roleGuard(['admin', 'operador_control'])`.
  - **CA-FE-03:** `CajaComponent` muestra `Comprobante`, `Proceso`, `Ingresado el`.
  - **CA-FE-04:** `RentabilidadComponent` filtra órdenes por corte seleccionado.
  - **CA-FE-05:** 100% de la UI en español limpio, sin términos técnicos internos ni `any`.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:** `/atencion`, `/cortes`, `/caja`, `/rentabilidad`.
  - **Campos, validaciones y mensajes esperados:** creación de orden en `/atencion` sin Fecha de Corte; creación, asignación en bloque, cierre y reapertura de cortes en `/cortes`; visualización de las 3 fechas en `/caja`; filtro por corte en `/rentabilidad`.
