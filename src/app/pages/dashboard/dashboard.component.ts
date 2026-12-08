import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { CommonModule } from '@angular/common';
import { FormsModule } from '@angular/forms';
import { ExchangeRate, SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-dashboard',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-4xl mx-auto p-6 space-y-6">
      <div class="bg-white rounded-xl shadow p-6">
        <h2 class="text-xl font-bold text-slate-800 mb-4">Registrar Tasa de Cambio</h2>

        <form (ngSubmit)="saveRate()" class="grid grid-cols-1 md:grid-cols-4 gap-4 items-end">
          <div>
            <label class="block text-sm font-medium text-slate-700 mb-1">Par</label>
            <input
              type="text"
              [(ngModel)]="currencyPair"
              name="currencyPair"
              placeholder="USD/VES"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2"
            />
          </div>

          <div>
            <label class="block text-sm font-medium text-slate-700 mb-1">Tasa Base</label>
            <input
              type="number"
              step="0.0001"
              [ngModel]="baseRate()"
              (ngModelChange)="baseRate.set(+$event)"
              name="baseRate"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2"
            />
          </div>

          <div>
            <label class="block text-sm font-medium text-slate-700 mb-1">Margen (%)</label>
            <input
              type="number"
              step="0.01"
              [ngModel]="marginPercent()"
              (ngModelChange)="marginPercent.set(+$event)"
              name="marginPercent"
              required
              class="w-full rounded-lg border border-slate-300 px-3 py-2"
            />
          </div>

          <button
            type="submit"
            [disabled]="saving()"
            class="bg-amber-600 hover:bg-amber-700 text-white font-semibold py-2 px-4 rounded-lg transition disabled:opacity-50"
          >
            {{ saving() ? 'Guardando...' : 'Guardar' }}
          </button>
        </form>

        <div class="mt-4 p-3 rounded-lg bg-amber-50 text-amber-900 text-sm">
          Vista previa del cálculo (calculado oficialmente en PostgreSQL):
          <strong class="ml-1">{{ previewFinalRate() | number: '1.2-4' }}</strong>
        </div>
      </div>

      <div class="bg-white rounded-xl shadow overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200">
          <h3 class="font-semibold text-slate-800">Tasas Registradas</h3>
        </div>
        <table class="w-full text-sm text-left">
          <thead class="bg-slate-50 text-slate-600">
            <tr>
              <th class="px-6 py-3">Par</th>
              <th class="px-6 py-3">Base</th>
              <th class="px-6 py-3">Margen %</th>
              <th class="px-6 py-3">Tasa Final</th>
              <th class="px-6 py-3">Fecha</th>
            </tr>
          </thead>
          <tbody class="divide-y divide-slate-200">
            @for (rate of rates(); track rate.id) {
              <tr>
                <td class="px-6 py-3 font-medium">{{ rate.currency_pair }}</td>
                <td class="px-6 py-3">{{ rate.base_rate | number: '1.2-4' }}</td>
                <td class="px-6 py-3">{{ rate.margin_percent }}%</td>
                <td class="px-6 py-3 font-semibold text-amber-700">{{ rate.final_rate | number: '1.2-4' }}</td>
                <td class="px-6 py-3 text-slate-500">{{ rate.created_at | date: 'short' }}</td>
              </tr>
            }
          </tbody>
        </table>
      </div>
    </div>
  `,
})
export class DashboardComponent implements OnInit {
  private supabase = inject(SupabaseService);

  currencyPair = 'USD/VES';
  baseRate = signal(0);
  marginPercent = signal(0);
  saving = signal(false);
  rates = signal<ExchangeRate[]>([]);

  previewFinalRate = computed(() => {
    const base = this.baseRate();
    const margin = this.marginPercent();
    return base + (base * margin) / 100;
  });

  async ngOnInit() {
    await this.loadRates();
  }

  async loadRates() {
    const { data } = await this.supabase.getExchangeRates();
    if (data) {
      this.rates.set(data as ExchangeRate[]);
    }
  }

  async saveRate() {
    this.saving.set(true);
    await this.supabase.createExchangeRate({
      currency_pair: this.currencyPair,
      base_rate: this.baseRate(),
      margin_percent: this.marginPercent(),
    });
    this.saving.set(false);
    await this.loadRates();
  }
}
