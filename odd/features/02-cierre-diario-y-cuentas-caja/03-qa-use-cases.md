# [QA Funcional & Casos de Uso] — Cierre Diario de Caja y Cuentas por Dueño

- **Feature Slug:** `02-cierre-diario-y-cuentas-caja`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Fecha:** `2026-12-08`
- **Dictamen Final:** `APPROVED`

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí | Sí | Fronteras de propiedad de archivos respetadas (SQL/tests vs `src/app/**`). |
| Stage 2 (Explore) documentado | Sí | Sí | Inspección completa del núcleo `01-core-contable-opcion-a` y dependencias aditivas. |
| Stage 3 (Resolve Uncertainty) documentado | Sí | Sí | Decisiones de negocio y UX explícitas (`opening_balance`, `ON DELETE RESTRICT`, `difference` `STORED`, autocompletado, UI 100% español). |
| Stage 4 (Classify) documentado | Sí | Sí | Ambos clasificados como `Medium` con riesgos financieros, RLS y reactividad mitigados. |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí | Sí | Paridad 1:1 verificada entre tablas/vistas SQL y 6 interfaces + extensión `cash_ledger` en `src/app/models/accounting.models.ts`. |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Sí | Sí | 6 Unit Tests AAA (`UT-BE-01` .. `UT-BE-06`) en `supabase/tests/02-cierre-diario-y-cuentas-caja.test.sql` + 6 archivos Frontend implementados con `0` usos de `any`. |
| Stage 7 (Verify & Evidence) completo | Sí | Sí | Suite SQL aprobada en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`); verificación estática Frontend y auditoría de código real completas. |

### Verificación Adicional de Contratos y Reglas Críticas (Código Real)
- **Paridad SQL ↔ TypeScript (1:1):**
  - `public.owner_accounts` (8 cols) ↔ `OwnerAccount` (8 props) y `CreateOwnerAccountDto` (4 props).
  - `public.cash_ledger.owner_account_id` ↔ `CashLedgerEntry.owner_account_id?` y `CreateCashEntryDto.owner_account_id?`.
  - `public.v_owner_accounts_balance` (10 cols) ↔ `OwnerAccountBalance` (10 props).
  - `public.v_daily_cash_closing` (8 cols) ↔ `DailyCashClosingRow` (8 props).
  - `public.daily_cash_closings` (11 cols) ↔ `DailyCashClosingRecord` (11 props) y `CreateDailyCashClosingDto` (7 props, sin `difference`).
- **Invariante de columna generada `difference`:** Verificado en `src/app/services/supabase.service.ts` (`createDailyCashClosing`, líneas 330–350): `DIFFERENCE_IN_INSERT=False`. El campo `difference` nunca se envía en el `INSERT` y siempre se recupera en el `.select(...)` desde PostgreSQL.
- **Idioma UI limpio en `/cierre-caja`:** Verificado en la plantilla HTML de `src/app/pages/cierre-caja/cierre-caja.component.ts`: `FORBIDDEN_TERMS_IN_CIERRE_TEMPLATE=0` (0 menciones a `Supabase`, `PostgreSQL`, `SQL`, `RPC`, `RLS`, `AppSheet`, nombres de tablas/vistas ni términos técnicos internos).
- **Tipado estricto TypeScript:** `0` ocurrencias de `any` en los 6 archivos Frontend auditados.
- **Consistencia de migración incremental y esquema maestro:** `supabase/migrations/02_cierre_diario_y_cuentas_caja.sql` coincide 1:1 con las secciones 10 y 11 de `supabase/schema.sql`.

---

## 2. Catálogo de Casos de Uso de la Característica

> Cada Caso de Uso se deriva explícitamente de lo documentado en las etapas ODD de Backend y Frontend y ha sido validado contra el código real y la ejecución en vivo de la suite SQL en Supabase.

### CU-01: Alta Rápida de Cuentas por Dueño y Cálculo Automático de Saldos
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-01`, Stage 6 `UT-BE-01`) + `02-frontend-odd.md` (Stage 5 `CA-FE-01`, Stage 6 `CierreCajaComponent`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Usuario autenticado con rol `operador_control` o `admin`; catálogo `public.binance_accounts` poblado con monedas activas (`COP`, `USD-USA`, etc.).
- **Pasos de Ejecución:**
  1. Navegar a `/cierre-caja` desde el enlace `Cierre de Caja` de la barra superior.
  2. En la sección `Saldos de Cuentas por Dueño`, pulsar `+ Nueva Cuenta` para desplegar el formulario de 4 campos (`Dueño`, `Cuenta`, `Moneda`, `Balance`).
  3. Registrar la cuenta `Dueño = "Frank"`, `Cuenta = "Colombia"`, `Moneda = "COP"`, `Balance = 1000000` y pulsar `Guardar`.
  4. Registrar la cuenta `Dueño = "Angeles"`, `Cuenta = "Zelle-Churry"`, `Moneda = "USD-USA"`, `Balance = 500`.
  5. Vincular movimientos de ingreso y egreso en `cash_ledger` y probar el buscador por texto (`Frank`, `Colombia`) y el filtro por moneda (`COP`, `USD-USA`, `Todas las monedas`).
- **Resultado Esperado:**
  - Las cuentas se insertan en `public.owner_accounts` con `is_active = TRUE` y `created_by = auth.uid()`.
  - `public.v_owner_accounts_balance` retorna exactamente `current_balance = ROUND(opening_balance + total_ingresos - total_egresos, 4)` y `movements_count` (`Colombia = 3.688.000,0000` con `3` movimientos; `Zelle-Churry = 700,2500` con `2` movimientos).
  - La tabla muestra `Cuenta`, `Balance`, `Moneda`, `Dueño`, `Movimientos (N)` y filtra reactivamente vía `filteredAccountBalances`.
- **Resultado Obtenido:**
  - `UT-BE-01` aprobado en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`), confirmando `Colombia = 3688000.0000 (3 movs)` y `Zelle-Churry = 700.2500 (2 movs)`.
  - Verificado en `CierreCajaComponent` (líneas 72–251, 590–604, 746–798) y `SupabaseService` (`createOwnerAccount`, `getOwnerAccountsBalance`): formulario con los 4 campos exactos, botones `Cancelar`/`Guardar`, recarga tras inserción y filtros reactivos correctos.
- **Estado:** `PASS`

---

### CU-02: Vínculo Opcional de Cuenta en `/caja` y Navegación Cruzada desde `Movimientos (N)`
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-01`, extensión `cash_ledger.owner_account_id`) + `02-frontend-odd.md` (Stage 3.3, 3.4, Stage 5 `CA-FE-02`, `CA-FE-04`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Al menos una cuenta activa creada en `owner_accounts` (ej. `Colombia` en `COP`).
- **Pasos de Ejecución:**
  1. En `/cierre-caja`, hacer clic en el botón `Movimientos (N)` de una cuenta (ej. `Colombia`).
  2. Verificar redirección a `/caja?ownerAccountId=<id>`, carga filtrada del Libro de Caja mediante `getCashLedger({ ownerAccountId })` y presencia del chip `Cuenta: Colombia (Frank)` con botón `Quitar filtro`.
  3. Pulsar `Quitar filtro` y comprobar limpieza del queryParam `ownerAccountId` y recarga completa del libro sin doble petición.
  4. En Tab 1 (`1. Ingreso / Egreso Caja`) de `/caja`, seleccionar `Moneda = COP`, verificar que el selector `Cuenta / Dueño (Opcional)` lista solo cuentas activas en `COP`, elegir `Colombia — Frank (COP)`, cambiar moneda a `USD-USA` y confirmar que el selector reinicia a `Sin cuenta específica`.
  5. Registrar un movimiento con `owner_account_id` seleccionado y verificar que se muestra el nombre de la cuenta debajo del ticker en la tabla del Libro de Caja.
- **Resultado Esperado:**
  - Navegación a `/caja?ownerAccountId=<id>` filtra correctamente el libro en servidor vía `.eq('owner_account_id', filters.ownerAccountId)`.
  - `createCashEntry` persiste `owner_account_id` (o `null` si se deja vacío) sin romper movimientos históricos ni flujos previos.
  - Al quitar el filtro se restaura la vista completa del libro.
- **Resultado Obtenido:**
  - Verificado en `CierreCajaComponent.goToAccountMovements` (líneas 843–847), `CajaComponent` (líneas 217–235, 703–722, 804–809, 894–913, 987–1035, 1057–1065, 1111–1120) y `SupabaseService` (`getCashLedger` líneas 205–233, `createCashEntry` líneas 235–256).
  - La sincronización `queryParamMap` con `takeUntilDestroyed` y `clearOwnerAccountFilter()` evita recargas duplicadas y resetea limpiamente el estado.
- **Estado:** `PASS`

---

### CU-03: Resumen Diario por Fecha y Registro de Arqueo con Columna Generada `difference`
- **Origen ODD:** `01-backend-odd.md` (Stage 3.3, Stage 5 `CA-BE-02`, `CA-BE-03`, Stage 6 `UT-BE-02`, `UT-BE-03`) + `02-frontend-odd.md` (Stage 3.2, 3.5, Stage 5 `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Movimientos registrados en `cash_ledger` para una fecha dada (incluyendo `GASTO_BANCARIO`) y sesión activa de `operador_control` o `admin`.
- **Pasos de Ejecución:**
  1. En `/cierre-caja`, Sección 2 (`Cierre Diario de Caja por Fecha`), seleccionar una fecha en el control `Fecha` (hoy por defecto).
  2. Verificar la tabla de resumen diario (`Moneda`, `Ingresos`, `Egresos`, `Gastos Bancarios`, `Balance Neto del Día`, `Movimientos`) proveniente de `v_daily_cash_closing`.
  3. En `Registrar Arqueo / Cierre del Día`, seleccionar una cuenta específica en `Cuenta / Dueño (Opcional)` y comprobar que `Moneda` se sincroniza (bloqueándose para evitar inconsistencia) y `Balance Esperado` se autocompleta con su `current_balance`. Luego limpiar la cuenta para cierre general por moneda y verificar que `Balance Esperado` toma `net_day_balance` de esa moneda.
  4. Registrar 3 arqueos:
     - Sobrante: `expected = 3688000`, `actual = 3690000` (`+2000`, badge azul `bg-sky-100`).
     - Faltante: `expected = 700.25`, `actual = 700.00` (`-0.25`, badge rojo `bg-rose-100`).
     - Cuadre exacto: `expected = 2688000`, `actual = 2688000` (`0`, badge verde `bg-emerald-100`).
  5. Confirmar que el payload enviado a `daily_cash_closings` omite `difference` y que el historial muestra el valor oficial retornado por PostgreSQL.
- **Resultado Esperado:**
  - `v_daily_cash_closing` agrupa exactamente por `(operation_date, cutoff_period, account_code)` separando `total_bank_fees` (`EGRESO` + `GASTO_BANCARIO`) y calculando `net_day_balance`.
  - PostgreSQL calcula automáticamente `difference = ROUND(actual_balance - expected_balance, 4)` (`2000.0000`, `-0.2500`, `0.0000`).
  - La UI muestra vista previa reactiva (`previewDifference`), nunca envía `difference` en `INSERT`, y colorea correctamente el historial (`= 0` verde, `> 0` azul, `< 0` rojo).
- **Resultado Obtenido:**
  - `UT-BE-02` y `UT-BE-03` aprobados en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`).
  - Verificación estática confirmada: `DIFFERENCE_IN_INSERT=False` en `SupabaseService.createDailyCashClosing` (líneas 330–350).
  - Autocompletado (`onClosingOwnerAccountChange`, `syncExpectedBalanceFromSelection`) y badges de color (`getDifferenceBadgeClass`, `getDifferenceBoxClass`, `getDifferenceStatusLabel`) verificados en `CierreCajaComponent` (líneas 713–744, 800–888).
- **Estado:** `PASS`

---

### CU-04: Casos Borde y Restricciones de Integridad en Cliente y PostgreSQL
- **Origen ODD:** `01-backend-odd.md` (Stage 3.1, 3.2, Stage 5 `CA-BE-04`, Stage 6 `UT-BE-04`) + `02-frontend-odd.md` (Stage 5.4, Stage 6 `submitNewAccount`)
- **Actor / Rol:** `admin` / `operador_control`
- **Precondiciones:** Cuenta `Colombia` existente con al menos un movimiento vinculado en `cash_ledger`.
- **Pasos de Ejecución:**
  1. Intentar registrar una cuenta con `Dueño` o `Cuenta` en blanco (`"   "`).
  2. Intentar registrar una cuenta con `account_name` duplicado (`"Colombia"`).
  3. Registrar una cuenta con `opening_balance = 0` y otra con `opening_balance = -150.50` (sobregiro permitido).
  4. Intentar insertar en `owner_accounts` con `account_code` inexistente (`'FAKE-COIN'`).
  5. Intentar ejecutar `DELETE` sobre una cuenta en `owner_accounts` que ya posee movimientos en `cash_ledger`.
- **Resultado Esperado:**
  - Textos en blanco bloqueados tanto en formulario Angular (`submitNewAccount`) como por `CHECK (LENGTH(TRIM(...)) > 0)` (`check_violation`).
  - Nombre duplicado rechazado por `UNIQUE` (`unique_violation` / código `23505`) y traducido en UI al mensaje claro: *"Ya existe una cuenta registrada con ese nombre. Elige otro nombre."*
  - `opening_balance` `0` o negativo aceptado sin error (`NUMERIC(14,4)` sin restricción `>= 0`).
  - `account_code` inexistente rechazado por `FK` (`foreign_key_violation`).
  - `DELETE` sobre cuenta con historial rechazado por `ON DELETE RESTRICT` (`foreign_key_violation`).
- **Resultado Obtenido:**
  - `UT-BE-04` aprobado en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`), validando los 4 rechazos de integridad en PostgreSQL.
  - Verificado en `CierreCajaComponent.submitNewAccount` (líneas 746–791): validación de strings vacíos, aceptación de `openingBalance` finito (incluyendo `0` y negativos) y traducción de error `23505`.
- **Estado:** `PASS`

---

### CU-05: Seguridad, Segregación de Roles (`roleGuard` + RLS) y Endurecimiento de Privilegios
- **Origen ODD:** `01-backend-odd.md` (Stage 5.2, `CA-BE-05`, Stage 6 `UT-BE-05`) + `02-frontend-odd.md` (Stage 5.3, `CA-FE-05`)
- **Actor / Rol:** `admin`, `operador_control`, `atencion_cliente`, `operador_bs`, `anónimo`
- **Precondiciones:** Políticas RLS activas en `owner_accounts` y `daily_cash_closings`, vistas con `security_invoker = true` + filtro `current_user_role()`, y `roleGuard` configurado en Angular.
- **Pasos de Ejecución:**
  1. Verificar rutas y menú para `admin` y `operador_control`: ambos ven `Cierre de Caja` en `NAV_ITEMS` y acceden a `/cierre-caja`.
  2. Intentar acceder a `/cierre-caja` como `atencion_cliente`, `operador_bs` y usuario no autenticado (`anon`).
  3. Validar RLS en base de datos para `operador_control`: puede `UPDATE` en `owner_accounts`, pero sus `DELETE` en `owner_accounts` y `UPDATE`/`DELETE` en `daily_cash_closings` afectan `0` filas.
  4. Validar RLS en base de datos para `atencion_cliente` y `operador_bs`: `SELECT` en `v_owner_accounts_balance`, `v_daily_cash_closing` y `daily_cash_closings` retorna `0` filas; `INSERT` en `owner_accounts` y `daily_cash_closings` lanza `insufficient_privilege`.
  5. Verificar revocación de privilegios para `PUBLIC`/`anon` en vistas y RPCs, y `PUBLIC`/`anon`/`authenticated` en las 4 funciones trigger.
- **Resultado Esperado:**
  - `atencion_cliente` y `operador_bs` no ven `Cierre de Caja` en el menú y `roleGuard` los redirige a `/atencion` y `/operador-bs` respectivamente; `anon` redirige a `/login`.
  - RLS y vistas `security_invoker = true` garantizan 0 fuga de datos y 0 escrituras no autorizadas.
  - 0 warnings de privilegios en funciones trigger y vistas para `anon`.
- **Resultado Obtenido:**
  - `UT-BE-05` aprobado en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`).
  - Verificado en código real: `src/app/app.routes.ts` (líneas 29–32: `canActivate: [roleGuard(['admin', 'operador_control'])]`), `src/app/app.component.ts` (línea 16: `roles: ['admin', 'operador_control']`), `src/app/guards/role.guard.ts` (líneas 6–22), y `supabase/migrations/02_cierre_diario_y_cuentas_caja.sql` (líneas 29–59, 103–133, 144–225).
