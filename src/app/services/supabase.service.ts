import { Injectable, signal } from '@angular/core';
import { createClient, PostgrestError, SupabaseClient, User } from '@supabase/supabase-js';
import { environment } from '../../environments/environment';
import {
  AuditLog,
  BinanceAccount,
  CreateBinanceAccountDto,
  UpdateBinanceAccountDto,
  CashCategory,
  CashEntryType,
  CashLedgerEntry,
  CalculationMode,
  CreateCashEntryDto,
  CreateCutoffDto,
  CreateDailyCashClosingDto,
  CreateOwnerAccountDto,
  CreateRemittanceOrderDto,
  Cutoff,
  DailyCashClosingRecord,
  DailyCashClosingRow,
  DailyNetProfit,
  DailyRate,
  HumanizedAuditLog,
  OrderProfitability,
  OrderStatus,
  ReceivableStatus,
  OwnerAccount,
  OwnerAccountBalance,
  Profile,
  ReportingCutoff,
  RateBoardBarinasTier,
  RateBoardCountryConfig,
  RegisterInternalAccountTransferDto,
  RegisterInternalAccountTransferResult,
  UpdateCashLedgerEntryDto,
  UpdateRemittanceOrderDto,
  SoftDeleteCashIncomeDto,
  RegisterOrderPayoutDto,
  RegisterOrderPayoutResult,
  RegisterP2pConversionDto,
  RegisterP2pConversionResult,
  RegisterBsOutflowDto,
  RegisterBsOutflowResult,
  RegisterControlRemittanceDto,
  RegisterControlRemittanceResult,
  RegisterControlReceivableCollectionDto,
  RegisterControlReceivableCollectionResult,
  RemittanceOrder,
  UnassignedAccountSummary,
  ClientOperation,
  OperationPayment,
  OperationDisbursement,
  PaymentAllocation,
  DisbursementExecution,
  FinancialRevision,
  OwnerAccountOpeningHistory,
  PaymentBalanceView,
  DisbursementQueueItem,
  OperationProfitabilityView,
  PaymentVerificationStatus,
  CreateClientOperationDto,
  CreateClientOperationResult,
  AddOperationPaymentDto,
  ConfirmOperationPaymentDto,
  AddOperationDisbursementDto,
  AllocatePaymentToDisbursementDto,
  ExecuteDisbursementDto,
  RegisterOperatingOutflowDto,
  CorrectCashLedgerEntryIntegralDto,
  ReverseCashLedgerEntryIntegralDto,
  CorrectOperationPaymentIntegralDto,
  CorrectOperationDisbursementIntegralDto,
  CorrectDisbursementExecutionIntegralDto,
  CorrectOwnerAccountOpeningBalanceDto,
} from '../models/accounting.models';

export interface QueryResult<T> {
  data: T | null;
  error: PostgrestError | null;
}

export interface OrdersFilter {
  destinationAccount?: string;
  excludeDestinationAccount?: string;
  statuses?: OrderStatus[];
  calculationMode?: CalculationMode;
  receivableStatus?: ReceivableStatus;
  cutoffId?: string;
  onlyUnassigned?: boolean;
  limit?: number;
  offset?: number;
}

export interface CashLedgerFilter {
  entryId?: string;
  accountCode?: string;
  ownerAccountId?: string;
  entryType?: CashEntryType;
  onlyUnassigned?: boolean;
  onlyUnassignedCutoff?: boolean;
  onlyStandalone?: boolean;
  orderIds?: string[];
  categories?: CashCategory[];
  includeReversed?: boolean;
  operationDate?: string;
  limit?: number;
  offset?: number;
}

const CASH_LEDGER_SELECT =
  'id, operation_date, cutoff_period, voucher_date, processed_date, entered_at, cutoff_id, account_code, entry_type, category, amount, usdt_pair_amount, order_id, owner_account_id, notes, created_by, created_at, deleted_at, deleted_by, deleted_reason, frozen_usdt_rate, frozen_usdt_amount, entry_status, reverses_entry_id, replaced_by_entry_id, revision_id, employee_name, idempotency_key, operation_id, payment_id, execution_id';
const ORDER_PROFITABILITY_SELECT =
  'order_id, operation_date, cutoff_period, voucher_date, processed_date, entered_at, cutoff_id, origin_account, origin_owner_account_id, destination_account, bot_quote_mode, bot_quote_value, amount_received_origin, amount_to_deliver_dest, status, origin_usdt_rate, dest_usdt_rate, usdt_in, usdt_out, gross_profit_usdt, gross_margin_pct, direct_bank_fee_usdt, net_order_profit_usdt, net_order_margin_pct, created_by, created_at';

@Injectable({
  providedIn: 'root',
})
export class SupabaseService {
  private supabase: SupabaseClient;
  readonly currentProfile = signal<Profile | null>(null);

  constructor() {
    this.supabase = createClient(environment.supabaseUrl, environment.supabaseAnonKey);

    this.supabase.auth.onAuthStateChange((_event, session) => {
      if (!session?.user) {
        this.currentProfile.set(null);
      } else {
        void this.getCurrentProfile(true);
      }
    });
  }

  async signIn(email: string, password: string) {
    const result = await this.supabase.auth.signInWithPassword({ email, password });
    if (!result.error) {
      await this.getCurrentProfile(true);
    }
    return result;
  }

  async signOut() {
    const result = await this.supabase.auth.signOut();
    this.currentProfile.set(null);
    return result;
  }

  async getCurrentUser(): Promise<User | null> {
    const { data } = await this.supabase.auth.getUser();
    return data.user;
  }

  async getCurrentProfile(forceRefresh = false): Promise<Profile | null> {
    const user = await this.getCurrentUser();
    if (!user) {
      this.currentProfile.set(null);
      return null;
    }

    const cached = this.currentProfile();
    if (!forceRefresh && cached && cached.id === user.id) {
      return cached;
    }

    const { data, error } = await this.supabase
      .from('profiles')
      .select('id, email, full_name, role, created_at')
      .eq('id', user.id)
      .single();

    if (error || !data) {
      this.currentProfile.set(null);
      return null;
    }

    const profile = data as Profile;
    this.currentProfile.set(profile);
    return profile;
  }

  async getBinanceAccounts(): Promise<QueryResult<BinanceAccount[]>> {
    const { data, error } = await this.supabase
      .from('binance_accounts')
      .select('code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send, created_at, updated_at')
      .eq('is_active', true)
      .order('code', { ascending: true });

    return { data: (data as BinanceAccount[] | null) ?? null, error };
  }

  async getAllBinanceAccounts(): Promise<QueryResult<BinanceAccount[]>> {
    const { data, error } = await this.supabase
      .from('binance_accounts')
      .select('code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send, created_at, updated_at')
      .order('code', { ascending: true });

    return { data: (data as BinanceAccount[] | null) ?? null, error };
  }

  async createBinanceAccount(
    dto: CreateBinanceAccountDto
  ): Promise<QueryResult<BinanceAccount>> {
    const payload = {
      code: dto.code.trim().toUpperCase(),
      name: dto.name.trim(),
      ves_operation: dto.ves_operation,
      default_usdt_rate: dto.default_usdt_rate,
      is_active: dto.is_active ?? true,
      can_receive: dto.can_receive,
      can_send: dto.can_send,
    };
    const { data, error } = await this.supabase
      .from('binance_accounts')
      .insert(payload)
      .select('code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send, created_at, updated_at')
      .single();

    return { data: (data as BinanceAccount | null) ?? null, error };
  }

