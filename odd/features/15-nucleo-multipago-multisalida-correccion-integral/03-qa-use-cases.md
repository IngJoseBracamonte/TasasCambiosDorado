# [QA Funcional & Casos de Uso] — Núcleo Contable Multipago, Multisalida y Corrección Integral

- **Feature Slug:** `15-nucleo-multipago-multisalida-correccion-integral`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Fecha:** `2026-12-21`
- **Dictamen Final:** `APPROVED` *(100% de las 7 etapas ODD documentadas, paridad 1:1 SQL ↔ TS verificada, UI limpia sin términos técnicos, seguridad RLS/guards alineada y `ng build` con `0` errores; ejecución en vivo de la suite SQL pendiente únicamente de autorización explícita del usuario para aplicar la migración).*

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí | Sí | Fronteras y archivos permitidos delimitados correctamente en ambos documentos. |
| Stage 2 (Explore) documentado | Sí | Sí | Inventario de drift previo (`USD-EFE`, `cutoffs`, `delete_cash_ledger_entry`, `origin_owner_account_id`) completo. |
| Stage 3 (Resolve Uncertainty) documentado | Sí | Sí | Decisiones de `✅`, sobregiro `CU-008`, `NUMERIC(24,8)/(24,10)`, inmutabilidad y UX documentadas. |
| Stage 4 (Classify) documentado | Sí | Sí | Riesgo `High` en ambos con estrategia de mitigación e idempotencia. |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí | Sí | Paridad 1:1 verificada entre `15_nucleo_multipago_multisalida_correccion_integral.sql`, `accounting.models.ts` y `supabase.service.ts`. |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Sí | Sí | `supabase/tests/15-nucleo-multipago-multisalida.test.sql` cubre `UT-BE-01`..`UT-BE-08` (`CU-001`..`CU-024`). |
| Stage 7 (Verify & Evidence) completo | Sí | Sí | `ng build` verificado (`0` errores, `3.990 s`). Suite SQL verificada estáticamente; ejecución viva en PostgreSQL pendiente de autorización. |

---

## 2. Verificaciones Obligatorias de Código, Paridad, Seguridad y UI Limpia

### 2.1 Paridad de Contratos 1:1 Backend ↔ Frontend
Se contrastaron manualmente las 13 RPCs transaccionales, las 7 tablas nuevas y las 5 vistas principales entre `supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql`, `src/app/models/accounting.models.ts` y `src/app/services/supabase.service.ts`:
- `create_client_operation` ↔ `SupabaseService.createClientOperation` (`supabase.service.ts:1121-1135`): **PARIDAD 1:1 OK**.
- `add_operation_payment` ↔ `SupabaseService.addOperationPayment` (`supabase.service.ts:1137-1151`): **PARIDAD 1:1 OK**.
- `confirm_operation_payment` ↔ `SupabaseService.confirmOperationPayment` (`supabase.service.ts:1153-1162`): **PARIDAD 1:1 OK**.
- `add_operation_disbursement` ↔ `SupabaseService.addOperationDisbursement` (`supabase.service.ts:1164-1181`): **PARIDAD 1:1 OK**.
- `allocate_payment_to_disbursement` ↔ `SupabaseService.allocatePaymentToDisbursement` (`supabase.service.ts:1183-1193`): **PARIDAD 1:1 OK**.
- `execute_disbursement` ↔ `SupabaseService.executeDisbursement` (`supabase.service.ts:1195-1216`): **PARIDAD 1:1 OK**.
- `register_operating_outflow` ↔ `SupabaseService.registerOperatingOutflow` (`supabase.service.ts:1218-1234`): **PARIDAD 1:1 OK**.
- `correct_cash_ledger_entry_integral` ↔ `SupabaseService.correctCashLedgerEntryIntegral` (`supabase.service.ts:1236-1253`): **PARIDAD 1:1 OK**.
- `reverse_cash_ledger_entry_integral` ↔ `SupabaseService.reverseCashLedgerEntryIntegral` (`supabase.service.ts:1255-1264`): **PARIDAD 1:1 OK**.
- `correct_operation_payment_integral` ↔ `SupabaseService.correctOperationPaymentIntegral` (`supabase.service.ts:1266-1280`): **PARIDAD 1:1 OK**.
- `correct_operation_disbursement_integral` ↔ `SupabaseService.correctOperationDisbursementIntegral` (`supabase.service.ts:1282-1294`): **PARIDAD 1:1 OK**.
- `correct_disbursement_execution_integral` ↔ `SupabaseService.correctDisbursementExecutionIntegral` (`supabase.service.ts:1296-1312`): **PARIDAD 1:1 OK**.
- `correct_owner_account_opening_balance` ↔ `SupabaseService.correctOwnerAccountOpeningBalance` (`supabase.service.ts:1314-1324`): **PARIDAD 1:1 OK**.
- Vistas (`v_payment_balances`, `v_disbursement_queue`, `v_operation_profitability`, `v_order_profitability`, `v_daily_net_profit`, `v_audit_logs_humanized`): todas las columnas seleccionadas en `SupabaseService` coinciden exactamente con la definición SQL.

