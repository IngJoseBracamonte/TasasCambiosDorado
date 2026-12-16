# [QA Funcional & Casos de Uso] — Salidas Bs Tipificadas y Envíos Control con Modo Inverso

- **Feature Slug:** `09-salidas-bs-y-envios-control`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Artefactos de Código Auditados (solo lectura):**
  - `supabase/migrations/09_salidas_bs_y_envios_control.sql`
  - `supabase/tests/09-salidas-bs-y-envios-control.test.sql`
  - `src/app/models/accounting.models.ts`
  - `src/app/services/supabase.service.ts`
  - `src/app/pages/operador-bs/operador-bs.component.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/atencion/atencion.component.ts`
  - `src/app/shared/remittance-order-form.component.ts`
- **Fecha:** `2026-12-16`
- **Dictamen Final:** `BLOCKED` — no se pudo ejecutar el build Angular ni las pruebas SQL en este entorno.

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí | Sí | Fronteras respetadas en ambos documentos. |
| Stage 2 (Explore) documentado | Sí | Sí | Dependencias e impactos correctamente identificados. |
| Stage 3 (Resolve Uncertainty) documentado | Sí | Sí | Decisiones: categorías y rentabilidad, remesa inversa por cobrar, cobro posterior, conciliación histórica manual y asignación manual a cortes. |
| Stage 4 (Classify) documentado | Sí | Sí | Riesgo `High` en ambos con estrategia de mitigación. |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí | Sí | Firmas de remesa, cobro y asignación manual de gastos concuerdan entre SQL y TypeScript. |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Parcial | Parcial | Backend: las aserciones transaccionales de `supabase/tests/09-salidas-bs-y-envios-control.test.sql` no fueron ejecutadas ni validadas por QA. Frontend: no hay runner Angular disponible ni build verificable; el helper no constituye ejecución del flujo SQL ni UI. |
| Stage 7 (Verify & Evidence) completo | Parcial | Parcial | Build Angular no disponible por ausencia de `node_modules`; aserciones SQL no ejecutadas por ausencia de PostgreSQL/`psql`/Supabase local. |

### Verificación de Paridad 1:1 de Contratos (SQL ↔ TypeScript)

| Objeto SQL | Contrato Backend (`09_salidas_bs_y_envios_control.sql`) | Contrato Frontend (`accounting.models.ts` / `supabase.service.ts`) | Estado |
| :--- | :--- | :--- | :---: |
| `cash_ledger.category` | `CHECK` ampliado con 6 nuevos valores | `CashCategory` type con 16 literales exactos | `PENDING` |
| `register_bs_outflow` | 6 params + `RETURNS entry_id` | `RegisterBsOutflowDto` / `RegisterBsOutflowResult` + `SupabaseService.registerBsOutflow()` | `PENDING` |
| `register_control_remittance` | Inverso crea egreso real `PAGO_VES` y saldo por cobrar, sin ingreso prematuro | DTO/resultado reflejan modo inverso y estado por cobrar | `PENDING` |
| `register_control_receivable_collection` | Registra una sola cobranza `ORDEN_CLIENTE` y estado cobrado; bloquea ingresos legacy sin conciliar | DTO/resultado y acción de cobro alineados | `PENDING` |
| `assign_operating_expenses_to_cutoff` | Solo cuatro categorías operativas, IDs sin asignar y corte abierto; asignación atómica | `assignOperatingExpensesToCutoff()` envía los IDs seleccionados | `PENDING` |
| `v_order_profitability` | Sin cambios (filtra `GASTO_BANCARIO`) | Sin cambios en consumo | `PENDING` |
| `v_daily_net_profit` | Resta gastos bancarios y cuatro gastos operativos; excluye préstamo/pago solicitado | Selección exige el total de gastos operativos | `PENDING` |
| `roundToDecimals(value, 4)` | `ROUND(..., 4)` en SQL | `roundToDecimals(value, 4)` en TS (Math.round + EPSILON) | `PENDING` |
| Cálculo inverso | Fórmula inversa en RPC | Helper TypeScript refleja operador y redondeo SQL | `PENDING` |

---

## 2. Catálogo de Casos de Uso de la Característica (`CU-01` .. `CU-23`)

> **Nota:** Todos los Casos de Uso inician en estado `PENDIENTE`. CU-17 y CU-18 quedan `BLOCKED` por falta de entorno; los demás permanecen pendientes hasta contar con evidencia ejecutada.

---

### BLOQUE A — Salidas Tipificadas en Operador Bs (`CU-01` a `CU-08`)

