import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { RouterLink } from '@angular/router';
import {
  CashLedgerEntry,
  DisbursementExecution,
  DisbursementQueueItem,
  getCashCategoryLabel,
  getTodayIsoDate,
  OperationProfitabilityView,
  OrderProfitability,
  OwnerAccount,
  PaymentBalanceView,
} from '../../models/accounting.models';
import {
  buildFinancialMovementRows,
  buildFinancialOrderSummaryRows,
  FinancialMovementDirection,
  FinancialMovementRow,
  FinancialOrderSummaryRow,
} from '../../models/financial-movements.models';
import { ExcelExportService } from '../../services/excel-export.service';
import { SupabaseService } from '../../services/supabase.service';
import { OrderFinancialDetailComponent } from '../../shared/order-financial-detail.component';

type MovementView = 'movements' | 'summary';

@Component({
  selector: 'app-movimientos',
  standalone: true,
  imports: [CommonModule, FormsModule, RouterLink, OrderFinancialDetailComponent],
  template: `
    <div class="mx-auto max-w-[1600px] space-y-5 p-4 sm:p-6">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Centro Financiero</h1>
          <p class="mt-1 text-sm text-slate-500">
            Consulta ingresos, envíos, cuentas, tasas y rentabilidad; busca y corrige cada registro desde su flujo auditado.
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <button
            type="button"
            (click)="exportExcel()"
            [disabled]="loading() || (activeView() === 'movements' ? filteredMovements().length === 0 : filteredSummaries().length === 0)"
            class="rounded-lg bg-emerald-600 px-4 py-2 text-sm font-semibold text-white hover:bg-emerald-700 disabled:opacity-50"
          >
            Exportar vista a Excel
          </button>
          <button
            type="button"
            (click)="loadData()"
            [disabled]="loading()"
            class="rounded-lg border border-slate-300 bg-white px-4 py-2 text-sm font-medium text-slate-700 hover:bg-slate-50 disabled:opacity-50"
          >
            {{ loading() ? 'Actualizando...' : 'Actualizar' }}
          </button>
        </div>
      </header>

      @if (errorMessage()) {
        <div class="rounded-xl border border-red-200 bg-red-50 p-4 text-sm text-red-700">
          {{ errorMessage() }}
        </div>
      }
      @if (successMessage()) {
        <div class="rounded-xl border border-emerald-200 bg-emerald-50 p-4 text-sm text-emerald-800">
          {{ successMessage() }}
        </div>
      }

      <section class="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm">
        <div class="flex flex-wrap items-center justify-between gap-3 border-b border-slate-200 p-4">
          <div class="flex flex-wrap gap-2" role="tablist" aria-label="Vistas financieras">
            <button
              type="button"
              role="tab"
              [attr.aria-selected]="activeView() === 'movements'"
              (click)="activeView.set('movements')"
              [class]="activeView() === 'movements' ? activeTabClass : inactiveTabClass"
            >
              Libro de movimientos
            </button>
            <button
              type="button"
              role="tab"
              [attr.aria-selected]="activeView() === 'summary'"
              (click)="activeView.set('summary')"
              [class]="activeView() === 'summary' ? activeTabClass : inactiveTabClass"
            >
              Resumen por orden / operación
            </button>
          </div>
          <span class="text-xs text-slate-500">
            @if (activeView() === 'movements') {
              {{ filteredMovements().length }} movimientos
            } @else {
              {{ filteredSummaries().length }} órdenes y operaciones
            }
          </span>
        </div>

        <div class="grid grid-cols-1 gap-3 border-b border-slate-200 bg-slate-50 p-4 sm:grid-cols-2 lg:grid-cols-4">
          <div class="sm:col-span-2">
            <label for="movement-search" class="mb-1 block text-xs font-semibold text-slate-600">Búsqueda</label>
            <input
              id="movement-search"
              type="search"
              [ngModel]="searchText()"
              (ngModelChange)="searchText.set($event)"
              placeholder="Orden, operación, nota, beneficiario, moneda o cuenta..."
              class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
            />
          </div>
          <div>
            <label for="movement-date-from" class="mb-1 block text-xs font-semibold text-slate-600">Desde</label>
            <input
              id="movement-date-from"
              type="date"
              [ngModel]="dateFrom()"
              (ngModelChange)="dateFrom.set($event)"
              class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
            />
          </div>
          <div>
            <label for="movement-date-to" class="mb-1 block text-xs font-semibold text-slate-600">Hasta</label>
            <input
              id="movement-date-to"
              type="date"
              [ngModel]="dateTo()"
              (ngModelChange)="dateTo.set($event)"
              class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
            />
          </div>

          @if (activeView() === 'movements') {
            <div>
              <label for="movement-direction" class="mb-1 block text-xs font-semibold text-slate-600">Tipo</label>
              <select
                id="movement-direction"
                [value]="directionFilter()"
                (change)="onDirectionChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todos</option>
                <option value="INGRESO">Ingresos</option>
                <option value="EGRESO">Egresos / envíos</option>
                <option value="SOLICITUD">Salidas solicitadas</option>
              </select>
            </div>
            <div>
              <label for="movement-currency" class="mb-1 block text-xs font-semibold text-slate-600">Moneda</label>
              <select
                id="movement-currency"
                [value]="currencyFilter()"
                (change)="onCurrencyChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todas</option>
                @for (currency of currencies(); track currency) {
                  <option [value]="currency">{{ currency }}</option>
                }
              </select>
            </div>
            <div>
              <label for="movement-account" class="mb-1 block text-xs font-semibold text-slate-600">Cuenta</label>
              <select
                id="movement-account"
                [value]="accountFilter()"
                (change)="onAccountChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todas</option>
                @for (account of accountLabels(); track account) {
                  <option [value]="account">{{ account }}</option>
                }
              </select>
            </div>
            <div>
              <label for="movement-category" class="mb-1 block text-xs font-semibold text-slate-600">Categoría / movimiento</label>
              <select
                id="movement-category"
                [value]="categoryFilter()"
                (change)="onCategoryChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todas</option>
                @for (category of categories(); track category.value) {
                  <option [value]="category.value">{{ category.label }}</option>
                }
              </select>
            </div>
            <div>
              <label for="movement-status" class="mb-1 block text-xs font-semibold text-slate-600">Estado</label>
              <select
                id="movement-status"
                [value]="statusFilter()"
                (change)="onStatusChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todos</option>
                @for (status of movementStatuses(); track status) {
                  <option [value]="status">{{ getStatusLabel(status) }}</option>
                }
              </select>
            </div>
          } @else {
            <div>
              <label for="summary-currency" class="mb-1 block text-xs font-semibold text-slate-600">Moneda</label>
              <select
                id="summary-currency"
                [value]="currencyFilter()"
                (change)="onCurrencyChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todas</option>
                @for (currency of currencies(); track currency) {
                  <option [value]="currency">{{ currency }}</option>
                }
              </select>
            </div>
            <div>
              <label for="summary-status" class="mb-1 block text-xs font-semibold text-slate-600">Estado</label>
              <select
                id="summary-status"
                [value]="statusFilter()"
                (change)="onStatusChange($event)"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="ALL">Todos</option>
                @for (status of summaryStatuses(); track status) {
                  <option [value]="status">{{ getStatusLabel(status) }}</option>
                }
              </select>
            </div>
          }
          <div class="flex items-end">
            <button
              type="button"
              (click)="clearFilters()"
              class="rounded-lg px-3 py-2 text-sm font-medium text-indigo-700 hover:bg-indigo-50"
            >
              Limpiar filtros
            </button>
          </div>
        </div>

        @if (loading() && movementRows().length === 0) {
          <div class="p-10 text-center text-sm text-slate-500">Cargando movimientos y rentabilidad...</div>
        } @else if (activeView() === 'movements') {
          @if (filteredMovements().length === 0) {
            <div class="p-10 text-center text-sm text-slate-500">No hay movimientos para los filtros seleccionados.</div>
          } @else {
            <div class="overflow-x-auto">
              <table class="min-w-[1500px] w-full text-left text-xs">
                <thead class="sticky top-0 border-b border-slate-200 bg-slate-100 text-slate-600">
                  <tr>
                    <th class="px-3 py-3">Fecha</th>
                    <th class="px-3 py-3">Orden / operación</th>
                    <th class="px-3 py-3">Movimiento</th>
                    <th class="px-3 py-3">Moneda</th>
                    <th class="px-3 py-3">Cuenta receptora / pagadora</th>
                    <th class="px-3 py-3 text-right">Monto</th>
                    <th class="px-3 py-3 text-right">Entregado</th>
                    <th class="px-3 py-3 text-right">Tasa</th>
                    <th class="px-3 py-3 text-right">USDT</th>
                    <th class="px-3 py-3 text-right">Comisión</th>
                    <th class="px-3 py-3 text-right">Ganancia neta USDT</th>
                    <th class="px-3 py-3">Estado</th>
                    <th class="px-3 py-3 text-right">Acciones</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-slate-100">
                  @for (row of filteredMovements(); track row.id) {
                    <tr class="hover:bg-indigo-50/40">
                      <td class="whitespace-nowrap px-3 py-2.5 text-slate-600">{{ row.date | date: 'yyyy-MM-dd HH:mm' }}</td>
                      <td class="px-3 py-2.5">
                        <span class="block font-semibold text-slate-800">{{ row.operationCode }}</span>
                        @if (row.orderId) {
                          <span class="block text-[10px] text-slate-500">Orden {{ row.orderId.slice(0, 8) }}</span>
                        }
                      </td>
                      <td class="px-3 py-2.5">
                        <span [class]="directionClass(row.direction)">{{ getDirectionLabel(row.direction) }}</span>
                        <span class="mt-1 block text-[10px] text-slate-500">{{ row.category ? getCashCategoryLabel(row.category) : row.label }}</span>
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 font-semibold text-slate-700">{{ row.currency }}</td>
                      <td class="max-w-[220px] px-3 py-2.5 text-slate-600">{{ row.accountLabel }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono font-semibold">
                        {{ row.amount | number: '1.2-8' }} {{ row.currency }}
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        @if (row.deliveredAmount !== null && row.deliveredCurrency) {
                          {{ row.deliveredAmount | number: '1.2-8' }} {{ row.deliveredCurrency }}
                        } @else {
                          —
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        @if (row.rate !== null) {
                          {{ row.rate | number: '1.2-8' }}
                          <span class="block text-[10px] text-slate-400">{{ row.rateLabel }}</span>
                        } @else {
                          —
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        @if (row.usdtAmount !== null) {
                          {{ row.usdtAmount | number: '1.2-8' }}
                        } @else {
                          —
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        @if (row.feeAmount !== null && row.feeCurrency) {
                          {{ row.feeAmount | number: '1.2-8' }} {{ row.feeCurrency }}
                          <span class="block text-[10px] text-slate-400">{{ row.feeUsdtAmount | number: '1.2-8' }} USDT</span>
                        } @else {
                          —
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono font-semibold"
                        [class.text-emerald-700]="(row.netProfitUsdt ?? 0) >= 0"
                        [class.text-rose-700]="(row.netProfitUsdt ?? 0) < 0"
                      >
                        @if (row.netProfitUsdt !== null) {
                          {{ row.netProfitUsdt | number: '1.2-8' }}
                        } @else {
                          —
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-slate-600">{{ getStatusLabel(row.status) }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right">
                        <div class="flex justify-end gap-1">
                          @if (row.canConfirm && row.paymentId) {
                            <button
                              type="button"
                              (click)="confirmPayment(row)"
                              [disabled]="savingId() === row.id"
                              class="rounded-md bg-emerald-50 px-2 py-1 font-semibold text-emerald-800 hover:bg-emerald-100 disabled:opacity-50"
                            >
                              {{ savingId() === row.id ? '...' : 'Confirmar' }}
                            </button>
                          }
                          @if (row.canExecute && row.disbursementId) {
                            <a
                              [routerLink]="['/caja']"
                              [queryParams]="getExecutionQuery(row)"
                              class="rounded-md bg-indigo-50 px-2 py-1 font-semibold text-indigo-800 hover:bg-indigo-100"
                            >
                              Ejecutar
                            </a>
                          }
                          @if (canCorrect(row)) {
                            <a
                              [routerLink]="['/caja']"
                              [queryParams]="getCorrectionQuery(row)"
                              class="rounded-md bg-amber-50 px-2 py-1 font-semibold text-amber-800 hover:bg-amber-100"
                            >
                              Corregir
                            </a>
                          }
                        </div>
                      </td>
                    </tr>
                  }
                </tbody>
              </table>
            </div>
          }
        } @else {
          @if (filteredSummaries().length === 0) {
            <div class="p-10 text-center text-sm text-slate-500">No hay órdenes u operaciones para los filtros seleccionados.</div>
          } @else {
            <div class="overflow-x-auto">
              <table class="min-w-[1350px] w-full text-left text-xs">
                <thead class="border-b border-slate-200 bg-slate-100 text-slate-600">
                  <tr>
                    <th class="px-3 py-3">Fecha</th>
                    <th class="px-3 py-3">Tipo / referencia</th>
                    <th class="px-3 py-3">Estado</th>
                    <th class="px-3 py-3 text-right">Ingreso / recibido</th>
                    <th class="px-3 py-3 text-right">Salida / ejecutado</th>
                    <th class="px-3 py-3 text-right">Tasa origen</th>
                    <th class="px-3 py-3 text-right">USDT recibido</th>
                    <th class="px-3 py-3 text-right">USDT enviado</th>
                    <th class="px-3 py-3 text-right">Comisiones USDT</th>
                    <th class="px-3 py-3 text-right">Ganancia neta USDT</th>
                    <th class="px-3 py-3 text-right">Margen</th>
                    <th class="px-3 py-3 text-right">Movimientos</th>
                    <th class="px-3 py-3 text-right">Detalle</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-slate-100">
                  @for (summary of filteredSummaries(); track summary.id) {
                    <tr class="hover:bg-indigo-50/40">
                      <td class="whitespace-nowrap px-3 py-2.5 text-slate-600">{{ summary.date }}</td>
                      <td class="px-3 py-2.5">
                        <span class="block font-semibold text-slate-800">{{ summary.kind === 'order' ? 'Orden' : 'Operación' }}</span>
                        <span class="block text-slate-600">{{ summary.label }}</span>
                        <span class="block text-[10px] text-slate-400">{{ summary.id }}</span>
                      </td>
                      <td class="px-3 py-2.5 text-slate-600">{{ getStatusLabel(summary.status) }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        @if (summary.kind === 'order') {
                          {{ summary.sourceAmount | number: '1.2-8' }} {{ summary.sourceCurrency }}
                        } @else {
                          {{ summary.receivedUsdt | number: '1.2-8' }} USDT
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        @if (summary.kind === 'order') {
                          {{ summary.destinationAmount | number: '1.2-8' }} {{ summary.destinationCurrency }}
                        } @else {
                          {{ summary.paidUsdt | number: '1.2-8' }} USDT
                        }
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                        {{ summary.rate === null ? '—' : (summary.rate | number: '1.2-8') }}
                      </td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">{{ summary.receivedUsdt | number: '1.2-8' }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">{{ summary.paidUsdt | number: '1.2-8' }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">{{ summary.feesUsdt | number: '1.2-8' }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono font-bold text-emerald-700">{{ summary.netProfitUsdt | number: '1.2-8' }}</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">{{ summary.netMarginPct | number: '1.2-2' }}%</td>
                      <td class="whitespace-nowrap px-3 py-2.5 text-right">{{ summary.movementCount }}</td>
                      <td class="px-3 py-2.5 text-right">
                        <button
                          type="button"
                          (click)="toggleSummary(summary.id)"
                          [attr.aria-expanded]="isSummaryExpanded(summary.id)"
                          class="rounded-md border border-slate-300 px-2 py-1 font-medium text-slate-700 hover:bg-slate-50"
                        >
                          {{ isSummaryExpanded(summary.id) ? 'Ocultar' : 'Ver detalle' }}
                        </button>
                      </td>
                    </tr>
                    @if (isSummaryExpanded(summary.id)) {
                      <tr class="bg-slate-50">
                        <td colspan="13" class="px-3 py-3">
                          @if (summary.kind === 'order') {
                            <app-order-financial-detail
                              [entries]="ledgerEntriesForOrder(summary.id)"
                              [ownerAccounts]="ownerAccounts()"
                            />
                          } @else {
                            <div class="overflow-x-auto rounded-lg border border-slate-200 bg-white">
                              <table class="min-w-full text-left text-xs">
                                <thead class="bg-slate-100 text-slate-600">
                                  <tr>
                                    <th class="px-3 py-2">Fecha</th>
                                    <th class="px-3 py-2">Tipo</th>
                                    <th class="px-3 py-2">Moneda</th>
                                    <th class="px-3 py-2">Cuenta</th>
                                    <th class="px-3 py-2 text-right">Monto</th>
                                    <th class="px-3 py-2 text-right">Tasa</th>
                                    <th class="px-3 py-2 text-right">USDT</th>
                                    <th class="px-3 py-2">Estado</th>
                                  </tr>
                                </thead>
                                <tbody class="divide-y divide-slate-100">
                                  @for (movement of movementsForSummary(summary); track movement.id) {
                                    <tr>
                                      <td class="px-3 py-2">{{ movement.date | date: 'yyyy-MM-dd HH:mm' }}</td>
                                      <td class="px-3 py-2">{{ movement.label }}</td>
                                      <td class="px-3 py-2">{{ movement.currency }}</td>
                                      <td class="px-3 py-2">{{ movement.accountLabel }}</td>
                                      <td class="px-3 py-2 text-right font-mono">{{ movement.amount | number: '1.2-8' }} {{ movement.currency }}</td>
                                      <td class="px-3 py-2 text-right font-mono">{{ movement.rate === null ? '—' : (movement.rate | number: '1.2-8') }}</td>
                                      <td class="px-3 py-2 text-right font-mono">{{ movement.usdtAmount === null ? '—' : (movement.usdtAmount | number: '1.2-8') }}</td>
                                      <td class="px-3 py-2">{{ getStatusLabel(movement.status) }}</td>
                                    </tr>
                                  }
                                </tbody>
                              </table>
                            </div>
                          }
                        </td>
                      </tr>
                    }
                  }
                </tbody>
              </table>
            </div>
          }
        }
      </section>
    </div>
  `,
})
export class MovimientosComponent implements OnInit {
  private readonly supabase = inject(SupabaseService);
  private readonly excelExport = inject(ExcelExportService);

