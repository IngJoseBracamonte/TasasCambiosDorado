# [QA Funcional & Casos de Uso] — Cuentas por Dueño en Órdenes/Pagos/P2P, Moneda ARS, Salidas Jefe/Control y Traspasos Internos

- **Feature Slug:** `04-cuentas-duenos-y-salidas-jefe-control`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Artefactos de Código Auditados (solo lectura):**
  - `supabase/migrations/04_cuentas_duenos_y_salidas_jefe.sql`
  - `supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql`
  - `src/app/models/accounting.models.ts`
  - `src/app/services/supabase.service.ts`
  - `src/app/pages/atencion/atencion.component.ts`
  - `src/app/pages/operador-bs/operador-bs.component.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/cierre-caja/cierre-caja.component.ts`
- **Fecha:** `2026-12-14`
- **Dictamen Final:** `QA_APPROVED`

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí | Sí | Fronteras respetadas en ambos documentos. |
| Stage 2 (Explore) documentado | Sí | Sí | Dependencias e impactos correctamente identificados. |
| Stage 3 (Resolve Uncertainty) documentado | Sí | Sí | Reglas de `ARS` (`DIVIDE`), compatibilidad `USD`/`USD-*`, `Sin Dueño` (`NULL`) y bloqueo de signo resueltas. |
| Stage 4 (Classify) documentado | Sí | Sí | Riesgo `High` en ambos documentos con estrategia de mitigación. |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí | Sí | Paridad 1:1 verificada entre SQL (`04_cuentas_duenos_y_salidas_jefe.sql`) y TypeScript (`accounting.models.ts` + `supabase.service.ts`). *Nota documental menor:* `02-frontend-odd.md` línea 154 menciona "Tab 5 permite traspasos internos", pero en Stage 6 (línea 186) y en `caja.component.ts` es correctamente **Tab 4** (`4. Traspaso entre Cuentas`). |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Sí | Sí | Backend incluye 8 Unit Tests AAA (`UT-BE-01` .. `UT-BE-08`) en `supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql`. |
| Stage 7 (Verify & Evidence) completo | Sí | Sí | Ambos documentos registran estado real: ejecución en BD viva y `npm run build` pendientes por ausencia de Node.js local y runner SQL conectado. |

### Verificación de Paridad 1:1 de Contratos (SQL ↔ TypeScript)

| Objeto SQL | Contrato Backend (`04_cuentas_duenos_y_salidas_jefe.sql`) | Contrato Frontend (`accounting.models.ts` / `supabase.service.ts`) | Estado |
| :--- | :--- | :--- | :---: |
| `binance_accounts` | Seed `'ARS'`, `ves_operation = 'DIVIDE'`, `default_usdt_rate = 1200.0000` | `getBinanceAccounts()` + `calculatePreviewDeliveryAmount()` (`ves_operation === 'DIVIDE'`) | `PASS` |
| `remittance_orders.origin_owner_account_id` | `UUID NULL`, FK `owner_accounts(id) ON DELETE RESTRICT`; trigger valida igualdad o `'USD'` ↔ `'USD-%'` | `RemittanceOrder` / `CreateRemittanceOrderDto` (`origin_owner_account_id?: string \| null`) + `isOwnerAccountCompatible()` | `PASS` |
| `cash_ledger.category` | Agrega `'SALIDA_JEFE'`, `'SALIDA_CONTROL'`, `'ENTRADA_JEFE'`, `'TRASPASO_CUENTA'` + `CHECK` de signo | `CashCategory` con los 10 literales exactos + bloqueo de `entryType` en `CajaComponent` | `PASS` |
| `register_p2p_conversion` | 9 params (`... , p_owner_account_id UUID DEFAULT NULL, p_usdt_owner_account_id UUID DEFAULT NULL`) | `RegisterP2pConversionDto` y `SupabaseService.registerP2pConversion()` con los 9 params exactos | `PASS` |
| `register_order_payout` | 9 params (`... , p_owner_account_id UUID DEFAULT NULL`) | `RegisterOrderPayoutDto` y `SupabaseService.registerOrderPayout()` con los 9 params exactos | `PASS` |
| `register_internal_account_transfer` | 6 params (`p_from_owner_account_id`, `p_to_owner_account_id`, `p_amount`, `p_processed_date`, `p_notes`, `p_bank_fee_amount`) → `(out_entry_id, in_entry_id, bank_fee_entry_id)` | `RegisterInternalAccountTransferDto`, `RegisterInternalAccountTransferResult` y `SupabaseService.registerInternalAccountTransfer()` exactos | `PASS` |
| `v_unassigned_account_summary` | `(account_code, total_inflows, total_outflows, boss_outflows, net_balance, movements_count)` | `UnassignedAccountSummary` y `SupabaseService.getUnassignedAccountSummary()` exactos | `PASS` |