#### CU-01: Operador Bs — Registrar Recarga de Saldo (`RECARGA_SALDO`)
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `register_bs_outflow`, `UT-09-03`) + `02-frontend-odd.md` (Stage 5, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Sesión activa en `/operador-bs`; al menos una `owner_account` activa con `account_code = 'VES'`.
- **Pasos de Ejecución:**
  1. En "Registrar Salida en Bs", seleccionar **Categoría: Recarga de saldo**.
  2. Ingresar **Comentario obligatorio**: "Recarga saldo Simón".
  3. Seleccionar **Cuenta de Salida (VES)** (ej. cuenta con dueño o "Sin Dueño").
  4. Ingresar **Monto (Bs)**: `5000`.
  5. Confirmar.
- **Resultado Esperado:**
  - UI: Mensaje de éxito "Egreso de 5000 VES (Recarga de saldo) registrado en Caja."
  - BD: `cash_ledger` tiene fila `EGRESO`, `category = 'RECARGA_SALDO'`, `amount = 5000`, `account_code = 'VES'`, `owner_account_id` según selección, `notes = 'Recarga saldo Simón'`.
  - Caja Bs: saldo disminuye 5000.
  - Rentabilidad diaria disminuye por el equivalente USDT del gasto (monto VES dividido por tasa VES/USDT).
- **Resultado Obtenido:** Pendiente de ejecución funcional; este caso requiere PostgreSQL/Supabase o entorno UI, pero no debe quedar bloqueado por la ausencia de `node_modules`.
- **Estado:** `PENDIENTE`

#### CU-02: Operador Bs — Registrar Delivery Simón (`DELIVERY`)
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-02`) + `02-frontend-odd.md` (Stage 5.4.2, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Igual CU-01.
- **Pasos de Ejecución:**
  1. Categoría: **Delivery Simón**.
  2. Comentario: "Delivery Simón - Pedido #123".
  3. Cuenta VES + Monto: `150`.
  4. Confirmar.
- **Resultado Esperado:**
  - `cash_ledger`: `EGRESO`, `DELIVERY`, 150 VES.
  - Caja Bs: -150. Rentabilidad diaria disminuye por el equivalente USDT del gasto.
- **Resultado Obtenido:** Pendiente de ejecución funcional; la ausencia de `node_modules` no debe bloquear por sí sola este caso.
- **Estado:** `PENDIENTE`

#### CU-03: Operador Bs — Registrar Pago Sueldo en Bs (`PAGO_SUELDO_BS`)
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-02`) + `02-frontend-odd.md` (Stage 5.4.2, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Igual CU-01.
- **Pasos de Ejecución:**
  1. Categoría: **Pago sueldo en Bs**.
  2. Comentario: "Pago sueldo quincena - Carlos".
  3. Cuenta VES + Monto: `3000`.
  4. Confirmar.
- **Resultado Esperado:**
  - `cash_ledger`: `EGRESO`, `PAGO_SUELDO_BS`, 3000 VES.
  - Caja Bs: -3000. Rentabilidad diaria disminuye por el equivalente USDT del gasto.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-04: Operador Bs — Registrar Diferencia Avance (`DIFERENCIA_AVANCE`)
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `CA-BE-02`) + `02-frontend-odd.md` (Stage 5.4.2, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Igual CU-01.
- **Pasos de Ejecución:**
  1. Categoría: **Diferencia avance**.
  2. Comentario: "Diferencia avance corte 2026-12".
  3. Cuenta VES + Monto: `250`.
  4. Confirmar.
- **Resultado Esperado:**
  - `cash_ledger`: `EGRESO`, `DIFERENCIA_AVANCE`, 250 VES.
  - Caja Bs: -250. Rentabilidad diaria disminuye por el equivalente USDT del gasto. Aislable por categoría.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-05: Operador Bs — Registrar Préstamo de Levis (`PRESTAMO`) — Excluido de Rentabilidad
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-03`) + `02-frontend-odd.md` (Stage 5, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Igual CU-01; `v_daily_net_profit` con valor previo conocido; corte abierto.
- **Pasos de Ejecución:**
  1. Categoría: **Préstamo de Levis**.
  2. Comentario: "Préstamo Levis - devolución semanal".
  3. Cuenta VES + Monto: `2000`.
  4. Confirmar.
  5. Verificar `v_daily_net_profit` y `close_cutoff`.
- **Resultado Esperado:**
  - UI: Aviso visible "Esta salida resta caja Bs pero NO afecta la rentabilidad comercial".
  - `cash_ledger`: `EGRESO`, `PRESTAMO`, 2000 VES.
  - Caja Bs: -2000.
  - `v_daily_net_profit.net_profit_usdt`: **idéntico al valor previo** (no resta como gasto).
  - `close_cutoff.snapshot_net_profit_usdt`: **invariante**.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-06: Operador Bs — Registrar Pago Solicitado por Laura (`PAGO_SOLICITADO`) — Excluido de Rentabilidad
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-03`) + `02-frontend-odd.md` (Stage 5, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Igual CU-05.
- **Pasos de Ejecución:**
  1. Categoría: **Pago solicitado por Laura**.
  2. Comentario: "Pago solicitado por Laura - proveedor X".
  3. Cuenta VES: **Sin Dueño (Fondos Jefe / Externo)** + Monto: `1500`.
  4. Confirmar.
  5. Verificar `v_daily_net_profit` y `v_unassigned_account_summary`.
- **Resultado Esperado:**
  - UI: Aviso "Esta salida resta caja Bs pero NO afecta la rentabilidad comercial".
  - `cash_ledger`: `EGRESO`, `PAGO_SOLICITADO`, 1500 VES, `owner_account_id = NULL`.
  - Caja Bs: -1500.
  - `v_daily_net_profit.net_profit_usdt`: **invariante**.
  - `v_unassigned_account_summary` (VES): `net_balance` disminuye 1500. `boss_outflows` solo aumenta si la vista considera explícitamente esta categoría.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-07: Operador Bs — Pago Orden VES (`PAGO_VES`) — Compatibilidad Hacia Atrás
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `register_order_payout` sigue vigente) + `02-frontend-odd.md` (Stage 5.4.2, `CA-FE-01`)
- **Actor / Rol:** `operador_bs` o `admin`
- **Precondiciones:** Sesión en `/operador-bs`; cola VES con al menos una orden `PENDING`/`PARTIAL`.
- **Pasos de Ejecución:**
  1. Seleccionar orden de la cola izquierda.
  2. Categoría: **Pago orden VES** (por defecto al seleccionar orden).
  3. Comentario: "Pago Móvil Banesco Ref 987654".
  4. Cuenta VES + Monto (restante) + Gasto bancario opcional.
  5. Confirmar.
