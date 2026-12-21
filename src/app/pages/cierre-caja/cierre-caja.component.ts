import { CommonModule } from '@angular/common';
import { Component, computed, inject, OnInit, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { Router } from '@angular/router';
import {
  BinanceAccount,
  calculateClosingDifferencePreview,
  DailyCashClosingRecord,
  DailyCashClosingRow,
  getCurrentCutoffPeriod,
  getTodayIsoDate,
  OwnerAccountBalance,
  OwnerAccountOpeningHistory,
  UnassignedAccountSummary,
} from '../../models/accounting.models';
import { ExcelExportService } from '../../services/excel-export.service';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-cierre-caja',
  standalone: true,
  imports: [CommonModule, FormsModule],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-800">Cierre de Caja y Cuentas</h1>
          <p class="text-sm text-slate-500">
            Controla los saldos por dueño, revisa el resumen diario por moneda y registra tus arqueos.
          </p>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <button
            type="button"
            (click)="exportClosingExcel()"
            [disabled]="loading()"
            class="px-3.5 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-medium transition disabled:opacity-50"
          >
            Exportar Cierre a Excel
          </button>

          <button
            type="button"
            (click)="loadAll()"
            [disabled]="loading()"
            class="px-3.5 py-2 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-sm font-medium transition disabled:opacity-50"
          >
            {{ loading() ? 'Actualizando...' : 'Actualizar Datos' }}
          </button>
        </div>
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

      <!-- SECCIÓN 1: Saldos de Cuentas por Dueño -->
      <section class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Saldos de Cuentas por Dueño</h2>
            <p class="text-xs text-slate-500">
              Consulta el balance actualizado de cada cuenta y accede directamente a sus movimientos.
            </p>
          </div>

          <button
            type="button"
            (click)="toggleNewAccountForm()"
            class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold transition"
          >
            {{ showNewAccountForm() ? 'Cerrar Formulario' : '+ Nueva Cuenta' }}
          </button>
        </div>

        <!-- Formulario desplegable + Nueva Cuenta (4 campos exactos) -->
        @if (showNewAccountForm()) {
          <div class="px-6 py-5 bg-amber-50/40 border-b border-amber-200/70">
            <h3 class="text-sm font-semibold text-slate-800 mb-3">Registrar Nueva Cuenta</h3>
            <form (ngSubmit)="submitNewAccount()" class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
              <div>
                <label for="oa-owner" class="block text-xs font-medium text-slate-700 mb-1">
                  Dueño
                </label>
                <input
                  id="oa-owner"
                  type="text"
                  [ngModel]="newOwnerName()"
                  (ngModelChange)="newOwnerName.set($event)"
                  name="newOwnerName"
                  required
                  placeholder="Ej. Frank, Angeles, Karla"
                  class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="oa-name" class="block text-xs font-medium text-slate-700 mb-1">
                  Cuenta
                </label>
                <input
                  id="oa-name"
                  type="text"
                  [ngModel]="newAccountName()"
                  (ngModelChange)="newAccountName.set($event)"
                  name="newAccountName"
                  required
                  placeholder="Ej. Colombia, Zelle-Churry"
                  class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="oa-currency" class="block text-xs font-medium text-slate-700 mb-1">
                  Moneda
                </label>
                <select
                  id="oa-currency"
                  [ngModel]="newAccountCode()"
                  (ngModelChange)="newAccountCode.set($event)"
                  name="newAccountCode"
                  required
                  class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
                >
                  @for (acc of currencies(); track acc.code) {
                    <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                  }
                </select>
              </div>

              <div>
                <label for="oa-balance" class="block text-xs font-medium text-slate-700 mb-1">
                  Balance
                </label>
                <input
                  id="oa-balance"
                  type="number"
                  step="0.0001"
                  [ngModel]="newOpeningBalance()"
                  (ngModelChange)="onNewBalanceChange($event)"
                  name="newOpeningBalance"
                  required
                  placeholder="0.00"
                  class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
                />
              </div>

              <div class="sm:col-span-2 lg:col-span-4 flex items-center justify-end gap-2 pt-1">
                <button
                  type="button"
                  (click)="cancelNewAccount()"
                  [disabled]="savingAccount()"
                  class="px-4 py-2 rounded-lg border border-slate-300 bg-white hover:bg-slate-50 text-slate-700 text-sm font-medium transition disabled:opacity-50"
                >
                  Cancelar
                </button>
                <button
                  type="submit"
                  [disabled]="savingAccount()"
                  class="px-5 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold transition disabled:opacity-50"
                >
                  {{ savingAccount() ? 'Guardando...' : 'Guardar' }}
                </button>
              </div>
            </form>
          </div>
        }

        <!-- Filtros de cuentas -->
        <div class="px-6 py-3 bg-slate-50 border-b border-slate-200 flex flex-wrap items-center gap-3">
          <div class="flex-1 min-w-[220px]">
            <label for="oa-search" class="sr-only">Buscar por dueño o cuenta</label>
            <input
              id="oa-search"
              type="text"
              [ngModel]="accountSearchTerm()"
              (ngModelChange)="accountSearchTerm.set($event)"
              placeholder="Buscar por cuenta o dueño..."
              class="w-full rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700"
            />
          </div>

          <div class="flex items-center gap-2">
            <label for="oa-filter-currency" class="text-xs font-medium text-slate-600">Moneda:</label>
            <select
              id="oa-filter-currency"
              [value]="accountCurrencyFilter()"
              (change)="onAccountCurrencyFilterChange($event)"
              class="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700"
            >
              <option value="ALL">Todas las monedas</option>
              @for (acc of currencies(); track acc.code) {
                <option [value]="acc.code">{{ acc.code }}</option>
              }
            </select>
          </div>
        </div>

        <!-- Tabla de saldos por dueño -->
        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando saldos de cuentas...</div>
        } @else if (filteredAccountBalances().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No se encontraron cuentas registradas para el filtro seleccionado.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 text-xs border-b border-slate-200">
                <tr>
                  <th class="px-6 py-3">Cuenta</th>
                  <th class="px-6 py-3 text-right">Balance</th>
                  <th class="px-6 py-3">Moneda</th>
                  <th class="px-6 py-3">Dueño</th>
                  <th class="px-6 py-3 text-right">Movimientos</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (row of filteredAccountBalances(); track row.owner_account_id) {
                  <tr class="hover:bg-slate-50 transition">
                    <td class="px-6 py-3 font-semibold text-slate-800">
                      {{ row.account_name }}
                      @if (!row.is_active) {
                        <span class="ml-2 text-[11px] px-2 py-0.5 rounded-full bg-slate-200 text-slate-600">
                          Inactiva
                        </span>
                      }
                    </td>
                    <td
                      class="px-6 py-3 text-right font-mono font-semibold whitespace-nowrap"
                      [ngClass]="row.current_balance >= 0 ? 'text-emerald-700' : 'text-rose-700'"
                    >
                      {{ row.current_balance | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3">
                      <span class="inline-flex px-2.5 py-0.5 rounded-full text-xs font-semibold bg-amber-100 text-amber-800">
                        {{ row.account_code }}
                      </span>
                    </td>
                    <td class="px-6 py-3 text-slate-700">{{ row.owner_name }}</td>
                    <td class="px-6 py-3 text-right">
                      <div class="inline-flex items-center gap-1.5">
                        @if (canEditOpeningBalance()) {
                          <button
                            type="button"
                            (click)="editOpeningBalance(row)"
                            class="inline-flex items-center px-2.5 py-1 rounded-lg bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-medium transition"
                            title="Modificar balance inicial"
                          >
                            Editar Inicial
                          </button>
                        }
                        <button
                          type="button"
                          (click)="goToAccountMovements(row.owner_account_id)"
                          class="inline-flex items-center px-3 py-1 rounded-lg bg-slate-100 hover:bg-amber-100 text-slate-700 hover:text-amber-800 text-xs font-semibold transition"
                        >
                          Movimientos ({{ row.movements_count }})
                        </button>
                      </div>
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </section>

      <!-- SECCIÓN 1B: Movimientos Sin Dueño / Fondos Jefe -->
      <section class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Movimientos Sin Dueño / Fondos Jefe</h2>
            <p class="text-xs text-slate-500">
              Resumen acumulado por moneda de operaciones sin cuenta asignada (fondos directos del jefe o externos).
            </p>
          </div>

          <button
            type="button"
            (click)="goToAccountMovements('UNASSIGNED')"
            class="inline-flex items-center px-3 py-1.5 rounded-lg bg-slate-100 hover:bg-amber-100 text-slate-700 hover:text-amber-800 text-xs font-semibold transition"
          >
            Ver Movimientos Sin Dueño
          </button>
        </div>

        @if (loading()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando resumen sin dueño...</div>
        } @else if (unassignedSummary().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No hay movimientos sin dueño registrados.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 text-xs border-b border-slate-200">
                <tr>
                  <th class="px-6 py-3">Moneda</th>
                  <th class="px-6 py-3 text-right">Ingresos</th>
                  <th class="px-6 py-3 text-right">Egresos Totales</th>
                  <th class="px-6 py-3 text-right">Salidas del Jefe</th>
                  <th class="px-6 py-3 text-right">Balance Neto</th>
                  <th class="px-6 py-3 text-right">Movimientos</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (row of unassignedSummary(); track row.account_code) {
                  <tr class="hover:bg-slate-50 transition">
                    <td class="px-6 py-3">
                      <span class="inline-flex px-2.5 py-0.5 rounded-full text-xs font-semibold bg-slate-100 text-slate-800">
                        {{ row.account_code }}
                      </span>
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-emerald-700">
                      +{{ row.total_inflows | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-rose-700">
                      -{{ row.total_outflows | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-amber-700">
                      {{ row.boss_outflows | number: '1.2-4' }}
                    </td>
                    <td
                      class="px-6 py-3 text-right font-mono font-bold"
                      [ngClass]="row.net_balance >= 0 ? 'text-emerald-700' : 'text-rose-700'"
                    >
                      {{ row.net_balance >= 0 ? '+' : '' }}{{ row.net_balance | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-slate-600">
                      {{ row.movements_count }}
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </section>

      <!-- SECCIÓN 2: Cierre Diario de Caja por Fecha -->
      <section class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Cierre Diario de Caja por Fecha</h2>
            <p class="text-xs text-slate-500">
              Revisa los ingresos, egresos y gastos bancarios del día por moneda antes de registrar tu arqueo.
            </p>
          </div>

          <div class="flex items-center gap-2">
            <label for="summary-date" class="text-xs font-medium text-slate-600">Fecha:</label>
            <input
              id="summary-date"
              type="date"
              [ngModel]="selectedSummaryDate()"
              (ngModelChange)="onSummaryDateChange($event)"
              class="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-sm text-slate-700"
            />
          </div>
        </div>

        <!-- Tabla de resumen diario -->
        @if (loadingSummary()) {
          <div class="p-8 text-center text-slate-500 text-sm">Cargando resumen del día...</div>
        } @else if (dailySummary().length === 0) {
          <div class="p-8 text-center text-slate-500 text-sm">
            No hay movimientos registrados para la fecha {{ selectedSummaryDate() }}.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 text-xs border-b border-slate-200">
                <tr>
                  <th class="px-6 py-3">Moneda</th>
                  <th class="px-6 py-3 text-right">Ingresos</th>
                  <th class="px-6 py-3 text-right">Egresos</th>
                  <th class="px-6 py-3 text-right">Gastos Bancarios</th>
                  <th class="px-6 py-3 text-right">Balance Neto del Día</th>
                  <th class="px-6 py-3 text-right">Movimientos</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (row of dailySummary(); track row.account_code + '-' + row.cutoff_period) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-6 py-3 font-semibold text-slate-800">{{ row.account_code }}</td>
                    <td class="px-6 py-3 text-right font-mono text-emerald-700">
                      +{{ row.total_ingresos | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-rose-700">
                      -{{ row.total_egresos | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-amber-700">
                      {{ row.total_bank_fees | number: '1.2-4' }}
                    </td>
                    <td
                      class="px-6 py-3 text-right font-mono font-bold"
                      [ngClass]="row.net_day_balance >= 0 ? 'text-emerald-700' : 'text-rose-700'"
                    >
                      {{ row.net_day_balance >= 0 ? '+' : '' }}{{ row.net_day_balance | number: '1.2-4' }}
                    </td>
                    <td class="px-6 py-3 text-right font-mono text-slate-600">
                      {{ row.movements_count }}
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </section>

      <!-- Formulario de Arqueo / Cierre del Día + Historial Reciente -->
      <div class="grid grid-cols-1 lg:grid-cols-12 gap-6">
        <!-- Formulario Arqueo / Cierre -->
        <section class="lg:col-span-5 bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
          <div class="px-6 py-4 border-b border-slate-200">
            <h2 class="font-bold text-slate-800 text-base">Registrar Arqueo / Cierre del Día</h2>
            <p class="text-xs text-slate-500">
              Compara el balance esperado contra el balance real contado en banco o billetera.
            </p>
          </div>

          <form (ngSubmit)="submitDailyClosing()" class="p-6 space-y-4">
            <div class="grid grid-cols-1 sm:grid-cols-2 gap-4">
              <div>
                <label for="dc-date" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha de Cierre
                </label>
                <input
                  id="dc-date"
                  type="date"
                  [ngModel]="closingDate()"
                  (ngModelChange)="closingDate.set($event)"
                  name="closingDate"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="dc-cutoff" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha de Corte
                </label>
                <input
                  id="dc-cutoff"
                  type="date"
                  [ngModel]="closingCutoff()"
                  (ngModelChange)="closingCutoff.set($event)"
                  name="closingCutoff"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>
            </div>

            <div>
              <label for="dc-owner-account" class="block text-xs font-medium text-slate-700 mb-1">
                Cuenta / Dueño (Opcional)
              </label>
              <select
                id="dc-owner-account"
                [ngModel]="closingOwnerAccountId()"
                (ngModelChange)="onClosingOwnerAccountChange($event)"
                name="closingOwnerAccountId"
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm"
              >
                <option value="">Cierre general por moneda (sin cuenta específica)</option>
                @for (acc of accountBalances(); track acc.owner_account_id) {
                  <option [value]="acc.owner_account_id">
                    {{ acc.account_name }} — {{ acc.owner_name }} ({{ acc.account_code }})
                  </option>
                }
              </select>
            </div>

            <div>
              <label for="dc-currency" class="block text-xs font-medium text-slate-700 mb-1">
                Moneda
              </label>
              <select
                id="dc-currency"
                [ngModel]="closingAccountCode()"
                (ngModelChange)="onClosingCurrencyChange($event)"
                [disabled]="!!closingOwnerAccountId()"
                name="closingAccountCode"
                required
                class="w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm disabled:bg-slate-100"
              >
                @for (acc of currencies(); track acc.code) {
                  <option [value]="acc.code">{{ acc.code }} — {{ acc.name }}</option>
                }
              </select>
            </div>

            <div class="grid grid-cols-1 sm:grid-cols-2 gap-4">
              <div>
                <label for="dc-expected" class="block text-xs font-medium text-slate-700 mb-1">
                  Balance Esperado ({{ closingAccountCode() }})
                </label>
                <input
                  id="dc-expected"
                  type="number"
                  step="0.0001"
                  [ngModel]="closingExpectedBalance()"
                  (ngModelChange)="onExpectedBalanceChange($event)"
                  name="closingExpectedBalance"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>

              <div>
                <label for="dc-actual" class="block text-xs font-medium text-slate-700 mb-1">
                  Balance Real ({{ closingAccountCode() }})
                </label>
                <input
                  id="dc-actual"
                  type="number"
                  step="0.0001"
                  [ngModel]="closingActualBalance()"
                  (ngModelChange)="onActualBalanceChange($event)"
                  name="closingActualBalance"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                />
              </div>
            </div>

            <!-- Vista previa reactiva de diferencia -->
            <div class="p-3 rounded-lg border flex items-center justify-between text-xs"
              [ngClass]="getDifferenceBoxClass(previewDifference())">
              <span class="font-medium">
                Diferencia estimada ({{ getDifferenceStatusLabel(previewDifference()) }}):
              </span>
              <span class="font-mono font-bold text-sm">
                @if (previewDifference() !== null) {
                  {{ previewDifference()! > 0 ? '+' : '' }}{{ previewDifference() | number: '1.2-4' }}
                  {{ closingAccountCode() }}
                } @else {
                  —
                }
              </span>
            </div>

            <div>
              <label for="dc-notes" class="block text-xs font-medium text-slate-700 mb-1">
                Nota
              </label>
              <textarea
                id="dc-notes"
                rows="2"
                [ngModel]="closingNotes()"
                (ngModelChange)="closingNotes.set($event)"
                name="closingNotes"
                placeholder="Ej. Cuadre exacto al cierre / Sobrante por transferencia pendiente"
                class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
              ></textarea>
            </div>

            <button
              type="submit"
              [disabled]="savingClosing()"
              class="w-full py-2.5 px-4 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm transition disabled:opacity-50"
            >
              {{ savingClosing() ? 'Guardando Cierre...' : 'Guardar Cierre del Día' }}
            </button>
          </form>
        </section>

        <!-- Historial reciente de cierres -->
        <section class="lg:col-span-7 bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
          <div class="px-6 py-4 border-b border-slate-200">
            <h2 class="font-bold text-slate-800 text-base">Historial Reciente de Cierres</h2>
            <p class="text-xs text-slate-500">
              Últimos arqueos registrados con su diferencia oficial calculada.
            </p>
          </div>

          @if (loading()) {
            <div class="p-8 text-center text-slate-500 text-sm">Cargando historial de cierres...</div>
          } @else if (closingHistory().length === 0) {
            <div class="p-8 text-center text-slate-500 text-sm">
              Aún no se han registrado cierres diarios de caja.
            </div>
          } @else {
            <div class="overflow-x-auto">
              <table class="w-full text-sm text-left">
                <thead class="bg-slate-50 text-slate-600 text-xs border-b border-slate-200">
                  <tr>
                    <th class="px-4 py-3">Fecha</th>
                    <th class="px-4 py-3">Cuenta / Moneda</th>
                    <th class="px-4 py-3 text-right">Esperado</th>
                    <th class="px-4 py-3 text-right">Real</th>
                    <th class="px-4 py-3 text-right">Diferencia</th>
                    <th class="px-4 py-3">Nota</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-slate-100">
                  @for (item of closingHistory(); track item.id) {
                    <tr class="hover:bg-slate-50">
                      <td class="px-4 py-3 text-slate-600 whitespace-nowrap">
                        <div class="font-medium text-slate-800">{{ item.closing_date }}</div>
                        <div class="text-[11px] text-slate-400">Corte: {{ item.cutoff_period }}</div>
                      </td>
                      <td class="px-4 py-3">
                        <div class="font-semibold text-slate-800">
                          {{ getClosingAccountLabel(item) }}
                        </div>
                        <span class="inline-flex px-2 py-0.5 rounded-full text-[11px] font-semibold bg-slate-100 text-slate-700">
                          {{ item.account_code }}
                        </span>
                      </td>
                      <td class="px-4 py-3 text-right font-mono text-slate-700 whitespace-nowrap">
                        {{ item.expected_balance | number: '1.2-4' }}
                      </td>
                      <td class="px-4 py-3 text-right font-mono font-semibold text-slate-800 whitespace-nowrap">
                        {{ item.actual_balance | number: '1.2-4' }}
                      </td>
                      <td class="px-4 py-3 text-right whitespace-nowrap">
                        <span
                          class="inline-flex px-2.5 py-0.5 rounded-full text-xs font-mono font-semibold"
                          [ngClass]="getDifferenceBadgeClass(item.difference)"
                        >
                          {{ item.difference > 0 ? '+' : '' }}{{ item.difference | number: '1.2-4' }}
                        </span>
                      </td>
                      <td class="px-4 py-3 text-xs text-slate-600 max-w-[200px] truncate" [title]="item.notes || ''">
                        {{ item.notes || '—' }}
                      </td>
                    </tr>
                  }
                </tbody>
              </table>
            </div>
          }
        </section>
      </div>

      <!-- Modal de Corrección Formal de Balance Inicial -->
      @if (editingOpeningAccount(); as targetAcc) {
        <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4">
          <div class="bg-white rounded-2xl shadow-xl border border-slate-200 max-w-md w-full p-6 space-y-4">
            <div class="flex items-start justify-between gap-2">
              <div>
                <h3 class="text-lg font-bold text-slate-800">Corregir Balance Inicial</h3>
                <p class="text-xs text-slate-500">
                  {{ targetAcc.account_name }} ({{ targetAcc.owner_name }} — {{ targetAcc.account_code }})
                </p>
              </div>
              <button
                type="button"
                (click)="closeOpeningBalanceModal()"
                class="text-slate-400 hover:text-slate-600 text-lg leading-none"
              >
                ✕
              </button>
            </div>

            <div class="p-3 rounded-lg bg-slate-50 border border-slate-200 text-xs flex justify-between">
              <span class="text-slate-600">Balance inicial actual:</span>
              <span class="font-mono font-semibold text-slate-800">
                {{ targetAcc.opening_balance | number: '1.2-8' }} {{ targetAcc.account_code }}
              </span>
            </div>

            <form (ngSubmit)="submitOpeningBalanceCorrection()" class="space-y-4">
              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">
                  Nuevo Balance Inicial ({{ targetAcc.account_code }})
                </label>
                <input
                  type="number"
                  step="0.00000001"
                  [ngModel]="editOpeningNewBalance()"
                  (ngModelChange)="editOpeningNewBalance.set(+$event)"
                  name="editOpeningNewBalance"
                  required
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm font-mono"
                />
              </div>

              <div>
                <label class="block text-xs font-medium text-slate-700 mb-1">
                  Motivo obligatorio de corrección <span class="text-red-600">*</span>
                </label>
                <textarea
                  rows="2"
                  required
                  [ngModel]="editOpeningReason()"
                  (ngModelChange)="editOpeningReason.set($event)"
                  name="editOpeningReason"
                  placeholder="Ej. Ajuste por conciliación bancaria de apertura"
                  class="w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"
                ></textarea>
              </div>

              <div class="flex justify-end gap-2 pt-2 border-t border-slate-100">
                <button
                  type="button"
                  (click)="closeOpeningBalanceModal()"
                  [disabled]="savingOpeningEdit()"
                  class="px-4 py-2 rounded-lg border border-slate-300 text-slate-700 text-sm font-medium"
                >
                  Cancelar
                </button>
                <button
                  type="submit"
                  [disabled]="savingOpeningEdit()"
                  class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold disabled:opacity-50"
                >
                  {{ savingOpeningEdit() ? 'Guardando...' : 'Guardar Corrección' }}
                </button>
              </div>
            </form>
          </div>
        </div>
      }

      <!-- SECCIÓN 5: Historial Formal de Ajustes de Apertura -->
      <section class="bg-white rounded-xl shadow-sm border border-slate-200 overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200 flex items-center justify-between">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Historial Formal de Saldos de Apertura</h2>
            <p class="text-xs text-slate-500">
              Registro auditado de todas las correcciones realizadas sobre balances iniciales.
            </p>
          </div>
          <span class="text-xs text-slate-500">{{ openingHistory().length }} registros</span>
        </div>

        @if (openingHistory().length === 0) {
          <div class="p-6 text-center text-sm text-slate-500">
            No se han registrado ajustes de balance inicial.
          </div>
        } @else {
          <div class="overflow-x-auto">
            <table class="w-full text-sm text-left">
              <thead class="bg-slate-50 text-slate-600 text-xs border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Cuenta</th>
                  <th class="px-4 py-3 text-right">Anterior</th>
                  <th class="px-4 py-3 text-right">Nuevo</th>
                  <th class="px-4 py-3 text-right">Diferencia</th>
                  <th class="px-4 py-3">Motivo</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (h of openingHistory(); track h.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 text-xs text-slate-600 whitespace-nowrap">
                      {{ h.created_at | date: 'dd/MM/yyyy HH:mm' }}
                    </td>
                    <td class="px-4 py-3 text-xs font-semibold text-slate-800">
                      {{ getAccountLabelById(h.owner_account_id) }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-xs text-slate-600">
                      {{ h.previous_balance | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-xs font-semibold text-slate-800">
                      {{ h.new_balance | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-right font-mono text-xs"
                        [ngClass]="h.delta_amount >= 0 ? 'text-emerald-700' : 'text-rose-700'">
                      {{ h.delta_amount > 0 ? '+' : '' }}{{ h.delta_amount | number: '1.2-4' }}
                    </td>
                    <td class="px-4 py-3 text-xs text-slate-700">{{ h.reason }}</td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </section>
    </div>
  `,
})
export class CierreCajaComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private excelExport = inject(ExcelExportService);
  private router = inject(Router);

  readonly currencies = signal<BinanceAccount[]>([]);
  readonly accountBalances = signal<OwnerAccountBalance[]>([]);
  readonly unassignedSummary = signal<UnassignedAccountSummary[]>([]);
  readonly dailySummary = signal<DailyCashClosingRow[]>([]);
  readonly closingHistory = signal<DailyCashClosingRecord[]>([]);
  readonly openingHistory = signal<OwnerAccountOpeningHistory[]>([]);

  readonly editingOpeningAccount = signal<OwnerAccountBalance | null>(null);
  readonly editOpeningNewBalance = signal<number>(0);
  readonly editOpeningReason = signal<string>('');
  readonly savingOpeningEdit = signal<boolean>(false);

  readonly loading = signal(false);
  readonly loadingSummary = signal(false);
  readonly savingAccount = signal(false);
  readonly savingClosing = signal(false);
  readonly errorMessage = signal('');
  readonly successMessage = signal('');

  // Sección 1: Filtros y alta rápida de cuenta
  readonly showNewAccountForm = signal(false);
  readonly accountCurrencyFilter = signal('ALL');
  readonly accountSearchTerm = signal('');

  readonly newOwnerName = signal('');
  readonly newAccountName = signal('');
  readonly newAccountCode = signal('COP');
  readonly newOpeningBalance = signal<number>(0);

  // Sección 2: Resumen diario y formulario de arqueo
  readonly selectedSummaryDate = signal(getTodayIsoDate());
  readonly closingDate = signal(getTodayIsoDate());
  readonly closingCutoff = signal(getCurrentCutoffPeriod());
  readonly closingOwnerAccountId = signal('');
  readonly closingAccountCode = signal('COP');
  readonly closingExpectedBalance = signal<number>(0);
  readonly closingActualBalance = signal<number>(0);
  readonly closingNotes = signal('');

  readonly filteredAccountBalances = computed(() => {
    const currency = this.accountCurrencyFilter();
    const term = this.accountSearchTerm().trim().toLowerCase();

    return this.accountBalances().filter((row) => {
      const matchesCurrency = currency === 'ALL' || row.account_code === currency;
      const matchesTerm =
        !term ||
        row.account_name.toLowerCase().includes(term) ||
        row.owner_name.toLowerCase().includes(term) ||
        row.account_code.toLowerCase().includes(term);

      return matchesCurrency && matchesTerm;
    });
  });

  readonly accountNameMap = computed(() => {
    const map = new Map<string, OwnerAccountBalance>();
    for (const acc of this.accountBalances()) {
      map.set(acc.owner_account_id, acc);
    }
    return map;
  });

  readonly previewDifference = computed(() =>
    calculateClosingDifferencePreview(this.closingExpectedBalance(), this.closingActualBalance())
  );

  async ngOnInit(): Promise<void> {
    await this.loadAll();
  }

  canEditOpeningBalance(): boolean {
    const role = this.supabase.currentProfile()?.role;
    return role === 'admin' || role === 'operador_control';
  }

  editOpeningBalance(row: OwnerAccountBalance): void {
    this.editingOpeningAccount.set(row);
    this.editOpeningNewBalance.set(Number(row.opening_balance));
    this.editOpeningReason.set('');
    this.errorMessage.set('');
    this.successMessage.set('');
  }

  closeOpeningBalanceModal(): void {
    this.editingOpeningAccount.set(null);
  }

  async submitOpeningBalanceCorrection(): Promise<void> {
    const row = this.editingOpeningAccount();
    if (!row) return;
    const parsed = Number(this.editOpeningNewBalance());
    if (!Number.isFinite(parsed)) {
      this.errorMessage.set('El balance inicial ingresado no es un número válido.');
      return;
    }
    const reason = this.editOpeningReason().trim();
    if (!reason) {
      this.errorMessage.set('El motivo de ajuste de apertura es obligatorio.');
      return;
    }
    this.savingOpeningEdit.set(true);
    this.errorMessage.set('');
    this.successMessage.set('');
    const { error } = await this.supabase.correctOwnerAccountOpeningBalance({
      p_owner_account_id: row.owner_account_id,
      p_new_opening_balance: parsed,
      p_reason: reason,
    });
    this.savingOpeningEdit.set(false);
    if (error) {
      this.errorMessage.set(`Error al corregir balance inicial: ${error.message}`);
      return;
    }
    this.editingOpeningAccount.set(null);
    this.successMessage.set(
      `Balance inicial de ${row.account_name} actualizado a ${parsed.toFixed(4)} ${row.account_code}.`
    );
    await this.loadAll();
  }

  getAccountLabelById(ownerAccountId: string): string {
    const acc = this.accountBalances().find((a) => a.owner_account_id === ownerAccountId);
    return acc ? `${acc.account_name} (${acc.owner_name} — ${acc.account_code})` : ownerAccountId.slice(0, 8);
  }

  exportClosingExcel(): void {
    const saldosPorDueno = this.accountBalances().map((b) => ({
      Cuenta: b.account_name,
      Dueño: b.owner_name,
      Moneda: b.account_code,
      'Balance Actual': b.current_balance,
      Movimientos: b.movements_count,
    }));

    const sinDuenoJefe = this.unassignedSummary().map((u) => ({
      Moneda: u.account_code,
      Ingresos: u.total_inflows,
      Egresos: u.total_outflows,
      'Salidas del Jefe': u.boss_outflows,
      'Balance Neto': u.net_balance,
      Movimientos: u.movements_count,
    }));

    const resumenDiario = this.dailySummary().map((d) => ({
      Moneda: d.account_code,
      Ingresos: d.total_ingresos,
      Egresos: d.total_egresos,
      'Gastos Bancarios': d.total_bank_fees,
      'Balance Neto del día': d.net_day_balance,
    }));

    const arqueosGuardados = this.closingHistory().map((c) => ({
      Fecha: c.closing_date,
      Moneda: c.account_code,
      Esperado: c.expected_balance,
      'Físico Contado': c.actual_balance,
      Diferencia: c.difference,
      Notas: c.notes ?? '',
    }));

    this.excelExport.exportToExcel(`cierre-caja-${this.selectedSummaryDate()}.xlsx`, [
      { sheetName: 'Saldos por Dueño', rows: saldosPorDueno },
      { sheetName: 'Sin Dueño - Jefe', rows: sinDuenoJefe },
      { sheetName: 'Resumen Diario', rows: resumenDiario },
      { sheetName: 'Arqueos Guardados', rows: arqueosGuardados },
    ]);

    this.successMessage.set('Archivo Excel de cierre descargado correctamente.');
  }

  async loadAll(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const [currenciesRes, balancesRes, unassignedRes, summaryRes, closingsRes, openingRes] =
      await Promise.all([
        this.supabase.getBinanceAccounts(),
        this.supabase.getOwnerAccountsBalance(),
        this.supabase.getUnassignedAccountSummary(),
        this.supabase.getDailyCashClosingSummary(this.selectedSummaryDate()),
        this.supabase.getDailyCashClosings(50),
        this.supabase.getOwnerAccountOpeningHistory(undefined, 100),
      ]);

    this.loading.set(false);

    const firstError =
      currenciesRes.error ??
      balancesRes.error ??
      unassignedRes.error ??
      summaryRes.error ??
      closingsRes.error;
    if (firstError) {
      this.errorMessage.set(`No se pudieron cargar los datos de cierre: ${firstError.message}`);
      return;
    }

    const currencyList = currenciesRes.data ?? [];
    this.currencies.set(currencyList);
    this.accountBalances.set(balancesRes.data ?? []);
    this.unassignedSummary.set(unassignedRes.data ?? []);
    this.dailySummary.set(summaryRes.data ?? []);
    this.closingHistory.set(closingsRes.data ?? []);
    this.openingHistory.set(openingRes.data ?? []);

    if (currencyList.length > 0) {
      if (!currencyList.some((c) => c.code === this.newAccountCode())) {
        this.newAccountCode.set(currencyList[0].code);
      }
      if (!currencyList.some((c) => c.code === this.closingAccountCode())) {
        this.closingAccountCode.set(currencyList[0].code);
      }
    }

    this.syncExpectedBalanceFromSelection();
  }

  async onSummaryDateChange(date: string): Promise<void> {
    this.selectedSummaryDate.set(date);
    this.closingDate.set(date);
    this.loadingSummary.set(true);
    this.errorMessage.set('');

    const { data, error } = await this.supabase.getDailyCashClosingSummary(date);
    this.loadingSummary.set(false);

    if (error) {
      this.errorMessage.set(`No se pudo consultar el resumen diario: ${error.message}`);
      return;
    }

    this.dailySummary.set(data ?? []);
    if (!this.closingOwnerAccountId()) {
      this.syncExpectedBalanceFromSelection();
    }
  }

  toggleNewAccountForm(): void {
    this.errorMessage.set('');
    this.successMessage.set('');
    this.showNewAccountForm.update((open) => !open);
  }

  cancelNewAccount(): void {
    this.newOwnerName.set('');
    this.newAccountName.set('');
    this.newOpeningBalance.set(0);
    this.showNewAccountForm.set(false);
  }

  onNewBalanceChange(value: string | number): void {
    const parsed = Number(value);
    this.newOpeningBalance.set(Number.isFinite(parsed) ? parsed : 0);
  }

  onExpectedBalanceChange(value: string | number): void {
    const parsed = Number(value);
    this.closingExpectedBalance.set(Number.isFinite(parsed) ? parsed : 0);
  }

  onActualBalanceChange(value: string | number): void {
    const parsed = Number(value);
    this.closingActualBalance.set(Number.isFinite(parsed) ? parsed : 0);
  }

  onAccountCurrencyFilterChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    this.accountCurrencyFilter.set(target.value);
  }

  onClosingOwnerAccountChange(ownerAccountId: string): void {
    this.closingOwnerAccountId.set(ownerAccountId);
    if (ownerAccountId) {
      const account = this.accountNameMap().get(ownerAccountId);
      if (account) {
        this.closingAccountCode.set(account.account_code);
        this.closingExpectedBalance.set(Number(account.current_balance));
        return;
      }
    }
    this.syncExpectedBalanceFromSelection();
  }

  onClosingCurrencyChange(accountCode: string): void {
    this.closingAccountCode.set(accountCode);
    this.syncExpectedBalanceFromSelection();
  }

  private syncExpectedBalanceFromSelection(): void {
    const selectedAccountId = this.closingOwnerAccountId();
    if (selectedAccountId) {
      const account = this.accountNameMap().get(selectedAccountId);
      if (account) {
        this.closingExpectedBalance.set(Number(account.current_balance));
        return;
      }
    }

    const code = this.closingAccountCode();
    const summaryRow = this.dailySummary().find((row) => row.account_code === code);
    this.closingExpectedBalance.set(summaryRow ? Number(summaryRow.net_day_balance) : 0);
  }

  async submitNewAccount(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    const ownerName = this.newOwnerName().trim();
    const accountName = this.newAccountName().trim();
    const accountCode = this.newAccountCode();
    const openingBalance = this.newOpeningBalance();

    if (!ownerName) {
      this.errorMessage.set('Debes ingresar el nombre del dueño de la cuenta.');
      return;
    }

    if (!accountName) {
      this.errorMessage.set('Debes ingresar el nombre de la cuenta.');
      return;
    }

    if (!accountCode) {
      this.errorMessage.set('Debes seleccionar una moneda válida.');
      return;
    }

    if (!Number.isFinite(openingBalance)) {
      this.errorMessage.set('El balance inicial debe ser un número válido.');
      return;
    }

    this.savingAccount.set(true);
    const { data, error } = await this.supabase.createOwnerAccount({
      owner_name: ownerName,
      account_name: accountName,
      account_code: accountCode,
      opening_balance: openingBalance,
    });
    this.savingAccount.set(false);

    if (error || !data) {
      if (error?.code === '23505') {
        this.errorMessage.set('Ya existe una cuenta registrada con ese nombre. Elige otro nombre.');
      } else {
        this.errorMessage.set(error?.message ?? 'No se pudo guardar la cuenta.');
      }
      return;
    }

    this.successMessage.set(
      `Cuenta "${data.account_name}" (${data.account_code}) de ${data.owner_name} creada correctamente.`
    );
    this.cancelNewAccount();
    await this.loadAll();
  }

  async submitDailyClosing(): Promise<void> {
    this.errorMessage.set('');
    this.successMessage.set('');

    const expected = this.closingExpectedBalance();
    const actual = this.closingActualBalance();

    if (!Number.isFinite(expected) || !Number.isFinite(actual)) {
      this.errorMessage.set('El balance esperado y el balance real deben ser valores numéricos válidos.');
      return;
    }

    if (!this.closingAccountCode()) {
      this.errorMessage.set('Debes seleccionar la moneda del cierre.');
      return;
    }

    this.savingClosing.set(true);
    const { data, error } = await this.supabase.createDailyCashClosing({
      closing_date: this.closingDate(),
      cutoff_period: this.closingCutoff(),
      owner_account_id: this.closingOwnerAccountId() || null,
      account_code: this.closingAccountCode(),
      expected_balance: expected,
      actual_balance: actual,
      notes: this.closingNotes().trim() || null,
    });
    this.savingClosing.set(false);

    if (error || !data) {
      this.errorMessage.set(error?.message ?? 'No se pudo registrar el cierre diario.');
      return;
    }

    const diffLabel = this.getDifferenceStatusLabel(data.difference);
    const diffSign = data.difference > 0 ? '+' : '';
    this.successMessage.set(
      `Cierre registrado (${data.account_code} · ${data.closing_date}). Diferencia oficial: ${diffSign}${data.difference} (${diffLabel}).`
    );
    this.closingNotes.set('');
    await this.loadAll();
  }

  async goToAccountMovements(ownerAccountId: string): Promise<void> {
    await this.router.navigate(['/caja'], {
      queryParams: { ownerAccountId },
    });
  }

  getClosingAccountLabel(item: DailyCashClosingRecord): string {
    if (!item.owner_account_id) {
      return 'Cierre general';
    }
    const found = this.accountNameMap().get(item.owner_account_id);
    return found ? `${found.account_name} (${found.owner_name})` : 'Cuenta registrada';
  }

  getDifferenceStatusLabel(difference: number | null): string {
    if (difference === null) {
      return 'Sin calcular';
    }
    if (difference === 0) {
      return 'Cuadre exacto';
    }
    return difference > 0 ? 'Sobrante' : 'Faltante';
  }

  getDifferenceBadgeClass(difference: number): string {
    if (difference === 0) {
      return 'bg-emerald-100 text-emerald-800';
    }
    if (difference > 0) {
      return 'bg-sky-100 text-sky-800';
    }
    return 'bg-rose-100 text-rose-800';
  }

  getDifferenceBoxClass(difference: number | null): string {
    if (difference === null) {
      return 'bg-slate-50 border-slate-200 text-slate-600';
    }
    if (difference === 0) {
      return 'bg-emerald-50 border-emerald-200 text-emerald-800';
    }
    if (difference > 0) {
      return 'bg-sky-50 border-sky-200 text-sky-800';
    }
    return 'bg-rose-50 border-rose-200 text-rose-800';
  }
}
