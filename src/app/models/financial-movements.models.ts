import type {
  CashLedgerEntry,
  DisbursementExecution,
  DisbursementQueueItem,
  OperationProfitabilityView,
  OrderProfitability,
  OwnerAccount,
  PaymentBalanceView,
} from './accounting.models';

export type FinancialMovementSource = 'payment' | 'disbursement' | 'execution' | 'ledger';
export type FinancialMovementDirection = 'INGRESO' | 'EGRESO' | 'SOLICITUD';

export interface FinancialMovementRow {
  id: string;
  source: FinancialMovementSource;
  date: string;
  operationId: string | null;
  operationCode: string;
  orderId: string | null;
  direction: FinancialMovementDirection;
  label: string;
  category: CashLedgerEntry['category'] | null;
  currency: string;
  amount: number;
  accountLabel: string;
  rate: number | null;
  rateLabel: string;
  usdtAmount: number | null;
  deliveredAmount: number | null;
  deliveredCurrency: string | null;
  feeAmount: number | null;
  feeCurrency: string | null;
  feeUsdtAmount: number | null;
  status: string;
  notes: string;
  grossProfitUsdt: number | null;
  netProfitUsdt: number | null;
  netMarginPct: number | null;
  ledgerEntryId: string | null;
  paymentId: string | null;
  disbursementId: string | null;
  executionId: string | null;
  canConfirm: boolean;
  canExecute: boolean;
}

export interface FinancialOrderSummaryRow {
  id: string;
  kind: 'order' | 'operation';
  date: string;
  label: string;
  status: string;
  sourceCurrency: string;
  sourceAmount: number;
  destinationCurrency: string;
  destinationAmount: number;
  rate: number | null;
  receivedUsdt: number;
  paidUsdt: number;
  grossProfitUsdt: number;
  feesUsdt: number;
  netProfitUsdt: number;
  netMarginPct: number;
  movementCount: number;
}

function getOwnerLabel(
  ownerAccountId: string | null | undefined,
  ownerAccounts: OwnerAccount[],
  fallback?: string | null
): string {
  if (!ownerAccountId) return fallback || 'Sin cuenta asignada';
  const account = ownerAccounts.find((item) => item.id === ownerAccountId);
  return account
    ? `${account.owner_name} — ${account.account_name}`
    : fallback || 'Cuenta no disponible';
}

function getProfitability(
  orderId: string | null,
  operationId: string | null,
  orderProfitabilityById: Map<string, OrderProfitability>,
  operationProfitabilityById: Map<string, OperationProfitabilityView>
): Pick<FinancialMovementRow, 'orderId' | 'grossProfitUsdt' | 'netProfitUsdt' | 'netMarginPct'> {
  const operationProfitability = operationId
    ? operationProfitabilityById.get(operationId)
    : undefined;
  const resolvedOrderId = orderId ?? operationProfitability?.legacy_order_id ?? null;
  const orderProfitability = resolvedOrderId
    ? orderProfitabilityById.get(resolvedOrderId)
    : undefined;

  if (orderProfitability) {
    return {
      orderId: resolvedOrderId,
      grossProfitUsdt: Number(orderProfitability.gross_profit_usdt),
      netProfitUsdt: Number(orderProfitability.net_order_profit_usdt),
      netMarginPct: Number(orderProfitability.net_order_margin_pct),
    };
  }
  if (operationProfitability) {
    return {
      orderId: resolvedOrderId,
      grossProfitUsdt: Number(operationProfitability.gross_profit_usdt),
      netProfitUsdt: Number(operationProfitability.net_profit_usdt),
      netMarginPct: Number(operationProfitability.net_margin_pct),
    };
  }
  return {
    orderId: resolvedOrderId,
    grossProfitUsdt: null,
    netProfitUsdt: null,
    netMarginPct: null,
  };
}

function getBeneficiaryLabel(item: DisbursementQueueItem): string {
  const info = item.beneficiary_info ?? {};
  return [info['name'], info['account_or_phone'], info['bank']]
    .map((value) => (typeof value === 'string' ? value.trim() : ''))
    .filter((value) => value.length > 0)
    .join(' · ');
}