- **Resultado Esperado:**
  - Usa `registerOrderPayout` (no `register_bs_outflow`).
  - Orden actualiza estado (`PARTIAL`/`COMPLETED`).
  - `cash_ledger`: `PAGO_VES` (+ `GASTO_BANCARIO` si aplica) con `order_id` vinculado.
  - Rentabilidad: `GASTO_BANCARIO` sí resta en `v_daily_net_profit`; `PAGO_VES` no.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-08: Operador Bs — Validaciones Negativas (Comentario Vacío, Monto ≤ 0, Rol Sin Permiso)
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-01`, `UT-09-02`) + `02-frontend-odd.md` (Stage 5, `CA-FE-05`)
- **Actor / Rol:** `operador_bs` / `atencion_cliente` / `anon`
- **Precondiciones:** Sesión activa según rol.
- **Pasos de Ejecución:**
  1. Intentar enviar formulario con **Comentario vacío** → error cliente "El comentario es obligatorio".
  2. Intentar **Monto = 0** o negativo → error cliente "El monto debe ser mayor que cero".
  3. Como `atencion_cliente` (o `anon`), navegar a `/operador-bs` o invocar RPC `register_bs_outflow` → denegado por RLS/Guard.
- **Resultado Esperado:**
  - Cliente bloquea envío con mensajes en español claro.
  - Servidor (RPC) rechaza con `CHECK`/`RLS` si se evade cliente.
  - `audit_logs` no registra intento fallido de `INSERT` (solo mutaciones exitosas).
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

---

### BLOQUE B — Registro Tipo ATC en Control + Modo Inverso (`CU-09` a `CU-15`, `CU-19`)

#### CU-09: Control — Envío Modo Normal (Monto Recibido × Tasa → Entregar) — Regresión Atención
- **Origen ODD:** `01-backend-odd.md` (Stage 5 `register_control_remittance` `NORMAL`, `UT-09-04`) + `02-frontend-odd.md` (Stage 5, `CA-FE-03`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Sesión en `/caja`, Tab 5 "Envío Control (ATC)"; tasas base cargadas; cuentas por dueño activas.
- **Pasos de Ejecución:**
  1. Conmutador: **Normal**.
  2. Moneda Origen: `COP`, Moneda Destino: `VES`.
  3. Cuenta de Entrada (Dueño): seleccionar cuenta `COP` activa.
  4. Tasa del Bot (RATE): `1200` (COP/VES, `DIVIDE`).
  5. Monto Recibido (COP): `120000`.
  6. Verificar **Preview Monto a Entregar (VES)**: `100.0000` (120000 / 1200).
  7. Notas: "Cliente Juan - Pago Móvil".
  8. Confirmar.
- **Resultado Esperado:**
  - RPC `register_control_remittance` modo `NORMAL` retorna `amount_to_deliver_dest = 100.0000`.
  - Orden creada en `remittance_orders` (`PENDING`, `origin_account=COP`, `destination_account=VES`).
  - Trigger genera `INGRESO` `ORDEN_CLIENTE` en `cash_ledger` (120000 COP, `owner_account_id` según selección).
  - Preview UI coincide exacto con RPC (4 decimales).
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-10: Control — Envío Modo Inverso MULTIPLY (Karla→Chile: Bs Entregados ÷ Tasa → Recibido Origen)
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-05`) + `02-frontend-odd.md` (Stage 5, `CA-FE-06`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Igual CU-09; tasa `USD→VES` `MULTIPLY` = 36 (ej. `USD-USA` o `VES` base).
- **Pasos de Ejecución:**
  1. Conmutador: **Inverso**.
  2. Moneda Origen: `USD` (o `USD-USA`), Moneda Destino: `VES`.
  3. Tasa del Bot (RATE): `36`.
  4. **Monto a Entregar (Bs)**: `5000` (ya salió de caja).
  5. Verificar **Preview Monto Recibido (USD)**: `138.8889` (5000 / 36, redondeo 4).
  6. Cuenta de Entrada (Dueño): cuenta `USD` activa o "Sin Dueño".
  7. Notas: "Envío Karla → Chile - Pago solicitado".
  8. Confirmar.
- **Resultado Esperado:**
  - RPC modo `INVERSE` retorna `amount_received_origin = 138.8889`.
  - Orden creada: `amount_received_origin = 138.8889`, `amount_to_deliver_dest = 5000`.
  - Egreso `PAGO_VES` por 5000 VES registrado al crear la orden.
  - La cuenta por cobrar queda pendiente por 138.8889 USD; aún no existe ingreso de caja en USD.
  - La orden no debe quedar en la cola de pagos del Operador Bs.
  - Preview UI = RPC (4 decimales, `roundToDecimals`).
  - **Caso Karla→Chile**: deja de ser gasto en Operador Bs; se ejecuta aquí como envío real.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-11: Control — Envío Modo Inverso DIVIDE (COP→VES: Bs Entregados × Tasa → Recibido Origen)
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-05`) + `02-frontend-odd.md` (Stage 5, `CA-FE-06`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Igual CU-09; tasa `COP→VES` `DIVIDE` = 1200.
- **Pasos de Ejecución:**
  1. Conmutador: **Inverso**.
  2. Moneda Origen: `COP`, Moneda Destino: `VES`.
  3. Tasa: `1200`.
  4. **Monto a Entregar (Bs)**: `5000`.
  5. Verificar **Preview Monto Recibido (COP)**: `6000000.0000` (5000 * 1200).
  6. Confirmar.
- **Resultado Esperado:**
  - RPC retorna `amount_received_origin = 6000000.0000`.
  - Egreso `PAGO_VES` por 5000 VES registrado al crear la orden.
  - Cuenta por cobrar pendiente por 6000000 COP; aún no existe ingreso de caja en COP.
  - La orden no debe quedar en la cola de pagos del Operador Bs.
  - Preview y RPC idénticos a 4 decimales.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-12: Control — Reversibilidad Normal ↔ Inverso Sin Descuadres de Céntimos
- **Origen ODD:** `01-backend-odd.md` (Stage 5.3, fórmulas simétricas) + `02-frontend-odd.md` (Stage 5.4.3, `CA-FE-02`)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Tasa `USD→VES` `MULTIPLY` = 36.5.
- **Pasos de Ejecución:**
  1. Modo Normal: Monto Recibido `100` USD → Preview Entregar `3650.0000` VES (100 * 36.5). Registrar.
  2. Modo Inverso: Monto Entregar `3650` VES → Preview Recibido `100.0000` USD (3650 / 36.5). Registrar.
  3. Comparar montos: ida y vuelta recuperan valor original exacto a 4 decimales.
- **Resultado Esperado:**
  - `roundToDecimals(100 * 36.5, 4) = 3650.0000`.
  - `roundToDecimals(3650 / 36.5, 4) = 100.0000`.
  - Sin pérdida/ganancia de céntimos por redondeo asimétrico.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-13: Control — Validaciones Negativas Modo Inverso (Tasa ≤ 0, Monto ≤ 0, Modo No RATE, Comentario Vacío, Rol Sin Permiso)
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-05`, `UT-09-06`) + `02-frontend-odd.md` (Stage 5, `CA-FE-05`)
- **Actor / Rol:** `operador_control` / `operador_bs` / `anon`
- **Precondiciones:** Sesión en `/caja` Tab 5.
- **Pasos de Ejecución:**
  1. Modo Inverso + Tasa = 0 → error "La tasa debe ser mayor que cero".
  2. Modo Inverso + Monto Entregar = 0 → error "El monto debe ser mayor que cero".
  3. Modo Inverso + `bot_quote_mode = 'FIXED_FEE'` → error "Modo inverso solo disponible con Tasa directa del bot (RATE)".
  4. Como `operador_bs`, intentar acceder Tab 5 o invocar RPC → denegado por Guard/RLS.
  5. Como `anon`, navegar a `/caja` → redirige a login.
