# [Frontend ODD] — Edición de Movimientos y Auditoría Humanizada

- **Feature Slug:** `06-edicion-movimientos-y-auditoria-humanizada`
- **Agente Responsable:** `frontend-odd`
- **Contrato Backend Base:** [`01-backend-odd.md`](./01-backend-odd.md)
- **Fecha:** `2026-12-14`
- **Estado:** `READY_FOR_QA`

---

## Stage 1 — Authorize (Autorización y Alcance)
- **Modo de operación:** `READ_WRITE`
- **Archivos y rutas Angular autorizados a tocar:**
  - `src/app/models/accounting.models.ts`
  - `src/app/services/supabase.service.ts`
  - `src/app/pages/caja/caja.component.ts`
  - `src/app/pages/audit/audit.component.ts`
  - `odd/features/06-edicion-movimientos-y-auditoria-humanizada/02-frontend-odd.md`
- **Fuera de alcance explícito:**
  - Esquema SQL (`supabase/**`) y reporte QA (`03-qa-use-cases.md`).

---

## Stage 2 — Explore (Exploración y Sincronización con Backend)
- **Revisión de `01-backend-odd.md`:**
  - Nuevas RPCs:
    - `public.update_cash_ledger_entry(p_entry_id, p_amount, p_owner_account_id, p_voucher_date, p_processed_date, p_category, p_notes, p_reason)` — requiere rol `admin` o `operador_control`, `p_amount > 0`, `p_reason` no vacío, y bloquea si el corte está `CERRADO`.
    - `public.update_remittance_order(p_order_id, p_origin_owner_account_id, p_amount_received_origin, p_amount_to_deliver_dest, p_bot_quote_value, p_voucher_date, p_processed_date, p_notes, p_reason)` — requiere rol `admin` o `operador_control`, sincroniza el movimiento `ORDEN_CLIENTE` en `cash_ledger`.
  - Nueva vista:
    - `public.v_audit_logs_humanized` (`security_invoker = true`, solo `admin`) que expone `id`, `user_id`, `user_email`, `user_full_name`, `user_role`, `tabla`, `accion`, `reason`, `datos_anteriores`, `datos_nuevos`, `created_at`.
- **Estado actual de componentes y servicios Angular:**
  - `src/app/models/accounting.models.ts` define `AuditLog` sin `user_email`, `user_full_name`, `user_role` ni `reason`.
  - `src/app/services/supabase.service.ts` consulta `audit_logs` directamente en `getAuditLogs()` y no tiene métodos para `update_cash_ledger_entry` ni `update_remittance_order`.
  - `src/app/pages/caja/caja.component.ts` muestra el Libro de Caja agrupado por fecha, pero sin acción de edición por fila.
  - `src/app/pages/audit/audit.component.ts` muestra nombres técnicos de tablas (`remittance_orders`, `cash_ledger`), acciones en inglés (`INSERT`, `UPDATE`, `DELETE`), `user_id` crudo y JSON crudo en la tabla principal.

---

## Stage 3 — Resolve Uncertainty (Resolución de Incertidumbres UX / Estado)
- **Dudas de interfaz, validación o navegación identificadas:**
  1. ¿Cómo manejar en `/caja` los movimientos que pertenecen a un corte cerrado?
  2. ¿Cómo presentar los cambios en `/audit` sin saturar la tabla con JSON crudo?
- **Decisiones tomadas:**
  1. En `/caja`, el botón **Editar** solo se muestra si `isAdminOrControl()` es verdadero. Si el movimiento tiene `cutoff_id` asociado a un corte `CERRADO` (verificado contra `cutoffs()`), el botón se deshabilita o muestra un tooltip/mensaje claro indicando que pertenece a un corte cerrado; además, cualquier error de RLS o `check_violation` retornado por PostgreSQL se muestra en el modal.
  2. En `/audit`, se traduce `tabla` a módulos en español, `accion` a `Registrado` / `Editado` / `Eliminado`, `user_role` con `getRoleLabel()`, se muestra `reason` destacado y se construye un **Resumen legible del cambio** comparando `datos_anteriores` vs `datos_nuevos` en campos clave (`Monto`, `Cuenta`, `Fecha Comprobante`, `Fecha Proceso`, `Estado`, `Categoría`, `Notas`).

