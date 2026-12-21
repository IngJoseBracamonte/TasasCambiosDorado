import assert from 'node:assert/strict';
import test from 'node:test';
import {
  buildOrderMovementRows,
  summarizeOrderMovementRows,
} from './order-financial-detail.models.ts';

const ownerAccounts = [
  {
    id: 'owner-cop',
    owner_name: 'María',
    account_name: 'Bancolombia',
  },
];

function ledgerEntry(overrides) {
  return {
    id: 'entry',
    operation_date: '2026-12-20',
    cutoff_period: '2026-12-01',
    account_code: 'COP',
    entry_type: 'INGRESO',
    category: 'ORDEN_CLIENTE',
    amount: 1000,
    usdt_pair_amount: null,
    order_id: 'order-1',
    owner_account_id: 'owner-cop',
    notes: null,
    created_by: 'user-1',
    created_at: '2026-12-20T10:00:00.000Z',
    entry_status: 'ACTIVE',
    deleted_at: null,
    frozen_usdt_amount: 0.25,
    ...overrides,
  };
}

test('maps each income, payout and its matching fee to an order detail row', () => {
  const rows = buildOrderMovementRows(
    [
      ledgerEntry({ id: 'income-1' }),
      ledgerEntry({
        id: 'payout-1',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        amount: 500,
        created_at: '2026-12-20T11:00:00.000Z',
        frozen_usdt_amount: 0.5,
      }),
      ledgerEntry({
        id: 'fee-1',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'GASTO_BANCARIO',
        amount: 5,
        created_at: '2026-12-20T11:00:00.000Z',
        frozen_usdt_amount: 0.005,
      }),
      ledgerEntry({
        id: 'payout-2',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        amount: 300,
        created_at: '2026-12-20T12:00:00.000Z',
        frozen_usdt_amount: 0.3,
      }),
      ledgerEntry({
        id: 'reversed-payout',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        amount: 999,
        entry_status: 'REVERSED',
      }),
    ],
    ownerAccounts
  );

  assert.deepEqual(
    rows.map((row) => row.label),
    ['Ingreso recibido', 'Envío #1', 'Gasto bancario del envío #1', 'Envío #2']
  );
  assert.equal(rows[0].ownerLabel, 'María — Bancolombia');
  assert.equal(rows[2].usdtAmount, 0.005);
  assert.deepEqual(summarizeOrderMovementRows(rows), {
    incomeCount: 1,
    payoutCount: 2,
    feeCount: 1,
    incomeMissingUsdtCount: 0,
    payoutMissingUsdtCount: 0,
    feeMissingUsdtCount: 0,
    unlinkedFeeCount: 0,
    incomeUsdt: 0.25,
    payoutUsdt: 0.8,
    feeUsdt: 0.005,
  });
});

test('does not assign an unlinked fee to a payout and marks absent frozen USDT', () => {
  const rows = buildOrderMovementRows(
    [
      ledgerEntry({
        id: 'payout',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        created_at: '2026-12-20T11:00:00.000Z',
      }),
      ledgerEntry({
        id: 'fee',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'GASTO_BANCARIO',
        created_at: '2026-12-20T12:00:00.000Z',
        frozen_usdt_amount: null,
      }),
      ledgerEntry({
        id: 'payout-with-different-execution',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        created_at: '2026-12-20T13:00:00.000Z',
        execution_id: 'payout-execution',
      }),
      ledgerEntry({
        id: 'fee-with-conflicting-execution',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'GASTO_BANCARIO',
        created_at: '2026-12-20T13:00:00.000Z',
        execution_id: 'different-execution',
      }),
    ],
    ownerAccounts
  );

  assert.equal(rows[0].usdtAmount, 0.25);
  assert.equal(rows[1].label, 'Gasto bancario sin envío individual asociado');
  assert.equal(rows[1].usdtAmount, null);
  assert.equal(rows[3].label, 'Gasto bancario sin envío individual asociado');
  assert.equal(summarizeOrderMovementRows(rows).unlinkedFeeCount, 2);
  assert.equal(summarizeOrderMovementRows(rows).feeMissingUsdtCount, 1);
});

test('does not guess which payout a fee belongs to when timestamps are ambiguous', () => {
  const timestamp = '2026-12-20T14:00:00.000Z';
  const rows = buildOrderMovementRows(
    [
      ledgerEntry({
        id: 'payout-1',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        created_at: timestamp,
      }),
      ledgerEntry({
        id: 'payout-2',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'PAGO_VES',
        created_at: timestamp,
      }),
      ledgerEntry({
        id: 'fee',
        account_code: 'VES',
        entry_type: 'EGRESO',
        category: 'GASTO_BANCARIO',
        created_at: timestamp,
      }),
    ],
    ownerAccounts
  );

  assert.deepEqual(
    rows.map((row) => row.label),
    ['Envío #1', 'Envío #2', 'Gasto bancario sin envío individual asociado']
  );
  assert.equal(summarizeOrderMovementRows(rows).unlinkedFeeCount, 1);
});