- **Estado:** `PASS`

---

### CU-06: Trazabilidad en Auditoría Inmutable y Cumplimiento UI 100% Español Limpio
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-06`, Stage 6 `UT-BE-06`) + `02-frontend-odd.md` (Stage 3.1, Stage 5 `CA-FE-05`, Stage 7)
- **Actor / Rol:** `admin`
- **Precondiciones:** Mutaciones previas (`INSERT`/`UPDATE`) ejecutadas sobre `owner_accounts` y `daily_cash_closings`.
- **Pasos de Ejecución:**
  1. Consultar `public.audit_logs` como `admin` tras las altas/actualizaciones de cuentas y registros de cierre.
  2. Verificar la existencia de registros automáticos con `tabla = 'owner_accounts'` (`2 INSERT`, `>= 1 UPDATE`) y `tabla = 'daily_cash_closings'` (`3 INSERT`) con payload JSONB `datos_nuevos` completo.
  3. Auditar toda la plantilla HTML visible y mensajes de usuario de `/cierre-caja` (`src/app/pages/cierre-caja/cierre-caja.component.ts`) y la etiqueta de navegación en `AppComponent` para comprobar ausencia total de términos técnicos internos.
- **Resultado Esperado:**
  - Triggers `trg_audit_owner_accounts` y `trg_audit_daily_cash_closings` registran cada mutación en `public.audit_logs` vía `public.fn_audit_log_changes()`.
  - 0 términos técnicos internos en la UI visible de `/cierre-caja`; lenguaje 100% de negocio en español.
- **Resultado Obtenido:**
  - `UT-BE-06` aprobado en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`).
  - Auditoría automatizada de plantilla HTML confirmada: `FORBIDDEN_TERMS_IN_CIERRE_TEMPLATE=0 []` y `0` usos de `any` en los 6 archivos TypeScript.
