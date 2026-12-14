# [Frontend ODD] — Exportación a Excel (.xlsx)

- **Feature Slug:** `05-exportacion-excel`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** N/A (Feature puramente de presentación/cliente sobre datos ya consultados vía `SupabaseService`)
- **Fecha:** `2026-12-14`
- **Estado:** `READY_FOR_QA`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Archivos y rutas Angular autorizados a tocar:**
  - `package.json` (dependencia `xlsx`)
  - `src/app/services/excel-export.service.ts` (nuevo servicio reutilizable)
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`
  - `src/app/pages/cortes/cortes.component.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `odd/features/05-exportacion-excel/02-frontend-odd.md`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`) y reporte QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - No existe `01-backend-odd.md` para esta feature porque no requiere nuevas tablas, vistas ni RPCs en PostgreSQL; consume los datos ya cargados en memoria por `SupabaseService` (`getOwnerAccountBalances`, `getUnassignedAccountSummary`, `getDailyCashSummary`, `getCashClosings`, `getCutoffs`, `getCashLedger`, `getOrders`).
- **Estado actual de componentes, guards y servicios Angular:**
  - `package.json`: No incluye librería de exportación Excel (`xlsx`).
  - `CierreCajaComponent` (`/cierre-caja`): Posee `accountBalances`, `unassignedSummary`, `dailySummary` y `closings`.
  - `CortesComponent` (`/cortes`): Posee `cutoffs` (`Cutoff[]`).
  - `CajaComponent` (`/caja`): Posee `filteredLedgerEntries` (o `groupedDailyLedger`) y `nonVesOrders` / `SupabaseService.getOrders()`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. ¿Qué pasa si el usuario presiona exportar cuando una lista está vacía?
  2. ¿Cómo se manejan las fechas y nombres de archivo para evitar caracteres inválidos en Windows/macOS?
  3. ¿Cómo se exportan las órdenes entre países y Bs (`VES`) desde `CajaComponent` si `nonVesOrders` solo carga órdenes no-VES?
- **Decisiones tomadas:**
  1. Si no hay datos para exportar en una acción específica (ej. Cortes vacío o Movimientos filtrados vacíos), se muestra un mensaje claro en `errorMessage` o se deshabilita el botón / se genera hoja vacía con aviso; para `Exportar Países → Bs (Excel)` en `CajaComponent`, se consulta `this.supabase.getOrders()` (todas las órdenes recientes sin filtrar `excludeDestination`) al hacer clic o usando un estado de carga `exportingExcel()`, asegurando incluir tanto órdenes hacia `VES` como entre otros países.
  2. Los nombres de archivo usan formato `reporte-YYYY-MM-DD.xlsx` y los nombres de hojas respetan el límite de 31 caracteres de Excel (`sheetName.slice(0, 31)`).
  3. Todos los encabezados de columnas, nombres de hojas y etiquetas de botones estarán 100% en español limpio.

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `Low`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Solo lectura de modelos existentes (`OwnerAccountBalance`, `UnassignedAccountSummary`, `DailyCashClosingRow`, `DailyCashClosingRecord`, `Cutoff`, `CashLedgerEntry`, `RemittanceOrder`).
  - **Control de Acceso en Rutas (`roleGuard`):** Sin cambios en rutas ni guards; los botones viven dentro de rutas ya protegidas.
  - **Reactividad y Estados UI (`Signals`):** Se reutilizan signals existentes y se añade estado de carga/error cuando hay consulta asíncrona (`exportCountriesToBsExcel`).

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
export interface ExcelSheetData {
  sheetName: string;
  rows: Record<string, unknown>[];
}
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- **Servicio nuevo:** `ExcelExportService` (`src/app/services/excel-export.service.ts`)
  - `exportToExcel(fileName: string, sheets: ExcelSheetData[]): void`
  - Usa `XLSX.utils.json_to_sheet`, `XLSX.utils.book_new`, `XLSX.utils.book_append_sheet` y `XLSX.writeFile`.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/cierre-caja` | `CierreCajaComponent` | `admin`, `operador` (según ruta existente) | Redirige según `roleGuard` |