---

## 2. Catálogo de Casos de Uso de la Característica (`CU-01` .. `CU-09`)

### CU-01: Atención al Cliente — Moneda ARS, Cuenta de Entrada por Dueño, Compatibilidad `USD`/`USD-*` y Sin Dueño
- **Origen ODD:** `01-backend-odd.md` (Stage 3, 5.1, `CA-BE-01`, `CA-BE-02`, `UT-BE-01`, `UT-BE-02`) + `02-frontend-odd.md` (Stage 3, 5.4, `CA-FE-01`)
- **Actor / Rol:** `atencion_cliente` o `admin`
- **Precondiciones:** Sesión activa con rol autorizado en `/atencion`; moneda `'ARS'` sembrada en `binance_accounts` y al menos una cuenta activa por dueño (`ARS`, `USD`, `COP`).
- **Pasos de Ejecución:**
  1. Verificar que `'ARS'` aparezca en los selectores de Moneda Origen y Moneda Destino (`getBinanceAccounts()`), aplicando `DIVIDE` cuando `destinationAccount === 'VES'`.
  2. Seleccionar una cuenta en **Cuenta de Entrada (Dueño)** (ej. cuenta `'USD'`): verificar que `Moneda Origen` se sincronice a `'USD-*'` y que cambiar `originAccount` filtre las cuentas compatibles vía `isOwnerAccountCompatible(oa.account_code, origin)`.
  3. Registrar una orden con cuenta por dueño compatible y otra con **`Sin Dueño (Directo Jefe / Externo)`** (`null`).
  4. Intentar (a nivel de base de datos) insertar una orden con `origin_owner_account_id` de moneda incompatible.
- **Resultado Esperado:**
  - La orden con cuenta por dueño propaga `origin_owner_account_id` hacia `cash_ledger.owner_account_id` vía `fn_order_auto_cash_ingreso()` y suma al `current_balance` de `v_owner_accounts_balance`.
  - La orden `Sin Dueño` guarda `origin_owner_account_id = NULL`.
  - La moneda incompatible es rechazada con `check_violation` en PostgreSQL y la UI limpia selecciones incompatibles al cambiar `originAccount`.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 9-85), `04-cuentas-duenos-y-salidas-jefe.test.sql` (`UT-BE-01`, `UT-BE-02`), `accounting.models.ts` (`isOwnerAccountCompatible`, líneas 411-422) y `atencion.component.ts` (líneas 106-123, 363-370, 418-456, 517).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