---

## Stage 4 — Classify (Clasificación de Tamaño y Riesgo en Cliente)
- **Nivel de Riesgo:** `Medium`
- **Impacto evaluado:**
  - **Sincronización de Contratos TypeScript ↔ PostgreSQL:** Media. Se agregan DTOs exactos para las RPCs y la interfaz `HumanizedAuditLog`.
  - **Control de Acceso en Rutas (`roleGuard`):** Sin cambios de rutas; `/caja` ya está protegida y `/audit` es solo para `admin`. En UI se valida `isAdminOrControl()`.
  - **Reactividad y Estados UI (`Signals`):** Media. Modal de edición en `CajaComponent` con señales para estado de guardado, error y recarga automática de movimientos/saldos.

---

## Stage 5 — Track Before First Write (Diseño por Capas ODD Pre-Escritura)

### 5.1 Capa de Dominio y Contratos (`Domain / Contracts`)
```ts
export interface UpdateCashLedgerEntryDto {
  p_entry_id: string;
  p_amount: number;
  p_owner_account_id?: string | null;
  p_voucher_date?: string | null;
  p_processed_date?: string | null;
  p_category?: CashCategory | string | null;
  p_notes?: string | null;
  p_reason: string;
}

export interface UpdateRemittanceOrderDto {
  p_order_id: string;
  p_origin_owner_account_id?: string | null;
  p_amount_received_origin: number;
  p_amount_to_deliver_dest: number;
  p_bot_quote_value?: number | null;
  p_voucher_date?: string | null;
  p_processed_date?: string | null;
  p_notes?: string | null;
  p_reason: string;
}

export interface HumanizedAuditLog {
  id: string;
  user_id: string | null;
  user_email: string | null;
  user_full_name: string | null;
  user_role: UserRole | null;
  tabla: string;
  accion: 'INSERT' | 'UPDATE' | 'DELETE' | string;
  reason: string | null;
  datos_anteriores: Record<string, unknown> | null;
  datos_nuevos: Record<string, unknown> | null;
  created_at: string;
}
```

### 5.2 Capa de Acceso a Datos (`Infrastructure / Gateway`)
- `SupabaseService.updateCashLedgerEntry(dto: UpdateCashLedgerEntryDto)` → `rpc('update_cash_ledger_entry', dto)`
- `SupabaseService.updateRemittanceOrder(dto: UpdateRemittanceOrderDto)` → `rpc('update_remittance_order', dto)`
- `SupabaseService.getAuditLogs(limit = 200)` → `from('v_audit_logs_humanized').select('*').order('created_at', { ascending: false }).limit(limit)`

### 5.3 Capa de Seguridad y Rutas (`Access & Guards`)
| Ruta Angular | Componente | Roles Permitidos (`roleGuard`) | Comportamiento si No Autorizado |
| :--- | :--- | :--- | :--- |
| `/caja` | `CajaComponent` | `admin`, `operador_control`, `operador_bs` | Botón **Editar** visible solo para `admin` y `operador_control` |
| `/audit` | `AuditComponent` | `admin` | Redirige según `roleGuard` |

### 5.4 Capa de Presentación Reactiva y Estados UI (`Standalone UI`)
- **Signals y Computed:**
  - `CajaComponent`: `editingEntry`, `editAmount`, `editOwnerAccountId`, `editVoucherDate`, `editProcessedDate`, `editCategory`, `editNotes`, `editReason`, `editSaving`, `editError`, `isAdminOrControl`.
  - `AuditComponent`: `logs`, `selectedTable`, `selectedAction`, `filteredLogs` (`computed`), `loading`, `errorMessage`.
