import { CommonModule } from '@angular/common';
import { Component, EventEmitter, OnInit, Output, computed, inject, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  CashCategory,
  CashLedgerEntry,
  CorrectCashLedgerEntryIntegralDto,
  DisbursementExecution,
  DisbursementQueueItem,
  getCashCategoryLabel,
  getEditableCashCategories,
  OperationProfitabilityView,
  OrderProfitability,
  OwnerAccount,
  PaymentBalanceView,
} from '../models/accounting.models';
import {
  buildFinancialMovementRows,
  FinancialMovementRow,
} from '../models/financial-movements.models';
import { SupabaseService } from '../services/supabase.service';

@Component({
  selector: 'app-financial-correction-workspace',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <section class="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm">
      <header class="flex flex-wrap items-center justify-between gap-3 border-b border-slate-200 p-5">
        <div>
          <h2 class="text-lg font-bold text-slate-800">Movimientos financieros independientes</h2>
          <p class="text-xs text-slate-500">
            Correcciones de movimientos no asociados a una orden y cuentas de apertura.
          </p>
        </div>
        <div class="flex gap-2">
          <input
            type="search"
            aria-label="Buscar movimiento independiente"
            [ngModel]="searchText()"
            (ngModelChange)="searchText.set($event)"
            placeholder="Buscar referencia, cuenta o nota..."
            class="rounded-lg border border-slate-300 px-3 py-2 text-sm"
          />
          <button
            type="button"
            (click)="loadData()"
            [disabled]="loading()"
            class="rounded-lg border border-slate-300 px-3 py-2 text-sm font-medium text-slate-700 disabled:opacity-50"
          >
            {{ loading() ? 'Cargando...' : 'Actualizar' }}
          </button>
        </div>
      </header>

      @if (errorMessage()) {
        <p class="mx-5 mt-4 rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">
          {{ errorMessage() }}
        </p>
      }
      @if (successMessage()) {
        <p class="mx-5 mt-4 rounded-lg border border-emerald-200 bg-emerald-50 p-3 text-sm text-emerald-800">
          {{ successMessage() }}
        </p>
      }

      @if (loading() && standaloneRows().length === 0) {
        <p class="p-8 text-center text-sm text-slate-500">Cargando movimientos independientes...</p>
      } @else if (filteredRows().length === 0) {
        <p class="p-8 text-center text-sm text-slate-500">No hay movimientos independientes para mostrar.</p>
      } @else {
        <div class="overflow-x-auto">
          <table class="min-w-[1100px] w-full text-left text-xs">
            <thead class="border-b border-slate-200 bg-slate-100 text-slate-600">
              <tr>
                <th class="px-3 py-3">Fecha</th>
                <th class="px-3 py-3">Referencia</th>
                <th class="px-3 py-3">Movimiento</th>
                <th class="px-3 py-3">Cuenta</th>
                <th class="px-3 py-3 text-right">Monto</th>
                <th class="px-3 py-3 text-right">Tasa</th>
                <th class="px-3 py-3 text-right">USDT</th>
                <th class="px-3 py-3">Estado</th>
                <th class="px-3 py-3 text-right">Acción</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-100">
              @for (row of filteredRows(); track row.id) {
                <tr>
                  <td class="whitespace-nowrap px-3 py-2.5">{{ row.date | date: 'yyyy-MM-dd HH:mm' }}</td>
                  <td class="px-3 py-2.5">
                    <span class="font-semibold">{{ row.operationCode }}</span>
                    <span class="block text-[10px] text-slate-500">{{ row.id }}</span>
                  </td>
                  <td class="px-3 py-2.5">
                    {{ row.label }}
                    @if (row.category) {
                      <span class="block text-[10px] text-slate-500">{{ getCashCategoryLabel(row.category) }}</span>
                    }
                  </td>
                  <td class="px-3 py-2.5">{{ row.accountLabel }}</td>
                  <td class="whitespace-nowrap px-3 py-2.5 text-right font-mono">
                    {{ row.amount | number: '1.2-8' }} {{ row.currency }}
                  </td>
                  <td class="px-3 py-2.5 text-right font-mono">
                    {{ row.rate === null ? '—' : (row.rate | number: '1.2-8') }}
                  </td>
                  <td class="px-3 py-2.5 text-right font-mono">
                    {{ row.usdtAmount === null ? '—' : (row.usdtAmount | number: '1.2-8') }}
                  </td>
                  <td class="px-3 py-2.5">{{ statusLabel(row.status) }}</td>
                  <td class="px-3 py-2.5 text-right">
                    <button
                      type="button"
                      (click)="openCorrection(row)"
                      [disabled]="!canCorrect(row)"
                      class="rounded-md bg-amber-50 px-2.5 py-1 font-semibold text-amber-800 disabled:cursor-not-allowed disabled:opacity-40"
                    >
                      Corregir
                    </button>
                  </td>
                </tr>
              }
            </tbody>
          </table>
        </div>
      }
    </section>

    <section class="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm">
      <div class="border-b border-slate-200 p-5">
        <h2 class="text-lg font-bold text-slate-800">Saldos de apertura</h2>
        <p class="text-xs text-slate-500">Los ajustes requieren motivo y quedan registrados en el historial.</p>
      </div>
      @if (ownerAccounts().length === 0) {
        <p class="p-6 text-center text-sm text-slate-500">No hay cuentas para mostrar.</p>
      } @else {
        <div class="overflow-x-auto">
          <table class="min-w-full text-left text-sm">
            <thead class="bg-slate-50 text-xs uppercase text-slate-500">
              <tr>
                <th class="px-4 py-3">Cuenta</th>
                <th class="px-4 py-3">Dueño</th>
                <th class="px-4 py-3">Moneda</th>
                <th class="px-4 py-3 text-right">Balance inicial</th>
                <th class="px-4 py-3 text-right">Acción</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-100">
              @for (account of ownerAccounts(); track account.id) {
                <tr>
                  <td class="px-4 py-3 font-medium">{{ account.account_name }}</td>
                  <td class="px-4 py-3">{{ account.owner_name }}</td>
                  <td class="px-4 py-3">{{ account.account_code }}</td>
                  <td class="px-4 py-3 text-right font-mono">
                    {{ account.opening_balance | number: '1.2-8' }} {{ account.account_code }}
                  </td>
                  <td class="px-4 py-3 text-right">
                    <button
                      type="button"
                      (click)="openOpeningBalance(account)"
                      class="rounded-md bg-amber-50 px-2.5 py-1 text-xs font-semibold text-amber-800"
                    >
                      Corregir
                    </button>
                  </td>
                </tr>
              }
            </tbody>
          </table>
        </div>
      }
    </section>

    @if (editingMovement(); as movement) {
      <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4">
        <form
          (ngSubmit)="saveCorrection()"
          class="max-h-[90vh] w-full max-w-2xl space-y-4 overflow-y-auto rounded-2xl bg-white p-5 shadow-xl"
        >
          <div class="flex items-start justify-between gap-3">
            <div>
              <h3 class="font-bold text-slate-800">Corregir movimiento</h3>
              <p class="text-xs text-slate-500">{{ movement.operationCode }} · {{ movement.label }}</p>
            </div>
            <button type="button" (click)="closeCorrection()" class="text-xl text-slate-400" aria-label="Cerrar">×</button>
          </div>
          @if (formError()) {
            <p class="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">{{ formError() }}</p>
          }

          @if (editingMovementSource() === 'ledger') {
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="text-xs font-medium text-slate-700">
                Monto
                <input type="number" min="0.00000001" step="0.00000001" required
                  [ngModel]="amount()" (ngModelChange)="amount.set(+$event)" name="ledgerAmount"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Cuenta dueña
                <select [ngModel]="ownerAccountId()" (ngModelChange)="ownerAccountId.set($event)" name="ledgerAccount"
                  class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  <option value="">Sin cuenta asignada</option>
                  @for (account of ownerAccounts(); track account.id) {
                    <option [value]="account.id">{{ account.owner_name }} — {{ account.account_name }}</option>
                  }
                </select>
              </label>
              <label class="text-xs font-medium text-slate-700">
                Categoría
                <select [ngModel]="category()" (ngModelChange)="category.set($event)" name="ledgerCategory"
                  class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  @for (item of editableCategories(); track item) {
                    <option [value]="item">{{ getCashCategoryLabel(item) }}</option>
                  }
                </select>
              </label>
              <label class="text-xs font-medium text-slate-700">
                Tasa USDT congelada
                <input type="number" min="0" step="0.00000001"
                  [ngModel]="rate()" (ngModelChange)="rate.set($event === '' ? null : +$event)" name="ledgerRate"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Empleado
                <input type="text" [ngModel]="employeeName()" (ngModelChange)="employeeName.set($event)" name="ledgerEmployee"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Nota
                <input type="text" [ngModel]="notes()" (ngModelChange)="notes.set($event)" name="ledgerNotes"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
            </div>
          } @else if (editingMovementSource() === 'payment') {
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="text-xs font-medium text-slate-700">
                Monto recibido
                <input type="number" min="0.00000001" step="0.00000001" required
                  [ngModel]="amount()" (ngModelChange)="amount.set(+$event)" name="paymentAmount"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Cuenta receptora
                <select [ngModel]="ownerAccountId()" (ngModelChange)="ownerAccountId.set($event)" name="paymentAccount"
                  class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  <option value="">Sin cuenta asignada</option>
                  @for (account of ownerAccounts(); track account.id) {
                    <option [value]="account.id">{{ account.owner_name }} — {{ account.account_name }}</option>
                  }
                </select>
              </label>
              <label class="text-xs font-medium text-slate-700">
                Tasa contable USDT
                <input type="number" min="0.00000001" step="0.00000001" required
                  [ngModel]="rate()" (ngModelChange)="rate.set(+$event)" name="paymentRate"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Referencia del comprobante
                <input type="text" [ngModel]="reference()" (ngModelChange)="reference.set($event)" name="paymentReference"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700 sm:col-span-2">
                Nota
                <input type="text" [ngModel]="notes()" (ngModelChange)="notes.set($event)" name="paymentNotes"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
            </div>
          } @else if (editingMovementSource() === 'disbursement') {
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="text-xs font-medium text-slate-700">
                Monto solicitado
                <input type="number" min="0.00000001" step="0.00000001" required
                  [ngModel]="amount()" (ngModelChange)="amount.set(+$event)" name="disbursementAmount"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Tasa comercial
                <input type="number" min="0" step="0.00000001" required
                  [ngModel]="rate()" (ngModelChange)="rate.set(+$event)" name="disbursementRate"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
            </div>
          } @else {
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="text-xs font-medium text-slate-700">
                Monto debitado
                <input type="number" min="0.00000001" step="0.00000001" required
                  [ngModel]="amount()" (ngModelChange)="amount.set(+$event)" name="executionDebit"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Monto entregado
                <input type="number" min="0.00000001" step="0.00000001" required
                  [ngModel]="deliveredAmount()" (ngModelChange)="deliveredAmount.set(+$event)" name="executionDelivered"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Cuenta pagadora
                <select [ngModel]="ownerAccountId()" (ngModelChange)="ownerAccountId.set($event)" name="executionAccount"
                  class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  <option value="">Sin cuenta asignada</option>
                  @for (account of ownerAccounts(); track account.id) {
                    <option [value]="account.id">{{ account.owner_name }} — {{ account.account_name }}</option>
                  }
                </select>
              </label>
              <label class="text-xs font-medium text-slate-700">
                Comisión
                <input type="number" min="0" step="0.00000001"
                  [ngModel]="feeAmount()" (ngModelChange)="feeAmount.set(+$event)" name="executionFee"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700 sm:col-span-2">
                Referencia bancaria o blockchain
                <input type="text" [ngModel]="reference()" (ngModelChange)="reference.set($event)" name="executionReference"
                  class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
            </div>
          }

          <label class="block text-xs font-medium text-slate-700">
            Motivo obligatorio
            <textarea required rows="2" [ngModel]="reason()" (ngModelChange)="reason.set($event)" name="correctionReason"
              class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"></textarea>
          </label>
          <div class="flex flex-wrap justify-between gap-2 border-t border-slate-100 pt-3">
            @if (editingMovementSource() === 'ledger') {
              <button type="button" (click)="reverseMovement()" [disabled]="saving()"
                class="rounded-lg border border-rose-200 bg-rose-50 px-3 py-2 text-xs font-semibold text-rose-700 disabled:opacity-50">
                Reversar movimiento
              </button>
            } @else {
              <span></span>
            }
            <div class="flex gap-2">
              <button type="button" (click)="closeCorrection()" [disabled]="saving()"
                class="rounded-lg border border-slate-300 px-4 py-2 text-sm text-slate-700">Cancelar</button>
              <button type="submit" [disabled]="saving()"
                class="rounded-lg bg-amber-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
                {{ saving() ? 'Guardando...' : 'Aplicar corrección' }}
              </button>
            </div>
          </div>
        </form>
      </div>
    }

    @if (editingOpeningAccount(); as account) {
      <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4">
        <form (ngSubmit)="saveOpeningBalance()" class="w-full max-w-md space-y-4 rounded-2xl bg-white p-5 shadow-xl">
          <div>
            <h3 class="font-bold text-slate-800">Corregir balance inicial</h3>
            <p class="text-xs text-slate-500">{{ account.account_name }} · {{ account.owner_name }}</p>
          </div>
          <label class="block text-xs font-medium text-slate-700">
            Nuevo balance ({{ account.account_code }})
            <input type="number" step="0.00000001" required [ngModel]="openingBalance()"
              (ngModelChange)="openingBalance.set(+$event)" name="openingBalance"
              class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
          </label>
          <label class="block text-xs font-medium text-slate-700">
            Motivo obligatorio
            <textarea required rows="2" [ngModel]="openingReason()" (ngModelChange)="openingReason.set($event)"
              name="openingReason" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"></textarea>
          </label>
          @if (formError()) {
            <p class="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">{{ formError() }}</p>
          }
          <div class="flex justify-end gap-2">
            <button type="button" (click)="editingOpeningAccount.set(null)" [disabled]="saving()"
              class="rounded-lg border border-slate-300 px-4 py-2 text-sm">Cancelar</button>
            <button type="submit" [disabled]="saving()"
              class="rounded-lg bg-amber-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
              {{ saving() ? 'Guardando...' : 'Guardar corrección' }}
            </button>
          </div>
        </form>
      </div>
    }
  `,
})
export class FinancialCorrectionWorkspaceComponent implements OnInit {
  private readonly supabase = inject(SupabaseService);

  @Output() readonly changed = new EventEmitter<void>();

  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');
  readonly formError = signal('');
  readonly searchText = signal('');
  readonly ledgerEntries = signal<CashLedgerEntry[]>([]);
  readonly payments = signal<PaymentBalanceView[]>([]);
  readonly disbursements = signal<DisbursementQueueItem[]>([]);
  readonly executions = signal<DisbursementExecution[]>([]);
  readonly orderProfitability = signal<OrderProfitability[]>([]);
  readonly operationProfitability = signal<OperationProfitabilityView[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly editingMovement = signal<FinancialMovementRow | null>(null);
  readonly editingLedger = signal<CashLedgerEntry | null>(null);
  readonly editingPayment = signal<PaymentBalanceView | null>(null);
  readonly editingDisbursement = signal<DisbursementQueueItem | null>(null);
  readonly editingExecution = signal<DisbursementExecution | null>(null);
  readonly editingOpeningAccount = signal<OwnerAccount | null>(null);
  readonly amount = signal(0);
  readonly deliveredAmount = signal(0);
  readonly feeAmount = signal(0);
  readonly rate = signal<number | null>(null);
  readonly ownerAccountId = signal('');
  readonly category = signal<CashCategory>('AJUSTE');
  readonly employeeName = signal('');
  readonly notes = signal('');
  readonly reference = signal('');
  readonly reason = signal('');
  readonly openingBalance = signal(0);
  readonly openingReason = signal('');
  readonly getCashCategoryLabel = getCashCategoryLabel;

  readonly editableCategories = computed(() => getEditableCashCategories(this.category()));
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
  readonly standaloneRows = computed(() => this.movementRows().filter((row) => !row.orderId));
  readonly filteredRows = computed(() => {
    const search = this.searchText().trim().toLocaleLowerCase();
    if (!search) return this.standaloneRows();
    return this.standaloneRows().filter((row) =>
      [
        row.id,
        row.operationCode,
        row.label,
        row.category ? getCashCategoryLabel(row.category) : '',
        row.currency,
        row.accountLabel,
        row.notes,
        row.status,
      ]
        .join(' ')
        .toLocaleLowerCase()
        .includes(search)
    );
  });

  async ngOnInit(): Promise<void> {
    await this.loadData();
  }

  async loadData(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');
    try {
      const [
        ledgerResult,
        paymentResult,
        disbursementResult,
        executionResult,
        orderResult,
        operationResult,
        ownerResult,
      ] = await Promise.all([
        this.supabase.getAllCashLedger({ includeReversed: true }),
        this.supabase.getAllPaymentBalances(),
        this.supabase.getAllDisbursementQueue(),
        this.supabase.getAllDisbursementExecutions(),
        this.supabase.getOrderProfitability(),
        this.supabase.getAllOperationProfitability(),
        this.supabase.getOwnerAccounts(),
      ]);
      const error =
        ledgerResult.error ??
        paymentResult.error ??
        disbursementResult.error ??
        executionResult.error ??
        orderResult.error ??
        operationResult.error ??
        ownerResult.error;
      if (error) {
        this.errorMessage.set(`No se pudo cargar el espacio financiero: ${error.message}`);
        return;
      }
      this.ledgerEntries.set(ledgerResult.data ?? []);
      this.payments.set(paymentResult.data ?? []);
      this.disbursements.set(disbursementResult.data ?? []);
      this.executions.set(executionResult.data ?? []);
      this.orderProfitability.set(orderResult.data ?? []);
      this.operationProfitability.set(operationResult.data ?? []);
      this.ownerAccounts.set(ownerResult.data ?? []);
    } catch (error: unknown) {
      this.errorMessage.set(
        `No se pudo cargar el espacio financiero: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.loading.set(false);
    }
  }

  canCorrect(row: FinancialMovementRow): boolean {
    if (row.source === 'ledger' || row.source === 'execution') return row.status === 'ACTIVE';
    if (row.source === 'disbursement' || row.source === 'payment') {
      return row.status !== 'CANCELLED';
    }
    return true;
  }

  statusLabel(status: string): string {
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
      default:
        return status || '—';
    }
  }

  async openCorrection(row: FinancialMovementRow): Promise<void> {
    this.errorMessage.set('');
    if (!this.canCorrect(row)) {
      this.errorMessage.set('Este movimiento ya no está disponible para corregir.');
      return;
    }
    this.formError.set('');
    this.reason.set('');
    this.editingLedger.set(null);
    this.editingPayment.set(null);
    this.editingDisbursement.set(null);
    this.editingExecution.set(null);

    if (row.source === 'ledger' && row.ledgerEntryId) {
      const entry = this.ledgerEntries().find((item) => item.id === row.ledgerEntryId);
      if (!entry) {
        this.errorMessage.set('El movimiento ya no está disponible.');
        return;
      }
      this.editingLedger.set(entry);
      this.amount.set(Number(entry.amount));
      this.ownerAccountId.set(entry.owner_account_id ?? '');
      this.category.set(entry.category);
      this.rate.set(entry.frozen_usdt_rate ?? null);
      this.employeeName.set(entry.employee_name ?? '');
      this.notes.set(entry.notes ?? '');
    } else if (row.source === 'payment' && row.paymentId) {
      const payment = this.payments().find((item) => item.payment_id === row.paymentId);
      if (!payment) {
        this.errorMessage.set('El pago ya no está disponible.');
        return;
      }
      this.editingPayment.set(payment);
      this.amount.set(Number(payment.amount_received));
      this.ownerAccountId.set(payment.owner_account_id ?? '');
      this.rate.set(Number(payment.accounting_usdt_rate));
      this.reference.set(payment.voucher_reference ?? '');
      this.notes.set('');
    } else if (row.source === 'disbursement' && row.disbursementId) {
      const disbursement = this.disbursements().find(
        (item) => item.disbursement_id === row.disbursementId
      );
      if (!disbursement) {
        this.errorMessage.set('La salida ya no está disponible.');
        return;
      }
      this.editingDisbursement.set(disbursement);
      this.amount.set(Number(disbursement.requested_amount_dest));
      this.rate.set(Number(disbursement.commercial_rate));
    } else if (row.source === 'execution' && row.executionId) {
      const execution = this.executions().find((item) => item.id === row.executionId);
      if (!execution) {
        this.errorMessage.set('La ejecución ya no está disponible.');
        return;
      }
      this.editingExecution.set(execution);
      this.amount.set(Number(execution.debited_amount));
      this.deliveredAmount.set(Number(execution.delivered_amount));
      this.ownerAccountId.set(execution.paid_from_owner_account_id ?? '');
      this.feeAmount.set(Number(execution.fee_amount));
      this.reference.set(execution.bank_or_blockchain_ref ?? '');
    } else {
      this.errorMessage.set('No se pudo identificar el registro que deseas corregir.');
      return;
    }
    this.editingMovement.set(row);
  }

  openCorrectionForEntry(entry: CashLedgerEntry): void {
    this.errorMessage.set('');
    const row = this.movementRows().find(
      (item) =>
        item.ledgerEntryId === entry.id ||
        (entry.payment_id && item.paymentId === entry.payment_id) ||
        (entry.execution_id && item.executionId === entry.execution_id)
    );
    if (!row) {
      this.errorMessage.set('No se encontró el movimiento en el espacio de correcciones.');
      return;
    }
    void this.openCorrection(row);
  }

  closeCorrection(): void {
    if (this.saving()) return;
    this.editingMovement.set(null);
    this.formError.set('');
  }

  editingMovementSource(): FinancialMovementRow['source'] | null {
    return this.editingMovement()?.source ?? null;
  }

  async saveCorrection(): Promise<void> {
    const row = this.editingMovement();
    const reason = this.reason().trim();
    if (!row || !reason) {
      this.formError.set('El motivo de corrección es obligatorio.');
      return;
    }
    const amount = Number(this.amount());
    if (!Number.isFinite(amount) || amount <= 0) {
      this.formError.set('El monto debe ser mayor que cero.');
      return;
    }

    this.saving.set(true);
    this.formError.set('');
    try {
      let success = false;
      if (this.editingLedger()) {
        const entry = this.editingLedger()!;
        const dto: CorrectCashLedgerEntryIntegralDto = {
          p_entry_id: entry.id,
          p_new_amount: amount,
          p_new_category: this.category(),
          p_new_owner_account_id: this.ownerAccountId() || null,
          p_new_employee_name: this.employeeName().trim() || null,
          p_new_frozen_usdt_rate: this.rate(),
          p_new_notes: this.notes().trim() || null,
          p_reason: reason,
        };
        const result = await this.supabase.correctCashLedgerEntryIntegral(dto);
        if (result.error || !result.data) throw result.error ?? new Error('No se confirmó la corrección.');
        success = true;
      } else if (this.editingPayment()) {
        const payment = this.editingPayment()!;
        const rate = Number(this.rate());
        if (!Number.isFinite(rate) || rate <= 0) throw new Error('La tasa debe ser mayor que cero.');
        const result = await this.supabase.correctOperationPaymentIntegral({
          p_payment_id: payment.payment_id,
          p_new_amount_received: amount,
          p_new_owner_account_id: this.ownerAccountId() || null,
          p_new_accounting_usdt_rate: rate,
          p_new_voucher_reference: this.reference().trim() || null,
          p_new_notes: this.notes().trim() || null,
          p_reason: reason,
        });
        if (result.error || !result.data) throw result.error ?? new Error('No se confirmó la corrección.');
        success = true;
      } else if (this.editingDisbursement()) {
        const disbursement = this.editingDisbursement()!;
        const rate = Number(this.rate());
        if (!Number.isFinite(rate) || rate < 0) throw new Error('La tasa no puede ser negativa.');
        const result = await this.supabase.correctOperationDisbursementIntegral({
          p_disbursement_id: disbursement.disbursement_id,
          p_new_requested_amount_dest: amount,
          p_new_commercial_rate: rate,
          p_reason: reason,
        });
        if (result.error || !result.data) throw result.error ?? new Error('No se confirmó la corrección.');
        success = true;
      } else if (this.editingExecution()) {
        const execution = this.editingExecution()!;
        const delivered = Number(this.deliveredAmount());
        const fee = Number(this.feeAmount());
        if (!Number.isFinite(delivered) || delivered <= 0 || !Number.isFinite(fee) || fee < 0) {
          throw new Error('Verifica el monto entregado y la comisión.');
        }
        const result = await this.supabase.correctDisbursementExecutionIntegral({
          p_execution_id: execution.id,
          p_new_paid_from_owner_account_id: this.ownerAccountId() || null,
          p_new_debited_amount: amount,
          p_new_delivered_amount: delivered,
          p_new_fee_amount: fee,
          p_new_bank_ref: this.reference().trim() || null,
          p_reason: reason,
        });
        if (result.error || !result.data) throw result.error ?? new Error('No se confirmó la corrección.');
        success = true;
      }
      if (!success) throw new Error('No se pudo determinar el tipo de movimiento.');
      this.editingMovement.set(null);
      this.successMessage.set('Corrección aplicada y registrada en auditoría.');
      await this.loadData();
      this.changed.emit();
    } catch (error: unknown) {
      this.formError.set(error instanceof Error ? error.message : 'No se pudo corregir el movimiento.');
    } finally {
      this.saving.set(false);
    }
  }

  async reverseMovement(): Promise<void> {
    const entry = this.editingLedger();
    const reason = this.reason().trim();
    if (!entry) return;
    if (!reason) {
      this.formError.set('El motivo de reversión es obligatorio.');
      return;
    }
    if (!window.confirm('¿Reversar este movimiento? Se conservará el historial y se registrará un contra-asiento.')) {
      return;
    }
    this.saving.set(true);
    this.formError.set('');
    try {
      const result = await this.supabase.reverseCashLedgerEntryIntegral({
        p_entry_id: entry.id,
        p_reason: reason,
      });
      if (result.error || !result.data) throw result.error ?? new Error('No se confirmó la reversión.');
      this.editingMovement.set(null);
      this.successMessage.set('Movimiento reversado y auditado.');
      await this.loadData();
      this.changed.emit();
    } catch (error: unknown) {
      this.formError.set(error instanceof Error ? error.message : 'No se pudo reversar el movimiento.');
    } finally {
      this.saving.set(false);
    }
  }

  openOpeningBalance(account: OwnerAccount): void {
    this.formError.set('');
    this.openingBalance.set(Number(account.opening_balance));
    this.openingReason.set('');
    this.editingOpeningAccount.set(account);
  }

  async saveOpeningBalance(): Promise<void> {
    const account = this.editingOpeningAccount();
    const value = Number(this.openingBalance());
    const reason = this.openingReason().trim();
    if (!account || !Number.isFinite(value) || !reason) {
      this.formError.set('Ingresa un balance válido y el motivo obligatorio.');
      return;
    }
    this.saving.set(true);
    this.formError.set('');
    try {
      const result = await this.supabase.correctOwnerAccountOpeningBalance({
        p_owner_account_id: account.id,
        p_new_opening_balance: value,
        p_reason: reason,
      });
      if (result.error || !result.data) throw result.error ?? new Error('No se confirmó la corrección.');
      this.editingOpeningAccount.set(null);
      this.successMessage.set('Balance de apertura corregido y auditado.');
      await this.loadData();
      this.changed.emit();
    } catch (error: unknown) {
      this.formError.set(error instanceof Error ? error.message : 'No se pudo corregir el balance.');
    } finally {
      this.saving.set(false);
    }
  }
}