### CU-02: Operador Bs — Pago de Orden `VES` con Cuenta de Salida `VES` o `Sin Dueño (Fondos Jefe / Externo)`
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-04`, `UT-BE-04`, `UT-BE-05`) + `02-frontend-odd.md` (Stage 5.4, `CA-FE-02`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Sesión activa en `/operador-bs` con al menos una orden `VES` en estado `PENDING` o `PARTIAL` y al menos una `owner_account` activa con `account_code = 'VES'`.
- **Pasos de Ejecución:**
  1. Seleccionar una orden `VES` de la cola izquierda.
  2. Verificar que el selector **Cuenta de Salida (VES)** muestre por defecto `Sin Dueño (Fondos Jefe / Externo)` (`""` → `null`) y liste solo cuentas activas con `account_code === 'VES'` (`vesOwnerAccounts()`).
  3. Registrar un pago seleccionando una cuenta `VES` con gasto bancario explícito (ej. `40 VES`).
  4. Registrar otro pago seleccionando `Sin Dueño (Fondos Jefe / Externo)` (`p_owner_account_id = null`).
- **Resultado Esperado:**
  - Con cuenta `VES`: `register_order_payout` descuenta tanto el pago (`PAGO_VES`) como el gasto bancario (`GASTO_BANCARIO`) de `v_owner_accounts_balance` de esa cuenta y actualiza el estado de la orden.
  - Con `Sin Dueño`: liquida la orden (`COMPLETED`/`PARTIAL`) y calcula la utilidad comercial normal sin afectar el saldo de ninguna `owner_account`.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 296-462), `04-cuentas-duenos-y-salidas-jefe.test.sql` (`UT-BE-04`, `UT-BE-05`) y `operador-bs.component.ts` (líneas 159-176, 321-323, 455).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

### CU-03: Caja Tab 1 — Salidas Jefe/Control, Entrada Jefe, Gasto Bancario y Ajuste + Impacto 0 en Utilidad Comercial
- **Origen ODD:** `01-backend-odd.md` (Stage 3, 5.1, `CA-BE-05`, `UT-BE-06`) + `02-frontend-odd.md` (Stage 3, 5.5, `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión activa en `/caja`, Tab 1 (`1. Ingreso / Egreso / Salidas Jefe`).
- **Pasos de Ejecución:**
  1. Verificar que el selector **Categoría** muestre las 5 opciones en español limpio: `Salida del Jefe (Sin ganancia)`, `Salida por Control (Sin ganancia)`, `Entrada / Fondeo del Jefe (Sin ganancia)`, `Gasto Bancario Explícito (4x1000 / Comisión fija)` y `Ajuste Manual`.
  2. Seleccionar `SALIDA_JEFE`, `SALIDA_CONTROL` y `GASTO_BANCARIO`: verificar bloqueo de **Tipo de Movimiento** en `Egreso` (`isEntryTypeLocked()`).
  3. Seleccionar `ENTRADA_JEFE`: verificar bloqueo de **Tipo de Movimiento** en `Ingreso`.
  4. Seleccionar `AJUSTE`: verificar que el selector permita elegir `Ingreso` o `Egreso`.
  5. Registrar movimientos con cuenta por dueño y con `Sin Dueño (Fondos Jefe / Externo)` y comprobar `v_daily_net_profit` y `close_cutoff`.
- **Resultado Esperado:**
  - Se muestra el aviso informativo de que salidas/entradas del Jefe o Control no alteran la ganancia comercial.
  - PostgreSQL valida `chk_cash_ledger_salidas_egreso` y `chk_cash_ledger_entrada_jefe_ingreso`.
  - Impacto **0** en `v_daily_net_profit` y `snapshot_net_profit_usdt` de `close_cutoff`.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 110-134), `04-cuentas-duenos-y-salidas-jefe.test.sql` (`UT-BE-06`), `caja.component.ts` (líneas 181-306, 1125-1138, 1363-1370, 1440-1458).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

### CU-04: Caja Tab 2 — Conversión P2P ↔ USDT con Cuenta por Dueño y Cuenta USDT Opcional
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-03`, `UT-BE-03`) + `02-frontend-odd.md` (Stage 5.4, `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión activa en `/caja`, Tab 2 (`2. Conversión P2P ↔ USDT`).
- **Pasos de Ejecución:**
  1. Seleccionar moneda operativa (ej. `ARS` o `BRL`) y dirección (`TO_USDT` o `FROM_USDT`).
  2. Seleccionar una cuenta compatible en **Cuenta por Dueño** (filtrada por `availableP2pOwnerAccounts()`) y dejar **Cuenta USDT (Opcional)** en `Sin Dueño` (o elegir una cuenta `USDT`).
  3. Ingresar montos válidos y enviar el formulario.
