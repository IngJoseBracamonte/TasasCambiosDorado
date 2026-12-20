export type UserRole = 'admin' | 'atencion_cliente' | 'operador_bs' | 'operador_control';

export type VesOperation = 'MULTIPLY' | 'DIVIDE';

export type BotQuoteMode = 'RATE' | 'FIXED_FEE' | 'PERCENTAGE';

export type CalculationMode = 'NORMAL' | 'INVERSE';

export type BsOutflowCategory =
  | 'RECARGA_SALDO'
  | 'DELIVERY'
  | 'PAGO_SUELDO_BS'
  | 'DIFERENCIA_AVANCE'
  | 'PRESTAMO'
  | 'PAGO_SOLICITADO';

export type OrderStatus = 'PENDING' | 'PARTIAL' | 'COMPLETED' | 'CANCELLED';

export type ReceivableStatus = 'NOT_APPLICABLE' | 'PENDING' | 'COLLECTED';

export type CashEntryType = 'INGRESO' | 'EGRESO';

export type CashCategory =
  | 'ORDEN_CLIENTE'
  | 'PAGO_VES'
  | 'PAGO_PAIS'
  | 'P2P_USDT'
  | 'GASTO_BANCARIO'
  | 'AJUSTE'
  | 'SALIDA_JEFE'
  | 'SALIDA_CONTROL'
  | 'ENTRADA_JEFE'
  | 'TRASPASO_CUENTA'
  | BsOutflowCategory;

export type CashLedgerCategory = CashCategory;

export type P2pDirection = 'TO_USDT' | 'FROM_USDT';

export type CutoffStatus = 'ABIERTO' | 'CERRADO' | 'REABIERTO';

export interface Cutoff {
  id: string;
  name: string;
  start_date: string;
  end_date: string;
  status: CutoffStatus;
  closed_by: string | null;
  closed_at: string | null;
  reopened_by: string | null;
  reopened_at: string | null;
  notes: string | null;
  snapshot_orders_count: number | null;
  snapshot_volume_usdt: number | null;
  snapshot_gross_profit_usdt: number | null;
  snapshot_bank_fees_usdt: number | null;
  snapshot_net_profit_usdt: number | null;
  created_by: string;
  created_at: string;
}

export interface ReportingCutoff {
  id: string;
  name: string;
  start_date: string;
  end_date: string;
  status: CutoffStatus;
}

export interface CreateCutoffDto {
  name: string;
  start_date: string;
  end_date: string;
  notes?: string | null;
}

export interface Profile {
  id: string;
  email: string;
  full_name: string | null;
  role: UserRole;
  created_at?: string;
}

export interface BinanceAccount {
  code: string;
  name: string;
  ves_operation: VesOperation;
  default_usdt_rate: number;
  is_active: boolean;
  can_receive: boolean;
  can_send: boolean;
  created_at?: string;
  updated_at?: string;
}

export interface CreateBinanceAccountDto {
  code: string;
  name: string;
  ves_operation: VesOperation;
  default_usdt_rate: number;
  is_active?: boolean;
  can_receive: boolean;
  can_send: boolean;
}

export interface UpdateBinanceAccountDto {
  name?: string;
  ves_operation?: VesOperation;
  default_usdt_rate?: number;
  is_active?: boolean;
  can_receive?: boolean;
  can_send?: boolean;
}

export interface DailyRate {
  id: string;
  rate_date: string;
  account_code: string;
  manual_usdt_rate: number;
  updated_by: string;
  updated_at: string;
}

export type RateBoardRowGroup = 'DIVISOR_LOCAL' | 'DIRECT_BS' | 'COLOMBIA_INVERTED';

export type RateBoardRoundingMode = 'ROUND' | 'ROUNDDOWN';

export interface RateBoardCountryConfig {
  id: string;
  sort_order: number;
  country_label: string;
  account_code: string;
  row_group: RateBoardRowGroup;
  margin_pct: number;
  rounding_mode: RateBoardRoundingMode;
  decimals: number;
}

export interface RateBoardBarinasTier {
  id: string;
  sort_order: number;
  tier_label: string;
  margin_pct: number;
  actual_rate: number;
}

export function applyExcelRounding(
  value: number,
  mode: RateBoardRoundingMode,
  decimals: number
): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  const factor = Math.pow(10, decimals);
  if (mode === 'ROUNDDOWN') {
    return Math.floor(value * factor + 1e-9) / factor;
  }
  return Math.round(value * factor) / factor;
}

