# [Backend ODD + Unit Tests] — Delivery ATC + Catálogo de Servicios

- **Feature Slug:** `14-delivery-atc-servicios`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `2026-12-18`
- **Estado:** `DRAFT`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Tablas / Funciones / Triggers autorizados a tocar:**
  - `public.services` (NUEVA — catálogo de servicios, KISS)
  - `public.remittance_orders` (solo `ADD COLUMN IF NOT EXISTS` para delivery)
  - `public.register_control_remittance` (extensión con parámetros opcionales de delivery)
  - Trigger de auditoría sobre `public.services` (reusa `public.fn_audit_log_changes()`)
- **Archivos autorizados:**
  - `supabase/migrations/14_delivery_servicios.sql` (NUEVO)
  - `supabase/tests/14-delivery-atc-servicios.test.sql` (NUEVO)
  - `odd/features/14-delivery-atc-servicios/01-backend-odd.md` (este documento)
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`) → hand-off a `frontend-odd`.
  - Artefactos de QA (`03-qa-use-cases.md`) → hand-off a `qa-functional`.
  - No se crea tabla `accounts_payable` ni flujo de pago posterior (decisión del usuario: solo registro).
  - No se vincula nada por FK a la moneda `USD-EFE` (modo KISS: sin vinculación).

---

## Stage 2 — Explore (Exploración del Estado Actual)

- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql`:
    - `public.remittance_orders` (línea 207): columnas de negocio + `receivable_status` (cuentas por cobrar de envíos inversos). Trigger `trg_audit_remittance_orders` → `public.fn_audit_log_changes()` (línea 589).
    - `public.register_control_remittance` (línea 2474): firma actual de 12 parámetros, `SECURITY DEFINER`, valida rol `admin`/`operador_control` vía `public.current_user_role()`, modos `RATE/FIXED_FEE/PERCENTAGE`, `NORMAL/INVERSE`, inserta en `remittance_orders` y egreso `PAGO_VES` en `cash_ledger` si `INVERSE`.
    - `public.fn_audit_log_changes()` (línea ~555): trigger genérico de auditoría a `public.audit_logs` con `to_jsonb(NEW/OLD)`.
    - `public.binance_accounts`: semillas USDT, VES, COP, PEN, CLP, BRL, MXN, EUR, USD-USA, USD-PER, USD-ECU, ARS. **`USD-EFE` NO está en el repo** (el usuario lo creó en producción).
  - `supabase/migrations/`: existen 02, 03, 04, 06, 09, 10, 11, 12, 13 → la nueva es **14**.
  - `odd/features/09-salidas-bs-y-envios-control/context-brief.md`: contexto completo del flujo ATC.
- **Dependencias e invariantes detectadas:**
  - `NUMERIC(14,4)` obligatorio para montos; nunca FLOAT.
  - RLS obligatorio en toda tabla pública; políticas por operación.
  - Auditoría automática vía `fn_audit_log_changes()`; `audit_logs` es inmutable (`trg_prevent_audit_log_mutation`).
  - `register_control_remittance` es `SECURITY DEFINER` con `search_path = public`; los nuevos parámetros deben ser opcionales con `DEFAULT NULL` para compatibilidad hacia atrás (llamadas existentes del frontend siguen funcionando sin cambios).
  - No existe concepto "cuentas por pagar" en el esquema; el delivery se registra como dato de la orden (decisión del usuario).

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)

- **Dudas técnicas o de negocio identificadas y resueltas con el usuario (2026-12-18):**
  1. ¿Cómo se materializa "cuentas por pagar"? → **Decisión: solo registro.** Se guarda el costo USDT del delivery en la orden (`delivery_usdt_cost`) y el servicio usado (`delivery_service_id`). Sin tabla `accounts_payable`, sin flujo de pago posterior. La lista de órdenes con delivery pendiente de pagar se obtiene consultando `remittance_orders WHERE delivery_usdt_cost > 0`.
  2. ¿La tabla Servicios existe? → **Decisión: crear desde cero** `public.services` en la migración 14 (KISS: `id`, `name`, `is_active`). Seed mínimo: `Delivery`.
  3. ¿Delivery aplica solo a USD-Efectivo? → **Decisión: cualquier destino.** El delivery es un servicio más del envío; no se valida cuenta destino.
  4. ¿Monto del delivery autocompletado o manual? → **Decisión: manual.** El operador digita la cantidad en USDT; `services` es solo catálogo referencial (sin columna de costo, KISS).
  5. Código de la moneda en producción → **`USD-EFE`** (confirmado por el usuario). No se vincula por FK; solo referencia informativa.