  async updateBinanceAccount(
    code: string,
    dto: UpdateBinanceAccountDto
  ): Promise<QueryResult<BinanceAccount>> {
    const payload: UpdateBinanceAccountDto = { ...dto };
    if (payload.name !== undefined) {
      payload.name = payload.name.trim();
    }
    const { data, error } = await this.supabase
      .from('binance_accounts')
      .update(payload)
      .eq('code', code)
      .select('code, name, ves_operation, default_usdt_rate, is_active, can_receive, can_send, created_at, updated_at')
      .single();

    return { data: (data as BinanceAccount | null) ?? null, error };
  }

  async getDailyRates(): Promise<QueryResult<DailyRate[]>> {
    const { data, error } = await this.supabase
      .from('daily_rates')
      .select('id, rate_date, account_code, manual_usdt_rate, updated_by, updated_at')
      .order('rate_date', { ascending: false })
      .order('account_code', { ascending: true })
      .limit(100);

    return { data: (data as DailyRate[] | null) ?? null, error };
  }

  async upsertDailyRate(
    rateDate: string,
    accountCode: string,
    manualUsdtRate: number,
    reason: string
  ): Promise<QueryResult<DailyRate>> {
    const { data, error } = await this.supabase.rpc('upsert_daily_rate', {
      p_rate_date: rateDate,
      p_account_code: accountCode,
      p_manual_usdt_rate: manualUsdtRate,
      p_reason: reason,
    });

    return { data: (data as DailyRate | null) ?? null, error };
  }

  async getOrders(filters: OrdersFilter = {}): Promise<QueryResult<RemittanceOrder[]>> {
    let query = this.supabase
      .from('remittance_orders')
      .select(
        'id, operation_date, cutoff_period, voucher_date, processed_date, entered_at, cutoff_id, origin_account, destination_account, origin_owner_account_id, bot_quote_mode, bot_quote_value, calculation_mode, receivable_status, amount_received_origin, amount_to_deliver_dest, status, notes, created_by, created_at'
      )
      .order('operation_date', { ascending: false })
      .order('created_at', { ascending: false })
      .order('id', { ascending: false });

    const limit = filters.limit ?? 100;
    if (filters.offset !== undefined) {
      query = query.range(filters.offset, filters.offset + limit - 1);
    } else {
      query = query.limit(limit);
    }

    if (filters.destinationAccount) {
      query = query.eq('destination_account', filters.destinationAccount);
    }

    if (filters.excludeDestinationAccount) {
      query = query.neq('destination_account', filters.excludeDestinationAccount);
    }

    if (filters.statuses && filters.statuses.length > 0) {
      query = query.in('status', filters.statuses);
    }

    if (filters.calculationMode) {
      query = query.eq('calculation_mode', filters.calculationMode);
    }

    if (filters.receivableStatus) {
      query = query.eq('receivable_status', filters.receivableStatus);
    }

    if (filters.cutoffId) {
      query = query.eq('cutoff_id', filters.cutoffId);
    }

    if (filters.onlyUnassigned) {
      query = query.is('cutoff_id', null);
    }

    const { data, error } = await query;
    return { data: (data as RemittanceOrder[] | null) ?? null, error };
  }

  async getAllOrdersForReport(
    filters: Omit<OrdersFilter, 'limit' | 'offset'> = {}
  ): Promise<QueryResult<RemittanceOrder[]>> {
    const pageSize = 500;
    const orders: RemittanceOrder[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.getOrders({ ...filters, limit: pageSize, offset });
      if (error) {
        return { data: null, error };
      }

      const page = data ?? [];
      orders.push(...page);
      if (page.length < pageSize) {
        return { data: orders, error: null };
      }
    }
  }

  async createOrder(dto: CreateRemittanceOrderDto): Promise<QueryResult<RemittanceOrder>> {
    const { data, error } = await this.supabase
      .from('remittance_orders')
      .insert({
        operation_date: dto.operation_date,
        cutoff_period: dto.cutoff_period,
        voucher_date: dto.voucher_date ?? dto.operation_date,
        origin_account: dto.origin_account,
        destination_account: dto.destination_account,
        origin_owner_account_id: dto.origin_owner_account_id ?? null,
        bot_quote_mode: dto.bot_quote_mode,
        bot_quote_value: dto.bot_quote_value,
        amount_received_origin: dto.amount_received_origin,
        amount_to_deliver_dest: dto.amount_to_deliver_dest,
        notes: dto.notes ?? null,
      })
      .select(
        'id, operation_date, cutoff_period, voucher_date, processed_date, entered_at, cutoff_id, origin_account, destination_account, origin_owner_account_id, bot_quote_mode, bot_quote_value, calculation_mode, receivable_status, amount_received_origin, amount_to_deliver_dest, status, notes, created_by, created_at'
      )
      .single();

    return { data: (data as RemittanceOrder | null) ?? null, error };
  }

  async getCashLedger(filters: CashLedgerFilter = {}): Promise<QueryResult<CashLedgerEntry[]>> {
    let query = this.supabase
      .from('cash_ledger')
      .select(CASH_LEDGER_SELECT)
      .is('deleted_at', null)
      .order('operation_date', { ascending: false })
      .order('created_at', { ascending: false })
      .order('id', { ascending: false });

    const limit = filters.limit ?? 200;
    if (filters.offset !== undefined) {
      query = query.range(filters.offset, filters.offset + limit - 1);
    } else {
      query = query.limit(limit);
    }

    if (filters.entryId) {
      query = query.eq('id', filters.entryId);
    }

    if (!filters.includeReversed) {
      query = query.eq('entry_status', 'ACTIVE');
    }

    if (filters.accountCode) {
      query = query.eq('account_code', filters.accountCode);
    }

    if (filters.entryType) {
      query = query.eq('entry_type', filters.entryType);
    }

    if (filters.onlyUnassigned) {
      query = query.is('owner_account_id', null);
    } else if (filters.ownerAccountId) {
      query = query.eq('owner_account_id', filters.ownerAccountId);
    }

    if (filters.onlyUnassignedCutoff) {
      query = query.is('cutoff_id', null);
    }

    if (filters.onlyStandalone) {
      query = query.is('order_id', null);
    }

    if (filters.orderIds && filters.orderIds.length > 0) {
      query = query.in('order_id', filters.orderIds);
    }

    if (filters.categories && filters.categories.length > 0) {
      query = query.in('category', filters.categories);
    }

    if (filters.operationDate) {
      query = query.eq('operation_date', filters.operationDate);
    }

    const { data, error } = await query;
    return { data: (data as CashLedgerEntry[] | null) ?? null, error };
  }

  async getAllCashLedger(
    filters: Omit<CashLedgerFilter, 'limit' | 'offset'> = {}
  ): Promise<QueryResult<CashLedgerEntry[]>> {
    const pageSize = 500;
    const entries: CashLedgerEntry[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.getCashLedger({
        ...filters,
        limit: pageSize,
        offset,
      });
      if (error) {
        return { data: null, error };
      }

      const page = data ?? [];
      entries.push(...page);
      if (page.length < pageSize) {
        return { data: entries, error: null };
      }
    }
  }

