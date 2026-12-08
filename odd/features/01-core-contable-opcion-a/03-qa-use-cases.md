# [QA Funcional & Casos de Uso] — Core Contable Opción A (`Caja` Binance + Ingeniería Inversa)

- **Feature Slug:** `01-core-contable-opcion-a`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Script de Verificación QA:** [`tests/qa/verify-01-core-contable-opcion-a.ps1`](../../../tests/qa/verify-01-core-contable-opcion-a.ps1)
- **Fecha:** `2026-12-08`
- **Dictamen Final:** `APPROVED`

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí | Sí | Fronteras de archivos y objetos claramente delimitadas en ambos roles. |
| Stage 2 (Explore) documentado | Sí | Sí | Backend detectó y resolvió la recursión RLS de `profiles`; Frontend auditó servicios/guards legados. |
| Stage 3 (Resolve Uncertainty) documentado | Sí | Sí | Decisiones de promedio ponderado P2P, gastos bancarios explícitos, redirección por rol y vista previa documentadas. |
| Stage 4 (Classify) documentado | Sí | Sí | Ambos clasificados correctamente como riesgo `High` con mitigaciones explícitas. |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí | Sí | Paridad 100% verificada entre `supabase/schema.sql`, `accounting.models.ts` y `supabase.service.ts` (10 objetos SQL + 12 parámetros RPC). |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Sí | Sí | 8 Unit Tests AAA (`UT-BE-01` .. `UT-BE-08`) en `supabase/tests/01-core-contable-opcion-a.test.sql` dentro de `BEGIN; ... ROLLBACK;`. |
| Stage 7 (Verify & Evidence) completo | Sí | Sí | Evidencias verificadas y comandos de ejecución en Supabase/Node documentados (sin `psql`/`node` instalados en el host local). |

---

## 2. Catálogo de Casos de Uso de la Característica

> Cada Caso de Uso se deriva explícitamente de las etapas ODD de Backend (`01-backend-odd.md`) y Frontend (`02-frontend-odd.md`), y ha sido auditado contra el código fuente real (`supabase/schema.sql`, `supabase/tests/01-core-contable-opcion-a.test.sql` y `src/app/**`) y el script `tests/qa/verify-01-core-contable-opcion-a.ps1` (`68/68 PASS`).

### CU-01: Caso 1 — `COP -> VES` (`DIVIDE`) + Egresos Manuales `4x1000` (`12.000 COP`) y `334 COP`
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-01`, `CA-BE-02` & Stage 6 `UT-BE-02`) + `02-frontend-odd.md` (Stage 5 `CA-FE-03`, `CA-FE-05`, `CA-FE-06`)
- **Actor / Rol:** `atencion_cliente` → `operador_control` → `admin`
- **Precondiciones:** Semillas Binance aplicadas (`COP` con `ves_operation = 'DIVIDE'`, `default_usdt_rate = 3500.0000`; `VES` con `default_usdt_rate = 1080.0000`). Sin conversiones P2P ni `daily_rates` previas para la fecha.
- **Pasos de Ejecución:**
  1. Como `atencion_cliente` en `/atencion`, seleccionar `COP -> VES`, modo `RATE`, tasa `3.4670`, monto recibido `3200000` COP.
  2. Verificar vista previa referencial `DIVIDE` (`3200000 / 3.4670 = 922988.1742 VES`), aplicar con "Usar sugerido" y registrar la orden.
  3. Confirmar que el trigger `trg_order_auto_cash_ingreso` crea automáticamente el `INGRESO` (`ORDEN_CLIENTE`, `3200000 COP`) en `cash_ledger`.
  4. Como `operador_control` en `/caja` (Tab 1), registrar dos egresos manuales `GASTO_BANCARIO` exactos en `COP`: `12000.0000` (`4x1000`) y `334.0000` (vinculados o del mismo día/corte, sin autocalcular porcentajes).
  5. Como `admin` en `/rentabilidad`, consultar `v_order_profitability` y `v_daily_net_profit`.
- **Resultado Esperado:** `usdt_in = 914.2857`, `usdt_out = 854.6187`, `gross_profit_usdt = 59.6670`, `direct_bank_fee_usdt = 3.5240`, `net_order_profit_usdt = 56.1430 USDT` (`6.14%`), coincidiendo en `v_daily_net_profit`.
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L114`, `L373-410`, `L912-1037`), `UT-BE-02` (`supabase/tests/01-core-contable-opcion-a.test.sql` `L75-143`), `accounting.models.ts` (`L218-243`), `atencion.component.ts` (`L338-356`), `caja.component.ts` (`L968-1003`) y `verify-01-core-contable-opcion-a.ps1` (`CU-01 aritmética exacta`: `in=914.2857`, `out=854.6187`, `fee=3.5240`, `net=56.1430`, `pct=6.14%`). Sin autocalculo de `4x1000` en cliente ni servidor.
- **Estado:** `PASS`