export function buildFinancialMovementRows(
  ledgerEntries: CashLedgerEntry[],
  payments: PaymentBalanceView[],
  disbursements: DisbursementQueueItem[],
  executions: DisbursementExecution[],
  ownerAccounts: OwnerAccount[],
  orderProfitability: OrderProfitability[],
  operationProfitability: OperationProfitabilityView[]
): FinancialMovementRow[] {
  const orderProfitabilityById = new Map(
    orderProfitability.map((item) => [item.order_id, item])
  );
  const operationProfitabilityById = new Map(
    operationProfitability.map((item) => [item.operation_id, item])
  );
  const disbursementById = new Map(
    disbursements.map((item) => [item.disbursement_id, item])
  );
  const paymentIds = new Set(payments.map((item) => item.payment_id));
  const executionIds = new Set(executions.map((item) => item.id));
  const rows: FinancialMovementRow[] = [];

  for (const payment of payments) {
    const profit = getProfitability(
      null,
      payment.operation_id,
      orderProfitabilityById,
      operationProfitabilityById
    );
    rows.push({
      id: `payment:${payment.payment_id}`,
      source: 'payment',
      date: payment.payment_date,
      operationId: payment.operation_id,
      operationCode: payment.operation_code,
      direction: 'INGRESO',
      label: 'Pago recibido',
      category: null,
      currency: payment.currency_code,
      amount: Number(payment.amount_received),
      accountLabel: getOwnerLabel(
        payment.owner_account_id,
        ownerAccounts,
        [payment.owner_name, payment.owner_account_name].filter(Boolean).join(' — ')
      ),
      rate: Number(payment.accounting_usdt_rate),
      rateLabel: 'Tasa contable',
      usdtAmount: Number(payment.usdt_equivalent),
      deliveredAmount: null,
      deliveredCurrency: null,
      feeAmount: null,
      feeCurrency: null,
      feeUsdtAmount: null,
      status: payment.verification_status,
      notes: payment.voucher_reference ?? '',
      ...profit,
      ledgerEntryId: null,
      paymentId: payment.payment_id,
      disbursementId: null,
      executionId: null,
      canConfirm: payment.verification_status === 'PENDING_VERIFICATION',
      canExecute: false,
    });
  }

  for (const disbursement of disbursements) {
    const profit = getProfitability(
      null,
      disbursement.operation_id,
      orderProfitabilityById,
      operationProfitabilityById
    );
    rows.push({
      id: `disbursement:${disbursement.disbursement_id}`,
      source: 'disbursement',
      date: disbursement.requested_at,
      operationId: disbursement.operation_id,
      operationCode: disbursement.operation_code,
      direction: 'SOLICITUD',
      label: 'Salida solicitada',
      category: null,
      currency: disbursement.dest_currency,
      amount: Number(disbursement.requested_amount_dest),
      accountLabel: 'Cuenta se define al ejecutar',
      rate: Number(disbursement.commercial_rate),
      rateLabel: 'Tasa comercial',
      usdtAmount: Number(disbursement.commercial_usdt_value),
      deliveredAmount: null,
      deliveredCurrency: null,
      feeAmount: null,
      feeCurrency: null,
      feeUsdtAmount: null,
      status: disbursement.status,
      notes: getBeneficiaryLabel(disbursement),
      ...profit,
      ledgerEntryId: null,
      paymentId: null,
      disbursementId: disbursement.disbursement_id,
      executionId: null,
      canConfirm: false,
      canExecute:
        (disbursement.status === 'PENDING' || disbursement.status === 'PARTIAL') &&
        Number(disbursement.pending_amount_dest) > 0,
    });
  }

  for (const execution of executions) {
    const disbursement = disbursementById.get(execution.disbursement_id);
    const profit = getProfitability(
      null,
      disbursement?.operation_id ?? null,
      orderProfitabilityById,
      operationProfitabilityById
    );
    rows.push({
      id: `execution:${execution.id}`,
      source: 'execution',
      date: execution.execution_date,
      operationId: disbursement?.operation_id ?? null,
      operationCode: disbursement?.operation_code ?? execution.disbursement_id,
      direction: 'EGRESO',
      label: 'Ejecución física',
      category: null,
      currency: execution.paid_from_currency,
      amount: Number(execution.debited_amount),
      accountLabel: getOwnerLabel(execution.paid_from_owner_account_id, ownerAccounts),
      rate: Number(execution.effective_rate),
      rateLabel: 'Tasa de ejecución',
      usdtAmount: Number(execution.debited_usdt_equivalent),
      deliveredAmount: Number(execution.delivered_amount),
      deliveredCurrency: execution.delivered_currency,
      feeAmount: Number(execution.fee_amount),
      feeCurrency: execution.fee_currency,
      feeUsdtAmount: Number(execution.fee_usdt_equivalent),
      status: execution.status,
      notes: execution.bank_or_blockchain_ref ?? '',
      ...profit,
      ledgerEntryId: execution.cash_ledger_entry_id,
      paymentId: null,
      disbursementId: execution.disbursement_id,
      executionId: execution.id,
      canConfirm: false,
      canExecute: false,
    });
  }

  for (const entry of ledgerEntries) {
    if (
      entry.entry_status === 'ACTIVE' &&
      entry.payment_id &&
      paymentIds.has(entry.payment_id)
    ) {
      continue;
    }
    if (
      entry.entry_status === 'ACTIVE' &&
      entry.execution_id &&
      executionIds.has(entry.execution_id)
    ) {
      continue;
    }

    const operation = entry.operation_id
      ? operationProfitabilityById.get(entry.operation_id)
      : undefined;
    const operationCode = operation?.operation_code ?? entry.order_id ?? 'Sin orden/operación';
    const profit = getProfitability(
      entry.order_id,
      entry.operation_id ?? null,
      orderProfitabilityById,
      operationProfitabilityById
    );
    rows.push({
      id: `ledger:${entry.id}`,
      source: 'ledger',
      date: entry.operation_date,
      operationId: entry.operation_id ?? null,
      operationCode,
      direction: entry.entry_type,
      label: entry.category,
      category: entry.category,
      currency: entry.account_code,
      amount: Number(entry.amount),
      accountLabel: getOwnerLabel(entry.owner_account_id, ownerAccounts),
      rate: entry.frozen_usdt_rate == null ? null : Number(entry.frozen_usdt_rate),
      rateLabel: 'Tasa USDT congelada',
      usdtAmount: entry.frozen_usdt_amount == null ? null : Number(entry.frozen_usdt_amount),
      deliveredAmount: null,
      deliveredCurrency: null,
      feeAmount: null,
      feeCurrency: null,
      feeUsdtAmount: null,
      status: entry.entry_status ?? 'ACTIVE',
      notes: entry.notes ?? '',
      ...profit,
      ledgerEntryId: entry.id,
      paymentId: entry.payment_id ?? null,
      disbursementId: null,
      executionId: entry.execution_id ?? null,
      canConfirm: false,
      canExecute: false,
    });
  }

  return rows.sort((left, right) => right.date.localeCompare(left.date) || right.id.localeCompare(left.id));
}