  async getCashLedgerForOrders(orderIds: string[]): Promise<QueryResult<CashLedgerEntry[]>> {
    const uniqueIds = [...new Set(orderIds.filter((id) => id.trim().length > 0))];
    if (uniqueIds.length === 0) {
      return { data: [], error: null };
    }

    const entries: CashLedgerEntry[] = [];
    const idBatchSize = 50;
    const pageSize = 500;

    for (let batchStart = 0; batchStart < uniqueIds.length; batchStart += idBatchSize) {
      const orderIdBatch = uniqueIds.slice(batchStart, batchStart + idBatchSize);
      let offset = 0;
      let page: CashLedgerEntry[];

      do {
        const { data, error } = await this.supabase
          .from('cash_ledger')
          .select(CASH_LEDGER_SELECT)
          .is('deleted_at', null)
          .eq('entry_status', 'ACTIVE')
          .in('order_id', orderIdBatch)
          .order('operation_date', { ascending: true })
          .order('created_at', { ascending: true })
          .order('id', { ascending: true })
          .range(offset, offset + pageSize - 1);

        if (error) {
          return { data: null, error };
        }

        page = (data as CashLedgerEntry[] | null) ?? [];
        entries.push(...page);
        offset += pageSize;
      } while (page.length === pageSize);
    }

    return { data: entries, error: null };
  }

  async createCashEntry(dto: CreateCashEntryDto): Promise<QueryResult<CashLedgerEntry>> {
    const { data, error } = await this.supabase
      .from('cash_ledger')
      .insert({
        operation_date: dto.operation_date,
        cutoff_period: dto.cutoff_period,
        account_code: dto.account_code,
        entry_type: dto.entry_type,
        category: dto.category,
        amount: dto.amount,
        usdt_pair_amount: dto.usdt_pair_amount ?? null,
        order_id: dto.order_id ?? null,
        owner_account_id: dto.owner_account_id ?? null,
        notes: dto.notes ?? null,
      })
      .select(
        'id, operation_date, cutoff_period, voucher_date, processed_date, entered_at, cutoff_id, account_code, entry_type, category, amount, usdt_pair_amount, order_id, owner_account_id, notes, created_by, created_at, deleted_at, deleted_by, deleted_reason'
      )
      .single();

    return { data: (data as CashLedgerEntry | null) ?? null, error };
  }

  async getOwnerAccounts(): Promise<QueryResult<OwnerAccount[]>> {
    const { data, error } = await this.supabase
      .from('owner_accounts')
      .select(
        'id, owner_name, account_name, account_code, opening_balance, is_active, created_by, created_at'
      )
      .order('account_name', { ascending: true });

    return { data: (data as OwnerAccount[] | null) ?? null, error };
  }

  async createOwnerAccount(dto: CreateOwnerAccountDto): Promise<QueryResult<OwnerAccount>> {
    const { data, error } = await this.supabase
      .from('owner_accounts')
      .insert({
        owner_name: dto.owner_name,
        account_name: dto.account_name,
        account_code: dto.account_code,
        opening_balance: dto.opening_balance,
      })
      .select(
        'id, owner_name, account_name, account_code, opening_balance, is_active, created_by, created_at'
      )
      .single();

    return { data: (data as OwnerAccount | null) ?? null, error };
  }

  async updateOwnerAccountOpeningBalance(
    ownerAccountId: string,
    openingBalance: number
  ): Promise<QueryResult<OwnerAccount>> {
    const { data, error } = await this.supabase
      .from('owner_accounts')
      .update({ opening_balance: openingBalance })
      .eq('id', ownerAccountId)
      .select(
        'id, owner_name, account_name, account_code, opening_balance, is_active, created_by, created_at'
      )
      .maybeSingle();

    return { data: (data as OwnerAccount | null) ?? null, error };
  }

  async getOwnerAccountsBalance(): Promise<QueryResult<OwnerAccountBalance[]>> {
    const { data, error } = await this.supabase
      .from('v_owner_accounts_balance')
      .select(
        'owner_account_id, account_name, owner_name, account_code, opening_balance, total_ingresos, total_egresos, current_balance, movements_count, is_active'
      )
      .order('current_balance', { ascending: false })
      .order('account_name', { ascending: true });

    return { data: (data as OwnerAccountBalance[] | null) ?? null, error };
  }

  async getDailyCashClosingSummary(
    operationDate?: string
  ): Promise<QueryResult<DailyCashClosingRow[]>> {
    let query = this.supabase
      .from('v_daily_cash_closing')
      .select(
        'operation_date, cutoff_period, account_code, total_ingresos, total_egresos, total_bank_fees, net_day_balance, movements_count'
      )
      .order('operation_date', { ascending: false })
      .order('account_code', { ascending: true });

    if (operationDate) {
      query = query.eq('operation_date', operationDate);
    }

    const { data, error } = await query;
    return { data: (data as DailyCashClosingRow[] | null) ?? null, error };
  }

  async getDailyCashClosings(limit = 50): Promise<QueryResult<DailyCashClosingRecord[]>> {
    const { data, error } = await this.supabase
      .from('daily_cash_closings')
      .select(
        'id, closing_date, cutoff_period, owner_account_id, account_code, expected_balance, actual_balance, difference, notes, closed_by, created_at'
      )
      .order('closing_date', { ascending: false })
      .order('created_at', { ascending: false })
      .limit(limit);

    return { data: (data as DailyCashClosingRecord[] | null) ?? null, error };
  }

  async createDailyCashClosing(
    dto: CreateDailyCashClosingDto
  ): Promise<QueryResult<DailyCashClosingRecord>> {
    const { data, error } = await this.supabase
      .from('daily_cash_closings')
      .insert({
        closing_date: dto.closing_date,
        cutoff_period: dto.cutoff_period,
        owner_account_id: dto.owner_account_id ?? null,
        account_code: dto.account_code,
        expected_balance: dto.expected_balance,
        actual_balance: dto.actual_balance,
        notes: dto.notes ?? null,
      })
      .select(
        'id, closing_date, cutoff_period, owner_account_id, account_code, expected_balance, actual_balance, difference, notes, closed_by, created_at'
      )
      .single();

    return { data: (data as DailyCashClosingRecord | null) ?? null, error };
  }

  async getUnassignedAccountSummary(): Promise<QueryResult<UnassignedAccountSummary[]>> {
    const { data, error } = await this.supabase
      .from('v_unassigned_account_summary')
      .select(
        'account_code, total_inflows, total_outflows, boss_outflows, net_balance, movements_count'
      )
      .order('account_code', { ascending: true });

    return { data: (data as UnassignedAccountSummary[] | null) ?? null, error };
  }

  async registerP2pConversion(
    dto: RegisterP2pConversionDto
  ): Promise<QueryResult<RegisterP2pConversionResult>> {
    const { data, error } = await this.supabase.rpc('register_p2p_conversion', {
      p_operation_date: dto.p_operation_date,
      p_cutoff_period: dto.p_cutoff_period,
      p_currency_account: dto.p_currency_account,
      p_direction: dto.p_direction,
      p_currency_amount: dto.p_currency_amount,
      p_usdt_amount: dto.p_usdt_amount,
      p_notes: dto.p_notes ?? null,
      p_owner_account_id: dto.p_owner_account_id ?? null,
      p_usdt_owner_account_id: dto.p_usdt_owner_account_id ?? null,
    });

    const rows = data as RegisterP2pConversionResult[] | null;
    return { data: rows && rows.length > 0 ? rows[0] : null, error };
  }

  async registerOrderPayout(
    dto: RegisterOrderPayoutDto
  ): Promise<QueryResult<RegisterOrderPayoutResult>> {
    const { data, error } = await this.supabase.rpc('register_order_payout', {
      p_order_id: dto.p_order_id,
      p_payout_amount: dto.p_payout_amount,
      p_operation_date: dto.p_operation_date,
      p_cutoff_period: dto.p_cutoff_period ?? null,
      p_bank_fee_amount: dto.p_bank_fee_amount ?? 0,
      p_bank_fee_account: dto.p_bank_fee_account ?? null,
      p_notes: dto.p_notes ?? null,
      p_bank_fee_notes: dto.p_bank_fee_notes ?? null,
      p_owner_account_id: dto.p_owner_account_id ?? null,
    });

    const rows = data as RegisterOrderPayoutResult[] | null;
    return { data: rows && rows.length > 0 ? rows[0] : null, error };
  }

