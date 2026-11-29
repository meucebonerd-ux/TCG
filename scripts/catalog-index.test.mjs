import test from 'node:test';
import assert from 'node:assert/strict';
import { mergeCollectionRecords } from './catalog-index.mjs';

const card = (collectionId, slug, name = slug) => ({
  collectionId, slug, file: slug, name, number: '1/1',
});

test('preserva outras coleções e metadados do índice', () => {
  const previous = {
    version: 7,
    generatedAt: 'old-date',
    collectionMetadata: [{ id: 'x' }],
    cards: [card('old', 'old-card'), card('set-a', 'old-a')],
  };
  const result = mergeCollectionRecords(previous, [card('set-a', 'new-a')], 'set-a', 'new-date');
  assert.equal(result.version, 7);
  assert.deepEqual(result.collectionMetadata, [{ id: 'x' }]);
  assert.equal(result.generatedAt, 'new-date');
  assert.deepEqual(result.cards.map(item => item.slug), ['old-card', 'new-a']);
});

test('repetir a atualização não duplica cartas', () => {
  const first = mergeCollectionRecords({ version: 1, cards: [] }, [
    card('set-a', 'one'), card('set-a', 'two'),
  ], 'set-a', 'date-1');
  const second = mergeCollectionRecords(first, [
    card('set-a', 'one'), card('set-a', 'two'),
  ], 'set-a', 'date-2');
  assert.equal(second.cards.length, 2);
  assert.deepEqual(second.cards.map(item => item.slug), ['one', 'two']);
});

test('rejeita cartas duplicadas no mesmo lote', () => {
  assert.throws(() => mergeCollectionRecords({ cards: [] }, [
    card('set-a', 'same'), card('set-a', 'same'),
  ], 'set-a'), /Carta duplicada/);
});

test('rejeita lote vazio e coleção incompatível', () => {
  assert.throws(() => mergeCollectionRecords({ cards: [] }, [], 'set-a'), /precisa conter cartas/);
  assert.throws(() => mergeCollectionRecords({ cards: [] }, [card('other', 'x')], 'set-a'), /ou pertencente/);
});
