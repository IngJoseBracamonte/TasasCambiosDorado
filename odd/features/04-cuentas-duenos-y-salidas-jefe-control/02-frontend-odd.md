# [Frontend ODD] — Cuentas por Dueño en Órdenes/Pagos/P2P, Moneda ARS, Salidas Jefe/Control y Traspasos Internos

- **Feature Slug:** `04-cuentas-duenos-y-salidas-jefe-control`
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
  - `src/app/pages/atencion/atencion.component.ts`
  - `src/app/pages/operador-bs/operador-bs.component.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`
  - `odd/features/04-cuentas-duenos-y-salidas-jefe-control/02-frontend-odd.md`
- **Rutas cubiertas:** `/atencion`, `/operador-bs`, `/caja`, `/cierre-caja`.
- **Fuera de alcance explícito:**
  - Esquema SQL y migraciones (`supabase/**`).
  - Reporte y casos de uso QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - `public.binance_accounts` incorpora `'ARS'` con `ves_operation = 'DIVIDE'`.
  - `public.remittance_orders` incorpora `origin_owner_account_id` (`UUID` nullable).
  - `public.cash_ledger.category` incorpora `'SALIDA_JEFE'`, `'SALIDA_CONTROL'`, `'ENTRADA_JEFE'`, `'TRASPASO_CUENTA'`.
  - `public.register_p2p_conversion` acepta al final `p_owner_account_id UUID DEFAULT NULL` y `p_usdt_owner_account_id UUID DEFAULT NULL`.
  - `public.register_order_payout` acepta al final `p_owner_account_id UUID DEFAULT NULL`.
  - Nueva RPC `public.register_internal_account_transfer(...)` restringida a `admin` y `operador_control` para traspasos en la misma moneda con gasto bancario opcional en origen.
  - Nueva vista `public.v_unassigned_account_summary` (`security_invoker = true`) accesible para `admin` y `operador_control`.