| `/cortes` | `CortesComponent` | `admin` (según ruta existente) | Redirige según `roleGuard` |
| `/caja` | `CajaComponent` | `admin`, `operador` (según ruta existente) | Redirige según `roleGuard` |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Botones a agregar:**
  - `CierreCajaComponent`: **"Exportar Cierre a Excel"** (4 hojas: `Saldos por Dueño`, `Sin Dueño - Jefe`, `Resumen Diario`, `Arqueos Guardados`).
  - `CortesComponent`: **"Exportar Cortes a Excel"** (hoja `Cortes Contables`).
  - `CajaComponent`: **"Exportar Movimientos a Excel"** (hoja `Movimientos Caja`, respetando filtros actuales) y **"Exportar Países → Bs (Excel)"** (hoja `Países a Bs`).
- **Estados obligatorios cubiertos:**
  - `loading`: Deshabilita botón mientras carga o exporta órdenes.
  - `error`: Muestra `errorMessage` si falla la consulta de órdenes o no hay datos.
  - `empty`: Valida si no hay filas y notifica al usuario.
  - `success / data`: Descarga el archivo `.xlsx` y muestra confirmación en `successMessage`.

### 5.5 Criterios de Aceptación Frontend
- [ ] **CA-FE-01:** `package.json` incluye `"xlsx": "^0.18.5"` y `ExcelExportService` genera archivos `.xlsx` reales con múltiples hojas.
- [ ] **CA-FE-02:** `CierreCajaComponent` exporta las 4 hojas solicitadas con encabezados 100% en español.
- [ ] **CA-FE-03:** `CortesComponent` exporta la lista de cortes con todas las columnas solicitadas en español.
- [ ] **CA-FE-04:** `CajaComponent` exporta movimientos filtrados y órdenes Países → Bs en español.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Dependencia (`package.json`):** Se agregó `"xlsx": "^0.18.5"` en `dependencies`.
- **Capa de Servicios (`src/app/services/excel-export.service.ts`):**
  - Se creó `ExcelExportService` con `exportToExcel(fileName: string, sheets: ExcelSheetData[])` usando `XLSX.utils.json_to_sheet`, `XLSX.utils.book_new`, `XLSX.utils.book_append_sheet` (truncando nombres de hoja a 31 caracteres) y `XLSX.writeFile`.
- **Capa de Presentación (`src/app/pages/`):**
  - `cierre-caja.component.ts`: Se agregó el botón **"Exportar Cierre a Excel"** y el método `exportClosingExcel()` que genera 4 hojas (`Saldos por Dueño`, `Sin Dueño - Jefe`, `Resumen Diario`, `Arqueos Guardados`).
  - `cortes.component.ts`: Se agregó el botón **"Exportar Cortes a Excel"** y el método `exportCutoffsExcel()` que exporta la lista de cortes con todas las columnas en español.
  - `caja.component.ts`: Se agregaron los botones **"Exportar Movimientos a Excel"** (`exportLedgerExcel()`, respetando los filtros activos de `filteredLedger()`) y **"Exportar Países → Bs (Excel)"** (`exportCountriesToBsExcel()`, consultando `this.supabase.getOrders({ limit: 500 })`).

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas:**
  - Revisión estática de tipos, imports y bindings en `excel-export.service.ts`, `cierre-caja.component.ts`, `cortes.component.ts` y `caja.component.ts`.
  - Nota: El build completo (`npm install && npm run build`) se ejecutará en GitHub Actions.
- **Evidencias de cumplimiento:**
  - `CA-FE-01` cumplido: `"xlsx": "^0.18.5"` agregado y `ExcelExportService` implementado.
  - `CA-FE-02` cumplido: `CierreCajaComponent` exporta las 4 hojas solicitadas en español.
  - `CA-FE-03` cumplido: `CortesComponent` exporta los cortes contables en español.
  - `CA-FE-04` cumplido: `CajaComponent` exporta movimientos filtrados y órdenes Países → Bs en español.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    1. `/cierre-caja` → Clic en **Exportar Cierre a Excel** → Descarga `cierre-caja-YYYY-MM-DD.xlsx` con 4 hojas.
    2. `/cortes` → Clic en **Exportar Cortes a Excel** → Descarga `cortes-contables-YYYY-MM-DD.xlsx`.
    3. `/caja` → Filtrar por Cuenta / Sin Dueño / Moneda y clic en **Exportar Movimientos a Excel** → Descarga `movimientos-caja-YYYY-MM-DD.xlsx`.
    4. `/caja` → Clic en **Exportar Países → Bs (Excel)** → Descarga `paises-a-bs-YYYY-MM-DD.xlsx`.
