import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  BinanceAccount,
  BotQuoteMode,
  calculatePreviewDeliveryAmount,
  formatShortDateTime,
  getBotQuoteModeLabel,
  getCurrentCutoffPeriod,
  getOrderStatusLabel,
  getTodayIsoDate,
  isOwnerAccountCompatible,
  OwnerAccount,
  RemittanceOrder,
} from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-atencion',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Bandeja Atención al Cliente</h1>
          <p class="text-sm text-slate-500">
            Registra la orden cotizada por el bot de Telegram. Al guardar, se genera automáticamente el INGRESO en Caja.
          </p>
        </div>

        <button
          type="button"
          (click)="loadData()"
          [disabled]="loading()"
          class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
        >
          {{ loading() ? 'Cargando...' : 'Actualizar' }}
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

      <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-5">
        <h2 class="text-lg font-semibold text-slate-800">Nueva Orden de Remesa</h2>

        <form (ngSubmit)="submitOrder()" class="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div>
            <label for="att-date" class="block text-sm font-medium text-slate-700 mb-1">
              Fecha del Comprobante
            </label>
            <input
              id="att-date"
              type="date"
              [ngModel]="operationDate()"
              (ngModelChange)="operationDate.set($event)"
              name="operationDate"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="att-process-date" class="block text-sm font-medium text-slate-700 mb-1">
              Fecha de Proceso
            </label>
            <input
              id="att-process-date"
              type="date"
              [value]="todayProcessDate"
              readonly
              class="w-full rounded-lg border border-slate-200 bg-slate-100 text-slate-600 px-3 py-2 text-sm cursor-not-allowed"
            />
          </div>

          <div>
            <label for="att-mode" class="block text-sm font-medium text-slate-700 mb-1">
              Modo Cotización Bot
            </label>
            <select
              id="att-mode"
              [ngModel]="botQuoteMode()"
              (ngModelChange)="botQuoteMode.set($event)"
              name="botQuoteMode"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              <option value="RATE">Tasa directa del bot</option>
              <option value="FIXED_FEE">Comisión fija</option>
              <option value="PERCENTAGE">Porcentaje</option>
            </select>
          </div>

          <div>
            <label for="att-owner-account" class="block text-sm font-medium text-slate-700 mb-1">
              Cuenta de Entrada (Dueño)
            </label>
            <select
              id="att-owner-account"
              [ngModel]="originOwnerAccountId()"
              (ngModelChange)="onOriginOwnerAccountChange($event)"
              name="originOwnerAccountId"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              <option value="">Sin Dueño (Directo Jefe / Externo)</option>
              @for (oa of visibleOriginOwnerAccounts(); track oa.id) {
                <option [value]="oa.id">
                  {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
                </option>
              }
            </select>
          </div>

          <div>
            <label for="att-origin" class="block text-sm font-medium text-slate-700 mb-1">
              Moneda Origen (Recibida)
            </label>
            <select
              id="att-origin"
              [ngModel]="originAccount()"
              (ngModelChange)="onOriginAccountChange($event)"
              name="originAccount"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              @for (acc of accounts(); track acc.code) {
                <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
              }
            </select>
          </div>

          <div>
            <label for="att-dest" class="block text-sm font-medium text-slate-700 mb-1">
              Moneda Destino (A Entregar)
            </label>
            <select
              id="att-dest"
              [ngModel]="destinationAccount()"
              (ngModelChange)="destinationAccount.set($event)"
              name="destinationAccount"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              @for (acc of accounts(); track acc.code) {
                <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
              }
            </select>
          </div>

          <div>
            <label for="att-quote-val" class="block text-sm font-medium text-slate-700 mb-1">
              {{ botQuoteValueLabel() }}
            </label>
            <input
              id="att-quote-val"
              type="number"
              step="0.0001"
              min="0"
              [ngModel]="botQuoteValue()"
              (ngModelChange)="botQuoteValue.set(+$event)"
              name="botQuoteValue"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="att-received" class="block text-sm font-medium text-slate-700 mb-1">
              Monto Recibido ({{ originAccount() }})
            </label>
            <input
              id="att-received"
              type="number"
              step="0.0001"
              min="0.0001"
              [ngModel]="amountReceivedOrigin()"
              (ngModelChange)="amountReceivedOrigin.set(+$event)"
              name="amountReceivedOrigin"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="att-deliver" class="block text-sm font-medium text-slate-700 mb-1">
              Monto a Enviar ({{ destinationAccount() }})
            </label>
            <div class="flex gap-2">
              <input
                id="att-deliver"
                type="number"
                step="0.0001"
                min="0.0001"
                [ngModel]="amountToDeliverDest()"
                (ngModelChange)="amountToDeliverDest.set(+$event)"
                name="amountToDeliverDest"
                required
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
              />
              @if (previewDeliveryAmount() !== null) {
                <button
                  type="button"
                  (click)="applyPreviewAmount()"
                  class="shrink-0 px-3 py-2 rounded-lg bg-amber-100 hover:bg-amber-200 text-amber-900 text-xs font-semibold transition"
                >
                  Usar sugerido
                </button>
              }
            </div>
          </div>

          <div>
            <label for="att-notes" class="block text-sm font-medium text-slate-700 mb-1">
              Referencia / Nota del Cliente
            </label>
            <input
              id="att-notes"
              type="text"
              [ngModel]="notes()"
              (ngModelChange)="notes.set($event)"
              name="notes"
              placeholder="Ej. Cliente Juan - Pago Móvil Banesco"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div class="md:col-span-3 flex flex-wrap items-center justify-end gap-4 pt-2">
            @if (previewDeliveryAmount(); as preview) {
              <div class="p-3 rounded-lg bg-amber-50 border border-amber-200 text-amber-900 text-xs sm:text-sm flex-1">
                <span class="font-semibold">
                  Vista previa referencial ({{ operationRuleLabel() }}):
                  {{ preview | number: '1.2-2' }} {{ destinationAccount() }}
                </span>
              </div>
            }

            <button
              type="submit"
              [disabled]="saving()"
              class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
            >
              {{ saving() ? 'Registrando...' : 'Registrar Orden' }}
            </button>
          </div>
        </form>
      </div>

      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
          <h2 class="font-semibold text-slate-800">Órdenes Recientes</h2>
          <span class="text-xs text-slate-500">{{ orders().length }} registradas</span>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando órdenes...</div>
        } @else if (orders().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            Aún no hay órdenes registradas. Crea la primera usando el formulario superior.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">Comprobante</th>
                  <th class="px-4 py-3">Proceso</th>
                  <th class="px-4 py-3">Ingresado el</th>
                  <th class="px-4 py-3">Par</th>
                  <th class="px-4 py-3">Modo Bot</th>
                  <th class="px-4 py-3 text-right">Recibido</th>
                  <th class="px-4 py-3 text-right">A Entregar</th>
                  <th class="px-4 py-3">Estado</th>
                  <th class="px-4 py-3">Nota</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (order of orders(); track order.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 whitespace-nowrap text-slate-600">{{ order.voucher_date || order.operation_date }}</td>
                    <td class="px-4 py-3 whitespace-nowrap text-slate-600">{{ order.processed_date || order.operation_date }}</td>
                    <td class="px-4 py-3 whitespace-nowrap text-slate-500 text-xs">{{ formatShortDate(order.entered_at || order.created_at) }}</td>
                    <td class="px-4 py-3 font-semibold text-slate-800 whitespace-nowrap">
                      {{ order.origin_account }} → {{ order.destination_account }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-600">
                      {{ getBotQuoteModeLabel(order.bot_quote_mode) }} ({{ order.bot_quote_value | number: '1.2-4' }})
                    </td>
                    <td class="px-4 py-3 text-right font-mono">
                      {{ order.amount_received_origin | number: '1.2-2' }} {{ order.origin_account }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800">
                      {{ order.amount_to_deliver_dest | number: '1.2-2' }} {{ order.destination_account }}
                    </td>
                    <td class="px-4 py-3">
                      <span
                        class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold"
                        [ngClass]="{
                          'bg-amber-100 text-amber-800': order.status === 'PENDING',
                          'bg-blue-100 text-blue-800': order.status === 'PARTIAL',
                          'bg-emerald-100 text-emerald-800': order.status === 'COMPLETED',
                          'bg-red-100 text-red-800': order.status === 'CANCELLED'
                        }"
                      >
                        {{ getOrderStatusLabel(order.status) }}
                      </span>
                    </td>
                    <td class="px-4 py-3 text-slate-500 text-xs max-w-xs truncate">
                      {{ order.notes || '—' }}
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
export class AtencionComponent implements OnInit {
  private supabase = inject(SupabaseService);

  readonly getBotQuoteModeLabel = getBotQuoteModeLabel;
  readonly getOrderStatusLabel = getOrderStatusLabel;
  readonly formatShortDate = formatShortDateTime;
  readonly todayProcessDate = getTodayIsoDate();

  readonly accounts = signal<BinanceAccount[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly orders = signal<RemittanceOrder[]>([]);
  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  readonly operationDate = signal(getTodayIsoDate());
  readonly cutoffPeriod = signal(getCurrentCutoffPeriod());
  readonly originOwnerAccountId = signal('');
  readonly originCurrencyFilterActive = signal(false);
  readonly originAccount = signal('COP');
  readonly destinationAccount = signal('VES');
  readonly botQuoteMode = signal<BotQuoteMode>('RATE');
  readonly botQuoteValue = signal<number>(0);
  readonly amountReceivedOrigin = signal<number>(0);
  readonly amountToDeliverDest = signal<number>(0);
  readonly notes = signal('');

  readonly activeOwnerAccounts = computed(() =>
    this.ownerAccounts().filter((oa) => oa.is_active)
  );

  readonly visibleOriginOwnerAccounts = computed(() => {
    const active = this.activeOwnerAccounts();
    if (!this.originCurrencyFilterActive()) {
      return active;
    }
    const origin = this.originAccount();
    return active.filter((oa) => isOwnerAccountCompatible(oa.account_code, origin));
  });

  readonly selectedOriginAccount = computed(() =>
    this.accounts().find((acc) => acc.code === this.originAccount())
  );

  readonly previewDeliveryAmount = computed(() => {
    const origin = this.selectedOriginAccount();
    const vesOperation = origin?.ves_operation ?? 'MULTIPLY';
    return calculatePreviewDeliveryAmount(
      this.amountReceivedOrigin(),
      this.botQuoteMode(),
      this.botQuoteValue(),
      vesOperation,
      this.destinationAccount()
    );
  });

  readonly operationRuleLabel = computed(() => {
    const origin = this.selectedOriginAccount();
    if (this.destinationAccount() === 'VES' && origin?.ves_operation === 'DIVIDE') {
      return `${this.originAccount()} ÷ tasa`;
    }
    return `${this.originAccount()} × tasa`;
  });

  readonly botQuoteValueLabel = computed(() => {
    switch (this.botQuoteMode()) {
      case 'RATE':
        return 'Tasa del Bot';
      case 'FIXED_FEE':
        return 'Comisión Fija del Bot';
      case 'PERCENTAGE':
        return 'Porcentaje del Bot (%)';
    }
  });

  async ngOnInit(): Promise<void> {
    await this.loadData();
  }

  applyPreviewAmount(): void {
    const preview = this.previewDeliveryAmount();
    if (preview !== null) {
      this.amountToDeliverDest.set(preview);
    }
  }

  onOriginOwnerAccountChange(ownerAccountId: string): void {
    this.originOwnerAccountId.set(ownerAccountId);
    if (!ownerAccountId) {
      this.originCurrencyFilterActive.set(false);
      return;
    }

    const selected = this.activeOwnerAccounts().find((oa) => oa.id === ownerAccountId);
    if (!selected) {
      return;
    }

    if (selected.account_code === 'USD') {
      if (!this.originAccount().startsWith('USD')) {
        const firstUsd = this.accounts().find((acc) => acc.code.startsWith('USD'));
        if (firstUsd) {
          this.originAccount.set(firstUsd.code);
        }
      }
      return;
    }

    if (this.accounts().some((acc) => acc.code === selected.account_code)) {
      this.originAccount.set(selected.account_code);
    }
  }

  onOriginAccountChange(accountCode: string): void {
    this.originAccount.set(accountCode);
    this.originCurrencyFilterActive.set(true);

    const currentOwnerId = this.originOwnerAccountId();
    if (currentOwnerId) {
      const selected = this.activeOwnerAccounts().find((oa) => oa.id === currentOwnerId);
      if (!selected || !isOwnerAccountCompatible(selected.account_code, accountCode)) {
        this.originOwnerAccountId.set('');
      }
    }
  }

  async loadData(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const [accountsRes, ownerAccountsRes, ordersRes] = await Promise.all([
      this.supabase.getBinanceAccounts(),
      this.supabase.getOwnerAccounts(),
      this.supabase.getOrders({ limit: 80 }),
    ]);

    this.loading.set(false);

    if (accountsRes.error) {
      this.errorMessage.set(`Error cargando monedas: ${accountsRes.error.message}`);
      return;
    }

    if (ordersRes.error) {
      this.errorMessage.set(`Error cargando órdenes: ${ordersRes.error.message}`);
      return;
    }

    this.accounts.set(accountsRes.data ?? []);
    this.ownerAccounts.set(ownerAccountsRes.data ?? []);
    this.orders.set(ordersRes.data ?? []);
  }

  async submitOrder(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    if (this.originAccount() === this.destinationAccount()) {
      this.errorMessage.set('La moneda origen y la moneda destino deben ser distintas.');
      return;
    }

    if (this.amountReceivedOrigin() <= 0 || this.amountToDeliverDest() <= 0) {
      this.errorMessage.set('Tanto el monto recibido como el monto a enviar deben ser mayores que cero.');
      return;
    }

    if (this.botQuoteMode() === 'RATE' && this.botQuoteValue() <= 0) {
      this.errorMessage.set('En modo Tasa directa del bot, la tasa debe ser mayor que cero.');
      return;
    }

    if (this.botQuoteValue() < 0) {
      this.errorMessage.set('El valor del bot no puede ser negativo.');
      return;
    }

    this.saving.set(true);

    const { data, error } = await this.supabase.createOrder({
      operation_date: this.operationDate(),
      voucher_date: this.operationDate(),
      cutoff_period: this.cutoffPeriod(),
      origin_account: this.originAccount(),
      destination_account: this.destinationAccount(),
      origin_owner_account_id: this.originOwnerAccountId() || null,
      bot_quote_mode: this.botQuoteMode(),
      bot_quote_value: this.botQuoteValue(),
      amount_received_origin: this.amountReceivedOrigin(),
      amount_to_deliver_dest: this.amountToDeliverDest(),
      notes: this.notes().trim() || null,
    });

    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar la orden.');
      return;
    }

    this.successMessage.set(
      `Orden ${data.origin_account} → ${data.destination_account} registrada (ID ${data.id.slice(0, 8)}). Ingreso en Caja generado automáticamente.`
    );
    this.originOwnerAccountId.set('');
    this.originCurrencyFilterActive.set(false);
    this.amountReceivedOrigin.set(0);
    this.amountToDeliverDest.set(0);
    this.notes.set('');
    await this.loadData();
  }
}