  readonly activeTabClass =
    'rounded-lg bg-indigo-600 px-4 py-2 text-sm font-semibold text-white shadow-sm';
  readonly inactiveTabClass =
    'rounded-lg border border-slate-300 bg-white px-4 py-2 text-sm font-medium text-slate-700 hover:bg-slate-50';
  readonly getCashCategoryLabel = getCashCategoryLabel;
  readonly loading = signal(false);
  readonly savingId = signal<string | null>(null);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');
  readonly activeView = signal<MovementView>('movements');
  readonly searchText = signal('');
  readonly dateFrom = signal('');
  readonly dateTo = signal('');
  readonly directionFilter = signal<'ALL' | FinancialMovementDirection>('ALL');
  readonly currencyFilter = signal('ALL');
  readonly accountFilter = signal('ALL');
  readonly categoryFilter = signal('ALL');
  readonly statusFilter = signal('ALL');
  readonly expandedSummaryIds = signal<Set<string>>(new Set());

  readonly ledgerEntries = signal<CashLedgerEntry[]>([]);
  readonly payments = signal<PaymentBalanceView[]>([]);
  readonly disbursements = signal<DisbursementQueueItem[]>([]);
  readonly executions = signal<DisbursementExecution[]>([]);
  readonly orderProfitability = signal<OrderProfitability[]>([]);
  readonly operationProfitability = signal<OperationProfitabilityView[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);