export interface RemittanceOrder {
  id: string;
  operation_date: string;
  cutoff_period: string;
  voucher_date?: string;
  processed_date?: string;
  entered_at?: string;
  cutoff_id?: string | null;
  origin_account: string;
  destination_account: string;
  origin_owner_account_id?: string | null;
  bot_quote_mode: BotQuoteMode;
  bot_quote_value: number;
  calculation_mode: CalculationMode;
  receivable_status: ReceivableStatus;
  amount_received_origin: number;
  amount_to_deliver_dest: number;
  status: OrderStatus;
  notes: string | null;
  created_by: string;
  created_at: string;
}

export interface CreateRemittanceOrderDto {
  operation_date: string;
  cutoff_period: string;
  voucher_date?: string;
  origin_account: string;
  destination_account: string;
  origin_owner_account_id?: string | null;
  bot_quote_mode: BotQuoteMode;
  bot_quote_value: number;
  amount_received_origin: number;
  amount_to_deliver_dest: number;
  notes?: string | null;
}

export interface CashLedgerEntry {
  id: string;
  operation_date: string;
  cutoff_period: string;
  voucher_date?: string;
  processed_date?: string;
  entered_at?: string;
  cutoff_id?: string | null;
  account_code: string;
  entry_type: CashEntryType;
  category: CashCategory;
  amount: number;
  usdt_pair_amount: number | null;
  order_id: string | null;
  owner_account_id?: string | null;
  notes: string | null;
  created_by: string;
  created_at: string;
  deleted_at?: string | null;
  deleted_by?: string | null;
  deleted_reason?: string | null;
}

export interface SoftDeleteCashIncomeDto {
  p_entry_id: string;
  p_reason: string;
}

export interface CreateCashEntryDto {
  operation_date: string;
  cutoff_period: string;
  voucher_date?: string;
  processed_date?: string;
  cutoff_id?: string | null;
  account_code: string;
  entry_type: CashEntryType;
  category: CashCategory;
  amount: number;
  usdt_pair_amount?: number | null;
  order_id?: string | null;
  owner_account_id?: string | null;
  notes?: string | null;
}

export interface OwnerAccount {
  id: string;
  owner_name: string;
  account_name: string;
  account_code: string;
  opening_balance: number;
  is_active: boolean;
  created_by: string;
  created_at: string;
}

export interface CreateOwnerAccountDto {
  owner_name: string;
  account_name: string;
  account_code: string;
  opening_balance: number;
}

export interface OwnerAccountBalance {
  owner_account_id: string;
  account_name: string;
  owner_name: string;
  account_code: string;
  opening_balance: number;
  total_ingresos: number;
  total_egresos: number;
  current_balance: number;
  movements_count: number;
  is_active: boolean;
}

export interface DailyCashClosingRow {
  operation_date: string;
  cutoff_period: string;
  account_code: string;
  total_ingresos: number;
  total_egresos: number;
  total_bank_fees: number;
  net_day_balance: number;
  movements_count: number;
}

export interface DailyCashClosingRecord {
  id: string;
  closing_date: string;
  cutoff_period: string;
  owner_account_id: string | null;
  account_code: string;
  expected_balance: number;
  actual_balance: number;
  difference: number;
  notes: string | null;
  closed_by: string;
  created_at: string;
}

export interface CreateDailyCashClosingDto {
  closing_date: string;
  cutoff_period: string;
  owner_account_id?: string | null;
  account_code: string;
  expected_balance: number;
  actual_balance: number;
  notes?: string | null;
}

export interface RegisterP2pConversionDto {
  p_operation_date: string;
  p_cutoff_period: string;
  p_currency_account: string;
  p_direction: P2pDirection;
  p_currency_amount: number;
  p_usdt_amount: number;
  p_notes?: string | null;
  p_owner_account_id?: string | null;
  p_usdt_owner_account_id?: string | null;
}

export interface RegisterP2pConversionResult {
  currency_entry_id: string;
  usdt_entry_id: string;
  implied_usdt_rate: number;
}

export interface RegisterBsOutflowDto {
  p_operation_date: string;
  p_cutoff_period: string;
  p_category: BsOutflowCategory;
  p_amount: number;
  p_owner_account_id: string | null;
  p_notes: string;
}

export interface RegisterBsOutflowResult {
  entry_id: string;
}

export interface RegisterControlRemittanceDto {
  p_operation_date: string;
  p_cutoff_period: string;
  p_voucher_date: string;
  p_origin_account: string;
  p_destination_account: string;
  p_origin_owner_account_id: string | null;
  p_bot_quote_mode: 'RATE';
  p_bot_quote_value: number;
  p_calculation_mode: CalculationMode;
  p_amount_received_origin: number | null;
  p_amount_to_deliver_dest: number | null;
  p_notes: string | null;
}

