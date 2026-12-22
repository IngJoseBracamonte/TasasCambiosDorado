# [QA Funcional & Casos de Uso] — Ingresos por Cuenta y Acceso a Rentabilidad para Atención al Cliente

- **Feature Slug:** `atencion-ingresos-por-cuenta`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Fecha:** `2026-12-22`
- **Dictamen Final:** `APPROVED`

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí | Sí | Fronteras y archivos autorizados correctamente delimitados. |
| Stage 2 (Explore) documentado | Sí | Sí | Inspección de `schema.sql`, migración 10, `SupabaseService` y `AtencionComponent`. |
| Stage 3 (Resolve Uncertainty) documentado | Sí | Sí | Resueltos: bloqueo de `EGRESO`, filtro `deleted_at IS NULL`, pestañas en UI y cuentas `null`. |
| Stage 4 (Classify) documentado | Sí | Sí | Riesgo `Low` justificado en ambos documentos. |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí | Sí | `OwnerAccount` y `CashLedgerEntry` (`entry_type = 'INGRESO'`) alineados 1:1. |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Sí | Sí | `16_atencion_ingresos_por_cuenta.sql` + `16-atencion-ingresos-por-cuenta.test.sql` (`UT-BE-01` a `UT-BE-03`). |
| Stage 7 (Verify & Evidence) completo | Sí | Sí | Comandos SQL y revisión estática TypeScript documentados. |

---

## 2. Catálogo de Casos de Uso de la Característica

> Cada Caso de Uso se deriva explícitamente de lo documentado en las etapas ODD de Backend y Frontend y fue verificado contra los artefactos implementados.

### CU-001: Visualización de Ingresos por Cuenta en Atención al Cliente (Happy Path)
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `CA-BE-01`, `CA-BE-02`) + `02-frontend-odd.md` (Stage 5.5, `CA-FE-01`)
- **Actor / Rol:** `atencion_cliente`
- **Precondiciones:**
  - Usuario autenticado con rol `atencion_cliente` en `public.profiles`.
  - Existen cuentas activas en `public.owner_accounts` y movimientos `INGRESO` activos (`deleted_at IS NULL`) en `public.cash_ledger` (ej. `ENTRADA_JEFE`, `ORDEN_CLIENTE`).
- **Pasos de Ejecución:**
  1. Navegar a `/atencion`.
  2. Seleccionar la pestaña `Ingresos por Cuenta`.
  3. Verificar que `loadData()` invoque `SupabaseService.getCashLedger({ entryType: 'INGRESO', limit: 200 })` y `getOwnerAccounts()`.
- **Resultado Esperado:**
  - La tabla muestra los ingresos con fecha (`operation_date`), cuenta (`account_name — owner_name`, o `"Sin cuenta asignada"` si `owner_account_id` es `null`), moneda (`account_code`), categoría (`category`), monto (`amount`) y referencia/comentario (`notes`).
- **Resultado Obtenido:**
  - Verificado en `src/app/pages/atencion/atencion.component.ts` (pestaña `Ingresos por Cuenta`, signals `activeTab`, `incomeEntries`, `filteredIncomeEntries`) y en `supabase/migrations/16_atencion_ingresos_por_cuenta.sql` (política `cash_ledger_select_by_role`).
- **Estado:** `PASS`

---

### CU-002: Filtrado por Cuenta y Fecha + Totales por Moneda y Estado Vacío
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1) + `02-frontend-odd.md` (Stage 3, 5.2, 5.4, `CA-FE-02`)
- **Actor / Rol:** `atencion_cliente`
- **Precondiciones:**
  - Pestaña `Ingresos por Cuenta` abierta en `/atencion` con registros cargados.
- **Pasos de Ejecución:**
  1. Seleccionar una cuenta específica en el filtro de cuenta (`selectedIncomeOwnerAccountId`).
  2. Seleccionar una fecha en el filtro de fecha (`selectedIncomeDate`).
  3. Verificar la actualización de `filteredIncomeEntries()` e `incomeTotalsByCurrency()`.
  4. Probar una combinación sin coincidencias y luego pulsar `Limpiar filtros`.
- **Resultado Esperado:**
  - `filteredIncomeEntries` filtra reactivamente por `owner_account_id` y `operation_date`.
  - `incomeTotalsByCurrency` recalcula los totales por moneda.
  - Si no hay resultados, se muestra el estado vacío (`empty`) sin errores.
  - `SupabaseService.getCashLedger()` soporta además `operationDate?: string` en `CashLedgerFilter`.