- **Resultado Esperado:**
  - Validaciones cliente + servidor coinciden.
  - Mensajes en español claro, sin códigos técnicos.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-14: Control — Envío Inverso con Cuenta "Sin Dueño" → `v_unassigned_account_summary`
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `origin_owner_account_id = NULL`) + `02-frontend-odd.md` (Stage 5.4.3)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Igual CU-10.
- **Pasos de Ejecución:**
  1. Modo Inverso, Monto Entregar `2000` VES, Tasa `36`, Cuenta Entrada: **Sin Dueño (Directo Jefe / Externo)**.
  2. Confirmar.
  3. Verificar `v_unassigned_account_summary` (VES): el egreso VES disminuye caja y la deuda de origen permanece pendiente.
- **Resultado Esperado:**
  - Orden con `origin_owner_account_id = NULL`.
  - `PAGO_VES` inmediato por 2000 VES y `receivable_status = PENDING`.
  - No hay ingreso inicial sin dueño; la deuda calculada aparece pendiente en el seguimiento correspondiente.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-15: Control — Gasto Bancario en Envío Control (Opcional) — No Contamina Gastos Operativos
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1, `register_control_remittance` no tiene gasto bancario; si hace falta, se registra aparte en Tab 1) + `02-frontend-odd.md` (Stage 5.4.3)
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Envío Control registrado (CU-10).
- **Pasos de Ejecución:**
  1. En Tab 1, registrar `GASTO_BANCARIO` por comisión del envío (ej. 50 VES).
  2. Verificar `v_daily_net_profit`: `GASTO_BANCARIO` sí resta en rentabilidad.
  3. Verificar que el envío Control (orden) no tiene `GASTO_BANCARIO` vinculado automáticamente.
