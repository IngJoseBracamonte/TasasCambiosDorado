# [Frontend ODD] — Tablero de Tasas Estilo Excel (Países → Bs + Escala Barinas)

- **Feature Slug:** `08-tablero-tasas-excel`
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
  - `src/app/pages/tasas/tasas.component.ts` *(nuevo componente standalone)*
  - `src/app/app.routes.ts`
  - `src/app/app.component.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/audit/audit.component.ts`
  - `odd/features/08-tablero-tasas-excel/02-frontend-odd.md`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`) y reporte QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Contratos Backend a consumir:**
  - Tabla `rate_board_configs` (`id`, `sort_order`, `country_label`, `account_code`, `row_group`, `margin_pct`, `rounding_mode`, `decimals`).
  - Tabla `rate_board_barinas` (`id`, `sort_order`, `tier_label`, `margin_pct`, `actual_rate`).
  - RPC `save_rate_board(p_rate_date, p_bs_rate, p_countries, p_barinas)` que actualiza de forma atómica `daily_rates`, `rate_board_configs` y `rate_board_barinas`.
  - Tablas existentes `binance_accounts` y `daily_rates` + `upsertDailyRate` para tasas manuales adicionales (`ARS`, `EUR`, etc.).
- **Estado actual de componentes, guards y servicios Angular:**
  - `accounting.models.ts` concentra todas las interfaces y helpers puros de dominio.
  - `SupabaseService` centraliza el acceso a tablas y RPCs de Supabase.
  - `ExcelExportService` soporta exportación multi-hoja (`.xlsx`).
  - `CajaComponent` tenía una pestaña 5 (`5. Tasas Base del Día (/ USDT)`) que ahora se centraliza en `/tasas`.
  - `AuditComponent` mapea nombres de tablas a módulos legibles en español (`TABLE_LABELS`).

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. ¿Cómo se inicializa `Bs` y `Moneda` en cada fila del tablero?
  2. ¿Cómo se comporta la edición de porcentajes para que sea cómoda para el usuario acostumbrado a Excel (ej. `7%` vs `0.07`)?
  3. ¿Cómo se comporta el modo solo lectura para `atencion_cliente` y `operador_bs`?
- **Decisiones tomadas:**
  1. Al cargar, se toma la última tasa registrada en `daily_rates` para cada `account_code` (`VES` para `Bs`, y el `account_code` de cada fila para `Moneda`), cayendo en `default_usdt_rate` de `binance_accounts` si aún no existe tasa en `daily_rates`.
  2. Los porcentajes se almacenan en base decimal (`0.07` = `7%`) y en el input se muestran/editan como porcentaje humano (`7` = `7%`) o decimal claro con sufijo `%`, convirtiendo limpiamente a decimal (`pct / 100`) para la fórmula y para `save_rate_board`.
  3. `canEdit = computed(...)` habilita inputs editables, el botón **"Guardar Tasas del Día"** y el bloque opcional de tasas manuales adicionales únicamente para `admin` y `operador_control`. Para `atencion_cliente` y `operador_bs`, los valores se renderizan en texto limpio de solo lectura manteniendo el botón **"Exportar a Excel"**.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `Medium`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Interfaces 1:1 con `rate_board_configs`, `rate_board_barinas` y la RPC `save_rate_board`.
  - **Control de Acceso en Rutas (`roleGuard`):** Ruta `/tasas` accesible para los 4 roles, con edición restringida en UI a `admin` y `operador_control` en paridad con RLS.
  - **Reactividad y Estados UI (`Signals`):** Cálculo en vivo de `Fórmula` y `Tasa` con `applyExcelRounding` y propagación inmediata del valor `Bs` desde la fila `PERU` hacia todas las filas y hacia la tabla `Escala Barinas`.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
export type RateBoardRowGroup = 'DIVISOR_LOCAL' | 'DIRECT_BS' | 'COLOMBIA_INVERTED';
export type RateBoardRoundingMode = 'ROUND' | 'ROUNDDOWN';

export interface RateBoardCountryConfig {
  id: string;
  sort_order: number;
  country_label: string;
  account_code: string;
  row_group: RateBoardRowGroup;
  margin_pct: number;
  rounding_mode: RateBoardRoundingMode;
  decimals: number;
}

export interface RateBoardBarinasTier {
  id: string;
  sort_order: number;
  tier_label: string;
  margin_pct: number;
  actual_rate: number;
}

export function applyExcelRounding(
  value: number,
  mode: RateBoardRoundingMode,
  decimals: number
): number {
  const factor = Math.pow(10, decimals);
  if (mode === 'ROUNDDOWN') {
    return Math.floor(value * factor + 1e-9) / factor;
  }
  return Math.round(value * factor) / factor;
}
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- `SupabaseService.getRateBoardConfigs()`: consulta `rate_board_configs` ordenado por `sort_order` ascendente.
- `SupabaseService.getRateBoardBarinas()`: consulta `rate_board_barinas` ordenado por `sort_order` ascendente.
- `SupabaseService.saveRateBoard(rateDate, bsRate, countries, barinas)`: invoca la RPC `save_rate_board`.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/tasas` | `TasasComponent` | `admin`, `operador_control`, `atencion_cliente`, `operador_bs` | Redirige a `/login` si no autenticado |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:**
  - `configs`, `barinas`, `accounts`, `dailyRates`, `bsRate`, `rateDate`, `countryRatesMap`, `countryMarginsMap`, `barinasMarginsMap`, `barinasActualRatesMap`.
  - `canEdit = computed(() => role === 'admin' || role === 'operador_control')`.
  - `computedCountryRows = computed(...)` con fórmulas exactas por `row_group` (`DIVISOR_LOCAL`, `DIRECT_BS`, `COLOMBIA_INVERTED`).
  - `computedBarinasRows = computed(...)` con `Tasa = Bs - (Porcentaje * Bs)`.
