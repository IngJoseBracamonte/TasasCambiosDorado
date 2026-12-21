import { DecimalPipe } from '@angular/common';
import { Component, computed, inject, OnInit, signal, viewChild } from '@angular/core';
import { FormsModule } from '@angular/forms';
import {
  BinanceAccount,
  Cutoff,
  CashLedgerEntry,
  formatShortDateTime,
  getCashCategoryLabel,
  getCutoffStatusLabel,
  getOrderStatusLabel,
  getTodayIsoDate,
  isOwnerAccountCompatible,
  OrderProfitability,
  OwnerAccount,
  RemittanceOrder,
} from '../../models/accounting.models';
import {
  buildOrderMovementRows,
  summarizeOrderMovementRows,
} from '../../models/order-financial-detail.models';
import { ExcelExportService } from '../../services/excel-export.service';
import { SupabaseService } from '../../services/supabase.service';
import { FinancialCorrectionWorkspaceComponent } from '../../shared/financial-correction-workspace.component';
import { OrderFinancialDetailComponent } from '../../shared/order-financial-detail.component';

@Component({
  selector: 'app-cortes',
  standalone: true,
  imports: [
    FormsModule,
    DecimalPipe,
    FinancialCorrectionWorkspaceComponent,
    OrderFinancialDetailComponent,
  ],
  template: `
    <div class="max-w-7xl mx-auto p-4 sm:p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold text-slate-900">Cortes Contables</h1>
          <p class="text-sm text-slate-500">
            Crea cortes reales por rango de fechas, asigna órdenes pendientes y congela la foto del cierre.
          </p>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <button
            type="button"
            (click)="exportCutoffsExcel()"
            [disabled]="loading() || cutoffs().length === 0"
            class="px-4 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-white text-sm font-medium disabled:opacity-50 transition"
          >
            Exportar Cortes a Excel
          </button>

          <button
            type="button"
            (click)="loadData()"
            [disabled]="loading()"
            class="px-4 py-2 rounded-lg border border-slate-300 bg-white text-sm font-medium text-slate-700 hover:bg-slate-50 disabled:opacity-50 transition"
          >
            {{ loading() ? 'Actualizando...' : 'Actualizar' }}
          </button>
        </div>
      </div>

      @if (errorMessage()) {
        <div class="p-3 rounded-lg bg-red-50 border border-red-200 text-red-700 text-sm">
          {{ errorMessage() }}
        </div>
      }

      @if (successMessage()) {
        <div class="p-3 rounded-lg bg-emerald-50 border border-emerald-200 text-emerald-700 text-sm">
          {{ successMessage() }}
        </div>
      }

      <div class="grid grid-cols-1 lg:grid-cols-12 gap-6">
        <!-- Crear Nuevo Corte -->
        <section class="lg:col-span-4 bg-white rounded-2xl border border-slate-200 p-5 shadow-sm h-fit">
          <h2 class="font-bold text-slate-800 text-lg mb-4">Nuevo Corte</h2>

          <form (ngSubmit)="onCreateCutoff()" class="space-y-4">
            <div>
              <label for="cutoff-name" class="block text-xs font-medium text-slate-700 mb-1">
                Nombre del Corte
              </label>
              <input
                id="cutoff-name"
                type="text"
                name="cutoffName"
                [ngModel]="newName()"
                (ngModelChange)="newName.set($event)"
                placeholder="Ej. Corte Quincenal Dic 1-14"
                required
                class="w-full px-3 py-2 rounded-lg border border-slate-300 text-sm focus:ring-2 focus:ring-amber-500 outline-none"
              />
            </div>

            <div class="grid grid-cols-2 gap-3">
              <div>
                <label for="cutoff-start" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha Inicio
                </label>
                <input
                  id="cutoff-start"
                  type="date"
                  name="cutoffStart"
                  [ngModel]="newStartDate()"
                  (ngModelChange)="newStartDate.set($event)"
                  required
                  class="w-full px-3 py-2 rounded-lg border border-slate-300 text-sm focus:ring-2 focus:ring-amber-500 outline-none"
                />
              </div>

              <div>
                <label for="cutoff-end" class="block text-xs font-medium text-slate-700 mb-1">
                  Fecha Fin
                </label>
                <input
                  id="cutoff-end"
                  type="date"
                  name="cutoffEnd"
                  [ngModel]="newEndDate()"
                  (ngModelChange)="newEndDate.set($event)"
                  required
                  class="w-full px-3 py-2 rounded-lg border border-slate-300 text-sm focus:ring-2 focus:ring-amber-500 outline-none"
                />
              </div>
            </div>

            <div>
              <label for="cutoff-notes" class="block text-xs font-medium text-slate-700 mb-1">
                Notas (opcional)
              </label>
              <input
                id="cutoff-notes"
                type="text"
                name="cutoffNotes"
                [ngModel]="newNotes()"
                (ngModelChange)="newNotes.set($event)"
                placeholder="Observaciones del período"
                class="w-full px-3 py-2 rounded-lg border border-slate-300 text-sm focus:ring-2 focus:ring-amber-500 outline-none"
              />
            </div>

            <button
              type="submit"
              [disabled]="submitting()"
              class="w-full py-2.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white font-semibold text-sm disabled:opacity-50 transition"
            >
              {{ submitting() ? 'Creando...' : 'Crear Corte' }}
            </button>
          </form>
        </section>

        <!-- Lista de Cortes -->
        <section class="lg:col-span-8 bg-white rounded-2xl border border-slate-200 p-5 shadow-sm">
          <div class="flex flex-wrap items-center justify-between gap-3 mb-4">
            <h2 class="font-bold text-slate-800 text-lg">Cortes Registrados</h2>
            <span class="text-xs text-slate-500">{{ cutoffs().length }} corte(s)</span>
          </div>

          @if (loading() && cutoffs().length === 0) {
            <p class="text-sm text-slate-500 py-6 text-center">Cargando cortes...</p>
          } @else if (cutoffs().length === 0) {
            <p class="text-sm text-slate-500 py-6 text-center">
              Aún no hay cortes registrados. Crea el primero desde el formulario.
            </p>
          } @else {
            <div class="space-y-4">
              @for (cutoff of cutoffs(); track cutoff.id) {
                <div class="border border-slate-200 rounded-xl p-4 space-y-3">
                  <div class="flex flex-wrap items-start justify-between gap-3">
                    <div>
                      <div class="flex items-center gap-2">
                        <h3 class="font-semibold text-slate-900">{{ cutoff.name }}</h3>
                        <span
                          class="text-xs font-semibold px-2.5 py-0.5 rounded-full"
                          [class.bg-emerald-100]="cutoff.status === 'ABIERTO'"
                          [class.text-emerald-800]="cutoff.status === 'ABIERTO'"
                          [class.bg-slate-200]="cutoff.status === 'CERRADO'"
                          [class.text-slate-800]="cutoff.status === 'CERRADO'"
                          [class.bg-amber-100]="cutoff.status === 'REABIERTO'"
                          [class.text-amber-800]="cutoff.status === 'REABIERTO'"
                        >
                          {{ statusLabel(cutoff.status) }}
                        </span>
                      </div>
                      <p class="text-xs text-slate-500 mt-0.5">
                        Período: {{ cutoff.start_date }} al {{ cutoff.end_date }}
                        @if (cutoff.notes) {
                          · {{ cutoff.notes }}
                        }
                      </p>
                    </div>

                    <div class="flex flex-wrap items-center gap-2">
                      @if (cutoff.status === 'ABIERTO' || cutoff.status === 'REABIERTO') {
                        <button
                          type="button"
                          (click)="onCloseCutoff(cutoff)"
                          [disabled]="submitting()"
                          class="px-3 py-1.5 rounded-lg bg-slate-800 hover:bg-slate-900 text-white text-xs font-semibold disabled:opacity-50 transition"
                        >
                          Cerrar Corte
                        </button>
                      } @else {
                        <button
                          type="button"
                          (click)="onReopenCutoff(cutoff)"
                          [disabled]="submitting()"
                          class="px-3 py-1.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-xs font-semibold disabled:opacity-50 transition"
                        >
                          Reabrir Corte
                        </button>
                      }
                    </div>
                  </div>

                  @if (cutoff.status === 'CERRADO') {
                    <div class="grid grid-cols-2 sm:grid-cols-6 gap-2 pt-2 border-t border-slate-100 text-xs">
                      <div class="bg-slate-50 rounded-lg p-2">
                        <p class="text-slate-500">Órdenes</p>
                        <p class="font-bold text-slate-800">{{ cutoff.snapshot_orders_count ?? 0 }}</p>
                      </div>
                      <div class="bg-slate-50 rounded-lg p-2">
                        <p class="text-slate-500">Volumen</p>
                        <p class="font-bold text-slate-800">
                          {{ cutoff.snapshot_volume_usdt ?? 0 | number: '1.2-2' }} USDT
                        </p>
                      </div>
                      <div class="bg-slate-50 rounded-lg p-2">
                        <p class="text-slate-500">Utilidad Bruta</p>
                        <p class="font-bold text-slate-800">
                          {{ cutoff.snapshot_gross_profit_usdt ?? 0 | number: '1.2-2' }} USDT
                        </p>
                      </div>
                      <div class="bg-slate-50 rounded-lg p-2">
                        <p class="text-slate-500">Gastos Bancarios</p>
                        <p class="font-bold text-red-600">
                          {{ cutoff.snapshot_bank_fees_usdt ?? 0 | number: '1.2-2' }} USDT
                        </p>
                      </div>
                      <div class="bg-slate-50 rounded-lg p-2">
                        <p class="text-slate-500">Gastos Operativos</p>
                        <p class="font-bold text-amber-700">
                          {{ cutoff.snapshot_operating_expenses_usdt ?? 0 | number: '1.2-2' }} USDT
                        </p>
                      </div>
                      <div class="bg-emerald-50 rounded-lg p-2">
                        <p class="text-emerald-700">Utilidad Neta</p>
                        <p class="font-bold text-emerald-700">
                          {{ cutoff.snapshot_net_profit_usdt ?? 0 | number: '1.2-2' }} USDT
                        </p>
                      </div>
                    </div>
                  }
                </div>
              }
            </div>
          }
        </section>
      </div>

      <!-- Bandeja de Órdenes Pendientes de Asignar -->
      <section class="bg-white rounded-2xl border border-slate-200 shadow-sm overflow-hidden">
        <div class="p-5 border-b border-slate-200 flex flex-wrap items-center justify-between gap-4">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Órdenes Pendientes de Asignar a Corte</h2>
            <p class="text-xs text-slate-500">
              Selecciona una o más órdenes y asígnalas a un corte abierto o reabierto.
            </p>
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <select
              name="targetCutoff"
              [ngModel]="selectedCutoffId()"
              (ngModelChange)="selectedCutoffId.set($event)"
              class="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white focus:ring-2 focus:ring-amber-500 outline-none"
            >
              <option value="">Seleccionar corte destino...</option>
              @for (cutoff of assignableCutoffs(); track cutoff.id) {
                <option [value]="cutoff.id">
                  {{ cutoff.name }} ({{ statusLabel(cutoff.status) }})
                </option>
              }
            </select>

            <input
              type="text"
              name="assignNotes"
              [ngModel]="assignNotes()"
              (ngModelChange)="assignNotes.set($event)"
              placeholder="Nota opcional"
              class="px-3 py-2 rounded-lg border border-slate-300 text-sm focus:ring-2 focus:ring-amber-500 outline-none"
            />

            <button
              type="button"
              (click)="onAssignOrders()"
              [disabled]="submitting() || selectedCount() === 0 || !selectedCutoffId()"
              class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold disabled:opacity-50 transition"
            >
              Asignar al Corte ({{ selectedCount() }})
            </button>
          </div>
        </div>

        @if (pendingOrders().length === 0) {
          <p class="p-6 text-center text-sm text-slate-500">
            No hay órdenes pendientes de asignar a corte.
          </p>
        } @else {
          <div class="overflow-x-auto">
            <table class="min-w-full text-sm text-left">
              <thead class="bg-slate-50 text-xs uppercase text-slate-500 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">
                    <input
                      type="checkbox"
                      [checked]="allSelected()"
                      (change)="toggleAll($event)"
                      aria-label="Seleccionar todas las órdenes"
                    />
                  </th>
                  <th class="px-4 py-3">Comprobante</th>
                  <th class="px-4 py-3">Proceso</th>
                  <th class="px-4 py-3">Ingresado el</th>
                  <th class="px-4 py-3">Ruta</th>
                  <th class="px-4 py-3 text-right">Recibido / Por cobrar</th>
                  <th class="px-4 py-3 text-right">Entregar</th>
                  <th class="px-4 py-3">Estado</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (order of pendingOrders(); track order.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3">
                      <input
                        type="checkbox"
                        [checked]="isSelected(order.id)"
                        (change)="toggleOrder(order.id)"
                        aria-label="Seleccionar orden"
                      />
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-slate-700">
                      {{ order.voucher_date || order.operation_date }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-slate-600">
                      {{ order.processed_date || order.operation_date }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-slate-500 text-xs">
                      {{ formatShortDate(order.entered_at || order.created_at) }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap font-medium text-slate-800">
                      {{ order.origin_account }} → {{ order.destination_account }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-right text-slate-700">
                      @if (order.calculation_mode === 'INVERSE' && order.receivable_status === 'PENDING') {
                        Por cobrar:
                      }
                      {{ order.amount_received_origin | number: '1.2-2' }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-right font-semibold text-slate-900">
                      {{ order.amount_to_deliver_dest | number: '1.2-2' }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap">
                      <span class="px-2 py-0.5 rounded-full text-xs font-medium bg-slate-100 text-slate-700">
                        {{ orderStatusLabel(order.status) }}
                      </span>
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </section>

      <section class="bg-white rounded-2xl border border-slate-200 shadow-sm overflow-hidden">
        <div class="p-5 border-b border-slate-200 flex flex-wrap items-center justify-between gap-4">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Detalle de ingresos y envíos por orden</h2>
            <p class="text-xs text-slate-500">
              Revisa cada ingreso, cuenta receptora, envío parcial y gasto bancario.
            </p>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <select
              aria-label="Filtrar detalle de órdenes por corte"
              [value]="orderReportCutoffId()"
              (change)="onOrderReportCutoffChange($event)"
              class="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white"
            >
              <option value="ALL">Todos los cortes</option>
              <option value="UNASSIGNED">Órdenes sin corte</option>
              @for (cutoff of cutoffs(); track cutoff.id) {
                <option [value]="cutoff.id">{{ cutoff.name }}</option>
              }
            </select>
            <button
              type="button"
              (click)="loadOrderReport()"
              [disabled]="orderReportLoading()"
              class="px-3 py-2 rounded-lg border border-slate-300 bg-white text-sm font-medium text-slate-700 hover:bg-slate-50 disabled:opacity-50"
            >
              {{ orderReportLoading() ? 'Cargando...' : 'Actualizar detalle' }}
            </button>
            <button
              type="button"
              (click)="exportOrderReportExcel()"
              [disabled]="orderReportLoading() || reportOrders().length === 0"
              class="px-3 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-700 text-sm font-semibold text-white disabled:opacity-50"
            >
              Exportar detalle a Excel
            </button>
            @if (orderReportCutoffId() !== 'ALL' && orderReportCutoffId() !== 'UNASSIGNED') {
              <button
                type="button"
                (click)="recalculateFilteredCutoff()"
                [disabled]="submitting() || orderReportLoading() || reportOrders().length === 0"
                class="px-3 py-2 rounded-lg bg-indigo-600 hover:bg-indigo-700 text-sm font-semibold text-white disabled:opacity-50"
              >
                {{ submitting() ? 'Recalculando...' : 'Recalcular corte filtrado' }}
              </button>
            }
          </div>
        </div>

        @if (orderReportError()) {
          <p class="mx-5 mt-4 rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">
            {{ orderReportError() }}
          </p>
        }

        @if (orderReportLoading() && reportOrders().length === 0) {
          <p class="p-6 text-center text-sm text-slate-500">Cargando movimientos por orden...</p>
        } @else if (reportOrders().length === 0 && !orderReportError()) {
          <p class="p-6 text-center text-sm text-slate-500">No hay órdenes para el filtro seleccionado.</p>
        } @else if (reportOrders().length > 0) {
          <div class="overflow-x-auto">
            <table class="min-w-full text-sm text-left">
              <thead class="bg-slate-50 text-xs uppercase text-slate-500 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Ruta</th>
                  <th class="px-4 py-3 text-right">Ingreso</th>
                  <th class="px-4 py-3">Cuenta de ingreso</th>
                  <th class="px-4 py-3 text-right">A entregar</th>
                  <th class="px-4 py-3 text-right">Ingreso USDT</th>
                  <th class="px-4 py-3 text-right">Envíos</th>
                  <th class="px-4 py-3 text-right">Gastos USDT</th>
                  <th class="px-4 py-3 text-right">Utilidad neta USDT</th>
                  <th class="px-4 py-3 text-right">Detalle</th>
                  <th class="px-4 py-3 text-right">Acciones</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (order of reportOrders(); track order.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3 whitespace-nowrap text-slate-600">{{ order.operation_date }}</td>
                    <td class="px-4 py-3 whitespace-nowrap font-medium text-slate-800">
                      {{ order.origin_account }} → {{ order.destination_account }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-right">
                      {{ order.amount_received_origin | number: '1.2-8' }} {{ order.origin_account }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap">
                      {{ orderIncomeAccountLabel(order) }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-right">
                      {{ order.amount_to_deliver_dest | number: '1.2-8' }} {{ order.destination_account }}
                    </td>
                    @if (reportOrderSummaries().get(order.id); as summary) {
                      <td class="px-4 py-3 whitespace-nowrap text-right font-mono">
                        {{ summary.incomeUsdt | number: '1.2-8' }}
                      </td>
                      <td class="px-4 py-3 whitespace-nowrap text-right">{{ summary.payoutCount }}</td>
                      <td class="px-4 py-3 whitespace-nowrap text-right font-mono">
                        {{ summary.feeUsdt | number: '1.2-8' }}
                      </td>
                      <td class="px-4 py-3 whitespace-nowrap text-right font-mono font-semibold text-amber-800">
                        {{ orderNetProfit(order.id) === null ? '—' : (orderNetProfit(order.id) | number: '1.2-8') }}
                      </td>
                    } @else {
                    <td class="px-4 py-3 text-right">—</td>
                    <td class="px-4 py-3 text-right">—</td>
                    <td class="px-4 py-3 text-right">—</td>
                    <td class="px-4 py-3 text-right">—</td>
                    }
                    <td class="px-4 py-3 text-right">
                    <button type="button" (click)="toggleReportOrderDetail(order.id)"
                      [attr.aria-expanded]="isReportOrderDetailExpanded(order.id)"
                      class="px-2.5 py-1 rounded-md border border-slate-300 text-xs text-slate-700 hover:bg-slate-50">
                      {{ isReportOrderDetailExpanded(order.id) ? 'Ocultar' : 'Ver detalle' }}
                    </button>
                    </td>
                    <td class="px-4 py-3 text-right whitespace-nowrap">
                    <div class="flex justify-end gap-1">
                      <button type="button" (click)="openOrderEditor(order)"
                        [disabled]="submitting() || correctionWorkspace()?.loading()"
                        class="rounded-md bg-amber-50 px-2 py-1 text-xs font-semibold text-amber-800 disabled:opacity-50">
                        Editar
                      </button>
                      <button type="button" (click)="recalculateOrder(order)"
                        [disabled]="submitting() || correctionWorkspace()?.loading()"
                        class="rounded-md bg-indigo-50 px-2 py-1 text-xs font-semibold text-indigo-800 disabled:opacity-50">
                        Recalcular
                      </button>
                      <button type="button" (click)="openCancelOrder(order)"
                        [disabled]="submitting() || correctionWorkspace()?.loading() || order.status === 'CANCELLED'"
                        class="rounded-md bg-rose-50 px-2 py-1 text-xs font-semibold text-rose-700 disabled:opacity-50">
                        Anular
                      </button>
                    </div>
                    </td>
                  </tr>
                  @if (isReportOrderDetailExpanded(order.id)) {
                    <tr class="bg-slate-50">
                      <td colspan="11" class="px-4 py-3">
                        <app-order-financial-detail
                          [entries]="reportOrderEntries(order.id)"
                          [ownerAccounts]="reportOwnerAccounts()"
                          [editable]="true"
                          (editRequested)="editOrderLedgerEntry($event)"
                        />
                      </td>
                    </tr>
                  }
                }
              </tbody>
            </table>
          </div>
        }
      </section>

      <app-financial-correction-workspace
        (changed)="refreshAfterFinancialCorrection()"
      />

      <section class="bg-white rounded-2xl border border-slate-200 shadow-sm overflow-hidden">
        <div class="p-5 border-b border-slate-200 flex flex-wrap items-center justify-between gap-4">
          <div>
            <h2 class="font-bold text-slate-800 text-lg">Gastos Operativos Sin Asignar</h2>
            <p class="text-xs text-slate-500">
              Salidas VES de recargas, delivery, sueldos y diferencias de avance sin corte.
            </p>
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <select
              aria-label="Corte destino para gastos operativos"
              name="operatingExpenseCutoff"
              [ngModel]="operatingExpenseCutoffId()"
              (ngModelChange)="operatingExpenseCutoffId.set($event)"
              [disabled]="assignableCutoffs().length === 0"
              class="px-3 py-2 rounded-lg border border-slate-300 text-sm bg-white focus:ring-2 focus:ring-amber-500 outline-none disabled:opacity-50"
            >
              <option value="">Seleccionar corte destino...</option>
              @for (cutoff of assignableCutoffs(); track cutoff.id) {
                <option [value]="cutoff.id">
                  {{ cutoff.name }} ({{ statusLabel(cutoff.status) }})
                </option>
              }
            </select>

            <button
              type="button"
              (click)="loadUnassignedOperatingExpenses()"
              [disabled]="operatingExpensesLoading()"
              class="px-3 py-2 rounded-lg border border-slate-300 bg-white text-sm font-medium text-slate-700 hover:bg-slate-50 disabled:opacity-50 transition"
            >
              {{ operatingExpensesLoading() ? 'Actualizando...' : 'Actualizar egresos' }}
            </button>

            <button
              type="button"
              (click)="onAssignOperatingExpenses()"
              [disabled]="submitting() || selectedOperatingExpenseCount() === 0 || !selectedOperatingExpenseCutoffIsAssignable()"
              class="px-4 py-2 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-sm font-semibold disabled:opacity-50 transition"
            >
              Asignar egresos ({{ selectedOperatingExpenseCount() }})
            </button>
          </div>
        </div>

        @if (operatingExpensesError()) {
          <div class="mx-5 mt-4 p-3 rounded-lg bg-red-50 border border-red-200 text-red-700 text-sm">
            {{ operatingExpensesError() }}
          </div>
        }

        @if (operatingExpensesLoading() && unassignedOperatingExpenses().length === 0) {
          <p class="p-6 text-center text-sm text-slate-500">Cargando egresos operativos...</p>
        } @else if (unassignedOperatingExpenses().length === 0 && !operatingExpensesError()) {
          <p class="p-6 text-center text-sm text-slate-500">
            No hay egresos operativos VES pendientes de asignar.
          </p>
        } @else if (unassignedOperatingExpenses().length > 0) {
          <div class="overflow-x-auto">
            <table class="min-w-full text-sm text-left">
              <thead class="bg-slate-50 text-xs uppercase text-slate-500 border-b border-slate-200">
                <tr>
                  <th class="px-4 py-3">
                    <input
                      type="checkbox"
                      [checked]="allOperatingExpensesSelected()"
                      (change)="toggleAllOperatingExpenses($event)"
                      aria-label="Seleccionar todos los egresos operativos"
                    />
                  </th>
                  <th class="px-4 py-3">Fecha</th>
                  <th class="px-4 py-3">Categoría</th>
                  <th class="px-4 py-3 text-right">Monto</th>
                  <th class="px-4 py-3">Nota</th>
                  <th class="px-4 py-3 text-right">Acción</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                @for (expense of unassignedOperatingExpenses(); track expense.id) {
                  <tr class="hover:bg-slate-50">
                    <td class="px-4 py-3">
                      <input
                        type="checkbox"
                        [checked]="isOperatingExpenseSelected(expense.id)"
                        (change)="toggleOperatingExpense(expense.id)"
                        aria-label="Seleccionar egreso operativo"
                      />
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-slate-600">
                      {{ expense.operation_date }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap font-medium text-slate-800">
                      {{ expense.category }}
                    </td>
                    <td class="px-4 py-3 whitespace-nowrap text-right text-slate-700">
                      {{ expense.amount | number: '1.2-4' }} {{ expense.account_code }}
                    </td>
                    <td class="px-4 py-3 text-slate-500">{{ expense.notes || '—' }}</td>
                    <td class="px-4 py-3 text-right">
                      <button
                        type="button"
                        (click)="editOperatingExpense(expense)"
                        class="px-2.5 py-1 rounded-md bg-amber-50 hover:bg-amber-100 text-amber-800 border border-amber-200 text-xs font-medium transition"
                      >
                        Editar
                      </button>
                    </td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        }
      </section>

      @if (editingOrder(); as order) {
        <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4">
          <form
            (ngSubmit)="saveOrderEdits()"
            class="max-h-[90vh] w-full max-w-xl space-y-4 overflow-y-auto rounded-xl bg-white p-6 shadow-xl"
            role="dialog"
            aria-modal="true"
            aria-labelledby="cutoff-order-edit-title"
          >
            <div>
              <h2 id="cutoff-order-edit-title" class="text-lg font-bold text-slate-800">Editar orden</h2>
              <p class="text-sm text-slate-500">{{ order.id }} · {{ order.operation_date }}</p>
            </div>
            @if (isOrderInClosedCutoff(order)) {
              <p class="rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-800">
                El corte está cerrado. La corrección quedará auditada y no modificará el snapshot original.
              </p>
            }
            @if (orderReportError()) {
              <p class="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">{{ orderReportError() }}</p>
            }
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="text-xs font-medium text-slate-700">
                Moneda origen
                <select [ngModel]="editOriginAccount()" (ngModelChange)="onEditOriginAccountChange($event)"
                  name="editOriginAccount" required class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  @for (account of visibleOriginAccounts(); track account.code) {
                    <option [value]="account.code">{{ account.code }} — {{ account.name }}</option>
                  }
                </select>
              </label>
              <label class="text-xs font-medium text-slate-700">
                Moneda destino
                <select [ngModel]="editDestinationAccount()" (ngModelChange)="editDestinationAccount.set($event)"
                  name="editDestinationAccount" required class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                  @for (account of visibleDestinationAccounts(); track account.code) {
                    <option [value]="account.code">{{ account.code }} — {{ account.name }}</option>
                  }
                </select>
              </label>
            </div>
            <label class="block text-xs font-medium text-slate-700">
              Cuenta receptora
              <select [ngModel]="editOriginOwnerAccountId()" (ngModelChange)="editOriginOwnerAccountId.set($event)"
                name="editOriginOwnerAccountId" class="mt-1 w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm">
                <option value="">Sin cuenta asignada</option>
                @for (account of compatibleOwnerAccounts(); track account.id) {
                  <option [value]="account.id">{{ account.owner_name }} — {{ account.account_name }} ({{ account.account_code }})</option>
                }
              </select>
            </label>
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="text-xs font-medium text-slate-700">
                Monto recibido
                <input type="number" min="0.0001" step="0.0001" required
                  [ngModel]="editAmountReceived()" (ngModelChange)="editAmountReceived.set(+$event)"
                  name="editAmountReceived" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
              <label class="text-xs font-medium text-slate-700">
                Monto a entregar
                <input type="number" min="0.0001" step="0.0001" required
                  [ngModel]="editAmountToDeliver()" (ngModelChange)="editAmountToDeliver.set(+$event)"
                  name="editAmountToDeliver" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
              </label>
            </div>
            <label class="block text-xs font-medium text-slate-700">
              {{ order.bot_quote_mode === 'RATE' ? 'Tasa de la orden' : 'Valor de tarifa / porcentaje' }}
              <input type="number" [min]="order.bot_quote_mode === 'RATE' ? 0.0001 : 0" step="0.0001" required
                [ngModel]="editBotQuoteValue()" (ngModelChange)="editBotQuoteValue.set(+$event)"
                name="editBotQuoteValue" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm" />
            </label>
            <label class="block text-xs font-medium text-slate-700">
              Motivo obligatorio
              <textarea required rows="2" [ngModel]="editReason()" (ngModelChange)="editReason.set($event)"
                name="editReason" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"></textarea>
            </label>
            <div class="flex justify-end gap-2 border-t border-slate-100 pt-3">
              <button type="button" (click)="closeOrderEditor()" [disabled]="submitting()"
                class="rounded-lg border border-slate-300 px-4 py-2 text-sm text-slate-700">Cancelar</button>
              <button type="submit" [disabled]="submitting()"
                class="rounded-lg bg-amber-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
                {{ submitting() ? 'Guardando...' : 'Guardar corrección' }}
              </button>
            </div>
          </form>
        </div>
      }

      @if (cancelingOrder(); as order) {
        <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4">
          <form (ngSubmit)="confirmCancelOrder()" class="w-full max-w-md space-y-4 rounded-xl bg-white p-6 shadow-xl"
            role="dialog" aria-modal="true" aria-labelledby="cutoff-order-cancel-title">
            <div>
              <h2 id="cutoff-order-cancel-title" class="font-bold text-rose-700">Anular orden</h2>
              <p class="text-xs text-slate-500">{{ order.origin_account }} → {{ order.destination_account }} · {{ order.id }}</p>
            </div>
            @if (orderReportError()) {
              <p class="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">{{ orderReportError() }}</p>
            }
            <label class="block text-xs font-medium text-slate-700">
              Motivo obligatorio
              <textarea required rows="3" [ngModel]="cancelReason()" (ngModelChange)="cancelReason.set($event)"
                name="cancelReason" class="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2 text-sm"></textarea>
            </label>
            <div class="flex justify-end gap-2">
              <button type="button" (click)="cancelingOrder.set(null)" [disabled]="submitting()"
                class="rounded-lg border border-slate-300 px-4 py-2 text-sm">Volver</button>
              <button type="submit" [disabled]="submitting() || !cancelReason().trim()"
                class="rounded-lg bg-rose-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-50">
                {{ submitting() ? 'Anulando...' : 'Confirmar anulación' }}
              </button>
            </div>
          </form>
        </div>
      }
    </div>
  `,
})
export class CortesComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private excelExport = inject(ExcelExportService);
  readonly correctionWorkspace = viewChild(FinancialCorrectionWorkspaceComponent);

  readonly cutoffs = signal<Cutoff[]>([]);
  readonly pendingOrders = signal<RemittanceOrder[]>([]);
  readonly reportOrders = signal<RemittanceOrder[]>([]);
  readonly reportOrderProfitability = signal<OrderProfitability[]>([]);
  readonly currencyAccounts = signal<BinanceAccount[]>([]);
  readonly reportLedgerEntries = signal<CashLedgerEntry[]>([]);
  readonly reportOwnerAccounts = signal<OwnerAccount[]>([]);
  readonly orderReportCutoffId = signal('ALL');
  readonly expandedReportOrderIds = signal<Set<string>>(new Set());
  readonly orderReportLoading = signal(false);
  readonly orderReportError = signal<string | null>(null);
  readonly editingOrder = signal<RemittanceOrder | null>(null);
  readonly editOriginAccount = signal('');
  readonly editDestinationAccount = signal('');
  readonly initialOriginOwnerAccountId = signal('');
  readonly editOriginOwnerAccountId = signal('');
  readonly editAmountReceived = signal(0);
  readonly editAmountToDeliver = signal(0);
  readonly editBotQuoteValue = signal(0);
  readonly editReason = signal('');
  readonly cancelingOrder = signal<RemittanceOrder | null>(null);
  readonly cancelReason = signal('');
  readonly unassignedOperatingExpenses = signal<CashLedgerEntry[]>([]);
  readonly selectedOrderIds = signal<Set<string>>(new Set());
  readonly selectedOperatingExpenseIds = signal<Set<string>>(new Set());
  readonly selectedCutoffId = signal<string>('');
  readonly operatingExpenseCutoffId = signal<string>('');
  readonly assignNotes = signal<string>('');

  readonly newName = signal<string>('');
  readonly newStartDate = signal<string>(getTodayIsoDate());
  readonly newEndDate = signal<string>(getTodayIsoDate());
  readonly newNotes = signal<string>('');

  readonly loading = signal<boolean>(false);
  readonly operatingExpensesLoading = signal<boolean>(false);
  readonly operatingExpensesError = signal<string | null>(null);
  readonly submitting = signal<boolean>(false);
  readonly errorMessage = signal<string | null>(null);
  readonly successMessage = signal<string | null>(null);

  readonly visibleOriginAccounts = computed(() =>
    this.currencyAccounts().filter((account) => account.is_active && account.can_receive !== false)
  );
  readonly visibleDestinationAccounts = computed(() =>
    this.currencyAccounts().filter((account) => account.is_active && account.can_send !== false)
  );
  readonly compatibleOwnerAccounts = computed(() => {
    const origin = this.editOriginAccount();
    return this.reportOwnerAccounts().filter(
      (account) => account.is_active && (!origin || isOwnerAccountCompatible(account.account_code, origin))
    );
  });
  readonly reportProfitabilityById = computed(
    () => new Map(this.reportOrderProfitability().map((order) => [order.order_id, order]))
  );

  readonly assignableCutoffs = computed(() =>
    this.cutoffs().filter((c) => c.status === 'ABIERTO' || c.status === 'REABIERTO')
  );
  readonly selectedOperatingExpenseCutoffIsAssignable = computed(() =>
    this.assignableCutoffs().some((cutoff) => cutoff.id === this.operatingExpenseCutoffId())
  );

  readonly selectedCount = computed(() => this.selectedOrderIds().size);
  readonly selectedOperatingExpenseCount = computed(
    () => this.selectedOperatingExpenseIds().size
  );

  readonly allSelected = computed(() => {
    const orders = this.pendingOrders();
    return orders.length > 0 && orders.every((o) => this.selectedOrderIds().has(o.id));
  });

  readonly allOperatingExpensesSelected = computed(() => {
    const expenses = this.unassignedOperatingExpenses();
    return (
      expenses.length > 0 &&
      expenses.every((expense) => this.selectedOperatingExpenseIds().has(expense.id))
    );
  });

  readonly reportOrderEntriesById = computed(() => {
    const entriesById = new Map<string, CashLedgerEntry[]>();
    for (const entry of this.reportLedgerEntries()) {
      if (!entry.order_id) continue;
      const entries = entriesById.get(entry.order_id) ?? [];
      entries.push(entry);
      entriesById.set(entry.order_id, entries);
    }
    return entriesById;
  });

  readonly reportOrderSummaries = computed(() => {
    const summaries = new Map<string, ReturnType<typeof summarizeOrderMovementRows>>();
    for (const order of this.reportOrders()) {
      const rows = buildOrderMovementRows(
        this.reportOrderEntriesById().get(order.id) ?? [],
        this.reportOwnerAccounts()
      );
      summaries.set(order.id, summarizeOrderMovementRows(rows));
    }
    return summaries;
  });

  async ngOnInit(): Promise<void> {
    await Promise.all([this.loadData(), this.loadOrderReport()]);
  }

  async loadOrderReport(): Promise<void> {
    this.orderReportLoading.set(true);
    this.orderReportError.set(null);
    this.reportOrders.set([]);
    this.reportLedgerEntries.set([]);

    try {
      const cutoffId = this.orderReportCutoffId();
      const ordersRes = await this.supabase.getAllOrdersForReport({
        cutoffId: cutoffId !== 'ALL' && cutoffId !== 'UNASSIGNED' ? cutoffId : undefined,
        onlyUnassigned: cutoffId === 'UNASSIGNED',
      });
      if (ordersRes.error) {
        this.orderReportError.set(`No se pudieron cargar las órdenes: ${ordersRes.error.message}`);
        return;
      }

      const orders = ordersRes.data ?? [];
      const [ledgerRes, ownerAccountsRes] = await Promise.all([
        this.supabase.getCashLedgerForOrders(orders.map((order) => order.id)),
        this.supabase.getOwnerAccounts(),
      ]);
      const [profitabilityRes, currencyAccountsRes] = await Promise.all([
        this.supabase.getOrderProfitability(),
        this.supabase.getAllBinanceAccounts(),
      ]);
      if (ledgerRes.error) {
        this.orderReportError.set(`No se pudieron cargar los movimientos: ${ledgerRes.error.message}`);
        return;
      }
      if (ownerAccountsRes.error) {
        this.orderReportError.set(`No se pudieron cargar las cuentas receptoras: ${ownerAccountsRes.error.message}`);
        return;
      }
      if (profitabilityRes.error) {
        this.orderReportError.set(`No se pudo cargar la utilidad oficial: ${profitabilityRes.error.message}`);
        return;
      }
      if (currencyAccountsRes.error) {
        this.orderReportError.set(`No se pudieron cargar las monedas: ${currencyAccountsRes.error.message}`);
        return;
      }

      this.reportOrders.set(orders);
      this.reportLedgerEntries.set(ledgerRes.data ?? []);
      this.reportOwnerAccounts.set(ownerAccountsRes.data ?? []);
      this.reportOrderProfitability.set(profitabilityRes.data ?? []);
      this.currencyAccounts.set(currencyAccountsRes.data ?? []);
      this.expandedReportOrderIds.set(new Set());
    } catch (error: unknown) {
      this.orderReportError.set(
        `No se pudo cargar el detalle de órdenes: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.orderReportLoading.set(false);
    }
  }

  onOrderReportCutoffChange(event: Event): void {
    const target = event.target as HTMLSelectElement;
    this.orderReportCutoffId.set(target.value);
  }

  reportOrderEntries(orderId: string): CashLedgerEntry[] {
    return this.reportOrderEntriesById().get(orderId) ?? [];
  }

  orderIncomeAccountLabel(order: RemittanceOrder): string {
    const ownerId = order.origin_owner_account_id;
    if (!ownerId) return 'Sin cuenta asignada';
    const account = this.reportOwnerAccounts().find((item) => item.id === ownerId);
    return account
      ? `${account.owner_name} — ${account.account_name}`
      : 'Cuenta no disponible';
  }

  orderNetProfit(orderId: string): number | null {
    const profitability = this.reportProfitabilityById().get(orderId);
    return profitability ? Number(profitability.net_order_profit_usdt) : null;
  }

  isReportOrderDetailExpanded(orderId: string): boolean {
    return this.expandedReportOrderIds().has(orderId);
  }

  toggleReportOrderDetail(orderId: string): void {
    const expanded = new Set(this.expandedReportOrderIds());
    if (expanded.has(orderId)) {
      expanded.delete(orderId);
    } else {
      expanded.add(orderId);
    }
    this.expandedReportOrderIds.set(expanded);
  }

  openOrderEditor(order: RemittanceOrder): void {
    this.editingOrder.set(order);
    this.editOriginAccount.set(order.origin_account);
    this.editDestinationAccount.set(order.destination_account);
    this.initialOriginOwnerAccountId.set(order.origin_owner_account_id ?? '');
    this.editOriginOwnerAccountId.set(order.origin_owner_account_id ?? '');
    this.editAmountReceived.set(Number(order.amount_received_origin));
    this.editAmountToDeliver.set(Number(order.amount_to_deliver_dest));
    this.editBotQuoteValue.set(Number(order.bot_quote_value));
    this.editReason.set('');
    this.orderReportError.set(null);
  }

  closeOrderEditor(): void {
    this.editingOrder.set(null);
  }

  onEditOriginAccountChange(originAccount: string): void {
    this.editOriginAccount.set(originAccount);
    const ownerId = this.editOriginOwnerAccountId();
    if (
      ownerId &&
      !this.compatibleOwnerAccounts().some((account) => account.id === ownerId)
    ) {
      this.editOriginOwnerAccountId.set('');
    }
  }

  isOrderInClosedCutoff(order: RemittanceOrder): boolean {
    return this.cutoffs().some(
      (cutoff) => cutoff.id === order.cutoff_id && cutoff.status === 'CERRADO'
    );
  }

  async saveOrderEdits(): Promise<void> {
    const order = this.editingOrder();
    if (!order) return;
    const amountReceived = Number(this.editAmountReceived());
    const amountToDeliver = Number(this.editAmountToDeliver());
    const quoteValue = Number(this.editBotQuoteValue());
    const reason = this.editReason().trim();

    if (
      !Number.isFinite(amountReceived) ||
      amountReceived <= 0 ||
      !Number.isFinite(amountToDeliver) ||
      amountToDeliver <= 0
    ) {
      this.orderReportError.set('Los montos deben ser números mayores que cero.');
      return;
    }
    if (
      !Number.isFinite(quoteValue) ||
      quoteValue < 0 ||
      (order.bot_quote_mode === 'RATE' && quoteValue <= 0)
    ) {
      this.orderReportError.set('El valor no puede ser negativo y la tasa debe ser mayor que cero.');
      return;
    }
    if (this.editOriginAccount() === this.editDestinationAccount()) {
      this.orderReportError.set('La moneda de origen y destino deben ser distintas.');
      return;
    }
    if (!reason) {
      this.orderReportError.set('El motivo de corrección es obligatorio.');
      return;
    }

    this.submitting.set(true);
    this.orderReportError.set(null);
    try {
      const ownerId = this.editOriginOwnerAccountId();
      const { data, error } = await this.supabase.updateRemittanceOrderFull({
        p_order_id: order.id,
        p_origin_account: this.editOriginAccount(),
        p_destination_account: this.editDestinationAccount(),
        p_origin_owner_account_id: ownerId || null,
        p_clear_owner_account: this.initialOriginOwnerAccountId() !== '' && ownerId === '',
        p_amount_received_origin: amountReceived,
        p_amount_to_deliver_dest: amountToDeliver,
        p_bot_quote_value: quoteValue,
        p_voucher_date: order.voucher_date ?? null,
        p_processed_date: order.processed_date ?? null,
        p_reason: reason,
      });
      if (error || !data) {
        this.orderReportError.set(error?.message ?? 'No se confirmó la corrección de la orden.');
        return;
      }
      this.editingOrder.set(null);
      this.successMessage.set('Orden corregida y registrada en auditoría.');
      await Promise.all([this.loadOrderReport(), this.loadData()]);
    } catch (error: unknown) {
      this.orderReportError.set(
        `No se pudo corregir la orden: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.submitting.set(false);
    }
  }

  async recalculateOrder(order: RemittanceOrder): Promise<void> {
    if (
      !window.confirm(
        `¿Recalcular las tasas vigentes y la utilidad oficial solo para la orden ${order.id.slice(0, 8)}?`
      )
    ) {
      return;
    }
    this.submitting.set(true);
    this.orderReportError.set(null);
    this.successMessage.set(null);
    try {
      const { data, error } = await this.supabase.recalculateOrderRates({
        p_order_id: order.id,
        p_clear_overrides: true,
        p_reason: `Recálculo individual desde Cortes: ${order.id}`,
      });
      if (error) {
        this.orderReportError.set(`No se pudo recalcular la orden: ${error.message}`);
        return;
      }
      this.successMessage.set(`Orden recalculada (${data ?? 0} registro actualizado).`);
      await this.loadOrderReport();
    } catch (error: unknown) {
      this.orderReportError.set(
        `No se pudo recalcular la orden: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.submitting.set(false);
    }
  }

  async recalculateFilteredCutoff(): Promise<void> {
    const cutoffId = this.orderReportCutoffId();
    const cutoff = this.cutoffs().find((item) => item.id === cutoffId);
    if (!cutoff) return;
    if (
      !window.confirm(
        `¿Recalcular las tasas y utilidad oficial para las ${this.reportOrders().length} órdenes del corte "${cutoff.name}"?`
      )
    ) {
      return;
    }
    this.submitting.set(true);
    this.orderReportError.set(null);
    this.successMessage.set(null);
    try {
      const { data, error } = await this.supabase.recalculateOrderRates({
        p_cutoff_id: cutoff.id,
        p_clear_overrides: true,
        p_reason: `Recálculo del corte desde Cortes: ${cutoff.name}`,
      });
      if (error) {
        this.orderReportError.set(`No se pudo recalcular el corte: ${error.message}`);
        return;
      }
      this.successMessage.set(`Corte recalculado (${data ?? 0} órdenes actualizadas).`);
      await Promise.all([this.loadOrderReport(), this.loadData()]);
    } catch (error: unknown) {
      this.orderReportError.set(
        `No se pudo recalcular el corte: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.submitting.set(false);
    }
  }

  openCancelOrder(order: RemittanceOrder): void {
    this.cancelingOrder.set(order);
    this.cancelReason.set('');
    this.orderReportError.set(null);
  }

  async confirmCancelOrder(): Promise<void> {
    const order = this.cancelingOrder();
    const reason = this.cancelReason().trim();
    if (!order || !reason) {
      this.orderReportError.set('El motivo de anulación es obligatorio.');
      return;
    }
    this.submitting.set(true);
    this.orderReportError.set(null);
    try {
      const { error } = await this.supabase.cancelRemittanceOrder(order.id, reason);
      if (error) {
        this.orderReportError.set(`No se pudo anular la orden: ${error.message}`);
        return;
      }
      this.cancelingOrder.set(null);
      this.successMessage.set('Orden anulada y registrada en auditoría.');
      await Promise.all([this.loadOrderReport(), this.loadData()]);
    } catch (error: unknown) {
      this.orderReportError.set(
        `No se pudo anular la orden: ${error instanceof Error ? error.message : 'Error desconocido'}`
      );
    } finally {
      this.submitting.set(false);
    }
  }

  editOrderLedgerEntry(entryId: string): void {
    const entry = this.reportLedgerEntries().find((item) => item.id === entryId);
    if (!entry) {
      this.orderReportError.set('El movimiento ya no está disponible para corregir.');
      return;
    }
    this.correctionWorkspace()?.openCorrectionForEntry(entry);
  }

  async refreshAfterFinancialCorrection(): Promise<void> {
    await Promise.all([this.loadOrderReport(), this.loadData()]);
  }

  exportOrderReportExcel(): void {
    const orders = this.reportOrders();
    if (orders.length === 0) {
      this.orderReportError.set('No hay órdenes para exportar con el filtro seleccionado.');
      return;
    }

    const summaryRows = orders.map((order) => {
      const movements = buildOrderMovementRows(
        this.reportOrderEntries(order.id),
        this.reportOwnerAccounts()
      );
      const summary = summarizeOrderMovementRows(movements);
      const incomeAccounts = [
        ...new Set(
          movements
            .filter((movement) => movement.kind === 'income')
            .map((movement) => `${movement.accountCode} — ${movement.ownerLabel}`)
        ),
      ];

      return {
        Orden: order.id,
        Fecha: order.operation_date,
        Ruta: `${order.origin_account} → ${order.destination_account}`,
        Estado: getOrderStatusLabel(order.status),
        'Cuenta(s) receptora(s)': incomeAccounts.join('; ') || 'Sin ingreso registrado',
        'Cuenta de entrada de la orden': this.orderIncomeAccountLabel(order),
        'Ingreso recibido': order.amount_received_origin,
        'Moneda de ingreso': order.origin_account,
        'Movimientos de ingreso': summary.incomeCount,
        'USDT de ingreso congelado': summary.incomeUsdt,
        'Ingresos sin USDT registrado': summary.incomeMissingUsdtCount,
        'Monto a entregar': order.amount_to_deliver_dest,
        'Moneda de entrega': order.destination_account,
        'Cantidad de envíos': summary.payoutCount,
        'USDT de envíos congelado': summary.payoutUsdt,
        'Envíos sin USDT registrado': summary.payoutMissingUsdtCount,
        'Gastos bancarios USDT congelado': summary.feeUsdt,
        'Gastos sin USDT registrado': summary.feeMissingUsdtCount,
        'Gastos sin envío identificable': summary.unlinkedFeeCount,
        'Utilidad neta oficial USDT': this.orderNetProfit(order.id) ?? '',
      };
    });

    const movementRows = orders.flatMap((order) =>
      buildOrderMovementRows(this.reportOrderEntries(order.id), this.reportOwnerAccounts()).map((movement) => ({
        Orden: order.id,
        Ruta: `${order.origin_account} → ${order.destination_account}`,
        Detalle: movement.label,
        Fecha: movement.operationDate,
        'Fecha de proceso': movement.processedDate,
        'Ingresado el': movement.enteredAt,
        Categoría: getCashCategoryLabel(movement.category),
        Cuenta: movement.accountCode,
        'Dueño / Cuenta': movement.ownerLabel,
        Monto: movement.amount,
        Moneda: movement.accountCode,
        'USDT congelados': movement.usdtAmount ?? '',
        Nota: movement.notes,
      }))
    );

    this.excelExport.exportToExcel(`detalle-ordenes-cortes-${getTodayIsoDate()}.xlsx`, [
      { sheetName: 'Resumen por orden', rows: summaryRows },
      { sheetName: 'Movimientos', rows: movementRows },
    ]);
  }

  exportCutoffsExcel(): void {
    const list = this.cutoffs();
    if (list.length === 0) {
      this.errorMessage.set('No hay cortes disponibles para exportar.');
      return;
    }

    const rows = list.map((c) => ({
      Nombre: c.name,
      'Rango de fechas': `${c.start_date} a ${c.end_date}`,
      Estado: getCutoffStatusLabel(c.status),
      Órdenes: c.snapshot_orders_count ?? 0,
      'Volumen USDT': c.snapshot_volume_usdt ?? 0,
      'Ganancia Bruta': c.snapshot_gross_profit_usdt ?? 0,
      'Gastos Bancarios': c.snapshot_bank_fees_usdt ?? 0,
      'Gastos Operativos': c.snapshot_operating_expenses_usdt ?? 0,
      'Utilidad Neta': c.snapshot_net_profit_usdt ?? 0,
      'Cerrado el': c.closed_at ? formatShortDateTime(c.closed_at) : 'Abierto',
      Notas: c.notes ?? '',
    }));

    this.excelExport.exportToExcel(`cortes-contables-${getTodayIsoDate()}.xlsx`, [
      { sheetName: 'Cortes Contables', rows },
    ]);

    this.successMessage.set('Archivo Excel de cortes descargado correctamente.');
  }

  async loadData(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set(null);

    const [cutoffsRes, ordersRes] = await Promise.all([
      this.supabase.getCutoffs(),
      this.supabase.getOrders({ onlyUnassigned: true, limit: 200 }),
    ]);

    if (cutoffsRes.error) {
      this.errorMessage.set(cutoffsRes.error.message);
    } else {
      this.cutoffs.set(cutoffsRes.data ?? []);
    }

    if (ordersRes.error) {
      this.errorMessage.set(ordersRes.error.message);
    } else {
      this.pendingOrders.set(ordersRes.data ?? []);
    }

    await this.loadUnassignedOperatingExpenses();
    this.loading.set(false);
  }

  async loadUnassignedOperatingExpenses(): Promise<void> {
    this.operatingExpensesLoading.set(true);
    this.operatingExpensesError.set(null);

    const { data, error } = await this.supabase.getCashLedger({
      accountCode: 'VES',
      entryType: 'EGRESO',
      onlyUnassignedCutoff: true,
      onlyStandalone: true,
      categories: ['RECARGA_SALDO', 'DELIVERY', 'PAGO_SUELDO_BS', 'DIFERENCIA_AVANCE'],
      limit: 200,
    });

    if (error) {
      this.operatingExpensesError.set(error.message);
      this.unassignedOperatingExpenses.set([]);
      this.selectedOperatingExpenseIds.set(new Set());
    } else {
      const expenses = data ?? [];
      const availableIds = new Set(expenses.map((expense) => expense.id));
      this.unassignedOperatingExpenses.set(expenses);
      this.selectedOperatingExpenseIds.set(
        new Set(
          Array.from(this.selectedOperatingExpenseIds()).filter((id) => availableIds.has(id))
        )
      );
    }

    this.operatingExpensesLoading.set(false);
  }

  async onCreateCutoff(): Promise<void> {
    const name = this.newName().trim();
    if (!name) {
      this.errorMessage.set('Ingresa un nombre para el corte.');
      return;
    }

    this.submitting.set(true);
    this.errorMessage.set(null);
    this.successMessage.set(null);

    const { error } = await this.supabase.createCutoff({
      name,
      start_date: this.newStartDate(),
      end_date: this.newEndDate(),
      notes: this.newNotes().trim() || null,
    });

    if (error) {
      this.errorMessage.set(error.message);
      this.submitting.set(false);
      return;
    }

    this.newName.set('');
    this.newNotes.set('');
    this.successMessage.set('Corte creado correctamente.');
    this.submitting.set(false);
    await this.loadData();
  }

  isSelected(orderId: string): boolean {
    return this.selectedOrderIds().has(orderId);
  }

  toggleOrder(orderId: string): void {
    const next = new Set(this.selectedOrderIds());
    if (next.has(orderId)) {
      next.delete(orderId);
    } else {
      next.add(orderId);
    }
    this.selectedOrderIds.set(next);
  }

  toggleAll(event: Event): void {
    const checked = (event.target as HTMLInputElement).checked;
    if (checked) {
      this.selectedOrderIds.set(new Set(this.pendingOrders().map((o) => o.id)));
    } else {
      this.selectedOrderIds.set(new Set());
    }
  }

  isOperatingExpenseSelected(expenseId: string): boolean {
    return this.selectedOperatingExpenseIds().has(expenseId);
  }

  editOperatingExpense(expense: CashLedgerEntry): void {
    this.correctionWorkspace()?.openCorrectionForEntry(expense);
  }

  toggleOperatingExpense(expenseId: string): void {
    const next = new Set(this.selectedOperatingExpenseIds());
    if (next.has(expenseId)) {
      next.delete(expenseId);
    } else {
      next.add(expenseId);
    }
    this.selectedOperatingExpenseIds.set(next);
  }

  toggleAllOperatingExpenses(event: Event): void {
    const checked = (event.target as HTMLInputElement).checked;
    this.selectedOperatingExpenseIds.set(
      checked ? new Set(this.unassignedOperatingExpenses().map((expense) => expense.id)) : new Set()
    );
  }

  async onAssignOperatingExpenses(): Promise<void> {
    const cutoffId = this.operatingExpenseCutoffId();
    const cashLedgerIds = Array.from(this.selectedOperatingExpenseIds());
    if (!cutoffId || cashLedgerIds.length === 0) {
      return;
    }

    if (!this.selectedOperatingExpenseCutoffIsAssignable()) {
      this.operatingExpensesError.set('Selecciona un corte abierto o reabierto.');
      return;
    }

    this.submitting.set(true);
    this.operatingExpensesError.set(null);
    this.successMessage.set(null);

    const { data, error } = await this.supabase.assignOperatingExpensesToCutoff(
      cutoffId,
      cashLedgerIds
    );

    if (error) {
      this.operatingExpensesError.set(error.message);
      this.submitting.set(false);
      return;
    }

    this.selectedOperatingExpenseIds.set(new Set());
    this.successMessage.set(
      `Se asignaron ${data ?? cashLedgerIds.length} egreso(s) operativo(s) al corte.`
    );
    this.submitting.set(false);
    await this.loadData();
  }

  async onAssignOrders(): Promise<void> {
    const cutoffId = this.selectedCutoffId();
    const orderIds = Array.from(this.selectedOrderIds());
    if (!cutoffId || orderIds.length === 0) {
      return;
    }

    this.submitting.set(true);
    this.errorMessage.set(null);
    this.successMessage.set(null);

    const { data, error } = await this.supabase.assignToCutoff(
      cutoffId,
      orderIds,
      this.assignNotes().trim() || null
    );

    if (error) {
      this.errorMessage.set(error.message);
      this.submitting.set(false);
      return;
    }

    this.selectedOrderIds.set(new Set());
    this.assignNotes.set('');
    this.successMessage.set(`Se asignaron ${data ?? orderIds.length} orden(es) al corte.`);
    this.submitting.set(false);
    await this.loadData();
  }

  async onCloseCutoff(cutoff: Cutoff): Promise<void> {
    this.submitting.set(true);
    this.errorMessage.set(null);
    this.successMessage.set(null);

    const { error } = await this.supabase.closeCutoff(cutoff.id);
    if (error) {
      this.errorMessage.set(error.message);
      this.submitting.set(false);
      return;
    }

    this.successMessage.set(`Corte "${cutoff.name}" cerrado. Se congelaron los totales.`);
    this.submitting.set(false);
    await this.loadData();
  }

  async onReopenCutoff(cutoff: Cutoff): Promise<void> {
    const reason = window.prompt('Motivo de reapertura (opcional):') ?? undefined;
    this.submitting.set(true);
    this.errorMessage.set(null);
    this.successMessage.set(null);

    const { error } = await this.supabase.reopenCutoff(cutoff.id, reason?.trim() || null);
    if (error) {
      this.errorMessage.set(error.message);
      this.submitting.set(false);
      return;
    }

    this.successMessage.set(`Corte "${cutoff.name}" reabierto para ajustes.`);
    this.submitting.set(false);
    await this.loadData();
  }

  statusLabel(status: Cutoff['status']): string {
    return getCutoffStatusLabel(status);
  }

  orderStatusLabel(status: RemittanceOrder['status']): string {
    return getOrderStatusLabel(status);
  }

  formatShortDate(iso?: string | null): string {
    return formatShortDateTime(iso);
  }
}