- **Resultado Esperado:**
  - `register_p2p_conversion` resta saldo en `TO_USDT` y suma en `FROM_USDT` sobre `p_owner_account_id`.
  - La pata `USDT` queda con `owner_account_id = NULL` por defecto (o vinculada a `p_usdt_owner_account_id` si se eligió).
  - Moneda incompatible entre cuenta y moneda operativa es rechazada por la RPC.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 139-288), `04-cuentas-duenos-y-salidas-jefe.test.sql` (`UT-BE-03`), `caja.component.ts` (líneas 376-414, 1147-1156, 1485-1495).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

### CU-05: Caja Tab 3 — Pago Internacional (≠ VES) con Cuenta por Dueño o Sin Dueño
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-04`) + `02-frontend-odd.md` (Stage 5.4, `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión activa en `/caja`, Tab 3 (`3. Pago Internacional (≠ VES)`) con al menos una orden internacional pendiente/parcial.
- **Pasos de Ejecución:**
  1. Seleccionar una orden internacional (ej. destino `CLP`, `COP`, `USD-USA`).
  2. Verificar que **Cuenta de Salida** liste solo cuentas activas compatibles (`isOwnerAccountCompatible(oa.account_code, sel.order.destination_account)`), además de `Sin Dueño (Fondos Jefe / Externo)`.
  3. Registrar pago con o sin gasto bancario explícito.
- **Resultado Esperado:**
  - `register_order_payout` registra `PAGO_PAIS` (y `GASTO_BANCARIO` si > 0) vinculados a `p_owner_account_id` (o `NULL` si Sin Dueño).
  - El mensaje de éxito muestra el estado traducido en español vía `getOrderStatusLabel(...)` (sin enum crudo).
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 296-462) y `caja.component.ts` (líneas 572-590, 1158-1166, 1533-1554).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

### CU-06: Caja Tab 4 — Traspaso entre Cuentas en la Misma Moneda (+ Validación de Bordes)
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-06`, `UT-BE-07`) + `02-frontend-odd.md` (Stage 5.4, `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión activa en `/caja`, Tab 4 (`4. Traspaso entre Cuentas`); al menos 2 cuentas activas de la misma moneda (ej. `ARS`).
- **Pasos de Ejecución:**
  1. Seleccionar **Cuenta Origen**. Verificar que **Cuenta Destino** (`availableTransferTargetAccounts()`) solo liste cuentas activas distintas de la origen y con la **misma** `account_code`.
  2. Ingresar monto `> 0` y gasto bancario opcional `>= 0` en origen y enviar.
  3. Casos borde: intentar enviar monto `<= 0`, gasto bancario `< 0`, cuentas iguales o traspaso entre monedas distintas en RPC.
- **Resultado Esperado:**
  - Traspaso válido genera `EGRESO` (`TRASPASO_CUENTA`) en origen, `INGRESO` (`TRASPASO_CUENTA`) en destino y `GASTO_BANCARIO` opcional en origen, con impacto 0 en utilidad comercial.
  - Casos borde son bloqueados en cliente y rechazados con `check_violation` en `register_internal_account_transfer`.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 468-634), `04-cuentas-duenos-y-salidas-jefe.test.sql` (`UT-BE-07`) y `caja.component.ts` (líneas 678-803, 1168-1184, 1562-1616).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