  async registerBsOutflow(
    dto: RegisterBsOutflowDto
  ): Promise<QueryResult<RegisterBsOutflowResult>> {
    const { data, error } = await this.supabase.rpc('register_bs_outflow', {
      p_operation_date: dto.p_operation_date,
      p_cutoff_period: dto.p_cutoff_period,
      p_category: dto.p_category,
      p_amount: dto.p_amount,
      p_owner_account_id: dto.p_owner_account_id,
      p_notes: dto.p_notes,
    });

    const result = data as RegisterBsOutflowResult | RegisterBsOutflowResult[] | null;
    return { data: Array.isArray(result) ? result[0] ?? null : result, error };
  }

  async registerControlRemittance(
    dto: RegisterControlRemittanceDto
  ): Promise<QueryResult<RegisterControlRemittanceResult>> {
    const { data, error } = await this.supabase.rpc('register_control_remittance', {
      p_operation_date: dto.p_operation_date,
      p_cutoff_period: dto.p_cutoff_period,
      p_voucher_date: dto.p_voucher_date,
      p_origin_account: dto.p_origin_account,
      p_destination_account: dto.p_destination_account,
      p_origin_owner_account_id: dto.p_origin_owner_account_id,
      p_bot_quote_mode: dto.p_bot_quote_mode,
      p_bot_quote_value: dto.p_bot_quote_value,
      p_calculation_mode: dto.p_calculation_mode,
      p_amount_received_origin: dto.p_amount_received_origin,
      p_amount_to_deliver_dest: dto.p_amount_to_deliver_dest,
      p_notes: dto.p_notes,
    });

    const result =
      data as RegisterControlRemittanceResult | RegisterControlRemittanceResult[] | null;
    return { data: Array.isArray(result) ? result[0] ?? null : result, error };
  }

  async registerControlReceivableCollection(
    dto: RegisterControlReceivableCollectionDto
  ): Promise<QueryResult<RegisterControlReceivableCollectionResult>> {
    const { data, error } = await this.supabase.rpc(
      'register_control_receivable_collection',
      {
        p_order_id: dto.p_order_id,
        p_operation_date: dto.p_operation_date,
        p_cutoff_period: dto.p_cutoff_period,
        p_voucher_date: dto.p_voucher_date,
        p_owner_account_id: dto.p_owner_account_id ?? null,
        p_notes: dto.p_notes ?? null,
      }
    );

    const result =
      data as
        | RegisterControlReceivableCollectionResult
        | RegisterControlReceivableCollectionResult[]
        | null;
    return { data: Array.isArray(result) ? result[0] ?? null : result, error };
  }

  async registerInternalAccountTransfer(
    dto: RegisterInternalAccountTransferDto
  ): Promise<QueryResult<RegisterInternalAccountTransferResult>> {
    const { data, error } = await this.supabase.rpc('register_internal_account_transfer', {
      p_from_owner_account_id: dto.p_from_owner_account_id,
      p_to_owner_account_id: dto.p_to_owner_account_id,
      p_amount: dto.p_amount,
      p_processed_date: dto.p_processed_date,
      p_notes: dto.p_notes ?? null,
      p_bank_fee_amount: dto.p_bank_fee_amount ?? 0,
    });

    const rows = data as RegisterInternalAccountTransferResult[] | null;
    return { data: rows && rows.length > 0 ? rows[0] : null, error };
  }

  async getOrderProfitability(): Promise<QueryResult<OrderProfitability[]>> {
    const pageSize = 500;
    const orders: OrderProfitability[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.supabase
        .from('v_order_profitability')
        .select(ORDER_PROFITABILITY_SELECT)
        .order('operation_date', { ascending: false })
        .order('created_at', { ascending: false })
        .order('order_id', { ascending: false })
        .range(offset, offset + pageSize - 1);

      if (error) {
        return { data: null, error };
      }

      const page = (data as OrderProfitability[] | null) ?? [];
      orders.push(...page);
      if (page.length < pageSize) {
        return { data: orders, error: null };
      }
    }
  }

  async getDailyNetProfit(): Promise<QueryResult<DailyNetProfit[]>> {
    const { data, error } = await this.supabase
      .from('v_daily_net_profit')
      .select(
        'operation_date, cutoff_period, processed_date, orders_count, volume_usdt, gross_profit_usdt, total_bank_fees_usdt, total_operating_expenses_usdt, net_profit_usdt, net_margin_pct'
      )
      .order('operation_date', { ascending: false })
      .limit(100);

    return { data: (data as DailyNetProfit[] | null) ?? null, error };
  }

  async getCutoffs(): Promise<QueryResult<Cutoff[]>> {
    const { data, error } = await this.supabase
      .from('cutoffs')
      .select(
        'id, name, start_date, end_date, status, closed_by, closed_at, reopened_by, reopened_at, notes, snapshot_orders_count, snapshot_volume_usdt, snapshot_gross_profit_usdt, snapshot_bank_fees_usdt, snapshot_operating_expenses_usdt, snapshot_net_profit_usdt, created_by, created_at'
      )
      .order('start_date', { ascending: false })
      .order('created_at', { ascending: false });

    return { data: (data as Cutoff[] | null) ?? null, error };
  }

  async getReportingCutoffs(): Promise<QueryResult<ReportingCutoff[]>> {
    const { data, error } = await this.supabase
      .from('v_reporting_cutoffs')
      .select('id, name, start_date, end_date, status')
      .order('start_date', { ascending: false });

    return { data: (data as ReportingCutoff[] | null) ?? null, error };
  }

  async createCutoff(dto: CreateCutoffDto): Promise<QueryResult<Cutoff>> {
    const { data, error } = await this.supabase
      .from('cutoffs')
      .insert({
        name: dto.name,
        start_date: dto.start_date,
        end_date: dto.end_date,
        notes: dto.notes ?? null,
      })
      .select(
        'id, name, start_date, end_date, status, closed_by, closed_at, reopened_by, reopened_at, notes, snapshot_orders_count, snapshot_volume_usdt, snapshot_gross_profit_usdt, snapshot_bank_fees_usdt, snapshot_operating_expenses_usdt, snapshot_net_profit_usdt, created_by, created_at'
      )
      .single();

    return { data: (data as Cutoff | null) ?? null, error };
  }

  async assignToCutoff(
    cutoffId: string,
    orderIds: string[],
    notes?: string | null
  ): Promise<QueryResult<number>> {
    const { data, error } = await this.supabase.rpc('assign_to_cutoff', {
      p_cutoff_id: cutoffId,
      p_order_ids: orderIds,
      p_notes: notes ?? null,
    });

    return { data: (data as number | null) ?? null, error };
  }

  async assignOperatingExpensesToCutoff(
    cutoffId: string,
    cashLedgerIds: string[]
  ): Promise<QueryResult<number>> {
    const { data, error } = await this.supabase.rpc('assign_operating_expenses_to_cutoff', {
      p_cutoff_id: cutoffId,
      p_cash_ledger_ids: cashLedgerIds,
    });

    return { data: (data as number | null) ?? null, error };
  }

