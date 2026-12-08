# [Backend ODD + Unit Tests] — <Nombre de la Característica>

- **Feature Slug:** `<feature-slug>`
- **Agente Responsable:** `backend-odd`
- **Fecha:** `YYYY-MM-DD`
- **Estado:** `DRAFT` | `READY_FOR_FRONTEND` | `FIX_REQUIRED`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE` | `READ_ONLY`
- **Tablas / Funciones / Triggers autorizados a tocar:**
  - `public.<tabla_o_funcion>`
- **Archivos autorizados:**
  - `supabase/...`
  - `supabase/tests/<feature-slug>.test.sql`
- **Fuera de alcance explícito:**
  - Código Angular (`src/**`) y artefactos de QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración del Estado Actual)
- **Archivos y objetos inspeccionados:**
  - `supabase/schema.sql`: *(resumen del estado actual relevante)*
- **Dependencias e invariantes detectadas:**
  - *(ej. relación con `public.profiles`, políticas RLS vigentes, triggers existentes en `audit_logs`)*

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres)
- **Dudas técnicas o de negocio identificadas:**
  1. *(ej. ¿Cómo se redondea el cálculo y cuál es el rango válido de `margin_percent`?)*
- **Decisiones tomadas y validadas:**
  1. *(ej. Precisión `NUMERIC(14,4)` con `ROUND(..., 4)` en PostgreSQL)*

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo)
- **Nivel de Riesgo:** `Low` | `Medium` | `High`
- **Impacto evaluado:**
  - **Financiero / Cálculo:** *(detalle)*
  - **Seguridad / RLS:** *(detalle)*
  - **Auditoría / Trazabilidad:** *(detalle)*
- **Estrategia de mitigación / Rollback:**
  - *(cómo revertir o reanudar de forma segura)*

---

## Stage 5 — Track Before First Write (Contrato Formal Pre-Escritura)

### 5.1 Contrato de Datos / RPC para el Frontend
| Objeto SQL (Tabla / RPC) | Campo / Parámetro | Tipo PostgreSQL | Regla / Restricción | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `public.<objeto>` | `<campo>` | `NUMERIC(14,4)` | `NOT NULL CHECK (...)` | *(descripción)* |

### 5.2 Matriz de Seguridad RLS
| Rol | `SELECT` | `INSERT` | `UPDATE` | `DELETE` | Condición RLS |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `admin` | Sí/No | Sí/No | Sí/No | Sí/No | *(política)* |
| `operador` | Sí/No | Sí/No | Sí/No | Sí/No | *(política)* |
| `anon` | No | No | No | No | Bloqueado por RLS |

### 5.3 Criterios de Aceptación Backend
- [ ] **CA-BE-01:** *(criterio medible de dominio/cálculo)*
- [ ] **CA-BE-02:** *(criterio medible de seguridad RLS)*
- [ ] **CA-BE-03:** *(criterio medible de registro automático en `audit_logs`)*

---

## Stage 6 — Implement + Unit Testing (Patrón AAA)

### 6.1 Cambios Implementados por Capa Arquitectónica
- **Capa de Dominio e Invariantes:** *(tablas, constraints, columnas generadas o RPCs)*
- **Capa de Seguridad (RLS):** *(políticas creadas o ajustadas)*
- **Capa de Auditoría (Triggers):** *(triggers conectados a `public.audit_logs`)*

### 6.2 Catálogo de Unit Tests Creados (Obligatorio)
Archivo(s) de pruebas: `supabase/tests/<feature-slug>.test.sql` (y/o `tests/backend/<feature-slug>.spec.ts`)

| ID Test | Nombre del Test Unitario | Arrange (Contexto) | Act (Acción) | Assert (Verificación) |
| :--- | :--- | :--- | :--- | :--- |
| `UT-BE-01` | `should_calculate_exact_final_rate` | *(datos semilla)* | *(INSERT / RPC)* | *(valor exacto esperado)* |
| `UT-BE-02` | `should_reject_invalid_input_constraint` | *(entrada inválida)* | *(INSERT / RPC)* | *(error CHECK capturado)* |
| `UT-BE-03` | `should_enforce_rls_by_role` | *(sesión operador/anon)* | *(SELECT / INSERT)* | *(permitido o denegado)* |
| `UT-BE-04` | `should_append_audit_log_on_mutation` | *(usuario autenticado)* | *(INSERT / UPDATE / DELETE)* | *(fila creada en `audit_logs`)* |

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off)
- **Comandos de prueba ejecutados:**
  ```bash
  # Comando ejecutado para correr los Unit Tests
  ```
- **Resultados y Evidencias:**
  - *(resumen de salida de los Unit Tests y cumplimiento de CA-BE-01..N)*
- **Hand-off para Frontend (`frontend-odd`) y QA (`qa-functional`):**
  - **Contrato listo para consumir:** *(resumen de endpoints/tablas)*
  - **Puntos críticos que QA debe ejercitar en Casos de Uso:** *(bordes, roles y auditoría)*
