# [QA Funcional & Casos de Uso] — <Nombre de la Característica>

- **Feature Slug:** `<feature-slug>`
- **Agente Responsable:** `qa-functional`
- **Documentos Auditados:**
  - Backend: [`01-backend-odd.md`](./01-backend-odd.md)
  - Frontend: [`02-frontend-odd.md`](./02-frontend-odd.md)
- **Fecha:** `YYYY-MM-DD`
- **Dictamen Final:** `PENDING` | `APPROVED` | `REJECTED`

---

## 1. Auditoría de Completitud Documental ODD (Quality Gate de Entrada)

| Verificación | Backend (`01-backend-odd.md`) | Frontend (`02-frontend-odd.md`) | Observaciones |
| :--- | :---: | :---: | :--- |
| Stage 1 (Authorize) documentado | Sí / No | Sí / No | |
| Stage 2 (Explore) documentado | Sí / No | Sí / No | |
| Stage 3 (Resolve Uncertainty) documentado | Sí / No | Sí / No | |
| Stage 4 (Classify) documentado | Sí / No | Sí / No | |
| Stage 5 (Track / Contratos) documentado y alineado 1:1 | Sí / No | Sí / No | |
| Stage 6 (Implement + **Unit Tests AAA** en Backend) | Sí / No | Sí / No | |
| Stage 7 (Verify & Evidence) completo | Sí / No | Sí / No | |

---

## 2. Catálogo de Casos de Uso de la Característica

> Cada Caso de Uso se deriva explícitamente de lo documentado en las etapas ODD de Backend y Frontend.

### CU-01: <Título — Flujo Principal / Happy Path>
- **Origen ODD:** `01-backend-odd.md` (Stage 5, `CA-BE-01`) + `02-frontend-odd.md` (Stage 5, `CA-FE-01`)
- **Actor / Rol:** `operador` o `admin`
- **Precondiciones:** *(estado inicial requerido)*
- **Pasos de Ejecución:**
  1. *(paso 1)*
  2. *(paso 2)*
  3. *(paso 3)*
- **Resultado Esperado:** *(comportamiento UI + cálculo persistido en PostgreSQL)*
- **Resultado Obtenido:** *(evidencia real observada)*
- **Estado:** `PASS` | `FAIL` | `BLOCKED`

---

### CU-02: <Título — Caso Borde / Validación de Entradas Inválidas>
- **Origen ODD:** `01-backend-odd.md` (Stage 3 & 6, `UT-BE-02`) + `02-frontend-odd.md` (Stage 3 & 5.4)
- **Actor / Rol:** `operador`
- **Precondiciones:** *(estado inicial)*
- **Pasos de Ejecución:**
  1. *(intentar enviar valor 0, negativo, vacío o fuera de rango)*
- **Resultado Esperado:** *(bloqueo en formulario y rechazo garantizado por `CHECK` constraint en PostgreSQL)*
- **Resultado Obtenido:** *(evidencia)*
- **Estado:** `PASS` | `FAIL` | `BLOCKED`

---

### CU-03: <Título — Seguridad por Rol (`admin` vs `operador` vs anónimo)>
- **Origen ODD:** `01-backend-odd.md` (Stage 5.2 RLS, `UT-BE-03`) + `02-frontend-odd.md` (Stage 5.3 `roleGuard`)
- **Actor / Rol:** `operador` / `anónimo`
- **Precondiciones:** *(sesión activa como `operador` o sin sesión)*
- **Pasos de Ejecución:**
  1. *(intentar navegar a ruta restringida como `/audit` o consultar tabla restringida)*
- **Resultado Esperado:** *(redirección por `roleGuard` en Angular y cero filas/denegación por política RLS en Supabase)*
- **Resultado Obtenido:** *(evidencia)*
- **Estado:** `PASS` | `FAIL` | `BLOCKED`

---

### CU-04: <Título — Integridad del Cálculo en Servidor y Trazabilidad en Auditoría>
- **Origen ODD:** `01-backend-odd.md` (Stage 5.1 & 6, `UT-BE-01`, `UT-BE-04`) + `02-frontend-odd.md` (Stage 5.4)
- **Actor / Rol:** `admin`
- **Precondiciones:** *(sesión activa como `admin`)*
- **Pasos de Ejecución:**
  1. *(registrar/modificar tasa en `/dashboard` verificando vista previa en vivo)*
  2. *(comprobar valor oficial `final_rate` retornado desde PostgreSQL)*
  3. *(abrir `/audit` y verificar la fila creada en `audit_logs`)*
- **Resultado Esperado:** *(coincidencia exacta del cálculo a 4 decimales y log automático con `user_id`, `tabla`, `accion` y `datos_nuevos` JSONB)*
- **Resultado Obtenido:** *(evidencia)*
- **Estado:** `PASS` | `FAIL` | `BLOCKED`

---

## 3. Matriz de Trazabilidad ODD ↔ Casos de Uso QA

| ID Caso de Uso | Etapa / Criterio Backend | Etapa / Criterio Frontend | Categoría | Estado Final | Evidencia |
| :--- | :--- | :--- | :--- | :---: | :--- |
| `CU-01` | Stage 5 (`CA-BE-01`) | Stage 5 (`CA-FE-01`) | Funcional (Happy Path) | `PASS`/`FAIL` | *(detalle)* |
| `CU-02` | Stage 3 & 6 (`UT-BE-02`) | Stage 3 & 5.4 (`CA-FE-03`) | Bordes y Validaciones | `PASS`/`FAIL` | *(detalle)* |
| `CU-03` | Stage 5.2 (`CA-BE-02`) | Stage 5.3 (`CA-FE-02`) | Seguridad (Guards + RLS) | `PASS`/`FAIL` | *(detalle)* |
| `CU-04` | Stage 6 (`UT-BE-01`, `UT-BE-04`) | Stage 5.4 & 7 | Integridad y Auditoría | `PASS`/`FAIL` | *(detalle)* |

---

## 4. Dictamen Final y Acciones Correctivas

- **Veredicto:** `APPROVED` | `REJECTED`
- **Defectos encontrados (si `REJECTED`):**
  - **[BUG-01]** *(Rol asignado: `Backend` | `Frontend`)* — *(Descripción, Caso de Uso afectado y pasos exactos de reproducción)*
