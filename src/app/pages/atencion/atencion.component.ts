import { CommonModule } from '@angular/common';
import { Component, inject, OnInit, signal, viewChild } from '@angular/core';
import {
  BinanceAccount,
  formatShortDateTime,
  getBotQuoteModeLabel,
  getOrderStatusLabel,
  OwnerAccount,
  RemittanceOrder,
} from '../../models/accounting.models';
import {
  RemittanceFormSubmission,
  RemittanceOrderFormComponent,
} from '../../shared/remittance-order-form.component';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-atencion',
  standalone: true,
  imports: [CommonModule, RemittanceOrderFormComponent],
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
        <app-remittance-order-form
          [accounts]="accounts()"
          [ownerAccounts]="ownerAccounts()"
          [saving]="saving()"
          (submitted)="submitOrder($event)"
        />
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
                  <th class="px-4 py-3 text-right">Recibido / Por cobrar</th>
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
                      @if (order.calculation_mode === 'INVERSE' && order.receivable_status === 'PENDING') {
                        <span class="text-amber-800">
                          Por cobrar: {{ order.amount_received_origin | number: '1.2-2' }}
                          {{ order.origin_account }}
                        </span>
                      } @else {
                        {{ order.amount_received_origin | number: '1.2-2' }} {{ order.origin_account }}
                      }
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

  readonly remittanceForm = viewChild(RemittanceOrderFormComponent);
  readonly getBotQuoteModeLabel = getBotQuoteModeLabel;
  readonly getOrderStatusLabel = getOrderStatusLabel;
  readonly formatShortDate = formatShortDateTime;

  readonly accounts = signal<BinanceAccount[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly orders = signal<RemittanceOrder[]>([]);
  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  async ngOnInit(): Promise<void> {
    await this.loadData();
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

  async submitOrder(form: RemittanceFormSubmission): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    this.saving.set(true);

    const { data, error } = await this.supabase.createOrder({
      operation_date: form.operationDate,
      voucher_date: form.voucherDate,
      cutoff_period: form.cutoffPeriod,
      origin_account: form.originAccount,
      destination_account: form.destinationAccount,
      origin_owner_account_id: form.originOwnerAccountId || null,
      bot_quote_mode: form.botQuoteMode,
      bot_quote_value: form.botQuoteValue,
      amount_received_origin: form.amountReceivedOrigin,
      amount_to_deliver_dest: form.amountToDeliverDest,
      notes: form.notes || null,
    });

    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar la orden.');
      return;
    }

    this.successMessage.set(
      `Orden ${data.origin_account} → ${data.destination_account} registrada (ID ${data.id.slice(0, 8)}). Ingreso en Caja generado automáticamente.`
    );
    this.remittanceForm()?.reset();
    await this.loadData();
  }
}
