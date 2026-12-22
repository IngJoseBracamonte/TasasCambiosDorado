import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  BinanceAccount,
  CashLedgerEntry,
  ClientOperation,
  CommercialQuoteMode,
  CreateOperationAllocationInput,
  CreateOperationDisbursementInput,
  CreateOperationPaymentInput,
  formatShortDateTime,
  generateIdempotencyKey,
  getClientOperationStatusLabel,
  getDisbursementStatusLabel,
  getTodayIsoDate,
  getVerificationStatusLabel,
  isOwnerAccountCompatible,
  OwnerAccount,
  PaymentBalanceView,
  DisbursementQueueItem,
  roundToDecimals,
} from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

interface DraftPaymentRow {
  localId: number;
  currency_code: string;
  owner_account_id: string;
  amount_received: number;
  payment_date: string;
  voucher_date: string;
  voucher_reference: string;
  is_credit_receivable: boolean;
  notes: string;
}

interface DraftDisbursementRow {
  localId: number;
  dest_country: string;
  dest_currency: string;
  delivery_method: string;
  beneficiary_name: string;
  beneficiary_doc_or_phone: string;
  beneficiary_bank: string;
  requested_amount_dest: number;
  commercial_quote_mode: CommercialQuoteMode;
  commercial_rate: number;
  delivery_fee_amount: number;
  delivery_fee_currency: string;
  notes: string;
}

