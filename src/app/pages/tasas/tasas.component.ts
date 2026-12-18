import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  applyExcelRounding,
  BinanceAccount,
  DailyRate,
  getTodayIsoDate,
  RateBoardBarinasTier,
  RateBoardCountryConfig,
} from '../../models/accounting.models';
import { ExcelExportService } from '../../services/excel-export.service';
import { SupabaseService } from '../../services/supabase.service';

interface ComputedCountryRow {
  config: RateBoardCountryConfig;
  moneda: number | null;
  marginPct: number;
  bs: number;
  formula: number;
  tasa: number;
}

interface ComputedBarinasRow {
  tier: RateBoardBarinasTier;
  marginPct: number;
  bs: number;
  actualRate: number;
  tasa: number;
}

@Component({
  selector: 'app-tasas',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-6xl mx-auto p-4 sm:p-6 space-y-6">
      <!-- Encabezado y controles -->
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Tablero de Tasas del Día</h1>
          <p class="text-sm text-slate-500">
            @if (canEdit()) {
              Edita la tasa base en Bs, tasas de moneda y porcentajes; el cálculo se actualiza en vivo.
            } @else {
              Vista de solo lectura de las tasas vigentes del día.
            }
          </p>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <div class="flex items-center gap-2 bg-white border border-slate-300 rounded-lg px-3 py-1.5">
            <label for="rate-date" class="text-xs font-semibold text-slate-600">Fecha Tasa:</label>
            <input
              id="rate-date"
              type="date"
              [ngModel]="rateDate()"
              (ngModelChange)="rateDate.set($event)"
              [disabled]="!canEdit()"
              class="text-sm text-slate-800 bg-transparent focus:outline-none disabled:opacity-70"
            />
          </div>

          @if (canEdit()) {
            <button
              type="button"
              (click)="saveAllRates()"
              [disabled]="loading() || saving() || !auditReason().trim()"
              class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold transition disabled:opacity-50"
            >
              {{ saving() ? 'Guardando...' : 'Guardar Tasas del Día' }}
            </button>
          }

          <button
            type="button"
            (click)="exportToExcel()"
            [disabled]="loading() || computedCountryRows().length === 0"
            class="px-3.5 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-medium transition disabled:opacity-50"
          >
            Exportar a Excel
          </button>

          <button
            type="button"
            (click)="loadAll()"
            [disabled]="loading()"
            class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
          >
            {{ loading() ? 'Cargando...' : 'Actualizar' }}
          </button>
        </div>
      </div>

      @if (canEdit()) {
        <div class="max-w-2xl">
          <label for="rate-audit-reason" class="block text-xs font-medium text-slate-700 mb-1">
            Motivo del cambio (obligatorio para auditoría)
          </label>
          <input
            id="rate-audit-reason"
            type="text"
            maxlength="500"
            [ngModel]="auditReason()"
            (ngModelChange)="auditReason.set($event)"
            class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
          />
        </div>
      }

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

      @if (loading() && computedCountryRows().length === 0) {
        <div class="bg-white rounded-xl border border-slate-200 p-8 text-center text-sm text-slate-500">
          Cargando tablero de tasas...
        </div>
      } @else if (computedCountryRows().length === 0) {
        <div class="bg-white rounded-xl border border-slate-200 p-8 text-center text-sm text-slate-500">
          No hay configuraciones de tasas registradas en el tablero.
        </div>
      } @else {
        <!-- TABLA SUPERIOR: PAÍSES -> BS -->
        <div class="bg-white rounded-xl shadow-sm border border-slate-300 overflow-hidden">
          <div class="overflow-x-auto">
            <table class="w-full text-sm border-collapse">
              <thead>
                <tr class="bg-[#9FC5E8] text-slate-900 font-bold border-b border-slate-400">
                  <th class="px-4 py-2.5 text-left border-r border-slate-300">País</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300">Moneda</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300">Porcentaje</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300">Bs</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300">Fórmula</th>
                  <th class="px-4 py-2.5 text-right">Tasa</th>
                </tr>
              </thead>
              <tbody>
                @for (row of computedCountryRows(); track row.config.id; let idx = $index) {
                  <tr
                    class="border-b border-slate-300"
                    [ngClass]="getRowBgClass(row.config.row_group)"
                  >
                    <!-- País -->
                    <td class="px-4 py-2 font-semibold text-slate-900 border-r border-slate-300">
                      {{ row.config.country_label }}
                      <span class="ml-1 text-[11px] font-normal text-slate-600">
                        ({{ row.config.account_code }})
                      </span>
                    </td>

                    <!-- Moneda -->
                    <td class="px-3 py-1.5 text-right border-r border-slate-300">
                      @if (row.config.row_group === 'DIRECT_BS') {
                        <span class="text-slate-500 font-medium">—</span>
                      } @else if (canEdit()) {
                        <input
                          type="number"
                          step="any"
                          [ngModel]="row.moneda"
                          (ngModelChange)="onCountryRateChange(row.config.account_code, $event)"
                          class="w-28 text-right rounded border border-slate-400 bg-white/90 px-2 py-1 text-sm font-medium text-slate-900 focus:outline-none focus:ring-2 focus:ring-amber-500"
                        />
                      } @else {
                        <span class="font-medium text-slate-900">
                          {{ row.moneda | number: '1.2-4' }}
                        </span>
                      }
                    </td>

                    <!-- Porcentaje -->
                    <td class="px-3 py-1.5 text-right border-r border-slate-300">
                      @if (canEdit()) {
                        <div class="inline-flex items-center gap-1">
                          <input
                            type="number"
                            step="0.01"
                            [ngModel]="toPercentDisplay(row.marginPct)"
                            (ngModelChange)="onCountryMarginChange(row.config.id, $event)"
                            class="w-20 text-right rounded border border-slate-400 bg-white/90 px-2 py-1 text-sm font-medium text-slate-900 focus:outline-none focus:ring-2 focus:ring-amber-500"
                          />
                          <span class="text-xs font-semibold text-slate-700">%</span>
                        </div>
                      } @else {
                        <span class="font-medium text-slate-900">
                          {{ row.marginPct * 100 | number: '1.0-2' }}%
                        </span>
                      }
                    </td>

                    <!-- Bs -->
                    <td class="px-3 py-1.5 text-right border-r border-slate-300">
                      @if (idx === 0 && canEdit()) {
                        <input
                          type="number"
                          step="any"
                          [ngModel]="bsRate()"
                          (ngModelChange)="onBsRateChange($event)"
                          class="w-28 text-right rounded border-2 border-blue-600 bg-white px-2 py-1 text-sm font-bold text-slate-900 focus:outline-none focus:ring-2 focus:ring-blue-500"
                        />
                      } @else {
                        <span class="font-medium text-slate-900">
                          {{ row.bs | number: '1.2-4' }}
                        </span>
                      }
                    </td>

                    <!-- Fórmula -->
                    <td class="px-4 py-2 text-right font-mono text-slate-800 border-r border-slate-300">
                      {{ row.formula | number: '1.2-4' }}
                    </td>

                    <!-- Tasa -->
                    <td class="px-4 py-2 text-right font-bold text-base text-slate-950">
                      {{ formatRate(row.tasa, row.config.decimals) }}
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        </div>

        <!-- TABLA INFERIOR: ESCALA BARINAS -->
        <div class="bg-white rounded-xl shadow-sm border border-slate-300 overflow-hidden max-w-4xl">
          <div class="overflow-x-auto">
            <table class="w-full text-sm border-collapse">
              <thead>
                <tr class="bg-[#CFE2F3] text-slate-900 font-bold border-b border-slate-400">
                  <th class="px-4 py-2.5 text-left border-r border-slate-300">(Tramo)</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300">Barinas</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300">Bs</th>
                  <th class="px-4 py-2.5 text-right border-r border-slate-300 bg-[#FFFF00]">
                    Tasa Actual
                  </th>
                  <th class="px-4 py-2.5 text-right">Tasa</th>
                </tr>
              </thead>
              <tbody>
                @for (row of computedBarinasRows(); track row.tier.id) {
                  <tr class="border-b border-slate-300">
                    <!-- Tramo -->
                    <td class="px-4 py-2 font-semibold text-slate-900 bg-cyan-100 border-r border-slate-300">
                      {{ row.tier.tier_label }}
                    </td>

                    <!-- Barinas (%) -->
                    <td class="px-3 py-1.5 text-right bg-cyan-100 border-r border-slate-300">
                      @if (canEdit()) {
                        <div class="inline-flex items-center gap-1">
                          <input
                            type="number"
                            step="0.01"
                            [ngModel]="toPercentDisplay(row.marginPct)"
                            (ngModelChange)="onBarinasMarginChange(row.tier.id, $event)"
                            class="w-20 text-right rounded border border-slate-400 bg-white/90 px-2 py-1 text-sm font-medium text-slate-900 focus:outline-none focus:ring-2 focus:ring-amber-500"
                          />
                          <span class="text-xs font-semibold text-slate-700">%</span>
                        </div>
                      } @else {
                        <span class="font-medium text-slate-900">
                          {{ row.marginPct * 100 | number: '1.0-2' }}%
                        </span>
                      }
                    </td>

                    <!-- Bs -->
                    <td class="px-4 py-2 text-right font-medium text-slate-900 bg-cyan-100 border-r border-slate-300">
                      {{ row.bs | number: '1.2-4' }}
                    </td>

                    <!-- Tasa Actual -->
                    <td class="px-3 py-1.5 text-right bg-[#FFFF00]/70 border-r border-slate-300">
                      @if (canEdit()) {
                        <input
                          type="number"
                          step="any"
                          [ngModel]="row.actualRate"
                          (ngModelChange)="onBarinasActualRateChange(row.tier.id, $event)"
                          class="w-28 text-right rounded border border-slate-400 bg-white/90 px-2 py-1 text-sm font-semibold text-slate-900 focus:outline-none focus:ring-2 focus:ring-amber-500"
                        />
                      } @else {
                        <span class="font-semibold text-slate-900">
                          {{ row.actualRate | number: '1.2-2' }}
                        </span>
                      }
                    </td>

                    <!-- Tasa Calculada -->
                    <td class="px-4 py-2 text-right font-bold text-base text-slate-950 bg-[#C9DAF8]">
                      {{ row.tasa | number: '1.2-2' }}
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        </div>
      }

      <!-- BLOQUE OPCIONAL: TASAS MANUALES ADICIONALES (/ USDT) SOLO PARA CANEDIT -->
      @if (canEdit() && extraAccounts().length > 0) {
        <div class="bg-white rounded-xl shadow-sm border border-slate-200 p-5 space-y-4">
          <div>
            <h2 class="text-base font-bold text-slate-800">
              Tasas Manuales Adicionales (/ USDT)
            </h2>
            <p class="text-xs text-slate-500">
              Actualiza manualmente la tasa diaria respecto a 1 USDT para monedas fuera del tablero principal (ej. ARS, EUR).
            </p>
          </div>

          <form
            (ngSubmit)="saveManualExtraRate()"
            class="grid grid-cols-1 sm:grid-cols-4 gap-3 items-end"
          >
            <div>
              <label for="extra-account" class="block text-xs font-medium text-slate-700 mb-1">
                Moneda / Cuenta
              </label>
              <select
                id="extra-account"
                [ngModel]="manualAccountCode()"
                (ngModelChange)="onManualAccountChange($event)"
                name="manualAccountCode"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-800"
              >
                @for (acc of extraAccounts(); track acc.code) {
                  <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                }
              </select>
            </div>

            <div>
              <label for="extra-rate" class="block text-xs font-medium text-slate-700 mb-1">
                Tasa por 1 USDT
              </label>
              <input
                id="extra-rate"
                type="number"
                step="any"
                [ngModel]="manualUsdtRate()"
                (ngModelChange)="manualUsdtRate.set(toSafeNumber($event))"
                name="manualUsdtRate"
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm text-slate-800"
              />
            </div>

            <div class="sm:col-span-2">
              <button
                type="submit"
                [disabled]="savingManual() || !manualAccountCode() || manualUsdtRate() <= 0 || !auditReason().trim()"
                class="px-4 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
              >
                {{ savingManual() ? 'Guardando...' : 'Guardar Tasa Adicional' }}
              </button>
            </div>
          </form>
        </div>
      }

      <!-- Historial de Tasas Guardadas (Auditoría) -->
      <div class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-5 py-3 border-b border-slate-200 flex items-center justify-between">
          <div>
            <h2 class="text-base font-bold text-slate-800">Historial de Tasas Guardadas (Auditoría)</h2>
            <p class="text-xs text-slate-500">
              Cada guardado registra una foto inmutable en la base de datos y queda trazado en la bitácora de Auditoría.
            </p>
          </div>
          <span class="text-xs font-medium text-slate-500">{{ snapshots().length }} registros</span>
        </div>

        @if (snapshots().length === 0) {
          <div class="p-6 text-center text-sm text-slate-500">
            Aún no hay guardados registrados en el historial. Presiona "Guardar Tasas del Día" para crear el primero.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 text-xs border-b border-slate-200">
                <tr>
                  <th class="px-4 py-2.5">Fecha Tasa</th>
                  <th class="px-4 py-2.5">Guardado el</th>
                  <th class="px-4 py-2.5 text-right">Tasa Bs (/ USDT)</th>
                  <th class="px-4 py-2.5">Resumen Países Guardados</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (snap of snapshots(); track snap.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-2.5 font-mono text-xs text-slate-700">{{ snap.rate_date }}</td>
                    <td class="px-4 py-2.5 text-xs text-slate-600">{{ snap.saved_at | date: 'dd/MM/yyyy HH:mm' }}</td>
                    <td class="px-4 py-2.5 text-right font-mono font-bold text-amber-700">
                      {{ snap.bs_rate | number: '1.2-2' }}
                    </td>
                    <td class="px-4 py-2.5 text-xs text-slate-600">
                      {{ formatSnapshotSummary(snap.countries_snapshot) }}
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
export class TasasComponent implements OnInit {
  private readonly supabase = inject(SupabaseService);
  private readonly excelExport = inject(ExcelExportService);

  readonly loading = signal(false);
  readonly saving = signal(false);
  readonly savingManual = signal(false);
  readonly errorMessage = signal<string | null>(null);
  readonly successMessage = signal<string | null>(null);
  readonly auditReason = signal('');

  readonly rateDate = signal<string>(getTodayIsoDate());
  readonly bsRate = signal<number>(0);

  readonly configs = signal<RateBoardCountryConfig[]>([]);
  readonly barinas = signal<RateBoardBarinasTier[]>([]);
  readonly accounts = signal<BinanceAccount[]>([]);
  readonly dailyRates = signal<DailyRate[]>([]);
  readonly snapshots = signal<
    Array<{
      id: string;
      rate_date: string;
      bs_rate: number;
      countries_snapshot: Array<{ account_code: string; margin_pct: number; usdt_rate: number | null }>;
      barinas_snapshot: Array<{ margin_pct: number; actual_rate: number }>;
      saved_at: string;
    }>
  >([]);

  readonly countryRatesMap = signal<Record<string, number>>({});
  readonly countryMarginsMap = signal<Record<string, number>>({});
  readonly barinasMarginsMap = signal<Record<string, number>>({});
  readonly barinasActualRatesMap = signal<Record<string, number>>({});

  readonly manualAccountCode = signal<string>('');
  readonly manualUsdtRate = signal<number>(0);

  readonly canEdit = computed(() => {
    const role = this.supabase.currentProfile()?.role;
    return role === 'admin' || role === 'operador_control';
  });

  readonly computedCountryRows = computed<ComputedCountryRow[]>(() => {
    const bs = this.bsRate();
    const ratesMap = this.countryRatesMap();
    const marginsMap = this.countryMarginsMap();

    return this.configs().map((config) => {
      const marginPct = marginsMap[config.id] ?? config.margin_pct;
      const isDirect = config.row_group === 'DIRECT_BS';
      const moneda = isDirect ? null : (ratesMap[config.account_code] ?? 0);

      let formula = 1 - marginPct;
      let rawTasa = 0;

      if (config.row_group === 'DIVISOR_LOCAL') {
        formula = 1 - marginPct;
        rawTasa = moneda && moneda > 0 ? (bs / moneda) * formula : 0;
      } else if (config.row_group === 'DIRECT_BS') {
        formula = 1 - marginPct;
        rawTasa = bs * formula;
      } else if (config.row_group === 'COLOMBIA_INVERTED') {
        formula = 1 + marginPct;
        rawTasa = bs > 0 && moneda ? (moneda / bs) * formula : 0;
      }

      const mode = config.row_group === 'COLOMBIA_INVERTED' ? 'ROUNDDOWN' : config.rounding_mode;
      const decimals = config.row_group === 'COLOMBIA_INVERTED' ? 3 : config.decimals;
      const tasa = applyExcelRounding(rawTasa, mode, decimals);

      return {
        config,
        moneda,
        marginPct,
        bs,
        formula,
        tasa,
      };
    });
  });

  readonly computedBarinasRows = computed<ComputedBarinasRow[]>(() => {
    const bs = this.bsRate();
    const marginsMap = this.barinasMarginsMap();
    const actualMap = this.barinasActualRatesMap();

    return this.barinas().map((tier) => {
      const marginPct = marginsMap[tier.id] ?? tier.margin_pct;
      const actualRate = actualMap[tier.id] ?? tier.actual_rate;
      const tasa = bs - marginPct * bs;

      return {
        tier,
        marginPct,
        bs,
        actualRate,
        tasa,
      };
    });
  });

  readonly extraAccounts = computed<BinanceAccount[]>(() => {
    const boardCodes = new Set(this.configs().map((c) => c.account_code));
    boardCodes.add('VES');
    boardCodes.add('USDT');
    return this.accounts().filter((acc) => !boardCodes.has(acc.code));
  });

  async ngOnInit(): Promise<void> {
    await this.loadAll();
  }

  async loadAll(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set(null);

    try {
      const [configsRes, barinasRes, accountsRes, ratesRes, snapshotsRes] = await Promise.all([
        this.supabase.getRateBoardConfigs(),
        this.supabase.getRateBoardBarinas(),
        this.supabase.getBinanceAccounts(),
        this.supabase.getDailyRates(),
        this.supabase.getRateBoardSnapshots(30),
      ]);

      const firstError =
        configsRes.error || barinasRes.error || accountsRes.error || ratesRes.error;
      if (firstError) {
        this.errorMessage.set(`Error cargando tablero de tasas: ${firstError.message}`);
        return;
      }

      const configsList = configsRes.data ?? [];
      const barinasList = barinasRes.data ?? [];
      const accountsList = accountsRes.data ?? [];
      const dailyRatesList = ratesRes.data ?? [];

      this.configs.set(configsList);
      this.barinas.set(barinasList);
      this.accounts.set(accountsList);
      this.dailyRates.set(dailyRatesList);
      const snapshotsList = snapshotsRes.data ?? [];
      this.snapshots.set(snapshotsList);

      const latestRateByAccount = this.buildLatestRateMap(dailyRatesList, accountsList);
      const latestSnap = snapshotsList[0];

      this.bsRate.set(latestSnap ? Number(latestSnap.bs_rate) : (latestRateByAccount['VES'] ?? 0));

      const snapRatesMap: Record<string, number> = {};
      if (latestSnap?.countries_snapshot) {
        for (const item of latestSnap.countries_snapshot) {
          if (item.usdt_rate !== null && item.usdt_rate !== undefined && Number(item.usdt_rate) > 0) {
            snapRatesMap[item.account_code] = Number(item.usdt_rate);
          }
        }
      }

      const nextCountryRates: Record<string, number> = {};
      const nextCountryMargins: Record<string, number> = {};
      for (const cfg of configsList) {
        if (cfg.row_group !== 'DIRECT_BS') {
          nextCountryRates[cfg.account_code] =
            snapRatesMap[cfg.account_code] ?? latestRateByAccount[cfg.account_code] ?? 0;
        }
        nextCountryMargins[cfg.id] = Number(cfg.margin_pct);
      }
      this.countryRatesMap.set(nextCountryRates);
      this.countryMarginsMap.set(nextCountryMargins);

      const nextBarinasMargins: Record<string, number> = {};
      const nextBarinasActuals: Record<string, number> = {};
      for (const tier of barinasList) {
        nextBarinasMargins[tier.id] = Number(tier.margin_pct);
        nextBarinasActuals[tier.id] = Number(tier.actual_rate);
      }
      this.barinasMarginsMap.set(nextBarinasMargins);
      this.barinasActualRatesMap.set(nextBarinasActuals);

      const extras = this.extraAccounts();
      if (extras.length > 0 && !this.manualAccountCode()) {
        const firstCode = extras[0].code;
        this.manualAccountCode.set(firstCode);
        this.manualUsdtRate.set(latestRateByAccount[firstCode] ?? 0);
      }
    } finally {
      this.loading.set(false);
    }
  }

  onBsRateChange(value: unknown): void {
    this.bsRate.set(this.toSafeNumber(value));
  }

  onCountryRateChange(accountCode: string, value: unknown): void {
    const num = this.toSafeNumber(value);
    this.countryRatesMap.update((prev) => ({ ...prev, [accountCode]: num }));
  }

  onCountryMarginChange(configId: string, percentValue: unknown): void {
    const pct = this.toSafeNumber(percentValue) / 100;
    this.countryMarginsMap.update((prev) => ({ ...prev, [configId]: pct }));
  }

  onBarinasMarginChange(tierId: string, percentValue: unknown): void {
    const pct = this.toSafeNumber(percentValue) / 100;
    this.barinasMarginsMap.update((prev) => ({ ...prev, [tierId]: pct }));
  }

  onBarinasActualRateChange(tierId: string, value: unknown): void {
    const num = this.toSafeNumber(value);
    this.barinasActualRatesMap.update((prev) => ({ ...prev, [tierId]: num }));
  }

  onManualAccountChange(accountCode: string): void {
    this.manualAccountCode.set(accountCode);
    const latestMap = this.buildLatestRateMap(this.dailyRates(), this.accounts());
    this.manualUsdtRate.set(latestMap[accountCode] ?? 0);
  }

  async saveAllRates(): Promise<void> {
    if (!this.canEdit()) {
      return;
    }

    this.errorMessage.set(null);
    this.successMessage.set(null);

    const reason = this.auditReason().trim();
    if (!Number.isFinite(this.bsRate()) || this.bsRate() <= 0) {
      this.errorMessage.set('La tasa base en Bs debe ser mayor que 0.');
      return;
    }
    if (!reason) {
      this.errorMessage.set('El motivo del cambio de tasas es obligatorio.');
      return;
    }

    this.saving.set(true);
    try {
      const countriesPayload = this.computedCountryRows().map((row) => ({
        id: row.config.id,
        account_code: row.config.account_code,
        margin_pct: row.marginPct,
        usdt_rate: row.config.row_group === 'DIRECT_BS' ? null : row.moneda,
      }));

      const barinasPayload = this.computedBarinasRows().map((row) => ({
        id: row.tier.id,
        margin_pct: row.marginPct,
        actual_rate: row.actualRate,
      }));

      const { data, error } = await this.supabase.saveRateBoard(
        this.rateDate(),
        this.bsRate(),
        countriesPayload,
        barinasPayload,
        reason
      );

      if (error || !data) {
        this.errorMessage.set(
          `No se pudieron guardar las tasas: ${error?.message ?? 'No se confirmó el guardado del snapshot.'}`
        );
        return;
      }

      this.successMessage.set(`Tasas del día (${this.rateDate()}) guardadas correctamente.`);
      this.auditReason.set('');
      await this.loadAll();
    } catch (error: unknown) {
      this.errorMessage.set(
        `No se pudieron guardar las tasas: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.saving.set(false);
    }
  }

  async saveManualExtraRate(): Promise<void> {
    if (!this.canEdit()) {
      return;
    }
    const accountCode = this.manualAccountCode();
    const rate = this.manualUsdtRate();
    if (!accountCode || !Number.isFinite(rate) || rate <= 0) {
      this.errorMessage.set('Selecciona una moneda válida e ingresa una tasa mayor que 0.');
      return;
    }
    const reason = this.auditReason().trim();
    if (!reason) {
      this.errorMessage.set('El motivo del cambio de tasas es obligatorio.');
      return;
    }

    this.savingManual.set(true);
    this.errorMessage.set(null);
    this.successMessage.set(null);

    try {
      const { data, error } = await this.supabase.upsertDailyRate(
        this.rateDate(),
        accountCode,
        rate,
        reason
      );
      if (error || !data) {
        this.errorMessage.set(
          `Error guardando tasa manual (${accountCode}): ${error?.message ?? 'No se confirmó el cambio de tasa.'}`
        );
        return;
      }

      this.successMessage.set(`Tasa manual de ${accountCode} actualizada a ${rate}.`);
      this.auditReason.set('');
      await this.loadAll();
    } catch (error: unknown) {
      this.errorMessage.set(
        `Error guardando tasa manual (${accountCode}): ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.savingManual.set(false);
    }
  }

  exportToExcel(): void {
    const countriesSheetRows = this.computedCountryRows().map((row) => ({
      País: row.config.country_label,
      Moneda: row.config.row_group === 'DIRECT_BS' ? '' : row.moneda,
      Porcentaje: `${this.toPercentDisplay(row.marginPct)}%`,
      Bs: row.bs,
      Fórmula: Number(row.formula.toFixed(4)),
      Tasa: row.tasa,
    }));

    const barinasSheetRows = this.computedBarinasRows().map((row) => ({
      Tramo: row.tier.tier_label,
      Barinas: `${this.toPercentDisplay(row.marginPct)}%`,
      Bs: row.bs,
      'Tasa Actual': row.actualRate,
      Tasa: Number(row.tasa.toFixed(2)),
    }));

    this.excelExport.exportToExcel(`tasas-dorado-${this.rateDate()}`, [
      { sheetName: 'Tasas Países', rows: countriesSheetRows },
      { sheetName: 'Escala Barinas', rows: barinasSheetRows },
    ]);
  }

  getRowBgClass(rowGroup: RateBoardCountryConfig['row_group']): string {
    switch (rowGroup) {
      case 'DIVISOR_LOCAL':
        return 'bg-[#F9CB9C]';
      case 'DIRECT_BS':
        return 'bg-[#FFF2CC]';
      case 'COLOMBIA_INVERTED':
        return 'bg-[#D9EAD3]';
    }
  }

  toPercentDisplay(decimalPct: number): number {
    return Number((decimalPct * 100).toFixed(4));
  }

  formatRate(value: number, decimals: number): string {
    return value.toFixed(decimals);
  }

  toSafeNumber(value: unknown): number {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : 0;
  }

  private buildLatestRateMap(
    dailyRates: DailyRate[],
    accounts: BinanceAccount[]
  ): Record<string, number> {
    const map: Record<string, number> = {};

    for (const acc of accounts) {
      map[acc.code] = Number(acc.default_usdt_rate);
    }

    // dailyRates viene ordenado descendente por rate_date; nos quedamos con el más reciente por account_code
    const seen = new Set<string>();
    for (const rate of dailyRates) {
      if (!seen.has(rate.account_code)) {
        map[rate.account_code] = Number(rate.manual_usdt_rate);
        seen.add(rate.account_code);
      }
    }

    return map;
  }

  formatSnapshotSummary(
    items: Array<{ account_code: string; margin_pct: number; usdt_rate: number | null }>
  ): string {
    if (!items || items.length === 0) {
      return '—';
    }
    return items
      .filter((i) => i.usdt_rate !== null && i.usdt_rate !== undefined && Number(i.usdt_rate) > 0)
      .map((i) => `${i.account_code}: ${i.usdt_rate}`)
      .join(' · ');
  }
}