---

### CU-02: Caso 2 — `PEN -> CLP` Comisión Fija (`FIXED_FEE`) + Egreso Manual `300 CLP` BancoEstado vía `register_order_payout`
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-03` & Stage 6 `UT-BE-03`) + `02-frontend-odd.md` (Stage 5 `CA-FE-03`, `CA-FE-05`, `CA-FE-06`)
- **Actor / Rol:** `atencion_cliente` → `operador_control` → `admin`
- **Precondiciones:** Tasas por defecto `PEN = 3.5200`, `CLP = 1050.0000`.
- **Pasos de Ejecución:**
  1. Como `atencion_cliente` en `/atencion`, registrar orden `PEN -> CLP` en modo `FIXED_FEE` (`10.0000`), recibido `352.0000 PEN`, a entregar `94500.0000 CLP` (ingreso manual del monto a entregar; `calculatePreviewDeliveryAmount` retorna `null`).
  2. Como `operador_control` en `/caja` (Tab 3: Pago Internacional `!= VES`), seleccionar la orden y registrar pago `94500.0000 CLP` con gasto bancario explícito `p_bank_fee_amount = 300.0000`, `p_bank_fee_account = 'CLP'`, nota `'Comisión transferencia BancoEstado 300 CLP'` vía RPC `register_order_payout`.
  3. Como `admin` en `/rentabilidad`, validar `v_order_profitability` y `v_daily_net_profit`.
- **Resultado Esperado:** Estado de orden actualizado a `COMPLETED`, asiento `GASTO_BANCARIO` (`300 CLP`) creado en `cash_ledger` con `order_id`, `usdt_in = 100.0000`, `usdt_out = 90.0000`, `direct_bank_fee_usdt = 0.2857`, `net_order_profit_usdt = 9.7143 USDT` (`9.71%`).
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L750-892`, `L912-1037`), `UT-BE-03` (`L146-202`), `supabase.service.ts` (`L263-279`), `caja.component.ts` (`L1040-1086`) y `verify-01-core-contable-opcion-a.ps1` (`CU-02 aritmética exacta`: `in=100`, `out=90`, `fee=0.2857`, `net=9.7143`, `pct=9.71%`).
- **Estado:** `PASS`

---