### 2.2 Verificación de `any`, Seguridad `/rentabilidad` y UI Limpia
1. **Ausencia de `any` en código nuevo:**
   - `src/app/models/accounting.models.ts`: **0 ocurrencias** de `any`.
   - `src/app/services/supabase.service.ts`: **0 ocurrencias** en los métodos de Migración 15 (líneas 993–1325). Solo persisten 3 usos legacy preexistentes en líneas 776, 859 y 870.
2. **Restricción de `/rentabilidad` a `['admin', 'operador_control']`:**
   - `src/app/app.routes.ts:47-50`: `canActivate: [roleGuard(['admin', 'operador_control'])]` — **PASS**.
   - `src/app/app.component.ts:20-23`: `NAV_ITEMS` restringe `/rentabilidad` a `['admin', 'operador_control']` — **PASS**.
   - `supabase/migrations/15_nucleo_multipago_multisalida_correccion_integral.sql:2480-2652`: `v_operation_profitability`, `v_order_profitability` y `v_daily_net_profit` tienen `WITH (security_invoker = true)` y `WHERE public.current_user_role() IN ('admin', 'operador_control')` — **PASS**.
3. **UI Limpia (Cero términos técnicos al usuario final) — RE-VERIFICADO `PASS`:**
   - Se corrigió `BUG-01` en `src/app/pages/caja/caja.component.ts:899` (`"La vista previa es referencial; el servidor calcula y valida el resultado oficial."`) y `src/app/pages/rentabilidad/rentabilidad.component.ts:71` (`"Los cálculos oficiales son generados por el servidor y cada cambio exige motivo."`).
   - Se corrigió `BUG-02` en `src/app/pages/rentabilidad/rentabilidad.component.ts:75` usando `{{ currentRoleLabel() }}` (`getRoleLabel()`) en lugar del slug crudo.
   - Búsqueda case-insensitive (`postgresql|postgres|rls`) sobre `src/app/pages/**/*.ts`: **0 coincidencias**.
   - Recompilación `npm.cmd run build`: `Exit code: 0` (`3.985 s`, `0` errores).

---

## 3. Matriz Matemática y Funcional (`CU-001` .. `CU-024`)

> **Alcance de verificación:**
> - **Verificado en esta fase (Estático / Compilación / Inspección SQL & TS):** Revisión línea a línea de `15_nucleo_multipago_multisalida_correccion_integral.sql`, `15-nucleo-multipago-multisalida.test.sql`, `accounting.models.ts`, `supabase.service.ts`, `app.routes.ts`, `app.component.ts`, páginas Angular y ejecución de `npm.cmd run build` (`Exit code: 0`, `3.990 s`).
> - **Pendiente de ejecución en vivo (Post-aprobación de migración):** La corrida transaccional `BEGIN; ... <migración 15> ... <test 15> ... ROLLBACK;` contra PostgreSQL remoto requiere autorización explícita del usuario al Orquestador (`supabase_mcp:execute_sql`).

