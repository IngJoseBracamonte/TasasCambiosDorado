import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { getRoleLabel, HumanizedAuditLog } from '../../models/accounting.models';
import { ExcelExportService } from '../../services/excel-export.service';
import { SupabaseService } from '../../services/supabase.service';

const TABLE_LABELS: Record<string, string> = {
  remittance_orders: 'Orden de Remesa',
  cash_ledger: 'Movimiento de Caja',
  cutoffs: 'Corte Contable',
  owner_accounts: 'Cuenta con Dueño',
  daily_cash_closings: 'Cierre Diario',
  daily_rates: 'Tasa del Día',
  rate_board_configs: 'Tablero de Tasas',
  rate_board_barinas: 'Tasas Barinas',
  rate_board_snapshots: 'Historial de Tasas',
  profiles: 'Usuario / Perfil',
  financial_revisions: 'Revisión Contable Integral',
  client_operations: 'Expediente de Operación',
  operation_payments: 'Pago de Operación',
  operation_disbursements: 'Salida de Operación',
  payment_allocations: 'Asignación de Pago',
  disbursement_executions: 'Ejecución de Salida',
  owner_account_opening_history: 'Historial de Apertura',
};

const ACTION_LABELS: Record<string, string> = {
  INSERT: 'Registrado',
  UPDATE: 'Editado',
  DELETE: 'Eliminado',
};

const FIELD_LABELS: Array<{ key: string; label: string }> = [
  { key: 'amount', label: 'Monto' },
  { key: 'amount_received_origin', label: 'Monto origen (recibido / por cobrar)' },
  { key: 'amount_to_deliver_dest', label: 'Monto destino / Bs enviados' },
  { key: 'manual_usdt_rate', label: 'Tasa Base' },
  { key: 'bs_rate', label: 'Tasa Bs' },
  { key: 'rate_date', label: 'Fecha Tasa' },
  { key: 'country_label', label: 'País' },
  { key: 'tier_label', label: 'Tramo Barinas' },
  { key: 'margin_pct', label: 'Porcentaje' },
  { key: 'actual_rate', label: 'Tasa Actual' },
  { key: 'account_code', label: 'Cuenta' },
  { key: 'status', label: 'Estado' },
  { key: 'category', label: 'Categoría' },
  { key: 'voucher_date', label: 'Fecha Comprobante' },
  { key: 'processed_date', label: 'Fecha Proceso' },
  { key: 'entry_status', label: 'Estado del Asiento' },
  { key: 'verification_status', label: 'Verificación Bancaria' },
  { key: 'amount_received', label: 'Monto Recibido' },
  { key: 'requested_amount_dest', label: 'Monto Solicitado' },
  { key: 'debited_amount', label: 'Monto Debitado' },
  { key: 'delivered_amount', label: 'Monto Entregado' },
  { key: 'opening_balance', label: 'Balance Inicial' },
  { key: 'employee_name', label: 'Empleado' },
  { key: 'notes', label: 'Notas' },
];