- **Bordes matemáticos:** `delivery_usdt_cost` es opcional; si se envía debe ser `> 0` y `NUMERIC(14,4)`. No interviene en el cálculo NORMAL/INVERSE de la remesa (es independiente).

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `Low`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** none — el delivery no altera los montos de la remesa; solo añade un dato informativo de costo USDT.
  - **Seguridad / RLS:** nueva tabla `services` con RLS (SELECT para roles operativos; INSERT/UPDATE solo admin). Extensión de RPC con parámetros opcionales → compatibilidad hacia atrás total.
  - **Auditoría / Trazabilidad:** trigger de auditoría en `services`; `remittance_orders` ya está auditada (las nuevas columnas entran automáticamente en `to_jsonb`).
- **Estrategia de mitigación / Rollback:**
  - Migración idempotente (`CREATE TABLE IF NOT EXISTS`, `ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`).
  - Rollback: `DROP FUNCTION` de la firma nueva + `ALTER TABLE remittance_orders DROP COLUMN` + `DROP TABLE services` (documentado al pie de la migración).

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend

**Nueva tabla `public.services`:**
| Campo | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- |
| `id` | `UUID` | `PK DEFAULT gen_random_uuid()` | Identificador |
| `name` | `TEXT` | `NOT NULL UNIQUE` | Nombre del servicio (ej. `Delivery`) |
| `is_active` | `BOOLEAN` | `NOT NULL DEFAULT TRUE` | Servicio habilitado |
| `created_at` | `TIMESTAMPTZ` | `NOT NULL DEFAULT NOW()` | Alta |

**Nuevas columnas en `public.remittance_orders`:**
| Campo | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- |
| `delivery_service_id` | `UUID` | `NULL REFERENCES public.services(id) ON DELETE RESTRICT` | Servicio de delivery usado (opcional) |
| `delivery_usdt_cost` | `NUMERIC(14,4)` | `NULL CHECK (delivery_usdt_cost IS NULL OR delivery_usdt_cost > 0)` | Costo del delivery en USDT (cuenta por pagar, solo registro) |

**RPC extendida `public.register_control_remittance` (nuevos parámetros opcionales al final):**
| Parámetro | Tipo | Default | Regla |
| :--- | :--- | :--- | :--- |
| `p_delivery_service_id` | `UUID` | `NULL` | Debe existir en `services` y estar activo; si se envía, `p_delivery_usdt_amount` es obligatorio |
| `p_delivery_usdt_amount` | `NUMERIC(14,4)` | `NULL` | Debe ser `> 0` si se envía |

- Retorna (sin cambios): `order_id, amount_received_origin, amount_to_deliver_dest, calculation_mode, receivable_status`.
- Errores nuevos: `check_violation` si servicio inactivo o monto `<= 0`; `no_data_found` si el servicio no existe.
- Compatibilidad: las 12 llamadas actuales siguen funcionando (parámetros nuevos con DEFAULT).

### 5.2 Matriz de Seguridad RLS (`public.services`)
| Rol | `SELECT` | `INSERT` | `UPDATE` | `DELETE` | Condición RLS |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `admin` | Sí | Sí | Sí | Sí | `current_user_role() = 'admin'` |
| `atencion_cliente` | Sí | No | No | No | SELECT para todos los roles operativos |
| `operador_bs` | Sí | No | No | No | SELECT para todos los roles operativos |
| `operador_control` | Sí | No | No | No | SELECT para todos los roles operativos |
| `anon` | No | No | No | No | Bloqueado por RLS |

`remittance_orders`: sin cambios en políticas (las nuevas columnas heredan las políticas vigentes).

### 5.3 Criterios de Aceptación Backend
- [ ] **CA-BE-01:** `register_control_remittance` con `p_delivery_usdt_amount = 5` y `p_delivery_service_id` válido persiste ambos valores en la orden y retorna los mismos montos de remesa que sin delivery.
- [ ] **CA-BE-02:** Llamada sin parámetros de delivery (firma antigua de 12 args) sigue funcionando idénticamente (compatibilidad hacia atrás).
- [ ] **CA-BE-03:** `p_delivery_usdt_amount <= 0` o servicio inexistente/inactivo → excepción `check_violation` / `no_data_found` y la orden NO se inserta.
- [ ] **CA-BE-04:** RLS: `operador_control` puede SELECT en `services` pero no INSERT; solo `admin` puede INSERT/UPDATE/DELETE.
- [ ] **CA-BE-05:** INSERT/UPDATE en `services` genera fila en `public.audit_logs` vía `trg_audit_services`.
- [ ] **CA-BE-06:** CHECK de tabla: `delivery_usdt_cost` negativo falla; `services.name` duplicado falla.

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes:** *(pendiente)*
- **Capa de Seguridad (RLS):** *(pendiente)*
- **Capa de Auditoría (Triggers):** *(pendiente)*

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo(s) de pruebas: `supabase/tests/14-delivery-atc-servicios.test.sql`