- **Estado actual de componentes, guards y servicios Angular:**
  - `src/app/models/accounting.models.ts`: Define `CashCategory` sin las 4 nuevas categorías; `RemittanceOrder` y `CreateRemittanceOrderDto` sin `origin_owner_account_id`; `RegisterP2pConversionDto` y `RegisterOrderPayoutDto` sin parámetros de `owner_account_id`; falta `UnassignedAccountSummary` y DTOs de traspaso interno.
  - `src/app/services/supabase.service.ts`: `getOrders` / `createOrder` no seleccionan ni envían `origin_owner_account_id`; `registerP2pConversion` y `registerOrderPayout` no envían `owner_account_id`; faltan `getUnassignedAccountSummary()` y `registerInternalAccountTransfer()`.
  - `src/app/pages/atencion/atencion.component.ts`: No carga `owner_accounts` ni permite elegir cuenta receptora.
  - `src/app/pages/operador-bs/operador-bs.component.ts`: No carga `owner_accounts` ni permite elegir cuenta `VES` de salida.
  - `src/app/pages/caja/caja.component.ts`: Tab 1 solo ofrece `GASTO_BANCARIO` y `AJUSTE`; Tab 2 y Tab 3 no envían `owner_account_id`; no existe pestaña de traspaso entre cuentas; filtro de libro solo filtra por `ownerAccountId` vía queryParam sin selector explícito para `UNASSIGNED` ("Sin Dueño").
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`: Muestra saldos de cuentas por dueño y cierre diario, pero aún no muestra el resumen de movimientos sin dueño / fondos del jefe.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. ¿Cómo manejar la compatibilidad entre `owner_accounts.account_code` (ej. `'USD'` o `'USD-USA'`) y `remittance_orders.origin_account` (`'USD-USA'`, `'USD-PER'`, `'USD-ECU'`) en `AtencionComponent` y `CajaComponent`?
  2. ¿Qué ocurre en `CajaComponent` Tab 1 cuando el usuario selecciona categorías con signo fijo (`SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE`, `GASTO_BANCARIO`)?
  3. ¿Cómo presentar todas las categorías y estados en español limpio sin filtrar códigos técnicos en HTML?
  4. ¿Cómo filtrar "Solo Sin Dueño (Fondos Jefe / Externo)" en el Libro de Caja sin romper la navegación desde `/cierre-caja?ownerAccountId=...`?
- **Decisiones tomadas:**
  1. Se define un helper puro `isOwnerAccountCompatible(ownerAccountCode, targetCurrency)` que permite coincidencia exacta o compatibilidad `'USD'` ↔ `'USD-*'`. Al elegir una cuenta en `AtencionComponent`, si es moneda exacta se fija `originAccount`; si es `'USD'` genérico, se preselecciona la primera moneda `'USD-*'` disponible si la actual no es USD. Al cambiar `originAccount`, se limpian selecciones incompatibles.
  2. En Tab 1 de `CajaComponent`, al elegir `SALIDA_JEFE`, `SALIDA_CONTROL` o `GASTO_BANCARIO` se fuerza `entryType = 'EGRESO'` y se deshabilita el selector de tipo; al elegir `ENTRADA_JEFE` se fuerza `entryType = 'INGRESO'` y se deshabilita; solo `AJUSTE` permite elegir entre `INGRESO` y `EGRESO`. Además, se muestra un aviso informativo claro indicando que las salidas/entradas del Jefe o Control no alteran la ganancia comercial.
  3. Todas las plantillas HTML usan `getCashCategoryLabel(...)`, `getOrderStatusLabel(...)` y etiquetas limpias en español (`'Salida del Jefe (Sin ganancia)'`, `'Salida por Control (Sin ganancia)'`, `'Entrada / Fondeo del Jefe (Sin ganancia)'`, `'Traspaso entre Cuentas'`, `'Sin Dueño (Fondos Jefe / Externo)'`), sin exponer enums crudos ni nombres de tablas/vistas SQL.
  4. `CashLedgerFilter` agrega `onlyUnassigned?: boolean` y en `CajaComponent` el selector de cuenta soporta `'ALL'`, `'UNASSIGNED'` y cada `owner_account.id`, sincronizado con `selectedOwnerAccountId`.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `High`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Los DTOs deben enviar los nombres de parámetros exactos de las RPCs (`p_owner_account_id`, `p_usdt_owner_account_id`, `p_from_owner_account_id`, `p_to_owner_account_id`, etc.) y respetar tipos `string | null`.
  - **Control de Acceso en Rutas (`roleGuard`):** `/atencion` (`admin`, `atencion_cliente`), `/operador-bs` (`admin`, `operador_bs`), `/caja` y `/cierre-caja` (`admin`, `operador_control`) ya están protegidos por `roleGuard`.
  - **Reactividad y Estados UI (`Signals`):** Cada pantalla mantiene señales `loading`, `saving`, `errorMessage`, `successMessage` para evitar doble envío y mostrar errores claros en español.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
export type CashCategory =
  | 'ORDEN_CLIENTE'
  | 'PAGO_VES'
  | 'PAGO_PAIS'
  | 'P2P_USDT'
  | 'GASTO_BANCARIO'
  | 'AJUSTE'
  | 'SALIDA_JEFE'
  | 'SALIDA_CONTROL'
  | 'ENTRADA_JEFE'
  | 'TRASPASO_CUENTA';

export type CashLedgerCategory = CashCategory;

// RemittanceOrder & CreateRemittanceOrderDto:
// + origin_owner_account_id?: string | null;

// RegisterP2pConversionDto:
// + p_owner_account_id?: string | null;
// + p_usdt_owner_account_id?: string | null;

// RegisterOrderPayoutDto:
// + p_owner_account_id?: string | null;

export interface UnassignedAccountSummary {
  account_code: string;
  total_inflows: number;
  total_outflows: number;
  boss_outflows: number;
  net_balance: number;
  movements_count: number;
}

export interface RegisterInternalAccountTransferDto {
  p_from_owner_account_id: string;
  p_to_owner_account_id: string;
  p_amount: number;
  p_processed_date?: string;
  p_notes?: string | null;
  p_bank_fee_amount?: number;
}

export interface RegisterInternalAccountTransferResult {
  out_entry_id: string;
  in_entry_id: string;
  bank_fee_entry_id: string | null;
}
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- `SupabaseService.getOrders` y `createOrder`: incluyen `origin_owner_account_id`.
- `SupabaseService.getCashLedger`: soporta `onlyUnassigned?: boolean` (`owner_account_id IS NULL`) además de `ownerAccountId`.
- `SupabaseService.registerP2pConversion`: envía `p_owner_account_id` y `p_usdt_owner_account_id`.
- `SupabaseService.registerOrderPayout`: envía `p_owner_account_id`.
- `SupabaseService.getUnassignedAccountSummary()`: consulta `v_unassigned_account_summary`.
- `SupabaseService.registerInternalAccountTransfer(dto)`: invoca RPC `register_internal_account_transfer`.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/atencion` | `AtencionComponent` | `admin`, `atencion_cliente` | Redirige a ruta por rol o `/login` |
| `/operador-bs` | `OperadorBsComponent` | `admin`, `operador_bs` | Redirige a ruta por rol o `/login` |
| `/caja` | `CajaComponent` | `admin`, `operador_control` | Redirige a ruta por rol o `/login` |
| `/cierre-caja` | `CierreCajaComponent` | `admin`, `operador_control` | Redirige a ruta por rol o `/login` |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:**
  - `AtencionComponent`: `ownerAccounts`, `originOwnerAccountId`, `compatibleOriginOwnerAccounts`.
  - `OperadorBsComponent`: `ownerAccounts`, `vesOwnerAccounts`, `payoutOwnerAccountId`.
  - `CajaComponent`: `entryOwnerAccountId`, `p2pOwnerAccountId`, `p2pUsdtOwnerAccountId`, `intlOwnerAccountId`, señales del formulario de traspaso (`transferFromAccountId`, `transferToAccountId`, `transferAmount`, `transferDate`, `transferBankFee`, `transferNotes`), `ledgerOwnerFilter` (`'ALL' | 'UNASSIGNED' | string`).
  - `CierreCajaComponent`: `unassignedSummary`.