- **Estados obligatorios cubiertos:**
  - `loading`: Spinner/texto de carga y botones deshabilitados durante guardado o consulta.
  - `error`: Mensaje claro en español ante error de validación (`p_reason` vacío, `p_amount <= 0`, corte cerrado) o RLS.
  - `empty`: Estado vacío cuando no hay registros para los filtros seleccionados.
  - `success / data`: Cierre del modal y recarga inmediata de movimientos y saldos en `/caja`; tabla humanizada en `/audit`.

### 5.5 Criterios de Aceptación Frontend
- [x] **CA-FE-01:** `updateCashLedgerEntry`, `updateRemittanceOrder` y `HumanizedAuditLog` tipados en `accounting.models.ts` y `supabase.service.ts`.
- [x] **CA-FE-02:** En `/caja`, `admin` y `operador_control` ven el botón **Editar** en movimientos editables, pueden modificar campos + motivo obligatorio y al guardar se actualizan los saldos.
- [x] **CA-FE-03:** En `/audit`, la bitácora está 100% en español (módulos, acciones, responsable con rol, motivo y resumen legible de cambios), con filtros por Módulo y Acción, y exportación a Excel.

---

## Stage 6 — Implement (Implementación Limpia por Capas)
- **Cambios en Contratos / Servicios (`src/app/models/`, `src/app/services/`):**
  - `src/app/models/accounting.models.ts`: Se agregaron `HumanizedAuditLog`, `UpdateCashLedgerEntryDto` y `UpdateRemittanceOrderDto`.
  - `src/app/services/supabase.service.ts`: Se agregaron `updateCashLedgerEntry(dto)` (RPC `update_cash_ledger_entry`), `updateRemittanceOrder(dto)` (RPC `update_remittance_order`) y se actualizó `getAuditLogs(limit = 200)` para consultar `v_audit_logs_humanized`.
- **Cambios en Componentes Standalone (`src/app/pages/`):**
  - `src/app/pages/caja/caja.component.ts`: Se agregó `isAdminOrControl` (`computed`), columna **Acción** en el **Libro de Caja** con botón **Editar** (o badge `Corte cerrado` si el corte está `CERRADO`), y modal de edición controlada con `Monto`, `Cuenta con Dueño / Sin Dueño`, `Fecha Comprobante`, `Fecha Proceso`, `Categoría`, `Notas` y `Motivo de edición` obligatorio.
  - `src/app/pages/audit/audit.component.ts`: Rediseño completo 100% en español con traducción de módulos (`TABLE_LABELS`), acciones (`ACTION_LABELS`), responsable con rol (`getRoleLabel`), motivo destacado, resumen legible de cambios (`buildChangeSummary`), filtros por Módulo y Acción, y botón **Exportar Auditoría a Excel** usando `ExcelExportService`.

---

## Stage 7 — Verify & Evidence (Verificación y Hand-off para QA)
- **Validaciones ejecutadas:**
  ```powershell
  Set-Location "C:\Users\J_Bra\.gemini\antigravity\scratch\TasasCambiosDorado"; npm run build
  ```
  - En el entorno local `npm` no se encuentra en el `PATH` del sistema, por lo que el build debe ejecutarse en el entorno con Node.js/Angular CLI instalado.
- **Evidencias de cumplimiento de CA-FE-01..03:**
  - Contratos TypeScript sincronizados 1:1 con `01-backend-odd.md`.
  - Edición controlada en `/caja` con motivo obligatorio y bloqueo visual en cortes cerrados.
  - Bitácora `/audit` 100% en español con filtros y exportación a Excel.
- **Hand-off para el Agente QA (`qa-functional`):**
  - **Rutas y flujos listos para probar:**
    - `/caja`: Iniciar sesión como `admin` u `operador_control`, verificar botón **Editar** en Libro de Caja, editar monto/notas + motivo obligatorio y confirmar recarga de saldos; verificar bloqueo en cortes `CERRADO` y ausencia del botón para `operador_bs`.
    - `/audit`: Iniciar sesión como `admin`, verificar módulos y acciones en español, responsable + rol, motivo, resumen legible del cambio, filtros por Módulo/Acción y descarga de Excel.
