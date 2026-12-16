import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  Cutoff,
  DailyNetProfit,
  getOrderStatusLabel,
  OrderProfitability,
  roundToDecimals,
} from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-rentabilidad',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Panel Contable de Rentabilidad (Admin)</h1>
          <p class="text-sm text-slate-500">
            Ingeniería inversa de rentabilidad (USDT entrada − USDT salida − Egresos Bancarios en USDT).
          </p>
        </div>

        <div class="flex flex-wrap items-center gap-3">
          <select
            name="filterCutoff"
            [ngModel]="selectedCutoffId()"
            (ngModelChange)="selectedCutoffId.set($event)"
            class="px-3 py-2 rounded-lg border border-slate-300 bg-white text-sm text-slate-700 focus:ring-2 focus:ring-amber-500 outline-none"
          >
            <option value="">Todos los cortes</option>
            @for (cutoff of cutoffs(); track cutoff.id) {
              <option [value]="cutoff.id">{{ cutoff.name }}</option>
            }
          </select>

          <button
            type="button"
            (click)="loadProfitability()"
            [disabled]="loading()"
            class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
          >
            {{ loading() ? 'Calculando...' : 'Actualizar Reporte' }}
          </button>
        </div>
      </div>

      @if (errorMessage()) {
        <div class="p-4 rounded-xl bg-red-50 border border-red-200 text-red-700 text-sm">
          {{ errorMessage() }}
        </div>
      }

      <!-- Tarjetas KPI Consolidadas -->
      <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-6 gap-4">
        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-4">
          <p class="text-xs font-medium text-slate-500 uppercase">Volumen USDT</p>
          <p class="text-2xl font-bold text-slate-800 font-mono mt-1">
            {{ kpis().volumeUsdt | number: '1.2-4' }}
          </p>
        </div>

        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-4">
          <p class="text-xs font-medium text-slate-500 uppercase">Ganancia Bruta Órdenes</p>
          <p class="text-2xl font-bold text-emerald-700 font-mono mt-1">
            {{ kpis().grossProfitUsdt | number: '1.2-4' }}
          </p>
        </div>

        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-4">
          <p class="text-xs font-medium text-slate-500 uppercase">Egresos Bancarios USDT</p>
          <p class="text-2xl font-bold text-rose-700 font-mono mt-1">
            -{{ kpis().totalBankFeesUsdt | number: '1.2-4' }}
          </p>
        </div>

        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-4">
          <p class="text-xs font-medium text-slate-500 uppercase">Gastos Operativos USDT</p>
          <p class="text-2xl font-bold text-rose-700 font-mono mt-1">
            -{{ kpis().totalOperatingExpensesUsdt | number: '1.2-4' }}
          </p>
        </div>

        <div class="bg-amber-50 rounded-xl shadow-sm border border-amber-200 p-4">
          <p class="text-xs font-semibold text-amber-800 uppercase">Utilidad Neta Real USDT</p>
          <p class="text-2xl font-bold text-amber-900 font-mono mt-1">
            {{ kpis().netProfitUsdt | number: '1.2-4' }}
          </p>
        </div>

        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-4">
          <p class="text-xs font-medium text-slate-500 uppercase">% Margen Neto</p>
          <p class="text-2xl font-bold text-slate-800 font-mono mt-1">
            {{ kpis().netMarginPct | number: '1.2-2' }}%
          </p>
        </div>
      </div>

      <!-- Tabla Diaria Consolidada (v_daily_net_profit) -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200">
          <h2 class="font-semibold text-slate-800">Utilidad Neta Diaria / por Corte</h2>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando consolidado diario...</div>
        } @else if (dailyProfit().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No existen datos diarios de rentabilidad registrados todavía.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Corte</th>
                  <th class="px-4 py-3 text-right">Órdenes</th>
                  <th class="px-4 py-3 text-right">Volumen USDT</th>
                  <th class="px-4 py-3 text-right">Ganancia Bruta</th>
                  <th class="px-4 py-3 text-right">Gastos Bancarios</th>
                  <th class="px-4 py-3 text-right">Gastos Operativos</th>
                  <th class="px-4 py-3 text-right">Utilidad Neta USDT</th>
                  <th class="px-4 py-3 text-right">% Neto</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (day of dailyProfit(); track day.operation_date + '-' + day.cutoff_period) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 font-medium text-slate-800 whitespace-nowrap">{{ day.operation_date }}</td>
                    <td class="px-4 py-3 text-slate-500 whitespace-nowrap">{{ day.cutoff_period }}</td>
                    <td class="px-4 py-3 text-right font-mono">{{ day.orders_count }}</td>
                    <td class="px-4 py-3 text-right font-mono">{{ day.volume_usdt | number: '1.2-4' }}</td>
                    <td class="px-4 py-3 text-right font-mono text-emerald-700">
                      {{ day.gross_profit_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-rose-700">
                      -{{ day.total_bank_fees_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-rose-700">
                      -{{ day.total_operating_expenses_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono font-bold text-amber-800">
                      {{ day.net_profit_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800">
                      {{ day.net_margin_pct | number: '1.2-2' }}%
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </div>

      <!-- Tabla Detallada de Ingeniería Inversa por Orden (v_order_profitability) -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200">
          <h2 class="font-semibold text-slate-800">Ingeniería Inversa por Orden</h2>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando detalle por orden...</div>
        } @else if (filteredOrderProfit().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No existen órdenes evaluadas en rentabilidad todavía.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-xs sm:text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                <tr>
                  <th class="px-3 py-3">Fecha</th>
                  <th class="px-3 py-3">Par</th>
                  <th class="px-3 py-3 text-right">Tasa Origen</th>
                  <th class="px-3 py-3 text-right">Tasa Destino</th>
                  <th class="px-3 py-3 text-right">USDT Entrada</th>
                  <th class="px-3 py-3 text-right">USDT Salida</th>
                  <th class="px-3 py-3 text-right">Bruta USDT</th>
                  <th class="px-3 py-3 text-right">Gasto Directo</th>
                  <th class="px-3 py-3 text-right">Neta Orden</th>
                  <th class="px-3 py-3 text-right">% Neto</th>
                  <th class="px-3 py-3">Estado</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (row of filteredOrderProfit(); track row.order_id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-3 py-2.5 text-slate-600 whitespace-nowrap">{{ row.operation_date }}</td>
                    <td class="px-3 py-2.5 font-semibold text-slate-800 whitespace-nowrap">
                      {{ row.origin_account }} → {{ row.destination_account }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono text-slate-600">
                      {{ row.origin_usdt_rate | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono text-slate-600">
                      {{ row.dest_usdt_rate | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono">{{ row.usdt_in | number: '1.2-4' }}</td>
                    <td class="px-3 py-2.5 text-right font-mono">{{ row.usdt_out | number: '1.2-4' }}</td>
                    <td class="px-3 py-2.5 text-right font-mono text-emerald-700">
                      {{ row.gross_profit_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono text-rose-700">
                      -{{ row.direct_bank_fee_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono font-bold text-amber-800">
                      {{ row.net_order_profit_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono font-semibold">
                      {{ row.net_order_margin_pct | number: '1.2-2' }}%
                    </td>
                    <td class="px-3 py-2.5">
                      <span class="px-2 py-0.5 rounded-full text-xs font-semibold bg-slate-100 text-slate-700">
                        {{ getOrderStatusLabel(row.status) }}
                      </span>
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
export class RentabilidadComponent implements OnInit {
  private supabase = inject(SupabaseService);

  readonly getOrderStatusLabel = getOrderStatusLabel;

  readonly dailyProfit = signal<DailyNetProfit[]>([]);
  readonly orderProfit = signal<OrderProfitability[]>([]);
  readonly cutoffs = signal<Cutoff[]>([]);
  readonly selectedCutoffId = signal<string>('');
  readonly loading = signal(false);
  readonly errorMessage = signal('');

  readonly filteredOrderProfit = computed(() => {
    const cutoffId = this.selectedCutoffId();
    const rows = this.orderProfit();
    if (!cutoffId) {
      return rows;
    }
    return rows.filter((row) => row.cutoff_id === cutoffId);
  });

  readonly kpis = computed(() => {
    const rows = this.dailyProfit();
    let volumeUsdt = 0;
    let grossProfitUsdt = 0;
    let totalBankFeesUsdt = 0;
    let totalOperatingExpensesUsdt = 0;
    let netProfitUsdt = 0;

    for (const row of rows) {
      volumeUsdt += Number(row.volume_usdt);
      grossProfitUsdt += Number(row.gross_profit_usdt);
      totalBankFeesUsdt += Number(row.total_bank_fees_usdt);
      totalOperatingExpensesUsdt += Number(row.total_operating_expenses_usdt);
      netProfitUsdt += Number(row.net_profit_usdt);
    }

    const netMarginPct = volumeUsdt > 0 ? roundToDecimals((netProfitUsdt / volumeUsdt) * 100, 2) : 0;

    return {
      volumeUsdt: roundToDecimals(volumeUsdt, 4),
      grossProfitUsdt: roundToDecimals(grossProfitUsdt, 4),
      totalBankFeesUsdt: roundToDecimals(totalBankFeesUsdt, 4),
      totalOperatingExpensesUsdt: roundToDecimals(totalOperatingExpensesUsdt, 4),
      netProfitUsdt: roundToDecimals(netProfitUsdt, 4),
      netMarginPct,
    };
  });

  async ngOnInit(): Promise<void> {
    await this.loadProfitability();
  }

  async loadProfitability(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const [dailyRes, orderRes, cutoffsRes] = await Promise.all([
      this.supabase.getDailyNetProfit(),
      this.supabase.getOrderProfitability(),
      this.supabase.getCutoffs(),
    ]);

    this.loading.set(false);

    const firstError = dailyRes.error ?? orderRes.error ?? cutoffsRes.error;
    if (firstError) {
      this.errorMessage.set(`Error cargando reportes de rentabilidad: ${firstError.message}`);
      return;
    }

    this.cutoffs.set(cutoffsRes.data ?? []);

    this.dailyProfit.set(dailyRes.data ?? []);
    this.orderProfit.set(orderRes.data ?? []);
  }
}