  async closeCutoff(cutoffId: string, notes?: string | null): Promise<QueryResult<Cutoff>> {
    const { data, error } = await this.supabase.rpc('close_cutoff', {
      p_cutoff_id: cutoffId,
      p_notes: notes ?? null,
    });

    return { data: (data as Cutoff | null) ?? null, error };
  }

  async reopenCutoff(cutoffId: string, notes?: string | null): Promise<QueryResult<Cutoff>> {
    const { data, error } = await this.supabase.rpc('reopen_cutoff', {
      p_cutoff_id: cutoffId,
      p_notes: notes ?? null,
    });

    return { data: (data as Cutoff | null) ?? null, error };
  }

  async updateCashLedgerEntry(dto: UpdateCashLedgerEntryDto): Promise<QueryResult<CashLedgerEntry>> {
    const { data, error } = await this.supabase.rpc('update_cash_ledger_entry', {
      p_entry_id: dto.p_entry_id,
      p_amount: dto.p_amount,
      p_owner_account_id: dto.p_owner_account_id ?? null,
      p_voucher_date: dto.p_voucher_date ?? null,
      p_processed_date: dto.p_processed_date ?? null,
      p_category: dto.p_category ?? null,
      p_notes: dto.p_notes ?? null,
      p_reason: dto.p_reason,
    });

    return { data: (data as CashLedgerEntry | null) ?? null, error };
  }

  async softDeleteCashIncome(dto: SoftDeleteCashIncomeDto): Promise<QueryResult<boolean>> {
    const { data, error } = await this.supabase.rpc('soft_delete_cash_income', {
      p_entry_id: dto.p_entry_id,
      p_reason: dto.p_reason,
    });

    return { data: (data as boolean | null) ?? null, error };
  }

  async getRateBoardSnapshots(limit = 30): Promise<
    QueryResult<
      Array<{
        id: string;
        rate_date: string;
        bs_rate: number;
        countries_snapshot: Array<{ account_code: string; margin_pct: number; usdt_rate: number | null }>;
        barinas_snapshot: Array<{ margin_pct: number; actual_rate: number }>;
        saved_at: string;
      }>
    >
  > {
    const { data, error } = await this.supabase
      .from('rate_board_snapshots')
      .select('id, rate_date, bs_rate, countries_snapshot, barinas_snapshot, saved_at')
      .order('saved_at', { ascending: false })
      .limit(limit);

    return { data: (data as any) ?? [], error };
  }

  async updateRemittanceOrder(dto: UpdateRemittanceOrderDto): Promise<QueryResult<RemittanceOrder>> {
    const { data, error } = await this.supabase.rpc('update_remittance_order', {
      p_order_id: dto.p_order_id,
      p_origin_owner_account_id: dto.p_origin_owner_account_id ?? null,
      p_amount_received_origin: dto.p_amount_received_origin,
      p_amount_to_deliver_dest: dto.p_amount_to_deliver_dest,
      p_bot_quote_value: dto.p_bot_quote_value ?? null,
      p_voucher_date: dto.p_voucher_date ?? null,
      p_processed_date: dto.p_processed_date ?? null,
      p_notes: dto.p_notes ?? null,
      p_reason: dto.p_reason,
      p_origin_account: dto.p_origin_account ?? null,
      p_destination_account: dto.p_destination_account ?? null,
    });

    return { data: (data as RemittanceOrder | null) ?? null, error };
  }

  async cancelRemittanceOrder(
    orderId: string,
    reason: string
  ): Promise<QueryResult<RemittanceOrder>> {
    const { data, error } = await this.supabase.rpc('cancel_remittance_order', {
      p_order_id: orderId,
      p_reason: reason,
    });

    return { data: (data as RemittanceOrder | null) ?? null, error };
  }

  async getAuditLogs(limit = 200): Promise<QueryResult<HumanizedAuditLog[]>> {
    const { data, error } = await this.supabase
      .from('v_audit_logs_humanized')
      .select(
        'id, user_id, user_email, user_full_name, user_role, tabla, accion, reason, datos_anteriores, datos_nuevos, created_at, summary_humanized'
      )
      .order('created_at', { ascending: false })
      .limit(limit);

    return { data: (data as HumanizedAuditLog[] | null) ?? null, error };
  }

  async getRateBoardConfigs(): Promise<QueryResult<RateBoardCountryConfig[]>> {
    const { data, error } = await this.supabase
      .from('rate_board_configs')
      .select(
        'id, sort_order, country_label, account_code, row_group, margin_pct, rounding_mode, decimals'
      )
      .order('sort_order', { ascending: true });

    return { data: (data as RateBoardCountryConfig[] | null) ?? null, error };
  }

  async getRateBoardBarinas(): Promise<QueryResult<RateBoardBarinasTier[]>> {
    const { data, error } = await this.supabase
      .from('rate_board_barinas')
      .select('id, sort_order, tier_label, margin_pct, actual_rate')
      .order('sort_order', { ascending: true });

    return { data: (data as RateBoardBarinasTier[] | null) ?? null, error };
  }