export function buildFinancialOrderSummaryRows(
  orderProfitability: OrderProfitability[],
  operationProfitability: OperationProfitabilityView[],
  movementRows: FinancialMovementRow[]
): FinancialOrderSummaryRow[] {
  const movementCounts = new Map<string, number>();
  for (const movement of movementRows) {
    const key = movement.orderId ?? movement.operationId;
    if (!key) continue;
    movementCounts.set(key, (movementCounts.get(key) ?? 0) + 1);
  }

  const orders = orderProfitability.map((order): FinancialOrderSummaryRow => ({
    id: order.order_id,
    kind: 'order',
    date: order.operation_date,
    label: `${order.origin_account} → ${order.destination_account}`,
    status: order.status,
    sourceCurrency: order.origin_account,
    sourceAmount: Number(order.amount_received_origin),
    destinationCurrency: order.destination_account,
    destinationAmount: Number(order.amount_to_deliver_dest),
    rate: Number(order.origin_usdt_rate),
    receivedUsdt: Number(order.usdt_in),
    paidUsdt: Number(order.usdt_out),
    grossProfitUsdt: Number(order.gross_profit_usdt),
    feesUsdt: Number(order.direct_bank_fee_usdt),
    netProfitUsdt: Number(order.net_order_profit_usdt),
    netMarginPct: Number(order.net_order_margin_pct),
    movementCount: movementCounts.get(order.order_id) ?? 0,
  }));
  const legacyOrderIds = new Set(orderProfitability.map((order) => order.order_id));
  const operations = operationProfitability
    .filter((operation) => !operation.legacy_order_id || !legacyOrderIds.has(operation.legacy_order_id))
    .map((operation): FinancialOrderSummaryRow => ({
      id: operation.operation_id,
      kind: 'operation',
      date: operation.operation_date,
      label: operation.client_name || operation.operation_code,
      status: operation.status,
      sourceCurrency: 'USDT',
      sourceAmount: Number(operation.received_usdt),
      destinationCurrency: 'USDT',
      destinationAmount: Number(operation.executed_cost_usdt),
      rate: null,
      receivedUsdt: Number(operation.received_usdt),
      paidUsdt: Number(operation.executed_cost_usdt),
      grossProfitUsdt: Number(operation.gross_profit_usdt),
      feesUsdt: Number(operation.bank_fees_usdt),
      netProfitUsdt: Number(operation.net_profit_usdt),
      netMarginPct: Number(operation.net_margin_pct),
      movementCount: movementCounts.get(operation.operation_id) ?? 0,
    }));

  return [...orders, ...operations].sort(
    (left, right) => right.date.localeCompare(left.date) || left.label.localeCompare(right.label)
  );
}