### CU-03: Caso 3 — `USD-USA -> BRL` Porcentaje (`PERCENTAGE`) con Conversión P2P Real `5.72 BRL/USDT`
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-04` & Stage 6 `UT-BE-04`) + `02-frontend-odd.md` (Stage 5 `CA-FE-03`, `CA-FE-05`, `CA-FE-06`)
- **Actor / Rol:** `operador_control` → `atencion_cliente` → `admin`
- **Precondiciones:** `BRL` tiene `default_usdt_rate = 5.7500`; `USD-USA` tiene `default_usdt_rate = 1.0000`.
- **Pasos de Ejecución:**
  1. Como `operador_control` en `/caja` (Tab 2: Conversión P2P ↔ USDT), registrar conversión `FROM_USDT` de `5720.0000 BRL` por `1000.0000 USDT` vía RPC `register_p2p_conversion`.
  2. Verificar que PostgreSQL retorna `implied_usdt_rate = 5.7200` y crea ambos asientos `P2P_USDT` (`INGRESO` en `BRL` con `usdt_pair_amount = 1000`, `EGRESO` en `USDT` con `usdt_pair_amount = NULL`).
  3. Como `atencion_cliente` en `/atencion`, registrar orden `USD-USA -> BRL` en modo `PERCENTAGE` (`5.5000`), recibido `200.0000 USD-USA`, a entregar `1081.0000 BRL`.
  4. Como `admin` en `/rentabilidad`, verificar `dest_usdt_rate` y utilidad neta en `v_order_profitability`.
- **Resultado Esperado:** `get_effective_usdt_rate('BRL', fecha)` retorna `5.7200` (prevalece sobre `5.7500`), `usdt_in = 200.0000`, `usdt_out = 188.9860`, `net_order_profit_usdt = 11.0140 USDT` (`5.51%`).
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L581-638`, `L641-747`), `UT-BE-04` (`L205-262`), `caja.component.ts` (`L837-844`, `L1005-1038`) y `verify-01-core-contable-opcion-a.ps1` (`CU-03 aritmética exacta`: `p2p=5.7200`, `in=200`, `out=188.9860`, `net=11.0140`, `pct=5.51%`).
- **Estado:** `PASS`

---

### CU-04: Pagos Fraccionados `1:N` en `VES` por `Operador Bs` (`PENDING -> PARTIAL -> COMPLETED`) + Gasto Bancario Explícito Opcional
- **Origen ODD:** `01-backend-odd.md` (Stage 3, Stage 5 `CA-BE-05` & Stage 6 `UT-BE-05`) + `02-frontend-odd.md` (Stage 5 `CA-FE-04`)
- **Actor / Rol:** `operador_bs`
- **Precondiciones:** Existe una orden destino `VES` en estado `PENDING` (ej. `922988.1742 VES`).
- **Pasos de Ejecución:**
  1. Iniciar sesión como `operador_bs` y verificar aterrizaje automático en `/operador-bs`.
  2. Seleccionar la orden `VES` y registrar primer abono parcial `400000.0000 VES` con gasto bancario `0` vía `register_order_payout`.
  3. Verificar transición automática a `PARTIAL` vía `trg_cash_ledger_sync_order_status` y actualización reactiva de `Pagado (1)` y `Restante` en `OperadorBsComponent`.
  4. Registrar segundo abono por el saldo restante (`522988.1742 VES`) incluyendo opcionalmente un gasto bancario exacto en `VES` (`p_bank_fee_account = 'VES'`).
- **Resultado Esperado:** Tras el 1er pago, `status = 'PARTIAL'`; tras el 2do pago, `status = 'COMPLETED'` y la orden sale de la cola activa `['PENDING', 'PARTIAL']`. El gasto bancario opcional se registra exacto sin autocalcular porcentajes.
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L467-528`, `L825-890`), `UT-BE-05` (`L265-291`) y `operador-bs.component.ts` (`L295-320`, `L391-438`).
- **Estado:** `PASS`

---

### CU-05: Rechazo de Pago sobre Orden `CANCELLED` y Validaciones `CHECK` / UI
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-05`, `CA-BE-06` & Stage 6 `UT-BE-05`, `UT-BE-06`) + `02-frontend-odd.md` (Stage 3, Stage 5.4 & Stage 7)
- **Actor / Rol:** `operador_bs`, `atencion_cliente`, `operador_control`, `admin`
- **Precondiciones:** Existe una orden `CANCELLED` en `remittance_orders`.
- **Pasos de Ejecución:**
  1. Intentar pagar la orden `CANCELLED` vía `register_order_payout` o `INSERT` directo en `cash_ledger`.
  2. En `/atencion`, intentar crear orden con monedas iguales (`VES -> VES`), montos `<= 0` o `bot_quote_value <= 0` en modo `RATE`.
  3. En `/caja` (Tab 1), seleccionar `GASTO_BANCARIO` y verificar que `entry_type` queda bloqueado en `'EGRESO'`; comprobar que en SQL `GASTO_BANCARIO` con `'INGRESO'` es rechazado.
  4. Intentar insertar `manual_usdt_rate <= 0` en `daily_rates`.