export interface RegisterControlRemittanceResult {
  order_id: string;
  amount_received_origin: number;
  amount_to_deliver_dest: number;
  calculation_mode: CalculationMode;
  receivable_status: ReceivableStatus;
}

export interface RegisterControlReceivableCollectionDto {
  p_order_id: string;
  p_operation_date: string;
  p_cutoff_period: string;
  p_voucher_date: string;
  p_owner_account_id?: string | null;
  p_notes?: string | null;
}

export interface RegisterControlReceivableCollectionResult {
  order_id: string;
  collection_entry_id: string;
  receivable_status: 'COLLECTED';
}

export interface RegisterOrderPayoutDto {
  p_order_id: string;
  p_payout_amount: number;
  p_operation_date?: string;
  p_cutoff_period?: string | null;
  p_bank_fee_amount?: number;
  p_bank_fee_account?: string | null;
  p_notes?: string | null;
  p_bank_fee_notes?: string | null;
  p_owner_account_id?: string | null;
}

export interface UnassignedAccountSummary {
  account_code: string;
  total_inflows: number;
  total_outflows: number;
  boss_outflows: number;
  net_balance: number;
  movements_count: number;
}

export interface RegisterInternalAccountTransferDto {
  p_from_owner_account_id: string;
  p_to_owner_account_id: string;
  p_amount: number;
  p_processed_date?: string;
  p_notes?: string | null;
  p_bank_fee_amount?: number;
}

export interface RegisterInternalAccountTransferResult {
  out_entry_id: string;
  in_entry_id: string;
  bank_fee_entry_id: string | null;
}

export interface RegisterOrderPayoutResult {
  payout_entry_id: string;
  bank_fee_entry_id: string | null;
  new_order_status: OrderStatus;
  total_paid_dest: number;
}

export interface OrderProfitability {
  order_id: string;
  operation_date: string;
  cutoff_period: string;
  voucher_date?: string;
  processed_date?: string;
  entered_at?: string;
  cutoff_id?: string | null;
  origin_account: string;
  destination_account: string;
  origin_owner_account_id?: string | null;
  bot_quote_mode: BotQuoteMode;
  bot_quote_value: number;
  amount_received_origin: number;
  amount_to_deliver_dest: number;
  status: OrderStatus;
  origin_usdt_rate: number;
  dest_usdt_rate: number;
  usdt_in: number;
  usdt_out: number;
  gross_profit_usdt: number;
  gross_margin_pct: number;
  direct_bank_fee_usdt: number;
  net_order_profit_usdt: number;
  net_order_margin_pct: number;
  created_by: string;
  created_at: string;
}

export interface DailyNetProfit {
  operation_date: string;
  cutoff_period: string;
  processed_date?: string;
  orders_count: number;
  volume_usdt: number;
  gross_profit_usdt: number;
  total_bank_fees_usdt: number;
  total_operating_expenses_usdt: number;
  net_profit_usdt: number;
  net_margin_pct: number;
}

export interface AuditLog {
  id: string;
  user_id: string | null;
  tabla: string;
  accion: string;
  datos_anteriores: Record<string, unknown> | null;
  datos_nuevos: Record<string, unknown> | null;
  created_at: string;
}

export interface HumanizedAuditLog {
  id: string;
  user_id: string | null;
  user_email: string | null;
  user_full_name: string | null;
  user_role: UserRole | null;
  tabla: string;
  accion: 'INSERT' | 'UPDATE' | 'DELETE' | string;
  reason: string | null;
  datos_anteriores: Record<string, unknown> | null;
  datos_nuevos: Record<string, unknown> | null;
  created_at: string;
}

export interface UpdateCashLedgerEntryDto {
  p_entry_id: string;
  p_amount: number;
  p_owner_account_id?: string | null;
  p_voucher_date?: string | null;
  p_processed_date?: string | null;
  p_category?: CashCategory | string | null;
  p_notes?: string | null;
  p_reason: string;
}

export interface UpdateRemittanceOrderDto {
  p_order_id: string;
  p_origin_owner_account_id?: string | null;
  p_amount_received_origin: number;
  p_amount_to_deliver_dest: number;
  p_bot_quote_value?: number | null;
  p_voucher_date?: string | null;
  p_processed_date?: string | null;
  p_notes?: string | null;
  p_reason: string;
  p_origin_account?: string | null;
  p_destination_account?: string | null;
}

