import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { BinanceAccount, VesOperation } from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-monedas',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <!-- Header -->
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 class="text-2xl font-bold text-slate-900">Gestión de Monedas (Recibir / Enviar)</h1>
          <p class="text-sm text-slate-600 mt-0.5">
            Administra el catálogo de monedas habilitadas como <strong>Moneda Origen (Recibida)</strong> y
            <strong>Moneda Destino (A Entregar)</strong>. Todos los cambios quedan registrados en Auditoría.
          </p>
        </div>
        <button
          type="button"
          (click)="loadAccounts()"
          [disabled]="loading()"
          class="px-3.5 py-2 rounded-lg border border-slate-300 bg-white hover:bg-slate-50 text-sm font-medium text-slate-700 disabled:opacity-50"
        >
          {{ loading() ? 'Cargando...' : 'Actualizar' }}
        </button>
      </div>

      <!-- Alerts -->
      @if (successMessage()) {
        <div class="p-3 rounded-lg bg-emerald-50 border border-emerald-200 text-emerald-800 text-sm flex items-center justify-between">
          <span>{{ successMessage() }}</span>
          <button type="button" (click)="successMessage.set('')" class="text-xs font-semibold underline ml-3">Cerrar</button>
        </div>
      }
      @if (errorMessage()) {
        <div class="p-3 rounded-lg bg-red-50 border border-red-200 text-red-800 text-sm flex items-center justify-between">
          <span>{{ errorMessage() }}</span>
          <button type="button" (click)="errorMessage.set('')" class="text-xs font-semibold underline ml-3">Cerrar</button>
        </div>
      }

      <!-- Crear Nueva Moneda -->
      <section class="bg-white border border-slate-200 rounded-xl p-5 shadow-sm space-y-4">
        <h2 class="text-base font-semibold text-slate-900">Agregar Nueva Moneda</h2>
        <form (ngSubmit)="createCurrency()" class="grid grid-cols-1 md:grid-cols-6 gap-3 items-end">
          <div>
            <label for="new-code" class="block text-xs font-semibold text-slate-700 mb-1">Código *</label>
            <input
              id="new-code"
              type="text"
              [ngModel]="newCode()"
              (ngModelChange)="newCode.set($event)"
              name="newCode"
              placeholder="Ej: USD-ZELLE"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm uppercase"
            />
          </div>

          <div class="md:col-span-2">
            <label for="new-name" class="block text-xs font-semibold text-slate-700 mb-1">Nombre descriptivo *</label>
            <input
              id="new-name"
              type="text"
              [ngModel]="newName()"
              (ngModelChange)="newName.set($event)"
              name="newName"
              placeholder="Ej: Dólares Zelle (USD-ZELLE)"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div>
            <label for="new-ves-op" class="block text-xs font-semibold text-slate-700 mb-1">Operación VES</label>
            <select
              id="new-ves-op"
              [ngModel]="newVesOperation()"
              (ngModelChange)="newVesOperation.set($event)"
              name="newVesOperation"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm bg-white"
            >
              <option value="MULTIPLY">Multiplicar (×)</option>
              <option value="DIVIDE">Dividir (÷)</option>
            </select>
          </div>

          <div>
            <label for="new-usdt-rate" class="block text-xs font-semibold text-slate-700 mb-1">Tasa Base USDT *</label>
            <input
              id="new-usdt-rate"
              type="number"
              step="0.0001"
              min="0.0001"
              [ngModel]="newDefaultUsdtRate()"
              (ngModelChange)="newDefaultUsdtRate.set(+$event)"
              name="newDefaultUsdtRate"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
            />
          </div>

          <div class="flex flex-col gap-1.5">
            <label class="inline-flex items-center gap-2 text-xs font-medium text-slate-700 cursor-pointer">
              <input
                type="checkbox"
                [ngModel]="newCanReceive()"
                (ngModelChange)="newCanReceive.set($event)"
                name="newCanReceive"
                class="rounded border-slate-300 text-amber-600 focus:ring-amber-500"
              />
              <span>Se recibe (Origen)</span>
            </label>
            <label class="inline-flex items-center gap-2 text-xs font-medium text-slate-700 cursor-pointer">
              <input
                type="checkbox"
                [ngModel]="newCanSend()"
                (ngModelChange)="newCanSend.set($event)"
                name="newCanSend"
                class="rounded border-slate-300 text-amber-600 focus:ring-amber-500"
              />
              <span>Se envía (Destino)</span>
            </label>
          </div>

          <div class="md:col-span-6 flex justify-end">
            <button
              type="submit"
              [disabled]="savingNew()"
              class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold disabled:opacity-50"
            >
              {{ savingNew() ? 'Guardando...' : 'Agregar Moneda' }}
            </button>
          </div>
        </form>
      </section>

      <!-- Tabla de Monedas -->
      <section class="bg-white border border-slate-200 rounded-xl shadow-sm overflow-hidden">
        <div class="p-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div class="flex items-center gap-2">
            <span class="text-sm font-semibold text-slate-900">Catálogo de Monedas ({{ filteredAccounts().length }})</span>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <input
              type="text"
              aria-label="Buscar moneda por código o nombre"
              [ngModel]="searchTerm()"
              (ngModelChange)="searchTerm.set($event)"
              placeholder="Buscar por código o nombre..."
              class="rounded-lg border border-slate-300 px-3 py-1.5 text-sm w-56"
            />
            <select
              aria-label="Filtrar monedas por estado"
              [ngModel]="statusFilter()"
              (ngModelChange)="statusFilter.set($event)"
              class="rounded-lg border border-slate-300 px-3 py-1.5 text-sm bg-white"
            >
              <option value="ALL">Todas</option>
              <option value="ACTIVE">Solo activas</option>
              <option value="INACTIVE">Solo inactivas</option>
            </select>
          </div>
        </div>

        <div class="overflow-x-auto">
          <table class="w-full text-left border-collapse text-sm">
            <thead>
              <tr class="bg-slate-50 border-b border-slate-200 text-xs font-semibold text-slate-600 uppercase">
                <th class="px-4 py-3">Código</th>
                <th class="px-4 py-3">Nombre</th>
                <th class="px-4 py-3">Op. VES</th>
                <th class="px-4 py-3 text-right">Tasa Base USDT</th>
                <th class="px-4 py-3 text-center">Recibir (Origen)</th>
                <th class="px-4 py-3 text-center">Enviar (Destino)</th>
                <th class="px-4 py-3 text-center">Estado</th>
                <th class="px-4 py-3 text-right">Acciones</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-100">
              @for (acc of filteredAccounts(); track acc.code) {
                <tr class="hover:bg-slate-50/70" [class.opacity-60]="!acc.is_active">
                  <td class="px-4 py-3 font-mono font-bold text-slate-900">{{ acc.code }}</td>

                  <td class="px-4 py-3">
                    @if (editingCode() === acc.code) {
                      <input
                        type="text"
                        aria-label="Editar nombre de moneda"
                        [ngModel]="editName()"
                        (ngModelChange)="editName.set($event)"
                        class="w-full rounded-lg border border-amber-400 px-2.5 py-1 text-sm"
                      />
                    } @else {
                      <span class="text-slate-800 font-medium">{{ acc.name }}</span>
                    }
                  </td>

                  <td class="px-4 py-3">
                    @if (editingCode() === acc.code) {
                      <select
                        aria-label="Editar operación VES"
                        [ngModel]="editVesOperation()"
                        (ngModelChange)="editVesOperation.set($event)"
                        class="rounded-lg border border-amber-400 px-2 py-1 text-xs bg-white"
                      >
                        <option value="MULTIPLY">Multiplicar (×)</option>
                        <option value="DIVIDE">Dividir (÷)</option>
                      </select>
                    } @else {
                      <span class="inline-flex px-2 py-0.5 rounded text-xs font-semibold bg-slate-100 text-slate-700">
                        {{ acc.ves_operation === 'DIVIDE' ? 'Dividir (÷)' : 'Multiplicar (×)' }}
                      </span>
                    }
                  </td>

                  <td class="px-4 py-3 text-right font-mono">
                    @if (editingCode() === acc.code) {
                      <input
                        type="number"
                        step="0.0001"
                        min="0.0001"
                        aria-label="Editar tasa base USDT"
                        [ngModel]="editDefaultUsdtRate()"
                        (ngModelChange)="editDefaultUsdtRate.set(+$event)"
                        class="w-28 rounded-lg border border-amber-400 px-2 py-1 text-sm text-right"
                      />
                    } @else {
                      <span>{{ acc.default_usdt_rate | number: '1.2-4' }}</span>
                    }
                  </td>

                  <td class="px-4 py-3 text-center">
                    <button
                      type="button"
                      [disabled]="busyCode() === acc.code"
                      (click)="toggleFlag(acc, 'can_receive')"
                      class="px-2.5 py-1 rounded-full text-xs font-semibold transition disabled:opacity-50"
                      [ngClass]="
                        acc.can_receive
                          ? 'bg-emerald-100 text-emerald-800 hover:bg-emerald-200'
                          : 'bg-slate-100 text-slate-500 hover:bg-slate-200'
                      "
                    >
                      {{ acc.can_receive ? 'Sí Recibe' : 'No Recibe' }}
                    </button>
                  </td>

                  <td class="px-4 py-3 text-center">
                    <button
                      type="button"
                      [disabled]="busyCode() === acc.code"
                      (click)="toggleFlag(acc, 'can_send')"
                      class="px-2.5 py-1 rounded-full text-xs font-semibold transition disabled:opacity-50"
                      [ngClass]="
                        acc.can_send
                          ? 'bg-blue-100 text-blue-800 hover:bg-blue-200'
                          : 'bg-slate-100 text-slate-500 hover:bg-slate-200'
                      "
                    >
                      {{ acc.can_send ? 'Sí Envía' : 'No Envía' }}
                    </button>
                  </td>

                  <td class="px-4 py-3 text-center">
                    <button
                      type="button"
                      [disabled]="busyCode() === acc.code"
                      (click)="toggleFlag(acc, 'is_active')"
                      class="px-2.5 py-1 rounded-full text-xs font-semibold transition disabled:opacity-50"
                      [ngClass]="
                        acc.is_active
                          ? 'bg-amber-100 text-amber-800 hover:bg-amber-200'
                          : 'bg-red-100 text-red-700 hover:bg-red-200'
                      "
                    >
                      {{ acc.is_active ? 'Activa' : 'Inactiva' }}
                    </button>
                  </td>

                  <td class="px-4 py-3 text-right whitespace-nowrap">
                    @if (editingCode() === acc.code) {
                      <div class="inline-flex items-center gap-1.5">
                        <button
                          type="button"
                          [disabled]="busyCode() === acc.code"
                          (click)="saveEdit(acc.code)"
                          class="px-2.5 py-1 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-xs font-semibold disabled:opacity-50"
                        >
                          Guardar
                        </button>
                        <button
                          type="button"
                          (click)="cancelEdit()"
                          class="px-2.5 py-1 rounded-lg border border-slate-300 hover:bg-slate-100 text-slate-700 text-xs font-medium"
                        >
                          Cancelar
                        </button>
                      </div>
                    } @else {
                      <button
                        type="button"
                        (click)="startEdit(acc)"
                        class="px-2.5 py-1 rounded-lg border border-slate-300 hover:bg-slate-100 text-slate-700 text-xs font-medium"
                      >
                        Editar
                      </button>
                    }
                  </td>
                </tr>
              } @empty {
                <tr>
                  <td colspan="8" class="px-4 py-8 text-center text-slate-500 text-sm">
                    {{ loading() ? 'Cargando monedas...' : 'No se encontraron monedas bajo este filtro.' }}
                  </td>
                </tr>
              }
            </tbody>
          </table>
        </div>
      </section>
    </div>
  `,
})
export class MonedasComponent implements OnInit {
  private readonly supabase = inject(SupabaseService);

  readonly accounts = signal<BinanceAccount[]>([]);
  readonly loading = signal(false);
  readonly savingNew = signal(false);
  readonly busyCode = signal<string | null>(null);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  readonly searchTerm = signal('');
  readonly statusFilter = signal<'ALL' | 'ACTIVE' | 'INACTIVE'>('ALL');

  // Formulario nueva moneda
  readonly newCode = signal('');
  readonly newName = signal('');
  readonly newVesOperation = signal<VesOperation>('MULTIPLY');
  readonly newDefaultUsdtRate = signal(1);
  readonly newCanReceive = signal(true);
  readonly newCanSend = signal(true);

  // Edición en línea
  readonly editingCode = signal<string | null>(null);
  readonly editName = signal('');
  readonly editVesOperation = signal<VesOperation>('MULTIPLY');
  readonly editDefaultUsdtRate = signal(1);

  readonly filteredAccounts = computed(() => {
    const term = this.searchTerm().trim().toLowerCase();
    const status = this.statusFilter();
    return this.accounts().filter((acc) => {
      if (status === 'ACTIVE' && !acc.is_active) return false;
      if (status === 'INACTIVE' && acc.is_active) return false;
      if (!term) return true;
      return (
        acc.code.toLowerCase().includes(term) ||
        acc.name.toLowerCase().includes(term)
      );
    });
  });

  async ngOnInit(): Promise<void> {
    await this.loadAccounts();
  }

  async loadAccounts(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');
    const { data, error } = await this.supabase.getAllBinanceAccounts();
    this.loading.set(false);
    if (error) {
      this.errorMessage.set(`Error al cargar monedas: ${error.message}`);
      return;
    }
    this.accounts.set(data ?? []);
  }

  async createCurrency(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');
    const code = this.newCode().trim().toUpperCase();
    const name = this.newName().trim();
    const rate = Number(this.newDefaultUsdtRate());

    if (!code) {
      this.errorMessage.set('El código de la moneda es obligatorio.');
      return;
    }
    if (!name) {
      this.errorMessage.set('El nombre descriptivo de la moneda es obligatorio.');
      return;
    }
    if (!Number.isFinite(rate) || rate <= 0) {
      this.errorMessage.set('La tasa base USDT debe ser mayor que cero.');
      return;
    }
    if (this.accounts().some((a) => a.code.toUpperCase() === code)) {
      this.errorMessage.set(`Ya existe una moneda con el código ${code}.`);
      return;
    }

    this.savingNew.set(true);
    const { data, error } = await this.supabase.createBinanceAccount({
      code,
      name,
      ves_operation: this.newVesOperation(),
      default_usdt_rate: rate,
      is_active: true,
      can_receive: this.newCanReceive(),
      can_send: this.newCanSend(),
    });
    this.savingNew.set(false);

    if (error || !data) {
      this.errorMessage.set(`No se pudo crear la moneda: ${error?.message ?? 'Error desconocido'}`);
      return;
    }

    this.accounts.update((list) => [...list, data].sort((a, b) => a.code.localeCompare(b.code)));
    this.newCode.set('');
    this.newName.set('');
    this.newVesOperation.set('MULTIPLY');
    this.newDefaultUsdtRate.set(1);
    this.newCanReceive.set(true);
    this.newCanSend.set(true);
    this.successMessage.set(`Moneda ${data.code} creada exitosamente.`);
  }

  startEdit(acc: BinanceAccount): void {
    this.editingCode.set(acc.code);
    this.editName.set(acc.name);
    this.editVesOperation.set(acc.ves_operation);
    this.editDefaultUsdtRate.set(acc.default_usdt_rate);
    this.errorMessage.set('');
  }

  cancelEdit(): void {
    this.editingCode.set(null);
  }

  async saveEdit(code: string): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');
    const name = this.editName().trim();
    const rate = Number(this.editDefaultUsdtRate());

    if (!name) {
      this.errorMessage.set('El nombre de la moneda no puede estar vacío.');
      return;
    }
    if (!Number.isFinite(rate) || rate <= 0) {
      this.errorMessage.set('La tasa base USDT debe ser mayor que cero.');
      return;
    }

    this.busyCode.set(code);
    const { data, error } = await this.supabase.updateBinanceAccount(code, {
      name,
      ves_operation: this.editVesOperation(),
      default_usdt_rate: rate,
    });
    this.busyCode.set(null);

    if (error || !data) {
      this.errorMessage.set(`No se pudo actualizar ${code}: ${error?.message ?? 'Error desconocido'}`);
      return;
    }

    this.accounts.update((list) => list.map((a) => (a.code === code ? data : a)));
    this.editingCode.set(null);
    this.successMessage.set(`Moneda ${code} actualizada correctamente.`);
  }

  async toggleFlag(
    acc: BinanceAccount,
    field: 'can_receive' | 'can_send' | 'is_active'
  ): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');
    const nextValue = !acc[field];

    this.busyCode.set(acc.code);
    const { data, error } = await this.supabase.updateBinanceAccount(acc.code, {
      [field]: nextValue,
    });
    this.busyCode.set(null);

    if (error || !data) {
      this.errorMessage.set(`No se pudo modificar ${acc.code}: ${error?.message ?? 'Error desconocido'}`);
      return;
    }

    this.accounts.update((list) => list.map((a) => (a.code === acc.code ? data : a)));
    const labelMap: Record<typeof field, string> = {
      can_receive: nextValue ? 'habilitada para Recibir (Origen)' : 'deshabilitada para Recibir (Origen)',
      can_send: nextValue ? 'habilitada para Enviar (Destino)' : 'deshabilitada para Enviar (Destino)',
      is_active: nextValue ? 'activada' : 'desactivada',
    };
    this.successMessage.set(`Moneda ${acc.code} ${labelMap[field]}.`);
  }
}