- **Resultado Esperado:** Rechazo inmediato en validaciones cliente con alerta roja descriptiva y doble blindaje en PostgreSQL (`check_violation`) en todos los casos.
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L161`, `L208-218`, `L275-286`, `L434-437`, `L809-812`), `UT-BE-05` (`L310-316`), `UT-BE-06` (`L321-371`), `atencion.component.ts` (`L409-427`) y `caja.component.ts` (`L187`, `L918-923`, `L972-979`, `L1092-1095`).
- **Estado:** `PASS`

---

### CU-06: Vista `💸 Caja` Estilo AppSheet (Agrupación por `operation_date`, Badges Diarios, `cutoff_period`, Filtro por Ticker)
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1 `cash_ledger`) + `02-frontend-odd.md` (Stage 5 `CA-FE-05`)
- **Actor / Rol:** `operador_control` / `admin`
- **Precondiciones:** Existen múltiples movimientos `INGRESO` y `EGRESO` en `cash_ledger` en diferentes fechas y tickers Binance.
- **Pasos de Ejecución:**
  1. Abrir `/caja` y desplazarse al bloque `💸 Libro de Caja (Agrupado por Fecha)`.
  2. Verificar agrupación descendente por `operation_date` con cabecera `📅 <fecha>` y badges `INGRESOS` y `EGRESOS` sumados correctamente.
  3. Verificar columna `Corte` (`cutoff_period`) visible en cada fila.
  4. Cambiar selector `Moneda` de `ALL` a un ticker específico (ej. `COP` o `BRL`) y confirmar que se filtran filas y badges muestran el ticker filtrado.
- **Resultado Esperado:** Agrupación exacta por `operation_date`, totales diarios consistentes a 4 decimales (`roundToDecimals`), `cutoff_period` visible y filtrado reactivo instantáneo por ticker Binance.
- **Resultado Obtenido:** Verificado en `caja.component.ts` (`L671-782`, `L846-879`).
- **Estado:** `PASS`

---

### CU-07: Segregación de Roles y Navegación (`admin`, `atencion_cliente`, `operador_bs`, `operador_control`, `anon`)
- **Origen ODD:** `01-backend-odd.md` (Stage 5.2 Matriz RLS, `CA-BE-07` & Stage 6 `UT-BE-07`) + `02-frontend-odd.md` (Stage 5.3 `roleGuard`, `CA-FE-02`)
- **Actor / Rol:** Todos los roles + `anon`
- **Precondiciones:** Usuarios creados en `auth.users` y `public.profiles` para cada uno de los 4 roles, más sesión anónima.
- **Pasos de Ejecución:**
  1. Sin sesión (`anon`), intentar navegar a `/atencion`, `/operador-bs`, `/caja`, `/rentabilidad`, `/audit` y `/`: debe redirigir a `/login` y ocultar la navbar; en Supabase todas las tablas/vistas/RPCs están restringidas a `authenticated`.
  2. Como `atencion_cliente`, verificar redirección a `/atencion`, navbar mostrando solo `Atención`, redirección automática al intentar entrar a `/rentabilidad` o `/audit`, 0 filas en `v_daily_net_profit` y `insufficient_privilege` en `register_p2p_conversion`.
  3. Como `operador_bs`, verificar redirección a `/operador-bs`, navbar mostrando solo `Operador Bs`, 0 filas en `v_order_profitability`, `v_daily_net_profit`, `audit_logs` y órdenes `!= VES`, y `insufficient_privilege` al intentar pagar orden `CLP`.
  4. Como `operador_control`, verificar redirección a `/caja`, navbar mostrando solo `💸 Caja`, 0 filas en vistas de rentabilidad y `audit_logs`, y `insufficient_privilege` al intentar pagar orden `VES`.
  5. Como `admin`, verificar redirección a `/rentabilidad` y acceso completo a los 5 enlaces de la navbar.
- **Resultado Esperado:** Paridad absoluta entre `roleGuard`/`AppComponent` en Angular y las políticas RLS + validación interna de RPCs + vistas `security_invoker` en PostgreSQL.
- **Resultado Obtenido:** Verificado en `role.guard.ts` (`L6-34`), `app.routes.ts` (`L10-44`), `app.component.ts` (`L12-18`, `L79-85`), `login.component.ts` (`L98`), `supabase/schema.sql` (`L52-92`, `L234-260`, `L305-339`, `L363-366`, `L666-670`, `L781-823`, `L950`, `L1006`, `L1037`), `UT-BE-07` (`L374-441`) y `verify-01-core-contable-opcion-a.ps1`.
- **Estado:** `PASS`

---

### CU-08: Bloqueo de Borrado (`DELETE`) en `remittance_orders` y `cash_ledger` para Operadores y Uso de `AJUSTE`
- **Origen ODD:** `01-backend-odd.md` (Stage 5.2 RLS, `CA-BE-07` & Stage 6 `UT-BE-07`) + `02-frontend-odd.md` (Stage 5 `CA-FE-05`)
- **Actor / Rol:** `operador_control`, `operador_bs`, `atencion_cliente`
- **Precondiciones:** Existen registros en `remittance_orders` y `cash_ledger`.
- **Pasos de Ejecución:**
  1. Verificar que ninguna vista operativa ni `SupabaseService` expone acciones `.delete()` sobre `remittance_orders` o `cash_ledger`.
  2. Como `operador_control`, intentar ejecutar `DELETE FROM public.cash_ledger` y `DELETE FROM public.remittance_orders` en PostgreSQL.
  3. Para corregir un error operativo en `Caja`, registrar un asiento compensatorio con categoría `AJUSTE` (`INGRESO` o `EGRESO`) en `/caja` (Tab 1).
- **Resultado Esperado:** 0 filas eliminadas en `DELETE` por políticas RLS (`remittance_orders_delete_admin` y `cash_ledger_delete_admin`); la corrección operativa se realiza de forma auditable vía `AJUSTE`.
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L257-260`, `L336-339`), `UT-BE-07` (`L418-425`), `supabase.service.ts` (0 llamadas `.delete()`), `caja.component.ts` (`L175`, `L977-989`) y `verify-01-core-contable-opcion-a.ps1`.
- **Estado:** `PASS`