export function getDefaultRouteForRole(role: UserRole): string {
  switch (role) {
    case 'admin':
      return '/rentabilidad';
    case 'atencion_cliente':
      return '/atencion';
    case 'operador_bs':
      return '/operador-bs';
    case 'operador_control':
      return '/caja';
  }
}

export function getRoleLabel(role: UserRole): string {
  switch (role) {
    case 'admin':
      return 'Administrador';
    case 'atencion_cliente':
      return 'Atención al Cliente';
    case 'operador_bs':
      return 'Operador Bs';
    case 'operador_control':
      return 'Operador Control';
  }
}

export function getBotQuoteModeLabel(mode: BotQuoteMode): string {
  switch (mode) {
    case 'RATE':
      return 'Tasa directa del bot';
    case 'FIXED_FEE':
      return 'Comisión fija';
    case 'PERCENTAGE':
      return 'Porcentaje';
  }
}

export function getOrderStatusLabel(status: OrderStatus): string {
  switch (status) {
    case 'PENDING':
      return 'Pendiente';
    case 'PARTIAL':
      return 'Parcial';
    case 'COMPLETED':
      return 'Completada';
    case 'CANCELLED':
      return 'Cancelada';
  }
}

export function getCashCategoryLabel(category: CashCategory): string {
  switch (category) {
    case 'ORDEN_CLIENTE':
      return 'Orden de cliente';
    case 'PAGO_VES':
      return 'Pago VES';
    case 'PAGO_PAIS':
      return 'Pago internacional';
    case 'P2P_USDT':
      return 'Conversión P2P USDT';
    case 'GASTO_BANCARIO':
      return 'Gasto bancario';
    case 'AJUSTE':
      return 'Ajuste';
    case 'SALIDA_JEFE':
      return 'Salida del Jefe (Sin ganancia)';
    case 'SALIDA_CONTROL':
      return 'Salida por Control (Sin ganancia)';
    case 'ENTRADA_JEFE':
      return 'Entrada / Fondeo del Jefe (Sin ganancia)';
    case 'TRASPASO_CUENTA':
      return 'Traspaso entre Cuentas';
    case 'RECARGA_SALDO':
      return 'Recarga de saldo';
    case 'DELIVERY':
      return 'Delivery';
    case 'PAGO_SUELDO_BS':
      return 'Pago de sueldo en Bs';
    case 'DIFERENCIA_AVANCE':
      return 'Diferencia de avance';
    case 'PRESTAMO':
      return 'Préstamo';
    case 'PAGO_SOLICITADO':
      return 'Pago solicitado';
  }
}

export function getCashEntryTypeLabel(entryType: CashEntryType): string {
  return entryType === 'INGRESO' ? 'Ingreso' : 'Egreso';
}

export function isOwnerAccountCompatible(
  ownerAccountCode: string,
  targetCurrency: string
): boolean {
  if (ownerAccountCode === targetCurrency) {
    return true;
  }
  if (ownerAccountCode === 'USD' && targetCurrency.startsWith('USD-')) {
    return true;
  }
  return false;
}

export function roundToDecimals(value: number, decimals = 4): number {
  const factor = Math.pow(10, decimals);
  return Math.round((value + Number.EPSILON) * factor) / factor;
}

/**
 * Helper puro de vista previa en UI.
 * Respeta ves_operation ('DIVIDE' para COP -> VES; 'MULTIPLY' resto) cuando bot_quote_mode === 'RATE'.
 * El cálculo oficial de rentabilidad y costo real en USDT siempre lo ejecuta PostgreSQL.
 */
export function calculatePreviewDeliveryAmount(
  amountReceivedOrigin: number,
  botQuoteMode: BotQuoteMode,
  botQuoteValue: number,
  originVesOperation: VesOperation,
  destinationAccount: string
): number | null {
  if (botQuoteMode !== 'RATE') {
    return null;
  }

  if (
    !Number.isFinite(amountReceivedOrigin) ||
    !Number.isFinite(botQuoteValue) ||
    amountReceivedOrigin <= 0 ||
    botQuoteValue <= 0
  ) {
    return null;
  }

  if (destinationAccount === 'VES' && originVesOperation === 'DIVIDE') {
    return roundToDecimals(amountReceivedOrigin / botQuoteValue, 4);
  }

  return roundToDecimals(amountReceivedOrigin * botQuoteValue, 4);
}