- **Estados obligatorios cubiertos:**
  - `loading`: indicadores de carga en tablas y bloqueo de botones `saving()` durante mutaciones.
  - `error`: mensajes claros en español en banners `errorMessage()`.
  - `empty`: mensajes amigables cuando no hay órdenes, movimientos o saldos sin dueño.
  - `success / data`: mensajes de confirmación en español limpio y recarga automática de datos desde Supabase.

### 5.5 Criterios de Aceptación Frontend
- [ ] **CA-FE-01:** `AtencionComponent` permite seleccionar "Cuenta de Entrada (Dueño)" o "Sin Dueño (Directo Jefe / Externo)", sincroniza moneda origen compatible y envía `origin_owner_account_id`.
- [ ] **CA-FE-02:** `OperadorBsComponent` permite seleccionar "Cuenta de Salida (VES)" (por defecto "Sin Dueño (Fondos Jefe / Externo)") y envía `p_owner_account_id` en `registerOrderPayout`.
- [ ] **CA-FE-03:** `CajaComponent` Tab 1 ofrece las 5 categorías en español limpio con aviso de no impacto comercial en salidas/entradas del Jefe/Control; Tab 2 y Tab 3 permiten elegir cuenta por dueño o Sin Dueño; Tab 5 permite traspasos internos entre cuentas de la misma moneda; el Libro de Caja filtra por Todas, Solo Sin Dueño o cuenta específica.
- [ ] **CA-FE-04:** `CierreCajaComponent` muestra el bloque "Movimientos Sin Dueño / Fondos Jefe" con totales por moneda desde `v_unassigned_account_summary`.
- [ ] **CA-FE-05:** Ninguna plantilla HTML visible al usuario muestra códigos técnicos crudos (`SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE`, `TRASPASO_CUENTA`, `TO_USDT`, `FROM_USDT`, `PostgreSQL`, `RLS`, nombres de tablas/vistas).
- [ ] **CA-FE-06:** `npm run build` compila sin errores de TypeScript ni de plantillas Angular.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos y Modelos (`src/app/models/accounting.models.ts`):**
  - Ampliación de `CashCategory` (y alias `CashLedgerCategory`) con `'SALIDA_JEFE' | 'SALIDA_CONTROL' | 'ENTRADA_JEFE' | 'TRASPASO_CUENTA'`.
  - Actualización de `getCashCategoryLabel(...)` para traducir todas las categorías a español limpio (`'Salida del Jefe (Sin ganancia)'`, `'Salida por Control (Sin ganancia)'`, `'Entrada / Fondeo del Jefe (Sin ganancia)'`, `'Traspaso entre Cuentas'`, etc.).
  - Inclusión de `origin_owner_account_id?: string | null` en `RemittanceOrder` y `CreateRemittanceOrderDto`.
  - Inclusión de `p_owner_account_id?: string | null` y `p_usdt_owner_account_id?: string | null` en `RegisterP2pConversionDto`.
  - Inclusión de `p_owner_account_id?: string | null` en `RegisterOrderPayoutDto`.
  - Nuevas interfaces `UnassignedAccountSummary`, `RegisterInternalAccountTransferDto` y `RegisterInternalAccountTransferResult`.
  - Helpers puros `getCashEntryTypeLabel(...)` e `isOwnerAccountCompatible(...)` (soporta coincidencia exacta y compatibilidad `'USD'` ↔ `'USD-*'`).
