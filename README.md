# TasasCambiosDorado

Sistema de gestión y cálculo de tasas de cambio con auditoría automática, construido con **Angular** + **Supabase** + **Cloudflare Pages**.

## Stack

- **Frontend:** Angular (Standalone Components) + Tailwind CSS, desplegado en **Cloudflare Pages**.
- **Backend / DB / Auth:** **Supabase** (PostgreSQL + Auth + RLS + Triggers de auditoría + RPC/Columnas generadas).

## Estructura del Proyecto

- `supabase/schema.sql`: Script SQL completo con tablas (`profiles`, `exchange_rates`, `audit_logs`), políticas RLS, función de cálculo y trigger de auditoría automática.
- `src/app/services/supabase.service.ts`: Servicio único para autenticación, consultas y llamadas RPC a Supabase.
- `src/app/guards/role.guard.ts`: Guard de rutas basado en el rol del usuario (`admin`, `operador`).
- `src/app/pages/`:
  - `login/`: Inicio de sesión con Supabase Auth.
  - `dashboard/`: Formulario de registro con vista previa de cálculo en vivo.
  - `audit/`: Tabla de historial y auditoría (visible según rol).

## Configuración rápida

1. **Supabase:**
   - Crea un proyecto en **US East (North Virginia)**.
   - Ejecuta el contenido de `supabase/schema.sql` en el **SQL Editor**.
   - Configura un ping automático cada 5 días (ej. con `cron-job.org` o `UptimeRobot`) hacia tu endpoint REST de Supabase para evitar pausas por inactividad en el Free Tier.

2. **Variables de entorno:**
   - Actualiza `src/environments/environment.ts` y `src/environments/environment.prod.ts` con tu `supabaseUrl` y `supabaseAnonKey`.

3. **Desarrollo local:**
   ```bash
   npm install
   npm start
   ```

4. **Despliegue en Cloudflare Pages:**
   - Conecta este repositorio en Cloudflare Pages.
   - Build command: `npm run build`
   - Build output directory: `dist/tasas-cambios-dorado/browser`