- **Estado:** `PASS`

---

## 3. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-01` | Stage 5 (`CA-BE-01`), Stage 6 (`UT-BE-01`) | Stage 5 (`CA-FE-01`), Stage 6 | Funcional (Happy Path) | `PASS` | `UT-BE-01` vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`) + `CierreCajaComponent` (4 campos exactos + filtros reactivos). |
| `CU-02` | Stage 5 (`CA-BE-01`, `cash_ledger.owner_account_id`) | Stage 3.3–3.4, Stage 5 (`CA-FE-02`, `CA-FE-04`) | Integración UI ↔ Datos | `PASS` | `goToAccountMovements` → `/caja?ownerAccountId`, chip `Quitar filtro`, selector moneda-cuenta en Tab 1 y `getCashLedger`/`createCashEntry`. |
| `CU-03` | Stage 3.3, Stage 5 (`CA-BE-02`, `CA-BE-03`), Stage 6 (`UT-BE-02`, `UT-BE-03`) | Stage 3.2, 3.5, Stage 5 (`CA-FE-03`) | Funcional + Integridad Servidor | `PASS` | `UT-BE-02`/`UT-BE-03` vivos en Supabase + `DIFFERENCE_IN_INSERT=False` + badges verde/azul/rojo y autocompletado verificados. |
| `CU-04` | Stage 3.1–3.2, Stage 5 (`CA-BE-04`), Stage 6 (`UT-BE-04`) | Stage 5.4, Stage 6 (`submitNewAccount`) | Bordes y Validaciones | `PASS` | `UT-BE-04` vivo en Supabase (`UNIQUE`, `CHECK`, `FK`, `ON DELETE RESTRICT`) + manejo `23505` y `opening_balance <= 0` en UI. |
| `CU-05` | Stage 5.2 (`CA-BE-05`), Stage 6 (`UT-BE-05`), Sec. 5/11 Hardening | Stage 5.3 (`CA-FE-05`) | Seguridad (Guards + RLS) | `PASS` | `UT-BE-05` vivo en Supabase + `roleGuard(['admin', 'operador_control'])` en `/cierre-caja` + `NAV_ITEMS` filtrado + `REVOKE EXECUTE` triggers/anon. |
| `CU-06` | Stage 5 (`CA-BE-06`), Stage 6 (`UT-BE-06`) | Stage 3.1, Stage 5 (`CA-FE-05`), Stage 7 | Auditoría y Calidad UI | `PASS` | `UT-BE-06` vivo en Supabase (`audit_logs`) + `FORBIDDEN_TERMS_IN_CIERRE_TEMPLATE=0` + `0 any` en TS. |

