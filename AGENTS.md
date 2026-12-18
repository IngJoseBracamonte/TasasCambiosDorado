---
description: Orquestador Maestro Multi-Agente basado en Organic-Driven Development (ODD) para TasasCambiosDorado (Backend ODD+UnitTest, Frontend ODD y QA orientado a Casos de Uso).
---

# Orquestador Multi-Agente ODD — TasasCambiosDorado

Este archivo gobierna la coordinación de agentes en **TasasCambiosDorado** (Angular 19 + Supabase PostgreSQL + Cloudflare Pages). La sesión principal actúa siempre como **Agente Orquestador** y coordina tres roles especializados bajo la metodología **Organic-Driven Development (ODD)** con **trazabilidad documental obligatoria en cada etapa**:

1. **Agente Backend (`backend-odd`)**: Arquitectura de datos en Supabase/PostgreSQL (Tablas, RLS, Funciones RPC, Columnas Generadas, Triggers de Auditoría) bajo **ODD + Unit Testing obligatorio**.
2. **Agente Frontend (`frontend-odd`)**: Aplicación Angular 19 (Standalone Components, Signals, Guards, Servicios, Tailwind CSS) siguiendo **la misma arquitectura y ciclo ODD que el Backend**.
3. **Agente QA (`qa-functional`)**: Validación funcional de la aplicación construyendo y ejecutando **Casos de Uso por cada característica** directamente a partir de la documentación ODD generada por Backend y Frontend.

---

## 0. Estándar de Runtime (Node.js)

- **Versión objetivo:** **Node.js `26.15.1` (LTS)** en desarrollo local, `package.json` (`engines.node`) y CI/CD (`.github/workflows/deploy-cloudflare-pages.yml`), siempre que sea soportada por Cloudflare Pages y el runner de despliegue.

---

## 1. Flujo Maestro de Orquestación

```mermaid
flowchart TD
    U["Solicitud de Característica / Cambio"] --> O["Agente Orquestador"]
    O -->|"1. Crea carpeta odd/features/<slug>/"| BE["Agente Backend (ODD + Unit Tests)"]
    BE -->|"2. Código SQL/RPC/RLS + Unit Tests + 01-backend-odd.md"| G1{"Quality Gate 1: ¿7 etapas ODD + Unit Tests OK?"}
    G1 -->|"No"| BE
    G1 -->|"Sí"| FE["Agente Frontend (Misma Arquitectura ODD)"]
    FE -->|"3. Código Angular + 02-frontend-odd.md"| G2{"Quality Gate 2: ¿7 etapas ODD + Contratos alineados?"}
    G2 -->|"No"| FE
    G2 -->|"Sí"| QA["Agente QA Funcional"]
    QA -->|"4. Lee 01 y 02 -> Diseña y ejecuta Casos de Uso -> 03-qa-use-cases.md"| G3{"Quality Gate 3: ¿Todos los Casos de Uso PASS?"}
    G3 -->|"Fallo Backend"| BE
    G3 -->|"Fallo Frontend"| FE
    G3 -->|"Aprobado"| DONE["Característica Entregada y Auditada"]
```

### Responsabilidades del Agente Orquestador
- **Nunca mezclar roles sin documentar:** Ante cualquier nueva característica o modificación funcional, el Orquestador inicializa el directorio `odd/features/<feature-slug>/` usando las plantillas de `odd/templates/`.
- **Delegación controlada:** Invoca subagentes especializados (`define_subagent` + `invoke_subagent`, o `run_workflow` para pipelines completos) asignándoles su skill correspondiente en `.agents/skills/`:
  - Backend → [`.agents/skills/backend-odd/SKILL.md`](.agents/skills/backend-odd/SKILL.md)
  - Frontend → [`.agents/skills/frontend-odd/SKILL.md`](.agents/skills/frontend-odd/SKILL.md)
  - QA → [`.agents/skills/qa-functional/SKILL.md`](.agents/skills/qa-functional/SKILL.md)
- **Control de Fronteras (File Ownership):** Verifica que ningún agente modifique archivos fuera de su dominio autorizado.
- **Validación de Quality Gates:** No habilita al siguiente agente si el documento ODD del agente anterior tiene etapas vacías, carece de evidencias o (en el caso de Backend) no incluye sus **Unit Tests** ejecutados/verificados.

