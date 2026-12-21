import type { CashLedgerEntry, OwnerAccount } from './accounting.models';

export type OrderMovementKind = 'income' | 'payout' | 'fee' | 'other';

export interface OrderMovementDetailRow {
  id: string;
  kind: OrderMovementKind;
  label: string;
  operationDate: string;
  processedDate: string;
  enteredAt: string;
  category: CashLedgerEntry['category'];
  accountCode: string;
  ownerLabel: string;
  amount: number;
  usdtAmount: number | null;
  notes: string;
}

export interface OrderMovementSummary {
  incomeCount: number;
  payoutCount: number;
  feeCount: number;
  incomeMissingUsdtCount: number;
  payoutMissingUsdtCount: number;
  feeMissingUsdtCount: number;
  unlinkedFeeCount: number;
  incomeUsdt: number;
  payoutUsdt: number;
  feeUsdt: number;
}

function isActiveMovement(entry: CashLedgerEntry): boolean {
  return entry.entry_status !== 'REVERSED' && entry.entry_status !== 'REVERSAL_ENTRY' && !entry.deleted_at;
}

function compareMovementDate(left: CashLedgerEntry, right: CashLedgerEntry): number {
  const movementPriority = (entry: CashLedgerEntry): number => {
    if (entry.entry_type === 'INGRESO') return 0;
    if (entry.category === 'PAGO_VES' || entry.category === 'PAGO_PAIS') return 1;
    if (entry.category === 'GASTO_BANCARIO') return 2;
    return 3;
  };

  return (
    left.operation_date.localeCompare(right.operation_date) ||
    left.created_at.localeCompare(right.created_at) ||
    movementPriority(left) - movementPriority(right) ||
    left.id.localeCompare(right.id)
  );
}

export function buildOrderMovementRows(
  entries: CashLedgerEntry[],
  ownerAccounts: OwnerAccount[]
): OrderMovementDetailRow[] {
  const activeEntries = entries.filter(isActiveMovement).sort(compareMovementDate);
  const payouts = activeEntries.filter(
    (entry) =>
      entry.entry_type === 'EGRESO' &&
      (entry.category === 'PAGO_VES' || entry.category === 'PAGO_PAIS')
  );
  const payoutNumbers = new Map(payouts.map((entry, index) => [entry.id, index + 1]));

  const ownerLabel = (entry: CashLedgerEntry): string => {
    if (!entry.owner_account_id) return 'Sin dueño asignado';
    const owner = ownerAccounts.find((account) => account.id === entry.owner_account_id);
    return owner ? `${owner.owner_name} — ${owner.account_name}` : 'Cuenta de dueño no disponible';
  };

  const toRow = (
    entry: CashLedgerEntry,
    kind: OrderMovementKind,
    label: string
  ): OrderMovementDetailRow => {
    const frozenUsdt = Number(entry.frozen_usdt_amount);
    return {
      id: entry.id,
      kind,
      label,
      operationDate: entry.operation_date,
      processedDate: entry.processed_date ?? entry.operation_date,
      enteredAt: entry.entered_at ?? entry.created_at,
      category: entry.category,
      accountCode: entry.account_code,
      ownerLabel: ownerLabel(entry),
      amount: Number(entry.amount),
      usdtAmount:
        entry.frozen_usdt_amount !== null &&
        entry.frozen_usdt_amount !== undefined &&
        Number.isFinite(frozenUsdt)
          ? frozenUsdt
          : null,
      notes: entry.notes ?? '',
    };
  };

  const rows: OrderMovementDetailRow[] = [];
  for (const entry of activeEntries) {
    if (entry.entry_type === 'INGRESO') {
      rows.push(toRow(entry, 'income', 'Ingreso recibido'));
      continue;
    }

    const payoutNumber = payoutNumbers.get(entry.id);
    if (payoutNumber !== undefined) {
      rows.push(toRow(entry, 'payout', `Envío #${payoutNumber}`));
      continue;
    }

    if (entry.entry_type === 'EGRESO' && entry.category === 'GASTO_BANCARIO') {
      const matchingPayouts = payouts.filter(
        (payout) => {
          if (entry.execution_id && payout.execution_id) {
            return entry.execution_id === payout.execution_id;
          }
          return Boolean(entry.created_at && payout.created_at === entry.created_at);
        }
      );
      const associatedPayout = matchingPayouts.length === 1 ? matchingPayouts[0] : null;
      const linkedNumber = associatedPayout ? payoutNumbers.get(associatedPayout.id) : null;
      const label = linkedNumber
        ? `Gasto bancario del envío #${linkedNumber}`
        : 'Gasto bancario sin envío individual asociado';
      rows.push(toRow(entry, 'fee', label));
      continue;
    }

    rows.push(toRow(entry, 'other', `Movimiento adicional: ${entry.category}`));
  }

  return rows;
}

export function summarizeOrderMovementRows(rows: OrderMovementDetailRow[]): OrderMovementSummary {
  const sumKnownUsdt = (kind: OrderMovementKind): number =>
    rows.reduce(
      (sum, row) => sum + (row.kind === kind && row.usdtAmount !== null ? row.usdtAmount : 0),
      0
    );

  return {
    incomeCount: rows.filter((row) => row.kind === 'income').length,
    payoutCount: rows.filter((row) => row.kind === 'payout').length,
    feeCount: rows.filter((row) => row.kind === 'fee').length,
    incomeMissingUsdtCount: rows.filter(
      (row) => row.kind === 'income' && row.usdtAmount === null
    ).length,
    payoutMissingUsdtCount: rows.filter(
      (row) => row.kind === 'payout' && row.usdtAmount === null
    ).length,
    feeMissingUsdtCount: rows.filter((row) => row.kind === 'fee' && row.usdtAmount === null).length,
    unlinkedFeeCount: rows.filter(
      (row) => row.kind === 'fee' && row.label === 'Gasto bancario sin envío individual asociado'
    ).length,
    incomeUsdt: sumKnownUsdt('income'),
    payoutUsdt: sumKnownUsdt('payout'),
    feeUsdt: sumKnownUsdt('fee'),
  };
}
