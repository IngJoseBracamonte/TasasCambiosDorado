import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { AuditLog } from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-audit',
  standalone: true,
  imports: [CommonModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Historial y Auditoría</h1>
          <p class="text-sm text-slate-500">
            Registro inmutable de mutaciones en daily_rates, remittance_orders y cash_ledger
          </p>
        </div>

        <div class="flex items-center gap-2">
          <select
            [value]="selectedTable()"
            (change)="onTableFilterChange($event)"
            class="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-700"
          >
            <option value="ALL">Todas las tablas</option>
            <option value="remittance_orders">remittance_orders</option>
            <option value="cash_ledger">cash_ledger</option>
            <option value="daily_rates">daily_rates</option>
          </select>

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
            No existen registros de auditoría para el filtro seleccionado.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Tabla</th>
                  <th class="px-4 py-3">Acción</th>
                  <th class="px-4 py-3">Usuario ID</th>
                  <th class="px-4 py-3">Datos Anteriores</th>
                  <th class="px-4 py-3">Datos Nuevos</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (log of filteredLogs(); track log.id) {
                  <tr class="hover:bg-slate-50 align-top">
                    <td class="px-4 py-3 text-slate-500 whitespace-nowrap">
                      {{ log.created_at | date: 'short' }}
                    </td>
                    <td class="px-4 py-3 font-mono text-xs font-semibold text-slate-800">
                      {{ log.tabla }}
                    </td>
                    <td class="px-4 py-3">
                      <span
                        class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold"
                        [ngClass]="{
                          'bg-emerald-100 text-emerald-800': log.accion === 'INSERT',
                          'bg-amber-100 text-amber-800': log.accion === 'UPDATE',
                          'bg-red-100 text-red-800': log.accion === 'DELETE'
                        }"
                      >
                        {{ log.accion }}
                      </span>
                    </td>
                    <td class="px-4 py-3 font-mono text-xs text-slate-600">
                      {{ log.user_id || 'sistema' }}
                    </td>
                    <td class="px-4 py-3 font-mono text-xs text-slate-500 max-w-xs break-all">
                      {{ log.datos_anteriores ? (log.datos_anteriores | json) : '—' }}
                    </td>
                    <td class="px-4 py-3 font-mono text-xs text-slate-700 max-w-xs break-all">
                      {{ log.datos_nuevos ? (log.datos_nuevos | json) : '—' }}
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

  readonly logs = signal<AuditLog[]>([]);
  readonly selectedTable = signal<string>('ALL');
  readonly loading = signal(false);
  readonly errorMessage = signal('');

  readonly filteredLogs = computed(() => {
    const filter = this.selectedTable();
    const all = this.logs();
    if (filter === 'ALL') {
      return all;
    }
    return all.filter((log) => log.tabla === filter);
  });

  async ngOnInit(): Promise<void> {
    await this.loadLogs();
  }

  onTableFilterChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    this.selectedTable.set(target.value);
  }

  async loadLogs(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const { data, error } = await this.supabase.getAuditLogs(150);
    this.loading.set(false);

    if (error) {
      this.errorMessage.set(`Error cargando auditoría: ${error.message}`);
      return;
    }

    this.logs.set(data ?? []);
  }
}