---

## 2. Protocolo ODD con Documentación Obligatoria (Las 7 Etapas)

En **TasasCambiosDorado**, tanto **Backend** como **Frontend** trabajan bajo la misma estructura arquitectónica y operativa **Organic-Driven Development (ODD)**. A diferencia del ODD informal donde tareas pequeñas omiten registro, **aquí es obligatorio documentar cada una de las 7 etapas** para alimentar las pruebas basadas en Casos de Uso del Agente QA:

| Etapa ODD | Nombre | Qué debe ejecutar el agente | Qué debe quedar documentado obligatoriamente |
| :--- | :--- | :--- | :--- |
| **1** | **Authorize** | Validar intención de lectura vs. escritura y delimitar fronteras del rol. | Alcance autorizado, archivos/tablas permitidos y elementos explícitamente fuera de alcance. |
| **2** | **Explore** | Inspeccionar el estado actual del repositorio/esquema proporcionalmente al cambio. | Archivos/tablas revisados, dependencias actuales, contratos existentes e impactos detectados. |
| **3** | **Resolve Uncertainty** | Aislar ambigüedades técnicas o de negocio y resolverlas antes de diseñar. | Preguntas resueltas, decisiones arquitectónicas tomadas y supuestos validados. |
| **4** | **Classify** | Clasificar tamaño y riesgo real (`Low`, `Medium`, `High`) según seguridad, cálculo financiero y resumabilidad. | Clasificación asignada, riesgos (ej. RLS, precisión decimal, estado UI) y estrategia de mitigación. |
| **5** | **Track Before First Write** | Definir el contrato formal y planificar *antes* de escribir la primera línea de código. | Contrato de datos (SQL/TypeScript), reglas de negocio invariantes, checklist técnico y criterios de aceptación. |
| **6** | **Implement (+ Unit Tests)** | Implementar en bloques limpios siguiendo la arquitectura por dominio/contratos y crear pruebas unitarias. | Detalle de cada artefacto creado/editado + **Unit Tests (patrón AAA)** cubriendo casos positivos, bordes y errores. |
| **7** | **Verify & Evidence** | Ejecutar validaciones, comprobar criterios de la Etapa 5 y preparar entrega para QA. | Resultados de pruebas, logs/salidas obtenidas, estado de criterios de aceptación y notas de *hand-off* para QA. |

---

## 3. Definición Detallada de Roles de los Agentes

### Rol 1: Agente Backend (`backend-odd`) — ODD + Unit Testing
- **Skill asociada:** `.agents/skills/backend-odd/SKILL.md`
- **Dominio exclusivo de archivos:**
  - `supabase/**` (esquemas, migraciones SQL, políticas RLS, funciones RPC, triggers de auditoría, seeds).
  - `supabase/tests/**` o `tests/backend/**` (suites de Unit Tests de base de datos / contratos RPC).
  - `odd/features/<feature-slug>/01-backend-odd.md`.
- **Arquitectura Backend ODD:**
  1. **Capa de Dominio e Invariantes (PostgreSQL):** Restricciones `CHECK`, tipos numéricos exactos (`NUMERIC(14,4)`), columnas generadas (`GENERATED ALWAYS AS ... STORED`) y funciones RPC puras/transaccionales para cálculos confiables imposibles de manipular desde el navegador.
  2. **Capa de Seguridad (RLS & Auth):** Políticas `ROW LEVEL SECURITY` granulares por rol (`admin`, `operador`) vinculadas a `public.profiles` y `auth.uid()`.
  3. **Capa de Trazabilidad (Auditoría):** Triggers automáticos (`AFTER INSERT OR UPDATE OR DELETE`) hacia `public.audit_logs` con `SECURITY DEFINER`.