- **Resultado Esperado:**
  - Separación clara: envío inverso = orden + `PAGO_VES` inmediato + deuda `PENDING`; gasto bancario = registro aparte en Tab 1.
  - Rentabilidad solo afectada por `GASTO_BANCARIO` explícito.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-19: Control — Cobrar Cuenta Pendiente Una Sola Vez
- **Origen ODD:** `01-backend-odd.md` (contrato de cobro posterior del modo inverso) + `02-frontend-odd.md` (gestión de cuentas por cobrar en Caja).
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Existe una remesa inversa con estado por cobrar pendiente (CU-10 o CU-11); la cobranza efectivamente se recibió en origen.
- **Pasos de Ejecución:**
  1. En Caja, abrir el listado de cuentas por cobrar pendientes e identificar la remesa y monto exacto.
  2. Ejecutar la acción de registrar cobro una vez.
  3. Verificar que se registra `ORDEN_CLIENTE` de tipo `INGRESO` por la moneda y monto origen, y que el saldo pasa a cobrado.
  4. Intentar registrar el cobro nuevamente para la misma remesa.
- **Resultado Esperado:**
  - La primera acción registra el ingreso y marca la cuenta como cobrada.
  - La segunda acción se rechaza; no duplica filas de caja ni modifica el saldo.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

---

### AUDITORÍA, SEGURIDAD Y REGRESIÓN (`CU-16` a `CU-18`, `CU-20` a `CU-23`)

#### CU-16: Auditoría — `audit_logs` Registra Categoría y Modo de Cálculo
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `UT-09-10`) + `02-frontend-odd.md` (Stage 5, `CA-FE-05`)
- **Actor / Rol:** `admin`
- **Precondiciones:** Sesión `admin` en `/audit`; haber ejecutado CU-01 (Bs outflow) y CU-10 (Control inverso).
- **Pasos de Ejecución:**
  1. Abrir `/audit`.
  2. Filtrar `tabla = 'cash_ledger'` → verificar fila del egreso `PAGO_VES`, `accion = 'INSERT'`, `datos_nuevos` con `amount`, `order_id`, `notes`.
  3. Filtrar `tabla = 'remittance_orders'` → verificar fila con `calculation_mode = 'INVERSE'`, montos y estado por cobrar.
  4. Tras CU-19, verificar que el ingreso posterior tiene su propia fila de auditoría.