  async saveRateBoard(
    rateDate: string,
    bsRate: number,
    countries: { id: string; account_code: string; margin_pct: number; usdt_rate: number | null }[],
    barinas: { id: string; margin_pct: number; actual_rate: number }[],
    reason: string
  ): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('save_rate_board', {
      p_rate_date: rateDate,
      p_bs_rate: bsRate,
      p_countries: countries,
      p_barinas: barinas,
      p_reason: reason,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async getOrderSplits(orderIds?: string[]): Promise<QueryResult<any[]>> {
    let query = this.supabase
      .from('remittance_order_splits')
      .select('id, order_id, destination_account, amount_to_deliver, override_dest_usdt_rate, status, notes, created_by, created_at')
      .order('created_at', { ascending: true });

    if (orderIds && orderIds.length > 0) {
      query = query.in('order_id', orderIds);
    }

    const { data, error } = await query;
    return { data: (data as any[] | null) ?? null, error };
  }

  async createSplitRemittanceOrder(dto: {
    p_operation_date: string;
    p_cutoff_period: string;
    p_voucher_date: string;
    p_origin_account: string;
    p_origin_owner_account_id?: string | null;
    p_bot_quote_mode: string;
    p_bot_quote_value: number;
    p_amount_received_origin: number;
    p_splits: Array<{ destination_account: string; amount_to_deliver: number; override_dest_usdt_rate?: number | null; notes?: string | null }>;
    p_notes?: string | null;
  }): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('create_split_remittance_order', {
      p_operation_date: dto.p_operation_date,
      p_cutoff_period: dto.p_cutoff_period,
      p_voucher_date: dto.p_voucher_date,
      p_origin_account: dto.p_origin_account,
      p_origin_owner_account_id: dto.p_origin_owner_account_id ?? null,
      p_bot_quote_mode: dto.p_bot_quote_mode,
      p_bot_quote_value: dto.p_bot_quote_value,
      p_amount_received_origin: dto.p_amount_received_origin,
      p_splits: dto.p_splits,
      p_notes: dto.p_notes ?? null,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async updateCashLedgerEntryFull(dto: {
    p_entry_id: string;
    p_amount: number;
    p_account_code?: string | null;
    p_entry_type?: string | null;
    p_owner_account_id?: string | null;
    p_clear_owner_account?: boolean;
    p_voucher_date?: string | null;
    p_processed_date?: string | null;
    p_category?: string | null;
    p_usdt_pair_amount?: number | null;
    p_notes?: string | null;
    p_reason?: string | null;
  }): Promise<QueryResult<CashLedgerEntry>> {
    const { data, error } = await this.supabase.rpc('update_cash_ledger_entry_full', {
      p_entry_id: dto.p_entry_id,
      p_amount: dto.p_amount,
      p_account_code: dto.p_account_code ?? null,
      p_entry_type: dto.p_entry_type ?? null,
      p_owner_account_id: dto.p_owner_account_id ?? null,
      p_clear_owner_account: dto.p_clear_owner_account ?? false,
      p_voucher_date: dto.p_voucher_date ?? null,
      p_processed_date: dto.p_processed_date ?? null,
      p_category: dto.p_category ?? null,
      p_usdt_pair_amount: dto.p_usdt_pair_amount ?? null,
      p_notes: dto.p_notes ?? null,
      p_reason: dto.p_reason ?? 'Corrección por Control/Admin',
    });

    return { data: (data as CashLedgerEntry | null) ?? null, error };
  }

  async updateRemittanceOrderFull(dto: {
    p_order_id: string;
    p_origin_account?: string | null;
    p_destination_account?: string | null;
    p_origin_owner_account_id?: string | null;
    p_clear_owner_account?: boolean;
    p_amount_received_origin?: number | null;
    p_amount_to_deliver_dest?: number | null;
    p_bot_quote_value?: number | null;
    p_status?: string | null;
    p_voucher_date?: string | null;
    p_processed_date?: string | null;
    p_override_origin_usdt_rate?: number | null;
    p_override_dest_usdt_rate?: number | null;
    p_override_gross_profit_usdt?: number | null;
    p_clear_overrides?: boolean;
    p_notes?: string | null;
    p_reason?: string | null;
  }): Promise<QueryResult<RemittanceOrder>> {
    const { data, error } = await this.supabase.rpc('update_remittance_order_full', {
      p_order_id: dto.p_order_id,
      p_origin_account: dto.p_origin_account ?? null,
      p_destination_account: dto.p_destination_account ?? null,
      p_origin_owner_account_id: dto.p_origin_owner_account_id ?? null,
      p_clear_owner_account: dto.p_clear_owner_account ?? false,
      p_amount_received_origin: dto.p_amount_received_origin ?? null,
      p_amount_to_deliver_dest: dto.p_amount_to_deliver_dest ?? null,
      p_bot_quote_value: dto.p_bot_quote_value ?? null,
      p_status: dto.p_status ?? null,
      p_voucher_date: dto.p_voucher_date ?? null,
      p_processed_date: dto.p_processed_date ?? null,
      p_override_origin_usdt_rate: dto.p_override_origin_usdt_rate ?? null,
      p_override_dest_usdt_rate: dto.p_override_dest_usdt_rate ?? null,
      p_override_gross_profit_usdt: dto.p_override_gross_profit_usdt ?? null,
      p_clear_overrides: dto.p_clear_overrides ?? false,
      p_notes: dto.p_notes ?? null,
      p_reason: dto.p_reason ?? 'Corrección por Control/Admin',
    });

    return { data: (data as RemittanceOrder | null) ?? null, error };
  }

  async recalculateOrderRates(dto: {
    p_order_id?: string | null;
    p_processed_date?: string | null;
    p_cutoff_id?: string | null;
    p_clear_overrides?: boolean;
    p_reason?: string | null;
  }): Promise<QueryResult<number>> {
    const { data, error } = await this.supabase.rpc('recalculate_order_rates', {
      p_order_id: dto.p_order_id ?? null,
      p_processed_date: dto.p_processed_date ?? null,
      p_cutoff_id: dto.p_cutoff_id ?? null,
      p_clear_overrides: dto.p_clear_overrides ?? true,
      p_reason: dto.p_reason ?? 'Recálculo de tasas por Control/Admin',
    });

    return { data: (data as number | null) ?? null, error };
  }

  // ============================================================================
  // Núcleo Contable Multipago, Multisalida y Corrección Integral (Migración 15)
  // ============================================================================

  async getClientOperations(limit = 80): Promise<QueryResult<ClientOperation[]>> {
    const { data, error } = await this.supabase
      .from('client_operations')
      .select(
        'id, operation_code, operation_date, cutoff_period, cutoff_id, client_name, notes, status, reconciliation_status, legacy_order_id, idempotency_key, created_by, created_at'
      )
      .order('operation_date', { ascending: false })
      .order('created_at', { ascending: false })
      .limit(limit);

    return { data: (data as ClientOperation[] | null) ?? null, error };
  }

  async getPaymentBalances(filters: {
    verificationStatus?: PaymentVerificationStatus;
    operationId?: string;
    paymentId?: string;
    onlyActive?: boolean;
    limit?: number;
    offset?: number;
  } = {}): Promise<QueryResult<PaymentBalanceView[]>> {
    let query = this.supabase
      .from('v_payment_balances')
      .select(
        'payment_id, operation_id, operation_code, currency_code, owner_account_id, owner_account_name, owner_name, amount_received, accounting_usdt_rate, usdt_equivalent, verification_status, verified_by, verified_at, voucher_reference, payment_date, voucher_date, status, allocated_amount, allocated_usdt, available_amount, available_usdt'
      )
      .order('payment_date', { ascending: false })
      .order('payment_id', { ascending: false });

    if (filters.onlyActive !== false) {
      query = query.eq('status', 'ACTIVE');
    }
    if (filters.verificationStatus) {
      query = query.eq('verification_status', filters.verificationStatus);
    }
    if (filters.operationId) {
      query = query.eq('operation_id', filters.operationId);
    }
    if (filters.paymentId) {
      query = query.eq('payment_id', filters.paymentId);
    }

    const limit = filters.limit ?? 150;
    if (filters.offset !== undefined) {
      query = query.range(filters.offset, filters.offset + limit - 1);
    } else {
      query = query.limit(limit);
    }

    const { data, error } = await query;
    return { data: (data as PaymentBalanceView[] | null) ?? null, error };
  }

  async getAllPaymentBalances(
    filters: Omit<
      {
        verificationStatus?: PaymentVerificationStatus;
        operationId?: string;
        paymentId?: string;
        onlyActive?: boolean;
      },
      'paymentId'
    > = {}
  ): Promise<QueryResult<PaymentBalanceView[]>> {
    const pageSize = 500;
    const payments: PaymentBalanceView[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.getPaymentBalances({
        ...filters,
        limit: pageSize,
        offset,
      });
      if (error) {
        return { data: null, error };
      }

      const page = data ?? [];
      payments.push(...page);
      if (page.length < pageSize) {
        return { data: payments, error: null };
      }
    }
  }

  async getDisbursementQueue(filters: {
    destCurrency?: string;
    onlyPending?: boolean;
    disbursementId?: string;
    limit?: number;
    offset?: number;
  } = {}): Promise<QueryResult<DisbursementQueueItem[]>> {
    let query = this.supabase
      .from('v_disbursement_queue')
      .select(
        'disbursement_id, operation_id, operation_code, operation_date, client_name, dest_country, dest_currency, delivery_method, beneficiary_info, requested_amount_dest, commercial_quote_mode, commercial_rate, commercial_usdt_value, status, requested_at, completed_at, origin_accounts_summary, all_payments_confirmed, verification_badges, funded_usdt, executed_amount_dest, pending_amount_dest, executed_cost_usdt, executed_fee_usdt'
      )
      .order('operation_date', { ascending: false })
      .order('requested_at', { ascending: false })
      .order('disbursement_id', { ascending: false });

    if (filters.destCurrency) {
      query = query.eq('dest_currency', filters.destCurrency);
    }
    if (filters.onlyPending) {
      query = query.in('status', ['PENDING', 'PARTIAL']);
    }
    if (filters.disbursementId) {
      query = query.eq('disbursement_id', filters.disbursementId);
    }

    const limit = filters.limit ?? 150;
    if (filters.offset !== undefined) {
      query = query.range(filters.offset, filters.offset + limit - 1);
    } else {
      query = query.limit(limit);
    }

    const { data, error } = await query;
    return { data: (data as DisbursementQueueItem[] | null) ?? null, error };
  }

  async getAllDisbursementQueue(
    filters: Omit<
      {
        destCurrency?: string;
        onlyPending?: boolean;
        disbursementId?: string;
      },
      'disbursementId'
    > = {}
  ): Promise<QueryResult<DisbursementQueueItem[]>> {
    const pageSize = 500;
    const disbursements: DisbursementQueueItem[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.getDisbursementQueue({
        ...filters,
        limit: pageSize,
        offset,
      });
      if (error) {
        return { data: null, error };
      }

      const page = data ?? [];
      disbursements.push(...page);
      if (page.length < pageSize) {
        return { data: disbursements, error: null };
      }
    }
  }

  async getDisbursementExecutions(limit = 100): Promise<QueryResult<DisbursementExecution[]>> {
    const { data, error } = await this.supabase
      .from('disbursement_executions')
      .select(
        'id, disbursement_id, paid_from_currency, paid_from_owner_account_id, debited_amount, delivered_currency, delivered_amount, effective_rate, debited_usdt_equivalent, fee_amount, fee_currency, fee_usdt_equivalent, execution_date, bank_or_blockchain_ref, cash_ledger_entry_id, fee_ledger_entry_id, idempotency_key, status, reverses_execution_id, revision_id, executed_by, created_at'
      )
      .eq('status', 'ACTIVE')
      .order('execution_date', { ascending: false })
      .order('created_at', { ascending: false })
      .limit(limit);

    return { data: (data as DisbursementExecution[] | null) ?? null, error };
  }

  async getAllDisbursementExecutions(): Promise<QueryResult<DisbursementExecution[]>> {
    const pageSize = 500;
    const executions: DisbursementExecution[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.supabase
        .from('disbursement_executions')
        .select(
          'id, disbursement_id, paid_from_currency, paid_from_owner_account_id, debited_amount, delivered_currency, delivered_amount, effective_rate, debited_usdt_equivalent, fee_amount, fee_currency, fee_usdt_equivalent, execution_date, bank_or_blockchain_ref, cash_ledger_entry_id, fee_ledger_entry_id, idempotency_key, status, reverses_execution_id, revision_id, executed_by, created_at'
        )
        .eq('status', 'ACTIVE')
        .order('execution_date', { ascending: false })
        .order('created_at', { ascending: false })
        .order('id', { ascending: false })
        .range(offset, offset + pageSize - 1);
      if (error) {
        return { data: null, error };
      }

      const page = (data as DisbursementExecution[] | null) ?? [];
      executions.push(...page);
      if (page.length < pageSize) {
        return { data: executions, error: null };
      }
    }
  }

  async getDisbursementExecutionById(
    executionId: string
  ): Promise<QueryResult<DisbursementExecution>> {
    const { data, error } = await this.supabase
      .from('disbursement_executions')
      .select(
        'id, disbursement_id, paid_from_currency, paid_from_owner_account_id, debited_amount, delivered_currency, delivered_amount, effective_rate, debited_usdt_equivalent, fee_amount, fee_currency, fee_usdt_equivalent, execution_date, bank_or_blockchain_ref, cash_ledger_entry_id, fee_ledger_entry_id, idempotency_key, status, reverses_execution_id, revision_id, executed_by, created_at'
      )
      .eq('id', executionId)
      .eq('status', 'ACTIVE')
      .maybeSingle();

    return { data: (data as DisbursementExecution | null) ?? null, error };
  }

  async getOperationProfitability(limit = 200): Promise<QueryResult<OperationProfitabilityView[]>> {
    const { data, error } = await this.supabase
      .from('v_operation_profitability')
      .select(
        'operation_id, operation_code, operation_date, cutoff_period, cutoff_id, client_name, status, reconciliation_status, legacy_order_id, received_usdt, allocated_usdt, unallocated_usdt, executed_cost_usdt, bank_fees_usdt, gross_profit_usdt, net_profit_usdt, net_margin_pct'
      )
      .order('operation_date', { ascending: false })
      .limit(limit);

    return { data: (data as OperationProfitabilityView[] | null) ?? null, error };
  }

  async getAllOperationProfitability(): Promise<QueryResult<OperationProfitabilityView[]>> {
    const pageSize = 500;
    const operations: OperationProfitabilityView[] = [];

    for (let offset = 0; ; offset += pageSize) {
      const { data, error } = await this.supabase
        .from('v_operation_profitability')
        .select(
          'operation_id, operation_code, operation_date, cutoff_period, cutoff_id, client_name, status, reconciliation_status, legacy_order_id, received_usdt, allocated_usdt, unallocated_usdt, executed_cost_usdt, bank_fees_usdt, gross_profit_usdt, net_profit_usdt, net_margin_pct'
        )
        .order('operation_date', { ascending: false })
        .order('operation_code', { ascending: false })
        .range(offset, offset + pageSize - 1);
      if (error) {
        return { data: null, error };
      }

      const page = (data as OperationProfitabilityView[] | null) ?? [];
      operations.push(...page);
      if (page.length < pageSize) {
        return { data: operations, error: null };
      }
    }
  }

  async getFinancialRevisions(limit = 100): Promise<QueryResult<FinancialRevision[]>> {
    const { data, error } = await this.supabase
      .from('financial_revisions')
      .select(
        'id, revision_type, entity_table, entity_id, reason, before_snapshot, after_snapshot, balance_deltas, actor_id, created_at'
      )
      .order('created_at', { ascending: false })
      .limit(limit);

    return { data: (data as FinancialRevision[] | null) ?? null, error };
  }

  async getOwnerAccountOpeningHistory(
    ownerAccountId?: string,
    limit = 100
  ): Promise<QueryResult<OwnerAccountOpeningHistory[]>> {
    let query = this.supabase
      .from('owner_account_opening_history')
      .select(
        'id, owner_account_id, previous_balance, new_balance, delta_amount, reason, revision_id, changed_by, created_at'
      )
      .order('created_at', { ascending: false })
      .limit(limit);

    if (ownerAccountId) {
      query = query.eq('owner_account_id', ownerAccountId);
    }

    const { data, error } = await query;
    return { data: (data as OwnerAccountOpeningHistory[] | null) ?? null, error };
  }

  async createClientOperation(
    dto: CreateClientOperationDto
  ): Promise<QueryResult<CreateClientOperationResult>> {
    const { data, error } = await this.supabase.rpc('create_client_operation', {
      p_operation_date: dto.p_operation_date,
      p_client_name: dto.p_client_name,
      p_notes: dto.p_notes,
      p_payments: dto.p_payments,
      p_disbursements: dto.p_disbursements,
      p_allocations: dto.p_allocations ?? null,
      p_idempotency_key: dto.p_idempotency_key ?? null,
    });

    return { data: (data as CreateClientOperationResult | null) ?? null, error };
  }

  async addOperationPayment(dto: AddOperationPaymentDto): Promise<QueryResult<OperationPayment>> {
    const { data, error } = await this.supabase.rpc('add_operation_payment', {
      p_operation_id: dto.p_operation_id,
      p_currency_code: dto.p_currency_code,
      p_owner_account_id: dto.p_owner_account_id,
      p_amount_received: dto.p_amount_received,
      p_payment_date: dto.p_payment_date ?? null,
      p_voucher_date: dto.p_voucher_date ?? null,
      p_voucher_reference: dto.p_voucher_reference ?? null,
      p_is_credit_receivable: dto.p_is_credit_receivable ?? false,
      p_idempotency_key: dto.p_idempotency_key ?? null,
    });

    return { data: (data as OperationPayment | null) ?? null, error };
  }

  async confirmOperationPayment(
    dto: ConfirmOperationPaymentDto
  ): Promise<QueryResult<OperationPayment>> {
    const { data, error } = await this.supabase.rpc('confirm_operation_payment', {
      p_payment_id: dto.p_payment_id,
      p_notes: dto.p_notes ?? null,
    });

    return { data: (data as OperationPayment | null) ?? null, error };
  }

  async addOperationDisbursement(
    dto: AddOperationDisbursementDto
  ): Promise<QueryResult<OperationDisbursement>> {
    const { data, error } = await this.supabase.rpc('add_operation_disbursement', {
      p_operation_id: dto.p_operation_id,
      p_dest_country: dto.p_dest_country,
      p_dest_currency: dto.p_dest_currency,
      p_delivery_method: dto.p_delivery_method,
      p_beneficiary_info: dto.p_beneficiary_info,
      p_requested_amount_dest: dto.p_requested_amount_dest,
      p_commercial_quote_mode: dto.p_commercial_quote_mode ?? 'DIRECT_AMOUNT',
      p_commercial_rate: dto.p_commercial_rate ?? 1,
      p_delivery_fee_amount: dto.p_delivery_fee_amount ?? 0,
      p_delivery_fee_currency: dto.p_delivery_fee_currency ?? null,
    });

    return { data: (data as OperationDisbursement | null) ?? null, error };
  }

  async allocatePaymentToDisbursement(
    dto: AllocatePaymentToDisbursementDto
  ): Promise<QueryResult<PaymentAllocation>> {
    const { data, error } = await this.supabase.rpc('allocate_payment_to_disbursement', {
      p_payment_id: dto.p_payment_id,
      p_disbursement_id: dto.p_disbursement_id,
      p_allocated_amount_payment_currency: dto.p_allocated_amount_payment_currency,
    });

    return { data: (data as PaymentAllocation | null) ?? null, error };
  }

  async executeDisbursement(
    dto: ExecuteDisbursementDto
  ): Promise<QueryResult<DisbursementExecution>> {
    const { data, error } = await this.supabase.rpc('execute_disbursement', {
      p_disbursement_id: dto.p_disbursement_id,
      p_paid_from_currency: dto.p_paid_from_currency,
      p_paid_from_owner_account_id: dto.p_paid_from_owner_account_id,
      p_debited_amount: dto.p_debited_amount,
      p_delivered_amount: dto.p_delivered_amount,
      p_execution_date: dto.p_execution_date ?? null,
      p_bank_or_blockchain_ref: dto.p_bank_or_blockchain_ref ?? null,
      p_fee_amount: dto.p_fee_amount ?? 0,
      p_fee_currency: dto.p_fee_currency ?? null,
      p_override_unverified: dto.p_override_unverified ?? false,
      p_override_reason: dto.p_override_reason ?? null,
      p_allow_overdraft: dto.p_allow_overdraft ?? false,
      p_overdraft_reason: dto.p_overdraft_reason ?? null,
      p_idempotency_key: dto.p_idempotency_key ?? null,
    });

    return { data: (data as DisbursementExecution | null) ?? null, error };
  }

  async registerOperatingOutflow(dto: RegisterOperatingOutflowDto): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('register_operating_outflow', {
      p_operation_date: dto.p_operation_date,
      p_cutoff_period: dto.p_cutoff_period,
      p_currency_code: dto.p_currency_code,
      p_owner_account_id: dto.p_owner_account_id,
      p_category: dto.p_category,
      p_amount: dto.p_amount,
      p_notes: dto.p_notes,
      p_employee_name: dto.p_employee_name ?? null,
      p_allow_overdraft: dto.p_allow_overdraft ?? false,
      p_overdraft_reason: dto.p_overdraft_reason ?? null,
      p_idempotency_key: dto.p_idempotency_key ?? null,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async correctCashLedgerEntryIntegral(
    dto: CorrectCashLedgerEntryIntegralDto
  ): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('correct_cash_ledger_entry_integral', {
      p_entry_id: dto.p_entry_id,
      p_new_amount: dto.p_new_amount,
      p_new_category: dto.p_new_category,
      p_new_owner_account_id: dto.p_new_owner_account_id,
      p_new_employee_name: dto.p_new_employee_name ?? null,
      p_new_frozen_usdt_rate: dto.p_new_frozen_usdt_rate ?? null,
      p_new_notes: dto.p_new_notes ?? null,
      p_reason: dto.p_reason,
      p_allow_overdraft: dto.p_allow_overdraft ?? false,
      p_overdraft_reason: dto.p_overdraft_reason ?? null,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async reverseCashLedgerEntryIntegral(
    dto: ReverseCashLedgerEntryIntegralDto
  ): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('reverse_cash_ledger_entry_integral', {
      p_entry_id: dto.p_entry_id,
      p_reason: dto.p_reason,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async correctOperationPaymentIntegral(
    dto: CorrectOperationPaymentIntegralDto
  ): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('correct_operation_payment_integral', {
      p_payment_id: dto.p_payment_id,
      p_new_amount_received: dto.p_new_amount_received,
      p_new_owner_account_id: dto.p_new_owner_account_id,
      p_new_accounting_usdt_rate: dto.p_new_accounting_usdt_rate ?? null,
      p_new_voucher_reference: dto.p_new_voucher_reference ?? null,
      p_new_notes: dto.p_new_notes ?? null,
      p_reason: dto.p_reason,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async correctOperationDisbursementIntegral(
    dto: CorrectOperationDisbursementIntegralDto
  ): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('correct_operation_disbursement_integral', {
      p_disbursement_id: dto.p_disbursement_id,
      p_new_requested_amount_dest: dto.p_new_requested_amount_dest,
      p_new_commercial_rate: dto.p_new_commercial_rate,
      p_new_beneficiary_info: dto.p_new_beneficiary_info ?? null,
      p_reason: dto.p_reason,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async correctDisbursementExecutionIntegral(
    dto: CorrectDisbursementExecutionIntegralDto
  ): Promise<QueryResult<string>> {
    const { data, error } = await this.supabase.rpc('correct_disbursement_execution_integral', {
      p_execution_id: dto.p_execution_id,
      p_new_paid_from_owner_account_id: dto.p_new_paid_from_owner_account_id,
      p_new_debited_amount: dto.p_new_debited_amount,
      p_new_delivered_amount: dto.p_new_delivered_amount,
      p_new_fee_amount: dto.p_new_fee_amount ?? 0,
      p_new_bank_ref: dto.p_new_bank_ref ?? null,
      p_reason: dto.p_reason,
      p_allow_overdraft: dto.p_allow_overdraft ?? false,
      p_overdraft_reason: dto.p_overdraft_reason ?? null,
    });

    return { data: (data as string | null) ?? null, error };
  }

  async correctOwnerAccountOpeningBalance(
    dto: CorrectOwnerAccountOpeningBalanceDto
  ): Promise<QueryResult<OwnerAccount>> {
    const { data, error } = await this.supabase.rpc('correct_owner_account_opening_balance', {
      p_owner_account_id: dto.p_owner_account_id,
      p_new_opening_balance: dto.p_new_opening_balance,
      p_reason: dto.p_reason,
    });

    return { data: (data as OwnerAccount | null) ?? null, error };
  }
}
