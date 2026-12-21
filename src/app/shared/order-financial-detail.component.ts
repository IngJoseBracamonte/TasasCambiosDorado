import { DecimalPipe } from '@angular/common';
import { Component, computed, EventEmitter, input, Output } from '@angular/core';
import {
  CashLedgerEntry,
  formatShortDateTime,
  getCashCategoryLabel,
  OwnerAccount,
} from '../models/accounting.models';
import {
  buildOrderMovementRows,
  OrderMovementDetailRow,
  summarizeOrderMovementRows,
} from '../models/order-financial-detail.models';

@Component({
  selector: 'app-order-financial-detail',
  standalone: true,
  imports: [DecimalPipe],
  template: `
    <div class="space-y-3 rounded-lg border border-slate-200 bg-slate-50 p-4">
      <div class="grid grid-cols-2 gap-2 text-xs sm:grid-cols-4">
        <p>
          <span class="font-semibold">Ingresos:</span> {{ summary().incomeCount }} ·
          {{ summary().incomeUsdt | number: '1.2-8' }} USDT con dato
          @if (summary().incomeMissingUsdtCount > 0) { · {{ summary().incomeMissingUsdtCount }} sin dato }
        </p>
        <p>
          <span class="font-semibold">Envíos:</span> {{ summary().payoutCount }} ·
          {{ summary().payoutUsdt | number: '1.2-8' }} USDT con dato
          @if (summary().payoutMissingUsdtCount > 0) { · {{ summary().payoutMissingUsdtCount }} sin dato }
        </p>
        <p>
          <span class="font-semibold">Gastos:</span> {{ summary().feeCount }} ·
          {{ summary().feeUsdt | number: '1.2-8' }} USDT con dato
          @if (summary().feeMissingUsdtCount > 0) { · {{ summary().feeMissingUsdtCount }} sin dato }
        </p>
        @if (summary().unlinkedFeeCount > 0) {
          <p class="text-amber-800">{{ summary().unlinkedFeeCount }} gasto(s) sin envío individual identificable.</p>
        }
      </div>

      @if (rows().length === 0) {
        <p class="text-xs text-slate-500">No hay movimientos de ingreso o envío asociados a esta orden.</p>
      } @else {
        <div class="overflow-x-auto rounded-lg border border-slate-200 bg-white">
          <table class="min-w-full text-xs text-left">
            <thead class="bg-slate-100 text-slate-600">
              <tr>
                <th class="px-3 py-2">Detalle</th>
                <th class="px-3 py-2">Fecha</th>
                <th class="px-3 py-2">Cuenta</th>
                <th class="px-3 py-2">Dueño / Cuenta</th>
                <th class="px-3 py-2 text-right">Monto</th>
                <th class="px-3 py-2 text-right">USDT oficial</th>
                <th class="px-3 py-2">Nota</th>
                @if (editable()) {
                  <th class="px-3 py-2 text-right">Acción</th>
                }
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-100">
              @for (row of rows(); track row.id) {
                <tr>
                  <td class="px-3 py-2 font-medium text-slate-800">
                    {{ row.label }}
                    <span class="block text-[10px] font-normal text-slate-500">
                      {{ getCategoryLabel(row.category) }} · Proceso {{ row.processedDate }} · Ingresado {{ formatDateTime(row.enteredAt) }}
                    </span>
                  </td>
                  <td class="px-3 py-2 whitespace-nowrap text-slate-600">{{ row.operationDate }}</td>
                  <td class="px-3 py-2 whitespace-nowrap font-semibold text-slate-700">{{ row.accountCode }}</td>
                  <td class="px-3 py-2 whitespace-nowrap text-slate-600">{{ row.ownerLabel }}</td>
                  <td class="px-3 py-2 whitespace-nowrap text-right font-mono">
                    {{ row.amount | number: '1.2-8' }} {{ row.accountCode }}
                  </td>
                  <td class="px-3 py-2 whitespace-nowrap text-right font-mono">
                    @if (row.usdtAmount === null) {
                      No disponible
                    } @else {
                      {{ row.usdtAmount | number: '1.2-8' }}
                    }
                  </td>
                  <td class="px-3 py-2 text-slate-500">{{ row.notes || '—' }}</td>
                  @if (editable()) {
                    <td class="px-3 py-2 text-right">
                      <button
                        type="button"
                        (click)="editRequested.emit(row.id)"
                        class="rounded-md bg-amber-50 px-2.5 py-1 font-semibold text-amber-800"
                      >
                        Editar
                      </button>
                    </td>
                  }
                </tr>
              }
            </tbody>
          </table>
        </div>
        <p class="text-[11px] text-slate-500">
          Los equivalentes USDT son los valores registrados con cada movimiento; no se recalculan con tasas actuales.
        </p>
      }
    </div>
  `,
})
export class OrderFinancialDetailComponent {
  readonly getCategoryLabel = getCashCategoryLabel;
  readonly entries = input.required<CashLedgerEntry[]>();
  readonly ownerAccounts = input.required<OwnerAccount[]>();
  readonly editable = input(false);
  @Output() readonly editRequested = new EventEmitter<string>();
  readonly rows = computed(() => buildOrderMovementRows(this.entries(), this.ownerAccounts()));
  readonly summary = computed(() => summarizeOrderMovementRows(this.rows()));

  formatDateTime = formatShortDateTime;
}