- **Estados obligatorios cubiertos:**
  - `loading`: indicador de carga inicial y estado `saving` bloqueando doble envío.
  - `error`: banner rojo con mensaje descriptivo ante error de carga o guardado.
  - `empty`: mensaje si no existen configuraciones cargadas.
  - `success / data`: banner verde al guardar y recarga de datos actualizados.

### 5.5 Criterios de Aceptación Frontend
- [x] **CA-FE-01:** La tabla superior calcula en vivo `Fórmula` y `Tasa` según `DIVISOR_LOCAL`, `DIRECT_BS` y `COLOMBIA_INVERTED` usando `applyExcelRounding`, propagando `Bs` desde la primera fila.
- [x] **CA-FE-02:** La tabla inferior `Escala Barinas` calcula en vivo `Tasa = Bs - (Porcentaje * Bs)` y permite editar `Porcentaje` y `Tasa Actual` solo a `admin` y `operador_control`.
- [x] **CA-FE-03:** `atencion_cliente` y `operador_bs` acceden a `/tasas` en modo solo lectura sin botón de guardado, pero con botón **Exportar a Excel** (2 hojas: `Tasas Países` y `Escala Barinas`).
- [x] **CA-FE-04:** `CajaComponent` queda únicamente con sus 4 pestañas operativas (sin pestaña `5. Tasas Base del Día (/ USDT)`).
- [x] **CA-FE-05:** `AuditComponent` muestra `Tablero de Tasas` y `Tasas Barinas` en el mapa de módulos en español.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos (`src/app/models/accounting.models.ts`):**
  - Agregados `RateBoardRowGroup`, `RateBoardRoundingMode`, `RateBoardCountryConfig`, `RateBoardBarinasTier` y el helper puro `applyExcelRounding(value, mode, decimals)`.
- **Cambios en Acceso a Datos (`src/app/services/supabase.service.ts`):**
  - Agregados `getRateBoardConfigs()`, `getRateBoardBarinas()` y `saveRateBoard(rateDate, bsRate, countries, barinas)` invocando la RPC `save_rate_board`.
- **Cambios en Rutas y Navegación (`src/app/app.routes.ts`, `src/app/app.component.ts`):**
  - Registrada la ruta `/tasas` con `TasasComponent` y `roleGuard(['admin', 'operador_control', 'atencion_cliente', 'operador_bs'])`.
  - Agregado el enlace `Tasas` en `NAV_ITEMS` justo después de `Auditoría` para los 4 roles.
- **Nuevo Componente Standalone (`src/app/pages/tasas/tasas.component.ts`):**
  - Implementado tablero estilo Excel con colores fieles (`#9FC5E8`, `#F9CB9C`, `#FFF2CC`, `#D9EAD3`, `#CFE2F3`, `bg-cyan-100`, `#FFFF00`, `#C9DAF8`), cálculo reactivo con Signals/`computed()`, modo edición (`admin`, `operador_control`) vs solo lectura (`atencion_cliente`, `operador_bs`), exportación Excel de 2 hojas (`Tasas Países` y `Escala Barinas`) y bloque opcional de tasas manuales adicionales (`/ USDT`).
- **Limpieza y Auditoría (`src/app/pages/caja/caja.component.ts`, `src/app/pages/audit/audit.component.ts`):**
  - Eliminada la pestaña `5. Tasas Base del Día (/ USDT)` de la barra de pestañas de `CajaComponent`.
  - Agregados `rate_board_configs: 'Tablero de Tasas'` y `rate_board_barinas: 'Tasas Barinas'` a `TABLE_LABELS` y al filtro de módulos en `AuditComponent`.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas:**
  - Intento de `npm run build`: `npm` no está disponible en el PATH de este entorno Windows. Se verificó manualmente consistencia estricta de tipos TypeScript, imports de Angular 19 Standalone, control flow (`@if`/`@for`), firmas de `SupabaseService` y paridad con los contratos de la RPC `save_rate_board`.
- **Evidencias de cumplimiento de CA-FE-01..05:**
  - `accounting.models.ts`: tipos + `applyExcelRounding` con `ROUND` y `ROUNDDOWN`.
  - `supabase.service.ts`: `getRateBoardConfigs`, `getRateBoardBarinas`, `saveRateBoard`.
  - `tasas.component.ts`: cálculo en vivo de las 2 tablas, permisos `canEdit`, exportación a Excel con 2 hojas y bloque de tasas manuales adicionales.
  - `caja.component.ts`: solo 4 pestañas operativas visibles.
  - `audit.component.ts`: etiquetas humanizadas `Tablero de Tasas` y `Tasas Barinas`.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    - `/tasas` con `admin` y `operador_control`: editar `Bs` en la fila `PERU`, verificar propagación a toda la tabla superior e inferior, editar `Moneda`, `Porcentaje` y `Tasa Actual`, hacer clic en **Guardar Tasas del Día** y verificar persistencia al recargar.
    - `/tasas` con `atencion_cliente` y `operador_bs`: verificar que no aparecen inputs editables ni el botón **Guardar Tasas del Día**, pero sí funciona **Exportar a Excel**.
    - `/caja`: verificar que solo aparecen las 4 pestañas operativas.
    - `/audit`: verificar filtro y visualización de `Tablero de Tasas` y `Tasas Barinas`.
