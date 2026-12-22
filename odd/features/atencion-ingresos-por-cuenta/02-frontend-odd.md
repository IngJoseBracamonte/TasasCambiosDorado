# [Frontend ODD] — Ingresos por Cuenta para Atención al Cliente

- **Feature Slug:** `atencion-ingresos-por-cuenta`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-22`
- **Estado:** `READY_FOR_QA`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Archivos y rutas Angular autorizados a tocar:**
  - `src/app/services/supabase.service.ts`
  - `src/app/pages/atencion/atencion.component.ts`
  - `src/app/app.routes.ts`
  - `src/app/app.component.ts`
  - `odd/features/atencion-ingresos-por-cuenta/02-frontend-odd.md`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`) y reporte QA (`03-qa-use-cases.md`).
  - Operaciones de escritura (`INSERT`, `UPDATE`, `DELETE`) sobre `cash_ledger` desde la vista de Atención al Cliente.

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - El rol `atencion_cliente` tiene permiso `SELECT` sobre `public.owner_accounts` y sobre `public.cash_ledger` únicamente para registros activos (`deleted_at IS NULL`) con `entry_type = 'INGRESO'` (o `category = 'ORDEN_CLIENTE'`).
  - Los registros `EGRESO` permanecen bloqueados por RLS.
- **Estado actual de componentes, guards y servicios Angular:**
  - `src/app/services/supabase.service.ts`: Ya cuenta con `getOwnerAccounts()` y `getCashLedger(filters: CashLedgerFilter)`. `CashLedgerFilter` no incluye aún filtro por fecha (`operationDate`).
  - `src/app/pages/atencion/atencion.component.ts`: Componente standalone que ya carga `ownerAccounts` en `loadData()`, pero no consulta ni muestra `cash_ledger` con `entry_type = 'INGRESO'`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. ¿Cómo integrar la vista de ingresos por cuenta sin sobrecargar el formulario multipago/multisalida de `AtencionComponent`?
  2. ¿Qué ocurre si un ingreso en `cash_ledger` no tiene `owner_account_id` asignado?
- **Decisiones tomadas:**
  1. Se incorporan pestañas en `AtencionComponent` (`Operaciones` | `Ingresos por Cuenta`) mediante un `signal<'operaciones' | 'ingresos'>('operaciones')`.
  2. Si `owner_account_id` es `null` o no coincide con una cuenta cargada, se muestra `"Sin cuenta asignada"`.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `Low`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Lectura directa de `CashLedgerEntry` y `OwnerAccount` ya tipados en `src/app/models/accounting.models.ts`.
  - **Control de Acceso en Rutas (`roleGuard`):** La ruta `/atencion` ya está protegida para `atencion_cliente` y `admin`; la consulta de ingresos es de solo lectura.
  - **Reactividad y Estados UI (`Signals`):** Uso de `signal()` para filtros (`selectedIncomeOwnerAccountId`, `selectedIncomeDate`) y `computed()` para filtrado reactivo y totales por moneda.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
// Contratos existentes en src/app/models/accounting.models.ts:
// - OwnerAccount: { id, account_name, owner_name, account_code, is_active, ... }
// - CashLedgerEntry: { id, operation_date, account_code, owner_account_id, entry_type, category, amount, notes, created_at, ... }
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- **Servicio(s) y métodos:**
  - `SupabaseService.getCashLedger({ entryType: 'INGRESO', limit: 200 })`
  - Extensión opcional de `CashLedgerFilter` con `operationDate?: string` para filtrado directo cuando se requiera.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/atencion` | `AtencionComponent` | `atencion_cliente`, `admin` | Redirige según `roleGuard` |
| `/rentabilidad` | `RentabilidadComponent` | `admin`, `operador_control`, `atencion_cliente` | Redirige según `roleGuard` |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:**
  - `activeTab = signal<'operaciones' | 'ingresos'>('operaciones')`
  - `incomeEntries = signal<CashLedgerEntry[]>([])`
  - `selectedIncomeOwnerAccountId = signal<string>('')`
  - `selectedIncomeDate = signal<string>('')`
  - `filteredIncomeEntries = computed(...)`
  - `incomeTotalsByCurrency = computed(...)`
- **Estados obligatorios cubiertos:**
  - `loading`: Indicador en botón `Actualizar` y carga inicial.
  - `error`: Banner `errorMessage()` si falla la consulta a `cash_ledger`.
  - `empty`: Mensaje claro cuando `filteredIncomeEntries().length === 0`.
  - `success / data`: Tabla con fecha, cuenta (`account_name — owner_name`), moneda, categoría, monto y referencia/comentario (`notes`).

### 5.5 Criterios de Aceptación Frontend
- [x] **CA-FE-01:** Atención al Cliente puede cambiar a la pestaña `Ingresos por Cuenta` y visualizar los ingresos (`entry_type = 'INGRESO'`) de cada cuenta.
- [x] **CA-FE-02:** La vista permite filtrar por cuenta (`owner_account_id`) y por fecha (`operation_date`), mostrando monto, moneda, categoría, referencia/comentario y fecha.
- [ ] **CA-FE-03:** El proyecto compila sin errores de TypeScript (`npx tsc --noEmit` / `npm run build`) — *pendiente de ejecución en entorno con `node_modules` instalado*.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Servicios (`src/app/services/supabase.service.ts`):**
  - Se agregó `operationDate?: string` a `CashLedgerFilter` y el filtro `.eq('operation_date', filters.operationDate)` en `getCashLedger()`.
- **Cambios en Guards / Rutas:**
  - `src/app/app.routes.ts`: Se agregó `'atencion_cliente'` a `roleGuard(['admin', 'operador_control', 'atencion_cliente'])` en la ruta `/rentabilidad`.
  - `src/app/app.component.ts`: Se agregó `'atencion_cliente'` a `roles` del ítem de navegación `Rentabilidad`.
- **Cambios en Componentes Standalone (`src/app/pages/atencion/atencion.component.ts`):**
  - Se agregó navegación por pestañas (`Operaciones` | `Ingresos por Cuenta`) con `activeTab`.
  - Se cargan los ingresos en `loadData()` mediante `this.supabase.getCashLedger({ entryType: 'INGRESO', limit: 200 })`.
  - Se implementaron `filteredIncomeEntries` y `incomeTotalsByCurrency` con `computed()`, filtros por cuenta (`owner_account_id`) y fecha (`operation_date`), botón `Limpiar filtros`, y tabla con fecha, cuenta, moneda, categoría, monto y referencia/comentario.
- **Pruebas Unitarias de Cliente (`*.spec.ts`):** No requeridas para esta vista de consulta directa sin lógica compleja adicional.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas:**
  ```bash
  npx tsc --noEmit && npm run build
  # Resultado: sh: 1: ng: not found (node_modules no instalado en el sandbox actual)
  ```
- **Evidencias de cumplimiento:**
  - Revisión estática de tipos e imports en `src/app/services/supabase.service.ts` y `src/app/pages/atencion/atencion.component.ts` alineada 1:1 con `CashLedgerEntry` y `OwnerAccount`.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:** `/atencion` → pestaña `Ingresos por Cuenta` y `/rentabilidad` con usuario `atencion_cliente`.
  - **Validaciones esperadas:** Filtrado por cuenta y fecha, visualización de `ENTRADA_JEFE` / `ORDEN_CLIENTE`, ausencia total de registros `EGRESO`, y visibilidad/acceso a la vista `Rentabilidad` para `atencion_cliente`.