export function calculateRemittanceAmount(
  amount: number,
  calculationMode: CalculationMode,
  botQuoteValue: number,
  originVesOperation: VesOperation,
  destinationAccount: string
): number | null {
  if (
    !Number.isFinite(amount) ||
    !Number.isFinite(botQuoteValue) ||
    amount <= 0 ||
    botQuoteValue <= 0 ||
    (calculationMode === 'INVERSE' && destinationAccount !== 'VES')
  ) {
    return null;
  }

  const divideForVesDestination =
    destinationAccount === 'VES' && originVesOperation === 'DIVIDE';
  const result =
    calculationMode === 'NORMAL'
      ? divideForVesDestination
        ? amount / botQuoteValue
        : amount * botQuoteValue
      : divideForVesDestination
        ? amount * botQuoteValue
        : amount / botQuoteValue;

  if (!Number.isFinite(result)) {
    return null;
  }
  return roundToDecimals(result, 4);
}

export function calculateClosingDifferencePreview(
  expectedBalance: number,
  actualBalance: number
): number | null {
  if (!Number.isFinite(expectedBalance) || !Number.isFinite(actualBalance)) {
    return null;
  }
  return roundToDecimals(actualBalance - expectedBalance, 4);
}

export function getTodayIsoDate(): string {
  const now = new Date();
  const year = now.getFullYear();
  const month = String(now.getMonth() + 1).padStart(2, '0');
  const day = String(now.getDate()).padStart(2, '0');
  return `${year}-${month}-${day}`;
}

export function getCurrentCutoffPeriod(): string {
  const now = new Date();
  const year = now.getFullYear();
  const month = String(now.getMonth() + 1).padStart(2, '0');
  return `${year}-${month}-01`;
}

export function getCutoffStatusLabel(status: CutoffStatus): string {
  switch (status) {
    case 'ABIERTO':
      return 'Abierto';
    case 'CERRADO':
      return 'Cerrado';
    case 'REABIERTO':
      return 'Reabierto';
  }
}

export function formatShortDateTime(iso?: string | null): string {
  if (!iso) {
    return '—';
  }
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) {
    return '—';
  }
  const day = String(date.getDate()).padStart(2, '0');
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const hours = String(date.getHours()).padStart(2, '0');
  const minutes = String(date.getMinutes()).padStart(2, '0');
  return `${day}/${month} ${hours}:${minutes}`;
}

export interface RemittanceOrderSplit {
  id: string;
  order_id: string;
  destination_account: string;
  amount_to_deliver: number;
  override_dest_usdt_rate: number | null;
  status: OrderStatus;
  notes: string | null;
  created_by: string;
  created_at: string;
}

export interface CreateSplitOrderLegInput {
  destination_account: string;
  amount_to_deliver: number;
  override_dest_usdt_rate?: number | null;
  notes?: string | null;
}

export interface CreateSplitRemittanceOrderDto {
  p_operation_date: string;
  p_cutoff_period: string;
  p_voucher_date: string;
  p_origin_account: string;
  p_origin_owner_account_id?: string | null;
  p_bot_quote_mode: BotQuoteMode;
  p_bot_quote_value: number;
  p_amount_received_origin: number;
  p_splits: CreateSplitOrderLegInput[];
  p_notes?: string | null;
}

export interface UpdateCashLedgerEntryFullDto {
  p_entry_id: string;
  p_amount: number;
  p_account_code?: string | null;
  p_entry_type?: CashEntryType | null;
  p_owner_account_id?: string | null;
  p_clear_owner_account?: boolean;
  p_voucher_date?: string | null;
  p_processed_date?: string | null;
  p_category?: CashCategory | null;
  p_usdt_pair_amount?: number | null;
  p_notes?: string | null;
  p_reason?: string | null;
}

export interface UpdateRemittanceOrderFullDto {
  p_order_id: string;
  p_origin_account?: string | null;
  p_destination_account?: string | null;
  p_origin_owner_account_id?: string | null;
  p_clear_owner_account?: boolean;
  p_amount_received_origin?: number | null;
  p_amount_to_deliver_dest?: number | null;
  p_bot_quote_value?: number | null;
  p_status?: OrderStatus | null;
  p_voucher_date?: string | null;
  p_processed_date?: string | null;
  p_override_origin_usdt_rate?: number | null;
  p_override_dest_usdt_rate?: number | null;
  p_override_gross_profit_usdt?: number | null;
  p_clear_overrides?: boolean;
  p_notes?: string | null;
  p_reason?: string | null;
}

export interface RecalculateOrderRatesDto {
  p_order_id?: string | null;
  p_processed_date?: string | null;
  p_cutoff_id?: string | null;
  p_clear_overrides?: boolean;
  p_reason?: string | null;
}