- **Resultado Esperado:**
  - `audit_logs` captura los campos relevantes en `datos_nuevos` (JSONB) para remesa, egreso y cobro.
  - `user_id`, `user_email`, `user_role` poblados.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-17: Regresión — Suites 01 a 06 Sin Alteraciones
- **Origen ODD:** `01-backend-odd.md` (Stage 7, suites de regresión) + `02-frontend-odd.md` (Stage 7, build/tests)
- **Actor / Rol:** `admin` / `qa-functional`
- **Precondiciones:** BD con migraciones 01-09 aplicadas; código Angular compilado.
- **Pasos de Ejecución:**
  1. Ejecutar `supabase/tests/01-core-contable-opcion-a.test.sql`.
  2. Ejecutar `supabase/tests/02-cierre-diario-y-cuentas-caja.test.sql`.
  3. Ejecutar `supabase/tests/03-tres-fechas-y-cortes.test.sql`.
  4. Ejecutar `supabase/tests/04-cuentas-duenos-y-salidas-jefe.test.sql`.
  5. Ejecutar `supabase/tests/06-edicion-movimientos-y-auditoria.test.sql`.
  6. Intentar `npm run build` y `npm test` (Angular).
- **Resultado Esperado:**
  - Todas las suites existentes pasan sin modificaciones.
  - No hay breaking changes en contratos, RLS, triggers, vistas.
- **Resultado Obtenido:** Suite bloqueada: no hay PostgreSQL/Supabase local para ejecutar SQL y el build Angular no pudo arrancar porque falta `node_modules`.
- **Estado:** `BLOCKED`

#### CU-18: Regresión Frontend — Atención al Cliente Sin Cambios Funcionales
- **Origen ODD:** `02-frontend-odd.md` (Stage 6.4, refactor a `RemittanceFormComponent`)
- **Actor / Rol:** `atencion_cliente` o `admin`
- **Precondiciones:** Sesión en `/atencion`.
- **Pasos de Ejecución:**
  1. Crear orden completa (COP→VES, RATE, cuenta por dueño, preview, notas).
  2. Verificar que orden aparece en tabla, ingreso en caja generado, preview coincide con RPC.
  3. Editar orden (si aplica) → validaciones iguales.
- **Resultado Esperado:**
  - Comportamiento idéntico a antes del refactor.
  - Componente compartido no introduce bugs visuales ni lógicos.
- **Resultado Obtenido:** Bloqueado; no hay build ejecutable ni entorno de UI disponible para realizar el flujo funcional.
- **Estado:** `BLOCKED`

#### CU-20: Seguridad — Roles, Rutas Protegidas y RLS de Auditoría
- **Origen ODD:** `01-backend-odd.md` (Stage 5, matriz de permisos/RLS) + `02-frontend-odd.md` (Stage 5, guards y navegación).
- **Actor / Rol:** `admin`, `operador_control`, `operador_bs`, `atencion_cliente`, `anon`
- **Precondiciones:** Perfiles de prueba disponibles; navegador y Supabase conectados.
- **Pasos de Ejecución:**
  1. Como `admin`, abrir `/dashboard` y `/audit`; confirmar que puede leer auditoría.
  2. Como `operador_control`, abrir `/dashboard` y `/caja`, bloquear `/audit`, y verificar acceso denegado a `audit_logs`.
  3. Como `operador_bs`, abrir `/operador-bs`; bloquear `/caja`, `/audit` y las RPC de Control/cobro.
  4. Como `atencion_cliente`, abrir `/atencion`; bloquear `/operador-bs`, `/caja`, `/audit` y todas las RPC nuevas.
  5. Como `anon`, abrir una ruta protegida, invocar una RPC nueva y solicitar lectura de `audit_logs`.
- **Resultado Esperado:**
  - `admin` puede acceder a ambas rutas y consultar auditoría.
  - Cada rol operador accede únicamente a sus rutas permitidas; `roleGuard` bloquea las rutas ajenas y RLS deniega lecturas/escrituras ajenas.
  - `anon` se redirige a `/login` y Supabase rechaza las RPC y la lectura de `audit_logs`.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-21: Integridad — Redondeo a Cuatro Decimales y Paridad UI/RPC
- **Origen ODD:** `01-backend-odd.md` (cálculo exacto/precisión) + `02-frontend-odd.md` (preview reactivo).
- **Actor / Rol:** `operador_control` o `admin`
- **Precondiciones:** Remesa inversa destino VES y tasa válida; conexión con PostgreSQL disponible.
- **Pasos de Ejecución:**
  1. Ingresar un monto con más de cuatro decimales (por ejemplo `1.23456`) en modo inverso.
  2. Registrar la remesa y comparar el preview TypeScript con los valores persistidos/retornados por PostgreSQL.