  readonly movementRows = computed(() =>
    buildFinancialMovementRows(
      this.ledgerEntries(),
      this.payments(),
      this.disbursements(),
      this.executions(),
      this.ownerAccounts(),
      this.orderProfitability(),
      this.operationProfitability()
    )
  );
  readonly summaryRows = computed(() =>
    buildFinancialOrderSummaryRows(
      this.orderProfitability(),
      this.operationProfitability(),
      this.movementRows()
    )
  );
  readonly currencies = computed(() =>
    [...new Set(this.movementRows().map((row) => row.currency))].sort()
  );
  readonly accountLabels = computed(() =>
    [...new Set(this.movementRows().map((row) => row.accountLabel))].sort()
  );
  readonly categories = computed(() => {
    const categoryMap = new Map<string, string>();
    for (const row of this.movementRows()) {
      const value = row.category ?? row.label;
      categoryMap.set(value, row.category ? getCashCategoryLabel(row.category) : row.label);
    }
    return [...categoryMap.entries()]
      .map(([value, label]) => ({ value, label }))
      .sort((left, right) => left.label.localeCompare(right.label));
  });
  readonly summaryStatuses = computed(() =>
    [...new Set(this.summaryRows().map((row) => row.status))].sort()
  );
  readonly movementStatuses = computed(() =>
    [...new Set(this.movementRows().map((row) => row.status))].sort()
  );

