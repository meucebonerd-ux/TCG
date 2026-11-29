export function mergeCollectionRecords(previous, records, collectionId, generatedAt = new Date().toISOString()) {
  if (!previous || typeof previous !== 'object' || !Array.isArray(previous.cards)) {
    throw new TypeError('Índice anterior inválido.');
  }
  if (!Array.isArray(records) || records.length === 0) {
    throw new TypeError('A coleção nova precisa conter cartas.');
  }
  const id = String(collectionId);
  const keys = new Set();
  for (const card of records) {
    if (!card || typeof card !== 'object' || String(card.collectionId) !== id) {
      throw new TypeError('Registro de carta inválido ou pertencente a outra coleção.');
    }
    const stableId = String(card.slug || card.file || card.number || '').trim();
    if (!stableId) throw new TypeError('Carta sem identificador estável.');
    const key = `${id}|${stableId}`;
    if (keys.has(key)) throw new Error(`Carta duplicada no lote: ${key}`);
    keys.add(key);
  }

  const preserved = previous.cards.filter(card => String(card?.collectionId) !== id);
  const merged = [...preserved, ...records.map(card => ({ ...card }))];
  return {
    ...previous,
    version: previous.version ?? 1,
    generatedAt,
    cards: merged,
  };
}
