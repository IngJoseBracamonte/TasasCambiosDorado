# TasasCambiosDorado

Sistema de gestión y cálculo de tasas de cambio con auditoría automática, construido con **Angular** + **Supabase** + **Cloudflare Pages**.

## Stack

- **Frontend:** Angular (Standalone Components) + Tailwind CSS, desplegado en **Cloudflare Pages**.
- **Backend / DB / Auth:** **Supabase** (PostgreSQL + Auth + RLS + Triggers de auditoría + RPC/Columnas generadas).

## Estructura del Proyecto

- `AGENTS.md`: **Orquestador Maestro Multi-Agente** bajo **Organic-Driven Development (ODD)** con las 7 etapas documentadas (`Authorize`, `Explore`, `Resolve Uncertainty`, `Classify`, `Track Before First Write`, `Implement`, `Verify & Evidence`).
- `.agents/skills/`: Perfiles operativos especializados por rol:
  - `backend-odd/SKILL.md`: Agente Backend (Supabase/PostgreSQL) con **ODD + Unit Testing (AAA)** obligatorio.
  - `frontend-odd/SKILL.md`: Agente Frontend (Angular 19) con **paridad arquitectónica ODD** respecto al Backend.
  - `qa-functional/SKILL.md`: Agente QA Funcional que audita la documentación ODD y diseña/ejecuta **Casos de Uso (`CU-XXX`)** por característica.
- `odd/`: Plantillas (`odd/templates/`) e historial por característica (`odd/features/<feature-slug>/`).
- `supabase/schema.sql`: Script SQL completo con tablas (`profiles`, `exchange_rates`, `audit_logs`), políticas RLS, columna generada de cálculo y trigger de auditoría automática.
- `src/app/services/supabase.service.ts`: Servicio único para autenticación, consultas y llamadas RPC a Supabase.
- `src/app/guards/role.guard.ts`: Guard de rutas basado en el rol del usuario (`admin`, `operador`).
- `src/app/pages/`:
  - `login/`: Inicio de sesión con Supabase Auth.
  - `dashboard/`: Formulario de registro con vista previa de cálculo en vivo.
  - `audit/`: Tabla de historial y auditoría (visible según rol).

## Configuración y despliegue

1. **Supabase:**
   - Crea un proyecto en **US East (North Virginia)**.
   - En un proyecto nuevo, ejecuta `supabase/schema.sql` en el **SQL Editor**. Es el esquema consolidado e incluye las migraciones versionadas.
   - En un proyecto existente, aplica únicamente las migraciones pendientes en orden; no vuelvas a ejecutar el esquema consolidado sobre datos reales.
   - La migración 10 crea las tablas de configuración del tablero de tasas, pero no inventa márgenes ni tramos comerciales. Antes de habilitar `/tasas`, carga en `rate_board_configs` y `rate_board_barinas` los valores aprobados por el negocio.
   - No incluyas credenciales de servicio en el frontend ni en el workflow. Las migraciones se aplican de forma controlada en Supabase antes de publicar la versión frontend.

2. **Variables de entorno:**
   - Actualiza `src/environments/environment.ts` y `src/environments/environment.prod.ts` con tu `supabaseUrl` y `supabaseAnonKey`.

3. **Desarrollo local:**
   ```bash
   npm ci
   npm start
   ```

4. **Despliegue en Cloudflare Pages:**
   - Configura los secretos `CLOUDFLARE_API_TOKEN` y `CLOUDFLARE_ACCOUNT_ID` en GitHub Actions.
   - El workflow ejecuta `npm ci`, `npm run build` y `npm audit --omit=dev` en los Pull Requests hacia `main`; solo despliega a Cloudflare Pages tras un push a `main` o una ejecución manual desde `main`, y si la auditoría de dependencias pasa.
   - Build output directory: `dist/tasas-cambios-dorado/browser`.