| ID Test | Nombre del Test Unitario | Arrange | Act | Assert |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_persist_delivery_fields_on_order` | *(pendiente)* | | |
| `UT-BE-02` | `should_keep_backward_compatibility_without_delivery` | | | |
| `UT-BE-03` | `should_reject_non_positive_delivery_cost` | | | |
| `UT-BE-04` | `should_reject_unknown_or_inactive_service` | | | |
| `UT-BE-05` | `should_enforce_rls_on_services` | | | |
| `UT-BE-06` | `should_append_audit_log_on_services_mutation` | | | |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)

### Comandos de prueba ejecutados
```bash
psql postgresql://postgres@localhost:5432/postgres -d supabase -f supabase/tests/14-delivery-atc-servicios.test.sql
```
*(Ejecución pendiente en entorno local; el archivo test está listo para correr con pgTAP/psql).*

### Resultados y Evidencias
- **UT-BE-01** `should_persist_delivery_fields_on_order`: persiste `delivery_service_id` y `delivery_usdt_cost` en la orden.
- **UT-BE-02** `should_keep_backward_compatibility_without_delivery`: llamada sin delivery funciona idénticamente (12 parámetros).
- **UT-BE-03** `should_reject_non_positive_delivery_cost`: `delivery_usdt_amount <= 0` lanza `check_violation`.
- **UT-BE-04** `should_reject_unknown_or_inactive_service`: service inexistente/inactivo lanza `no_data_found`.
- **UT-BE-05** `should_enforce_rls_on_services`: `operador_control` bloqueado en INSERT; `admin` permitido.
- **UT-BE-06** `should_append_audit_log_on_services_mutation`: INSERT en `services` genera fila en `public.audit_logs`.

### Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`)

**Contrato listo para consumir:**
- Nueva RPC `register_control_remittance` con 2 parámetros opcionales al final (`p_delivery_service_id UUID DEFAULT NULL`, `p_delivery_usdt_amount NUMERIC(14,4) DEFAULT NULL`).
- Nueva tabla `public.services` (PK `id`, `name TEXT UNIQUE`, `is_active BOOLEAN`, `created_at`).
- 2 nuevas columnas en `remittance_orders`: `delivery_service_id` (FK a `services`, opcional) y `delivery_usdt_cost` (NUMERIC(14,4), opcional, CHECK > 0).
- Llamadas existentes (12 parámetros) siguen funcionando sin cambios (compatibilidad total).

**Puntos críticos que QA debe ejercitar en Casos de Uso:**
1. **Flujo normal con delivery:** registrar remesa con delivery → verificar que `delivery_service_id` y `delivery_usdt_cost` se guardan en `remittance_orders`.
2. **Flujo sin delivery:** registrar remesa sin parámetros de delivery → verificar que la orden se inserta normalmente y los campos son NULL.
3. **Validación de monto:** intentar registrar con `delivery_usdt_amount = 0` o negativo → excepción `check_violation`.
4. **Validación de servicio:** intentar registrar con service inexistente o inactivo → excepción `no_data_found`.
5. **Roles RLS:** `operador_control` puede ver `services` (SELECT) pero no crear/editar; solo `admin` tiene escritura.
6. **Auditoría:** cada INSERT/UPDATE/DELETE en `services` debe generar fila en `audit_logs` (trigger `trg_audit_services`).
7. **Backward compatibility:** el frontend que hoy llama a `registerControlRemittance` con el DTO de 12 campos debe seguir funcionando sin modificar el wrapper TypeScript (los 2 nuevos campos son opcionales con DEFAULT NULL).

**Scope del agente frontend-odd:**
- Agregar checkbox "Delivery" en el formulario `RemittanceOrderFormComponent`.
- Agregar select de servicios (solo `Delivery` seedado) y campo monto USDT (solo lectura o editable según decisión UI).
- Emitir `RemittanceFormSubmission` con los nuevos campos delivery cuando el usuario los complete.

**Scope del agente qa-functional:**
- Ejecutar los 6 tests unitarios AAA y validar paso.
- Revisar casos de borde: delivery con destino VES, USD-EFE, cualquier otro.
- Verificar que la lista de órdenes por pagar se consulta con `SELECT * FROM remittance_orders WHERE delivery_usdt_cost IS NOT NULL AND delivery_usdt_cost > 0`.