import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  BinanceAccount,
  CashLedgerEntry,
  DailyNetProfit,
  getClientOperationStatusLabel,
  getCashCategoryLabel,
  getOrderStatusLabel,
  getRoleLabel,
  getTodayIsoDate,
  isOwnerAccountCompatible,
  OperationProfitabilityView,
  OrderProfitability,
  OwnerAccount,
  ReportingCutoff,
  roundToDecimals,
} from '../../models/accounting.models';
import {
  buildOrderMovementRows,
  summarizeOrderMovementRows,
} from '../../models/order-financial-detail.models';
import { ExcelExportService } from '../../services/excel-export.service';
import { SupabaseService } from '../../services/supabase.service';
import { OrderFinancialDetailComponent } from '../../shared/order-financial-detail.component';

@Component({
  selector: 'app-rentabilidad',
  standalone: true,
  imports: [CommonModule, FormsModule, OrderFinancialDetailComponent],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Panel Contable de Rentabilidad</h1>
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

          @if (canEdit()) {
            <button
              type="button"
              (click)="recalculateRatesPrompt()"
              [disabled]="loading()"
              class="px-3.5 py-2 rounded-lg bg-indigo-600 hover:bg-indigo-700 text-white text-sm font-medium transition disabled:opacity-50"
            >
              Recalcular Tasas
            </button>
          }
        </div>
      </div>

      @if (canEdit()) {
        <div class="p-3 rounded-lg bg-amber-50 border border-amber-200 text-amber-800 text-sm">
          <strong>Edición habilitada</strong> — Puedes corregir los montos de las órdenes desde este reporte.
          Los cálculos oficiales son generados por el servidor y cada cambio exige motivo.
        </div>
      } @else {
        <div class="p-3 rounded-lg bg-slate-50 border border-slate-200 text-slate-600 text-sm">
          <strong>Solo lectura</strong> — Tu rol ({{ currentRoleLabel() }}) permite visualizar el reporte.
          La edición está reservada para <strong>Control</strong> y <strong>Admin</strong>.
        </div>
      }

      @if (errorMessage()) {
        <div class="p-4 rounded-xl bg-red-50 border border-red-200 text-red-700 text-sm">
          {{ errorMessage() }}
        </div>
      }

      @if (successMessage()) {
        <div class="p-4 rounded-xl bg-emerald-50 border border-emerald-200 text-emerald-800 text-sm">
          {{ successMessage() }}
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
        <div class="px-6 py-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 class="font-semibold text-slate-800">Ingeniería Inversa por Orden</h2>
            <p class="text-xs text-slate-500">
              Expande una orden para revisar ingresos, cada envío, gastos bancarios y cuenta receptora.
            </p>
          </div>
          <button
            type="button"
            (click)="exportOrderDetailsExcel()"
            [disabled]="loading() || filteredOrderProfit().length === 0"
            class="px-3.5 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-semibold transition disabled:opacity-50"
          >
            Exportar detalle a Excel
          </button>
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
                  <th class="px-3 py-3 text-center">Detalle</th>
                  @if (canEdit()) {
                    <th class="px-3 py-3 text-center">Acciones</th>
                  }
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
                    <td class="px-3 py-2.5 text-center">
                      <button
                        type="button"
                        (click)="toggleOrderDetail(row.order_id)"
                        class="px-2 py-1 text-xs rounded border border-slate-300 text-slate-700 hover:bg-slate-50"
                        [attr.aria-expanded]="isOrderDetailExpanded(row.order_id)"
                      >
                        {{ isOrderDetailExpanded(row.order_id) ? 'Ocultar' : 'Ver detalle' }}
                      </button>
                    </td>
                    @if (canEdit()) {
                      <td class="px-3 py-2.5 text-center whitespace-nowrap">
                        <div class="inline-flex items-center gap-1.5">
                          <button type="button" class="px-2 py-1 text-xs bg-amber-600 hover:bg-amber-700 text-white rounded disabled:opacity-50"
                            [disabled]="saving() === row.order_id"
                            (click)="openOrderEditor(row)">
                            Editar
                          </button>
                          <button type="button" class="px-2 py-1 text-xs bg-red-600 hover:bg-red-700 text-white rounded disabled:opacity-50"
                            [disabled]="saving() === row.order_id"
                            (click)="openCancelModal(row)">
                            Anular
                          </button>
                        </div>
                      </td>
                    }
                  </tr>
                  @if (isOrderDetailExpanded(row.order_id)) {
                    <tr class="bg-slate-50">
                      <td [attr.colspan]="canEdit() ? 13 : 12" class="px-3 py-3">
                        <app-order-financial-detail
                          [entries]="orderEntries(row.order_id)"
                          [ownerAccounts]="ownerAccounts()"
                        />
                      </td>
                    </tr>
                  }
                }
              </tbody>
            </table>
          </div>
        }
      </div>

      <!-- Rentabilidad Consolidada por Operación (Núcleo Multipago / Multisalida) -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
          <div>
            <h2 class="font-semibold text-slate-800">Rentabilidad Consolidada por Operación</h2>
            <p class="text-xs text-slate-500">
              Valor recibido en USDT, costo real ejecutado, comisiones, ganancia neta, margen y saldo sin asignar.
            </p>
          </div>
          <span class="text-xs text-slate-500">{{ filteredOperationProfit().length }} operaciones</span>
        </div>

        @if (loading()) {
          <div class="p-6 text-center text-slate-500 text-sm">Cargando operaciones...</div>
        } @else if (filteredOperationProfit().length === 0) {
          <div class="p-6 text-center text-slate-500 text-sm">
            No hay operaciones registradas para el filtro seleccionado.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-xs sm:text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                <tr>
                  <th class="px-3 py-3">Expediente</th>
                  <th class="px-3 py-3">Fecha</th>
                  <th class="px-3 py-3">Cliente</th>
                  <th class="px-3 py-3 text-right">Recibido USDT</th>
                  <th class="px-3 py-3 text-right">Costo Ejecutado USDT</th>
                  <th class="px-3 py-3 text-right">Comisiones USDT</th>
                  <th class="px-3 py-3 text-right">Ganancia Bruta</th>
                  <th class="px-3 py-3 text-right">Ganancia Neta</th>
                  <th class="px-3 py-3 text-right">Margen %</th>
                  <th class="px-3 py-3 text-right">Sin Asignar USDT</th>
                  <th class="px-3 py-3">Estado / Conciliación</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (op of filteredOperationProfit(); track op.operation_id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-3 py-2.5 font-mono font-semibold text-slate-800 whitespace-nowrap">
                      {{ op.operation_code }}
                    </td>
                    <td class="px-3 py-2.5 whitespace-nowrap text-slate-600">{{ op.operation_date }}</td>
                    <td class="px-3 py-2.5 text-slate-700">{{ op.client_name || '—' }}</td>
                    <td class="px-3 py-2.5 text-right font-mono">{{ op.received_usdt | number: '1.2-4' }}</td>
                    <td class="px-3 py-2.5 text-right font-mono">{{ op.executed_cost_usdt | number: '1.2-4' }}</td>
                    <td class="px-3 py-2.5 text-right font-mono text-rose-700">
                      -{{ op.bank_fees_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono text-emerald-700">
                      {{ op.gross_profit_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono font-bold text-amber-800">
                      {{ op.net_profit_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono font-semibold">
                      {{ op.net_margin_pct | number: '1.2-2' }}%
                    </td>
                    <td class="px-3 py-2.5 text-right font-mono text-slate-600">
                      {{ op.unallocated_usdt | number: '1.2-4' }}
                    </td>
                    <td class="px-3 py-2.5 whitespace-nowrap">
                      <span class="px-2 py-0.5 rounded-full text-[11px] font-semibold bg-slate-100 text-slate-700">
                        {{ getClientOperationStatusLabel(op.status) }}
                      </span>
                      @if (op.reconciliation_status === 'PENDING_RECONCILIATION') {
                        <span class="ml-1 px-2 py-0.5 rounded-full text-[11px] font-semibold bg-amber-100 text-amber-800">
                          Por conciliar
                        </span>
                      }
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </div>

      @if (editingOrder(); as order) {
        <div class="fixed inset-0 z-30 flex items-center justify-center bg-slate-900/50 p-4">
          <form
            (ngSubmit)="saveOrderEdits()"
            class="w-full max-w-xl rounded-xl bg-white p-6 shadow-xl space-y-4"
            role="dialog"
            aria-modal="true"
            aria-labelledby="profit-edit-title"
          >
            <div>
              <h2 id="profit-edit-title" class="text-lg font-bold text-slate-800">Editar orden</h2>
              <p class="text-sm text-slate-500">{{ order.origin_account }} → {{ order.destination_account }} · {{ order.operation_date }}</p>
            </div>

            @if (isClosedCutoff(order)) {
              <p class="rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-800">
                El corte está cerrado. La corrección quedará auditada y no modificará el snapshot original.
              </p>
            }

            <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <label for="edit-profit-origin-acc" class="mb-1 block text-xs font-medium text-slate-700">Moneda Origen (Recibida)</label>
                <select id="edit-profit-origin-acc" [ngModel]="editOriginAccount()" (ngModelChange)="onEditOriginAccountChange($event)"
                  name="editOriginAccount" class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  @for (acc of visibleOriginAccounts(); track acc.code) {
                    <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                  }
                </select>
              </div>
              <div>
                <label for="edit-profit-dest-acc" class="mb-1 block text-xs font-medium text-slate-700">Moneda Destino (A Entregar)</label>
                <select id="edit-profit-dest-acc" [ngModel]="editDestinationAccount()" (ngModelChange)="editDestinationAccount.set($event)"
                  name="editDestinationAccount" class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  @for (acc of visibleDestinationAccounts(); track acc.code) {
                    <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                  }
                </select>
              </div>
            </div>

            <div>
              <label for="edit-profit-owner-acc" class="mb-1 block text-xs font-medium text-slate-700">Cuenta de Entrada (Dueño)</label>
              <select id="edit-profit-owner-acc" [ngModel]="editOriginOwnerAccountId()" (ngModelChange)="editOriginOwnerAccountId.set($event)"
                name="editOriginOwnerAccountId" class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                <option value="">Sin Dueño (Directo Jefe / Externo)</option>
                @for (oa of compatibleOwnerAccounts(); track oa.id) {
                  <option [value]="oa.id">{{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})</option>
                }
              </select>
            </div>

            <div>
              <label for="edit-profit-origin" class="mb-1 block text-xs font-medium text-slate-700">Monto recibido en origen</label>
              <input id="edit-profit-origin" type="number" min="0.0001" step="0.0001" required
                [ngModel]="editAmountReceived()" (ngModelChange)="editAmountReceived.set(+$event)"
                name="editAmountReceived" class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
            </div>
            <div>
              <label for="edit-profit-destination" class="mb-1 block text-xs font-medium text-slate-700">Monto a entregar en destino</label>
              <input id="edit-profit-destination" type="number" min="0.0001" step="0.0001" required
                [ngModel]="editAmountToDeliver()" (ngModelChange)="editAmountToDeliver.set(+$event)"
                name="editAmountToDeliver" class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
            </div>
            <div>
              <label for="edit-profit-quote" class="mb-1 block text-xs font-medium text-slate-700">
                {{ order.bot_quote_mode === 'RATE' ? 'Tasa de la orden' : 'Valor de tarifa / porcentaje' }}
              </label>
              <input id="edit-profit-quote" type="number"
                [min]="order.bot_quote_mode === 'RATE' ? 0.0001 : 0"
                step="0.0001" required
                [ngModel]="editBotQuoteValue()" (ngModelChange)="editBotQuoteValue.set(+$event)"
                name="editBotQuoteValue" class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
            </div>
            <div class="grid grid-cols-1 sm:grid-cols-3 gap-2 pt-2 border-t border-slate-200">
              <div>
                <label for="edit-ov-orig" class="mb-1 block text-[11px] font-medium text-indigo-800">Tasa Base Origen (Opcional)</label>
                <input id="edit-ov-orig" type="number" step="0.0001" placeholder="Auto"
                  [ngModel]="editOverrideOriginRate()" (ngModelChange)="editOverrideOriginRate.set($event)"
                  name="editOverrideOriginRate" class="w-full rounded-lg border border-indigo-200 px-2.5 py-1.5 text-xs" />
              </div>
              <div>
                <label for="edit-ov-dest" class="mb-1 block text-[11px] font-medium text-indigo-800">Tasa Base Destino (Opcional)</label>
                <input id="edit-ov-dest" type="number" step="0.0001" placeholder="Auto"
                  [ngModel]="editOverrideDestRate()" (ngModelChange)="editOverrideDestRate.set($event)"
                  name="editOverrideDestRate" class="w-full rounded-lg border border-indigo-200 px-2.5 py-1.5 text-xs" />
              </div>
              <div>
                <label for="edit-ov-profit" class="mb-1 block text-[11px] font-medium text-indigo-800">Ganancia Bruta USDT (Opcional)</label>
                <input id="edit-ov-profit" type="number" step="0.0001" placeholder="Auto"
                  [ngModel]="editOverrideGrossProfit()" (ngModelChange)="editOverrideGrossProfit.set($event)"
                  name="editOverrideGrossProfit" class="w-full rounded-lg border border-indigo-200 px-2.5 py-1.5 text-xs" />
              </div>
            </div>
            <div>
              <label for="edit-profit-reason" class="mb-1 block text-xs font-medium text-slate-700">Motivo de corrección (obligatorio)</label>
              <textarea id="edit-profit-reason" required maxlength="500" rows="3"
                [ngModel]="editReason()" (ngModelChange)="editReason.set($event)"
                name="editReason" class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"></textarea>
            </div>
            <div class="flex justify-end gap-2">
              <button type="button" (click)="closeOrderEditor()" [disabled]="saving() === order.order_id"
                class="rounded-lg border border-slate-300 px-4 py-2 text-sm text-slate-700">Cancelar</button>
              <button type="submit" [disabled]="saving() === order.order_id || !editReason().trim()"
                class="rounded-lg bg-amber-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
                {{ saving() === order.order_id ? 'Guardando...' : 'Guardar corrección' }}
              </button>
            </div>
          </form>
        </div>
      }

      @if (cancellingOrder(); as order) {
        <div class="fixed inset-0 z-30 flex items-center justify-center bg-slate-900/50 p-4">
          <form
            (ngSubmit)="confirmCancelOrder()"
            class="w-full max-w-md rounded-xl bg-white p-6 shadow-xl space-y-4"
            role="dialog"
            aria-modal="true"
            aria-labelledby="profit-cancel-title"
          >
            <div>
              <h2 id="profit-cancel-title" class="text-lg font-bold text-red-700">Anular orden</h2>
              <p class="text-sm text-slate-600 mt-1">
                {{ order.origin_account }} → {{ order.destination_account }} · {{ order.operation_date }}
              </p>
              <p class="text-xs text-slate-500 mt-1">
                Se anulará la orden y su ingreso automático en Caja. Esta acción queda registrada en Auditoría.
              </p>
            </div>
            <div>
              <label for="cancel-order-reason" class="mb-1 block text-xs font-medium text-slate-700">Motivo de anulación (obligatorio)</label>
              <textarea id="cancel-order-reason" required maxlength="500" rows="3"
                [ngModel]="cancelReason()" (ngModelChange)="cancelReason.set($event)"
                name="cancelReason" placeholder="Ej: Registrada por error, correspondía a VES"
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"></textarea>
            </div>
            <div class="flex justify-end gap-2">
              <button type="button" (click)="closeCancelModal()" [disabled]="saving() === order.order_id"
                class="rounded-lg border border-slate-300 px-4 py-2 text-sm text-slate-700">Volver</button>
              <button type="submit" [disabled]="saving() === order.order_id || !cancelReason().trim()"
                class="rounded-lg bg-red-600 hover:bg-red-700 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
                {{ saving() === order.order_id ? 'Anulando...' : 'Confirmar anulación' }}
              </button>
            </div>
          </form>
        </div>
      }
    </div>
  `,
})
export class RentabilidadComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private excelExport = inject(ExcelExportService);

  readonly getOrderStatusLabel = getOrderStatusLabel;
  readonly getCashCategoryLabel = getCashCategoryLabel;
  readonly currentRoleLabel = computed(() => {
    const role = this.currentProfile()?.role;
    return role ? getRoleLabel(role) : '';
  });

  readonly currentProfile = this.supabase.currentProfile;
  readonly successMessage = signal('');

  readonly canEdit = computed(() => {
    const role = this.currentProfile()?.role;
    return role === 'admin' || role === 'operador_control';
  });

  readonly dailyProfit = signal<DailyNetProfit[]>([]);
  readonly orderProfit = signal<OrderProfitability[]>([]);
  readonly orderLedger = signal<CashLedgerEntry[]>([]);
  readonly expandedOrderIds = signal<Set<string>>(new Set());
  readonly cutoffs = signal<ReportingCutoff[]>([]);
  readonly accounts = signal<BinanceAccount[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly selectedCutoffId = signal<string>('');
  readonly editOverrideOriginRate = signal<string>('');
  readonly editOverrideDestRate = signal<string>('');
  readonly editOverrideGrossProfit = signal<string>('');
  readonly loading = signal(false);
  readonly getClientOperationStatusLabel = getClientOperationStatusLabel;
  readonly operationProfit = signal<OperationProfitabilityView[]>([]);
  readonly initialOriginOwnerAccountId = signal('');
  readonly errorMessage = signal('');
  readonly saving = signal<string | null>(null);
  readonly editingOrder = signal<OrderProfitability | null>(null);
  readonly editOriginAccount = signal('');
  readonly editDestinationAccount = signal('');
  readonly editOriginOwnerAccountId = signal('');
  readonly editAmountReceived = signal(0);
  readonly editAmountToDeliver = signal(0);
  readonly editBotQuoteValue = signal(0);
  readonly editReason = signal('');
  readonly cancellingOrder = signal<OrderProfitability | null>(null);
  readonly cancelReason = signal('');

  readonly visibleOriginAccounts = computed(() =>
    this.accounts().filter((a) => a.is_active && a.can_receive !== false)
  );

  readonly visibleDestinationAccounts = computed(() =>
    this.accounts().filter((a) => a.is_active && a.can_send !== false)
  );

  readonly compatibleOwnerAccounts = computed(() => {
    const origin = this.editOriginAccount();
    return this.ownerAccounts().filter(
      (oa) => oa.is_active && (!origin || isOwnerAccountCompatible(oa.account_code, origin))
    );
  });

  readonly filteredOrderProfit = computed(() => {
    const cutoffId = this.selectedCutoffId();
    const rows = this.orderProfit();
    if (!cutoffId) {
      return rows;
    }
    return rows.filter((row) => row.cutoff_id === cutoffId);
  });

  orderEntries(orderId: string): CashLedgerEntry[] {
    return this.orderLedgerById().get(orderId) ?? [];
  }

  isOrderDetailExpanded(orderId: string): boolean {
    return this.expandedOrderIds().has(orderId);
  }

  toggleOrderDetail(orderId: string): void {
    const expanded = new Set(this.expandedOrderIds());
    if (expanded.has(orderId)) {
      expanded.delete(orderId);
    } else {
      expanded.add(orderId);
    }
    this.expandedOrderIds.set(expanded);
  }

  exportOrderDetailsExcel(): void {
    const orders = this.filteredOrderProfit();
    if (orders.length === 0) {
      this.errorMessage.set('No hay órdenes para exportar con el filtro seleccionado.');
      return;
    }

    const summaryRows = orders.map((order) => {
      const entries = this.orderEntries(order.order_id);
      const details = buildOrderMovementRows(entries, this.ownerAccounts());
      const summary = summarizeOrderMovementRows(details);
      const incomeAccounts = [
        ...new Set(
          details
            .filter((movement) => movement.kind === 'income')
            .map((movement) => `${movement.accountCode} — ${movement.ownerLabel}`)
        ),
      ];

      return {
        Orden: order.order_id,
        Fecha: order.operation_date,
        Ruta: `${order.origin_account} → ${order.destination_account}`,
        Estado: getOrderStatusLabel(order.status),
        'Ingreso recibido': order.amount_received_origin,
        'Moneda de ingreso': order.origin_account,
        'Cuenta(s) de ingreso': incomeAccounts.join('; ') || 'Sin ingreso registrado',
        'Monto a entregar': order.amount_to_deliver_dest,
        'Moneda de entrega': order.destination_account,
        'Movimientos de ingreso': summary.incomeCount,
        'Ingresos USDT congelados': summary.incomeUsdt,
        'Ingresos sin USDT registrado': summary.incomeMissingUsdtCount,
        'Cantidad de envíos': summary.payoutCount,
        'USDT de envíos': summary.payoutUsdt,
        'Envíos sin USDT registrado': summary.payoutMissingUsdtCount,
        'Gastos bancarios': summary.feeCount,
        'Gastos bancarios USDT congelados': summary.feeUsdt,
        'Gastos sin USDT registrado': summary.feeMissingUsdtCount,
        'Gastos sin envío identificable': summary.unlinkedFeeCount,
        'USDT de entrada oficial': order.usdt_in,
        'USDT de salida oficial': order.usdt_out,
        'Utilidad neta oficial USDT': order.net_order_profit_usdt,
      };
    });

    const movementRows = orders.flatMap((order) =>
      buildOrderMovementRows(this.orderEntries(order.order_id), this.ownerAccounts()).map((movement) => ({
        Orden: order.order_id,
        Ruta: `${order.origin_account} → ${order.destination_account}`,
        Detalle: movement.label,
        Fecha: movement.operationDate,
        'Fecha de proceso': movement.processedDate,
        'Ingresado el': movement.enteredAt,
        Categoría: this.getCashCategoryLabel(movement.category),
        Cuenta: movement.accountCode,
        'Dueño / Cuenta': movement.ownerLabel,
        Monto: movement.amount,
        Moneda: movement.accountCode,
        'USDT congelados': movement.usdtAmount ?? '',
        Nota: movement.notes,
      }))
    );

    this.excelExport.exportToExcel(`detalle-ordenes-rentabilidad-${getTodayIsoDate()}.xlsx`, [
      { sheetName: 'Resumen por orden', rows: summaryRows },
      { sheetName: 'Movimientos', rows: movementRows },
    ]);
  }

  readonly orderLedgerById = computed(() => {
    const entriesById = new Map<string, CashLedgerEntry[]>();
    for (const entry of this.orderLedger()) {
      if (!entry.order_id) continue;
      const entries = entriesById.get(entry.order_id) ?? [];
      entries.push(entry);
      entriesById.set(entry.order_id, entries);
    }
    return entriesById;
  });

  readonly filteredOperationProfit = computed(() => {
    const cutoffId = this.selectedCutoffId();
    const rows = this.operationProfit();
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
    this.successMessage.set('');
    try {
      const [dailyRes, orderRes, opRes, cutoffsRes, accountsRes, ownerAccountsRes] = await Promise.all([
        this.supabase.getDailyNetProfit(),
        this.supabase.getOrderProfitability(),
        this.supabase.getOperationProfitability(200),
        this.supabase.getReportingCutoffs(),
        this.supabase.getAllBinanceAccounts(),
        this.supabase.getOwnerAccounts(),
      ]);

      const firstError = dailyRes.error ?? orderRes.error ?? opRes.error ?? cutoffsRes.error;
      if (firstError) {
        this.errorMessage.set(`Error cargando reportes de rentabilidad: ${firstError.message}`);
        return;
      }

      const accountsError = accountsRes.error ?? ownerAccountsRes.error;
      if (accountsError) {
        this.errorMessage.set(`Error cargando cuentas para el detalle de órdenes: ${accountsError.message}`);
        return;
      }

      const orders = orderRes.data ?? [];
      const ledgerRes = await this.supabase.getCashLedgerForOrders(
        orders.map((order) => order.order_id)
      );
      if (ledgerRes.error) {
        this.errorMessage.set(`Error cargando los movimientos de las órdenes: ${ledgerRes.error.message}`);
        return;
      }

      this.cutoffs.set(cutoffsRes.data ?? []);
      this.dailyProfit.set(dailyRes.data ?? []);
      this.orderProfit.set(orders);
      this.orderLedger.set(ledgerRes.data ?? []);
      this.operationProfit.set(opRes.data ?? []);
      this.accounts.set(accountsRes.data ?? []);
      this.ownerAccounts.set(ownerAccountsRes.data ?? []);
      this.expandedOrderIds.set(new Set());
    } catch (error: unknown) {
      this.errorMessage.set(
        `Error cargando reportes de rentabilidad: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.loading.set(false);
    }
  }

  isClosedCutoff(order: OrderProfitability): boolean {
    return this.cutoffs().some(
      (cutoff) => cutoff.id === order.cutoff_id && cutoff.status === 'CERRADO'
    );
  }

  openOrderEditor(order: OrderProfitability): void {
    if (!this.canEdit()) {
      return;
    }
    this.editingOrder.set(order);
    this.editOriginAccount.set(order.origin_account);
    this.editDestinationAccount.set(order.destination_account);
    this.initialOriginOwnerAccountId.set(order.origin_owner_account_id ?? '');
    this.editOriginOwnerAccountId.set(order.origin_owner_account_id ?? '');
    this.editAmountReceived.set(Number(order.amount_received_origin));
    this.editAmountToDeliver.set(Number(order.amount_to_deliver_dest));
    this.editBotQuoteValue.set(Number(order.bot_quote_value));
    this.editReason.set('');
    this.errorMessage.set('');
    this.successMessage.set('');
  }

  onEditOriginAccountChange(originCode: string): void {
    this.editOriginAccount.set(originCode);
    const currentOwnerId = this.editOriginOwnerAccountId();
    if (
      currentOwnerId &&
      !this.compatibleOwnerAccounts().some((oa) => oa.id === currentOwnerId)
    ) {
      this.editOriginOwnerAccountId.set('');
    }
  }

  openCancelModal(order: OrderProfitability): void {
    if (!this.canEdit()) {
      return;
    }
    this.cancellingOrder.set(order);
    this.cancelReason.set('');
    this.errorMessage.set('');
    this.successMessage.set('');
  }

  closeCancelModal(): void {
    this.cancellingOrder.set(null);
  }

  async confirmCancelOrder(): Promise<void> {
    const order = this.cancellingOrder();
    if (!order || !this.canEdit()) {
      return;
    }
    const reason = this.cancelReason().trim();
    if (!reason) {
      this.errorMessage.set('El motivo de anulación es obligatorio.');
      return;
    }
    this.saving.set(order.order_id);
    this.errorMessage.set('');
    try {
      const { error } = await this.supabase.cancelRemittanceOrder(order.order_id, reason);
      if (error) throw error;
      this.cancellingOrder.set(null);
      await this.loadProfitability();
      this.successMessage.set('Orden anulada y auditada correctamente.');
    } catch (error: unknown) {
      this.errorMessage.set(
        `Error anulando la orden: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.saving.set(null);
    }
  }

  closeOrderEditor(): void {
    this.editingOrder.set(null);
    this.errorMessage.set('');
  }

  async saveOrderEdits(): Promise<void> {
    const order = this.editingOrder();
    if (!order || !this.canEdit()) {
      return;
    }

    const amountReceived = Number(this.editAmountReceived());
    const amountToDeliver = Number(this.editAmountToDeliver());
    const quoteValue = Number(this.editBotQuoteValue());
    const reason = this.editReason().trim();
    if (
      !Number.isFinite(amountReceived) || amountReceived <= 0 ||
      !Number.isFinite(amountToDeliver) || amountToDeliver <= 0
    ) {
      this.errorMessage.set('Los montos deben ser números mayores que cero.');
      return;
    }
    if (
      !Number.isFinite(quoteValue) || quoteValue < 0 ||
      (order.bot_quote_mode === 'RATE' && quoteValue <= 0)
    ) {
      this.errorMessage.set('El valor no puede ser negativo y la tasa debe ser mayor que cero.');
      return;
    }
    if (this.editOriginAccount() === this.editDestinationAccount()) {
      this.errorMessage.set('La moneda origen y la moneda destino deben ser distintas.');
      return;
    }
    if (!reason) {
      this.errorMessage.set('El motivo de corrección es obligatorio.');
      return;
    }

    this.saving.set(order.order_id);
    this.errorMessage.set('');
    try {
      const ovOrig = String(this.editOverrideOriginRate() ?? '').trim();
      const ovDest = String(this.editOverrideDestRate() ?? '').trim();
      const ovProfit = String(this.editOverrideGrossProfit() ?? '').trim();
      const ownerId = this.editOriginOwnerAccountId();
      const shouldClearOwner = this.initialOriginOwnerAccountId() !== '' && ownerId === '';
      const { data, error } = await this.supabase.updateRemittanceOrderFull({
        p_order_id: order.order_id,
        p_origin_owner_account_id: ownerId || null,
        p_clear_owner_account: shouldClearOwner,
        p_amount_received_origin: amountReceived,
        p_amount_to_deliver_dest: amountToDeliver,
        p_bot_quote_value: quoteValue,
        p_voucher_date: order.voucher_date ?? null,
        p_processed_date: order.processed_date ?? null,
        p_override_origin_usdt_rate: ovOrig ? Number(ovOrig) : null,
        p_override_dest_usdt_rate: ovDest ? Number(ovDest) : null,
        p_override_gross_profit_usdt: ovProfit ? Number(ovProfit) : null,
        p_reason: reason,
        p_origin_account: this.editOriginAccount(),
        p_destination_account: this.editDestinationAccount(),
      });
      if (error) throw error;
      if (!data) throw new Error('No se confirmó la actualización de la orden.');

      this.editingOrder.set(null);
      await this.loadProfitability();
      this.successMessage.set('Montos de la orden actualizados y auditados.');
    } catch (error: unknown) {
      this.errorMessage.set(
        `Error guardando la corrección: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.saving.set(null);
    }
  }

  async recalculateRatesPrompt(): Promise<void> {
    const cutoffId = this.selectedCutoffId() || null;
    let processedDate: string | null = null;
    if (!cutoffId) {
      const input = window.prompt(
        'Ingresa la fecha de proceso (AAAA-MM-DD) a recalcular con las tasas vigentes (ej. 2026-12-20):',
        new Date().toISOString().slice(0, 10)
      );
      if (!input || !input.trim()) {
        return;
      }
      processedDate = input.trim();
    } else if (!window.confirm('¿Recalcular todas las órdenes del corte seleccionado con las tasas vigentes?')) {
      return;
    }

    this.loading.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');

    const { data, error } = await this.supabase.recalculateOrderRates({
      p_cutoff_id: cutoffId,
      p_processed_date: processedDate,
      p_clear_overrides: true,
      p_reason: cutoffId ? 'Recálculo masivo por corte' : `Recálculo masivo fecha ${processedDate}`,
    });

    this.loading.set(false);
    if (error) {
      this.errorMessage.set(`Error al recalcular tasas: ${error.message}`);
      return;
    }
    this.successMessage.set(`Tasas recalculadas correctamente (${data ?? 0} órdenes actualizadas).`);
    await this.loadProfitability();
  }
}
