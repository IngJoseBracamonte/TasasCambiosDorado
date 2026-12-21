import assert from 'node:assert/strict';
import test from 'node:test';
import {
  buildFinancialMovementRows,
  buildFinancialOrderSummaryRows,
} from './financial-movements.models.ts';

test('does not duplicate an active ledger entry already represented by a payment', () => {
  const payment = {
    payment_id: 'payment-1',
    operation_id: 'operation-1',
    operation_code: 'OP-001',
    currency_code: 'VES',
    owner_account_id: null,
    owner_account_name: null,
    owner_name: null,
    amount_received: 100,
    accounting_usdt_rate: 50,
    usdt_equivalent: 2,
    verification_status: 'CONFIRMED',
    voucher_reference: null,
    payment_date: '2026-12-01',
  };
  const ledger = {
    id: 'ledger-1',
    payment_id: 'payment-1',
    entry_status: 'ACTIVE',
    entry_type: 'INGRESO',
    operation_date: '2026-12-01',
    operation_id: 'operation-1',
    account_code: 'VES',
    category: 'PAGO_CLIENTE',
    amount: 100,
  };
  const reversedLedger = { ...ledger, id: 'ledger-reversed', entry_status: 'REVERSED' };

  const rows = buildFinancialMovementRows(
    [ledger, reversedLedger],
    [payment],
    [],
    [],
    [],
    [],
    []
  );

  assert.equal(rows.length, 2);
  assert.ok(rows.some((row) => row.id === 'payment:payment-1'));
  assert.ok(rows.some((row) => row.id === 'ledger:ledger-reversed'));
  assert.equal(rows.some((row) => row.id === 'ledger:ledger-1'), false);
});

test('does not duplicate an active ledger entry already represented by an execution', () => {
  const disbursement = {
    disbursement_id: 'disbursement-1',
    operation_id: 'operation-1',
    operation_code: 'OP-001',
    dest_currency: 'VES',
    requested_amount_dest: 100,
    commercial_rate: 50,
    commercial_usdt_value: 2,
    requested_at: '2026-12-01',
    status: 'COMPLETED',
    pending_amount_dest: 0,
    beneficiary_info: {},
  };
  const execution = {
    id: 'execution-1',
    disbursement_id: 'disbursement-1',
    paid_from_currency: 'USDT',
    paid_from_owner_account_id: null,
    debited_amount: 2,
    delivered_currency: 'VES',
    delivered_amount: 100,
    effective_rate: 50,
    debited_usdt_equivalent: 2,
    fee_amount: 0,
    fee_currency: null,
    fee_usdt_equivalent: 0,
    execution_date: '2026-12-01',
    status: 'ACTIVE',
    bank_or_blockchain_ref: null,
  };
  const ledger = {
    id: 'execution-ledger-1',
    execution_id: 'execution-1',
    entry_status: 'ACTIVE',
    entry_type: 'EGRESO',
    operation_date: '2026-12-01',
    operation_id: 'operation-1',
    account_code: 'USDT',
    category: 'PAGO_VES',
    amount: 2,
  };

  const rows = buildFinancialMovementRows(
    [ledger],
    [],
    [disbursement],
    [execution],
    [],
    [],
    []
  );

  assert.equal(rows.length, 2);
  assert.ok(rows.some((row) => row.id === 'disbursement:disbursement-1'));
  const executionRow = rows.find((row) => row.id === 'execution:execution-1');
  assert.equal(executionRow?.deliveredAmount, 100);
  assert.equal(rows.some((row) => row.id === 'ledger:execution-ledger-1'), false);
});

test('uses official profitability values and counts movements in the order summary', () => {
  const order = {
    order_id: 'order-1',
    operation_date: '2026-12-01',
    origin_account: 'VES',
    destination_account: 'USD-USA',
    status: 'COMPLETED',
    amount_received_origin: 100,
    amount_to_deliver_dest: 2,
    origin_usdt_rate: 50,
    usdt_in: 2,
    usdt_out: 1.8,
    gross_profit_usdt: 0.2,
    direct_bank_fee_usdt: 0.05,
    net_order_profit_usdt: 0.15,
    net_order_margin_pct: 7.5,
  };
  const movement = {
    orderId: 'order-1',
    operationId: 'operation-1',
  };

  const [summary] = buildFinancialOrderSummaryRows([order], [], [movement]);

  assert.equal(summary.netProfitUsdt, 0.15);
  assert.equal(summary.netMarginPct, 7.5);
  assert.equal(summary.movementCount, 1);
});