@Component({
  selector: 'app-audit',
  standalone: true,
  imports: [CommonModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Bitácora de Auditoría</h1>
          <p class="text-sm text-slate-500">
            Registro inmutable de movimientos, ediciones y responsables del sistema
          </p>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <select
            [value]="selectedTable()"
            (change)="onTableFilterChange($event)"
            class="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-700"
          >
            <option value="ALL">Todos los módulos</option>
            <option value="financial_revisions">Revisión Contable Integral</option>
            <option value="client_operations">Expediente de Operación</option>
            <option value="operation_payments">Pago de Operación</option>
            <option value="operation_disbursements">Salida de Operación</option>
            <option value="disbursement_executions">Ejecución de Salida</option>
            <option value="owner_account_opening_history">Historial de Apertura</option>
            <option value="remittance_orders">Orden de Remesa</option>
            <option value="cash_ledger">Movimiento de Caja</option>
            <option value="cutoffs">Corte Contable</option>
            <option value="owner_accounts">Cuenta con Dueño</option>
            <option value="daily_cash_closings">Cierre Diario</option>
            <option value="daily_rates">Tasa del Día</option>
            <option value="rate_board_configs">Tablero de Tasas</option>
            <option value="rate_board_barinas">Tasas Barinas</option>
            <option value="profiles">Usuario / Perfil</option>
          </select>

          <select
            [value]="selectedAction()"
            (change)="onActionFilterChange($event)"
            class="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-700"
          >
            <option value="ALL">Todas las acciones</option>
            <option value="INSERT">Registrado</option>
            <option value="UPDATE">Editado</option>
            <option value="DELETE">Eliminado</option>
          </select>

          <button
            type="button"
            (click)="exportToExcel()"
            [disabled]="filteredLogs().length === 0"
            class="px-3.5 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-medium transition disabled:opacity-50"
          >
            Exportar Auditoría a Excel
          </button>

          <button
            type="button"
            (click)="loadLogs()"
            [disabled]="loading()"
            class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
          >
            {{ loading() ? 'Actualizando...' : 'Actualizar' }}
          </button>
        </div>
      </div>

      @if (errorMessage()) {
        <div class="p-4 rounded-xl bg-red-50 border border-red-200 text-red-700 text-sm">
          {{ errorMessage() }}
        </div>
      }

      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando registros de auditoría...</div>
        } @else if (filteredLogs().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No existen registros de auditoría para los filtros seleccionados.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">Fecha y Hora</th>
                  <th class="px-4 py-3">Módulo</th>
                  <th class="px-4 py-3">Acción</th>
                  <th class="px-4 py-3">Responsable</th>
                  <th class="px-4 py-3">Motivo</th>
                  <th class="px-4 py-3">Resumen del Cambio</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (log of filteredLogs(); track log.id) {
                  <tr class="hover:bg-slate-50 align-top">
                    <td class="px-4 py-3 text-slate-500 whitespace-nowrap text-xs">
                      {{ log.created_at | date: 'dd/MM/yyyy HH:mm' }}
                    </td>
                    <td class="px-4 py-3 font-medium text-slate-800 whitespace-nowrap">
                      {{ getTableLabel(log.tabla) }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap">
                      <span
                        class="inline-flex px-2.5 py-0.5 rounded-full text-xs font-semibold"
                        [ngClass]="{
                          'bg-emerald-100 text-emerald-800': log.accion === 'INSERT',
                          'bg-amber-100 text-amber-800': log.accion === 'UPDATE',
                          'bg-red-100 text-red-800': log.accion === 'DELETE'
                        }"
                      >
                        {{ getActionLabel(log.accion) }}
                      </span>
                    </td>
                    <td class="px-4 py-3 text-xs">
                      <div class="font-semibold text-slate-800">
                        {{ log.user_full_name || log.user_email || 'Sistema' }}
                      </div>
                      @if (log.user_role) {
                        <div class="text-slate-500">{{ getRoleLabel(log.user_role) }}</div>
                      }
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700 max-w-xs">
                      @if (log.reason) {
                        <span class="inline-block px-2 py-1 rounded bg-amber-50 border border-amber-200 text-amber-900">
                          {{ log.reason }}
                        </span>
                      } @else {
                        <span class="text-slate-400">—</span>
                      }
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700 max-w-md">
                      {{ buildChangeSummary(log) }}
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </div>
    </div>
  `,
})
export class AuditComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private excelExport = inject(ExcelExportService);

  readonly getRoleLabel = getRoleLabel;
  readonly logs = signal<HumanizedAuditLog[]>([]);
  readonly selectedTable = signal<string>('ALL');
  readonly selectedAction = signal<string>('ALL');
  readonly loading = signal(false);
  readonly errorMessage = signal('');

  readonly filteredLogs = computed(() => {
    const tableFilter = this.selectedTable();
    const actionFilter = this.selectedAction();
    return this.logs().filter((item) => {
      const matchesTable = tableFilter === 'ALL' || item.tabla === tableFilter;
      const matchesAction = actionFilter === 'ALL' || item.accion === actionFilter;
      return matchesTable && matchesAction;
    });
  });

  async ngOnInit(): Promise<void> {
    await this.loadLogs();
  }

  async loadLogs(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const { data, error } = await this.supabase.getAuditLogs(200);
    this.loading.set(false);

    if (error) {
      this.errorMessage.set(error.message);
      return;
    }

    this.logs.set(data ?? []);
  }

  onTableFilterChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    this.selectedTable.set(target.value);
  }

  onActionFilterChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    this.selectedAction.set(target.value);
  }

  getTableLabel(tabla: string): string {
    return TABLE_LABELS[tabla] ?? tabla;
  }

  getActionLabel(accion: string): string {
    return ACTION_LABELS[accion] ?? accion;
  }

  buildChangeSummary(log: HumanizedAuditLog): string {
    const prev = log.datos_anteriores ?? {};
    const next = log.datos_nuevos ?? {};

    if (log.tabla === 'financial_revisions') {
      const revType = String(next['revision_type'] ?? prev['revision_type'] ?? 'Corrección integral');
      const beforeAmt = (next['before_snapshot'] as Record<string, unknown> | undefined)?.['amount'] ??
        (next['before_snapshot'] as Record<string, unknown> | undefined)?.['amount_received'] ??
        (next['before_snapshot'] as Record<string, unknown> | undefined)?.['opening_balance'];
      const afterAmt = (next['after_snapshot'] as Record<string, unknown> | undefined)?.['amount'] ??
        (next['after_snapshot'] as Record<string, unknown> | undefined)?.['amount_received'] ??
        (next['after_snapshot'] as Record<string, unknown> | undefined)?.['opening_balance'];
      if (beforeAmt !== undefined && afterAmt !== undefined) {
        return `${revType}: ${beforeAmt} → ${afterAmt}`;
      }
      return log.summary_humanized || `Revisión contable (${revType})`;
    }

    if (
      log.tabla === 'operation_payments' &&
      log.accion === 'UPDATE' &&
      next['verification_status'] === 'CONFIRMED'
    ) {
      const ref = next['voucher_reference'] ? ` · Ref: ${String(next['voucher_reference'])}` : '';
      return `Confirmación bancaria ✅ (${next['amount_received'] ?? ''} ${next['currency_code'] ?? ''}${ref})`;
    }

    if (log.tabla === 'cash_ledger' && next['entry_status'] === 'REVERSAL_ENTRY') {
      return `Contra-asiento de reversión por ${next['amount'] ?? ''} ${next['account_code'] ?? ''} (${next['entry_type'] ?? ''})`;
    }

    if (log.tabla === 'cash_ledger' && log.accion === 'UPDATE' && next['entry_status'] === 'REVERSED') {
      return `Asiento marcado como Reversado (${prev['amount'] ?? ''} ${prev['account_code'] ?? ''})`;
    }

    if (log.accion === 'INSERT') {
      const parts = FIELD_LABELS.filter((f) => next[f.key] !== undefined && next[f.key] !== null)
        .slice(0, 4)
        .map((f) => `${f.label}: ${String(next[f.key])}`);
      return parts.length > 0 ? parts.join(' · ') : 'Registro creado';
    }

    if (log.accion === 'DELETE') {
      const parts = FIELD_LABELS.filter((f) => prev[f.key] !== undefined && prev[f.key] !== null)
        .slice(0, 4)
        .map((f) => `${f.label}: ${String(prev[f.key])}`);
      return parts.length > 0 ? `Eliminado (${parts.join(' · ')})` : 'Registro eliminado';
    }

    const diffs: string[] = [];
    for (const field of FIELD_LABELS) {
      const oldVal = prev[field.key];
      const newVal = next[field.key];
      if (String(oldVal ?? '') !== String(newVal ?? '')) {
        diffs.push(`${field.label}: ${oldVal ?? '—'} → ${newVal ?? '—'}`);
      }
    }

    return diffs.length > 0 ? diffs.join(' | ') : (log.summary_humanized || 'Actualización de registro');
  }

  exportToExcel(): void {
    const rows = this.filteredLogs().map((log) => ({
      'Fecha y Hora': new Date(log.created_at).toLocaleString('es-VE'),
      Módulo: this.getTableLabel(log.tabla),
      Acción: this.getActionLabel(log.accion),
      Responsable: log.user_full_name || log.user_email || 'Sistema',
      Rol: log.user_role ? getRoleLabel(log.user_role) : '—',
      Motivo: log.reason ?? '—',
      'Resumen del Cambio': this.buildChangeSummary(log),
    }));

    this.excelExport.exportToExcel(`auditoria_${new Date().toISOString().slice(0, 10)}.xlsx`, [
      { sheetName: 'Auditoría', rows },
    ]);
  }
}
