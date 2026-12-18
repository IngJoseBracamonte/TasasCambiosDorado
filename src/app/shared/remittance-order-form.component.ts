import { CommonModule } from '@angular/common';
import { Component, computed, effect, input, output, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  BinanceAccount,
  BotQuoteMode,
  CalculationMode,
  calculatePreviewDeliveryAmount,
  calculateRemittanceAmount,
  getCurrentCutoffPeriod,
  getTodayIsoDate,
  isOwnerAccountCompatible,
  OwnerAccount,
} from '../models/accounting.models';

export interface RemittanceFormSubmission {
  operationDate: string;
  voucherDate: string;
  cutoffPeriod: string;
  originAccount: string;
  destinationAccount: string;
  originOwnerAccountId: string;
  botQuoteMode: BotQuoteMode;
  botQuoteValue: number;
  calculationMode: CalculationMode;
  amountReceivedOrigin: number;
  amountToDeliverDest: number;
  notes: string;
}

@Component({
  selector: 'app-remittance-order-form',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <form (ngSubmit)="submit()" class="grid grid-cols-1 md:grid-cols-3 gap-4">
      <div>
        <label for="remit-operation-date" class="block text-sm font-medium text-slate-700 mb-1">
          Fecha de Operación / Comprobante
        </label>
        <input
          id="remit-operation-date"
          type="date"
          [ngModel]="operationDate()"
          (ngModelChange)="onOperationDateChange($event)"
          name="operationDate"
          required
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
        />
      </div>

      <div>
        <label for="remit-voucher-date" class="block text-sm font-medium text-slate-700 mb-1">
          Fecha del Comprobante
        </label>
        <input
          id="remit-voucher-date"
          type="date"
          [ngModel]="voucherDate()"
          (ngModelChange)="voucherDate.set($event)"
          name="voucherDate"
          required
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
        />
      </div>

      <div>
        <label for="remit-process-date" class="block text-sm font-medium text-slate-700 mb-1">
          Fecha de Proceso
        </label>
        <input
          id="remit-process-date"
          type="date"
          [value]="todayProcessDate"
          readonly
          class="w-full rounded-lg border border-slate-200 bg-slate-100 text-slate-600 px-3 py-2 text-sm cursor-not-allowed"
        />
      </div>

      <div>
        <label for="remit-cutoff" class="block text-sm font-medium text-slate-700 mb-1">Corte</label>
        <input
          id="remit-cutoff"
          type="date"
          [ngModel]="cutoffPeriod()"
          (ngModelChange)="cutoffPeriod.set($event)"
          name="cutoffPeriod"
          required
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
        />
      </div>

      @if (allowInverse()) {
        <div>
          <label for="remit-calculation-mode" class="block text-sm font-medium text-slate-700 mb-1">
            Modo de cálculo
          </label>
          <select
            id="remit-calculation-mode"
            [ngModel]="calculationMode()"
            (ngModelChange)="onCalculationModeChange($event)"
            name="calculationMode"
            class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
          >
            <option value="NORMAL">Normal</option>
            <option value="INVERSE">Inverso (Bs enviados; origen por cobrar)</option>
          </select>
        </div>
      }

      @if (!rateOnly()) {
        <div>
          <label for="remit-quote-mode" class="block text-sm font-medium text-slate-700 mb-1">
            Modo Cotización Bot
          </label>
          <select
            id="remit-quote-mode"
            [ngModel]="botQuoteMode()"
            (ngModelChange)="botQuoteMode.set($event)"
            name="botQuoteMode"
            class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
          >
            <option value="RATE">Tasa directa del bot</option>
            <option value="FIXED_FEE">Comisión fija</option>
            <option value="PERCENTAGE">Porcentaje</option>
          </select>
        </div>
      }

      <div>
        <label for="remit-owner-account" class="block text-sm font-medium text-slate-700 mb-1">
          Cuenta de Entrada (Dueño)
        </label>
        <select
          id="remit-owner-account"
          [ngModel]="originOwnerAccountId()"
          (ngModelChange)="onOriginOwnerAccountChange($event)"
          name="originOwnerAccountId"
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
        >
          <option value="">Sin Dueño (Directo Jefe / Externo)</option>
          @for (oa of visibleOwnerAccounts(); track oa.id) {
            <option [value]="oa.id">
              {{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})
            </option>
          }
        </select>
      </div>

      <div>
        <label for="remit-origin" class="block text-sm font-medium text-slate-700 mb-1">
          Moneda Origen (Recibida)
        </label>
        <select
          id="remit-origin"
          [ngModel]="originAccount()"
          (ngModelChange)="onOriginAccountChange($event)"
          name="originAccount"
          required
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
        >
          @for (acc of visibleOriginAccounts(); track acc.code) {
            <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
          }
        </select>
      </div>

      <div>
        <label for="remit-destination" class="block text-sm font-medium text-slate-700 mb-1">
          {{ calculationMode() === 'INVERSE' ? 'Moneda Destino (Bs enviados)' : 'Moneda Destino (A Entregar)' }}
        </label>
        <select
          id="remit-destination"
          [ngModel]="destinationAccount()"
          (ngModelChange)="destinationAccount.set($event)"
          name="destinationAccount"
          required
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
        >
          @for (acc of visibleDestinationAccounts(); track acc.code) {
            <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
          }
        </select>
        @if (calculationMode() === 'INVERSE') {
          <p class="mt-1 text-xs text-amber-700">En el modo inverso sólo se registran Bs ya enviados (VES).</p>
        }
      </div>

      <div>
        <label for="remit-quote-value" class="block text-sm font-medium text-slate-700 mb-1">
          {{ quoteValueLabel() }}
        </label>
        <input
          id="remit-quote-value"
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
        <label for="remit-received" class="block text-sm font-medium text-slate-700 mb-1">
          {{ calculationMode() === 'INVERSE' ? 'Monto Por Cobrar' : 'Monto Recibido' }} ({{ originAccount() }})
        </label>
        <input
          id="remit-received"
          type="number"
          step="0.0001"
          min="0.0001"
          [ngModel]="displayAmountReceived()"
          (ngModelChange)="amountReceivedOrigin.set(+$event)"
          name="amountReceivedOrigin"
          [required]="calculationMode() === 'NORMAL'"
          [readonly]="calculationMode() === 'INVERSE'"
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
        />
      </div>

      <div>
        <label for="remit-deliver" class="block text-sm font-medium text-slate-700 mb-1">
          {{ calculationMode() === 'INVERSE' ? 'Monto Bs ya enviados' : 'Monto a Entregar' }}
          ({{ destinationAccount() }})
        </label>
        <div class="flex gap-2">
          <input
            id="remit-deliver"
            type="number"
            step="0.0001"
            min="0.0001"
            [ngModel]="amountToDeliverDest()"
            (ngModelChange)="amountToDeliverDest.set(+$event)"
            name="amountToDeliverDest"
            required
            class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
          />
          @if (calculationMode() === 'NORMAL' && previewAmount() !== null) {
            <button
              type="button"
              (click)="applyPreviewAmount()"
              class="shrink-0 px-3 py-2 rounded-lg bg-amber-100 hover:bg-amber-200 text-amber-900 text-xs font-semibold"
            >
              Usar sugerido
            </button>
          }
        </div>
      </div>

      <div>
        <label for="remit-notes" class="block text-sm font-medium text-slate-700 mb-1">
          Referencia / Nota
        </label>
        <input
          id="remit-notes"
          type="text"
          [ngModel]="notes()"
          (ngModelChange)="notes.set($event)"
          name="notes"
          placeholder="Referencia de la operación"
          class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
        />
      </div>

      <div class="md:col-span-3 flex flex-wrap items-center justify-between gap-3 pt-2">
        @if (previewAmount() !== null && botQuoteMode() === 'RATE') {
          <div class="p-3 rounded-lg bg-amber-50 border border-amber-200 text-amber-900 text-sm flex-1">
            {{ calculationMode() === 'INVERSE' ? 'Monto por cobrar estimado:' : 'Vista previa referencial:' }}
            {{ previewAmount() | number: '1.2-4' }}
            {{ calculationMode() === 'INVERSE' ? originAccount() : destinationAccount() }}.
            La base de datos calcula el resultado oficial.
          </div>
        }
        @if (errorMessage()) {
          <p class="w-full text-sm text-red-700">{{ errorMessage() }}</p>
        }
        <button
          type="submit"
          [disabled]="saving()"
          class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm disabled:opacity-50"
        >
          {{ saving() ? 'Registrando...' : submitLabel() }}
        </button>
      </div>
    </form>
  `,
})
export class RemittanceOrderFormComponent {
  readonly accounts = input<BinanceAccount[]>([]);
  readonly ownerAccounts = input<OwnerAccount[]>([]);
  readonly allowInverse = input(false);
  readonly rateOnly = input(false);
  readonly saving = input(false);
  readonly submitLabel = input('Registrar Orden');
  readonly submitted = output<RemittanceFormSubmission>();
  readonly todayProcessDate = getTodayIsoDate();

  readonly operationDate = signal(getTodayIsoDate());
  readonly voucherDate = signal(getTodayIsoDate());
  readonly cutoffPeriod = signal(getCurrentCutoffPeriod());
  readonly originAccount = signal('COP');
  readonly destinationAccount = signal('VES');
  readonly originOwnerAccountId = signal('');
  readonly originCurrencyFilterActive = signal(false);
  readonly botQuoteMode = signal<BotQuoteMode>('RATE');
  readonly botQuoteValue = signal(0);
  readonly calculationMode = signal<CalculationMode>('NORMAL');
  readonly amountReceivedOrigin = signal(0);
  readonly amountToDeliverDest = signal(0);
  readonly notes = signal('');
  readonly errorMessage = signal('');

  readonly visibleOwnerAccounts = computed(() =>
    this.ownerAccounts()
      .filter((oa) => oa.is_active)
      .filter(
        (oa) =>
          !this.originCurrencyFilterActive() ||
          isOwnerAccountCompatible(oa.account_code, this.originAccount())
      )
  );
  readonly visibleOriginAccounts = computed(() =>
    this.accounts().filter((account) => account.is_active && account.can_receive !== false)
  );
  readonly visibleDestinationAccounts = computed(() =>
    this.accounts().filter(
      (account) =>
        account.is_active &&
        account.can_send !== false &&
        (this.calculationMode() !== 'INVERSE' || account.code === 'VES')
    )
  );
  readonly selectedOriginAccount = computed(() =>
    this.visibleOriginAccounts().find((account) => account.code === this.originAccount()) ??
    this.accounts().find((account) => account.code === this.originAccount())
  );

  constructor() {
    effect(() => {
      const origins = this.visibleOriginAccounts();
      if (origins.length > 0 && !origins.some((a) => a.code === this.originAccount())) {
        this.originAccount.set(origins[0].code);
      }
      const destinations = this.visibleDestinationAccounts();
      if (
        destinations.length > 0 &&
        !destinations.some((a) => a.code === this.destinationAccount())
      ) {
        const fallbackDest =
          destinations.find((a) => a.code !== this.originAccount()) ?? destinations[0];
        this.destinationAccount.set(fallbackDest.code);
      }
    });
  }
  readonly displayAmountReceived = computed(() => {
    if (this.calculationMode() !== 'INVERSE') {
      return this.amountReceivedOrigin();
    }

    return calculateRemittanceAmount(
      this.amountToDeliverDest(),
      'INVERSE',
      this.botQuoteValue(),
      this.selectedOriginAccount()?.ves_operation ?? 'MULTIPLY',
      this.destinationAccount()
    ) ?? 0;
  });
  readonly previewAmount = computed(() =>
    this.calculationMode() === 'INVERSE'
      ? calculateRemittanceAmount(
          this.amountToDeliverDest(),
          'INVERSE',
          this.botQuoteValue(),
          this.selectedOriginAccount()?.ves_operation ?? 'MULTIPLY',
          this.destinationAccount()
        )
      : calculatePreviewDeliveryAmount(
          this.amountReceivedOrigin(),
          this.botQuoteMode(),
          this.botQuoteValue(),
          this.selectedOriginAccount()?.ves_operation ?? 'MULTIPLY',
          this.destinationAccount()
        )
  );
  readonly quoteValueLabel = computed(() => {
    switch (this.botQuoteMode()) {
      case 'RATE':
        return 'Tasa del Bot';
      case 'FIXED_FEE':
        return 'Comisión Fija del Bot';
      case 'PERCENTAGE':
        return 'Porcentaje del Bot (%)';
    }
  });

  onOperationDateChange(value: string): void {
    this.operationDate.set(value);
    this.voucherDate.set(value);
  }

  onOriginAccountChange(accountCode: string): void {
    this.originAccount.set(accountCode);
    this.originCurrencyFilterActive.set(true);
    const ownerId = this.originOwnerAccountId();
    if (
      ownerId &&
      !this.visibleOwnerAccounts().some((account) => account.id === ownerId)
    ) {
      this.originOwnerAccountId.set('');
    }
  }

  onOriginOwnerAccountChange(ownerAccountId: string): void {
    this.originOwnerAccountId.set(ownerAccountId);
    if (!ownerAccountId) {
      this.originCurrencyFilterActive.set(false);
      return;
    }

    const selected = this.ownerAccounts().find((account) => account.id === ownerAccountId);
    if (!selected) {
      return;
    }
    if (selected.account_code === 'USD') {
      if (!this.originAccount().startsWith('USD')) {
        const firstUsd = this.visibleOriginAccounts().find((account) =>
          account.code.startsWith('USD')
        );
        if (firstUsd) {
          this.originAccount.set(firstUsd.code);
        }
      }
      return;
    }
    if (this.visibleOriginAccounts().some((account) => account.code === selected.account_code)) {
      this.originAccount.set(selected.account_code);
    }
  }

  onCalculationModeChange(mode: CalculationMode): void {
    this.calculationMode.set(mode);
    if (mode === 'INVERSE') {
      this.botQuoteMode.set('RATE');
      this.destinationAccount.set('VES');
    }
  }

  applyPreviewAmount(): void {
    const preview = this.previewAmount();
    if (preview !== null) {
      this.amountToDeliverDest.set(preview);
    }
  }

  reset(): void {
    this.operationDate.set(getTodayIsoDate());
    this.voucherDate.set(getTodayIsoDate());
    this.cutoffPeriod.set(getCurrentCutoffPeriod());
    const origins = this.visibleOriginAccounts();
    const defaultOrigin = origins.some((a) => a.code === 'COP')
      ? 'COP'
      : (origins[0]?.code ?? 'COP');
    const destinations = this.visibleDestinationAccounts();
    const defaultDest = destinations.some((a) => a.code === 'VES')
      ? 'VES'
      : (destinations.find((a) => a.code !== defaultOrigin)?.code ?? destinations[0]?.code ?? 'VES');
    this.originAccount.set(defaultOrigin);
    this.destinationAccount.set(defaultDest);
    this.originOwnerAccountId.set('');
    this.originCurrencyFilterActive.set(false);
    this.botQuoteMode.set('RATE');
    this.botQuoteValue.set(0);
    this.calculationMode.set('NORMAL');
    this.amountReceivedOrigin.set(0);
    this.amountToDeliverDest.set(0);
    this.notes.set('');
    this.errorMessage.set('');
  }

  submit(): void {
    this.errorMessage.set('');
    const mode = this.calculationMode();
    const amountReceivedOrigin =
      mode === 'INVERSE' ? this.displayAmountReceived() : this.amountReceivedOrigin();

    if (!this.visibleOriginAccounts().some((a) => a.code === this.originAccount())) {
      this.errorMessage.set('La moneda origen seleccionada no está habilitada para recibir.');
      return;
    }
    if (!this.visibleDestinationAccounts().some((a) => a.code === this.destinationAccount())) {
      this.errorMessage.set('La moneda destino seleccionada no está habilitada para enviar.');
      return;
    }
    if (this.originAccount() === this.destinationAccount()) {
      this.errorMessage.set('La moneda origen y la moneda destino deben ser distintas.');
      return;
    }
    if (this.botQuoteMode() === 'RATE' && this.botQuoteValue() <= 0) {
      this.errorMessage.set('La tasa debe ser mayor que cero.');
      return;
    }
    if (this.botQuoteValue() < 0) {
      this.errorMessage.set('El valor del bot no puede ser negativo.');
      return;
    }
    if (mode === 'INVERSE' && this.botQuoteMode() !== 'RATE') {
      this.errorMessage.set('El modo inverso sólo está disponible para tasa directa.');
      return;
    }
    if (mode === 'INVERSE' && this.destinationAccount() !== 'VES') {
      this.errorMessage.set('El modo inverso sólo está disponible cuando el destino es VES.');
      return;
    }
    if (
      amountReceivedOrigin <= 0 ||
      this.amountToDeliverDest() <= 0 ||
      !Number.isFinite(amountReceivedOrigin) ||
      !Number.isFinite(this.amountToDeliverDest())
    ) {
      this.errorMessage.set('Los montos recibido y a entregar deben ser mayores que cero.');
      return;
    }

    this.submitted.emit({
      operationDate: this.operationDate(),
      voucherDate: this.voucherDate(),
      cutoffPeriod: this.cutoffPeriod(),
      originAccount: this.originAccount(),
      destinationAccount: this.destinationAccount(),
      originOwnerAccountId: this.originOwnerAccountId(),
      botQuoteMode: this.botQuoteMode(),
      botQuoteValue: this.botQuoteValue(),
      calculationMode: mode,
      amountReceivedOrigin,
      amountToDeliverDest: this.amountToDeliverDest(),
      notes: this.notes().trim(),
    });
  }
}