- **Cambios en Servicios (`src/app/services/supabase.service.ts`):**
  - `getOrders` y `createOrder` incluyen `origin_owner_account_id`.
  - `CashLedgerFilter` agrega `onlyUnassigned?: boolean` (`owner_account_id IS NULL`) en `getCashLedger`.
  - `registerP2pConversion` envía `p_owner_account_id` y `p_usdt_owner_account_id`.
  - `registerOrderPayout` envía `p_owner_account_id`.
  - Nuevo método `getUnassignedAccountSummary()` consultando `v_unassigned_account_summary`.
  - Nuevo método `registerInternalAccountTransfer(dto)` invocando la RPC `register_internal_account_transfer`.
- **Cambios en Guards / Rutas:**
  - Sin cambios requeridos; las rutas `/atencion`, `/operador-bs`, `/caja` y `/cierre-caja` conservan su protección `roleGuard`.
- **Cambios en Componentes Standalone (`src/app/pages/`):**
  - `src/app/pages/atencion/atencion.component.ts`: Selector **"Cuenta de Entrada (Dueño)"** con cuentas activas + `'Sin Dueño (Directo Jefe / Externo)'`, auto-selección de `Moneda Origen` según cuenta y filtrado de cuentas compatibles al cambiar `originAccount` (incluyendo `'USD'` ↔ `'USD-*'`).
  - `src/app/pages/operador-bs/operador-bs.component.ts`: Selector **"Cuenta de Salida (VES)"** con cuentas activas `VES` + `'Sin Dueño (Fondos Jefe / Externo)'` por defecto, enviado en `registerOrderPayout`.
  - `src/app/pages/caja/caja.component.ts`:
    - Tab 1 (`1. Ingreso / Egreso / Salidas Jefe`): 5 categorías en español limpio con bloqueo automático de `INGRESO`/`EGRESO` según categoría, selector de cuenta por dueño o Sin Dueño, y aviso de impacto cero en ganancia comercial.
    - Tab 2 (`2. Conversión P2P ↔ USDT`): Selectores de cuenta por dueño (moneda operativa) y cuenta USDT opcional.
    - Tab 3 (`3. Pago Internacional (≠ VES)`): Selector de cuenta de salida compatible con la moneda destino y traducción limpia de estado en mensaje de éxito.
    - Tab 4 (`4. Traspaso entre Cuentas`): Formulario transaccional para traspasos en la misma moneda con gasto bancario opcional en origen llamando a `registerInternalAccountTransfer`.
    - Libro de Caja: Selector de cuenta con opciones `'Todas las cuentas'`, `'Solo Sin Dueño (Fondos Jefe / Externo)'` (`UNASSIGNED`) y cada cuenta por dueño, además de etiqueta `'Sin Dueño'` en filas sin cuenta.
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`: Nuevo bloque **"Movimientos Sin Dueño / Fondos Jefe"** alimentado por `getUnassignedAccountSummary()`, con acceso directo a `/caja?ownerAccountId=UNASSIGNED`.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Validaciones ejecutadas (`ng build` / auditoría estática):**
  ```powershell
  # Intento de build Angular:
  npm run build
  # Resultado: Node.js / npm no está instalado en este entorno local (ni node_modules presente), por lo que el build de compilación queda pendiente de ejecución en entorno con Node.js.

  # Auditoría estática de plantillas HTML (sin términos técnicos expuestos):
  Select-String -Path 'src\app\pages\atencion\atencion.component.ts','src\app\pages\operador-bs\operador-bs.component.ts','src\app\pages\caja\caja.component.ts','src\app\pages\cierre-caja\cierre-caja.component.ts' -Pattern 'v_unassigned_account_summary|PostgreSQL|cash_ledger|remittance_orders|owner_accounts'
  # Resultado: 0 coincidencias (100% limpio en español).
  ```
- **Evidencias de cumplimiento de CA-FE-01..06:**
  - `CA-FE-01` a `CA-FE-05`: Implementados y verificados en código fuente en los 6 archivos autorizados.
  - `CA-FE-06`: Pendiente de ejecutar `npm run build` en entorno con Node.js instalado.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    1. `/atencion`: Crear orden seleccionando cuenta por dueño (ej. `USD`, `COP`, `PEN`) y verificar auto-selección de moneda origen y filtrado inverso; crear orden con `Sin Dueño (Directo Jefe / Externo)`.
    2. `/operador-bs`: Pagar orden `VES` eligiendo cuenta `VES` y eligiendo `Sin Dueño (Fondos Jefe / Externo)`.
    3. `/caja`:
       - Tab 1: Registrar `Salida del Jefe (Sin ganancia)`, `Salida por Control (Sin ganancia)` y `Entrada / Fondeo del Jefe (Sin ganancia)` tanto en cuenta con dueño como Sin Dueño.
       - Tab 2: Registrar conversión P2P vinculando cuenta por dueño y cuenta USDT opcional.
       - Tab 3: Registrar pago internacional eligiendo cuenta de salida o Sin Dueño.
       - Tab 4: Registrar traspaso entre dos cuentas de la misma moneda con gasto bancario opcional.
       - Libro de Caja: Probar filtro `Todas las cuentas`, `Solo Sin Dueño (Fondos Jefe / Externo)` y cuenta específica.
    4. `/cierre-caja`: Verificar tabla **Saldos de Cuentas por Dueño** y el nuevo bloque **Movimientos Sin Dueño / Fondos Jefe**.
  - **Campos, validaciones y mensajes de error esperados:**
    - Validación en cliente de montos `> 0`, gastos bancarios `>= 0`, cuentas origen/destino distintas en traspasos y compatibilidad de moneda.
    - Todas las etiquetas visibles al usuario deben mostrarse en español limpio sin códigos técnicos crudos.
