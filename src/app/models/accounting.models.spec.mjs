import assert from 'node:assert/strict';
import test from 'node:test';
import { getEditableCashCategories } from './accounting.models.ts';

test('allows correcting a Bs outflow between salary, requested payment and loan categories', () => {
  const categories = getEditableCashCategories('PAGO_SUELDO_BS');

  assert.ok(categories.includes('PAGO_SOLICITADO'));
  assert.ok(categories.includes('PRESTAMO'));
  assert.equal(categories.includes('AJUSTE'), false);
});

test('keeps normal expense categories separate from Bs outflow categories', () => {
  const categories = getEditableCashCategories('GASTO_BANCARIO');

  assert.ok(categories.includes('AJUSTE'));
  assert.equal(categories.includes('RECARGA_SALDO'), false);
  assert.equal(categories.includes('PAGO_SUELDO_BS'), false);
});