---

## 4. Dictamen Final y Acciones Correctivas

- **Veredicto:** `APPROVED`
- **Defectos bloqueantes encontrados:** Ninguno (`0`).
- **Observación informativa no bloqueante (mejora futura):**
  - En `src/app/pages/caja/caja.component.ts`, cuando el usuario llega a `/caja?ownerAccountId=<id>` con el filtro de cuenta activo, `loadAll()` filtra `ledger` por `ownerAccountId`, por lo que el cálculo de `nonVesQueue()` en Tab 3 (`3. Pago Internacional`) usa temporalmente el subconjunto filtrado mientras el chip `Cuenta: ... [Quitar filtro]` permanezca activo. El comportamiento es transparente gracias al chip visible y no afecta ningún criterio de `02-cierre-diario-y-cuentas-caja`, pero puede considerarse consultar los pagos `PAGO_PAIS` de forma independiente si se desea aislar Tab 3 del filtro del libro en una iteración futura.
- **Conclusión QA:** Las 7 etapas ODD de Backend y Frontend están completas y alineadas 1:1, los 6 Unit Tests SQL pasaron en vivo en Supabase (`ALL_6_CLOSING_UNIT_TESTS_PASSED`), los 6 Casos de Uso (`CU-01` .. `CU-06`) obtuvieron estado `PASS` y no se detectaron brechas de seguridad, cálculo ni idioma UI. La feature `02-cierre-diario-y-cuentas-caja` queda **APROBADA** para entrega.