interface DraftAllocationRow {
  localId: number;
  payment_index: number;
  disbursement_index: number;
  allocated_amount_payment_currency: number;
}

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
            Registra expedientes multipago y multisalida con asignación de fondos y verificación bancaria.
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

      <!-- Pestañas de navegación -->
      <div class="flex items-center gap-2 border-b border-slate-200">
        <button
          type="button"
          (click)="activeTab.set('operaciones')"
          class="px-4 py-2.5 text-sm font-semibold border-b-2 transition"
          [class.border-amber-500]="activeTab() === 'operaciones'"
          [class.text-amber-700]="activeTab() === 'operaciones'"
          [class.border-transparent]="activeTab() !== 'operaciones'"
          [class.text-slate-500]="activeTab() !== 'operaciones'"
        >
          Operaciones
        </button>
        <button
          type="button"
          (click)="activeTab.set('ingresos')"
          class="px-4 py-2.5 text-sm font-semibold border-b-2 transition"
          [class.border-amber-500]="activeTab() === 'ingresos'"
          [class.text-amber-700]="activeTab() === 'ingresos'"
          [class.border-transparent]="activeTab() !== 'ingresos'"
          [class.text-slate-500]="activeTab() !== 'ingresos'"
        >
          Ingresos por Cuenta ({{ filteredIncomeEntries().length }})
        </button>
      </div>

      @if (activeTab() === 'operaciones') {
      <!-- Formulario Multipago + Multisalida + Asignación M:N -->
      <form
        (ngSubmit)="submitOperation()"
        class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-6"
      >
        <div class="flex flex-wrap items-center justify-between gap-3 border-b border-slate-100 pb-4">
          <div>
            <h2 class="text-lg font-semibold text-slate-800">Nueva Operación Multipago / Multisalida</h2>
            <p class="text-xs text-slate-500">
              Registra uno o varios pagos recibidos, una o varias salidas y asigna cuánto de cada pago financia cada entrega.
            </p>
          </div>
          <span class="text-xs px-2.5 py-1 rounded-full bg-amber-100 text-amber-800 font-semibold">
            Verificación inicial: ⏳ Pendiente de confirmar
          </span>
        </div>

        <!-- Datos generales del expediente -->
        <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div>
            <label for="op-date" class="block text-xs font-medium text-slate-700 mb-1">
              Fecha de Operación
            </label>
            <input
              id="op-date"
              type="date"
              [ngModel]="operationDate()"
              (ngModelChange)="operationDate.set($event)"
              name="operationDate"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="op-client" class="block text-xs font-medium text-slate-700 mb-1">
              Nombre del Cliente
            </label>
            <input
              id="op-client"
              type="text"
              [ngModel]="clientName()"
              (ngModelChange)="clientName.set($event)"
              name="clientName"
              placeholder="Ej. María González"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="op-notes" class="block text-xs font-medium text-slate-700 mb-1">
              Notas del Expediente (opcional)
            </label>
            <input
              id="op-notes"
              type="text"
              [ngModel]="operationNotes()"
              (ngModelChange)="operationNotes.set($event)"
              name="operationNotes"
              placeholder="Observaciones generales"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>
        </div>

        <!-- Bloque 1: Pagos Recibidos -->
        <div class="space-y-3">
          <div class="flex items-center justify-between">
            <h3 class="text-sm font-semibold text-slate-800">
              1. Pagos Recibidos del Cliente ({{ draftPayments().length }})
            </h3>
            <button
              type="button"
              (click)="addDraftPayment()"
              class="px-3 py-1.5 rounded-lg bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-semibold transition"
            >
              + Agregar Pago
            </button>
          </div>

          <div class="space-y-3">
            @for (pay of draftPayments(); track pay.localId; let idx = $index) {
              <div class="p-4 rounded-xl border border-slate-200 bg-slate-50/70 space-y-3">
                <div class="flex items-center justify-between">
                  <span class="text-xs font-bold text-slate-700">Pago #{{ idx + 1 }}</span>
                  <div class="flex items-center gap-3">
                    <span class="text-xs font-mono text-slate-600">
                      Disponible por asignar:
                      <strong class="text-emerald-700">
                        {{ paymentAvailablePreview(idx) | number: '1.2-4' }} {{ pay.currency_code }}
                      </strong>
                    </span>
                    @if (draftPayments().length > 1) {
                      <button
                        type="button"
                        (click)="removeDraftPayment(idx)"
                        class="text-xs text-red-600 hover:underline font-medium"
                      >
                        Quitar
                      </button>
                    }
                  </div>
                </div>

                <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3">
                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Moneda</label>
                    <select
                      [ngModel]="pay.currency_code"
                      (ngModelChange)="updatePaymentCurrency(idx, $event)"
                      [name]="'pay_curr_' + pay.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    >
                      @for (acc of receivableCurrencies(); track acc.code) {
                        <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                      }
                    </select>
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Cuenta Receptora</label>
                    <select
                      [ngModel]="pay.owner_account_id"
                      (ngModelChange)="updatePaymentField(idx, 'owner_account_id', $event)"
                      [name]="'pay_owner_' + pay.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    >
                      <option value="">Sin cuenta asignada</option>
                      @for (oa of compatibleOwnersForCurrency(pay.currency_code); track oa.id) {
                        <option [value]="oa.id">{{ oa.account_name }} — {{ oa.owner_name }}</option>
                      }
                    </select>
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Monto Recibido</label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0.0001"
                      [ngModel]="pay.amount_received"
                      (ngModelChange)="updatePaymentAmount(idx, $event)"
                      [name]="'pay_amt_' + pay.localId"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs font-mono"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Fecha Comprobante</label>
                    <input
                      type="date"
                      [ngModel]="pay.voucher_date"
                      (ngModelChange)="updatePaymentField(idx, 'voucher_date', $event)"
                      [name]="'pay_vdate_' + pay.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Referencia Comprobante</label>
                    <input
                      type="text"
                      [ngModel]="pay.voucher_reference"
                      (ngModelChange)="updatePaymentField(idx, 'voucher_reference', $event)"
                      [name]="'pay_ref_' + pay.localId"
                      placeholder="Ej. M03673856"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    />
                  </div>
                </div>

                <div class="flex flex-wrap items-center gap-4 pt-1">
                  <label class="inline-flex items-center gap-2 text-xs text-slate-700 cursor-pointer">
                    <input
                      type="checkbox"
                      [ngModel]="pay.is_credit_receivable"
                      (ngModelChange)="updatePaymentCredit(idx, $event)"
                      [name]="'pay_credit_' + pay.localId"
                      class="rounded border-slate-300 text-amber-600"
                    />
                    <span>Registrar como Crédito por Cobrar (cliente pagará después)</span>
                  </label>
                </div>
              </div>
            }
          </div>
        </div>

        <!-- Bloque 2: Salidas Solicitadas -->
        <div class="space-y-3">
          <div class="flex items-center justify-between">
            <h3 class="text-sm font-semibold text-slate-800">
              2. Salidas / Entregas Solicitadas ({{ draftDisbursements().length }})
            </h3>
            <button
              type="button"
              (click)="addDraftDisbursement()"
              class="px-3 py-1.5 rounded-lg bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-semibold transition"
            >
              + Agregar Salida
            </button>
          </div>

          <div class="space-y-3">
            @for (disb of draftDisbursements(); track disb.localId; let idx = $index) {
              <div class="p-4 rounded-xl border border-slate-200 bg-slate-50/70 space-y-3">
                <div class="flex items-center justify-between">
                  <span class="text-xs font-bold text-slate-700">Salida #{{ idx + 1 }}</span>
                  <div class="flex items-center gap-3">
                    <span class="text-xs text-slate-500">
                      Asignaciones vinculadas: <strong>{{ countAllocationsForDisbursement(idx) }}</strong>
                    </span>
                    @if (draftDisbursements().length > 1) {
                      <button
                        type="button"
                        (click)="removeDraftDisbursement(idx)"
                        class="text-xs text-red-600 hover:underline font-medium"
                      >
                        Quitar
                      </button>
                    }
                  </div>
                </div>

                <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3">
                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">País Destino</label>
                    <input
                      type="text"
                      [ngModel]="disb.dest_country"
                      (ngModelChange)="updateDisbField(idx, 'dest_country', $event)"
                      [name]="'disb_country_' + disb.localId"
                      placeholder="Ej. Venezuela"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Moneda Entrega</label>
                    <select
                      [ngModel]="disb.dest_currency"
                      (ngModelChange)="updateDisbField(idx, 'dest_currency', $event)"
                      [name]="'disb_curr_' + disb.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    >
                      @for (acc of sendableCurrencies(); track acc.code) {
                        <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                      }
                    </select>
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Método de Entrega</label>
                    <select
                      [ngModel]="disb.delivery_method"
                      (ngModelChange)="updateDisbField(idx, 'delivery_method', $event)"
                      [name]="'disb_method_' + disb.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    >
                      <option value="PAGO_MOVIL">Pago Móvil</option>
                      <option value="TRANSFERENCIA">Transferencia Bancaria</option>
                      <option value="ZELLE">Zelle</option>
                      <option value="BINANCE">Binance / USDT</option>
                      <option value="EFECTIVO_DELIVERY">Efectivo / Delivery</option>
                    </select>
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">
                      Monto a Entregar ({{ disb.dest_currency }})
                    </label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0.0001"
                      [ngModel]="disb.requested_amount_dest"
                      (ngModelChange)="updateDisbAmount(idx, $event)"
                      [name]="'disb_amt_' + disb.localId"
                      required
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs font-mono font-semibold"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Tasa Comercial</label>
                    <input
                      type="number"
                      step="0.000001"
                      min="0"
                      [ngModel]="disb.commercial_rate"
                      (ngModelChange)="updateDisbRate(idx, $event)"
                      [name]="'disb_rate_' + disb.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs font-mono"
                    />
                  </div>
                </div>

                <div class="grid grid-cols-1 sm:grid-cols-4 gap-3">
                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Beneficiario</label>
                    <input
                      type="text"
                      [ngModel]="disb.beneficiary_name"
                      (ngModelChange)="updateDisbField(idx, 'beneficiary_name', $event)"
                      [name]="'disb_bname_' + disb.localId"
                      placeholder="Nombre completo"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Cédula / Teléfono / Cuenta</label>
                    <input
                      type="text"
                      [ngModel]="disb.beneficiary_doc_or_phone"
                      (ngModelChange)="updateDisbField(idx, 'beneficiary_doc_or_phone', $event)"
                      [name]="'disb_bdoc_' + disb.localId"
                      placeholder="Ej. 0102 24225055 0424..."
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Banco / Red</label>
                    <input
                      type="text"
                      [ngModel]="disb.beneficiary_bank"
                      (ngModelChange)="updateDisbField(idx, 'beneficiary_bank', $event)"
                      [name]="'disb_bbank_' + disb.localId"
                      placeholder="Ej. BDV / Bancolombia"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs"
                    />
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">
                      Costo Delivery Opcional ({{ disb.dest_currency }})
                    </label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0"
                      [ngModel]="disb.delivery_fee_amount"
                      (ngModelChange)="updateDisbDeliveryFee(idx, $event)"
                      [name]="'disb_dfee_' + disb.localId"
                      placeholder="0.00"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-2 text-xs font-mono"
                    />
                  </div>
                </div>
              </div>
            }
          </div>
        </div>

        <!-- Bloque 3: Asignación M:N entre Pagos y Salidas -->
        <div class="space-y-3 pt-2 border-t border-slate-200">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <div>
              <h3 class="text-sm font-semibold text-slate-800">
                3. Asignación de Pagos a Salidas (M:N)
              </h3>
              <p class="text-xs text-slate-500">
                Indica cuánto de cada pago recibido respalda cada salida. Si dejas la tabla vacía en una operación 1:1, se asignará automáticamente el 100%.
              </p>
            </div>
            <button
              type="button"
              (click)="addDraftAllocation()"
              class="px-3 py-1.5 rounded-lg bg-slate-100 hover:bg-slate-200 text-slate-800 text-xs font-semibold transition"
            >
              + Agregar Asignación
            </button>
          </div>

          @if (draftAllocations().length > 0) {
            <div class="space-y-2">
              @for (alloc of draftAllocations(); track alloc.localId; let idx = $index) {
                <div class="grid grid-cols-1 sm:grid-cols-4 gap-3 items-end p-3 rounded-lg bg-slate-50 border border-slate-200">
                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Pago Origen</label>
                    <select
                      [ngModel]="alloc.payment_index"
                      (ngModelChange)="updateAllocField(idx, 'payment_index', +$event)"
                      [name]="'alloc_p_' + alloc.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-1.5 text-xs"
                    >
                      @for (p of draftPayments(); track p.localId; let pIdx = $index) {
                        <option [value]="pIdx">
                          Pago #{{ pIdx + 1 }} ({{ p.amount_received }} {{ p.currency_code }} — Disp: {{ paymentAvailablePreview(pIdx) | number: '1.2-2' }})
                        </option>
                      }
                    </select>
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">Salida Destino</label>
                    <select
                      [ngModel]="alloc.disbursement_index"
                      (ngModelChange)="updateAllocField(idx, 'disbursement_index', +$event)"
                      [name]="'alloc_d_' + alloc.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-1.5 text-xs"
                    >
                      @for (d of draftDisbursements(); track d.localId; let dIdx = $index) {
                        <option [value]="dIdx">
                          Salida #{{ dIdx + 1 }} ({{ d.requested_amount_dest }} {{ d.dest_currency }})
                        </option>
                      }
                    </select>
                  </div>

                  <div>
                    <label class="block text-[11px] font-medium text-slate-600 mb-1">
                      Monto Asignado ({{ draftPayments()[alloc.payment_index]?.currency_code || '' }})
                    </label>
                    <input
                      type="number"
                      step="0.0001"
                      min="0.0001"
                      [ngModel]="alloc.allocated_amount_payment_currency"
                      (ngModelChange)="updateAllocAmount(idx, $event)"
                      [name]="'alloc_amt_' + alloc.localId"
                      class="w-full rounded-lg border border-slate-300 bg-white px-2.5 py-1.5 text-xs font-mono"
                    />
                  </div>

                  <div class="flex justify-end">
                    <button
                      type="button"
                      (click)="removeDraftAllocation(idx)"
                      class="px-3 py-1.5 rounded-lg text-xs font-medium text-red-600 hover:bg-red-50 transition"
                    >
                      Eliminar
                    </button>
                  </div>
                </div>
              }
            </div>
          }
        </div>

        <div class="flex items-center justify-end gap-3 pt-2 border-t border-slate-100">
          <button
            type="button"
            (click)="resetForm()"
            [disabled]="saving()"
            class="px-4 py-2 rounded-lg border border-slate-300 text-slate-700 text-sm font-medium hover:bg-slate-50 transition"
          >
            Limpiar
          </button>
          <button
            type="submit"
            [disabled]="saving()"
            class="px-5 py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
          >
            {{ saving() ? 'Registrando operación...' : 'Registrar Operación Completa' }}
          </button>
        </div>
      </form>

      <!-- Historial de Pagos con Verificación Bancaria -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
          <div>
            <h2 class="font-semibold text-slate-800">Pagos Recibidos y Estado de Verificación Bancaria</h2>
            <p class="text-xs text-slate-500">
              Control confirma el ingreso en banco (✅) antes de liberar los envíos.
            </p>
          </div>
          <span class="text-xs text-slate-500">{{ paymentBalances().length }} pagos</span>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando pagos...</div>
        } @else if (paymentBalances().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            Aún no hay pagos registrados.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200 text-xs">
                <tr>
                  <th class="px-4 py-3">Operación</th>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Cuenta Receptora</th>
                  <th class="px-4 py-3">Referencia</th>
                  <th class="px-4 py-3 text-right">Recibido</th>
                  <th class="px-4 py-3 text-right">Disponible</th>
                  <th class="px-4 py-3">Verificación Bancaria</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (p of paymentBalances(); track p.payment_id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 font-mono text-xs font-semibold text-slate-800">
                      {{ p.operation_code }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-600 whitespace-nowrap">
                      {{ p.voucher_date || p.payment_date }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700">
                      {{ p.owner_account_name || 'Sin cuenta' }}
                      <span class="text-slate-400">({{ p.currency_code }})</span>
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-600 font-mono">
                      {{ p.voucher_reference || '—' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800">
                      {{ p.amount_received | number: '1.2-4' }} {{ p.currency_code }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-xs text-emerald-700">
                      {{ p.available_amount | number: '1.2-4' }} {{ p.currency_code }}
                    </td>
                    <td class="px-4 py-3">
                      <span
                        class="inline-flex px-2.5 py-0.5 rounded-full text-xs font-semibold"
                        [ngClass]="{
                          'bg-emerald-100 text-emerald-800': p.verification_status === 'CONFIRMED',
                          'bg-amber-100 text-amber-800': p.verification_status === 'PENDING_VERIFICATION',
                          'bg-indigo-100 text-indigo-800': p.verification_status === 'CREDIT_RECEIVABLE'
                        }"
                      >
                        {{ getVerificationStatusLabel(p.verification_status) }}
                      </span>
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </div>

      <!-- Historial de Operaciones y Salidas -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
          <h2 class="font-semibold text-slate-800">Expedientes y Salidas Recientes</h2>
          <span class="text-xs text-slate-500">{{ operations().length }} expedientes</span>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando expedientes...</div>
        } @else if (disbursements().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            Aún no hay salidas registradas.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200 text-xs">
                <tr>
                  <th class="px-4 py-3">Expediente</th>
                  <th class="px-4 py-3">Cliente</th>
                  <th class="px-4 py-3">Cuentas Origen</th>
                  <th class="px-4 py-3">Destino / Método</th>
                  <th class="px-4 py-3 text-right">Solicitado</th>
                  <th class="px-4 py-3 text-right">Pendiente</th>
                  <th class="px-4 py-3">Estado</th>
                  <th class="px-4 py-3">Ingreso</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (item of disbursements(); track item.disbursement_id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 font-mono text-xs font-semibold text-slate-800">
                      {{ item.operation_code }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700">
                      {{ item.client_name || '—' }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-600 max-w-xs truncate">
                      {{ item.origin_accounts_summary }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700 whitespace-nowrap">
                      <strong>{{ item.dest_currency }}</strong> · {{ item.delivery_method }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800">
                      {{ item.requested_amount_dest | number: '1.2-4' }} {{ item.dest_currency }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-xs text-amber-700">
                      {{ item.pending_amount_dest | number: '1.2-4' }} {{ item.dest_currency }}
                    </td>
                    <td class="px-4 py-3">
                      <span
                        class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold"
                        [ngClass]="{
                          'bg-amber-100 text-amber-800': item.status === 'PENDING',
                          'bg-blue-100 text-blue-800': item.status === 'PARTIAL',
                          'bg-emerald-100 text-emerald-800': item.status === 'COMPLETED',
                          'bg-red-100 text-red-800': item.status === 'CANCELLED'
                        }"
                      >
                        {{ getDisbursementStatusLabel(item.status) }}
                      </span>
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-xs">
                      @if (item.all_payments_confirmed) {
                        <span class="px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-800 font-semibold">
                          ✅ Confirmado
                        </span>
                      } @else {
                        <span class="px-2 py-0.5 rounded-full bg-amber-100 text-amber-800 font-semibold">
                          ⏳ Pendiente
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
      }

      @if (activeTab() === 'ingresos') {
        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-5">
          <div class="flex flex-wrap items-center justify-between gap-3 border-b border-slate-100 pb-4">
            <div>
              <h2 class="text-lg font-semibold text-slate-800">Ingresos por Cuenta</h2>
              <p class="text-xs text-slate-500">
                Consulta de ingresos registrados en caja por cada cuenta receptora (solo lectura).
              </p>
            </div>

            <div class="flex flex-wrap items-center gap-2">
              @for (tot of incomeTotalsByCurrency(); track tot.currency) {
                <span class="px-3 py-1 rounded-full bg-emerald-50 border border-emerald-200 text-emerald-800 text-xs font-mono font-semibold">
                  {{ tot.currency }}: {{ tot.total | number: '1.2-4' }}
                </span>
              }
            </div>
          </div>

          <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
            <div>
              <label for="income-account-filter" class="block text-xs font-medium text-slate-700 mb-1">
                Filtrar por Cuenta
              </label>
              <select
                id="income-account-filter"
                [ngModel]="selectedIncomeOwnerAccountId()"
                (ngModelChange)="selectedIncomeOwnerAccountId.set($event)"
                name="incomeAccountFilter"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="">Todas las cuentas</option>
                @for (oa of ownerAccounts(); track oa.id) {
                  <option [value]="oa.id">{{ oa.account_name }} — {{ oa.owner_name }} ({{ oa.account_code }})</option>
                }
              </select>
            </div>

            <div>
              <label for="income-date-filter" class="block text-xs font-medium text-slate-700 mb-1">
                Filtrar por Fecha
              </label>
              <input
                id="income-date-filter"
                type="date"
                [ngModel]="selectedIncomeDate()"
                (ngModelChange)="selectedIncomeDate.set($event)"
                name="incomeDateFilter"
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
              />
            </div>

            <div class="flex items-end">
              <button
                type="button"
                (click)="clearIncomeFilters()"
                class="px-3.5 py-2 rounded-lg border border-slate-300 bg-slate-50 hover:bg-slate-100 text-slate-700 text-sm font-medium transition"
              >
                Limpiar filtros
              </button>
            </div>
          </div>

          @if (filteredIncomeEntries().length === 0) {
            <div class="p-8 text-center rounded-xl border border-dashed border-slate-200 text-slate-500 text-sm">
              No hay ingresos registrados para los filtros seleccionados.
            </div>
          } @else {
            <div class="overflow-x-auto">
              <table class="w-full text-sm text-left">
                <thead class="text-xs uppercase text-slate-500 bg-slate-50 border-b border-slate-200">
                  <tr>
                    <th class="px-3 py-2.5">Fecha</th>
                    <th class="px-3 py-2.5">Cuenta</th>
                    <th class="px-3 py-2.5">Moneda</th>
                    <th class="px-3 py-2.5">Categoría</th>
                    <th class="px-3 py-2.5 text-right">Monto</th>
                    <th class="px-3 py-2.5">Referencia / Comentario</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-slate-100">
                  @for (entry of filteredIncomeEntries(); track entry.id) {
                    <tr class="hover:bg-slate-50/70">
                      <td class="px-3 py-2.5 font-mono text-xs text-slate-700 whitespace-nowrap">
                        {{ entry.operation_date }}
                      </td>
                      <td class="px-3 py-2.5 text-xs text-slate-800 font-medium">
                        {{ ownerAccountLabel(entry.owner_account_id) }}
                      </td>
                      <td class="px-3 py-2.5 font-mono text-xs font-semibold text-slate-700">
                        {{ entry.account_code }}
                      </td>
                      <td class="px-3 py-2.5 text-xs">
                        <span class="px-2 py-0.5 rounded-full bg-slate-100 text-slate-700 font-medium">
                          {{ entry.category }}
                        </span>
                      </td>
                      <td class="px-3 py-2.5 text-right font-mono text-xs font-semibold text-emerald-700 whitespace-nowrap">
                        +{{ entry.amount | number: '1.2-4' }}
                      </td>
                      <td class="px-3 py-2.5 text-xs text-slate-600 max-w-xs truncate" [title]="entry.notes ?? ''">
                        {{ entry.notes || '—' }}
                      </td>
                    </tr>
                  }
                </tbody>
              </table>
            </div>
          }
        </div>
      }
    </div>
  `,
})
export class AtencionComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private nextLocalId = 1;

  readonly getVerificationStatusLabel = getVerificationStatusLabel;
  readonly getClientOperationStatusLabel = getClientOperationStatusLabel;
  readonly getDisbursementStatusLabel = getDisbursementStatusLabel;
  readonly formatShortDate = formatShortDateTime;

  readonly accounts = signal<BinanceAccount[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly operations = signal<ClientOperation[]>([]);
  readonly paymentBalances = signal<PaymentBalanceView[]>([]);
  readonly disbursements = signal<DisbursementQueueItem[]>([]);
  readonly incomeEntries = signal<CashLedgerEntry[]>([]);
  readonly activeTab = signal<'operaciones' | 'ingresos'>('operaciones');
  readonly selectedIncomeOwnerAccountId = signal<string>('');
  readonly selectedIncomeDate = signal<string>('');
  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  readonly operationDate = signal(getTodayIsoDate());
  readonly clientName = signal('');
  readonly operationNotes = signal('');

  readonly draftPayments = signal<DraftPaymentRow[]>([]);
  readonly draftDisbursements = signal<DraftDisbursementRow[]>([]);
  readonly draftAllocations = signal<DraftAllocationRow[]>([]);

  readonly receivableCurrencies = computed(() =>
    this.accounts().filter((a) => a.can_receive)
  );
  readonly sendableCurrencies = computed(() =>
    this.accounts().filter((a) => a.can_send)
  );
  readonly filteredIncomeEntries = computed(() => {
    const accountId = this.selectedIncomeOwnerAccountId();
    const date = this.selectedIncomeDate();
    return this.incomeEntries().filter((entry) => {
      if (accountId && entry.owner_account_id !== accountId) {
        return false;
      }
      if (date && entry.operation_date !== date) {
        return false;
      }
      return true;
    });
  });
  readonly incomeTotalsByCurrency = computed(() => {
    const totals = new Map<string, number>();
    for (const entry of this.filteredIncomeEntries()) {
      const prev = totals.get(entry.account_code) ?? 0;
      totals.set(entry.account_code, roundToDecimals(prev + Number(entry.amount), 4));
    }
    return Array.from(totals.entries()).map(([currency, total]) => ({ currency, total }));
  });

  constructor() {
    this.resetForm();
  }

  async ngOnInit(): Promise<void> {
    await this.loadData();
  }

  async loadData(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const [accountsRes, ownerAccountsRes, opsRes, payRes, disbRes, incomeRes] = await Promise.all([
      this.supabase.getBinanceAccounts(),
      this.supabase.getOwnerAccounts(),
      this.supabase.getClientOperations(60),
      this.supabase.getPaymentBalances({ limit: 80 }),
      this.supabase.getDisbursementQueue({ limit: 80 }),
      this.supabase.getCashLedger({ entryType: 'INGRESO', limit: 200 }),
    ]);

    this.loading.set(false);

    if (accountsRes.error) {
      this.errorMessage.set(`Error cargando monedas: ${accountsRes.error.message}`);
      return;
    }
    if (incomeRes.error) {
      this.errorMessage.set(`Error cargando ingresos por cuenta: ${incomeRes.error.message}`);
      return;
    }

    this.accounts.set(accountsRes.data ?? []);
    this.ownerAccounts.set(ownerAccountsRes.data ?? []);
    this.operations.set(opsRes.data ?? []);
    this.paymentBalances.set(payRes.data ?? []);
    this.disbursements.set(disbRes.data ?? []);
    this.incomeEntries.set(incomeRes.data ?? []);
  }

  ownerAccountLabel(ownerAccountId: string | null): string {
    if (!ownerAccountId) return 'Sin cuenta asignada';
    const found = this.ownerAccounts().find((oa) => oa.id === ownerAccountId);
    return found ? `${found.account_name} — ${found.owner_name}` : 'Sin cuenta asignada';
  }

  clearIncomeFilters(): void {
    this.selectedIncomeOwnerAccountId.set('');
    this.selectedIncomeDate.set('');
  }

  compatibleOwnersForCurrency(currencyCode: string): OwnerAccount[] {
    return this.ownerAccounts().filter(
      (oa) => oa.is_active && isOwnerAccountCompatible(oa.account_code, currencyCode)
    );
  }

  paymentAvailablePreview(paymentIndex: number): number {
    const pay = this.draftPayments()[paymentIndex];
    if (!pay) return 0;
    const allocated = this.draftAllocations()
      .filter((a) => a.payment_index === paymentIndex)
      .reduce((acc, a) => acc + (Number(a.allocated_amount_payment_currency) || 0), 0);
    return roundToDecimals(Math.max(0, (Number(pay.amount_received) || 0) - allocated), 4);
  }

  countAllocationsForDisbursement(disbursementIndex: number): number {
    return this.draftAllocations().filter((a) => a.disbursement_index === disbursementIndex).length;
  }

  addDraftPayment(): void {
    const today = this.operationDate() || getTodayIsoDate();
    const defaultCurr = this.receivableCurrencies()[0]?.code ?? 'COP';
    this.draftPayments.update((list) => [
      ...list,
      {
        localId: this.nextLocalId++,
        currency_code: defaultCurr,
        owner_account_id: '',
        amount_received: 0,
        payment_date: today,
        voucher_date: today,
        voucher_reference: '',
        is_credit_receivable: false,
        notes: '',
      },
    ]);
  }

  removeDraftPayment(index: number): void {
    this.draftPayments.update((list) => list.filter((_, i) => i !== index));
    this.draftAllocations.update((list) =>
      list
        .filter((a) => a.payment_index !== index)
        .map((a) => ({
          ...a,
          payment_index: a.payment_index > index ? a.payment_index - 1 : a.payment_index,
        }))
    );
  }

  updatePaymentCurrency(index: number, currencyCode: string): void {
    this.draftPayments.update((list) =>
      list.map((row, i) =>
        i === index ? { ...row, currency_code: currencyCode, owner_account_id: '' } : row
      )
    );
  }

  updatePaymentAmount(index: number, value: number | string): void {
    const num = Number(value);
    this.draftPayments.update((list) =>
      list.map((row, i) =>
        i === index ? { ...row, amount_received: Number.isFinite(num) ? num : 0 } : row
      )
    );
  }

  updatePaymentCredit(index: number, isCredit: boolean): void {
    this.draftPayments.update((list) =>
      list.map((row, i) => (i === index ? { ...row, is_credit_receivable: isCredit } : row))
    );
  }

  updatePaymentField(
    index: number,
    field: 'owner_account_id' | 'voucher_date' | 'voucher_reference' | 'notes',
    value: string
  ): void {
    this.draftPayments.update((list) =>
      list.map((row, i) => (i === index ? { ...row, [field]: value } : row))
    );
  }

  addDraftDisbursement(): void {
    const defaultCurr = this.sendableCurrencies().find((c) => c.code === 'VES')?.code ??
      this.sendableCurrencies()[0]?.code ??
      'VES';
    this.draftDisbursements.update((list) => [
      ...list,
      {
        localId: this.nextLocalId++,
        dest_country: defaultCurr === 'VES' ? 'Venezuela' : defaultCurr,
        dest_currency: defaultCurr,
        delivery_method: defaultCurr === 'VES' ? 'PAGO_MOVIL' : 'TRANSFERENCIA',
        beneficiary_name: '',
        beneficiary_doc_or_phone: '',
        beneficiary_bank: '',
        requested_amount_dest: 0,
        commercial_quote_mode: 'RATE',
        commercial_rate: 1,
        delivery_fee_amount: 0,
        delivery_fee_currency: defaultCurr,
        notes: '',
      },
    ]);
  }

  removeDraftDisbursement(index: number): void {
    this.draftDisbursements.update((list) => list.filter((_, i) => i !== index));
    this.draftAllocations.update((list) =>
      list
        .filter((a) => a.disbursement_index !== index)
        .map((a) => ({
          ...a,
          disbursement_index:
            a.disbursement_index > index ? a.disbursement_index - 1 : a.disbursement_index,
        }))
    );
  }

  updateDisbField(
    index: number,
    field:
      | 'dest_country'
      | 'dest_currency'
      | 'delivery_method'
      | 'beneficiary_name'
      | 'beneficiary_doc_or_phone'
      | 'beneficiary_bank'
      | 'notes',
    value: string
  ): void {
    this.draftDisbursements.update((list) =>
      list.map((row, i) => (i === index ? { ...row, [field]: value } : row))
    );
  }

  updateDisbAmount(index: number, value: number | string): void {
    const num = Number(value);
    this.draftDisbursements.update((list) =>
      list.map((row, i) =>
        i === index ? { ...row, requested_amount_dest: Number.isFinite(num) ? num : 0 } : row
      )
    );
  }

  updateDisbRate(index: number, value: number | string): void {
    const num = Number(value);
    this.draftDisbursements.update((list) =>
      list.map((row, i) =>
        i === index ? { ...row, commercial_rate: Number.isFinite(num) ? num : 1 } : row
      )
    );
  }

  updateDisbDeliveryFee(index: number, value: number | string): void {
    const num = Number(value);
    this.draftDisbursements.update((list) =>
      list.map((row, i) =>
        i === index ? { ...row, delivery_fee_amount: Number.isFinite(num) ? num : 0 } : row
      )
    );
  }

  addDraftAllocation(): void {
    const firstPay = this.draftPayments()[0];
    this.draftAllocations.update((list) => [
      ...list,
      {
        localId: this.nextLocalId++,
        payment_index: 0,
        disbursement_index: 0,
        allocated_amount_payment_currency: firstPay ? this.paymentAvailablePreview(0) : 0,
      },
    ]);
  }

  removeDraftAllocation(index: number): void {
    this.draftAllocations.update((list) => list.filter((_, i) => i !== index));
  }

  updateAllocField(
    index: number,
    field: 'payment_index' | 'disbursement_index',
    value: number
  ): void {
    this.draftAllocations.update((list) =>
      list.map((row, i) => (i === index ? { ...row, [field]: value } : row))
    );
  }

  updateAllocAmount(index: number, value: number | string): void {
    const num = Number(value);
    this.draftAllocations.update((list) =>
      list.map((row, i) =>
        i === index
          ? { ...row, allocated_amount_payment_currency: Number.isFinite(num) ? num : 0 }
          : row
      )
    );
  }

  resetForm(): void {
    const today = getTodayIsoDate();
    this.operationDate.set(today);
    this.clientName.set('');
    this.operationNotes.set('');
    this.draftPayments.set([
      {
        localId: this.nextLocalId++,
        currency_code: 'COP',
        owner_account_id: '',
        amount_received: 0,
        payment_date: today,
        voucher_date: today,
        voucher_reference: '',
        is_credit_receivable: false,
        notes: '',
      },
    ]);
    this.draftDisbursements.set([
      {
        localId: this.nextLocalId++,
        dest_country: 'Venezuela',
        dest_currency: 'VES',
        delivery_method: 'PAGO_MOVIL',
        beneficiary_name: '',
        beneficiary_doc_or_phone: '',
        beneficiary_bank: '',
        requested_amount_dest: 0,
        commercial_quote_mode: 'RATE',
        commercial_rate: 1,
        delivery_fee_amount: 0,
        delivery_fee_currency: 'VES',
        notes: '',
      },
    ]);
    this.draftAllocations.set([]);
  }

  async submitOperation(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    const payments = this.draftPayments();
    const disbursements = this.draftDisbursements();

    if (payments.some((p) => !Number.isFinite(p.amount_received) || p.amount_received <= 0)) {
      this.errorMessage.set('Todos los pagos recibidos deben tener un monto mayor que cero.');
      return;
    }

    if (
      disbursements.some(
        (d) => !Number.isFinite(d.requested_amount_dest) || d.requested_amount_dest <= 0
      )
    ) {
      this.errorMessage.set('Todas las salidas solicitadas deben tener un monto mayor que cero.');
      return;
    }

    for (let i = 0; i < payments.length; i++) {
      const assigned = this.draftAllocations()
        .filter((a) => a.payment_index === i)
        .reduce((acc, a) => acc + (Number(a.allocated_amount_payment_currency) || 0), 0);
      if (assigned > payments[i].amount_received + 1e-6) {
        this.errorMessage.set(
          `El Pago #${i + 1} tiene asignado más dinero (${assigned}) del monto recibido (${payments[i].amount_received}).`
        );
        return;
      }
    }

    const mappedPayments: CreateOperationPaymentInput[] = payments.map((p) => ({
      currency_code: p.currency_code,
      owner_account_id: p.owner_account_id || null,
      amount_received: Number(p.amount_received),
      payment_date: p.payment_date || this.operationDate(),
      voucher_date: p.voucher_date || p.payment_date || this.operationDate(),
      voucher_reference: p.voucher_reference.trim() || null,
      is_credit_receivable: p.is_credit_receivable,
      notes: p.notes.trim() || null,
    }));

    const mappedDisbursements: CreateOperationDisbursementInput[] = disbursements.map((d) => ({
      dest_country: d.dest_country.trim() || d.dest_currency,
      dest_currency: d.dest_currency,
      delivery_method: d.delivery_method,
      beneficiary_info: {
        name: d.beneficiary_name.trim(),
        account_or_phone: d.beneficiary_doc_or_phone.trim(),
        bank: d.beneficiary_bank.trim(),
      },
      requested_amount_dest: Number(d.requested_amount_dest),
      commercial_quote_mode: d.commercial_quote_mode,
      commercial_rate: Number(d.commercial_rate) || 1,
      delivery_fee_amount: Number(d.delivery_fee_amount) || 0,
      delivery_fee_currency: d.delivery_fee_amount > 0 ? d.dest_currency : null,
      notes: d.notes.trim() || null,
    }));

    const mappedAllocations: CreateOperationAllocationInput[] | null =
      this.draftAllocations().length > 0
        ? this.draftAllocations()
            .filter((a) => a.allocated_amount_payment_currency > 0)
            .map((a) => ({
              payment_index: a.payment_index,
              disbursement_index: a.disbursement_index,
              allocated_amount_payment_currency: Number(a.allocated_amount_payment_currency),
            }))
        : null;

    this.saving.set(true);
    const { data, error } = await this.supabase.createClientOperation({
      p_operation_date: this.operationDate(),
      p_client_name: this.clientName().trim() || null,
      p_notes: this.operationNotes().trim() || null,
      p_payments: mappedPayments,
      p_disbursements: mappedDisbursements,
      p_allocations: mappedAllocations,
      p_idempotency_key: generateIdempotencyKey(),
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar la operación.');
      return;
    }

    this.successMessage.set(
      `Operación registrada correctamente (${data.operation_code ?? data.operation_id.slice(0, 8)}). Queda en espera de confirmación bancaria.`
    );
    this.resetForm();
    await this.loadData();
  }
}