- **Resultado Esperado:**
  - Los valores monetarios se normalizan a cuatro decimales según la operación y la precisión SQL.
  - El preview coincide exactamente con la RPC; no se usa el cliente como fuente oficial del valor persistido.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-22: Corte — Asignación Manual de las Cuatro Categorías Operativas
- **Origen ODD:** `01-backend-odd.md` (Stage 5, gastos operativos y `close_cutoff`) + `02-frontend-odd.md` (Stage 5/Stage 6, corte y rentabilidad).
- **Actor / Rol:** `admin` o usuario autorizado para cierres
- **Precondiciones:** Corte abierto y movimientos `VES/EGRESO` registrados con `RECARGA_SALDO`, `DELIVERY`, `PAGO_SUELDO_BS` y `DIFERENCIA_AVANCE`.
- **Pasos de Ejecución:**
  1. En la interfaz de cortes, seleccionar manualmente el corte destino para cada uno de los cuatro movimientos operativos.
  2. Confirmar la asignación y cerrar el corte.
  3. Consultar `v_daily_net_profit` y `close_cutoff` para el mismo `cutoff_id`.
- **Resultado Esperado:**
  - Cada categoría operativa queda asociada manualmente a un `cutoff_id` válido antes del cierre.
  - `close_cutoff` resta las cuatro categorías operativas una sola vez, sin sumar `PRESTAMO` ni `PAGO_SOLICITADO`.
  - El snapshot conserva gastos bancarios separados y el neto final refleja únicamente las partidas operativas asignadas.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

#### CU-23: Conciliación Manual de Remesas Inversas Históricas Pendientes
- **Origen ODD:** `01-backend-odd.md` (Stage 6 backfill y Estado 5 cobro posterior).
- **Actor / Rol:** `admin` o `operador_control`
- **Precondiciones:** Datos históricos cargados sin ejecutar el flujo nuevo; existen remesas inverse con cobro real ya registrado o sin cobro comprobable.
- **Pasos de Ejecución:**
  1. Identificar remesas históricas marcadas como inverse.
  2. Para las que tengan un ingreso histórico `ORDEN_CLIENTE` equivalente, conciliarlas manualmente a `COLLECTED`.
  3. Mantener como `PENDING` las remesas inverse sin ingreso histórico comprobado.
  4. Verificar que no se creen cobros duplicados ni ingresos adicionales durante la conciliación manual.
- **Resultado Esperado:**
  - Las remesas históricas conciliadas quedan `COLLECTED` y tienen trazabilidad al ingreso `ORDEN_CLIENTE` existente.
  - Las pendientes permanecen `PENDING`, con deuda por cobrar visible.
  - La conciliación no modifica remesas NORMAL ni introduce una cobranza automática o duplicada.
- **Resultado Obtenido:** *(pendiente)*
- **Estado:** `PENDIENTE`

---