| ID | Descripción | Valores de Entrada | Fórmula | Resultado Esperado | Resultado Verificado en Código / Test | Diferencia | Estado |
| :--- | :--- | :--- | :--- | :--- | :--- | :---: | :---: |
| `CU-001` | Multipago (`COP` + `USD-USA`) -> 1 salida `VES` | `390,000 COP` (`3900`), `100 USD-USA` (`1.0`), salida `180,000 VES` | `390,000/3,900 + 100/1 = 200.00000000 USDT` | Operación con 2 pagos, 1 salida, 2 asignaciones `ACTIVE` | `UT-BE-01` (`test.sql:95-122`), `create_client_operation`, `atencion.component.ts` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-002` | 1 pago -> multisalida (`COP` + `USD-PER`) | `200 USD-USA` (`1.0`), salidas `100,000 COP` y `100 USD-PER` | `200 / 1 = 200.00000000 USDT` | 1 pago vinculado a 2 `operation_disbursements` | `UT-BE-02` (`test.sql:148-166`), `create_client_operation` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-003` | Ejecución directa `USDT -> COP` sin egreso ficticio | Salida `100,000 COP` pagada con `25.64102564 USDT` | `100,000 / 25.64102564 = 3900.0000000000` | Debita `USDT` en `cash_ledger`, `0` filas en `COP` | `UT-BE-02` (`test.sql:168-182`), `execute_disbursement` (`sql:1545-1595`) | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-004` | Ejecución parcial de salida `VES` | Salida `180,000 VES`, abono `50,000 VES` | `180,000 - 50,000 = 130,000 VES` | `status = 'PARTIAL'`, `pending_amount_dest = 130,000` | `test.sql:141-145`, `fn_recompute_disbursement_and_operation_status` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-005` | Asignación M:N entre pagos y salidas | `p_payment_id`, `p_disbursement_id`, `p_allocated_amount` | `ROUND(monto / accounting_usdt_rate, 8)` | Registro `ACTIVE` en `payment_allocations` | `allocate_payment_to_disbursement` (`sql:1340-1404`) | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-006` | Bloqueo de sobre-asignación de pago | Pago con `available = 0`, solicitar `1` | `1 > 0` (`check_violation`) | Excepción de sobre-asignación bloqueada | `UT-BE-03` (`test.sql:187-195`), `sql:1384-1389` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-007` | Corrección integral de pago (`390k -> 400k COP`) | `390,000` -> `400,000 COP` | `390k (REVERSED) - 390k (REVERSAL) + 400k (ACTIVE) = 400,000` | Pago y asiento reversados + nuevo `ACTIVE` + `financial_revisions` | `UT-BE-05` (`test.sql:237-239`), `correct_operation_payment_integral` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-008` | Política de sobregiro por rol | `operador_bs` intenta egreso `9,999,999 VES` con `allow_overdraft = true` | `saldo - egreso < 0` | Rechaza a `operador_bs`; permite con motivo solo `admin`/`operador_control` | `UT-BE-04` (`test.sql:198-218`), `sql:1527-1541, 1687-1694` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-009` | Corrección integral de ejecución | `25.64102564` -> `25.00000000 USDT` | Reversa ejecución + re-ejecuta `25.00000000 USDT` | Nueva ejecución `ACTIVE` + `financial_revisions` | `UT-BE-05` (`test.sql:240-244`), `correct_disbursement_execution_integral` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-010` | Corrección de tasa contable en pago | `400,000 COP`, tasa `3900` -> `4000` | `400,000 / 4,000 = 100.00000000 USDT` | `usdt_equivalent` recalculado a `100.00000000` | `UT-BE-05` (`test.sql:237-239`), `correct_operation_payment_integral` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-011` | Salida operativa `Operador Bs` + corrección | Apertura `100k`, exec `50k`, salida `10k -> 15k` (`Gleidy`) | `100,000 - 50,000 - 15,000 = 35,000.00000000` | Balance exacto `35,000.00000000 VES` | `UT-BE-04` (`test.sql:212-232`), `register_operating_outflow` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-012` | Bloqueo físico de `DELETE` en `cash_ledger` | `DELETE FROM cash_ledger` como `admin` | Trigger `BEFORE DELETE` | Excepción bloqueando borrado físico | `UT-BE-06` (`test.sql:247-257`), `fn_block_cash_ledger_physical_delete` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-013` | Corrección formal de `opening_balance` | `100,000` -> `120,000 VES` con motivo | `120,000 - 100,000 = +20,000.00000000` | Bloquea `UPDATE` directo; registra `owner_account_opening_history` | `UT-BE-06` (`test.sql:260-270`), `correct_owner_account_opening_balance` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-014` | Congelamiento de tasa al nacer en `cash_ledger` | Movimiento en moneda `VES` | `frozen_usdt_amount = ROUND(amount / frozen_usdt_rate, 8)` | Tasa y monto USDT congelados en la fila | `UT-BE-07` (`test.sql:281-294`), `fn_cash_ledger_freeze_rate` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-015` | Precisión `NUMERIC(24,8)/(24,10)` sin truncamiento | `100,000 / 3,900` y montos `>= 100,000,000` | `25.64102564` (8 decimales) | Sin overflow ni truncamiento a 4 decimales | `UT-BE-02` (`test.sql:169-175`), DDL `NUMERIC(24,8)`/`(24,10)` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-016` | Inmutabilidad histórica ante cambio de `daily_rates` | Cambiar tasa `VES` `1080 -> 1500` | `v_rate_before = v_rate_after`, `v_profit_before = v_profit_after` | Históricos intactos (`0` variación) | `UT-BE-07` (`test.sql:283-294`) | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-017` | Corte cerrado guarda `snapshot_operating_expenses_usdt` | `close_cutoff(v_cutoff_id)` | `net = gross - bank_fees - operating_expenses` | `snapshot_operating_expenses_usdt NOT NULL` y visible en `/cortes` | `UT-BE-07` (`test.sql:297-306`), `close_cutoff` (`sql:2288-2369`) | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-018` | Bloqueo de cambio de moneda en `owner_accounts` | `UPDATE owner_accounts SET account_code = 'COP'` | Trigger `BEFORE UPDATE` | Excepción bloqueando cambio de `account_code` | `UT-BE-06` (`test.sql:271-278`), `fn_protect_owner_accounts_mutation` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-019` | Idempotencia (`idempotency_key`) | Replay con `'idem-cu001'` | `UNIQUE` + lookup previo | Retorna `idempotent_replay: true` sin duplicar | `UT-BE-08` (`test.sql:309-321`), `generateIdempotencyKey()` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-020` | Locks canónicos (`FOR UPDATE`) sin race condition | `allocate_payment_to_disbursement` y balance | Orden `payment_id -> disbursement_id` | Serialización segura de concurrencia | `sql:751-785, 1368-1376` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-021` | Seguridad `/rentabilidad` y RLS por rol | Roles `atencion_cliente` y `operador_bs` | `roleGuard(['admin','operador_control'])` + `security_invoker` | `0` filas SQL, ruta bloqueada y UI limpia sin términos técnicos | `UT-BE-08` (`test.sql:324-336`), `app.routes.ts:47-50`, `app.component.ts:20-23`, `rentabilidad.component.ts:71,75` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-022` | Backfill idempotente de órdenes legacy | `backfill_legacy_operations_v15()` | `ON CONFLICT (legacy_order_id) DO NOTHING` | Migra órdenes históricas sin duplicar | `UT-BE-08` (`test.sql:339-348`), `sql:2808-2970` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-023` | Confirmación bancaria `✅` obligatoria | Pago `PENDING_VERIFICATION` -> `confirm_operation_payment` -> `execute_disbursement` | Bloquea si `verification_status = 'PENDING_VERIFICATION'` | Bloquea sin `✅`; permite tras confirmación `✅` | `UT-BE-01` (`test.sql:125-145`), `caja.component.ts`, `operador-bs.component.ts` | `0` | `PASS` *(estático; corrida viva pendiente)* |
| `CU-024` | Auditoría humanizada (`financial_revisions`) | Correcciones + `v_audit_logs_humanized` | Trigger `trg_audit_*` + `summary_humanized` | Registros en `financial_revisions` y `v_audit_logs_humanized` | `UT-BE-08` (`test.sql:343-348`), `audit.component.ts` | `0` | `PASS` *(estático; corrida viva pendiente)* |

