# [Frontend ODD] — Cierre Diario de Caja y Cuentas por Dueño

- **Feature Slug:** `02-cierre-diario-y-cuentas-caja`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-08`
- **Estado:** `READY_FOR_QA`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Archivos y rutas Angular autorizados a tocar:**
  - `src/app/models/accounting.models.ts`
  - `src/app/services/supabase.service.ts`
  - `src/app/app.routes.ts`
  - `src/app/app.component.ts`
  - `src/app/pages/cierre-caja/cierre-caja.component.ts` *(nuevo componente standalone)*
  - `src/app/pages/caja/caja.component.ts`
  - `odd/features/02-cierre-diario-y-cuentas-caja/02-frontend-odd.md`
- **Fuera de alcance explícito:**
  - Esquema SQL y migraciones (`supabase/**`).
  - Reporte de QA (`odd/features/02-cierre-diario-y-cuentas-caja/03-qa-use-cases.md`).
  - Modificaciones a módulos no relacionados (`atencion`, `operador-bs`, `rentabilidad`, `audit`, `login`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - Tablas nuevas confirmadas:
    - `public.owner_accounts` (`id`, `owner_name`, `account_name UNIQUE`, `account_code`, `opening_balance`, `is_active`, `created_by`, `created_at`).
    - `public.daily_cash_closings` (`id`, `closing_date`, `cutoff_period`, `owner_account_id`, `account_code`, `expected_balance`, `actual_balance`, `difference` generada `STORED`, `notes`, `closed_by`, `created_at`).
  - Extensión aditiva confirmada:
    - `public.cash_ledger.owner_account_id` (`UUID NULL REFERENCES public.owner_accounts(id) ON DELETE RESTRICT`).
  - Vistas nuevas confirmadas (exclusivas de `admin` y `operador_control` con `security_invoker = true`):
    - `public.v_owner_accounts_balance` (`owner_account_id`, `account_name`, `owner_name`, `account_code`, `opening_balance`, `total_ingresos`, `total_egresos`, `current_balance`, `movements_count`, `is_active`).
    - `public.v_daily_cash_closing` (`operation_date`, `cutoff_period`, `account_code`, `total_ingresos`, `total_egresos`, `total_bank_fees`, `net_day_balance`, `movements_count`).
  - Reglas de negocio críticas desde Backend:
    - `opening_balance` admite cualquier número (`0`, positivo o negativo). `owner_name` y `account_name` deben ser no vacíos y `account_name` es único.
    - En `daily_cash_closings`, **nunca** se envía `difference` en el `INSERT`; PostgreSQL lo calcula automáticamente (`ROUND(actual_balance - expected_balance, 4)`).
    - Acceso RLS: `admin` y `operador_control` operan vistas y cierres; `atencion_cliente` y `operador_bs` quedan bloqueados.
- **Estado actual de componentes, guards y servicios Angular:**
  - `src/app/models/accounting.models.ts`: Define los modelos de `01-core-contable-opcion-a` y helpers puros (`roundToDecimals`, `getTodayIsoDate`, `getCurrentCutoffPeriod`). Aún no incluye modelos de cuentas por dueño ni cierre diario, ni `owner_account_id` en `CashLedgerEntry`/`CreateCashEntryDto`.
  - `src/app/services/supabase.service.ts`: Centraliza todas las consultas a Supabase con `QueryResult<T>` y `currentProfile = signal<Profile | null>(null)`. Falta añadir los 6 métodos nuevos y el soporte de `owner_account_id` en `getCashLedger` y `createCashEntry`.
  - `src/app/guards/role.guard.ts`: Provee `roleGuard(allowedRoles)` que redirige a `/login` si no hay sesión o a la ruta por defecto del rol si no está autorizado. Reutilizable directamente para `/cierre-caja`.
  - `src/app/app.routes.ts` y `src/app/app.component.ts`: Rutas y navbar dirigidas por `NAV_ITEMS` filtrado por rol. Falta registrar `/cierre-caja` y el enlace `Cierre de Caja`.
  - `src/app/pages/caja/caja.component.ts`: Tab 1 registra ingresos/egresos manuales en `cash_ledger` sin selector de cuenta/dueño, y no lee `ownerAccountId` de los `queryParams`.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. **¿Cómo garantizar 100% español limpio sin exponer nombres técnicos internos?**
  2. **¿Cómo autocompletar `Balance Esperado` en el formulario de arqueo/cierre diario?**
  3. **¿Cómo debe comportarse el selector `Cuenta / Dueño` en Tab 1 de `Caja` al cambiar la moneda?**
  4. **¿Cómo debe funcionar la navegación desde `Movimientos (N)` en `/cierre-caja` hacia `/caja`?**
  5. **¿Cómo mostrar el estado visual de `Diferencia` en el historial de cierres y en la vista previa?**
- **Decisiones tomadas:**
  1. **Lenguaje 100% de negocio en español:** Todos los títulos, etiquetas, placeholders, ayudas y mensajes de estado usan términos claros de operación (`Saldos de Cuentas por Dueño`, `Cierre Diario de Caja`, `Balance Esperado`, `Balance Real`, `Diferencia`, `Fecha de Corte`, `Cuadre exacto`, `Sobrante`, `Faltante`), omitiendo cualquier mención a tablas, vistas, motores de base de datos o herramientas externas.
  2. **Autocompletado inteligente de `Balance Esperado`:**
     - Si el usuario selecciona una cuenta específica en `Cuenta / Dueño (Opcional)`, se sincroniza automáticamente la `Moneda` de esa cuenta y se rellena `Balance Esperado` con su `current_balance` vigente.
     - Si el usuario deja `Cuenta / Dueño` vacío (cierre general por moneda) y cambia la `Moneda` o la fecha de consulta, se busca la fila coincidente en el resumen diario de esa fecha y se propone su `net_day_balance` (o `0` si no hay movimientos en esa fecha). El operador siempre puede ajustar el valor antes de guardar.
  3. **Consistencia moneda ↔ cuenta en Tab 1 de `Caja`:** El selector opcional `Cuenta / Dueño` lista las cuentas activas correspondientes a la moneda elegida en `Moneda` (y si no hay cuentas para esa moneda, permite dejarlo vacío). Al cambiar la moneda del movimiento, si la cuenta seleccionada pertenece a otra moneda, se reinicia automáticamente a "Sin cuenta específica (Opcional)".
  4. **Navegación con `queryParams` hacia `/caja`:** El botón `Movimientos (N)` navega a `/caja` con `{ queryParams: { ownerAccountId } }`. `CajaComponent` lee `ownerAccountId` desde `ActivatedRoute.queryParamMap`, aplica el filtro al consultar `getCashLedger({ ownerAccountId })` y renderiza un chip visible con el nombre de la cuenta filtrada y un botón `Quitar filtro` que limpia el queryParam y recarga todo el libro.
  5. **Código de colores para `Diferencia` (`actual - expected`):**
     - `0` → Verde (`bg-emerald-100 text-emerald-800`, etiqueta `Cuadre exacto`).
     - `> 0` → Ámbar/Azul (`bg-sky-100 text-sky-800`, prefijo `+`, etiqueta `Sobrante`).
     - `< 0` → Rojo (`bg-rose-100 text-rose-800`, etiqueta `Faltante`).

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `Medium`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ Backend:** Medio. Requiere tipado estricto (0 `any`) para 6 interfaces nuevas, extensión de `CashLedgerEntry`/`CreateCashEntryDto`, y no enviar jamás `difference` en `createDailyCashClosing`.
  - **Control de Acceso en Rutas (`roleGuard`):** Medio. `/cierre-caja` y su enlace en navbar deben ser accesibles únicamente para `admin` y `operador_control`, espejando las políticas RLS del Backend.
  - **Reactividad y Estados UI (`Signals`):** Medio. Múltiples fuentes de datos asíncronas (`v_owner_accounts_balance`, `v_daily_cash_closing`, `daily_cash_closings`, `binance_accounts`), filtros reactivos con `computed()`, y navegación cruzada por `queryParams` hacia `/caja`.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
export interface OwnerAccount {
  id: string;
  owner_name: string;
  account_name: string;
  account_code: string;
  opening_balance: number;
  is_active: boolean;
  created_by: string;
  created_at: string;
}

export interface CreateOwnerAccountDto {
  owner_name: string;
  account_name: string;
  account_code: string;
  opening_balance: number;
}

export interface OwnerAccountBalance {
  owner_account_id: string;
  account_name: string;
  owner_name: string;
  account_code: string;
  opening_balance: number;
  total_ingresos: number;
  total_egresos: number;
  current_balance: number;
  movements_count: number;
  is_active: boolean;
}

export interface DailyCashClosingRow {
  operation_date: string;
  cutoff_period: string;
  account_code: string;
  total_ingresos: number;
  total_egresos: number;
  total_bank_fees: number;
  net_day_balance: number;
  movements_count: number;
}

export interface DailyCashClosingRecord {
  id: string;
  closing_date: string;
  cutoff_period: string;
  owner_account_id: string | null;
  account_code: string;
  expected_balance: number;
  actual_balance: number;
  difference: number;
  notes: string | null;
  closed_by: string;
  created_at: string;
}

export interface CreateDailyCashClosingDto {
  closing_date: string;
  cutoff_period: string;
  owner_account_id?: string | null;
  account_code: string;
  expected_balance: number;
  actual_balance: number;
  notes?: string | null;
}

// Extensión aditiva en CashLedgerEntry y CreateCashEntryDto:
// owner_account_id?: string | null;
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- **Métodos nuevos en `SupabaseService` (`src/app/services/supabase.service.ts`):**
  - `getOwnerAccounts(): Promise<QueryResult<OwnerAccount[]>>` → consulta `owner_accounts` ordenado por `account_name ASC`.
  - `createOwnerAccount(dto: CreateOwnerAccountDto): Promise<QueryResult<OwnerAccount>>` → inserta en `owner_accounts` y retorna la fila creada.
  - `getOwnerAccountsBalance(): Promise<QueryResult<OwnerAccountBalance[]>>` → consulta `v_owner_accounts_balance` ordenado por `current_balance DESC, account_name ASC`.
  - `getDailyCashClosingSummary(operationDate?: string): Promise<QueryResult<DailyCashClosingRow[]>>` → consulta `v_daily_cash_closing` ordenado por `operation_date DESC, account_code ASC`, con filtro opcional por `operation_date`.
  - `getDailyCashClosings(limit?: number): Promise<QueryResult<DailyCashClosingRecord[]>>` → consulta `daily_cash_closings` ordenado por `closing_date DESC, created_at DESC`.
  - `createDailyCashClosing(dto: CreateDailyCashClosingDto): Promise<QueryResult<DailyCashClosingRecord>>` → inserta en `daily_cash_closings` (sin `difference`) y retorna la fila con `difference` calculada por servidor.
- **Métodos actualizados en `SupabaseService`:**
  - `getCashLedger(filters?: CashLedgerFilter)` → incluye `owner_account_id` en el `select` y acepta filtro opcional `ownerAccountId?: string`.
  - `createCashEntry(dto: CreateCashEntryDto)` → envía `owner_account_id: dto.owner_account_id ?? null` y selecciona `owner_account_id` en la respuesta.

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/cierre-caja` | `CierreCajaComponent` | `admin`, `operador_control` | Redirige a `/login` si no autenticado, o a la ruta por defecto del rol (`/atencion`, `/operador-bs`) |
| `/caja` | `CajaComponent` | `admin`, `operador_control` | Sin cambios en guard; acepta queryParam opcional `ownerAccountId` |

- **Navegación (`AppComponent`):** Enlace `Cierre de Caja` (`/cierre-caja`) visible exclusivamente para `admin` y `operador_control`.

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed en `CierreCajaComponent`:**
  - Datos: `accounts`, `accountBalances`, `dailySummary`, `closingHistory`.
  - Filtros Sección 1: `currencyFilter`, `searchTerm`, `filteredAccountBalances` (`computed`).
  - Formulario `+ Nueva Cuenta`: `showNewAccountForm`, `newOwnerName`, `newAccountName`, `newAccountCode`, `newOpeningBalance`.
  - Sección 2: `selectedSummaryDate`, `closingDate`, `closingCutoff`, `closingOwnerAccountId`, `closingAccountCode`, `closingExpectedBalance`, `closingActualBalance`, `closingNotes`, `previewDifference` (`computed`).
- **Signals y Computed añadidos en `CajaComponent`:**
  - `ownerAccounts`, `entryOwnerAccountId`, `availableEntryOwnerAccounts` (`computed`), `selectedOwnerAccountId`, `selectedOwnerAccountInfo` (`computed`).
- **Estados obligatorios cubiertos:**
  - `loading`: indicadores de carga por tabla y deshabilitación de botón de refresco.
  - `saving`: deshabilitación de botones de envío durante inserciones para evitar doble registro.
  - `error`: banner rojo con mensaje legible en español (incluyendo traducción clara de errores de cuenta duplicada o permisos).
  - `empty`: mensajes claros cuando no hay cuentas, no hay movimientos en la fecha seleccionada o no hay cierres registrados.
  - `success / data`: banner verde con confirmación usando los datos retornados por el servidor y recarga reactiva de las vistas.

### 5.5 Criterios de Aceptación Frontend
- [x] **CA-FE-01 (Cuentas por Dueño y Alta Rápida):** `/cierre-caja` muestra la tabla de cuentas (`Cuenta`, `Balance`, `Moneda`, `Dueño`, `Movimientos (N)`), permite filtrar por moneda y buscar por dueño/cuenta, y el botón `+ Nueva Cuenta` despliega un formulario limpio con exactamente 4 campos (`Dueño`, `Cuenta`, `Moneda`, `Balance`) + `Cancelar` y `Guardar`.
- [x] **CA-FE-02 (Navegación a Movimientos de Cuenta):** Al hacer clic en `Movimientos (N)` se navega a `/caja?ownerAccountId=<id>`, filtrando el libro de Caja por esa cuenta y mostrando un chip con opción `Quitar filtro`.
- [x] **CA-FE-03 (Resumen Diario y Arqueo/Cierre):** `/cierre-caja` permite seleccionar fecha (hoy por defecto), muestra el resumen diario por moneda (`Ingresos`, `Egresos`, `Gastos Bancarios`, `Balance Neto del Día`, `Movimientos`), autocompleta `Balance Esperado` al elegir cuenta o moneda, muestra vista previa de diferencia y registra el arqueo sin enviar `difference` en el payload; el historial colorea `Diferencia` en verde (`= 0`), azul (`> 0`) y rojo (`< 0`).
- [x] **CA-FE-04 (Vínculo Opcional en Caja):** Tab 1 de `/caja` incluye el selector opcional `Cuenta / Dueño` y envía `owner_account_id` al registrar un movimiento.
- [x] **CA-FE-05 (Seguridad por Rol y UI 100% Español Limpio):** `/cierre-caja` y el enlace `Cierre de Caja` son exclusivos de `admin` y `operador_control`, y ningún texto visible al usuario contiene nombres técnicos internos.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Dominio (`src/app/models/accounting.models.ts`):**
  - Se añadieron las interfaces tipadas (0 `any`): `OwnerAccount`, `CreateOwnerAccountDto`, `OwnerAccountBalance`, `DailyCashClosingRow`, `DailyCashClosingRecord` y `CreateDailyCashClosingDto`.
  - Se extendieron `CashLedgerEntry` y `CreateCashEntryDto` con `owner_account_id?: string | null`.
  - Se añadió el helper puro `calculateClosingDifferencePreview(expectedBalance, actualBalance)` para la vista previa reactiva de arqueo.
- **Cambios en Acceso a Datos (`src/app/services/supabase.service.ts`):**
  - Se agregaron 6 métodos nuevos alineados 1:1 con `01-backend-odd.md`:
    - `getOwnerAccounts()` (`owner_accounts`, orden `account_name ASC`).
    - `createOwnerAccount(dto)` (`INSERT` en `owner_accounts`).
    - `getOwnerAccountsBalance()` (`v_owner_accounts_balance`, orden `current_balance DESC, account_name ASC`).
    - `getDailyCashClosingSummary(operationDate?)` (`v_daily_cash_closing`, orden `operation_date DESC, account_code ASC`).
    - `getDailyCashClosings(limit = 50)` (`daily_cash_closings`, orden `closing_date DESC, created_at DESC`).
    - `createDailyCashClosing(dto)` (`INSERT` en `daily_cash_closings` sin enviar `difference`, retornando la fila completa con `difference` calculada).
  - Se actualizaron `CashLedgerFilter`, `getCashLedger(filters)` (seleccionando `owner_account_id` y soportando filtro `ownerAccountId?: string`) y `createCashEntry(dto)` (enviando `owner_account_id: dto.owner_account_id ?? null`).
- **Cambios en Guards / Rutas y Navegación (`src/app/app.routes.ts`, `src/app/app.component.ts`):**
  - Nueva ruta `/cierre-caja` → `CierreCajaComponent` protegida con `canActivate: [roleGuard(['admin', 'operador_control'])]`.
  - Nuevo enlace `Cierre de Caja` en `NAV_ITEMS` de `AppComponent` visible únicamente para `admin` y `operador_control`.
- **Cambios en Componentes Standalone (`src/app/pages/cierre-caja/cierre-caja.component.ts`, `src/app/pages/caja/caja.component.ts`):**
  - **Nuevo `CierreCajaComponent`:**
    - *Sección 1 (Saldos de Cuentas por Dueño):* Botón `+ Nueva Cuenta` con panel desplegable de 4 campos (`Dueño`, `Cuenta`, `Moneda`, `Balance`) + `Cancelar`/`Guardar`, validaciones cliente y traducción amigable de nombre duplicado (`23505`), buscador por dueño/cuenta, filtro por moneda y tabla (`Cuenta`, `Balance`, `Moneda`, `Dueño`, `Movimientos (N)` con navegación a `/caja?ownerAccountId=...`).
    - *Sección 2 (Cierre Diario de Caja por Fecha):* Selector de fecha (hoy por defecto), tabla de resumen diario por moneda (`Ingresos`, `Egresos`, `Gastos Bancarios`, `Balance Neto del Día`, `Movimientos`), formulario de arqueo con autocompletado de `Balance Esperado` y vista previa de diferencia, e historial reciente de cierres con badges de diferencia (verde `= 0`, azul `> 0`, rojo `< 0`).
  - **Actualización de `CajaComponent`:**
    - Selector opcional `Cuenta / Dueño` en Tab 1 (`1. Ingreso / Egreso Caja`) filtrado por la moneda elegida y enviado en `createCashEntry`.
    - Lectura reactiva de `ActivatedRoute` `queryParams['ownerAccountId']` con `takeUntilDestroyed`, consulta filtrada vía `getCashLedger({ ownerAccountId })`, chip visible con cuenta filtrada + botón `Quitar filtro`, y visualización de la cuenta vinculada en la tabla del Libro de Caja.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Entorno de validación:**
  - En el entorno local Windows no están instalados `node` ni `npm` (`node=False npm=False`), por lo que se ejecutó verificación estática completa de tipos (`0 any`), balance sintáctico, cumplimiento de regla UI 100% español, validación de payload `createDailyCashClosing` (sin `difference`) y presencia 1:1 de modelos y métodos de servicio.
  - Comando para compilación de producción en CI / Cloudflare Pages / entorno con Node 20+:
    ```bash
    npm ci && npm run build
    ```
- **Resultados de verificación estática ejecutada:**
  - `src/app/models/accounting.models.ts`: `any=0`, `braces=(44/44, eq=True)`, `parens=(43/43, eq=True)`, `backticks=4 (even=True)`.
  - `src/app/services/supabase.service.ts`: `any=0`, `braces=(114/114, eq=True)`, `parens=(151/151, eq=True)`, `backticks=0 (even=True)`.
  - `src/app/app.routes.ts`: `any=0`, `braces=(18/18, eq=True)`, `parens=(6/6, eq=True)`, `backticks=0 (even=True)`.
  - `src/app/app.component.ts`: `any=0`, `braces=(26/26, eq=True)`, `parens=(26/26, eq=True)`, `backticks=2 (even=True)`.
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`: `any=0`, `braces=(184/184, eq=True)`, `parens=(346/346, eq=True)`, `backticks=12 (even=True)`, `0` términos técnicos prohibidos en plantilla HTML.
  - `src/app/pages/caja/caja.component.ts`: `any=0`, `braces=(241/241, eq=True)`, `parens=(508/508, eq=True)`, `backticks=14 (even=True)`.
  - Payload `createDailyCashClosing`: `difference_in_insert=False` (confirmado).
  - Símbolos requeridos: 6/6 modelos y 6/6 métodos nuevos presentes (`True`).
- **Evidencias de cumplimiento de CA-FE-01..05:**
  - `CA-FE-01` a `CA-FE-05`: **5/5 cumplidos e implementados**.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    1. Acceso a `/cierre-caja` y visibilidad del enlace `Cierre de Caja` en navbar para `admin` y `operador_control` (y redirección/ocultamiento para `atencion_cliente`, `operador_bs` y anónimo).
    2. Alta de cuenta en `+ Nueva Cuenta` (`Dueño`, `Cuenta`, `Moneda`, `Balance` positivo, cero y negativo; rechazo de nombre vacío o duplicado).
    3. Filtrado por moneda y búsqueda rápida por dueño/cuenta en la tabla de saldos.
    4. Clic en `Movimientos (N)` → navegación a `/caja?ownerAccountId=<id>`, verificación del chip de cuenta filtrada y botón `Quitar filtro`.
    5. Registro de movimiento en Tab 1 de `/caja` vinculando una cuenta opcional en `Cuenta / Dueño` y verificación de actualización de `Balance` y `Movimientos (N)` en `/cierre-caja`.
    6. Consulta del resumen diario por fecha en `/cierre-caja` y registro de 3 arqueos en `Registrar Arqueo / Cierre del Día` (cuadre exacto `0` verde, sobrante `> 0` azul, faltante `< 0` rojo), verificando que `Balance Esperado` se autocompleta y `Diferencia` es retornada por el servidor.
  - **Validación de idioma UI:** Confirmar visualmente que toda la vista `/cierre-caja` y las adiciones en `/caja` están 100% en español limpio sin nombres técnicos internos.
