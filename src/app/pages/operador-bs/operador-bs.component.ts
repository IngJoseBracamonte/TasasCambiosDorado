import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  CashLedgerEntry,
  BsOutflowCategory,
  getCashCategoryLabel,
  getCurrentCutoffPeriod,
  getOrderStatusLabel,
  getTodayIsoDate,
  OwnerAccount,
  RemittanceOrder,
  roundToDecimals,
} from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

interface VesOrderQueueItem {
  order: RemittanceOrder;
  paidAmount: number;
  remainingAmount: number;
  payoutsCount: number;
}

@Component({
  selector: 'app-operador-bs',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Bandeja Operador Bs (VES)</h1>
          <p class="text-sm text-slate-500">
            Cola de órdenes destino VES con pagos parciales o totales. Cada abono actualiza automáticamente el estado (Pendiente → Parcial → Completada).
          </p>
        </div>

        <button
          type="button"
          (click)="loadQueue()"
          [disabled]="loading()"
          class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
        >
          {{ loading() ? 'Actualizando...' : 'Actualizar Cola' }}
        </button>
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

      <div class="grid grid-cols-1 lg:grid-cols-3 gap-6">
        <!-- Cola de órdenes VES -->
        <div class="lg:col-span-2 bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
          <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
            <h2 class="font-semibold text-slate-800">Órdenes Pendientes / Parciales (VES)</h2>
            <span class="text-xs font-medium px-2.5 py-1 rounded-full bg-amber-100 text-amber-800">
              {{ activeQueue().length }} en cola
            </span>
          </div>

          @if (loading()) {
            <div class="p-8 text-center text-slate-500 text-sm">Cargando cola VES...</div>
          } @else if (activeQueue().length === 0) {
            <div class="p-8 text-center text-slate-500 text-sm">
              No hay órdenes VES pendientes o parciales por pagar.
            </div>
          } @else {
            <div class="divide-y divide-slate-200">
              @for (item of activeQueue(); track item.order.id) {
                <div
                  class="p-4 hover:bg-slate-50 transition cursor-pointer"
                  [ngClass]="{
                    'bg-amber-50/70 ring-1 ring-inset ring-amber-300':
                      selectedOrderId() === item.order.id
                  }"
                  (click)="selectOrder(item)"
                >
                  <div class="flex flex-wrap items-start justify-between gap-3">
                    <div>
                      <div class="flex items-center gap-2">
                        <span class="font-semibold text-slate-800">
                          {{ item.order.origin_account }} → VES
                        </span>
                        <span
                          class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold"
                          [ngClass]="{
                            'bg-amber-100 text-amber-800': item.order.status === 'PENDING',
                            'bg-blue-100 text-blue-800': item.order.status === 'PARTIAL'
                          }"
                        >
                          {{ getOrderStatusLabel(item.order.status) }}
                        </span>
                        <span class="text-xs text-slate-400 font-mono">
                          #{{ item.order.id.slice(0, 8) }}
                        </span>
                      </div>
                      <p class="text-xs text-slate-500 mt-1">
                        Fecha: {{ item.order.operation_date }} · Corte: {{ item.order.cutoff_period }}
                        @if (item.order.notes) {
                          · {{ item.order.notes }}
                        }
                      </p>
                    </div>

                    <div class="text-right font-mono text-xs sm:text-sm space-y-0.5">
                      <div class="text-slate-600">
                        Solicitado:
                        <strong class="text-slate-900">
                          {{ item.order.amount_to_deliver_dest | number: '1.2-4' }} VES
                        </strong>
                      </div>
                      <div class="text-emerald-700">
                        Pagado ({{ item.payoutsCount }}):
                        <strong>{{ item.paidAmount | number: '1.2-4' }} VES</strong>
                      </div>
                      <div class="text-amber-700 font-semibold">
                        Restante: {{ item.remainingAmount | number: '1.2-4' }} VES
                      </div>
                    </div>
                  </div>
                </div>
              }
            </div>
          }
        </div>

        <!-- Formulario de Pago 1:N -->
        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-4 h-fit">
          <h2 class="text-lg font-semibold text-slate-800">Registrar Pago en VES</h2>

          @if (selectedQueueItem(); as selected) {
            <div class="p-3 rounded-lg bg-slate-50 border border-slate-200 text-xs space-y-1">
              <div class="font-semibold text-slate-800">
                Orden #{{ selected.order.id.slice(0, 8) }} ({{ selected.order.origin_account }} → VES)
              </div>
              <div class="flex justify-between text-slate-600">
                <span>Solicitado:</span>
                <span class="font-mono">{{ selected.order.amount_to_deliver_dest | number: '1.2-4' }} VES</span>
              </div>
              <div class="flex justify-between text-emerald-700">
                <span>Pagado acumulado:</span>
                <span class="font-mono">{{ selected.paidAmount | number: '1.2-4' }} VES</span>
              </div>
              <div class="flex justify-between text-amber-800 font-semibold">
                <span>Saldo restante:</span>
                <span class="font-mono">{{ selected.remainingAmount | number: '1.2-4' }} VES</span>
              </div>
            </div>

            <form (ngSubmit)="submitPayout()" class="space-y-4">
              <div>
                <label for="bs-owner-account" class="block text-sm font-medium text-slate-700 mb-1">
                  Cuenta de Salida (VES)
                </label>
                <select
                  id="bs-owner-account"
                  [ngModel]="payoutOwnerAccountId()"
                  (ngModelChange)="payoutOwnerAccountId.set($event)"
                  name="payoutOwnerAccountId"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="">Sin Dueño (Fondos Jefe / Externo)</option>
                  @for (oa of vesOwnerAccounts(); track oa.id) {
                    <option [value]="oa.id">
                      {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                    </option>
                  }
                </select>
              </div>

              <div>
                <label for="bs-amount" class="block text-sm font-medium text-slate-700 mb-1">
                  Monto Pagado en este Abono (VES)
                </label>
                <input
                  id="bs-amount"
                  type="number"
                  step="0.0001"
                  min="0.0001"
                  [ngModel]="payoutAmount()"
                  (ngModelChange)="payoutAmount.set(+$event)"
                  name="payoutAmount"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="grid grid-cols-2 gap-3">
                <div>
                  <label for="bs-date" class="block text-xs font-medium text-slate-700 mb-1">
                    Fecha Pago
                  </label>
                  <input
                    id="bs-date"
                    type="date"
                    [ngModel]="operationDate()"
                    (ngModelChange)="operationDate.set($event)"
                    name="operationDate"
                    required
                    class="w-full rounded-lg border border-slate-300 px-2.5 py-2 text-xs"
                  />
                </div>
                <div>
                  <label for="bs-cutoff" class="block text-xs font-medium text-slate-700 mb-1">
                    Corte
                  </label>
                  <input
                    id="bs-cutoff"
                    type="date"
                    [ngModel]="cutoffPeriod()"
                    (ngModelChange)="cutoffPeriod.set($event)"
                    name="cutoffPeriod"
                    required
                    class="w-full rounded-lg border border-slate-300 px-2.5 py-2 text-xs"
                  />
                </div>
              </div>

              <div>
                <label for="bs-notes" class="block text-sm font-medium text-slate-700 mb-1">
                  Referencia Bancaria / Pago Móvil
                </label>
                <input
                  id="bs-notes"
                  type="text"
                  [ngModel]="payoutNotes()"
                  (ngModelChange)="payoutNotes.set($event)"
                  name="payoutNotes"
                  placeholder="Ej. Pago Móvil Banesco Ref 987654"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="pt-2 border-t border-slate-200 space-y-3">
                <div>
                  <label for="bs-fee" class="block text-sm font-medium text-slate-700 mb-1">
                    Gasto Bancario Exacto en VES (Opcional)
                  </label>
                  <input
                    id="bs-fee"
                    type="number"
                    step="0.0001"
                    min="0"
                    [ngModel]="bankFeeAmount()"
                    (ngModelChange)="bankFeeAmount.set(+$event)"
                    name="bankFeeAmount"
                    placeholder="0.00"
                    class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                  />
                  <p class="text-[11px] text-slate-500 mt-1">
                    Ingresa únicamente el monto exacto cobrado por el banco. El sistema nunca autocalcula porcentajes.
                  </p>
                </div>

                @if (bankFeeAmount() > 0) {
                  <div>
                    <label for="bs-fee-notes" class="block text-xs font-medium text-slate-700 mb-1">
                      Detalle del Gasto Bancario
                    </label>
                    <input
                      id="bs-fee-notes"
                      type="text"
                      [ngModel]="bankFeeNotes()"
                      (ngModelChange)="bankFeeNotes.set($event)"
                      name="bankFeeNotes"
                      placeholder="Ej. Comisión interbancaria VES"
                      class="w-full rounded-lg border border-slate-300 px-3 py-2 text-xs"
                    />
                  </div>
                }
              </div>

              <button
                type="submit"
                [disabled]="saving()"
                class="w-full bg-amber-600 hover:bg-amber-700 text-white font-semibold py-2.5 rounded-lg text-sm transition disabled:opacity-50"
              >
                {{ saving() ? 'Registrando pago...' : 'Confirmar Pago VES' }}
              </button>
            </form>
          } @else {
            <div class="p-6 rounded-lg bg-slate-50 border border-dashed border-slate-300 text-center text-sm text-slate-500">
              Selecciona una orden de la cola izquierda para registrar un pago total o parcial en VES.
            </div>
          }
        </div>
      </div>

      <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-4">
        <div>
          <h2 class="text-lg font-semibold text-slate-800">Registrar Salida en Bs</h2>
          <p class="text-sm text-slate-500">
            Registra gastos, préstamos o pagos solicitados sin alterar el flujo de pagos de órdenes.
          </p>
        </div>

        <form (ngSubmit)="submitOutflow()" class="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div>
            <label for="outflow-category" class="block text-sm font-medium text-slate-700 mb-1">
              Categoría
            </label>
            <select
              id="outflow-category"
              [ngModel]="outflowCategory()"
              (ngModelChange)="outflowCategory.set($event)"
              name="outflowCategory"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              @for (category of outflowCategories; track category) {
                <option [value]="category">{{ getCashCategoryLabel(category) }}</option>
              }
            </select>
          </div>

          <div>
            <label for="outflow-amount" class="block text-sm font-medium text-slate-700 mb-1">
              Monto de salida (VES)
            </label>
            <input
              id="outflow-amount"
              type="number"
              step="0.0001"
              min="0.0001"
              [ngModel]="outflowAmount()"
              (ngModelChange)="outflowAmount.set(+$event)"
              name="outflowAmount"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="outflow-owner" class="block text-sm font-medium text-slate-700 mb-1">
              Cuenta VES
            </label>
            <select
              id="outflow-owner"
              [ngModel]="outflowOwnerAccountId()"
              (ngModelChange)="outflowOwnerAccountId.set($event)"
              name="outflowOwnerAccountId"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              <option value="">Sin Dueño (Fondos Jefe / Externo)</option>
              @for (oa of vesOwnerAccounts(); track oa.id) {
                <option [value]="oa.id">
                  {{ oa.account_name }} — {{ oa.owner_name }} (VES)
                </option>
              }
            </select>
          </div>

          <div>
            <label for="outflow-date" class="block text-sm font-medium text-slate-700 mb-1">
              Fecha de operación
            </label>
            <input
              id="outflow-date"
              type="date"
              [ngModel]="outflowDate()"
              (ngModelChange)="outflowDate.set($event)"
              name="outflowDate"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="outflow-cutoff" class="block text-sm font-medium text-slate-700 mb-1">
              Corte
            </label>
            <input
              id="outflow-cutoff"
              type="date"
              [ngModel]="outflowCutoff()"
              (ngModelChange)="outflowCutoff.set($event)"
              name="outflowCutoff"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="outflow-notes" class="block text-sm font-medium text-slate-700 mb-1">
              Nota / concepto obligatorio
            </label>
            <input
              id="outflow-notes"
              type="text"
              [ngModel]="outflowNotes()"
              (ngModelChange)="outflowNotes.set($event)"
              name="outflowNotes"
              required
              placeholder="Describe el motivo exacto de la salida"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          @if (outflowCategory() === 'PRESTAMO' || outflowCategory() === 'PAGO_SOLICITADO') {
            <div class="md:col-span-3 p-3 rounded-lg bg-sky-50 border border-sky-200 text-sky-900 text-sm">
              Esta categoría registra una salida de caja y no se contabiliza como gasto que reduzca la utilidad comercial.
            </div>
          }

          <div class="md:col-span-3 flex justify-end">
            <button
              type="submit"
              [disabled]="saving() || loading()"
              class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm disabled:opacity-50"
            >
              {{ saving() ? 'Registrando salida...' : 'Registrar Salida Bs' }}
            </button>
          </div>
        </form>
      </div>
    </div>
  `,
})
export class OperadorBsComponent implements OnInit {
  private supabase = inject(SupabaseService);

  readonly getOrderStatusLabel = getOrderStatusLabel;
  readonly getCashCategoryLabel = getCashCategoryLabel;
  readonly outflowCategories: readonly BsOutflowCategory[] = [
    'RECARGA_SALDO',
    'DELIVERY',
    'PAGO_SUELDO_BS',
    'DIFERENCIA_AVANCE',
    'PRESTAMO',
    'PAGO_SOLICITADO',
  ];

  readonly orders = signal<RemittanceOrder[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly vesPayouts = signal<CashLedgerEntry[]>([]);
  readonly selectedOrderId = signal<string | null>(null);

  readonly payoutOwnerAccountId = signal<string>('');
  readonly payoutAmount = signal<number>(0);
  readonly operationDate = signal(getTodayIsoDate());
  readonly cutoffPeriod = signal(getCurrentCutoffPeriod());
  readonly payoutNotes = signal('');
  readonly bankFeeAmount = signal<number>(0);
  readonly bankFeeNotes = signal('');
  readonly outflowCategory = signal<BsOutflowCategory>('RECARGA_SALDO');
  readonly outflowAmount = signal<number>(0);
  readonly outflowOwnerAccountId = signal('');
  readonly outflowDate = signal(getTodayIsoDate());
  readonly outflowCutoff = signal(getCurrentCutoffPeriod());
  readonly outflowNotes = signal('');

  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  readonly vesOwnerAccounts = computed(() =>
    this.ownerAccounts().filter((oa) => oa.is_active && oa.account_code === 'VES')
  );

  readonly activeQueue = computed<VesOrderQueueItem[]>(() => {
    const payoutsByOrder = new Map<string, { sum: number; count: number }>();

    for (const entry of this.vesPayouts()) {
      if (entry.order_id && entry.entry_type === 'EGRESO' && entry.category === 'PAGO_VES') {
        const current = payoutsByOrder.get(entry.order_id) ?? { sum: 0, count: 0 };
        current.sum = roundToDecimals(current.sum + Number(entry.amount), 4);
        current.count += 1;
        payoutsByOrder.set(entry.order_id, current);
      }
    }

    return this.orders().map((order) => {
      const paidInfo = payoutsByOrder.get(order.id) ?? { sum: 0, count: 0 };
      const remaining = roundToDecimals(
        Math.max(0, Number(order.amount_to_deliver_dest) - paidInfo.sum),
        4
      );
      return {
        order,
        paidAmount: paidInfo.sum,
        remainingAmount: remaining,
        payoutsCount: paidInfo.count,
      };
    });
  });

  readonly selectedQueueItem = computed(() => {
    const id = this.selectedOrderId();
    if (!id) {
      return null;
    }
    return this.activeQueue().find((item) => item.order.id === id) ?? null;
  });

  async ngOnInit(): Promise<void> {
    await this.loadQueue();
  }

  selectOrder(item: VesOrderQueueItem): void {
    this.selectedOrderId.set(item.order.id);
    this.payoutAmount.set(item.remainingAmount > 0 ? item.remainingAmount : item.order.amount_to_deliver_dest);
    this.cutoffPeriod.set(item.order.cutoff_period);
    this.bankFeeAmount.set(0);
    this.bankFeeNotes.set('');
    this.payoutNotes.set('');
    this.errorMessage.set('');
    this.successMessage.set('');
  }

  async loadQueue(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const [ordersRes, ownerAccountsRes] = await Promise.all([
      this.supabase.getOrders({
        destinationAccount: 'VES',
        statuses: ['PENDING', 'PARTIAL'],
        limit: 100,
      }),
      this.supabase.getOwnerAccounts(),
    ]);

    if (ordersRes.error) {
      this.loading.set(false);
      this.errorMessage.set(`Error cargando cola VES: ${ordersRes.error.message}`);
      return;
    }

    this.ownerAccounts.set(ownerAccountsRes.data ?? []);
    const activeOrders = ordersRes.data ?? [];
    this.orders.set(activeOrders);

    if (activeOrders.length > 0) {
      const payoutsRes = await this.supabase.getCashLedger({
        accountCode: 'VES',
        orderIds: activeOrders.map((o) => o.id),
        categories: ['PAGO_VES'],
        limit: 300,
      });

      if (payoutsRes.error) {
        this.loading.set(false);
        this.errorMessage.set(`Error cargando pagos VES: ${payoutsRes.error.message}`);
        return;
      }

      this.vesPayouts.set(payoutsRes.data ?? []);
    } else {
      this.vesPayouts.set([]);
    }

    this.loading.set(false);

    const stillExists = activeOrders.some((o) => o.id === this.selectedOrderId());
    if (!stillExists) {
      this.selectedOrderId.set(null);
    }
  }

  async submitOutflow(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');
    const notes = this.outflowNotes().trim();

    if (!Number.isFinite(this.outflowAmount()) || this.outflowAmount() <= 0) {
      this.errorMessage.set('El monto de la salida debe ser mayor que cero.');
      return;
    }
    if (!notes) {
      this.errorMessage.set('La nota o concepto de la salida es obligatorio.');
      return;
    }

    this.saving.set(true);
    const { data, error } = await this.supabase.registerBsOutflow({
      p_operation_date: this.outflowDate(),
      p_cutoff_period: this.outflowCutoff(),
      p_category: this.outflowCategory(),
      p_amount: this.outflowAmount(),
      p_owner_account_id: this.outflowOwnerAccountId() || null,
      p_notes: notes,
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(
        error?.message ?? 'No se pudo registrar la salida con register_bs_outflow.'
      );
      return;
    }

    this.successMessage.set(
      `${getCashCategoryLabel(this.outflowCategory())} de ${this.outflowAmount()} VES registrada (ID ${data.entry_id.slice(0, 8)}).`
    );
    this.outflowAmount.set(0);
    this.outflowOwnerAccountId.set('');
    this.outflowNotes.set('');
  }

  async submitPayout(): Promise<void> {
    const selected = this.selectedQueueItem();
    if (!selected) {
      this.errorMessage.set('Selecciona una orden VES antes de registrar un pago.');
      return;
    }

    if (this.payoutAmount() <= 0) {
      this.errorMessage.set('El monto del pago debe ser mayor que cero.');
      return;
    }

    if (this.bankFeeAmount() < 0) {
      this.errorMessage.set('El gasto bancario no puede ser negativo.');
      return;
    }

    this.saving.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');

    const { data, error } = await this.supabase.registerOrderPayout({
      p_order_id: selected.order.id,
      p_payout_amount: this.payoutAmount(),
      p_operation_date: this.operationDate(),
      p_cutoff_period: this.cutoffPeriod(),
      p_bank_fee_amount: this.bankFeeAmount() || 0,
      p_bank_fee_account: this.bankFeeAmount() > 0 ? 'VES' : null,
      p_notes: this.payoutNotes().trim() || null,
      p_bank_fee_notes: this.bankFeeAmount() > 0 ? this.bankFeeNotes().trim() || null : null,
      p_owner_account_id: this.payoutOwnerAccountId() || null,
    });

    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar el pago VES.');
      return;
    }

    this.successMessage.set(
      `Pago registrado. Estado actual de orden #${selected.order.id.slice(0, 8)}: ${getOrderStatusLabel(data.new_order_status)} (Total pagado: ${data.total_paid_dest} VES).`
    );

    this.payoutNotes.set('');
    this.bankFeeAmount.set(0);
    this.bankFeeNotes.set('');
    await this.loadQueue();
  }
}