  readonly filteredMovements = computed(() => {
    const search = this.searchText().trim().toLocaleLowerCase();
    const startDate = this.dateFrom();
    const endDate = this.dateTo();
    const direction = this.directionFilter();
    const currency = this.currencyFilter();
    const account = this.accountFilter();
    const category = this.categoryFilter();
    const status = this.statusFilter();

    return this.movementRows().filter((row) => {
      const date = row.date.slice(0, 10);
      if (startDate && date < startDate) return false;
      if (endDate && date > endDate) return false;
      if (direction !== 'ALL' && row.direction !== direction) return false;
      if (currency !== 'ALL' && row.currency !== currency) return false;
      if (account !== 'ALL' && row.accountLabel !== account) return false;
      if (category !== 'ALL' && (row.category ?? row.label) !== category) return false;
      if (status !== 'ALL' && row.status !== status) return false;
      if (!search) return true;

      const searchable = [
        row.id,
        row.operationCode,
        row.operationId,
        row.orderId,
        row.label,
        row.category ? getCashCategoryLabel(row.category) : '',
        row.currency,
        row.accountLabel,
        row.notes,
        row.deliveredCurrency,
        row.status,
      ]
        .filter(Boolean)
        .join(' ')
        .toLocaleLowerCase();
      return searchable.includes(search);
    });
  });

