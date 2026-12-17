# [Frontend ODD] — Auditoría Financiera, Ingresos y Producción

- **Feature Slug:** `10-produccion-integridad-auditoria-ingresos`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-16`
- **Estado:** `IMPLEMENTED_PENDING_SECURITY_REMEDIATION`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Archivos autorizados:**
  - `src/app/app.routes.ts`, `src/app/app.component.ts`
  - `src/app/models/accounting.models.ts`, `src/app/services/supabase.service.ts`
  - `src/app/pages/rentabilidad/rentabilidad.component.ts`
  - `src/app/pages/caja/caja.component.ts`, `src/app/pages/tasas/tasas.component.ts`
  - `.github/workflows/deploy-cloudflare-pages.yml`, `package.json`, `package-lock.json`, `README.md`
  - `odd/features/10-produccion-integridad-auditoria-ingresos/02-frontend-odd.md`

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- `RentabilidadComponent` fue modificado para intentar escribir directamente en tablas/vistas de reporte, acceder al cliente privado de Supabase y usar campos de evento sin tipado. Las vistas son calculadas y no deben recibir `upsert`.
- La ruta `/rentabilidad` y su enlace de navegación solo admiten `admin`.
- `CajaComponent` permite intentar borrar cualquier movimiento; el servicio llama una RPC de borrado físico que no existe en el esquema versionado.
- El tablero `/tasas` guarda por RPC sin motivo obligatorio; las tasas adicionales usan upsert directo.
- `SupabaseService` es el único gateway y ya tiene DTOs/RPCs para editar movimientos y órdenes.
- El pipeline existente publica en Cloudflare Pages, pero usa `npm install` y no corre en Pull Requests.

---

## Stage 3 — Resolve Uncertainty (UX / Estado)
- Se conserva el modelo actual de cobros de remesas inversas.
- El reporte es de solo lectura para todos; Control/Admin pueden modificar datos fuente desde los controles correspondientes. Nunca se editarán directamente resultados de vistas.
- En Caja, solo ingresos `AJUSTE` o `ENTRADA_JEFE` sin `order_id` muestran **Anular ingreso**; el motivo es obligatorio. Órdenes, cobros y conversiones P2P quedan protegidos.
- Cambios a filas de cortes cerrados se permiten a Control/Admin, con advertencia de que el snapshot histórico no cambia y con auditoría obligatoria.
- El tablero de tasas exige motivo para cada guardado; los errores del RPC se muestran explícitamente.
- Cloudflare Pages sigue siendo el host del frontend; las migraciones Supabase se aplican antes del frontend, fuera del workflow público que no debe tener credenciales privilegiadas.

---

## Stage 4 — Classify (Clasificación)
- **Nivel de Riesgo:** `High`.
- La seguridad depende del guard solo como UX; las autorizaciones efectivas y auditoría ocurren en las RPC/RLS de PostgreSQL.
- La UI conserva `loading`, `error`, `empty` y `success`; montos y tasas RATE validan valores finitos positivos, mientras tarifas/porcentajes permiten cero y rechazan negativos.

---

## Stage 5 — Track Before First Write (Diseño Pre-Escritura)

### 5.1 Contratos TypeScript
- `SoftDeleteCashIncomeDto`: `{ p_entry_id: string; p_reason: string }`.
- `ReportingCutoff`: `{ id: string; name: string; start_date: string; end_date: string; status: CutoffStatus }`.
- `saveRateBoard(..., reason: string)` y `upsertDailyRate(..., reason: string)` exigen motivo no vacío.
- `OrderProfitability` permanece como resultado de lectura; los montos de origen/destino y el valor `bot_quote_value` de cualquier modo se editan por `updateRemittanceOrder`.
- `CashLedgerEntry` mapea `deleted_at`, `deleted_by`, `deleted_reason`; las consultas normales excluyen borrados lógicos.

### 5.2 Servicio
- `SupabaseService.softDeleteCashIncome(dto)` → RPC `soft_delete_cash_income`.
- `SupabaseService.getReportingCutoffs()` → vista `v_reporting_cutoffs`.
- `SupabaseService.updateRemittanceOrder(...)`, `updateCashLedgerEntry(...)`, `upsertDailyRate(..., reason)` y `saveRateBoard(..., reason)` centralizan los cambios.

### 5.3 Seguridad y Rutas
| Ruta | Acceso |
| :--- | :--- |
| `/rentabilidad` | Cuatro roles autenticados; lectura para todos |
| Edición en `/rentabilidad`, `/caja`, `/tasas` | Solo `admin`, `operador_control` |
| Anulación de ingreso en `/caja` | Solo `admin`, `operador_control`, ingreso activo `AJUSTE`/`ENTRADA_JEFE` sin orden |
| `anon` | Sin lectura ni escritura |

### 5.4 UI y Criterios de Aceptación
- [ ] El reporte se muestra a los cuatro roles y ningún rol escribe en vistas calculadas.
- [ ] Solo Control/Admin editan importes fuente, tasas y registros permitidos, siempre con motivo.
- [ ] La anulación conserva el ingreso en la base de datos y este deja de afectar saldos/listados.
- [ ] Los cambios tras cierre muestran aviso de snapshot preservado.
- [ ] CI usa instalación reproducible y construye en PR; el despliegue continúa limitado a `main`/ejecución manual.

---

## Stage 6 — Implement
- Rentabilidad se habilita para los cuatro roles autenticados; las acciones de edición aparecen solo para Admin/Control. Se eliminó escritura directa en vistas y se añadió edición auditada de montos y valor de tarifa, con aviso de corte cerrado.
- Caja oculta la anulación para ingresos vinculados/no elegibles y exige motivo para el soft delete.
- Tasas y tablero de tasas requieren motivo y usan exclusivamente sus RPCs.
- `SupabaseService` centraliza consultas al reporte/cortes y RPCs de edición, tasas y soft delete.
- Se añadió lockfile y se actualizó el workflow para validar Pull Requests con `npm ci` y build; el despliegue a Cloudflare Pages solo corre fuera de PR.
- `README.md` documenta aplicación de migraciones, secretos de despliegue y la configuración comercial necesaria del tablero.

## Stage 7 — Verify & Evidence
- `npm ci --no-audit --no-fund`: correcto; se instalaron 901 paquetes desde el lockfile.
- `npm run build`: correcto; Angular generó el bundle en `dist/tasas-cambios-dorado/browser`.
- `npm audit --omit=dev`: bloqueado por 7 advisories (5 high, 2 moderate), incluyendo Angular 19 y `xlsx`; el reporte no ofrece actualización compatible para `xlsx` y propone un salto mayor para Angular. El workflow falla cerrado antes del despliegue mientras estas advisories sigan pendientes.
- No se aplicó la migración ni se realizó un despliegue real. El contrato de edición coincide con `update_remittance_order`, incluyendo RATE > 0 y valores no negativos para FIXED_FEE/PERCENTAGE.
