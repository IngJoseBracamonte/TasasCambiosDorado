import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { RouterLink } from '@angular/router';
import {
  BS_OUTFLOW_CATEGORIES,
  BsOutflowCategory,
  CashLedgerEntry,
  DisbursementQueueItem,
  generateIdempotencyKey,
  getCashCategoryLabel,
  getCurrentCutoffPeriod,
  getDisbursementStatusLabel,
  getTodayIsoDate,
  OwnerAccount,
} from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-operador-bs',
  standalone: true,
  imports: [CommonModule, FormsModule, RouterLink],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Bandeja Operador Bs (VES)</h1>
          <p class="text-sm text-slate-500">
            Cola de pagos destino VES y registro de egresos en Bs, incluyendo pagos solicitados y préstamos.
          </p>
        </div>

        <button
          type="button"
          (click)="loadQueue()"
          [disabled]="loading() || outflowHistoryLoading()"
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
        <!-- Cola de salidas VES desde v_disbursement_queue -->
        <div class="lg:col-span-2 bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
          <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
            <h2 class="font-semibold text-slate-800">Salidas Pendientes / Parciales (VES)</h2>
            <span class="text-xs font-medium px-2.5 py-1 rounded-full bg-amber-100 text-amber-800">
              {{ activeQueue().length }} en cola
            </span>
          </div>

          @if (loading()) {
            <div class="p-8 text-center text-slate-500 text-sm">Cargando cola VES...</div>
          } @else if (activeQueue().length === 0) {
            <div class="p-8 text-center text-slate-500 text-sm">
              No hay salidas VES pendientes o parciales por pagar.
            </div>
          } @else {
            <div class="divide-y divide-slate-200">
              @for (item of activeQueue(); track item.disbursement_id) {
                <div
                  class="p-4 hover:bg-slate-50 transition cursor-pointer"
                  [ngClass]="{
                    'bg-amber-50/70 ring-1 ring-inset ring-amber-300':
                      selectedDisbursementId() === item.disbursement_id
                  }"
                  (click)="selectItem(item)"
                >
                  <div class="flex flex-wrap items-start justify-between gap-3">
                    <div class="space-y-1.5">
                      <div class="flex flex-wrap items-center gap-2">
                        <span class="font-semibold text-slate-800 font-mono text-sm">
                          {{ item.operation_code }}
                        </span>
                        <span
                          class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold"
                          [ngClass]="{
                            'bg-amber-100 text-amber-800': item.status === 'PENDING',
                            'bg-blue-100 text-blue-800': item.status === 'PARTIAL'
                          }"
                        >
                          {{ getDisbursementStatusLabel(item.status) }}
                        </span>
                        @if (item.all_payments_confirmed) {
                          <span class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold bg-emerald-100 text-emerald-800">
                            ✅ Confirmado en banco
                          </span>
                        } @else {
                          <span class="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold bg-rose-100 text-rose-800">
                            ⏳ Pendiente de confirmar
                          </span>
                        }
                      </div>

                      <div class="text-xs text-slate-700">
                        <span class="font-semibold text-slate-600">Cuenta origen:</span>
                        {{ item.origin_accounts_summary }}
                      </div>

                      <div class="text-xs text-slate-500">
                        Fecha: {{ item.operation_date }} · Método: {{ item.delivery_method }}
                        @if (item.client_name) {
                          · Cliente: {{ item.client_name }}
                        }
                      </div>

                      @if (beneficiarySummary(item); as benef) {
                        <div class="text-xs text-slate-600 bg-slate-100 rounded px-2 py-1 inline-block">
                          Beneficiario: {{ benef }}
                        </div>
                      }
                    </div>

                    <div class="text-right font-mono text-xs sm:text-sm space-y-0.5">
                      <div class="text-slate-600">
                        Solicitado:
                        <strong class="text-slate-900">
                          {{ item.requested_amount_dest | number: '1.2-4' }} VES
                        </strong>
                      </div>
                      <div class="text-emerald-700">
                        Pagado:
                        <strong>{{ item.executed_amount_dest | number: '1.2-4' }} VES</strong>
                      </div>
                      <div class="text-amber-700 font-semibold">
                        Restante: {{ item.pending_amount_dest | number: '1.2-4' }} VES
                      </div>
                    </div>
                  </div>
                </div>
              }
            </div>
          }
        </div>

        <!-- Formulario de Ejecución en VES -->
        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-4 h-fit">
          <h2 class="text-lg font-semibold text-slate-800">Ejecutar Pago en VES</h2>

          @if (selectedItem(); as selected) {
            <div class="p-3 rounded-lg bg-slate-50 border border-slate-200 text-xs space-y-1.5">
              <div class="font-semibold text-slate-800 font-mono">
                {{ selected.operation_code }} → VES
              </div>
              <div class="text-slate-600">
                <strong>Origen:</strong> {{ selected.origin_accounts_summary }}
              </div>
              <div class="flex justify-between text-slate-600">
                <span>Solicitado:</span>
                <span class="font-mono">{{ selected.requested_amount_dest | number: '1.2-4' }} VES</span>
              </div>
              <div class="flex justify-between text-emerald-700">
                <span>Pagado acumulado:</span>
                <span class="font-mono">{{ selected.executed_amount_dest | number: '1.2-4' }} VES</span>
              </div>
              <div class="flex justify-between text-amber-800 font-semibold">
                <span>Saldo pendiente:</span>
                <span class="font-mono">{{ selected.pending_amount_dest | number: '1.2-4' }} VES</span>
              </div>
            </div>

            @if (!selected.all_payments_confirmed) {
              <div class="p-3 rounded-lg bg-rose-50 border border-rose-200 text-rose-800 text-xs space-y-2">
                <p class="font-semibold">
                  ⏳ Pago origen pendiente de confirmación bancaria.
                </p>
                <p>
                  Por seguridad, no se puede liberar el envío en VES hasta que Control o Administración confirme la recepción del dinero (✅).
                </p>
                @if (canOverride()) {
                  <label class="flex items-center gap-2 pt-1 cursor-pointer">
                    <input
                      type="checkbox"
                      [ngModel]="overrideUnverified()"
                      (ngModelChange)="overrideUnverified.set($event)"
                      name="overrideUnverified"
                    />
                    <span class="font-semibold">Autorizar pago sin confirmación ✅ (Admin/Control)</span>
                  </label>
                  @if (overrideUnverified()) {
                    <input
                      type="text"
                      [ngModel]="overrideReason()"
                      (ngModelChange)="overrideReason.set($event)"
                      name="overrideReason"
                      placeholder="Motivo obligatorio de autorización"
                      class="w-full rounded border border-rose-300 bg-white px-2 py-1 text-xs"
                    />
                  }
                }
              </div>
            }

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
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
                >
                  <option value="">Seleccionar cuenta VES...</option>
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
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm font-mono"
                />
              </div>

              <div>
                <label for="bs-date" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha de Ejecución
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
                <label for="bs-notes" class="block text-sm font-medium text-slate-700 mb-1">
                  Referencia Bancaria / Pago Móvil
                </label>
                <input
                  id="bs-notes"
                  type="text"
                  [ngModel]="payoutNotes()"
                  (ngModelChange)="payoutNotes.set($event)"
                  name="payoutNotes"
                  placeholder="Ej. Pago Móvil BDV Ref 008455828367"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div class="pt-2 border-t border-slate-200 space-y-2">
                <label for="bs-fee" class="block text-sm font-medium text-slate-700">
                  Comisión Bancaria Exacta en VES (Opcional)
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
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm font-mono"
                />
              </div>

              <button
                type="submit"
                [disabled]="saving() || (!selected.all_payments_confirmed && !overrideUnverified())"
                class="w-full bg-amber-600 hover:bg-amber-700 text-white font-semibold py-2.5 rounded-lg text-sm transition disabled:opacity-50"
              >
                {{ saving() ? 'Registrando pago...' : 'Confirmar Pago VES' }}
              </button>
            </form>
          } @else {
            <div class="p-6 rounded-lg bg-slate-50 border border-dashed border-slate-300 text-center text-sm text-slate-500">
              Selecciona una salida de la cola izquierda para registrar un pago total o parcial en VES.
            </div>
          }
        </div>
      </div>

      <!-- Registro de egresos en Bs -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-6 space-y-4">
        <div>
          <h2 class="text-lg font-semibold text-slate-800">Registrar Egreso en Bs</h2>
          <p class="text-sm text-slate-500">
            Registra recargas, delivery, sueldos en Bs (indicando el empleado), diferencias, préstamos o pagos solicitados.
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
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm font-mono"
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
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              <option value="">Seleccionar cuenta VES...</option>
              @for (oa of vesOwnerAccounts(); track oa.id) {
                <option [value]="oa.id">{{ oa.account_name }} — {{ oa.owner_name }}</option>
              }
            </select>
          </div>

          <div>
            <label for="outflow-employee" class="block text-sm font-medium text-slate-700 mb-1">
              Empleado (Opcional, para sueldos/avances)
            </label>
            <input
              id="outflow-employee"
              type="text"
              [ngModel]="outflowEmployeeName()"
              (ngModelChange)="outflowEmployeeName.set($event)"
              name="outflowEmployeeName"
              placeholder="Ej. Gleidy, José, Robert"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="outflow-date" class="block text-sm font-medium text-slate-700 mb-1">
              Fecha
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
            <label for="outflow-notes" class="block text-sm font-medium text-slate-700 mb-1">
              Detalle / Comentario obligatorio
            </label>
            <input
              id="outflow-notes"
              type="text"
              [ngModel]="outflowNotes()"
              (ngModelChange)="outflowNotes.set($event)"
              name="outflowNotes"
              required
              placeholder="Ej. Pago quincena Gleidy / Recarga Digitel"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div class="md:col-span-3 flex justify-end">
            <button
              type="submit"
              [disabled]="savingOutflow()"
              class="px-5 py-2.5 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-semibold transition disabled:opacity-50"
            >
              {{ savingOutflow() ? 'Registrando salida...' : 'Registrar Salida en Bs' }}
            </button>
          </div>
        </form>
      </div>

      <!-- Historial de salidas del Operador Bs -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 class="font-semibold text-slate-800">Historial de Préstamos, Pagos Solicitados y Salidas (VES)</h2>
            <p class="text-xs text-slate-500">
              Incluye todas las categorías de salida Bs y permite localizar registros mal clasificados.
            </p>
          </div>
          <div class="flex items-center gap-2">
            <label for="outflow-history-category" class="sr-only">Filtrar historial por categoría</label>
            <select
              id="outflow-history-category"
              [value]="selectedOutflowCategory()"
              (change)="onOutflowCategoryChange($event)"
              [disabled]="outflowHistoryLoading()"
              class="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700 disabled:opacity-50"
            >
              <option value="ALL">Todas las categorías</option>
              @for (category of outflowCategories; track category) {
                <option [value]="category">{{ getCashCategoryLabel(category) }}</option>
              }
            </select>
            <span class="text-xs text-slate-500">{{ recentOutflows().length }} registros</span>
          </div>
        </div>

        @if (outflowHistoryError()) {
          <p class="mx-5 mt-4 rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">
            {{ outflowHistoryError() }}
          </p>
        }

        @if (outflowHistoryLoading() && recentOutflows().length === 0) {
          <div class="p-6 text-center text-sm text-slate-500">Cargando historial completo...</div>
        } @else if (recentOutflows().length === 0 && !outflowHistoryError()) {
          <div class="p-6 text-center text-sm text-slate-500">
            No hay salidas registradas para la categoría seleccionada.
          </div>
        } @else if (recentOutflows().length > 0) {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 border-b border-slate-200 text-xs">
                <tr>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Categoría</th>
                  <th class="px-4 py-3">Empleado</th>
                  <th class="px-4 py-3 text-right">Monto (VES)</th>
                  <th class="px-4 py-3">Comentario</th>
                  <th class="px-4 py-3">Estado</th>
                  @if (canOverride()) {
                    <th class="px-4 py-3 text-right">Acciones</th>
                  }
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-200">
                @for (entry of recentOutflows(); track entry.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 text-xs text-slate-600 whitespace-nowrap">{{ entry.operation_date }}</td>
                    <td class="px-4 py-3 text-xs font-medium text-slate-800">{{ getCashCategoryLabel(entry.category) }}</td>
                    <td class="px-4 py-3 text-xs text-slate-700">{{ entry.employee_name || '—' }}</td>
                    <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800">
                      {{ entry.amount | number: '1.2-4' }} VES
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-600 max-w-xs truncate">{{ entry.notes || '—' }}</td>
                    <td class="px-4 py-3 text-xs">
                      @if (entry.entry_status === 'REVERSED' || entry.entry_status === 'REVERSAL_ENTRY') {
                        <span class="px-2 py-0.5 rounded-full bg-slate-200 text-slate-700 font-semibold">
                          Reversada
                        </span>
                      } @else {
                        <span class="px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-800 font-semibold">
                          Activa
                        </span>
                      }
                    </td>
                    @if (canOverride()) {
                      <td class="px-4 py-3 text-right">
                        @if (entry.entry_status === 'ACTIVE') {
                          <a
                            [routerLink]="['/caja']"
                            [queryParams]="{ editEntryId: entry.id }"
                            class="inline-flex px-2.5 py-1 rounded-md bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-medium"
                          >
                            Corregir
                          </a>
                        } @else {
                          <span class="text-xs text-slate-400">—</span>
                        }
                      </td>
                    }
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
export class OperadorBsComponent implements OnInit {
  private supabase = inject(SupabaseService);

  readonly getCashCategoryLabel = getCashCategoryLabel;
  readonly getDisbursementStatusLabel = getDisbursementStatusLabel;

  readonly outflowCategories: readonly BsOutflowCategory[] = BS_OUTFLOW_CATEGORIES;

  readonly queueItems = signal<DisbursementQueueItem[]>([]);
  readonly ownerAccounts = signal<OwnerAccount[]>([]);
  readonly recentOutflows = signal<CashLedgerEntry[]>([]);
  readonly selectedOutflowCategory = signal<'ALL' | BsOutflowCategory>('ALL');
  readonly outflowHistoryLoading = signal(false);
  readonly outflowHistoryError = signal('');
  readonly selectedDisbursementId = signal<string | null>(null);

  readonly payoutOwnerAccountId = signal<string>('');
  readonly payoutAmount = signal<number>(0);
  readonly operationDate = signal<string>(getTodayIsoDate());
  readonly payoutNotes = signal<string>('');
  readonly bankFeeAmount = signal<number>(0);
  readonly overrideUnverified = signal<boolean>(false);
  readonly overrideReason = signal<string>('');

  readonly outflowCategory = signal<BsOutflowCategory>('RECARGA_SALDO');
  readonly outflowAmount = signal<number>(0);
  readonly outflowOwnerAccountId = signal<string>('');
  readonly outflowEmployeeName = signal<string>('');
  readonly outflowDate = signal<string>(getTodayIsoDate());
  readonly outflowNotes = signal<string>('');

  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly savingOutflow = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  readonly canOverride = computed(() => {
    const role = this.supabase.currentProfile()?.role;
    return role === 'admin' || role === 'operador_control';
  });

  readonly activeQueue = computed(() =>
    this.queueItems().filter(
      (item) => item.dest_currency === 'VES' && (item.status === 'PENDING' || item.status === 'PARTIAL')
    )
  );

  readonly selectedItem = computed(() => {
    const id = this.selectedDisbursementId();
    if (!id) return null;
    return this.activeQueue().find((item) => item.disbursement_id === id) ?? null;
  });

  readonly vesOwnerAccounts = computed(() =>
    this.ownerAccounts().filter((oa) => oa.is_active && oa.account_code === 'VES')
  );

  async ngOnInit(): Promise<void> {
    await this.loadQueue();
  }

  async loadQueue(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');
    const outflowHistoryRequest = this.loadOutflowHistory();

    const [queueRes, ownersRes] = await Promise.all([
      this.supabase.getDisbursementQueue({ destCurrency: 'VES', onlyPending: true, limit: 150 }),
      this.supabase.getOwnerAccounts(),
    ]);

    this.loading.set(false);

    if (queueRes.error) {
      this.errorMessage.set(`Error cargando cola VES: ${queueRes.error.message}`);
      await outflowHistoryRequest;
      return;
    }

    this.queueItems.set(queueRes.data ?? []);
    this.ownerAccounts.set(ownersRes.data ?? []);

    const active = this.activeQueue();
    if (active.length > 0) {
      const current = this.selectedItem();
      if (!current) {
        this.selectItem(active[0]);
      }
    } else {
      this.selectedDisbursementId.set(null);
    }

    await outflowHistoryRequest;
  }

  async loadOutflowHistory(): Promise<void> {
    this.outflowHistoryLoading.set(true);
    this.outflowHistoryError.set('');
    this.recentOutflows.set([]);
    const selectedCategory = this.selectedOutflowCategory();
    const categories =
      selectedCategory === 'ALL' ? [...this.outflowCategories] : [selectedCategory];

    try {
      const { data, error } = await this.supabase.getAllCashLedger({
        accountCode: 'VES',
        categories,
        includeReversed: true,
      });
      if (error) {
        this.outflowHistoryError.set(`Error cargando el historial de salidas: ${error.message}`);
        return;
      }

      this.recentOutflows.set(
        (data ?? []).filter((entry) => entry.entry_status !== 'REVERSAL_ENTRY')
      );
    } catch (error: unknown) {
      this.outflowHistoryError.set(
        `Error cargando el historial de salidas: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.outflowHistoryLoading.set(false);
    }
  }

  onOutflowCategoryChange(event: Event): void {
    const value = (event.target as HTMLSelectElement).value;
    const category = this.outflowCategories.find((item) => item === value);
    this.selectedOutflowCategory.set(category ?? 'ALL');
    void this.loadOutflowHistory();
  }

  selectItem(item: DisbursementQueueItem): void {
    this.selectedDisbursementId.set(item.disbursement_id);
    this.payoutAmount.set(Number(item.pending_amount_dest));
    this.payoutNotes.set('');
    this.bankFeeAmount.set(0);
    this.overrideUnverified.set(false);
    this.overrideReason.set('');
    this.errorMessage.set('');
    this.successMessage.set('');
  }

  beneficiarySummary(item: DisbursementQueueItem): string {
    const info = item.beneficiary_info ?? {};
    const parts = [info['name'], info['account_or_phone'], info['bank']]
      .map((v) => (typeof v === 'string' ? v.trim() : ''))
      .filter((v) => v.length > 0);
    return parts.join(' · ');
  }

  async submitPayout(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    const item = this.selectedItem();
    if (!item) {
      this.errorMessage.set('Selecciona una salida de la cola para registrar el pago.');
      return;
    }

    if (!item.all_payments_confirmed && !this.overrideUnverified()) {
      this.errorMessage.set(
        'El pago origen aún está pendiente de confirmación bancaria (⏳). Espera confirmación de Control.'
      );
      return;
    }

    if (this.overrideUnverified() && !this.overrideReason().trim()) {
      this.errorMessage.set('Debes indicar el motivo para autorizar un pago sin confirmación.');
      return;
    }

    const ownerAccountId = this.payoutOwnerAccountId();
    if (!ownerAccountId) {
      this.errorMessage.set('Selecciona la cuenta VES desde donde realizas el pago.');
      return;
    }

    const amount = Number(this.payoutAmount());
    if (!Number.isFinite(amount) || amount <= 0) {
      this.errorMessage.set('El monto pagado debe ser mayor que cero.');
      return;
    }

    const fee = Number(this.bankFeeAmount()) || 0;
    if (fee < 0) {
      this.errorMessage.set('La comisión bancaria no puede ser negativa.');
      return;
    }

    this.saving.set(true);
    const { data, error } = await this.supabase.executeDisbursement({
      p_disbursement_id: item.disbursement_id,
      p_paid_from_currency: 'VES',
      p_paid_from_owner_account_id: ownerAccountId,
      p_debited_amount: amount,
      p_delivered_amount: amount,
      p_execution_date: this.operationDate(),
      p_bank_or_blockchain_ref: this.payoutNotes().trim() || null,
      p_fee_amount: fee,
      p_fee_currency: fee > 0 ? 'VES' : null,
      p_override_unverified: this.overrideUnverified(),
      p_override_reason: this.overrideUnverified() ? this.overrideReason().trim() : null,
      p_idempotency_key: generateIdempotencyKey(),
    });
    this.saving.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar el pago en VES.');
      return;
    }

    this.successMessage.set(
      `Pago de ${data.delivered_amount} VES registrado correctamente para ${item.operation_code}.`
    );
    await this.loadQueue();
  }

  async submitOutflow(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    const ownerAccountId = this.outflowOwnerAccountId();
    if (!ownerAccountId) {
      this.errorMessage.set('Selecciona una cuenta VES para el egreso.');
      return;
    }

    const amount = Number(this.outflowAmount());
    if (!Number.isFinite(amount) || amount <= 0) {
      this.errorMessage.set('El monto de salida debe ser mayor que cero.');
      return;
    }

    const notes = this.outflowNotes().trim();
    if (!notes) {
      this.errorMessage.set('El comentario es obligatorio para registrar el egreso.');
      return;
    }

    this.savingOutflow.set(true);
    const { data, error } = await this.supabase.registerOperatingOutflow({
      p_operation_date: this.outflowDate(),
      p_cutoff_period: getCurrentCutoffPeriod(),
      p_currency_code: 'VES',
      p_owner_account_id: ownerAccountId,
      p_category: this.outflowCategory(),
      p_amount: amount,
      p_notes: notes,
      p_employee_name: this.outflowEmployeeName().trim() || null,
      p_idempotency_key: generateIdempotencyKey(),
    });
    this.savingOutflow.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar la salida en Bs.');
      return;
    }

    this.successMessage.set(
      `Egreso (${getCashCategoryLabel(this.outflowCategory())}) por ${amount} VES registrado correctamente.`
    );
    this.outflowAmount.set(0);
    this.outflowEmployeeName.set('');
    this.outflowNotes.set('');
    await this.loadQueue();
  }
}