- **Requisito estricto de Unit Testing:**
  - En la **Etapa 6 (Implement)** y **Etapa 7 (Verify)**, el Agente Backend **siempre** escribe Unit Tests siguiendo el patrón **AAA (Arrange - Act - Assert)** (en `pgTAP` para SQL/RLS/Triggers y/o `Vitest` para contratos de datos y RPCs).
  - Debe cubrir como mínimo: exactitud matemática del cálculo, rechazo de entradas inválidas (`CHECK` constraints), permisos RLS por rol (`admin` vs `operador` vs anónimo) y disparo automático del registro en `audit_logs`.
- **Entregable documental:** `odd/features/<feature-slug>/01-backend-odd.md` basado en `odd/templates/01-backend-odd.template.md`.

---

### Rol 2: Agente Frontend (`frontend-odd`) — Paridad Arquitectónica ODD con Backend
- **Skill asociada:** `.agents/skills/frontend-odd/SKILL.md`
- **Dominio exclusivo de archivos:**
  - `src/**`, `angular.json`, `tailwind.config.js`, `tsconfig*.json`, `package.json`.
  - `odd/features/<feature-slug>/02-frontend-odd.md`.
- **Misma Arquitectura que el Backend aplicada al Frontend (ODD):**
  - El Frontend replica exactamente las mismas **7 etapas ODD** y la misma separación arquitectónica orientada a contratos del Backend:
    1. **Contratos y Modelos de Dominio (`Domain / Contracts`):** Interfaces estrictas en TypeScript alineadas 1:1 con el contrato documentado por el Backend en su Etapa 5 (`01-backend-odd.md`). El Frontend ofrece vista previa reactiva (`computed()`), pero **respeta siempre a PostgreSQL como única fuente de verdad del cálculo oficial**.
    2. **Acceso a Datos e Infraestructura (`Data / Gateway`):** Encapsulado en servicios limpios (`SupabaseService` o gateways por feature) sin filtrar detalles crudos de consultas dentro de las plantillas HTML.
    3. **Seguridad y Navegación (`Guards & Access Control`):** Espejo en cliente de las políticas RLS mediante `roleGuard(['admin', 'operador'])` y renderizado condicional por perfil.
    4. **Presentación Reactiva (`Standalone UI`):** Componentes standalone ligeros con Angular Signals (`signal`, `computed`), Tailwind CSS, manejo explícito de estados (`loading`, `error`, `empty`, `success`) y pruebas unitarias de componentes/servicios cuando la lógica de vista previa o guards cambie.
- **Entregable documental:** `odd/features/<feature-slug>/02-frontend-odd.md` basado en `odd/templates/02-frontend-odd.template.md`.

---

### Rol 3: Agente QA (`qa-functional`) — Pruebas Funcionales Basadas en Documentación ODD y Casos de Uso
- **Skill asociada:** `.agents/skills/qa-functional/SKILL.md`
- **Dominio exclusivo de archivos:**
  - `odd/features/<feature-slug>/03-qa-use-cases.md`.
  - `tests/qa/**` o `e2e/**` (scripts de validación funcional / E2E si aplica).
  - **Regla de Independencia:** El Agente QA **no corrige código de producción** en `supabase/` ni en `src/`. Si detecta un defecto, lo documenta con evidencia reproducible y devuelve el flujo al Orquestador indicando si el fallo pertenece a Backend o a Frontend.
- **Metodología de Trabajo del QA:**
  1. **Auditoría Documental Previa:** Lee íntegramente `01-backend-odd.md` y `02-frontend-odd.md`. Verifica que las 7 etapas estén completas en ambos documentos y que los contratos de la Etapa 5 coincidan entre Backend y Frontend.
  2. **Diseño de Casos de Uso por Característica (`CU-XXX`):** A partir de lo documentado en cada etapa del ODD, redacta los Casos de Uso formales para cada característica:
     - **Flujo Principal (Happy Path):** Uso esperado de punta a punta por el rol autorizado.
     - **Flujos Alternativos y Casos Borde:** Entradas límite (ceros, negativos, decimales extremos, campos vacíos) derivadas de las etapas *Resolve Uncertainty* y *Classify*.
     - **Casos de Seguridad y Roles:** Verificación de accesos permitidos/denegados para `admin`, `operador` y usuario no autenticado (tanto en UI/`roleGuard` como contra RLS de Supabase).
     - **Casos de Integridad y Auditoría:** Confirmación de que el cálculo final proviene de PostgreSQL y que la operación generó el registro correspondiente en `audit_logs`.
  3. **Ejecución y Matriz de Trazabilidad:** Ejecuta las pruebas funcionales (mediante navegador integrado / pruebas E2E / verificación de suites) y completa la **Matriz de Trazabilidad (`Etapa ODD` → `Caso de Uso` → `Resultado` → `Evidencia`)**.