  readonly filteredSummaries = computed(() => {
    const search = this.searchText().trim().toLocaleLowerCase();
    const startDate = this.dateFrom();
    const endDate = this.dateTo();
    const currency = this.currencyFilter();
    const status = this.statusFilter();

    return this.summaryRows().filter((row) => {
      if (startDate && row.date < startDate) return false;
      if (endDate && row.date > endDate) return false;
      if (status !== 'ALL' && row.status !== status) return false;
      if (
        currency !== 'ALL' &&
        row.sourceCurrency !== currency &&
        row.destinationCurrency !== currency
      ) {
        return false;
      }
      if (!search) return true;
      return `${row.id} ${row.label} ${row.status} ${row.sourceCurrency} ${row.destinationCurrency}`
        .toLocaleLowerCase()
        .includes(search);
    });
  });

  async ngOnInit(): Promise<void> {
    await this.loadData();
  }

  async loadData(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');
    try {
      const [
        ledgerRes,
        paymentRes,
        disbursementRes,
        executionRes,
        orderProfitRes,
        operationProfitRes,
        ownerAccountRes,
      ] = await Promise.all([
        this.supabase.getAllCashLedger({ includeReversed: true }),
        this.supabase.getAllPaymentBalances(),
        this.supabase.getAllDisbursementQueue(),
        this.supabase.getAllDisbursementExecutions(),
        this.supabase.getOrderProfitability(),
        this.supabase.getAllOperationProfitability(),
        this.supabase.getOwnerAccounts(),
      ]);

      const firstError =
        ledgerRes.error ??
        paymentRes.error ??
        disbursementRes.error ??
        executionRes.error ??
        orderProfitRes.error ??
        operationProfitRes.error ??
        ownerAccountRes.error;
      if (firstError) {
        this.errorMessage.set(`No se pudo cargar el Centro Financiero: ${firstError.message}`);
        return;
      }

      this.ledgerEntries.set(ledgerRes.data ?? []);
      this.payments.set(paymentRes.data ?? []);
      this.disbursements.set(disbursementRes.data ?? []);
      this.executions.set(executionRes.data ?? []);
      this.orderProfitability.set(orderProfitRes.data ?? []);
      this.operationProfitability.set(operationProfitRes.data ?? []);
      this.ownerAccounts.set(ownerAccountRes.data ?? []);
    } catch (error: unknown) {
      this.errorMessage.set(
        `No se pudo cargar el Centro Financiero: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.loading.set(false);
    }
  }

  clearFilters(): void {
    this.searchText.set('');
    this.dateFrom.set('');
    this.dateTo.set('');
    this.directionFilter.set('ALL');
    this.currencyFilter.set('ALL');
    this.accountFilter.set('ALL');
    this.categoryFilter.set('ALL');
    this.statusFilter.set('ALL');
  }

  onDirectionChange(event: Event): void {
    const value = (event.target as HTMLSelectElement).value;
    this.directionFilter.set(
      value === 'INGRESO' || value === 'EGRESO' || value === 'SOLICITUD' ? value : 'ALL'
    );
  }

  onCurrencyChange(event: Event): void {
    this.currencyFilter.set((event.target as HTMLSelectElement).value || 'ALL');
  }

  onAccountChange(event: Event): void {
    this.accountFilter.set((event.target as HTMLSelectElement).value || 'ALL');
  }

  onCategoryChange(event: Event): void {
    this.categoryFilter.set((event.target as HTMLSelectElement).value || 'ALL');
  }

  onStatusChange(event: Event): void {
    this.statusFilter.set((event.target as HTMLSelectElement).value || 'ALL');
  }

  getDirectionLabel(direction: FinancialMovementDirection): string {
    if (direction === 'INGRESO') return 'Ingreso';
    if (direction === 'EGRESO') return 'Egreso';
    return 'Solicitado';
  }

  directionClass(direction: FinancialMovementDirection): string {
    if (direction === 'INGRESO') {
      return 'inline-flex rounded-full bg-emerald-100 px-2 py-0.5 font-semibold text-emerald-800';
    }
    if (direction === 'EGRESO') {
      return 'inline-flex rounded-full bg-rose-100 px-2 py-0.5 font-semibold text-rose-800';
    }
    return 'inline-flex rounded-full bg-amber-100 px-2 py-0.5 font-semibold text-amber-800';
  }

  getStatusLabel(status: string): string {
    switch (status) {
      case 'PENDING_VERIFICATION':
        return 'Pendiente de confirmar';
      case 'CONFIRMED':
        return 'Confirmado';
      case 'CREDIT_RECEIVABLE':
        return 'Crédito por cobrar';
      case 'PENDING':
        return 'Pendiente';
      case 'PARTIAL':
        return 'Parcial';
      case 'COMPLETED':
        return 'Completado';
      case 'CANCELLED':
        return 'Cancelado';
      case 'ACTIVE':
        return 'Activo';
      case 'REVERSED':
      case 'REVERSAL_ENTRY':
        return 'Reversado';
      case 'OPEN':
        return 'Abierta';
      default:
        return status || '—';
    }
  }

  canCorrect(row: FinancialMovementRow): boolean {
    if (row.source === 'ledger') {
      return row.status === 'ACTIVE' && Boolean(row.ledgerEntryId);
    }
    return true;
  }

  getCorrectionQuery(row: FinancialMovementRow): Record<string, string> {
    if (row.source === 'payment' && row.paymentId) {
      return { tab: 'integral', correctionPaymentId: row.paymentId };
    }
    if (row.source === 'disbursement' && row.disbursementId) {
      return { tab: 'integral', correctionDisbursementId: row.disbursementId };
    }
    if (row.source === 'execution' && row.executionId) {
      return { tab: 'integral', correctionExecutionId: row.executionId };
    }
    return { editEntryId: row.ledgerEntryId ?? '' };
  }

  getExecutionQuery(row: FinancialMovementRow): Record<string, string> {
    return { tab: 'universal', universalDisbursementId: row.disbursementId ?? '' };
  }

  async confirmPayment(row: FinancialMovementRow): Promise<void> {
    if (!row.paymentId || !row.canConfirm || this.savingId()) return;

    this.savingId.set(row.id);
    this.errorMessage.set('');
    this.successMessage.set('');
    try {
      const { data, error } = await this.supabase.confirmOperationPayment({
        p_payment_id: row.paymentId,
        p_notes: `Confirmación desde Centro Financiero (${row.operationCode})`,
      });
      if (error || !data) {
        this.errorMessage.set(error?.message ?? 'No se pudo confirmar el pago.');
        return;
      }
      this.successMessage.set(`Pago de ${row.amount} ${row.currency} confirmado.`);
      await this.loadData();
    } catch (error: unknown) {
      this.errorMessage.set(
        `No se pudo confirmar el pago: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.savingId.set(null);
    }
  }

  isSummaryExpanded(id: string): boolean {
    return this.expandedSummaryIds().has(id);
  }

  toggleSummary(id: string): void {
    const expanded = new Set(this.expandedSummaryIds());
    if (expanded.has(id)) expanded.delete(id);
    else expanded.add(id);
    this.expandedSummaryIds.set(expanded);
  }

  ledgerEntriesForOrder(orderId: string): CashLedgerEntry[] {
    return this.ledgerEntries().filter((entry) => entry.order_id === orderId);
  }

  movementsForSummary(summary: FinancialOrderSummaryRow): FinancialMovementRow[] {
    return this.movementRows().filter((movement) =>
      summary.kind === 'order'
        ? movement.orderId === summary.id
        : movement.operationId === summary.id
    );
  }

  exportExcel(): void {
    const movementRows = this.filteredMovements().map((row) => ({
      Fecha: row.date,
      Orden: row.orderId ?? '',
      Operacion: row.operationCode,
      Identificador: row.id,
      Movimiento: row.label,
      Direccion: row.direction,
      Categoria: row.category ? getCashCategoryLabel(row.category) : row.label,
      Moneda: row.currency,
      Cuenta: row.accountLabel,
      Monto: row.amount,
      'Tasa aplicada': row.rate ?? '',
      'Tipo de tasa': row.rateLabel,
      'USDT congelados': row.usdtAmount ?? '',
      'Monto entregado': row.deliveredAmount ?? '',
      'Moneda entregada': row.deliveredCurrency ?? '',
      Comision: row.feeAmount ?? '',
      'Moneda de comision': row.feeCurrency ?? '',
      'Comision USDT': row.feeUsdtAmount ?? '',
      'Ganancia neta USDT': row.netProfitUsdt ?? '',
      Estado: this.getStatusLabel(row.status),
      Nota: row.notes,
    }));
    const summaryRows = this.filteredSummaries().map((row) => ({
      Fecha: row.date,
      Tipo: row.kind === 'order' ? 'Orden' : 'Operación',
      Identificador: row.id,
      Descripcion: row.label,
      Estado: this.getStatusLabel(row.status),
      'Monto recibido': row.sourceAmount,
      'Moneda recibida': row.sourceCurrency,
      'Monto enviado': row.destinationAmount,
      'Moneda enviada': row.destinationCurrency,
      'Tasa origen': row.rate ?? '',
      'USDT recibido': row.receivedUsdt,
      'USDT enviado': row.paidUsdt,
      'Comisiones USDT': row.feesUsdt,
      'Ganancia bruta USDT': row.grossProfitUsdt,
      'Ganancia neta USDT': row.netProfitUsdt,
      'Margen neto (%)': row.netMarginPct,
      Movimientos: row.movementCount,
    }));

    const sheets =
      this.activeView() === 'movements'
        ? [{ sheetName: 'Movimientos', rows: movementRows }]
        : [{ sheetName: 'Resumen', rows: summaryRows }];
    this.excelExport.exportToExcel(`centro-financiero-${getTodayIsoDate()}.xlsx`, sheets);
  }
}
