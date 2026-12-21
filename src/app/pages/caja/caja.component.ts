import { CommonModule } from '@angular/common';
import { Component, computed, DestroyRef, inject, OnInit, signal, viewChild } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { FormsModule } from '@angular/forms';
import { ActivatedRoute, Router } from '@angular/router';
import {
  BinanceAccount,
  CashCategory,
  CashEntryType,
  CashLedgerEntry,
  DailyRate,
  DisbursementExecution,
  DisbursementQueueItem,
  formatShortDateTime,
  generateIdempotencyKey,
  getCashCategoryLabel,
  getCashEntryTypeLabel,
  getEditableCashCategories,
  getCurrentCutoffPeriod,
  getDisbursementStatusLabel,
  getOrderStatusLabel,
  getTodayIsoDate,
  isOwnerAccountCompatible,
  OPERATING_EXPENSE_CATEGORIES,
  OwnerAccount,
  P2pDirection,
  PaymentBalanceView,
  RemittanceOrder,
  roundToDecimals,
  VALID_CASH_LEDGER_CATEGORIES,
} from '../../models/accounting.models';
import { ExcelExportService } from '../../services/excel-export.service';
import {
  RemittanceFormSubmission,
  RemittanceOrderFormComponent,
} from '../../shared/remittance-order-form.component';
import { SupabaseService } from '../../services/supabase.service';

type ControlTab =
  | 'entry'
  | 'p2p'
  | 'payout'
  | 'transfer'
  | 'remittance'
  | 'rates'
  | 'confirm'
  | 'universal'
  | 'integral';

interface DailyLedgerGroup {
  date: string;
  entries: CashLedgerEntry[];
  totalIngresos: number;
  totalEgresos: number;
}

interface NonVesOrderQueueItem {
  order: RemittanceOrder;
  paidAmount: number;
  remainingAmount: number;
}