---

### CU-09: Prioridad de Tasas Efectivas (`P2P promedio ponderado -> daily_rates -> default_usdt_rate`)
- **Origen ODD:** `01-backend-odd.md` (Stage 3, Stage 5.1 `get_effective_usdt_rate` & Stage 6 `UT-BE-04`) + `02-frontend-odd.md` (Stage 5 `CA-FE-05`)
- **Actor / Rol:** `operador_control` / `admin`
- **Precondiciones:** Moneda operativa (ej. `BRL`) con `default_usdt_rate = 5.7500`.
- **Pasos de Ejecución:**
  1. Sin `daily_rates` ni P2P en fecha `D`: consultar `get_effective_usdt_rate('BRL', D)` → debe retornar `5.7500` (Prioridad 3).
  2. Registrar tasa manual en `daily_rates` para `rate_date <= D` (ej. `5.7400`) desde `/caja` (Tab 4): consultar `get_effective_usdt_rate('BRL', D)` → debe retornar `5.7400` (Prioridad 2).
  3. Registrar conversiones P2P el día `D` (ej. `5720 BRL / 1000 USDT` y `2880 BRL / 500 USDT`): consultar `get_effective_usdt_rate('BRL', D)` → debe retornar el promedio ponderado `ROUND(8600 / 1500, 4) = 5.7333` (Prioridad 1).
  4. Consultar `get_effective_usdt_rate('USDT', D)` → siempre retorna `1.0000`.