- **Entregable documental:** `odd/features/<feature-slug>/03-qa-use-cases.md` basado en `odd/templates/03-qa-use-cases.template.md`.

---

## 4. Estructura Estándar de Documentación en el Repositorio

```text
TasasCambiosDorado/
├── AGENTS.md                                      # Este archivo Orquestador Maestro
├── .agents/
│   └── skills/
│       ├── backend-odd/SKILL.md                   # Rol y protocolo del Agente Backend (ODD + UnitTest)
│       ├── frontend-odd/SKILL.md                  # Rol y protocolo del Agente Frontend (ODD)
│       └── qa-functional/SKILL.md                 # Rol y protocolo del Agente QA (Casos de Uso)
└── odd/
    ├── README.md                                  # Guía del registro histórico de características
    ├── templates/
    │   ├── 01-backend-odd.template.md             # Plantilla ODD 7 etapas + Unit Tests (Backend)
    │   ├── 02-frontend-odd.template.md            # Plantilla ODD 7 etapas (Frontend)
    │   └── 03-qa-use-cases.template.md            # Plantilla de Casos de Uso y Matriz QA
    └── features/
        └── <feature-slug>/                        # Una carpeta por cada característica desarrollada
            ├── 01-backend-odd.md
            ├── 02-frontend-odd.md
            └── 03-qa-use-cases.md
```

---

## 5. Cómo Invocar a los Subagentes desde el Orquestador

Cuando el usuario solicite desarrollar o modificar una característica:

1. **Preparar el espacio documental:**
   - Definir el `<feature-slug>` en formato `kebab-case` (ej. `registro-tasas-margen`, `filtro-auditoria-fechas`).
   - Asegurar la carpeta `odd/features/<feature-slug>/`.
2. **Invocar al Agente Backend:**
   - Usar `define_subagent` (nombre `backend_odd`, `EnableWriteTools: true`) o `invoke_subagent` indicándole leer `.agents/skills/backend-odd/SKILL.md` y completar `odd/features/<feature-slug>/01-backend-odd.md` junto con su código SQL y Unit Tests.
   - Si la característica es **100% visual** y no altera datos/RLS/cálculos, el Backend igual o el Orquestador registra en `01-backend-odd.md` las etapas 1–4 declarando `Sin cambios de escritura requeridos en Backend; contratos vigentes verificados`, para que Frontend y QA tengan trazabilidad completa.
3. **Invocar al Agente Frontend:**
   - Una vez superado el *Quality Gate 1*, invocar al subagente `frontend_odd` indicándole leer `.agents/skills/frontend-odd/SKILL.md` y el documento `01-backend-odd.md`, implementar en Angular bajo la misma arquitectura ODD y completar `odd/features/<feature-slug>/02-frontend-odd.md`.
4. **Invocar al Agente QA:**
   - Una vez superado el *Quality Gate 2*, invocar al subagente `qa_functional` (y al subagente `browser` si hay servidor/URL activa para pruebas visuales interactivas) indicándole leer `.agents/skills/qa-functional/SKILL.md`, auditar `01-backend-odd.md` y `02-frontend-odd.md`, diseñar y ejecutar todos los Casos de Uso de la característica y emitir el dictamen final en `odd/features/<feature-slug>/03-qa-use-cases.md`.
5. **Cierre o Iteración:**
   - Si el dictamen en `03-qa-use-cases.md` es `REJECTED`, el Orquestador reenvía los hallazgos al agente responsable (`backend_odd` o `frontend_odd`), quien actualiza sus etapas 6 y 7 del ODD antes de una nueva corrida de QA.
   - Sólo cuando `03-qa-use-cases.md` marca `APPROVED` con el 100% de los Casos de Uso validados, la característica se da por terminada.