## 3. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-01` | Stage 5 `register_bs_outflow`, `UT-09-03` | Stage 5, `CA-FE-01` | Funcional (Happy Path Bs) | `PENDIENTE` | |
| `CU-02` | Stage 5.1, `CA-BE-02` | Stage 5.4.2, `CA-FE-01` | Funcional (Happy Path Bs) | `PENDIENTE` | |
| `CU-03` | Stage 5.1, `CA-BE-02` | Stage 5.4.2, `CA-FE-01` | Funcional (Happy Path Bs) | `PENDIENTE` | |
| `CU-04` | Stage 5.1, `CA-BE-02` | Stage 5.4.2, `CA-FE-01` | Funcional (Happy Path Bs) | `PENDIENTE` | |
| `CU-05` | Stage 5, `UT-09-03` | Stage 5, `CA-FE-01` | Funcional (Préstamo - No Rentabilidad) | `PENDIENTE` | |
| `CU-06` | Stage 5, `UT-09-03` | Stage 5, `CA-FE-01` | Funcional (Pago Solicitado - No Rentabilidad) | `PENDIENTE` | |
| `CU-07` | Stage 5.1 `register_order_payout` (compat) | Stage 5.4.2, `CA-FE-01` | Regresión (Pago VES) | `PENDIENTE` | |
| `CU-08` | Stage 5, `UT-09-01`, `UT-09-02` | Stage 5, `CA-FE-05` | Negativo (Validaciones + RLS) | `PENDIENTE` | |
| `CU-09` | Stage 5, `register_control_remittance` `NORMAL`, `UT-09-04` | Stage 5, `CA-FE-03` | Funcional (Control Normal - Regresión Atención) | `PENDIENTE` | |
| `CU-10` | Stage 5, `UT-09-05` | Stage 5, `CA-FE-06` | Funcional (Control Inverso MULTIPLY - Karla→Chile) | `PENDIENTE` | |
| `CU-11` | Stage 5, `UT-09-05` | Stage 5, `CA-FE-06` | Funcional (Control Inverso DIVIDE) | `PENDIENTE` | |
| `CU-12` | Stage 5.3 (fórmulas simétricas) | Stage 5.4.3, `CA-FE-02` | Integridad (Reversibilidad 4 decimales) | `PENDIENTE` | |
| `CU-13` | Stage 5, `UT-09-05`, `UT-09-06` | Stage 5, `CA-FE-05` | Negativo (Validaciones + RLS Control) | `PENDIENTE` | |
| `CU-14` | Stage 5.1 (`origin_owner_account_id = NULL`) | Stage 5.4.3 | Funcional (Sin Dueño en Control) | `PENDIENTE` | |
| `CU-15` | Stage 5.1 (separación gasto) | Stage 5.4.3 | Funcional (Gasto Bancario Explícito) | `PENDIENTE` | |
| `CU-16` | Stage 5, `UT-09-10` | Stage 5, `CA-FE-05` | Auditoría (audit_logs) | `PENDIENTE` | |
| `CU-17` | Stage 7, suites de regresión | Stage 7, build/tests | Regresión (Suites 01-06 + Build) | `BLOCKED` | Sin PostgreSQL/`psql`/Supabase y sin `node_modules` |
| `CU-18` | — | Stage 6.4 (Refactor Atención) | Regresión Frontend (Atención) | `BLOCKED` | Sin build Angular ni entorno UI |
| `CU-19` | Stage 5, RPC de cobro posterior | Stage 5, gestión de cuentas por cobrar | Integridad (Cobro único) | `PENDIENTE` | |
| `CU-20` | Stage 5, matriz RLS | Stage 5, guards y rutas | Seguridad (Roles / RLS) | `PENDIENTE` | |
| `CU-21` | Stage 3/5, precisión SQL | Stage 5, preview reactivo | Integridad (4 decimales) | `PENDIENTE` | |
| `CU-22` | Stage 5/close_cutoff | Corte y rentabilidad | Integridad (Asignación operativa) | `PENDIENTE` | |
| `CU-23` | Stage 6 backfill / cobro posterior | Seguimiento/cobro histórico | Integridad (Conciliación inversa) | `PENDIENTE` | |

---

## 4. Dictamen Final y Acciones Correctivas

- **Veredicto:** `BLOCKED`
- **Hallazgos:** Las pruebas SQL no se ejecutaron por ausencia de PostgreSQL/`psql`/Supabase local y el build Angular no pudo arrancar por ausencia de `node_modules`. Tampoco se afirman resultados de aserciones SQL no ejecutadas. Se mantienen bloqueados CU-17 y CU-18 por falta de esos entornos; CU-01 y CU-02 permanecen pendientes y no fueron bloqueados por el build Angular.
- **Corrección requerida:** Completar ejecución de SQL/UI y conciliaciones históricas antes de cambiar el dictamen. No corresponde modificar Backend, Frontend ni los ODD 01/02 en este documento QA.

---

## 5. Instrucciones de Ejecución para el Agente QA

1. **Entorno:** Supabase project conectado + Angular dev server (`npm run start`) o build de producción.
2. **Datos semilla:** Aplicar `supabase/schema.sql` completo + `supabase/migrations/09_salidas_bs_y_envios_control.sql`. Sembrar: `binance_accounts` (VES, COP, USD, CLP, etc.), `owner_accounts` (VES, COP, USD), `daily_rates` (tasas base), `cutoffs` (uno abierto).
3. **Usuarios de prueba:** Crear perfiles con roles `admin`, `operador_bs`, `operador_control`, `atencion_cliente`.
4. **Ejecución ordenada:** CU-01 → CU-23. Documentar evidencia (capturas, logs SQL, respuestas RPC) en cada caso.
5. **Actualizar este documento:** Cambiar `Estado` a `FAIL`/`BLOCKED` o dejarlo `PENDIENTE` según la evidencia disponible y rellenar `Resultado Obtenido` y `Evidencia`.
6. **Al completar:** Si todos los casos críticos tienen evidencia de ejecución exitosa → actualizar el dictamen; si algún `FAIL` → `REJECTED` con defectos y responsable. No aprobar mientras siga existiendo bloqueo de entorno.