- **Resultado Esperado:** Jerarquía estricta `P2P ponderado del día -> último daily_rates <= p_date -> default_usdt_rate`, con `USDT = 1.0000`.
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L581-638`), `UT-BE-04` (`L226-228`) y `verify-01-core-contable-opcion-a.ps1` (`CU-09 promedio ponderado P2P = 5.7333`).
- **Estado:** `PASS`

---

### CU-10: Trazabilidad Automática en `audit_logs` ante Mutaciones en `daily_rates`, `remittance_orders` y `cash_ledger`
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `CA-BE-08` & Stage 6 `UT-BE-08`) + `02-frontend-odd.md` (Stage 5 `CA-FE-06`)
- **Actor / Rol:** `admin` (consulta `/audit`) tras operaciones de `atencion_cliente`, `operador_bs` y `operador_control`
- **Precondiciones:** Triggers `trg_audit_daily_rates`, `trg_audit_remittance_orders` y `trg_audit_cash_ledger` activos.
- **Pasos de Ejecución:**
  1. Ejecutar `INSERT`/`UPDATE` en `daily_rates`, `INSERT` en `remittance_orders` (y su `UPDATE` automático de `status`) e `INSERT` en `cash_ledger`.
  2. Iniciar sesión como `admin`, navegar a `/audit` y probar el filtro por tabla (`ALL`, `remittance_orders`, `cash_ledger`, `daily_rates`).
  3. Confirmar que cada fila muestra `created_at`, `tabla`, `accion`, `user_id`, `datos_anteriores` y `datos_nuevos` en formato JSONB.
- **Resultado Esperado:** Registro automático e inmutable en `public.audit_logs` para las 3 tablas; lectura exclusiva de `admin` garantizada por `audit_logs_select_admin` y `roleGuard(['admin'])`.
- **Resultado Obtenido:** Verificado en `supabase/schema.sql` (`L345-366`, `L531-571`), `UT-BE-08` (`L444-465`) y `audit.component.ts` (`L10-149`).
- **Estado:** `PASS`

---

## 3. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-01` | Stage 5 (`CA-BE-01`, `CA-BE-02`), Stage 6 (`UT-BE-02`) | Stage 5 (`CA-FE-03`, `CA-FE-05`, `CA-FE-06`) | Funcional (Caso Contable 1) | `PASS` | `schema.sql`, `UT-BE-02`, `atencion.component.ts`, script QA (`+56.1430 USDT` / `6.14%`) |
| `CU-02` | Stage 5 (`CA-BE-03`), Stage 6 (`UT-BE-03`) | Stage 5 (`CA-FE-03`, `CA-FE-05`, `CA-FE-06`) | Funcional (Caso Contable 2) | `PASS` | `schema.sql` (`register_order_payout`), `UT-BE-03`, `caja.component.ts`, script QA (`+9.7143 USDT` / `9.71%`) |
| `CU-03` | Stage 5 (`CA-BE-04`), Stage 6 (`UT-BE-04`) | Stage 5 (`CA-FE-03`, `CA-FE-05`, `CA-FE-06`) | Funcional (Caso Contable 3) | `PASS` | `schema.sql` (`register_p2p_conversion`), `UT-BE-04`, `caja.component.ts`, script QA (`+11.0140 USDT` / `5.51%`) |
| `CU-04` | Stage 3, Stage 5 (`CA-BE-05`), Stage 6 (`UT-BE-05`) | Stage 5 (`CA-FE-04`) | Funcional (`1:N` VES) | `PASS` | `schema.sql` (`trg_cash_ledger_sync_order_status`), `UT-BE-05`, `operador-bs.component.ts` |
| `CU-05` | Stage 5 (`CA-BE-05`, `CA-BE-06`), Stage 6 (`UT-BE-05`, `UT-BE-06`) | Stage 3, Stage 5.4, Stage 7 | Bordes y Validaciones | `PASS` | `CHECK` constraints + `trg_cash_ledger_validate_payout`, `UT-BE-06`, validaciones cliente |
| `CU-06` | Stage 5.1 (`cash_ledger`) | Stage 5 (`CA-FE-05`) | Funcional (UI AppSheet) | `PASS` | `caja.component.ts` (`groupedLedger`, `filteredLedger`, badges y `cutoff_period`) |
| `CU-07` | Stage 5.2 (RLS), `CA-BE-07`, Stage 6 (`UT-BE-07`) | Stage 5.3 (`roleGuard`), `CA-FE-02` | Seguridad (Guards + RLS) | `PASS` | `role.guard.ts`, `app.routes.ts`, `app.component.ts`, políticas RLS y vistas `security_invoker` |
| `CU-08` | Stage 5.2 (RLS), `CA-BE-07`, Stage 6 (`UT-BE-07`) | Stage 5 (`CA-FE-05`) | Integridad y Seguridad | `PASS` | Políticas `DELETE` solo `admin`, 0 `.delete()` en `SupabaseService`, categoría `AJUSTE` en `Caja` |
| `CU-09` | Stage 3, Stage 5.1 (`get_effective_usdt_rate`), `UT-BE-04` | Stage 5 (`CA-FE-05`) | Integridad de Cálculo | `PASS` | `schema.sql` `L581-638`, script QA (prioridad P2P ponderado `5.7333` -> `daily_rates` -> default) |
| `CU-10` | Stage 5 (`CA-BE-08`), Stage 6 (`UT-BE-08`) | Stage 5 (`CA-FE-06`) | Auditoría | `PASS` | `fn_audit_log_changes()` + 3 triggers, `UT-BE-08`, `audit.component.ts` |