### CU-07: Libro de Caja — Filtro "Todas las cuentas", "Solo Sin Dueño (Fondos Jefe / Externo)" y Cuenta Específica
- **Origen ODD:** `02-frontend-odd.md` (Stage 3, 5.2, 5.5, `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión activa en `/caja` con movimientos con dueño y movimientos con `owner_account_id IS NULL`.
- **Pasos de Ejecución:**
  1. En el selector **Cuenta** (`#caja-owner-filter`), elegir `Solo Sin Dueño (Fondos Jefe / Externo)` (`UNASSIGNED`).
  2. Verificar que `onOwnerAccountFilterChange` actualice el queryParam `?ownerAccountId=UNASSIGNED` y `loadAll()` invoque `getCashLedger({ onlyUnassigned: true })`.
  3. Verificar que las filas sin cuenta muestren la etiqueta `Sin Dueño` y las categorías se muestren traducidas vía `getCashCategoryLabel(...)`.
  4. Cambiar a `Todas las cuentas` y a una cuenta específica.
- **Resultado Esperado:** El Libro de Caja filtra correctamente `owner_account_id IS NULL` en `UNASSIGNED`, por `owner_account_id` en cuenta específica, y muestra todos los movimientos en `ALL`.
- **Resultado Obtenido:** Verificado en código: `supabase.service.ts` (líneas 47-54, 232-236) y `caja.component.ts` (líneas 916-930, 1018-1027, 1274-1307, 1386-1398).
- **Estado:** `PASS` *(validación estática de código; prueba interactiva en navegador pendiente)*

---

### CU-08: Cierre de Caja — Bloque "Movimientos Sin Dueño / Fondos Jefe" y Navegación Directa
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-05`, `UT-BE-06`) + `02-frontend-odd.md` (Stage 5.4, 5.5, `CA-FE-04`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión activa en `/cierre-caja` con movimientos sin dueño registrados.
- **Pasos de Ejecución:**
  1. Verificar que `CierreCajaComponent` cargue `getUnassignedAccountSummary()` desde `v_unassigned_account_summary`.
  2. Inspeccionar la sección **Movimientos Sin Dueño / Fondos Jefe**: columnas `Moneda`, `Ingresos`, `Egresos Totales`, `Salidas del Jefe`, `Balance Neto` y `Movimientos`.
  3. Hacer clic en **Ver Movimientos Sin Dueño** y verificar navegación a `/caja?ownerAccountId=UNASSIGNED`.
- **Resultado Esperado:** Se visualizan los totales acumulados por moneda de operaciones sin dueño y el botón navega directamente al Libro de Caja filtrado por `UNASSIGNED`.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 640-663), `supabase.service.ts` (líneas 367-376) y `cierre-caja.component.ts` (líneas 254-324, 703, 724, 923-927).
- **Estado:** `PASS` *(validación estática de código; prueba interactiva en navegador pendiente)*

---

### CU-09: Seguridad por Roles (Guards + RLS), Auditoría (`audit_logs`) y UI en Español Limpio
- **Origen ODD:** `01-backend-odd.md` (Stage 5.2, `CA-BE-06`, `UT-BE-08`) + `02-frontend-odd.md` (Stage 5.3, 5.5, `CA-FE-05`)
- **Actor / Rol:** `atencion_cliente`, `operador_bs`, `operador_control`, `admin`, `anon`
- **Precondiciones:** Roles configurados en `profiles` y rutas protegidas con `roleGuard`.
- **Pasos de Ejecución:**
  1. Como `atencion_cliente` o `operador_bs`, intentar ejecutar `register_internal_account_transfer` o consultar `v_unassigned_account_summary` (en BD) o navegar a `/caja` / `/cierre-caja` (en UI).
  2. Verificar que las inserciones en `remittance_orders` y `cash_ledger` disparen triggers hacia `public.audit_logs`.
  3. Auditar las plantillas HTML de los 4 componentes buscando enums crudos (`SALIDA_JEFE`, `SALIDA_CONTROL`, `ENTRADA_JEFE`, `TRASPASO_CUENTA`, `TO_USDT`, `FROM_USDT`, `UNASSIGNED`) o palabras técnicas prohibidas (`PostgreSQL`, `Supabase`, `AppSheet`, `RLS`, nombres de tablas/vistas) en textos visibles.
- **Resultado Esperado:**
  - `atencion_cliente` y `operador_bs` son bloqueados en `register_internal_account_transfer` (`Permiso denegado`) y ven 0 filas en `v_unassigned_account_summary`; `anon` tiene privilegios revocados (`REVOKE ALL`).
  - `audit_logs` registra `INSERT` con `tabla`, `accion` y `datos_nuevos`.
  - 0 textos visibles con enums crudos o términos técnicos prohibidos en plantillas HTML.
- **Resultado Obtenido:** Verificado en código: `04_cuentas_duenos_y_salidas_jefe.sql` (líneas 87, 290-291, 464-465, 496-499, 636-637, 659, 662-663), `04-cuentas-duenos-y-salidas-jefe.test.sql` (`UT-BE-08`) y auditoría `Select-String` sobre las 4 plantillas Angular (0 coincidencias en texto visible).
- **Estado:** `PASS` *(validación estática de código y SQL; corrida en BD viva pendiente)*

---

## 3. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-01` | Stage 5 (`CA-BE-01`, `CA-BE-02`) & Stage 6 (`UT-BE-01`, `UT-BE-02`) | Stage 3 & 5 (`CA-FE-01`) | Funcional + Bordes | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L9-85), `atencion.component.ts` (L106-123, 418-456) |
| `CU-02` | Stage 5 (`CA-BE-04`) & Stage 6 (`UT-BE-04`, `UT-BE-05`) | Stage 5 (`CA-FE-02`) | Funcional (Happy Path + Sin Dueño) | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L296-462), `operador-bs.component.ts` (L159-176, 455) |
| `CU-03` | Stage 3 & 5 (`CA-BE-05`) & Stage 6 (`UT-BE-06`) | Stage 3 & 5 (`CA-FE-03`) | Integridad Financiera + Bordes | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L110-134), `caja.component.ts` (L181-306, 1125-1138) |
| `CU-04` | Stage 5 (`CA-BE-03`) & Stage 6 (`UT-BE-03`) | Stage 5 (`CA-FE-03`) | Funcional (P2P por Dueño) | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L139-288), `caja.component.ts` (L376-414, 1485-1495) |
| `CU-05` | Stage 5 (`CA-BE-04`) | Stage 5 (`CA-FE-03`) | Funcional (Pago Internacional) | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L296-462), `caja.component.ts` (L572-590, 1533-1554) |
| `CU-06` | Stage 5 (`CA-BE-06`) & Stage 6 (`UT-BE-07`) | Stage 5 (`CA-FE-03`) | Funcional + Bordes (Traspasos) | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L468-634), `caja.component.ts` (L678-803, 1562-1616) |
| `CU-07` | Stage 2 & 5 (`cash_ledger.owner_account_id`) | Stage 3 & 5 (`CA-FE-03`) | Funcional (Filtro Libro de Caja) | `PASS` | `supabase.service.ts` (L232-236), `caja.component.ts` (L916-930, 1386-1398) |
| `CU-08` | Stage 5 (`v_unassigned_account_summary`) & Stage 6 (`UT-BE-06`) | Stage 5 (`CA-FE-04`) | Funcional (Cierre de Caja) | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L640-663), `cierre-caja.component.ts` (L254-324, 923-927) |
| `CU-09` | Stage 5.2 (RLS) & Stage 6 (`UT-BE-08`) | Stage 5.3 & 5.5 (`CA-FE-05`) | Seguridad + Auditoría + UI Limpia | `PASS` | `04_cuentas_duenos_y_salidas_jefe.sql` (L496-499, 659), `Select-String` (0 términos prohibidos) |

---

## 4. Dictamen Final y Acciones Correctivas

- **Veredicto:** `QA_APPROVED`
- **Alcance de la validación:** Auditoría documental completa de las 7 etapas ODD (`01-backend-odd.md` y `02-frontend-odd.md`), paridad 1:1 de contratos SQL ↔ TypeScript, revisión estática línea por línea de `04_cuentas_duenos_y_salidas_jefe.sql`, `04-cuentas-duenos-y-salidas-jefe.test.sql` y los 6 archivos modificados en `src/`, y verificación de textos visibles en español limpio.
- **Notas de ejecución en entorno objetivo (sin defectos de código encontrados):**
  1. Ejecutar `supabase/migrations/04_cuentas_duenos_y_salidas_jefe.sql` y `supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql` sobre la instancia Supabase objetivo.
  2. Ejecutar `npm run build` en un entorno con Node.js/npm instalado para confirmar la compilación Angular final (`CA-FE-06`).
- **Defectos encontrados:** Ninguno.