---

## 4. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-001`..`CU-006` | Stage 5 & 6 (`UT-BE-01`..`03`) | Stage 5 (`CA-FE-03`, `CA-FE-05`) | Multipago, Multisalida, M:N y `USDT -> Moneda` | `PASS` *(estático)* | `supabase.service.ts:1121-1216`, `15-nucleo-multipago-multisalida.test.sql:95-195` |
| `CU-007`..`CU-013`, `CU-018` | Stage 5 & 6 (`UT-BE-04`..`06`) | Stage 5 (`CA-FE-04`..`06`) | Corrección Integral, Sobregiro e Inmutabilidad | `PASS` *(estático)* | `supabase.service.ts:1218-1324`, `15-nucleo-multipago-multisalida.test.sql:198-278` |
| `CU-014`..`CU-017`, `CU-019`..`CU-020`, `CU-022`..`CU-024` | Stage 3, 5 & 6 (`UT-BE-07`..`08`) | Stage 5 (`CA-FE-01`, `04`, `06`, `07`) | Precisión, Congelamiento, Idempotencia y Auditoría | `PASS` *(estático)* | `npm.cmd run build` (`Exit code: 0`, `3.990 s`), `test.sql:281-348` |
| `CU-021` + UI Limpia (`CA-FE-01`) | Stage 5.2 (`CA-BE-05`, `UT-BE-08`) | Stage 3 & 5.5 (`CA-FE-01`, `CA-FE-02`) | Seguridad, RLS y UI Limpia | `PASS` *(estático)* | `app.routes.ts:47-50`, `app.component.ts:20-23`, `caja.component.ts:899`, `rentabilidad.component.ts:71,75` |

---

## 5. Dictamen Final y Acciones Correctivas

- **Veredicto:** **`APPROVED`**
- **Observaciones resueltas en re-validación:**
  - `BUG-01` (Frontend): Eliminada toda mención de `PostgreSQL` en `caja.component.ts:899` y `rentabilidad.component.ts:71` (`0` coincidencias en `src/app/pages/**/*.ts`).
  - `BUG-02` (Frontend): Reemplazado `currentProfile()?.role` por `currentRoleLabel()` en `rentabilidad.component.ts:75`.
  - Compilación `npm.cmd run build` re-ejecutada con `Exit code: 0` (`3.985 s`).
- **Pendiente de ejecución en vivo (post-aprobación del usuario):**
  - La corrida transaccional `BEGIN; ... <migración 15> ... <test 15> ... ROLLBACK;` en PostgreSQL remoto queda lista para ejecutarse cuando el usuario autorice aplicar la migración.