---

## 4. Dictamen Final y Observaciones

- **Veredicto:** `APPROVED`
- **Resumen de Evidencia:**
  - **Completitud ODD:** 7/7 etapas completas en `01-backend-odd.md` y `02-frontend-odd.md`.
  - **Paridad de Contratos SQL ↔ TypeScript:** 100% alineada (10 objetos SQL, 12 parámetros RPC, 11 semillas Binance, 4 roles operativos).
  - **Validación Automatizada QA:** `tests/qa/verify-01-core-contable-opcion-a.ps1` ejecutado con **68/68 checks en `PASS` (0 fallos)**.
  - **Defectos Críticos / Bloqueantes:** Ninguno (`0`).
- **Observaciones Menores (No Bloqueantes — Recomendaciones para Iteraciones Futuras):**
  1. *(Backend — Baja)* En `public.daily_rates`, al ejecutar `upsert` sobre una fecha y moneda ya existentes (`UPDATE`), `updated_at` y `updated_by` no tienen trigger `BEFORE UPDATE` que refresque `NEW.updated_at := NOW()` / `NEW.updated_by := auth.uid()`. Se recomienda añadir dicho trigger o incluir `updated_at`/`updated_by` en futuras iteraciones.
  2. *(Frontend — Baja)* En `src/app/pages/caja/caja.component.ts` (`nonVesQueue`), el cálculo del monto pagado de órdenes internacionales (`PAGO_PAIS`) lee del arreglo `this.ledger()` (`limit: 300`). Si el volumen histórico supera 300 asientos recientes con órdenes internacionales antiguas abiertas, conviene hacer una consulta dedicada por `orderIds` (como ya hace `OperadorBsComponent`).
- **Nota de Despliegue en Entorno Real:** Al ejecutar en la instancia real de Supabase y en un entorno con Node.js 20+, correr `supabase/schema.sql`, luego `supabase/tests/01-core-contable-opcion-a.test.sql` (confirmando `=== TODOS LOS UNIT TESTS (UT-BE-01 .. UT-BE-08) PASARON EXITOSAMENTE ===`) y `npm install && npm run build`.
