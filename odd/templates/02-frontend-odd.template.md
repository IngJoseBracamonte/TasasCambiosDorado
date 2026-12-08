# [Frontend ODD] — <Nombre de la Característica>

- **Feature Slug:** `<feature-slug>`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `YYYY-MM-DD`
- **Estado:** `DRAFT` | `READY_FOR_QA` | `FIX_REQUIRED`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE` | `READ_ONLY`
- **Archivos y rutas Angular autorizados a tocar:**
  - `src/app/services/...`
  - `src/app/guards/...`
  - `src/app/pages/...`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`) y reporte QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - *(contratos SQL/RPC y matriz RLS confirmados desde la Etapa 5 del Backend)*
- **Estado actual de componentes, guards y servicios Angular:**
  - *(archivos inspeccionados e impactos en rutas o estado reactivo)*

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. *(ej. ¿Cómo se informa al usuario que la vista previa local es referencial y PostgreSQL calcula la tasa oficial?)*
- **Decisiones tomadas:**
  1. *(decisión documentada)*

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `Low` | `Medium` | `High`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** *(detalle)*
  - **Control de Acceso en Rutas (`roleGuard`):** *(detalle)*
  - **Reactividad y Estados UI (`Signals`):** *(detalle)*

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
// Interfaces TypeScript alineadas 1:1 con Stage 5 de 01-backend-odd.md
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- **Servicio(s) y métodos:** *(ej. `SupabaseService.<metodo>(...)`)*

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/...` | `<Componente>` | `admin`, `operador` | Redirige a `/login` o `/dashboard` |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:** *(estado local y cálculo en vivo)*
- **Estados obligatorios cubiertos:**
  - `loading`: *(indicador visual y bloqueo de doble envío)*
  - `error`: *(mensaje claro ante error de validación o RLS)*
  - `empty`: *(estado vacío cuando no hay registros)*
  - `success / data`: *(actualización reactiva con el dato retornado por PostgreSQL)*

### 5.5 Criterios de Aceptación Frontend
- [ ] **CA-FE-01:** *(criterio medible de formulario / vista previa reactiva)*
- [ ] **CA-FE-02:** *(criterio medible de protección por rol y navegación)*
- [ ] **CA-FE-03:** *(criterio medible de manejo de estados `loading` / `error` / `data`)*

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Servicios (`src/app/services/`):** *(detalle)*
- **Cambios en Guards / Rutas (`src/app/guards/`, `app.routes.ts`):** *(detalle)*
- **Cambios en Componentes Standalone (`src/app/pages/`):** *(detalle)*
- **Pruebas Unitarias de Cliente (`*.spec.ts`, si aplica):** *(detalle en patrón AAA)*

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas (`ng build` / chequeo de tipos / tests):**
  ```bash
  # Comandos ejecutados y salida
  ```
- **Evidencias de cumplimiento de CA-FE-01..N:**
  - *(detalle)*
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:** *(lista concreta)*
  - **Campos, validaciones y mensajes de error esperados:** *(lista concreta)*