- **Resultado Obtenido:**
  - Verificado en `src/app/services/supabase.service.ts` (líneas 105, 413-414) y `src/app/pages/atencion/atencion.component.ts` (líneas 752, 804, 822, 892-907).
- **Estado:** `PASS`

---

### CU-003: Bloqueo de Egresos y Registros Eliminados por RLS para `atencion_cliente`
- **Origen ODD:** `01-backend-odd.md` (Stage 3, 5.2, `CA-BE-03`, `UT-BE-03`) + `02-frontend-odd.md` (Stage 2)
- **Actor / Rol:** `atencion_cliente`
- **Precondiciones:**
  - Existen registros en `public.cash_ledger` con `entry_type = 'EGRESO'` (ej. `SALIDA_JEFE`) y/o con `deleted_at IS NOT NULL`.
- **Pasos de Ejecución:**
  1. Ejecutar consulta `SELECT` sobre `public.cash_ledger` autenticado como `atencion_cliente` (simulado en `supabase/tests/16-atencion-ingresos-por-cuenta.test.sql`).
  2. Verificar que la política `cash_ledger_select_by_role` excluya `entry_type = 'EGRESO'` y filas con `deleted_at IS NOT NULL`.
- **Resultado Esperado:**
  - `COUNT(*) = 0` para movimientos `EGRESO` bajo rol `atencion_cliente`.
  - Ningún egreso se expone en la respuesta de Supabase ni en la UI.
- **Resultado Obtenido:**
  - Verificado en `supabase/migrations/16_atencion_ingresos_por_cuenta.sql` (líneas 11-18) y `supabase/tests/16-atencion-ingresos-por-cuenta.test.sql` (`UT-BE-01`, `UT-BE-02`, `UT-BE-03`).
- **Estado:** `PASS`

---

### CU-004: Acceso a `/rentabilidad` y Visibilidad en Navegación para `atencion_cliente`
- **Origen ODD:** `02-frontend-odd.md` (Stage 5.3, Stage 6, Stage 7)
- **Actor / Rol:** `atencion_cliente`
- **Precondiciones:**
  - Sesión activa con rol `atencion_cliente`.
- **Pasos de Ejecución:**
  1. Verificar que el menú de navegación en `AppComponent` muestre el enlace `Rentabilidad`.
  2. Navegar a `/rentabilidad`.
  3. Verificar que `roleGuard` permita el acceso a `RentabilidadComponent` para `admin`, `operador_control` y `atencion_cliente`.
- **Resultado Esperado:**
  - El ítem `Rentabilidad` es visible en `NAV_ITEMS` para `atencion_cliente`.
  - La ruta `/rentabilidad` carga `RentabilidadComponent` sin redirección de bloqueo.
- **Resultado Obtenido:**
  - Verificado en `src/app/app.routes.ts` (líneas 53-56: `canActivate: [roleGuard(['admin', 'operador_control', 'atencion_cliente'])]`) y `src/app/app.component.ts` (líneas 21-24: `roles: ['admin', 'operador_control', 'atencion_cliente']`).
- **Estado:** `PASS`

---

## 3. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-001` | Stage 5 (`CA-BE-01`, `CA-BE-02`) | Stage 5.5 (`CA-FE-01`) | Funcional (Happy Path) | `PASS` | `16_atencion_ingresos_por_cuenta.sql` + `atencion.component.ts` |
| `CU-002` | Stage 5.1 | Stage 3, 5.2, 5.4 (`CA-FE-02`) | Filtros y Bordes | `PASS` | `supabase.service.ts` (`operationDate`) + `atencion.component.ts` |
| `CU-003` | Stage 3, 5.2, 6 (`UT-BE-03`) | Stage 2 | Seguridad (RLS) | `PASS` | `16_atencion_ingresos_por_cuenta.sql` + `16-atencion-ingresos-por-cuenta.test.sql` |
| `CU-004` | N/A (Solo Frontend) | Stage 5.3, 6, 7 | Seguridad (Guards + Nav) | `PASS` | `app.routes.ts` (L53-56) + `app.component.ts` (L21-24) |

---

## 4. Dictamen Final y Acciones Correctivas

- **Veredicto:** `APPROVED`
- **Resumen:**
  - Documentación ODD de Backend (`01-backend-odd.md`) y Frontend (`02-frontend-odd.md`) completa en sus 7 etapas y alineada 1:1 en contratos.
  - Política RLS `cash_ledger_select_by_role`, suite de pruebas unitarias AAA (`16-atencion-ingresos-por-cuenta.test.sql`), filtros en `SupabaseService` y `AtencionComponent`, y acceso a `/rentabilidad` para `atencion_cliente` verificados sin defectos.