@Component({
  selector: 'app-caja',
  standalone: true,
  imports: [CommonModule, FormsModule, RemittanceOrderFormComponent],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">💸 Caja & Operador Control</h1>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <button
            type="button"
            (click)="exportLedgerExcel()"
            [disabled]="loading() || filteredLedger().length === 0"
            class="px-3.5 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-medium transition disabled:opacity-50"
          >
            Exportar Movimientos a Excel
          </button>

          <button
            type="button"
            (click)="exportCountriesToBsExcel()"
            [disabled]="loading() || exportingOrders()"
            class="px-3.5 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-medium transition disabled:opacity-50"
          >
            {{ exportingOrders() ? 'Exportando...' : 'Exportar Países → Bs (Excel)' }}
          </button>

          <button
            type="button"
            (click)="loadAll()"
            [disabled]="loading()"
            class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
          >
            {{ loading() ? 'Actualizando...' : 'Actualizar Caja' }}
          </button>
        </div>
      </div>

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

      <!-- Paneles rápidos de Operador Control -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="border-b border-slate-200 px-4 pt-3 flex flex-wrap gap-2 bg-slate-50">
          <button
            type="button"
            (click)="activeTab.set('entry')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'entry'
                ? 'bg-white border-amber-600 text-amber-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            1. Ingreso / Egreso / Salidas Jefe
          </button>

          <button
            type="button"
            (click)="activeTab.set('p2p')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'p2p'
                ? 'bg-white border-amber-600 text-amber-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            2. Conversión P2P ↔ USDT
          </button>

          <button
            type="button"
            (click)="activeTab.set('payout')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'payout'
                ? 'bg-white border-amber-600 text-amber-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            3. Pago Internacional (≠ VES)
            @if (nonVesQueue().length > 0) {
              <span class="ml-1.5 px-1.5 py-0.5 text-xs rounded-full bg-amber-100 text-amber-800">
                {{ nonVesQueue().length }}
              </span>
            }
          </button>

          <button
            type="button"
            (click)="activeTab.set('transfer')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'transfer'
                ? 'bg-white border-amber-600 text-amber-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            4. Traspaso entre Cuentas
          </button>

          <button
            type="button"
            (click)="activeTab.set('remittance')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'remittance'
                ? 'bg-white border-amber-600 text-amber-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            5. Envío Control (ATC)
          </button>

          <button
            type="button"
            (click)="activeTab.set('confirm')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'confirm'
                ? 'bg-white border-emerald-600 text-emerald-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            ✅ Confirmar Pagos
            @if (pendingVerificationPayments().length > 0) {
              <span class="ml-1.5 px-1.5 py-0.5 text-xs rounded-full bg-rose-100 text-rose-800">
                {{ pendingVerificationPayments().length }}
              </span>
            }
          </button>

          <button
            type="button"
            (click)="activeTab.set('universal')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'universal'
                ? 'bg-white border-amber-600 text-amber-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            🌐 Ejecutor Universal
            @if (universalQueue().length > 0) {
              <span class="ml-1.5 px-1.5 py-0.5 text-xs rounded-full bg-amber-100 text-amber-800">
                {{ universalQueue().length }}
              </span>
            }
          </button>

          <button
            type="button"
            (click)="activeTab.set('integral')"
            class="px-4 py-2 text-sm font-medium rounded-t-lg border-b-2 transition"
            [ngClass]="
              activeTab() === 'integral'
                ? 'bg-white border-indigo-600 text-indigo-700'
                : 'border-transparent text-slate-600 hover:text-slate-800'
            "
          >
            🛡️ Corrección Integral
          </button>
        </div>

        <div class="p-6">
          <!-- TAB 1: Nuevo Ingreso / Egreso Manual -->
          @if (activeTab() === 'entry') {
            <form (ngSubmit)="submitCashEntry()" class="grid grid-cols-1 md:grid-cols-4 gap-4">
              <div>
                <label for="ce-date" class="block text-xs font-medium text-slate-700 mb-1">Fecha</label>
                <input
                  id="ce-date"
                  type="date"
                  [ngModel]="entryDate()"
                  (ngModelChange)="entryDate.set($event)"
                  name="entryDate"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="ce-cutoff" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha de Corte
                </label>
                <input
                  id="ce-cutoff"
                  type="date"
                  [ngModel]="entryCutoff()"
                  (ngModelChange)="entryCutoff.set($event)"
                  name="entryCutoff"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="ce-category" class="block text-xs font-medium text-slate-700 mb-1">
                  Categoría
                </label>
                <select
                  id="ce-category"
                  [ngModel]="entryCategory()"
                  (ngModelChange)="onEntryCategoryChange($event)"
                  name="entryCategory"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="SALIDA_JEFE">Salida del Jefe (Sin ganancia)</option>
                  <option value="SALIDA_CONTROL">Salida por Control (Sin ganancia)</option>
                  <option value="ENTRADA_JEFE">Entrada / Fondeo del Jefe (Sin ganancia)</option>
                  <option value="GASTO_BANCARIO">Gasto Bancario Explícito (4x1000 / Comisión fija)</option>
                  <option value="AJUSTE">Ajuste Manual</option>
                </select>
              </div>

              <div>
                <label for="ce-type" class="block text-xs font-medium text-slate-700 mb-1">
                  Tipo de Movimiento
                </label>
                <select
                  id="ce-type"
                  [ngModel]="entryType()"
                  (ngModelChange)="entryType.set($event)"
                  [disabled]="isEntryTypeLocked()"
                  name="entryType"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white disabled:bg-slate-100"
                >
                  <option value="EGRESO">Egreso</option>
                  <option value="INGRESO">Ingreso</option>
                </select>
              </div>

              <div>
                <label for="ce-account" class="block text-xs font-medium text-slate-700 mb-1">
                  Moneda
                </label>
                <select
                  id="ce-account"
                  [ngModel]="entryAccount()"
                  (ngModelChange)="onEntryAccountChange($event)"
                  name="entryAccount"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  @for (acc of accounts(); track acc.code) {
                    <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                  }
                </select>
              </div>

              <div>
                <label for="ce-owner-account" class="block text-xs font-medium text-slate-700 mb-1">
                  Cuenta por Dueño / Sin Dueño
                </label>
                <select
                  id="ce-owner-account"
                  [ngModel]="entryOwnerAccountId()"
                  (ngModelChange)="entryOwnerAccountId.set($event)"
                  name="entryOwnerAccountId"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="">Sin Dueño (Fondos Jefe / Externo)</option>
                  @for (oa of availableEntryOwnerAccounts(); track oa.id) {
                    <option [value]="oa.id">
                      {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                    </option>
                  }
                </select>
              </div>

              <div>
                <label for="ce-amount" class="block text-xs font-medium text-slate-700 mb-1">
                  Monto Exacto ({{ entryAccount() }})
                </label>
                <input
                  id="ce-amount"
                  type="number"
                  step="0.0001"
                  min="0.0001"
                  [ngModel]="entryAmount()"
                  (ngModelChange)="entryAmount.set(+$event)"
                  name="entryAmount"
                  required
                  placeholder="Ej. 12000"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="ce-notes" class="block text-xs font-medium text-slate-700 mb-1">
                  Nota / Concepto Exacto
                </label>
                <input
                  id="ce-notes"
                  type="text"
                  [ngModel]="entryNotes()"
                  (ngModelChange)="entryNotes.set($event)"
                  name="entryNotes"
                  placeholder="Ej. 4x1000 Bancolombia / Comisión 300 CLP"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="md:col-span-4 flex flex-wrap items-center justify-between gap-3">
                @if (isBossOrControlCategory()) {
                  <div class="px-3 py-2 rounded-lg bg-sky-50 border border-sky-200 text-sky-900 text-xs flex-1">
                    <strong>Aviso:</strong> Las salidas del Jefe, salidas por Control y entradas del Jefe ajustan los saldos de caja y cuentas sin alterar la ganancia comercial.
                  </div>
                } @else {
                  <p class="text-xs text-slate-500">
                    Los gastos bancarios siempre se registran por su monto exacto como egreso (sin autocalcular porcentajes).
                  </p>
                }
                <button
                  type="submit"
                  [disabled]="saving()"
                  class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
                >
                  {{ saving() ? 'Guardando...' : 'Registrar en Caja' }}
                </button>
              </div>
            </form>
          }

          <!-- TAB 2: Conversión P2P Moneda <-> USDT -->
          @if (activeTab() === 'p2p') {
            <form (ngSubmit)="submitP2p()" class="grid grid-cols-1 md:grid-cols-4 gap-4">
              <div>
                <label for="p2p-date" class="block text-xs font-medium text-slate-700 mb-1">Fecha</label>
                <input
                  id="p2p-date"
                  type="date"
                  [ngModel]="p2pDate()"
                  (ngModelChange)="p2pDate.set($event)"
                  name="p2pDate"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="p2p-cutoff" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha de Corte
                </label>
                <input
                  id="p2p-cutoff"
                  type="date"
                  [ngModel]="p2pCutoff()"
                  (ngModelChange)="p2pCutoff.set($event)"
                  name="p2pCutoff"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="p2p-acc" class="block text-xs font-medium text-slate-700 mb-1">
                  Moneda Operativa (≠ USDT)
                </label>
                <select
                  id="p2p-acc"
                  [ngModel]="p2pCurrencyAccount()"
                  (ngModelChange)="onP2pCurrencyChange($event)"
                  name="p2pCurrencyAccount"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  @for (acc of nonUsdtAccounts(); track acc.code) {
                    <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                  }
                </select>
              </div>

              <div>
                <label for="p2p-dir" class="block text-xs font-medium text-slate-700 mb-1">
                  Dirección del Pase
                </label>
                <select
                  id="p2p-dir"
                  [ngModel]="p2pDirection()"
                  (ngModelChange)="p2pDirection.set($event)"
                  name="p2pDirection"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="TO_USDT">Compra USDT (Sale Moneda / Entra USDT)</option>
                  <option value="FROM_USDT">Venta USDT (Sale USDT / Entra Moneda)</option>
                </select>
              </div>

              <div>
                <label for="p2p-owner-acc" class="block text-xs font-medium text-slate-700 mb-1">
                  Cuenta por Dueño ({{ p2pCurrencyAccount() }})
                </label>
                <select
                  id="p2p-owner-acc"
                  [ngModel]="p2pOwnerAccountId()"
                  (ngModelChange)="p2pOwnerAccountId.set($event)"
                  name="p2pOwnerAccountId"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="">Sin Dueño (Fondos Jefe / Externo)</option>
                  @for (oa of availableP2pOwnerAccounts(); track oa.id) {
                    <option [value]="oa.id">
                      {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                    </option>
                  }
                </select>
              </div>

              <div>
                <label for="p2p-usdt-owner-acc" class="block text-xs font-medium text-slate-700 mb-1">
                  Cuenta USDT (Opcional)
                </label>
                <select
                  id="p2p-usdt-owner-acc"
                  [ngModel]="p2pUsdtOwnerAccountId()"
                  (ngModelChange)="p2pUsdtOwnerAccountId.set($event)"
                  name="p2pUsdtOwnerAccountId"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="">Sin Dueño (Fondos Jefe / Externo)</option>
                  @for (oa of availableUsdtOwnerAccounts(); track oa.id) {
                    <option [value]="oa.id">
                      {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                    </option>
                  }
                </select>
              </div>

              <div>
                <label for="p2p-cur-amt" class="block text-xs font-medium text-slate-700 mb-1">
                  Monto {{ p2pCurrencyAccount() }}
                </label>
                <input
                  id="p2p-cur-amt"
                  type="number"
                  step="0.0001"
                  min="0.0001"
                  [ngModel]="p2pCurrencyAmount()"
                  (ngModelChange)="p2pCurrencyAmount.set(+$event)"
                  name="p2pCurrencyAmount"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="p2p-usdt-amt" class="block text-xs font-medium text-slate-700 mb-1">
                  Monto USDT
                </label>
                <input
                  id="p2p-usdt-amt"
                  type="number"
                  step="0.0001"
                  min="0.0001"
                  [ngModel]="p2pUsdtAmount()"
                  (ngModelChange)="p2pUsdtAmount.set(+$event)"
                  name="p2pUsdtAmount"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="md:col-span-2">
                <label for="p2p-notes" class="block text-xs font-medium text-slate-700 mb-1">
                  Nota / Referencia Binance P2P
                </label>
                <input
                  id="p2p-notes"
                  type="text"
                  [ngModel]="p2pNotes()"
                  (ngModelChange)="p2pNotes.set($event)"
                  name="p2pNotes"
                  placeholder="Ej. Compra P2P BRL a 5.72"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="md:col-span-4 flex flex-wrap items-center justify-between gap-3">
                <div class="p-2.5 rounded-lg bg-amber-50 border border-amber-200 text-xs text-amber-900">
                  Tasa implícita referencial:
                  <strong class="ml-1">
                    {{ impliedP2pRate() !== null ? (impliedP2pRate() | number: '1.2-4') : '—' }}
                    {{ p2pCurrencyAccount() }} / USDT
                  </strong>
                  (Esta operación actualiza el promedio ponderado P2P real del día).
                </div>

                <button
                  type="submit"
                  [disabled]="saving()"
                  class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
                >
                  {{ saving() ? 'Registrando...' : 'Registrar Conversión P2P' }}
                </button>
              </div>
            </form>
          }

          <!-- TAB 3: Pago Internacional != VES -->
          @if (activeTab() === 'payout') {
            <div class="grid grid-cols-1 lg:grid-cols-2 gap-6">
              <div class="space-y-2">
                <h3 class="text-sm font-semibold text-slate-700">
                  Órdenes Internacionales Pendientes / Parciales (≠ VES)
                </h3>
                @if (nonVesQueue().length === 0) {
                  <div class="p-6 rounded-lg bg-slate-50 border border-dashed border-slate-300 text-sm text-slate-500 text-center">
                    No hay órdenes internacionales pendientes de pago.
                  </div>
                } @else {
                  <div class="divide-y divide-slate-200 border border-slate-200 rounded-lg overflow-hidden">
                    @for (item of nonVesQueue(); track item.order.id) {
                      <div
                        class="p-3 hover:bg-slate-50 cursor-pointer flex items-center justify-between gap-2"
                        [ngClass]="{
                          'bg-amber-50/80': selectedIntlOrderId() === item.order.id
                        }"
                        (click)="selectIntlOrder(item)"
                      >
                        <div>
                          <div class="text-sm font-semibold text-slate-800">
                            {{ item.order.origin_account }} → {{ item.order.destination_account }}
                            <span class="text-xs font-normal text-slate-500">({{ getOrderStatusLabel(item.order.status) }})</span>
                          </div>
                          <div class="text-xs text-slate-500">
                            {{ item.order.operation_date }} · #{{ item.order.id.slice(0, 8) }}
                            @if (item.order.notes) {
                              · {{ item.order.notes }}
                            }
                          </div>
                        </div>
                        <div class="text-right font-mono text-xs">
                          <div>Sol: {{ item.order.amount_to_deliver_dest | number: '1.2-4' }} {{ item.order.destination_account }}</div>
                          <div class="text-amber-700 font-semibold">
                            Rest: {{ item.remainingAmount | number: '1.2-4' }} {{ item.order.destination_account }}
                          </div>
                        </div>
                      </div>
                    }
                  </div>
                }
              </div>

              <div>
                @if (selectedIntlItem(); as sel) {
                  <form (ngSubmit)="submitIntlPayout()" class="space-y-3 bg-slate-50 p-4 rounded-lg border border-slate-200">
                    <div class="text-sm font-semibold text-slate-800">
                      Pagar Orden #{{ sel.order.id.slice(0, 8) }} ({{ sel.order.origin_account }} → {{ sel.order.destination_account }})
                    </div>

                    <div class="grid grid-cols-2 gap-3">
                      <div>
                        <label for="intl-amt" class="block text-xs font-medium text-slate-700 mb-1">
                          Monto Pago ({{ sel.order.destination_account }})
                        </label>
                        <input
                          id="intl-amt"
                          type="number"
                          step="0.0001"
                          min="0.0001"
                          [ngModel]="intlPayoutAmount()"
                          (ngModelChange)="intlPayoutAmount.set(+$event)"
                          name="intlPayoutAmount"
                          required
                          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                        />
                      </div>

                      <div>
                        <label for="intl-date" class="block text-xs font-medium text-slate-700 mb-1">
                          Fecha Pago
                        </label>
                        <input
                          id="intl-date"
                          type="date"
                          [ngModel]="intlPayoutDate()"
                          (ngModelChange)="intlPayoutDate.set($event)"
                          name="intlPayoutDate"
                          required
                          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                        />
                      </div>
                    </div>

                    <div>
                      <label for="intl-owner-acc" class="block text-xs font-medium text-slate-700 mb-1">
                        Cuenta de Salida ({{ sel.order.destination_account }})
                      </label>
                      <select
                        id="intl-owner-acc"
                        [ngModel]="intlOwnerAccountId()"
                        (ngModelChange)="intlOwnerAccountId.set($event)"
                        name="intlOwnerAccountId"
                        class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                      >
                        <option value="">Sin Dueño (Fondos Jefe / Externo)</option>
                        @for (oa of availableIntlOwnerAccounts(); track oa.id) {
                          <option [value]="oa.id">
                            {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                          </option>
                        }
                      </select>
                    </div>

                    <div>
                      <label for="intl-notes" class="block text-xs font-medium text-slate-700 mb-1">
                        Referencia de Transferencia
                      </label>
                      <input
                        id="intl-notes"
                        type="text"
                        [ngModel]="intlPayoutNotes()"
                        (ngModelChange)="intlPayoutNotes.set($event)"
                        name="intlPayoutNotes"
                        placeholder="Ej. Transferencia BancoEstado / PIX"
                        class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                      />
                    </div>

                    <div class="grid grid-cols-2 gap-3 pt-2 border-t border-slate-200">
                      <div>
                        <label for="intl-fee" class="block text-xs font-medium text-slate-700 mb-1">
                          Gasto Bancario Exacto (Opcional)
                        </label>
                        <input
                          id="intl-fee"
                          type="number"
                          step="0.0001"
                          min="0"
                          [ngModel]="intlBankFeeAmount()"
                          (ngModelChange)="intlBankFeeAmount.set(+$event)"
                          name="intlBankFeeAmount"
                          placeholder="Ej. 300"
                          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                        />
                      </div>

                      <div>
                        <label for="intl-fee-acc" class="block text-xs font-medium text-slate-700 mb-1">
                          Moneda del Gasto
                        </label>
                        <select
                          id="intl-fee-acc"
                          [ngModel]="intlBankFeeAccount()"
                          (ngModelChange)="intlBankFeeAccount.set($event)"
                          name="intlBankFeeAccount"
                          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                        >
                          @for (acc of accounts(); track acc.code) {
                            <option [value]="acc.code">{{ acc.code }}</option>
                          }
                        </select>
                      </div>
                    </div>

                    @if (intlBankFeeAmount() > 0) {
                      <div>
                        <label for="intl-fee-notes" class="block text-xs font-medium text-slate-700 mb-1">
                          Detalle del Gasto Bancario
                        </label>
                        <input
                          id="intl-fee-notes"
                          type="text"
                          [ngModel]="intlBankFeeNotes()"
                          (ngModelChange)="intlBankFeeNotes.set($event)"
                          name="intlBankFeeNotes"
                          placeholder="Ej. Comisión BancoEstado 300 CLP"
                          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                        />
                      </div>
                    }

                    <button
                      type="submit"
                      [disabled]="saving()"
                      class="w-full bg-amber-600 hover:bg-amber-700 text-white font-semibold py-2 rounded-lg text-sm transition disabled:opacity-50"
                    >
                      {{ saving() ? 'Registrando...' : 'Confirmar Pago Internacional' }}
                    </button>
                  </form>
                } @else {
                  <div class="p-6 rounded-lg bg-slate-50 border border-dashed border-slate-300 text-sm text-slate-500 text-center">
                    Selecciona una orden de la lista izquierda para registrar su pago y gasto bancario explícito (ej. 300 CLP BancoEstado).
                  </div>
                }
              </div>
            </div>
          }

          <!-- TAB 4: Traspaso entre Cuentas -->
          @if (activeTab() === 'transfer') {
            <form (ngSubmit)="submitInternalTransfer()" class="grid grid-cols-1 md:grid-cols-3 gap-4">
              <div>
                <label for="tr-from" class="block text-xs font-medium text-slate-700 mb-1">
                  Cuenta Origen (Sale el saldo)
                </label>
                <select
                  id="tr-from"
                  [ngModel]="transferFromAccountId()"
                  (ngModelChange)="onTransferFromChange($event)"
                  name="transferFromAccountId"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="">Selecciona cuenta origen...</option>
                  @for (oa of activeOwnerAccounts(); track oa.id) {
                    <option [value]="oa.id">
                      {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                    </option>
                  }
                </select>
              </div>

              <div>
                <label for="tr-to" class="block text-xs font-medium text-slate-700 mb-1">
                  Cuenta Destino (Recibe el saldo)
                </label>
                <select
                  id="tr-to"
                  [ngModel]="transferToAccountId()"
                  (ngModelChange)="transferToAccountId.set($event)"
                  name="transferToAccountId"
                  required
                  [disabled]="!transferFromAccountId()"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white disabled:bg-slate-100"
                >
                  <option value="">Selecciona cuenta destino...</option>
                  @for (oa of availableTransferTargetAccounts(); track oa.id) {
                    <option [value]="oa.id">
                      {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                    </option>
                  }
                </select>
              </div>

              <div>
                <label for="tr-amount" class="block text-xs font-medium text-slate-700 mb-1">
                  Monto a Traspasar
                  @if (selectedTransferFromAccount(); as fromAcc) {
                    ({{ fromAcc.account_code }})
                  }
                </label>
                <input
                  id="tr-amount"
                  type="number"
                  step="0.0001"
                  min="0.0001"
                  [ngModel]="transferAmount()"
                  (ngModelChange)="transferAmount.set(+$event)"
                  name="transferAmount"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="tr-date" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha de Traspaso
                </label>
                <input
                  id="tr-date"
                  type="date"
                  [ngModel]="transferDate()"
                  (ngModelChange)="transferDate.set($event)"
                  name="transferDate"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="tr-fee" class="block text-xs font-medium text-slate-700 mb-1">
                  Gasto Bancario en Origen (Opcional)
                </label>
                <input
                  id="tr-fee"
                  type="number"
                  step="0.0001"
                  min="0"
                  [ngModel]="transferBankFee()"
                  (ngModelChange)="transferBankFee.set(+$event)"
                  name="transferBankFee"
                  placeholder="0.00"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="tr-notes" class="block text-xs font-medium text-slate-700 mb-1">
                  Nota / Referencia
                </label>
                <input
                  id="tr-notes"
                  type="text"
                  [ngModel]="transferNotes()"
                  (ngModelChange)="transferNotes.set($event)"
                  name="transferNotes"
                  placeholder="Ej. Fondeo entre cuentas de la misma moneda"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="md:col-span-3 flex flex-wrap items-center justify-between gap-3 pt-1">
                <p class="text-xs text-slate-500">
                  El traspaso mueve saldo en la misma moneda entre dos cuentas con dueño sin afectar la ganancia comercial.
                </p>
                <button
                  type="submit"
                  [disabled]="saving()"
                  class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
                >
                  {{ saving() ? 'Transfiriendo...' : 'Registrar Traspaso' }}
                </button>
              </div>
            </form>
          }

          @if (activeTab() === 'remittance') {
            <div class="space-y-4">
              <div>
                <h2 class="text-lg font-semibold text-slate-800">Registrar orden ATC</h2>
                <p class="text-sm text-slate-500">
                  La vista previa es referencial; el servidor calcula y valida el resultado oficial.
                </p>
              </div>
              <app-remittance-order-form
                [accounts]="accounts()"
                [ownerAccounts]="ownerAccounts()"
                [allowInverse]="true"
                [rateOnly]="true"
                [saving]="saving()"
                submitLabel="Registrar orden ATC"
                (submitted)="submitControlRemittance($event)"
              />

              <section class="space-y-4 border-t border-slate-200 pt-5">
                <div>
                  <h3 class="font-semibold text-slate-800">Cuentas por cobrar de envíos inversos</h3>
                  <p class="text-sm text-slate-500">
                    Los Bs enviados ya salieron de Caja. Registra aquí el ingreso real del monto origen cuando se cobre.
                  </p>
                </div>

                @if (loading()) {
                  <p class="p-5 text-center text-sm text-slate-500">Cargando cuentas por cobrar...</p>
                } @else if (pendingControlReceivables().length === 0) {
                  <p class="p-5 rounded-lg bg-slate-50 border border-dashed border-slate-300 text-center text-sm text-slate-500">
                    No hay montos origen pendientes de cobro.
                  </p>
                } @else {
                  <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
                    <div class="space-y-2">
                      @for (order of pendingControlReceivables(); track order.id) {
                        <button
                          type="button"
                          (click)="selectControlReceivable(order)"
                          [ngClass]="
                            selectedControlReceivableId() === order.id
                              ? 'bg-amber-50 border-amber-400 ring-1 ring-amber-300'
                              : 'bg-white border-slate-200 hover:bg-slate-50'
                          "
                          class="w-full rounded-lg border p-3 text-left transition"
                        >
                          <div class="flex flex-wrap justify-between gap-2">
                            <span class="font-semibold text-slate-800">
                              {{ order.origin_account }} → {{ order.destination_account }}
                            </span>
                            <span class="text-xs text-slate-500">
                              {{ order.voucher_date || order.operation_date }}
                            </span>
                          </div>
                          <div class="mt-1 flex flex-wrap justify-between gap-2 text-sm">
                            <span class="text-amber-800 font-semibold">
                              Por cobrar: {{ order.amount_received_origin | number: '1.2-4' }}
                              {{ order.origin_account }}
                            </span>
                            <span class="text-slate-600">
                              Bs enviados: {{ order.amount_to_deliver_dest | number: '1.2-4' }} VES
                            </span>
                          </div>
                          @if (order.notes) {
                            <p class="mt-1 text-xs text-slate-500">{{ order.notes }}</p>
                          }
                        </button>
                      }
                    </div>

                    @if (selectedControlReceivable(); as selectedReceivable) {
                      <form
                        (ngSubmit)="submitReceivableCollection()"
                        class="space-y-3 rounded-lg border border-slate-200 bg-slate-50 p-4"
                      >
                        <div class="text-sm font-semibold text-slate-800">
                          Registrar cobro de {{ selectedReceivable.amount_received_origin | number: '1.2-4' }}
                          {{ selectedReceivable.origin_account }}
                        </div>

                        <div class="grid grid-cols-1 sm:grid-cols-3 gap-3">
                          <div>
                            <label for="receivable-date" class="block text-xs font-medium text-slate-700 mb-1">
                              Fecha de operación
                            </label>
                            <input
                              id="receivable-date"
                              type="date"
                              [ngModel]="receivableCollectionDate()"
                              (ngModelChange)="receivableCollectionDate.set($event)"
                              name="receivableCollectionDate"
                              required
                              class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-sm"
                            />
                          </div>
                          <div>
                            <label for="receivable-voucher" class="block text-xs font-medium text-slate-700 mb-1">
                              Fecha comprobante
                            </label>
                            <input
                              id="receivable-voucher"
                              type="date"
                              [ngModel]="receivableVoucherDate()"
                              (ngModelChange)="receivableVoucherDate.set($event)"
                              name="receivableVoucherDate"
                              required
                              class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-sm"
                            />
                          </div>
                          <div>
                            <label for="receivable-cutoff" class="block text-xs font-medium text-slate-700 mb-1">
                              Corte
                            </label>
                            <input
                              id="receivable-cutoff"
                              type="date"
                              [ngModel]="receivableCollectionCutoff()"
                              (ngModelChange)="receivableCollectionCutoff.set($event)"
                              name="receivableCollectionCutoff"
                              required
                              class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-sm"
                            />
                          </div>
                        </div>

                        <div>
                          <label for="receivable-owner" class="block text-xs font-medium text-slate-700 mb-1">
                            Cuenta origen (opcional)
                          </label>
                          <select
                            id="receivable-owner"
                            [ngModel]="receivableOwnerAccountId()"
                            (ngModelChange)="receivableOwnerAccountId.set($event)"
                            name="receivableOwnerAccountId"
                            class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
                          >
                            <option value="">Sin Dueño / Fondos externos</option>
                            @for (account of availableReceivableOwnerAccounts(); track account.id) {
                              <option [value]="account.id">
                                {{ account.account_name }} — {{ account.owner_name }} ({{ account.account_code }})
                              </option>
                            }
                          </select>
                        </div>

                        <div>
                          <label for="receivable-notes" class="block text-xs font-medium text-slate-700 mb-1">
                            Nota / comprobante (opcional)
                          </label>
                          <input
                            id="receivable-notes"
                            type="text"
                            [ngModel]="receivableCollectionNotes()"
                            (ngModelChange)="receivableCollectionNotes.set($event)"
                            name="receivableCollectionNotes"
                            placeholder="Referencia del ingreso recibido"
                            class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
                          />
                        </div>

                        <button
                          type="submit"
                          [disabled]="saving()"
                          class="w-full rounded-lg bg-emerald-600 px-4 py-2.5 text-sm font-semibold text-white hover:bg-emerald-700 disabled:opacity-50"
                        >
                          {{ saving() ? 'Registrando cobro...' : 'Registrar ingreso recibido' }}
                        </button>
                      </form>
                    } @else {
                      <div class="p-5 rounded-lg border border-dashed border-slate-300 text-center text-sm text-slate-500">
                        Selecciona un pendiente para registrar su cobro en la moneda origen.
                      </div>
                    }
                  </div>
                }
              </section>
            </div>
          }

          <!-- TAB 5: Tasas Base del Día (/ USDT) -->
          @if (activeTab() === 'rates') {
            <div class="space-y-5">
              <form (ngSubmit)="submitDailyRate()" class="grid grid-cols-1 md:grid-cols-4 gap-4 items-end">
                <div>
                  <label for="dr-date" class="block text-xs font-medium text-slate-700 mb-1">Fecha Tasa</label>
                  <input
                    id="dr-date"
                    type="date"
                    [ngModel]="rateDate()"
                    (ngModelChange)="rateDate.set($event)"
                    name="rateDate"
                    required
                    class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                  />
                </div>

                <div>
                  <label for="dr-acc" class="block text-xs font-medium text-slate-700 mb-1">Moneda Binance</label>
                  <select
                    id="dr-acc"
                    [ngModel]="rateAccountCode()"
                    (ngModelChange)="rateAccountCode.set($event)"
                    name="rateAccountCode"
                    required
                    class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                  >
                    @for (acc of nonUsdtAccounts(); track acc.code) {
                      <option [value]="acc.code">
                        {{ acc.code }} (base: {{ acc.default_usdt_rate | number: '1.2-4' }})
                      </option>
                    }
                  </select>
                </div>

                <div>
                  <label for="dr-val" class="block text-xs font-medium text-slate-700 mb-1">
                    Tasa Manual ({{ rateAccountCode() }} / USDT)
                  </label>
                  <input
                    id="dr-val"
                    type="number"
                    step="0.0001"
                    min="0.0001"
                    [ngModel]="rateValue()"
                    (ngModelChange)="rateValue.set(+$event)"
                    name="rateValue"
                    required
                    class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                  />
                </div>

                <div class="md:col-span-3">
                  <label for="dr-reason" class="block text-xs font-medium text-slate-700 mb-1">
                    Motivo del cambio (obligatorio)
                  </label>
                  <input
                    id="dr-reason"
                    type="text"
                    maxlength="500"
                    [ngModel]="rateReason()"
                    (ngModelChange)="rateReason.set($event)"
                    name="rateReason"
                    required
                    class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                  />
                </div>

                <button
                  type="submit"
                  [disabled]="saving() || !rateReason().trim()"
                  class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
                >
                  {{ saving() ? 'Guardando...' : 'Guardar Tasa del Día' }}
                </button>
              </form>

              <div class="overflow-x-auto border border-slate-200 rounded-lg">
                <table class="w-full text-sm text-left">
                  <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                    <tr>
                      <th class="px-4 py-2.5">Fecha</th>
                      <th class="px-4 py-2.5">Moneda</th>
                      <th class="px-4 py-2.5 text-right">Tasa Manual (/ USDT)</th>
                      <th class="px-4 py-2.5">Actualizado</th>
                    </tr>
                  </thead>
                  <tbody class="divide-y divide-slate-200">
                    @if (dailyRates().length === 0) {
                      <tr>
                        <td colspan="4" class="px-4 py-6 text-center text-slate-500 text-sm">
                          No hay tasas manuales cargadas aún. El sistema usará el promedio P2P del día o la tasa base configurada.
                        </td>
                      </tr>
                    } @else {
                      @for (rate of dailyRates(); track rate.id) {
                        <tr class="hover:bg-slate-50">
                          <td class="px-4 py-2.5 text-slate-600">{{ rate.rate_date }}</td>
                          <td class="px-4 py-2.5 font-semibold text-slate-800">{{ rate.account_code }}</td>
                          <td class="px-4 py-2.5 text-right font-mono font-semibold text-amber-700">
                            {{ rate.manual_usdt_rate | number: '1.2-4' }}
                          </td>
                          <td class="px-4 py-2.5 text-xs text-slate-500">
                            {{ rate.updated_at | date: 'short' }}
                          </td>
                        </tr>
                      }
                    }
                  </tbody>
                </table>
              </div>
            </div>
          } @else if (activeTab() === 'confirm') {
            <div class="space-y-4">
              <div>
                <h3 class="text-base font-semibold text-slate-800">
                  Bandeja de Pagos por Confirmar (⏳ → ✅)
                </h3>
                <p class="text-xs text-slate-500">
                  Verifica en banco que el dinero ingresó realmente y confirma en un clic para habilitar los envíos.
                </p>
              </div>

              @if (pendingVerificationPayments().length === 0) {
                <div class="p-6 rounded-xl bg-slate-50 border border-slate-200 text-center text-sm text-slate-500">
                  No hay pagos pendientes de confirmación bancaria.
                </div>
              } @else {
                <div class="overflow-x-auto border border-slate-200 rounded-xl">
                  <table class="w-full text-sm text-left">
                    <thead class="bg-slate-50 text-slate-600 border-b border-slate-200 text-xs">
                      <tr>
                        <th class="px-4 py-3">Expediente</th>
                        <th class="px-4 py-3">Fecha Comprobante</th>
                        <th class="px-4 py-3">Cuenta Receptora</th>
                        <th class="px-4 py-3">Referencia</th>
                        <th class="px-4 py-3 text-right">Monto Recibido</th>
                        <th class="px-4 py-3 text-right">Equiv. USDT</th>
                        <th class="px-4 py-3 text-center">Acción</th>
                      </tr>
                    </thead>
                    <tbody class="divide-y divide-slate-200">
                      @for (pay of pendingVerificationPayments(); track pay.payment_id) {
                        <tr class="hover:bg-slate-50">
                          <td class="px-4 py-3 font-mono text-xs font-semibold text-slate-800">
                            {{ pay.operation_code }}
                          </td>
                          <td class="px-4 py-3 text-xs text-slate-600">{{ pay.voucher_date }}</td>
                          <td class="px-4 py-3 text-xs text-slate-700">
                            {{ pay.owner_account_name || 'Sin cuenta' }}
                            <span class="text-slate-400">({{ pay.currency_code }})</span>
                          </td>
                          <td class="px-4 py-3 text-xs font-mono text-slate-600">
                            {{ pay.voucher_reference || '—' }}
                          </td>
                          <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800">
                            {{ pay.amount_received | number: '1.2-4' }} {{ pay.currency_code }}
                          </td>
                          <td class="px-4 py-3 text-right font-mono text-xs text-slate-600">
                            {{ pay.usdt_equivalent | number: '1.2-4' }} USDT
                          </td>
                          <td class="px-4 py-3 text-center">
                            <button
                              type="button"
                              (click)="confirmBankPayment(pay)"
                              [disabled]="saving()"
                              class="px-3 py-1.5 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-xs font-semibold transition disabled:opacity-50"
                            >
                              Confirmar ✅
                            </button>
                          </td>
                        </tr>
                      }
                    </tbody>
                  </table>
                </div>
              }
            </div>
          } @else if (activeTab() === 'universal') {
            <div class="grid grid-cols-1 lg:grid-cols-12 gap-6">
              <div class="lg:col-span-7 space-y-3">
                <div class="flex items-center justify-between">
                  <h3 class="text-base font-semibold text-slate-800">
                    Cola Universal de Salidas (Todas las Monedas)
                  </h3>
                  <span class="text-xs text-slate-500">{{ universalQueue().length }} pendientes</span>
                </div>

                @if (universalQueue().length === 0) {
                  <div class="p-6 rounded-xl bg-slate-50 border border-slate-200 text-center text-sm text-slate-500">
                    No hay salidas pendientes de ejecución.
                  </div>
                } @else {
                  <div class="divide-y divide-slate-200 border border-slate-200 rounded-xl overflow-hidden">
                    @for (item of universalQueue(); track item.disbursement_id) {
                      <div
                        class="p-3.5 hover:bg-slate-50 cursor-pointer transition"
                        [ngClass]="{
                          'bg-amber-50/70 ring-1 ring-inset ring-amber-300':
                            univDisbursementId() === item.disbursement_id
                        }"
                        (click)="selectUniversalItem(item)"
                      >
                        <div class="flex flex-wrap items-start justify-between gap-2">
                          <div class="space-y-1">
                            <div class="flex items-center gap-2">
                              <span class="font-mono text-xs font-bold text-slate-800">
                                {{ item.operation_code }}
                              </span>
                              <span class="px-2 py-0.5 rounded-full text-[11px] font-semibold bg-slate-100 text-slate-700">
                                {{ item.dest_currency }} · {{ getDisbursementStatusLabel(item.status) }}
                              </span>
                              @if (item.all_payments_confirmed) {
                                <span class="px-2 py-0.5 rounded-full text-[11px] font-semibold bg-emerald-100 text-emerald-800">
                                  ✅ Confirmado
                                </span>
                              } @else {
                                <span class="px-2 py-0.5 rounded-full text-[11px] font-semibold bg-rose-100 text-rose-800">
                                  ⏳ Sin confirmar
                                </span>
                              }
                            </div>
                            <p class="text-xs text-slate-600">
                              Origen: {{ item.origin_accounts_summary }}
                            </p>
                          </div>
                          <div class="text-right font-mono text-xs">
                            <div class="font-bold text-slate-900">
                              Pendiente: {{ item.pending_amount_dest | number: '1.2-4' }} {{ item.dest_currency }}
                            </div>
                            <div class="text-slate-500">
                              Solicitado: {{ item.requested_amount_dest | number: '1.2-4' }} {{ item.dest_currency }}
                            </div>
                          </div>
                        </div>
                      </div>
                    }
                  </div>
                }
              </div>

              <div class="lg:col-span-5 bg-slate-50 rounded-xl border border-slate-200 p-5 space-y-4 h-fit">
                <h3 class="text-base font-semibold text-slate-800">Ejecutor Universal de Salida</h3>

                @if (selectedUniversalItem(); as sel) {
                  <div class="p-3 rounded-lg bg-white border border-slate-200 text-xs space-y-1">
                    <div class="font-bold text-slate-800">
                      {{ sel.operation_code }} → {{ sel.dest_currency }}
                    </div>
                    <div class="text-slate-600">Origen: {{ sel.origin_accounts_summary }}</div>
                    <div class="text-amber-800 font-semibold font-mono">
                      Pendiente por entregar: {{ sel.pending_amount_dest | number: '1.2-4' }} {{ sel.dest_currency }}
                    </div>
                  </div>

                  <form (ngSubmit)="submitUniversalExecution()" class="space-y-3">
                    <div>
                      <label class="block text-xs font-medium text-slate-700 mb-1">
                        Cuenta Real Pagadora (ej. USDT Adolfo o cuenta local)
                      </label>
                      <select
                        [ngModel]="univOwnerAccountId()"
                        (ngModelChange)="onUnivAccountChange($event)"
                        name="univOwnerAccountId"
                        required
                        class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                      >
                        <option value="">Seleccionar cuenta pagadora...</option>
                        @for (oa of activeOwnerAccounts(); track oa.id) {
                          <option [value]="oa.id">
                            {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                          </option>
                        }
                      </select>
                    </div>

                    <div class="grid grid-cols-2 gap-3">
                      <div>
                        <label class="block text-xs font-medium text-slate-700 mb-1">
                          Monto Debitado ({{ univPaidCurrency() || 'Moneda' }})
                        </label>
                        <input
                          type="number"
                          step="0.00000001"
                          min="0.00000001"
                          [ngModel]="univDebitedAmount()"
                          (ngModelChange)="univDebitedAmount.set(+$event)"
                          name="univDebitedAmount"
                          required
                          class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                        />
                      </div>

                      <div>
                        <label class="block text-xs font-medium text-slate-700 mb-1">
                          Monto Entregado ({{ sel.dest_currency }})
                        </label>
                        <input
                          type="number"
                          step="0.0001"
                          min="0.0001"
                          [ngModel]="univDeliveredAmount()"
                          (ngModelChange)="univDeliveredAmount.set(+$event)"
                          name="univDeliveredAmount"
                          required
                          class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                        />
                      </div>
                    </div>

                    @if (univEffectiveRatePreview(); as effRate) {
                      <div class="p-2.5 rounded-lg bg-amber-50 border border-amber-200 text-xs text-amber-900 flex justify-between">
                        <span>Tasa efectiva en vivo (vista previa):</span>
                        <strong class="font-mono">{{ effRate | number: '1.2-8' }}</strong>
                      </div>
                    }

                    <div class="grid grid-cols-2 gap-3">
                      <div>
                        <label class="block text-xs font-medium text-slate-700 mb-1">Fecha Ejecución</label>
                        <input
                          type="date"
                          [ngModel]="univExecutionDate()"
                          (ngModelChange)="univExecutionDate.set($event)"
                          name="univExecutionDate"
                          required
                          class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                        />
                      </div>
                      <div>
                        <label class="block text-xs font-medium text-slate-700 mb-1">Referencia / Hash</label>
                        <input
                          type="text"
                          [ngModel]="univBankRef()"
                          (ngModelChange)="univBankRef.set($event)"
                          name="univBankRef"
                          placeholder="Ref bancaria o TxID"
                          class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                        />
                      </div>
                    </div>

                    <div class="grid grid-cols-2 gap-3">
                      <div>
                        <label class="block text-xs font-medium text-slate-700 mb-1">Comisión Explícita</label>
                        <input
                          type="number"
                          step="0.00000001"
                          min="0"
                          [ngModel]="univFeeAmount()"
                          (ngModelChange)="univFeeAmount.set(+$event)"
                          name="univFeeAmount"
                          class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                        />
                      </div>
                      <div>
                        <label class="block text-xs font-medium text-slate-700 mb-1">Moneda Comisión</label>
                        <input
                          type="text"
                          [ngModel]="univFeeCurrency()"
                          (ngModelChange)="univFeeCurrency.set($event)"
                          name="univFeeCurrency"
                          placeholder="Ej. USDT o COP"
                          class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                        />
                      </div>
                    </div>

                    @if (!sel.all_payments_confirmed) {
                      <div class="p-3 rounded-lg bg-rose-50 border border-rose-200 space-y-2 text-xs">
                        <label class="flex items-center gap-2 font-semibold text-rose-800 cursor-pointer">
                          <input
                            type="checkbox"
                            [ngModel]="univOverrideUnverified()"
                            (ngModelChange)="univOverrideUnverified.set($event)"
                            name="univOverrideUnverified"
                          />
                          <span>Autorizar pago sin confirmación ✅</span>
                        </label>
                        @if (univOverrideUnverified()) {
                          <input
                            type="text"
                            [ngModel]="univOverrideReason()"
                            (ngModelChange)="univOverrideReason.set($event)"
                            name="univOverrideReason"
                            placeholder="Motivo obligatorio para pagar sin confirmación"
                            class="w-full rounded border border-rose-300 bg-white px-2.5 py-1.5 text-xs"
                          />
                        }
                      </div>
                    }

                    <div class="p-3 rounded-lg bg-slate-100 border border-slate-200 space-y-2 text-xs">
                      <label class="flex items-center gap-2 font-semibold text-slate-700 cursor-pointer">
                        <input
                          type="checkbox"
                          [ngModel]="univAllowOverdraft()"
                          (ngModelChange)="univAllowOverdraft.set($event)"
                          name="univAllowOverdraft"
                        />
                        <span>Autorizar sobregiro temporal</span>
                      </label>
                      @if (univAllowOverdraft()) {
                        <input
                          type="text"
                          [ngModel]="univOverdraftReason()"
                          (ngModelChange)="univOverdraftReason.set($event)"
                          name="univOverdraftReason"
                          placeholder="Motivo obligatorio de sobregiro"
                          class="w-full rounded border border-slate-300 bg-white px-2.5 py-1.5 text-xs"
                        />
                      }
                    </div>

                    <button
                      type="submit"
                      [disabled]="saving()"
                      class="w-full py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold transition disabled:opacity-50"
                    >
                      {{ saving() ? 'Ejecutando...' : 'Ejecutar Salida' }}
                    </button>
                  </form>
                } @else {
                  <p class="text-xs text-slate-500">
                    Selecciona una salida de la cola izquierda para ejecutarla desde cualquier cuenta real.
                  </p>
                }
              </div>
            </div>
          } @else if (activeTab() === 'integral') {
            <div class="space-y-5">
              <div>
                <h3 class="text-base font-semibold text-slate-800">
                  Asistente de Corrección Integral (Sin Borrado de Historial)
                </h3>
                <p class="text-xs text-slate-500">
                  Corrige pagos recibidos, salidas solicitadas o ejecuciones físicas generando contra-asientos y trazabilidad completa.
                </p>
              </div>

              <div class="flex flex-wrap gap-2">
                <button
                  type="button"
                  (click)="integralMode.set('payment')"
                  class="px-3 py-1.5 rounded-lg text-xs font-semibold border transition"
                  [ngClass]="
                    integralMode() === 'payment'
                      ? 'bg-indigo-600 text-white border-indigo-600'
                      : 'bg-white text-slate-700 border-slate-300'
                  "
                >
                  Corregir Pago Recibido
                </button>
                <button
                  type="button"
                  (click)="integralMode.set('disbursement')"
                  class="px-3 py-1.5 rounded-lg text-xs font-semibold border transition"
                  [ngClass]="
                    integralMode() === 'disbursement'
                      ? 'bg-indigo-600 text-white border-indigo-600'
                      : 'bg-white text-slate-700 border-slate-300'
                  "
                >
                  Corregir Salida Solicitada
                </button>
                <button
                  type="button"
                  (click)="integralMode.set('execution')"
                  class="px-3 py-1.5 rounded-lg text-xs font-semibold border transition"
                  [ngClass]="
                    integralMode() === 'execution'
                      ? 'bg-indigo-600 text-white border-indigo-600'
                      : 'bg-white text-slate-700 border-slate-300'
                  "
                >
                  Corregir Ejecución Física
                </button>
              </div>

              @if (integralMode() === 'payment') {
                <form (ngSubmit)="submitIntegralPayment()" class="grid grid-cols-1 md:grid-cols-3 gap-4 p-4 rounded-xl bg-slate-50 border border-slate-200">
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Pago a Corregir</label>
                    <select
                      [ngModel]="intPayId()"
                      (ngModelChange)="onSelectIntegralPayment($event)"
                      name="intPayId"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    >
                      <option value="">Seleccionar pago...</option>
                      @for (p of allActivePayments(); track p.payment_id) {
                        <option [value]="p.payment_id">
                          {{ p.operation_code }} · {{ p.amount_received }} {{ p.currency_code }} ({{ p.voucher_reference || 'Sin ref' }})
                        </option>
                      }
                    </select>
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nuevo Monto Recibido</label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0.0001"
                      [ngModel]="intPayAmount()"
                      (ngModelChange)="intPayAmount.set(+$event)"
                      name="intPayAmount"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                    />
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nueva Cuenta Receptora</label>
                    <select
                      [ngModel]="intPayOwnerId()"
                      (ngModelChange)="intPayOwnerId.set($event)"
                      name="intPayOwnerId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    >
                      <option value="">Sin cuenta asignada</option>
                      @for (oa of activeOwnerAccounts(); track oa.id) {
                        <option [value]="oa.id">{{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})</option>
                      }
                    </select>
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nueva Referencia</label>
                    <input
                      type="text"
                      [ngModel]="intPayRef()"
                      (ngModelChange)="intPayRef.set($event)"
                      name="intPayRef"
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    />
                  </div>
                  <div class="md:col-span-2">
                    <label class="block text-xs font-medium text-slate-700 mb-1">Motivo obligatorio *</label>
                    <input
                      type="text"
                      [ngModel]="intReason()"
                      (ngModelChange)="intReason.set($event)"
                      name="intReasonPay"
                      required
                      placeholder="Ej. Corrección de monto según comprobante"
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    />
                  </div>
                  <div class="md:col-span-3 flex justify-end">
                    <button
                      type="submit"
                      [disabled]="saving()"
                      class="px-4 py-2 rounded-lg bg-indigo-600 hover:bg-indigo-700 text-white text-xs font-semibold disabled:opacity-50"
                    >
                      {{ saving() ? 'Aplicando...' : 'Aplicar Corrección Integral de Pago' }}
                    </button>
                  </div>
                </form>
              } @else if (integralMode() === 'disbursement') {
                <form (ngSubmit)="submitIntegralDisbursement()" class="grid grid-cols-1 md:grid-cols-3 gap-4 p-4 rounded-xl bg-slate-50 border border-slate-200">
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Salida a Corregir</label>
                    <select
                      [ngModel]="intDisbId()"
                      (ngModelChange)="onSelectIntegralDisbursement($event)"
                      name="intDisbId"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    >
                      <option value="">Seleccionar salida...</option>
                      @for (d of universalQueue(); track d.disbursement_id) {
                        <option [value]="d.disbursement_id">
                          {{ d.operation_code }} · {{ d.requested_amount_dest }} {{ d.dest_currency }}
                        </option>
                      }
                    </select>
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nuevo Monto Solicitado</label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0.0001"
                      [ngModel]="intDisbAmount()"
                      (ngModelChange)="intDisbAmount.set(+$event)"
                      name="intDisbAmount"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                    />
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nueva Tasa Comercial</label>
                    <input
                      type="number"
                      step="0.000001"
                      min="0"
                      [ngModel]="intDisbRate()"
                      (ngModelChange)="intDisbRate.set(+$event)"
                      name="intDisbRate"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                    />
                  </div>
                  <div class="md:col-span-3">
                    <label class="block text-xs font-medium text-slate-700 mb-1">Motivo obligatorio *</label>
                    <input
                      type="text"
                      [ngModel]="intReason()"
                      (ngModelChange)="intReason.set($event)"
                      name="intReasonDisb"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    />
                  </div>
                  <div class="md:col-span-3 flex justify-end">
                    <button
                      type="submit"
                      [disabled]="saving()"
                      class="px-4 py-2 rounded-lg bg-indigo-600 hover:bg-indigo-700 text-white text-xs font-semibold disabled:opacity-50"
                    >
                      {{ saving() ? 'Aplicando...' : 'Aplicar Corrección Integral de Salida' }}
                    </button>
                  </div>
                </form>
              } @else {
                <form (ngSubmit)="submitIntegralExecution()" class="grid grid-cols-1 md:grid-cols-3 gap-4 p-4 rounded-xl bg-slate-50 border border-slate-200">
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Ejecución a Corregir</label>
                    <select
                      [ngModel]="intExecId()"
                      (ngModelChange)="onSelectIntegralExecution($event)"
                      name="intExecId"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    >
                      <option value="">Seleccionar ejecución...</option>
                      @for (ex of recentExecutions(); track ex.id) {
                        <option [value]="ex.id">
                          {{ ex.execution_date }} · Debitado: {{ ex.debited_amount }} {{ ex.paid_from_currency }} → Entregado: {{ ex.delivered_amount }} {{ ex.delivered_currency }}
                        </option>
                      }
                    </select>
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nuevo Monto Debitado</label>
                    <input
                      type="number"
                      step="0.00000001"
                      min="0.00000001"
                      [ngModel]="intExecDebited()"
                      (ngModelChange)="intExecDebited.set(+$event)"
                      name="intExecDebited"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                    />
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nuevo Monto Entregado</label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0.0001"
                      [ngModel]="intExecDelivered()"
                      (ngModelChange)="intExecDelivered.set(+$event)"
                      name="intExecDelivered"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                    />
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nueva Cuenta Pagadora</label>
                    <select
                      [ngModel]="intExecOwnerId()"
                      (ngModelChange)="intExecOwnerId.set($event)"
                      name="intExecOwnerId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    >
                      <option value="">Sin cuenta</option>
                      @for (oa of activeOwnerAccounts(); track oa.id) {
                        <option [value]="oa.id">{{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})</option>
                      }
                    </select>
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Nueva Comisión</label>
                    <input
                      type="number"
                      step="0.00000001"
                      min="0"
                      [ngModel]="intExecFee()"
                      (ngModelChange)="intExecFee.set(+$event)"
                      name="intExecFee"
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-mono"
                    />
                  </div>
                  <div>
                    <label class="block text-xs font-medium text-slate-700 mb-1">Motivo obligatorio *</label>
                    <input
                      type="text"
                      [ngModel]="intReason()"
                      (ngModelChange)="intReason.set($event)"
                      name="intReasonExec"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs"
                    />
                  </div>
                  <div class="md:col-span-3 flex justify-end">
                    <button
                      type="submit"
                      [disabled]="saving()"
                      class="px-4 py-2 rounded-lg bg-indigo-600 hover:bg-indigo-700 text-white text-xs font-semibold disabled:opacity-50"
                    >
                      {{ saving() ? 'Aplicando...' : 'Aplicar Corrección Integral de Ejecución' }}
                    </button>
                  </div>
                </form>
              }
            </div>
          }
        </div>
      </div>

      <!-- Libro de Caja estilo AppSheet agrupado por operation_date -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">💸 Libro de Caja (Agrupado por Fecha)</h2>
            <p class="text-xs text-slate-500">
              Filtra por moneda Binance para ver el total diario exacto de Ingresos y Egresos.
            </p>
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <label for="caja-owner-filter" class="text-xs font-medium text-slate-600">Cuenta:</label>
            <select
              id="caja-owner-filter"
              [value]="selectedOwnerAccountId() || 'ALL'"
              (change)="onOwnerAccountFilterChange($event)"
              class="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700"
            >
              <option value="ALL">Todas las cuentas</option>
              <option value="UNASSIGNED">Solo Sin Dueño (Fondos Jefe / Externo)</option>
              @for (oa of ownerAccounts(); track oa.id) {
                <option [value]="oa.id">
                  {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                </option>
              }
            </select>

            <label for="caja-filter" class="text-xs font-medium text-slate-600">Moneda:</label>
            <select
              id="caja-filter"
              [value]="selectedCurrencyFilter()"
              (change)="onCurrencyFilterChange($event)"
              class="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700"
            >
              <option value="ALL">Todas las monedas</option>
              @for (acc of accounts(); track acc.code) {
                <option [value]="acc.code">{{ acc.code }}</option>
              }
            </select>

            <label for="expense-filter" class="text-xs font-medium text-slate-600">Tipo de gasto:</label>
            <select
              id="expense-filter"
              [value]="selectedExpenseFilter()"
              (change)="onExpenseFilterChange($event)"
              class="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700"
            >
              <option value="ALL">Todos los movimientos</option>
              <option value="OPERATING">Gastos operativos</option>
              <option value="NORMAL">Gastos normales</option>
            </select>
          </div>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando movimientos de Caja...</div>
        } @else if (groupedLedger().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No hay movimientos en Caja para el filtro seleccionado.
          </div>
        } @else {
          <div class="divide-y divide-slate-200">
            @for (group of groupedLedger(); track group.date) {
              <div>
                <!-- Cabecera estilo AppSheet con fecha y badges de totales diarios -->
                <div class="px-6 py-3 bg-slate-100/90 flex flex-wrap items-center justify-between gap-2 border-b border-slate-200">
                  <span class="font-bold text-slate-800 text-sm">📅 {{ group.date }}</span>

                  <div class="flex flex-wrap items-center gap-2 text-xs">
                    <span class="px-2.5 py-1 rounded-full bg-emerald-100 text-emerald-800 font-semibold font-mono">
                      INGRESOS: {{ group.totalIngresos | number: '1.2-4' }}
                      @if (selectedCurrencyFilter() !== 'ALL') {
                        {{ selectedCurrencyFilter() }}
                      }
                    </span>
                    <span class="px-2.5 py-1 rounded-full bg-rose-100 text-rose-800 font-semibold font-mono">
                      EGRESOS: {{ group.totalEgresos | number: '1.2-4' }}
                      @if (selectedCurrencyFilter() !== 'ALL') {
                        {{ selectedCurrencyFilter() }}
                      }
                    </span>
                  </div>
                </div>

                <div class="overflow-x-auto">
                  <table class="w-full text-sm text-left">
                    <thead class="bg-slate-50 text-slate-500 text-xs border-b border-slate-200">
                      <tr>
                        <th class="px-4 py-2.5">Comprobante</th>
                        <th class="px-4 py-2.5">Proceso</th>
                        <th class="px-4 py-2.5">Ingresado el</th>
                        <th class="px-4 py-2.5">Tipo</th>
                        <th class="px-4 py-2.5 text-right">Monto</th>
                        <th class="px-4 py-2.5">Ticker</th>
                        <th class="px-4 py-2.5">Categoría</th>
                        <th class="px-4 py-2.5">Nota</th>
                        <th class="px-4 py-2.5">Corte</th>
                        @if (isAdminOrControl()) {
                          <th class="px-4 py-2.5 text-right">Acción</th>
                        }
                      </tr>
                    </thead>
                    <tbody class="divide-y divide-slate-100">
                      @for (row of group.entries; track row.id) {
                        <tr class="hover:bg-slate-50">
                          <td class="px-4 py-2.5 text-slate-600 whitespace-nowrap">{{ row.voucher_date || row.operation_date }}</td>
                          <td class="px-4 py-2.5 text-slate-600 whitespace-nowrap">{{ row.processed_date || row.operation_date }}</td>
                          <td class="px-4 py-2.5 text-slate-500 text-xs whitespace-nowrap">{{ formatShortDate(row.entered_at || row.created_at) }}</td>
                          <td class="px-4 py-2.5">
                            <span
                              class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold"
                              [ngClass]="
                                row.entry_type === 'INGRESO'
                                  ? 'bg-emerald-100 text-emerald-800'
                                  : 'bg-rose-100 text-rose-800'
                              "
                            >
                              {{ getCashEntryTypeLabel(row.entry_type) }}
                            </span>
                          </td>
                          <td
                            class="px-4 py-2.5 text-right font-mono font-semibold whitespace-nowrap"
                            [ngClass]="row.entry_type === 'INGRESO' ? 'text-emerald-700' : 'text-rose-700'"
                          >
                            {{ row.entry_type === 'INGRESO' ? '+' : '-' }}{{ row.amount | number: '1.2-4' }}
                          </td>
                          <td class="px-4 py-2.5 font-semibold text-slate-800">
                            <div>{{ row.account_code }}</div>
                            @if (getOwnerAccountLabel(row.owner_account_id); as accountLabel) {
                              <div class="text-[11px] font-normal text-slate-500">{{ accountLabel }}</div>
                            } @else {
                              <div class="text-[11px] font-normal text-slate-400">Sin Dueño</div>
                            }
                          </td>
                          <td class="px-4 py-2.5">
                            <span class="px-2 py-0.5 rounded bg-slate-100 text-slate-700 text-xs font-mono">
                              {{ getCashCategoryLabel(row.category) }}
                            </span>
                          </td>
                          <td class="px-4 py-2.5 text-xs text-slate-600 max-w-xs truncate">
                            {{ row.notes || '—' }}
                          </td>
                          <td class="px-4 py-2.5 text-xs text-slate-500 whitespace-nowrap">
                            {{ row.cutoff_period }}
                          </td>
                          @if (isAdminOrControl()) {
                            <td class="px-4 py-2.5 text-right whitespace-nowrap">
                              <div class="flex items-center justify-end gap-1.5">
                                @if (row.entry_type !== 'INGRESO' || row.order_id === null) {
                                  <button
                                    type="button"
                                    (click)="openEditModal(row)"
                                    class="px-2.5 py-1 rounded-md bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-medium transition"
                                  >
                                    Editar
                                  </button>
                                } @else {
                                  <span class="text-[11px] text-slate-500">Editar orden vinculada</span>
                                }
                                @if (canSoftDeleteIncome(row)) {
                                  <button
                                    type="button"
                                    (click)="confirmDeleteEntry(row)"
                                    class="px-2.5 py-1 rounded-md bg-rose-50 hover:bg-rose-100 text-rose-700 border border-rose-200 text-xs font-medium transition"
                                  >
                                    Anular ingreso
                                  </button>
                                }
                              </div>
                            </td>
                          }
                        </tr>
                      }
                    </tbody>
                  </table>
                </div>
              </div>
            }
          </div>
        }
      </div>
    </div>

    <!-- Modal de Edición Controlada de Movimiento de Caja -->
    @if (editingEntry(); as entry) {
      <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4">
        <div class="bg-white rounded-2xl shadow-xl border border-slate-200 w-full max-w-lg overflow-hidden">
          <div class="px-5 py-4 border-b border-slate-200 flex items-center justify-between bg-slate-50">
            <div>
              <h3 class="text-base font-bold text-slate-800">Editar Movimiento de Caja</h3>
              <p class="text-xs text-slate-500">
                {{ entry.account_code }} · {{ getCashEntryTypeLabel(entry.entry_type) }} · Corte {{ entry.cutoff_period }}
              </p>
            </div>
            <button
              type="button"
              (click)="closeEditModal()"
              class="text-slate-400 hover:text-slate-600 text-lg font-bold px-2"
            >
              ×
            </button>
          </div>

          <form (ngSubmit)="saveEditedEntry()" class="p-5 space-y-4">
            @if (editError()) {
              <div class="p-3 rounded-lg bg-red-50 border border-red-200 text-red-700 text-xs">
                {{ editError() }}
              </div>
            }

            <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">Monto *</label>
                <input
                  type="number"
                  step="0.0001"
                  min="0.0001"
                  required
                  [ngModel]="editAmount()"
                  (ngModelChange)="editAmount.set($event)"
                  name="editAmount"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
                />
              </div>

              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">Cuenta con Dueño / Sin Dueño</label>
                <select
                  [ngModel]="editOwnerAccountId()"
                  (ngModelChange)="editOwnerAccountId.set($event)"
                  name="editOwnerAccountId"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
                >
                  <option value="">Sin Dueño (Caja General)</option>
                  @for (acc of ownerAccounts(); track acc.id) {
                    <option [value]="acc.id">{{ acc.owner_name }} — {{ acc.account_name }}</option>
                  }
                </select>
              </div>

              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">Fecha Comprobante</label>
                <input
                  type="date"
                  [ngModel]="editVoucherDate()"
                  name="editVoucherDate"
                  readonly
                  title="La fecha de comprobante se conserva para auditoría"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
                />
              </div>

              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">Fecha Proceso</label>
                <input
                  type="date"
                  [ngModel]="editProcessedDate()"
                  name="editProcessedDate"
                  readonly
                  title="La fecha de proceso se conserva para auditoría"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
                />
              </div>
            </div>

            <div>
              <label class="block text-xs font-medium text-slate-700 mb-1">Categoría</label>
              <select
                [ngModel]="editCategory()"
                (ngModelChange)="editCategory.set($event)"
                name="editCategory"
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
              >
                @for (cat of editCategoryOptions(); track cat) {
                  <option [value]="cat">{{ getCashCategoryLabel(cat) }}</option>
                }
              </select>
            </div>

            <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">Empleado (Opcional)</label>
                <input
                  type="text"
                  [ngModel]="editEmployeeName()"
                  (ngModelChange)="editEmployeeName.set($event)"
                  name="editEmployeeName"
                  placeholder="Ej. Gleidy, José, Robert"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>
              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">Notas</label>
                <input
                  type="text"
                  [ngModel]="editNotes()"
                  (ngModelChange)="editNotes.set($event)"
                  name="editNotes"
                  placeholder="Observaciones opcionales"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
                />
              </div>
            </div>

            <div class="p-3 rounded-lg bg-slate-50 border border-slate-200 space-y-2 text-xs">
              <label class="flex items-center gap-2 font-medium text-slate-700 cursor-pointer">
                <input
                  type="checkbox"
                  [ngModel]="editAllowOverdraft()"
                  (ngModelChange)="editAllowOverdraft.set($event)"
                  name="editAllowOverdraft"
                />
                <span>Autorizar sobregiro temporal si aplica</span>
              </label>
              @if (editAllowOverdraft()) {
                <input
                  type="text"
                  [ngModel]="editOverdraftReason()"
                  (ngModelChange)="editOverdraftReason.set($event)"
                  name="editOverdraftReason"
                  placeholder="Motivo obligatorio de sobregiro"
                  class="w-full rounded border border-slate-300 bg-white px-2.5 py-1.5 text-xs"
                />
              }
            </div>

            <div>
              <label class="block text-xs font-medium text-slate-700 mb-1">
                Motivo de edición <span class="text-red-600">*</span>
              </label>
              <textarea
                rows="2"
                required
                [ngModel]="editReason()"
                (ngModelChange)="editReason.set($event)"
                name="editReason"
                placeholder="Ej: Corrección de monto según comprobante bancario #1234"
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm focus:ring-2 focus:ring-amber-500 focus:border-amber-500"
              ></textarea>
            </div>

            <div class="flex flex-wrap items-center justify-between gap-2 pt-2 border-t border-slate-100">
              <button
                type="button"
                (click)="reverseEditedEntry()"
                [disabled]="editSaving()"
                class="px-3 py-2 rounded-lg bg-rose-50 hover:bg-rose-100 text-rose-700 border border-rose-200 text-xs font-semibold transition disabled:opacity-50"
              >
                Reversar Movimiento
              </button>
              <div class="flex items-center gap-2">
                <button
                  type="button"
                  (click)="closeEditModal()"
                  [disabled]="editSaving()"
                  class="px-4 py-2 rounded-lg border border-slate-300 text-slate-700 text-sm font-medium hover:bg-slate-50 transition disabled:opacity-50"
                >
                  Cancelar
                </button>
                <button
                  type="submit"
                  [disabled]="editSaving()"
                  class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold transition disabled:opacity-50"
                >
                  {{ editSaving() ? 'Guardando...' : 'Aplicar Corrección Integral' }}
                </button>
              </div>
            </div>
          </form>
        </div>
      </div>
    }
  `,
})
export class CajaComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private excelExport = inject(ExcelExportService);
  private route = inject(ActivatedRoute);
  private router = inject(Router);
  private destroyRef = inject(DestroyRef);

  readonly getOrderStatusLabel = getOrderStatusLabel;
  readonly getDisbursementStatusLabel = getDisbursementStatusLabel;
  readonly getCashCategoryLabel = getCashCategoryLabel;
  readonly getCashEntryTypeLabel = getCashEntryTypeLabel;
  readonly formatShortDate = formatShortDateTime;
  readonly validCashCategories = VALID_CASH_LEDGER_CATEGORIES;
  readonly remittanceForm = viewChild(RemittanceOrderFormComponent);

  readonly activeTab = signal<ControlTab>('entry');
  readonly accounts = signal<BinanceAccount[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly ledger = signal<CashLedgerEntry[]>([]);
  readonly dailyRates = signal<DailyRate[]>([]);
  readonly nonVesOrders = signal<RemittanceOrder[]>([]);
  readonly pendingControlReceivables = signal<RemittanceOrder[]>([]);
  readonly selectedControlReceivableId = signal<string | null>(null);
  readonly selectedCurrencyFilter = signal<string>('ALL');
  readonly selectedExpenseFilter = signal<'ALL' | 'OPERATING' | 'NORMAL'>('ALL');
  readonly selectedOwnerAccountId = signal<string | null>(null);

  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly exportingOrders = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  readonly isAdminOrControl = computed(() => {
    const role = this.supabase.currentProfile()?.role;
    return role === 'admin' || role === 'operador_control';
  });

  readonly editCategoryOptions = computed<readonly CashCategory[]>(() => {
    const entry = this.editingEntry();
    return entry ? getEditableCashCategories(entry.category) : this.validCashCategories;
  });

  readonly editingEntry = signal<CashLedgerEntry | null>(null);
  readonly editAmount = signal<number>(0);
  readonly editOwnerAccountId = signal<string>('');
  readonly editVoucherDate = signal<string>('');
  readonly editProcessedDate = signal<string>('');
  readonly editCategory = signal<CashCategory>('AJUSTE');
  readonly editEmployeeName = signal<string>('');
  readonly editNotes = signal<string>('');
  readonly editReason = signal<string>('');
  readonly editAllowOverdraft = signal<boolean>(false);
  readonly editOverdraftReason = signal<string>('');
  readonly editSaving = signal(false);
  readonly editError = signal('');

  // Nuevas bandejas: Confirmación ✅, Ejecutor Universal, Corrección Integral
  readonly allActivePayments = signal<PaymentBalanceView[]>([]);
  readonly universalQueue = signal<DisbursementQueueItem[]>([]);
  readonly recentExecutions = signal<DisbursementExecution[]>([]);

  readonly pendingVerificationPayments = computed(() =>
    this.allActivePayments().filter((p) => p.verification_status === 'PENDING_VERIFICATION')
  );

  readonly univDisbursementId = signal<string | null>(null);
  readonly univOwnerAccountId = signal<string>('');
  readonly univPaidCurrency = signal<string>('');
  readonly univDebitedAmount = signal<number>(0);
  readonly univDeliveredAmount = signal<number>(0);
  readonly univExecutionDate = signal<string>(getTodayIsoDate());
  readonly univBankRef = signal<string>('');
  readonly univFeeAmount = signal<number>(0);
  readonly univFeeCurrency = signal<string>('');
  readonly univOverrideUnverified = signal<boolean>(false);
  readonly univOverrideReason = signal<string>('');
  readonly univAllowOverdraft = signal<boolean>(false);
  readonly univOverdraftReason = signal<string>('');

  readonly selectedUniversalItem = computed(() => {
    const id = this.univDisbursementId();
    return id ? this.universalQueue().find((q) => q.disbursement_id === id) ?? null : null;
  });

  readonly univEffectiveRatePreview = computed(() => {
    const deb = Number(this.univDebitedAmount());
    const del = Number(this.univDeliveredAmount());
    if (!Number.isFinite(deb) || !Number.isFinite(del) || deb <= 0 || del <= 0) {
      return null;
    }
    return roundToDecimals(del / deb, 8);
  });

  readonly integralMode = signal<'payment' | 'disbursement' | 'execution'>('payment');
  readonly intPayId = signal<string>('');
  readonly intPayAmount = signal<number>(0);
  readonly intPayOwnerId = signal<string>('');
  readonly intPayRef = signal<string>('');
  readonly intDisbId = signal<string>('');
  readonly intDisbAmount = signal<number>(0);
  readonly intDisbRate = signal<number>(1);
  readonly intExecId = signal<string>('');
  readonly intExecOwnerId = signal<string>('');
  readonly intExecDebited = signal<number>(0);
  readonly intExecDelivered = signal<number>(0);
  readonly intExecFee = signal<number>(0);
  readonly intReason = signal<string>('');

  // Tab 1: Ingreso / Egreso Caja
  readonly entryDate = signal(getTodayIsoDate());
  readonly entryCutoff = signal(getCurrentCutoffPeriod());
  readonly entryCategory = signal<CashCategory>('SALIDA_JEFE');
  readonly entryType = signal<CashEntryType>('EGRESO');
  readonly entryAccount = signal('COP');
  readonly entryOwnerAccountId = signal('');
  readonly entryAmount = signal<number>(0);
  readonly entryNotes = signal('');

  // Tab 2: Conversión P2P
  readonly p2pDate = signal(getTodayIsoDate());
  readonly p2pCutoff = signal(getCurrentCutoffPeriod());
  readonly p2pCurrencyAccount = signal('BRL');
  readonly p2pDirection = signal<P2pDirection>('TO_USDT');
  readonly p2pOwnerAccountId = signal('');
  readonly p2pUsdtOwnerAccountId = signal('');
  readonly p2pCurrencyAmount = signal<number>(0);
  readonly p2pUsdtAmount = signal<number>(0);
  readonly p2pNotes = signal('');

  // Tab 3: Pago Internacional != VES
  readonly selectedIntlOrderId = signal<string | null>(null);
  readonly intlOwnerAccountId = signal('');
  readonly intlPayoutAmount = signal<number>(0);
  readonly intlPayoutDate = signal(getTodayIsoDate());
  readonly intlPayoutNotes = signal('');
  readonly intlBankFeeAmount = signal<number>(0);
  readonly intlBankFeeAccount = signal('CLP');
  readonly intlBankFeeNotes = signal('');

  // Tab 4: Traspaso entre Cuentas
  readonly transferFromAccountId = signal('');
  readonly transferToAccountId = signal('');
  readonly transferAmount = signal<number>(0);
  readonly transferDate = signal(getTodayIsoDate());
  readonly transferBankFee = signal<number>(0);
  readonly transferNotes = signal('');

  readonly receivableCollectionDate = signal(getTodayIsoDate());
  readonly receivableVoucherDate = signal(getTodayIsoDate());
  readonly receivableCollectionCutoff = signal(getCurrentCutoffPeriod());
  readonly receivableOwnerAccountId = signal('');
  readonly receivableCollectionNotes = signal('');

  // Tab 5: Tasas Base del Día
  readonly rateDate = signal(getTodayIsoDate());
  readonly rateAccountCode = signal('COP');
  readonly rateValue = signal<number>(0);
  readonly rateReason = signal('');

  readonly nonUsdtAccounts = computed(() =>
    this.accounts().filter((acc) => acc.code !== 'USDT')
  );

  readonly activeOwnerAccounts = computed(() =>
    this.ownerAccounts().filter((oa) => oa.is_active)
  );

  readonly isEntryTypeLocked = computed(() => {
    const cat = this.entryCategory();
    return (
      cat === 'GASTO_BANCARIO' ||
      cat === 'SALIDA_JEFE' ||
      cat === 'SALIDA_CONTROL' ||
      cat === 'ENTRADA_JEFE'
    );
  });

  readonly isBossOrControlCategory = computed(() => {
    const cat = this.entryCategory();
    return cat === 'SALIDA_JEFE' || cat === 'SALIDA_CONTROL' || cat === 'ENTRADA_JEFE';
  });

  readonly availableEntryOwnerAccounts = computed(() => {
    const currency = this.entryAccount();
    return this.activeOwnerAccounts().filter((oa) =>
      isOwnerAccountCompatible(oa.account_code, currency)
    );
  });

  readonly availableP2pOwnerAccounts = computed(() => {
    const currency = this.p2pCurrencyAccount();
    return this.activeOwnerAccounts().filter((oa) =>
      isOwnerAccountCompatible(oa.account_code, currency)
    );
  });

  readonly availableUsdtOwnerAccounts = computed(() =>
    this.activeOwnerAccounts().filter((oa) => oa.account_code === 'USDT')
  );

  readonly availableIntlOwnerAccounts = computed(() => {
    const sel = this.selectedIntlItem();
    if (!sel) {
      return [];
    }
    return this.activeOwnerAccounts().filter((oa) =>
      isOwnerAccountCompatible(oa.account_code, sel.order.destination_account)
    );
  });

  readonly selectedControlReceivable = computed(() => {
    const id = this.selectedControlReceivableId();
    return id
      ? this.pendingControlReceivables().find((order) => order.id === id) ?? null
      : null;
  });

  readonly availableReceivableOwnerAccounts = computed(() => {
    const order = this.selectedControlReceivable();
    return order
      ? this.activeOwnerAccounts().filter((account) =>
          isOwnerAccountCompatible(account.account_code, order.origin_account)
        )
      : [];
  });

  readonly selectedTransferFromAccount = computed(() => {
    const fromId = this.transferFromAccountId();
    if (!fromId) {
      return null;
    }
    return this.ownerAccountMap().get(fromId) ?? null;
  });

  readonly availableTransferTargetAccounts = computed(() => {
    const fromAcc = this.selectedTransferFromAccount();
    if (!fromAcc) {
      return [];
    }
    return this.activeOwnerAccounts().filter(
      (oa) => oa.id !== fromAcc.id && oa.account_code === fromAcc.account_code
    );
  });

  readonly ownerAccountMap = computed(() => {
    const map = new Map<string, OwnerAccount>();
    for (const oa of this.ownerAccounts()) {
      map.set(oa.id, oa);
    }
    return map;
  });

  readonly selectedOwnerAccountInfo = computed(() => {
    const id = this.selectedOwnerAccountId();
    if (!id) {
      return null;
    }
    return this.ownerAccountMap().get(id) ?? null;
  });

  readonly impliedP2pRate = computed(() => {
    const cur = this.p2pCurrencyAmount();
    const usdt = this.p2pUsdtAmount();
    if (cur <= 0 || usdt <= 0) {
      return null;
    }
    return roundToDecimals(cur / usdt, 4);
  });

  readonly filteredLedger = computed(() => {
    const filter = this.selectedCurrencyFilter();
    const expenseFilter = this.selectedExpenseFilter();
    const entries = this.ledger();
    return entries.filter((entry) => {
      if (filter !== 'ALL' && entry.account_code !== filter) return false;
      if (expenseFilter === 'ALL') return true;
      if (entry.entry_type !== 'EGRESO') return false;
      const isOperating = OPERATING_EXPENSE_CATEGORIES.includes(entry.category);
      return expenseFilter === 'OPERATING' ? isOperating : !isOperating;
    });
  });

  readonly groupedLedger = computed<DailyLedgerGroup[]>(() => {
    const groupsMap = new Map<string, DailyLedgerGroup>();

    for (const entry of this.filteredLedger()) {
      let group = groupsMap.get(entry.operation_date);
      if (!group) {
        group = {
          date: entry.operation_date,
          entries: [],
          totalIngresos: 0,
          totalEgresos: 0,
        };
        groupsMap.set(entry.operation_date, group);
      }

      group.entries.push(entry);
      if (entry.entry_type === 'INGRESO') {
        group.totalIngresos = roundToDecimals(group.totalIngresos + Number(entry.amount), 4);
      } else {
        group.totalEgresos = roundToDecimals(group.totalEgresos + Number(entry.amount), 4);
      }
    }

    return Array.from(groupsMap.values()).sort((a, b) => b.date.localeCompare(a.date));
  });

  readonly nonVesQueue = computed<NonVesOrderQueueItem[]>(() => {
    const paidByOrder = new Map<string, number>();

    for (const entry of this.ledger()) {
      if (entry.order_id && entry.entry_type === 'EGRESO' && entry.category === 'PAGO_PAIS') {
        const prev = paidByOrder.get(entry.order_id) ?? 0;
        paidByOrder.set(entry.order_id, roundToDecimals(prev + Number(entry.amount), 4));
      }
    }

    return this.nonVesOrders().map((order) => {
      const paid = paidByOrder.get(order.id) ?? 0;
      const remaining = roundToDecimals(
        Math.max(0, Number(order.amount_to_deliver_dest) - paid),
        4
      );
      return { order, paidAmount: paid, remainingAmount: remaining };
    });
  });

  readonly selectedIntlItem = computed(() => {
    const id = this.selectedIntlOrderId();
    if (!id) {
      return null;
    }
    return this.nonVesQueue().find((item) => item.order.id === id) ?? null;
  });

  async ngOnInit(): Promise<void> {
    this.selectedOwnerAccountId.set(this.route.snapshot.queryParamMap.get('ownerAccountId'));
    const editEntryId = this.route.snapshot.queryParamMap.get('editEntryId');
    const requestedTab = this.route.snapshot.queryParamMap.get('tab');
    const universalDisbursementId = this.route.snapshot.queryParamMap.get(
      'universalDisbursementId'
    );
    const correctionPaymentId = this.route.snapshot.queryParamMap.get('correctionPaymentId');
    const correctionDisbursementId = this.route.snapshot.queryParamMap.get(
      'correctionDisbursementId'
    );
    const correctionExecutionId = this.route.snapshot.queryParamMap.get(
      'correctionExecutionId'
    );
    if (requestedTab === 'universal' || requestedTab === 'integral') {
      this.activeTab.set(requestedTab);
    }

    this.route.queryParamMap
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe((params) => {
        const nextOwnerId = params.get('ownerAccountId');
        if (nextOwnerId !== this.selectedOwnerAccountId()) {
          this.selectedOwnerAccountId.set(nextOwnerId);
          void this.loadAll();
        }
      });

    await this.loadAll();
    if (editEntryId) {
      const { data, error } = await this.supabase.getCashLedger({
        entryId: editEntryId,
        limit: 1,
      });
      if (error) {
        this.errorMessage.set(`No se pudo cargar el movimiento para editar: ${error.message}`);
        return;
      }
      const entry = data?.[0];
      if (entry) {
        this.openEditModal(entry);
      } else {
        this.errorMessage.set('El movimiento operativo ya no está disponible para editar.');
      }
    }
    if (universalDisbursementId) {
      await this.openPreselectedUniversalDisbursement(universalDisbursementId);
    } else if (correctionPaymentId) {
      await this.openPreselectedCorrectionPayment(correctionPaymentId);
    } else if (correctionDisbursementId) {
      await this.openPreselectedCorrectionDisbursement(correctionDisbursementId);
    } else if (correctionExecutionId) {
      await this.openPreselectedCorrectionExecution(correctionExecutionId);
    }
  }

  private async openPreselectedUniversalDisbursement(disbursementId: string): Promise<void> {
    this.activeTab.set('universal');
    const { data, error } = await this.supabase.getDisbursementQueue({
      disbursementId,
      onlyPending: true,
      limit: 1,
    });
    if (error) {
      this.errorMessage.set(`No se pudo cargar la salida para ejecutar: ${error.message}`);
      return;
    }
    const item = data?.[0];
    if (!item) {
      this.errorMessage.set('La salida ya no está pendiente de ejecución.');
      return;
    }
    this.universalQueue.set([
      item,
      ...this.universalQueue().filter((queued) => queued.disbursement_id !== item.disbursement_id),
    ]);
    this.selectUniversalItem(item);
  }

  private async openPreselectedCorrectionPayment(paymentId: string): Promise<void> {
    this.activeTab.set('integral');
    this.integralMode.set('payment');
    const { data, error } = await this.supabase.getPaymentBalances({
      paymentId,
      onlyActive: true,
      limit: 1,
    });
    if (error) {
      this.errorMessage.set(`No se pudo cargar el pago para corregir: ${error.message}`);
      return;
    }
    const payment = data?.[0];
    if (!payment) {
      this.errorMessage.set('El pago ya no está activo para corregir.');
      return;
    }
    this.allActivePayments.set([
      payment,
      ...this.allActivePayments().filter((item) => item.payment_id !== payment.payment_id),
    ]);
    this.onSelectIntegralPayment(payment.payment_id);
  }

  private async openPreselectedCorrectionDisbursement(disbursementId: string): Promise<void> {
    this.activeTab.set('integral');
    this.integralMode.set('disbursement');
    const { data, error } = await this.supabase.getDisbursementQueue({
      disbursementId,
      limit: 1,
    });
    if (error) {
      this.errorMessage.set(`No se pudo cargar la salida para corregir: ${error.message}`);
      return;
    }
    const disbursement = data?.[0];
    if (!disbursement) {
      this.errorMessage.set('La salida ya no está disponible para corregir.');
      return;
    }
    this.universalQueue.set([
      disbursement,
      ...this.universalQueue().filter((item) => item.disbursement_id !== disbursement.disbursement_id),
    ]);
    this.onSelectIntegralDisbursement(disbursement.disbursement_id);
  }

  private async openPreselectedCorrectionExecution(executionId: string): Promise<void> {
    this.activeTab.set('integral');
    this.integralMode.set('execution');
    const { data, error } = await this.supabase.getDisbursementExecutionById(executionId);
    if (error) {
      this.errorMessage.set(`No se pudo cargar la ejecución para corregir: ${error.message}`);
      return;
    }
    if (!data) {
      this.errorMessage.set('La ejecución ya no está activa para corregir.');
      return;
    }
    this.recentExecutions.set([
      data,
      ...this.recentExecutions().filter((item) => item.id !== data.id),
    ]);
    this.onSelectIntegralExecution(data.id);
  }

  onCurrencyFilterChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    this.selectedCurrencyFilter.set(target.value);
  }

  onExpenseFilterChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    const value = target.value;
    this.selectedExpenseFilter.set(
      value === 'OPERATING' || value === 'NORMAL' ? value : 'ALL'
    );
  }

  async onOwnerAccountFilterChange(event: Event): Promise<void> {
    const target = event.target as HTMLSelectElement;
    const value = target.value;
    const nextFilter = value === 'ALL' ? null : value;
    this.selectedOwnerAccountId.set(nextFilter);

    await this.router.navigate([], {
      relativeTo: this.route,
      queryParams: { ownerAccountId: nextFilter },
      queryParamsHandling: 'merge',
    });
    await this.loadAll();
  }

  onEntryAccountChange(accountCode: string): void {
    this.entryAccount.set(accountCode);
    const currentOwnerId = this.entryOwnerAccountId();
    if (currentOwnerId) {
      const selected = this.ownerAccountMap().get(currentOwnerId);
      if (!selected || !isOwnerAccountCompatible(selected.account_code, accountCode)) {
        this.entryOwnerAccountId.set('');
      }
    }
  }

  onP2pCurrencyChange(accountCode: string): void {
    this.p2pCurrencyAccount.set(accountCode);
    const currentOwnerId = this.p2pOwnerAccountId();
    if (currentOwnerId) {
      const selected = this.ownerAccountMap().get(currentOwnerId);
      if (!selected || !isOwnerAccountCompatible(selected.account_code, accountCode)) {
        this.p2pOwnerAccountId.set('');
      }
    }
  }

  onTransferFromChange(fromId: string): void {
    this.transferFromAccountId.set(fromId);
    const fromAcc = fromId ? this.ownerAccountMap().get(fromId) : null;
    const toId = this.transferToAccountId();
    if (!fromAcc || !toId) {
      this.transferToAccountId.set('');
      return;
    }
    const toAcc = this.ownerAccountMap().get(toId);
    if (!toAcc || toAcc.id === fromAcc.id || toAcc.account_code !== fromAcc.account_code) {
      this.transferToAccountId.set('');
    }
  }

  async clearOwnerAccountFilter(): Promise<void> {
    this.selectedOwnerAccountId.set(null);
    await this.router.navigate([], {
      relativeTo: this.route,
      queryParams: { ownerAccountId: null },
      queryParamsHandling: 'merge',
    });
    await this.loadAll();
  }

  getOwnerAccountLabel(ownerAccountId: string | null | undefined): string | null {
    if (!ownerAccountId) {
      return null;
    }
    const found = this.ownerAccountMap().get(ownerAccountId);
    return found ? `${found.account_name} (${found.owner_name})` : null;
  }

  onEntryCategoryChange(category: CashCategory): void {
    this.entryCategory.set(category);
    if (category === 'GASTO_BANCARIO' || category === 'SALIDA_JEFE' || category === 'SALIDA_CONTROL') {
      this.entryType.set('EGRESO');
    } else if (category === 'ENTRADA_JEFE') {
      this.entryType.set('INGRESO');
    }
  }

  selectIntlOrder(item: NonVesOrderQueueItem): void {
    this.selectedIntlOrderId.set(item.order.id);
    this.intlOwnerAccountId.set('');
    this.intlPayoutAmount.set(item.remainingAmount > 0 ? item.remainingAmount : item.order.amount_to_deliver_dest);
    this.intlBankFeeAmount.set(0);
    this.intlBankFeeAccount.set(item.order.destination_account);
    this.intlBankFeeNotes.set('');
    this.intlPayoutNotes.set('');
  }

  exportLedgerExcel(): void {
    const entries = this.filteredLedger();
    if (entries.length === 0) {
      this.errorMessage.set('No hay movimientos filtrados para exportar.');
      return;
    }

    const ownerMap = new Map(this.ownerAccounts().map((a) => [a.id, `${a.owner_name} - ${a.account_name}`]));

    const rows = entries.map((e) => ({
      'Fecha Comprobante': e.voucher_date ?? e.operation_date,
      'Fecha Proceso': e.processed_date ?? e.operation_date,
      'Ingresado el': formatShortDateTime(e.entered_at ?? e.created_at),
      'Cuenta / Dueño': e.owner_account_id ? (ownerMap.get(e.owner_account_id) ?? 'Cuenta asignada') : 'Sin Dueño (Jefe)',
      Moneda: e.account_code,
      Tipo: getCashEntryTypeLabel(e.entry_type),
      Categoría: getCashCategoryLabel(e.category),
      Monto: e.amount,
      'Equivalente USDT': e.usdt_pair_amount ?? '',
      'Detalle / Notas': e.notes ?? '',
    }));

    this.excelExport.exportToExcel(`movimientos-caja-${getTodayIsoDate()}.xlsx`, [
      { sheetName: 'Movimientos Caja', rows },
    ]);

    this.successMessage.set('Archivo Excel de movimientos descargado correctamente.');
  }

  async exportCountriesToBsExcel(): Promise<void> {
    this.exportingOrders.set(true);
    this.errorMessage.set('');

    const { data, error } = await this.supabase.getOrders({ limit: 500 });
    this.exportingOrders.set(false);

    if (error) {
      this.errorMessage.set(`Error al consultar órdenes para Excel: ${error.message}`);
      return;
    }

    const orders = data ?? [];
    if (orders.length === 0) {
      this.errorMessage.set('No hay órdenes entre países y Bs para exportar.');
      return;
    }

    const ownerMap = new Map(this.ownerAccounts().map((a) => [a.id, `${a.owner_name} - ${a.account_name}`]));

    const rows = orders.map((o) => ({
      'Fecha Comprobante': o.voucher_date ?? o.operation_date,
      'Fecha Proceso': o.processed_date ?? o.operation_date,
      'País / Moneda Origen': o.origin_account,
      'Cuenta de Entrada': o.origin_owner_account_id ? (ownerMap.get(o.origin_owner_account_id) ?? 'Cuenta asignada') : 'Sin Dueño (Jefe)',
      'Monto Recibido / Por Cobrar': o.amount_received_origin,
      'Moneda Destino': o.destination_account,
      'Monto a Entregar (Bs / Destino)': o.amount_to_deliver_dest,
      Estado: getOrderStatusLabel(o.status),
      'Referencia / Notas': o.notes ?? '',
    }));

    this.excelExport.exportToExcel(`paises-a-bs-${getTodayIsoDate()}.xlsx`, [
      { sheetName: 'Países a Bs', rows },
    ]);

    this.successMessage.set('Archivo Excel de órdenes Países → Bs descargado correctamente.');
  }

  async loadAll(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const ownerFilterValue = this.selectedOwnerAccountId();
    const onlyUnassigned = ownerFilterValue === 'UNASSIGNED';
    const ownerAccountFilter =
      ownerFilterValue && ownerFilterValue !== 'UNASSIGNED' ? ownerFilterValue : undefined;

    const [
      accountsRes,
      ownerAccountsRes,
      ledgerRes,
      ratesRes,
      ordersRes,
      receivablesRes,
      payBalRes,
      univQueueRes,
      execRes,
    ] = await Promise.all([
      this.supabase.getBinanceAccounts(),
      this.supabase.getOwnerAccounts(),
      this.supabase.getCashLedger({
        ownerAccountId: ownerAccountFilter,
        onlyUnassigned,
        limit: 300,
      }),
      this.supabase.getDailyRates(),
      this.supabase.getOrders({
        excludeDestinationAccount: 'VES',
        statuses: ['PENDING', 'PARTIAL'],
        limit: 100,
      }),
      this.supabase.getOrders({
        calculationMode: 'INVERSE',
        receivableStatus: 'PENDING',
        destinationAccount: 'VES',
        limit: 100,
      }),
      this.supabase.getPaymentBalances({ onlyActive: true, limit: 150 }),
      this.supabase.getDisbursementQueue({ onlyPending: true, limit: 150 }),
      this.supabase.getDisbursementExecutions(80),
    ]);

    this.allActivePayments.set(payBalRes.data ?? []);
    this.universalQueue.set(univQueueRes.data ?? []);
    this.recentExecutions.set(execRes.data ?? []);

    this.loading.set(false);

    const firstError =
      accountsRes.error ??
      ownerAccountsRes.error ??
      ledgerRes.error ??
      ratesRes.error ??
      ordersRes.error ??
      receivablesRes.error;
    if (firstError) {
      this.errorMessage.set(`Error cargando datos de Caja: ${firstError.message}`);
      return;
    }

    this.accounts.set(accountsRes.data ?? []);
    this.ownerAccounts.set(ownerAccountsRes.data ?? []);
    this.ledger.set(ledgerRes.data ?? []);
    this.dailyRates.set(ratesRes.data ?? []);
    this.nonVesOrders.set(ordersRes.data ?? []);
    this.pendingControlReceivables.set(receivablesRes.data ?? []);

    if (!this.nonVesOrders().some((o) => o.id === this.selectedIntlOrderId())) {
      this.selectedIntlOrderId.set(null);
    }
    if (
      !this.pendingControlReceivables().some(
        (order) => order.id === this.selectedControlReceivableId()
      )
    ) {
      this.selectedControlReceivableId.set(null);
      this.receivableOwnerAccountId.set('');
    }
  }

  async submitCashEntry(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    if (this.entryAmount() <= 0) {
      this.errorMessage.set('El monto del movimiento debe ser mayor que cero.');
      return;
    }

    const category = this.entryCategory();
    const effectiveType: CashEntryType =
      category === 'GASTO_BANCARIO' || category === 'SALIDA_JEFE' || category === 'SALIDA_CONTROL'
        ? 'EGRESO'
        : category === 'ENTRADA_JEFE'
          ? 'INGRESO'
          : this.entryType();

    this.saving.set(true);
    const { data, error } = await this.supabase.createCashEntry({
      operation_date: this.entryDate(),
      cutoff_period: this.entryCutoff(),
      account_code: this.entryAccount(),
      entry_type: effectiveType,
      category,
      amount: this.entryAmount(),
      owner_account_id: this.entryOwnerAccountId() || null,
      notes: this.entryNotes().trim() || null,
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar el movimiento en Caja.');
      return;
    }

    this.successMessage.set(
      `${getCashEntryTypeLabel(data.entry_type)} de ${data.amount} ${data.account_code} (${getCashCategoryLabel(data.category)}) registrado en Caja.`
    );
    this.entryAmount.set(0);
    this.entryOwnerAccountId.set('');
    this.entryNotes.set('');
    await this.loadAll();
  }

  async submitControlRemittance(form: RemittanceFormSubmission): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    if (form.originAccount === form.destinationAccount) {
      this.errorMessage.set('La moneda origen y la moneda destino deben ser distintas.');
      return;
    }
    if (form.calculationMode === 'INVERSE' && form.destinationAccount !== 'VES') {
      this.errorMessage.set('Los envíos inversos sólo se permiten hacia VES.');
      return;
    }

    if (
      form.botQuoteMode !== 'RATE' ||
      !Number.isFinite(form.botQuoteValue) ||
      form.botQuoteValue <= 0 ||
      !Number.isFinite(form.amountToDeliverDest) ||
      form.amountToDeliverDest <= 0 ||
      (form.calculationMode === 'NORMAL' &&
        (!Number.isFinite(form.amountReceivedOrigin) || form.amountReceivedOrigin <= 0))
    ) {
      this.errorMessage.set('La tasa y los montos requeridos deben ser mayores que cero.');
      return;
    }

    this.saving.set(true);
    const { data, error } = await this.supabase.registerControlRemittance({
      p_operation_date: form.operationDate,
      p_cutoff_period: form.cutoffPeriod,
      p_voucher_date: form.voucherDate,
      p_origin_account: form.originAccount,
      p_destination_account: form.destinationAccount,
      p_origin_owner_account_id: form.originOwnerAccountId || null,
      p_bot_quote_mode: 'RATE',
      p_bot_quote_value: form.botQuoteValue,
      p_calculation_mode: form.calculationMode,
      p_amount_received_origin:
        form.calculationMode === 'NORMAL' ? form.amountReceivedOrigin : null,
      p_amount_to_deliver_dest: form.amountToDeliverDest,
      p_notes: form.notes || null,
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(
        error?.message ?? 'No se pudo registrar el envío ATC.'
      );
      return;
    }

    this.successMessage.set(
      data.calculation_mode === 'INVERSE'
        ? `Envío ATC inverso registrado. Bs enviados: ${data.amount_to_deliver_dest} VES; pendiente por cobrar: ${data.amount_received_origin} ${form.originAccount} (${data.receivable_status}).`
        : `Orden ATC ${form.originAccount} → ${form.destinationAccount} registrada. Recibido: ${data.amount_received_origin} ${form.originAccount}; a entregar: ${data.amount_to_deliver_dest} ${form.destinationAccount} (${data.receivable_status}).`
    );
    this.remittanceForm()?.reset();
    await this.loadAll();
  }

  selectControlReceivable(order: RemittanceOrder): void {
    this.selectedControlReceivableId.set(order.id);
    this.receivableCollectionDate.set(getTodayIsoDate());
    this.receivableVoucherDate.set(getTodayIsoDate());
    this.receivableCollectionCutoff.set(getCurrentCutoffPeriod());
    this.receivableOwnerAccountId.set('');
    this.receivableCollectionNotes.set('');
    this.errorMessage.set('');
    this.successMessage.set('');
  }

  async submitReceivableCollection(): Promise<void> {
    const order = this.selectedControlReceivable();
    if (!order) {
      this.errorMessage.set('Selecciona una cuenta pendiente antes de registrar su cobro.');
      return;
    }
    if (
      order.calculation_mode !== 'INVERSE' ||
      order.receivable_status !== 'PENDING' ||
      order.destination_account !== 'VES'
    ) {
      this.errorMessage.set('Sólo se pueden cobrar pendientes inversos con destino VES.');
      return;
    }

    const ownerAccountId = this.receivableOwnerAccountId();
    if (
      ownerAccountId &&
      !this.availableReceivableOwnerAccounts().some((account) => account.id === ownerAccountId)
    ) {
      this.errorMessage.set('La cuenta de origen debe coincidir con la moneda pendiente de cobro.');
      return;
    }

    this.saving.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');
    const { data, error } = await this.supabase.registerControlReceivableCollection({
      p_order_id: order.id,
      p_operation_date: this.receivableCollectionDate(),
      p_cutoff_period: this.receivableCollectionCutoff(),
      p_voucher_date: this.receivableVoucherDate(),
      p_owner_account_id: ownerAccountId || null,
      p_notes: this.receivableCollectionNotes().trim() || null,
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(
        error?.message ??
          'No se pudo registrar el cobro mediante register_control_receivable_collection.'
      );
      return;
    }

    this.successMessage.set(
      `Cobro del pedido #${data.order_id.slice(0, 8)} registrado. Ingreso de origen creado (ID ${data.collection_entry_id.slice(0, 8)}); estado: ${data.receivable_status}.`
    );
    this.selectedControlReceivableId.set(null);
    this.receivableOwnerAccountId.set('');
    this.receivableCollectionNotes.set('');
    await this.loadAll();
  }

  async submitP2p(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    if (this.p2pCurrencyAmount() <= 0 || this.p2pUsdtAmount() <= 0) {
      this.errorMessage.set('Los montos de moneda y USDT deben ser mayores que cero.');
      return;
    }

    this.saving.set(true);
    const { data, error } = await this.supabase.registerP2pConversion({
      p_operation_date: this.p2pDate(),
      p_cutoff_period: this.p2pCutoff(),
      p_currency_account: this.p2pCurrencyAccount(),
      p_direction: this.p2pDirection(),
      p_currency_amount: this.p2pCurrencyAmount(),
      p_usdt_amount: this.p2pUsdtAmount(),
      p_notes: this.p2pNotes().trim() || null,
      p_owner_account_id: this.p2pOwnerAccountId() || null,
      p_usdt_owner_account_id: this.p2pUsdtOwnerAccountId() || null,
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar la conversión P2P.');
      return;
    }

    this.successMessage.set(
      `Conversión P2P registrada. Tasa implícita: ${data.implied_usdt_rate} ${this.p2pCurrencyAccount()} / USDT.`
    );
    this.p2pCurrencyAmount.set(0);
    this.p2pUsdtAmount.set(0);
    this.p2pNotes.set('');
    await this.loadAll();
  }

  async submitIntlPayout(): Promise<void> {
    const sel = this.selectedIntlItem();
    if (!sel) {
      this.errorMessage.set('Selecciona una orden internacional antes de registrar el pago.');
      return;
    }

    if (this.intlPayoutAmount() <= 0) {
      this.errorMessage.set('El monto del pago debe ser mayor que cero.');
      return;
    }

    if (this.intlBankFeeAmount() < 0) {
      this.errorMessage.set('El gasto bancario no puede ser negativo.');
      return;
    }

    this.saving.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');

    const { data, error } = await this.supabase.registerOrderPayout({
      p_order_id: sel.order.id,
      p_payout_amount: this.intlPayoutAmount(),
      p_operation_date: this.intlPayoutDate(),
      p_cutoff_period: sel.order.cutoff_period,
      p_bank_fee_amount: this.intlBankFeeAmount() || 0,
      p_bank_fee_account: this.intlBankFeeAmount() > 0 ? this.intlBankFeeAccount() : null,
      p_notes: this.intlPayoutNotes().trim() || null,
      p_bank_fee_notes: this.intlBankFeeAmount() > 0 ? this.intlBankFeeNotes().trim() || null : null,
      p_owner_account_id: this.intlOwnerAccountId() || null,
    });

    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar el pago internacional.');
      return;
    }

    this.successMessage.set(
      `Pago internacional registrado. Estado orden #${sel.order.id.slice(0, 8)}: ${getOrderStatusLabel(data.new_order_status)} (Total pagado: ${data.total_paid_dest} ${sel.order.destination_account}).`
    );
    this.intlOwnerAccountId.set('');
    this.intlBankFeeAmount.set(0);
    this.intlBankFeeNotes.set('');
    this.intlPayoutNotes.set('');
    await this.loadAll();
  }

  async submitInternalTransfer(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    const fromId = this.transferFromAccountId();
    const toId = this.transferToAccountId();
    const amount = this.transferAmount();
    const fee = this.transferBankFee() || 0;

    if (!fromId || !toId) {
      this.errorMessage.set('Debes seleccionar la cuenta origen y la cuenta destino.');
      return;
    }

    if (fromId === toId) {
      this.errorMessage.set('La cuenta origen y la cuenta destino deben ser distintas.');
      return;
    }

    if (amount <= 0) {
      this.errorMessage.set('El monto a traspasar debe ser mayor que cero.');
      return;
    }

    if (fee < 0) {
      this.errorMessage.set('El gasto bancario no puede ser negativo.');
      return;
    }

    this.saving.set(true);
    const { data, error } = await this.supabase.registerInternalAccountTransfer({
      p_from_owner_account_id: fromId,
      p_to_owner_account_id: toId,
      p_amount: amount,
      p_processed_date: this.transferDate(),
      p_notes: this.transferNotes().trim() || null,
      p_bank_fee_amount: fee,
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar el traspaso entre cuentas.');
      return;
    }

    const fromAcc = this.ownerAccountMap().get(fromId);
    const toAcc = this.ownerAccountMap().get(toId);
    this.successMessage.set(
      `Traspaso de ${amount} ${fromAcc?.account_code ?? ''} registrado (${fromAcc?.account_name ?? 'Origen'} → ${toAcc?.account_name ?? 'Destino'}).`
    );
    this.transferAmount.set(0);
    this.transferBankFee.set(0);
    this.transferNotes.set('');
    await this.loadAll();
  }

  async submitDailyRate(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    if (!Number.isFinite(this.rateValue()) || this.rateValue() <= 0) {
      this.errorMessage.set('La tasa manual debe ser mayor que cero.');
      return;
    }
    const reason = this.rateReason().trim();
    if (!reason) {
      this.errorMessage.set('El motivo del cambio de tasa es obligatorio.');
      return;
    }

    this.saving.set(true);
    const { data, error } = await this.supabase.upsertDailyRate(
      this.rateDate(),
      this.rateAccountCode(),
      this.rateValue(),
      reason
    );
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo guardar la tasa base del día.');
      return;
    }

    this.successMessage.set(
      `Tasa base guardada: ${data.account_code} = ${data.manual_usdt_rate} / USDT (${data.rate_date}).`
    );
    this.rateValue.set(0);
    this.rateReason.set('');
    await this.loadAll();
  }

  canSoftDeleteIncome(entry: CashLedgerEntry): boolean {
    return (
      this.isAdminOrControl() &&
      entry.entry_type === 'INGRESO' &&
      entry.order_id === null &&
      (entry.category === 'AJUSTE' || entry.category === 'ENTRADA_JEFE')
    );
  }

  async confirmDeleteEntry(entry: CashLedgerEntry): Promise<void> {
    if (!this.canSoftDeleteIncome(entry)) {
      this.errorMessage.set('Solo se pueden anular ingresos manuales no vinculados.');
      return;
    }
    const reason = window.prompt(
      `¿Seguro que deseas anular este ingreso (${entry.amount} ${entry.account_code})?\n\nEscribe el motivo obligatorio:`
    );
    if (reason === null) {
      return;
    }
    if (!reason.trim()) {
      this.errorMessage.set('El motivo de anulación es obligatorio.');
      return;
    }
    this.errorMessage.set('');
    this.successMessage.set('');
    try {
      const { data, error } = await this.supabase.softDeleteCashIncome({
        p_entry_id: entry.id,
        p_reason: reason.trim(),
      });
      if (error) {
        this.errorMessage.set(`Error al anular movimiento: ${error.message}`);
        return;
      }
      if (data !== true) {
        this.errorMessage.set('No se confirmó la anulación del ingreso.');
        return;
      }
      this.successMessage.set('Ingreso anulado y registrado en auditoría.');
      await this.loadAll();
    } catch (error: unknown) {
      this.errorMessage.set(
        `Error al anular movimiento: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    }
  }

  openEditModal(entry: CashLedgerEntry): void {
    this.editingEntry.set(entry);
    this.editAmount.set(Number(entry.amount) || 0);
    this.editOwnerAccountId.set(entry.owner_account_id ?? '');
    this.editVoucherDate.set(entry.voucher_date ?? entry.operation_date ?? '');
    this.editProcessedDate.set(entry.processed_date ?? entry.operation_date ?? '');
    this.editCategory.set(entry.category ?? 'AJUSTE');
    this.editEmployeeName.set(entry.employee_name ?? '');
    this.editNotes.set(entry.notes ?? '');
    this.editReason.set('');
    this.editAllowOverdraft.set(false);
    this.editOverdraftReason.set('');
    this.editError.set('');
  }

  closeEditModal(): void {
    this.editingEntry.set(null);
    this.editError.set('');
  }

  async reverseEditedEntry(): Promise<void> {
    const entry = this.editingEntry();
    if (!entry) return;
    const reason = this.editReason().trim();
    if (!reason) {
      this.editError.set('El motivo es obligatorio para reversar un movimiento.');
      return;
    }
    this.editSaving.set(true);
    this.editError.set('');
    const { data, error } = await this.supabase.reverseCashLedgerEntryIntegral({
      p_entry_id: entry.id,
      p_reason: reason,
    });
    this.editSaving.set(false);
    if (error || !data) {
      this.editError.set(error?.message || 'No se pudo reversar el movimiento.');
      return;
    }
    this.editingEntry.set(null);
    this.successMessage.set('Movimiento reversado integralmente con contra-asiento auditado.');
    await this.loadAll();
  }

  async saveEditedEntry(): Promise<void> {
    const entry = this.editingEntry();
    if (!entry) {
      return;
    }

    const amount = Number(this.editAmount());
    if (!Number.isFinite(amount) || amount <= 0) {
      this.editError.set('El monto debe ser mayor a 0.');
      return;
    }

    const reason = this.editReason().trim();
    if (!reason) {
      this.editError.set('El motivo de edición es obligatorio.');
      return;
    }

    if (this.editAllowOverdraft() && !this.editOverdraftReason().trim()) {
      this.editError.set('El motivo de sobregiro es obligatorio.');
      return;
    }

    this.editSaving.set(true);
    this.editError.set('');

    try {
      const ownerId = this.editOwnerAccountId().trim();
      const { data, error } = await this.supabase.correctCashLedgerEntryIntegral({
        p_entry_id: entry.id,
        p_new_amount: amount,
        p_new_category: this.editCategory(),
        p_new_owner_account_id: ownerId || null,
        p_new_employee_name: this.editEmployeeName().trim() || null,
        p_new_frozen_usdt_rate: entry.frozen_usdt_rate ?? null,
        p_new_notes: this.editNotes().trim() || null,
        p_reason: reason,
        p_allow_overdraft: this.editAllowOverdraft(),
        p_overdraft_reason: this.editAllowOverdraft() ? this.editOverdraftReason().trim() : null,
      });

      if (error) {
        this.editError.set(error.message || 'No se pudo corregir el movimiento.');
        return;
      }
      if (!data) {
        this.editError.set('No se confirmó la corrección integral del movimiento.');
        return;
      }

      this.editingEntry.set(null);
      this.successMessage.set('Movimiento de caja corregido integralmente y auditado.');
      await this.loadAll();
    } catch (error: unknown) {
      this.editError.set(error instanceof Error ? error.message : 'Error desconocido al corregir el movimiento.');
    } finally {
      this.editSaving.set(false);
    }
  }

  async confirmBankPayment(pay: PaymentBalanceView): Promise<void> {
    this.saving.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');
    const { data, error } = await this.supabase.confirmOperationPayment({
      p_payment_id: pay.payment_id,
      p_notes: `Confirmación bancaria ✅ desde Caja (${pay.operation_code})`,
    });
    this.saving.set(false);
    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo confirmar el pago.');
      return;
    }
    this.successMessage.set(`Pago de ${pay.amount_received} ${pay.currency_code} confirmado (✅).`);
    await this.loadAll();
  }

  selectUniversalItem(item: DisbursementQueueItem): void {
    this.univDisbursementId.set(item.disbursement_id);
    this.univDeliveredAmount.set(Number(item.pending_amount_dest));
    this.univDebitedAmount.set(Number(item.pending_amount_dest));
    this.univOwnerAccountId.set('');
    this.univPaidCurrency.set('');
    this.univBankRef.set('');
    this.univFeeAmount.set(0);
    this.univFeeCurrency.set('');
    this.univOverrideUnverified.set(false);
    this.univOverrideReason.set('');
    this.univAllowOverdraft.set(false);
    this.univOverdraftReason.set('');
  }

  onUnivAccountChange(ownerAccountId: string): void {
    this.univOwnerAccountId.set(ownerAccountId);
    const oa = this.ownerAccountMap().get(ownerAccountId);
    this.univPaidCurrency.set(oa ? oa.account_code : '');
    if (oa && !this.univFeeCurrency()) {
      this.univFeeCurrency.set(oa.account_code);
    }
  }

  async submitUniversalExecution(): Promise<void> {
    const sel = this.selectedUniversalItem();
    if (!sel) {
      this.errorMessage.set('Selecciona una salida de la cola.');
      return;
    }
    const ownerId = this.univOwnerAccountId();
    const paidCurr = this.univPaidCurrency();
    if (!ownerId || !paidCurr) {
      this.errorMessage.set('Selecciona la cuenta real pagadora.');
      return;
    }
    if (!sel.all_payments_confirmed && (!this.univOverrideUnverified() || !this.univOverrideReason().trim())) {
      this.errorMessage.set('El pago origen está pendiente de confirmar (⏳). Marca la autorización y escribe el motivo.');
      return;
    }
    if (this.univAllowOverdraft() && !this.univOverdraftReason().trim()) {
      this.errorMessage.set('Indica el motivo obligatorio para autorizar el sobregiro temporal.');
      return;
    }
    this.saving.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');
    const fee = Number(this.univFeeAmount()) || 0;
    const { data, error } = await this.supabase.executeDisbursement({
      p_disbursement_id: sel.disbursement_id,
      p_paid_from_currency: paidCurr,
      p_paid_from_owner_account_id: ownerId,
      p_debited_amount: Number(this.univDebitedAmount()),
      p_delivered_amount: Number(this.univDeliveredAmount()),
      p_execution_date: this.univExecutionDate(),
      p_bank_or_blockchain_ref: this.univBankRef().trim() || null,
      p_fee_amount: fee,
      p_fee_currency: fee > 0 ? (this.univFeeCurrency().trim() || paidCurr) : null,
      p_override_unverified: this.univOverrideUnverified(),
      p_override_reason: this.univOverrideUnverified() ? this.univOverrideReason().trim() : null,
      p_allow_overdraft: this.univAllowOverdraft(),
      p_overdraft_reason: this.univAllowOverdraft() ? this.univOverdraftReason().trim() : null,
      p_idempotency_key: generateIdempotencyKey(),
    });
    this.saving.set(false);
    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo ejecutar la salida.');
      return;
    }
    this.successMessage.set(
      `Ejecución registrada: debitado ${data.debited_amount} ${data.paid_from_currency} → entregado ${data.delivered_amount} ${data.delivered_currency}.`
    );
    this.univDisbursementId.set(null);
    await this.loadAll();
  }

  onSelectIntegralPayment(paymentId: string): void {
    this.intPayId.set(paymentId);
    const p = this.allActivePayments().find((x) => x.payment_id === paymentId);
    if (p) {
      this.intPayAmount.set(Number(p.amount_received));
      this.intPayOwnerId.set(p.owner_account_id ?? '');
      this.intPayRef.set(p.voucher_reference ?? '');
    }
  }

  onSelectIntegralDisbursement(disbId: string): void {
    this.intDisbId.set(disbId);
    const d = this.universalQueue().find((x) => x.disbursement_id === disbId);
    if (d) {
      this.intDisbAmount.set(Number(d.requested_amount_dest));
      this.intDisbRate.set(Number(d.commercial_rate) || 1);
    }
  }

  onSelectIntegralExecution(execId: string): void {
    this.intExecId.set(execId);
    const e = this.recentExecutions().find((x) => x.id === execId);
    if (e) {
      this.intExecOwnerId.set(e.paid_from_owner_account_id ?? '');
      this.intExecDebited.set(Number(e.debited_amount));
      this.intExecDelivered.set(Number(e.delivered_amount));
      this.intExecFee.set(Number(e.fee_amount) || 0);
    }
  }

  async submitIntegralPayment(): Promise<void> {
    if (!this.intPayId() || !this.intReason().trim()) {
      this.errorMessage.set('Selecciona el pago e indica el motivo obligatorio.');
      return;
    }
    this.saving.set(true);
    this.errorMessage.set('');
    const { data, error } = await this.supabase.correctOperationPaymentIntegral({
      p_payment_id: this.intPayId(),
      p_new_amount_received: Number(this.intPayAmount()),
      p_new_owner_account_id: this.intPayOwnerId() || null,
      p_new_voucher_reference: this.intPayRef().trim() || null,
      p_reason: this.intReason().trim(),
    });
    this.saving.set(false);
    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo corregir el pago.');
      return;
    }
    this.successMessage.set('Pago corregido integralmente y auditado.');
    this.intReason.set('');
    await this.loadAll();
  }

  async submitIntegralDisbursement(): Promise<void> {
    if (!this.intDisbId() || !this.intReason().trim()) {
      this.errorMessage.set('Selecciona la salida e indica el motivo obligatorio.');
      return;
    }
    this.saving.set(true);
    this.errorMessage.set('');
    const { data, error } = await this.supabase.correctOperationDisbursementIntegral({
      p_disbursement_id: this.intDisbId(),
      p_new_requested_amount_dest: Number(this.intDisbAmount()),
      p_new_commercial_rate: Number(this.intDisbRate()),
      p_reason: this.intReason().trim(),
    });
    this.saving.set(false);
    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo corregir la salida.');
      return;
    }
    this.successMessage.set('Salida corregida integralmente y auditada.');
    this.intReason.set('');
    await this.loadAll();
  }

  async submitIntegralExecution(): Promise<void> {
    if (!this.intExecId() || !this.intReason().trim()) {
      this.errorMessage.set('Selecciona la ejecución e indica el motivo obligatorio.');
      return;
    }
    this.saving.set(true);
    this.errorMessage.set('');
    const { data, error } = await this.supabase.correctDisbursementExecutionIntegral({
      p_execution_id: this.intExecId(),
      p_new_paid_from_owner_account_id: this.intExecOwnerId() || null,
      p_new_debited_amount: Number(this.intExecDebited()),
      p_new_delivered_amount: Number(this.intExecDelivered()),
      p_new_fee_amount: Number(this.intExecFee()) || 0,
      p_reason: this.intReason().trim(),
    });
    this.saving.set(false);
    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo corregir la ejecución.');
      return;
    }
    this.successMessage.set('Ejecución física corregida integralmente y auditada.');
    this.intReason.set('');
    await this.loadAll();
  }
}
