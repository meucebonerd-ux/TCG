#!/usr/bin/env node
/**
 * Enriquece cartas.json das coleções japonesas com classificação local.
 * Não baixa imagens. Não altera colecao.json. Não é executado pelo aplicativo.
 *
 * Execução no Termux, dentro de ~/ghostfetch-investigacao:
 * node ~/TCG-reindexacao/scripts/tcgcollector-jp-metadata.mjs
 * node ~/TCG-reindexacao/scripts/tcgcollector-jp-metadata.mjs --collection=111254
 */
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const require = createRequire(path.join(process.cwd(), "package.json"));
const { GhostClient } = await import(pathToFileURL(require.resolve("ghostfetch")).href);
const cheerio = require("cheerio");

const ROOT = process.env.JP_ROOT || "/storage/emulated/0/meuapp/tcg jp";
const BASE = "https://www.tcgcollector.com";
const WAIT_MS = Number(process.env.JP_WAIT_MS ?? 100);
const RETRY_MS = Number(process.env.JP_RETRY_MS || 3000);
const REQUEST_TIMEOUT = Number(process.env.JP_TIMEOUT || 90000);
const CONCURRENCY = Math.max(1, Math.min(6, Number(process.env.JP_CONCURRENCY || 6)));
const dryRun = process.argv.includes("--dry-run");
const collectionArg = process.argv.find(v => v.startsWith("--collection="))?.split("=")[1] || null;
const limitArg = process.argv.find(v => v.startsWith("--limit="))?.split("=")[1];
const limit = limitArg ? Math.max(1, Number(limitArg)) : Infinity;
const pendingReportArg = process.argv.find(v => v.startsWith("--pending-report="))?.slice("--pending-report=".length) || null;
let pendingKeys = null;

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const normalize = value => String(value ?? "")
  .normalize("NFD").replace(/[\u0300-\u036f]/g, "")
  .toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();

const TYPES = [
  ["Grass", ["grass", "plant", "grama"]],
  ["Fire", ["fire", "flame", "fogo"]],
  ["Water", ["water", "aqua", "agua"]],
  ["Lightning", ["lightning", "electric", "electricity", "raio", "eletrico"]],
  ["Psychic", ["psychic", "psy", "psiquico"]],
  ["Fighting", ["fighting", "martial", "lutador"]],
  ["Darkness", ["darkness", "dark", "sombrio"]],
  ["Metal", ["metal", "steel", "aco", "metalico"]],
  ["Fairy", ["fairy", "fada"]],
  ["Dragon", ["dragon", "dragao"]],
  ["Colorless", ["colorless", "normal", "incolor"]]
];

function canonicalTypes($, text) {
  const found = [];
  const candidates = [];
  $("[alt], [title], [aria-label], [data-type], [class*='type'], img").each((_, el) => {
    const node = $(el);
    candidates.push([
      node.attr("alt"), node.attr("title"), node.attr("aria-label"),
      node.attr("data-type"), node.attr("class"), node.attr("src")
    ].filter(Boolean).join(" "));
  });
  const typeLabels = text.matchAll(/\b(?:pokemon\s+)?type\s*[:\-]?\s*(grass|fire|water|lightning|electric|psychic|fighting|darkness|dark|metal|fairy|dragon|colorless)\b/gi);
  for (const match of typeLabels) candidates.push(match[1]);
  for (const [canonical, aliases] of TYPES) {
    if (candidates.some(value => {
      const n = normalize(value);
      return aliases.some(alias => {
        const a = normalize(alias);
        return a && (n === a || n.split(" ").includes(a) || n.includes(a + " type"));
      });
    })) found.push(canonical);
  }
  return found;
}

function extractMetadata(html, card, collection) {
  const $ = cheerio.load(html);
  // Extrai somente os elementos da área de metadados da carta.
  const metadata = $("#card-info-header-metadata");
  const body = metadata.text().replace(/\s+/g, " ").trim();
  const title = $("h1").first().text().trim()
    || $('meta[property="og:title"]').attr("content")
    || $("title").text().trim()
    || card.name
    || "";

  const categoryLabels = $("#card-type-containers .card-type-container")
    .map((_, el) => $(el).text().trim()).get();
  const stageText = $("#card-evolution-status").text().replace(/\s+/g, " ").trim();
  const stageMatch = stageText.match(/\b(Basic|Stage\s*1|Stage\s*2|Level[- ]?Up|Restored|BREAK|LEGEND|VMAX|VSTAR|V-UNION)\b/i);
  const stage = stageMatch ? stageMatch[1].replace(/\s+/g, " ") : null;

  // O ícone principal fica no próprio link #card-energy-types;
  // os descendentes incluem apenas elementos internos desse ícone.
  const typeCandidates = $("#card-energy-types, #card-energy-types [title], #card-energy-types [alt], #card-energy-types img")
    .map((_, el) => [$(el).attr("title"), $(el).attr("alt")].filter(Boolean).join(" "))
    .get();
  const types = [];
  for (const [canonical, aliases] of TYPES) {
    if (typeCandidates.some(value => {
      const tokens = normalize(value).split(" ");
      return aliases.some(alias => tokens.includes(normalize(alias)));
    })) {
      types.push(canonical);
    }
  }

  // Os rótulos do site são categorias diretas. "Pokémon Tool" é
  // uma subcategoria de Trainer, nunca uma carta Pokémon.
  const normalizedCategories = categoryLabels.map(normalize);
  let supertype = null;
  let trainerSubtype = null;

  if (normalizedCategories.includes("pokemon tool")) {
    supertype = "Trainer";
    trainerSubtype = "Pokemon Tool";
  } else if (normalizedCategories.includes("pokemon")) {
    supertype = "Pokemon";
  } else if (normalizedCategories.some(label =>
    ["trainer", "item", "supporter", "stadium"].includes(label)
  )) {
    supertype = "Trainer";
    if (normalizedCategories.includes("item")) trainerSubtype = "Item";
    else if (normalizedCategories.includes("supporter")) trainerSubtype = "Supporter";
    else if (normalizedCategories.includes("stadium")) trainerSubtype = "Stadium";
  } else if (normalizedCategories.includes("energy")) {
    supertype = "Energy";
  }

  const fullText = $("body").text().replace(/\s+/g, " ").trim();
  const evolvesMatch = fullText.match(/Evolves\s+from\s+([A-Za-z0-9'’ .-]+?)(?=\s+(?:HP|Pok[eé]mon|Stage|Type|Weakness|Resistance|Retreat|Expansion|Card number|Illustrator)\b|$)/i);
  const evolvesFrom = evolvesMatch ? evolvesMatch[1].trim().replace(/[.,;]+$/, "") : null;

  // Subtipo vem do rótulo estruturado da página, não de palavras soltas no texto.

  let energyCategory = null;
  let energyType = null;
  if (supertype === "Energy") {
    if (/special energy/i.test(fullText)) energyCategory = "Special";
    else if (/basic energy/i.test(fullText)) energyCategory = "Basic";
    energyType = types[0] || null;
  }

  const numberMatch = body.match(/\b(\d{1,4})\s*\/\s*(\d{1,4})\b/);
  const cardName = title.split("|")[0].replace(/\s*-\s*TCG Collector.*$/i, "").trim();
  const result = {
    ...card,
    name: card.name || cardName,
    number: card.number || (numberMatch ? numberMatch[1] + "/" + numberMatch[2] : null),
    supertype: supertype || card.supertype || null,
    types: types.length ? types : (Array.isArray(card.types) ? card.types : []),
    stage: stage || card.stage || null,
    evolvesFrom: evolvesFrom || card.evolvesFrom || null,
    trainerSubtype: trainerSubtype || card.trainerSubtype || null,
    energyCategory: energyCategory || card.energyCategory || null,
    energyType: energyType || card.energyType || null,
    metadataSource: "TCG Collector card page",
    metadataUpdatedAt: new Date().toISOString()
  };

  // Não inventa categoria nem subtipo quando a página não oferece evidência.
  if (!result.supertype) delete result.supertype;
  if (!result.stage) delete result.stage;
  if (!result.evolvesFrom) delete result.evolvesFrom;
  if (!result.trainerSubtype) delete result.trainerSubtype;
  if (!result.energyCategory) delete result.energyCategory;
  if (!result.energyType) delete result.energyType;

  result.needsReview =
    !result.supertype ||
    (result.supertype === "Pokemon" && (!result.types.length || !result.stage)) ||
    (result.supertype === "Trainer" && !result.trainerSubtype) ||
    (result.supertype === "Energy" && !result.energyCategory);

  result.collectionId = String(collection.id);
  result.collectionName = collection.name;
  result.language = "Japanese";
  return result;
}

function atomicSave(file, payload) {
  const temp = file + ".tmp";
  fs.writeFileSync(temp, JSON.stringify(payload, null, 2));
  fs.renameSync(temp, file);
}

function createClient() {
  return new GhostClient({ browser: "Chrome_131", timeout: REQUEST_TIMEOUT });
}

async function resetClient(worker) {
  try { await worker.client.destroy(); } catch {}
  worker.client = createClient();
}

async function getHtml(url, worker) {
  let attempt = 0;
  while (true) {
    attempt++;
    try {
      const response = await worker.client.fetch(url, { headers: { Referer: BASE + "/" } });
      if (!response.ok) throw new Error("HTTP " + response.status);
      return await response.text();
    } catch (error) {
      console.log("  Tentativa " + attempt + " falhou: " + error.message);
      console.log("  Reiniciando GhostFetch; sem limite de tentativas.");
      await resetClient(worker);
      await sleep(RETRY_MS);
    }
  }
}

function getCardUrl(card) {
  const value = card.url || card.cardUrl || card.pageUrl || "";
  if (!value) return "";
  try {
    const url = new URL(value, BASE);
    return url.hostname.endsWith("tcgcollector.com") ? url.href : "";
  } catch { return ""; }
}

async function processCollection(folder) {
  const manifest = path.join(folder, "colecao.json");
  const cardsFile = path.join(folder, "cartas.json");
  if (!fs.existsSync(manifest) || !fs.existsSync(cardsFile)) return null;

  const collection = JSON.parse(fs.readFileSync(manifest, "utf8"));
  const payload = JSON.parse(fs.readFileSync(cardsFile, "utf8"));
  if (!Array.isArray(payload.cards)) throw new Error("cartas.json não contém cards[]");
  const language = normalize(collection.language);
  if (language !== "japanese" && language !== "jp") return null;
  if (collectionArg && String(collection.id) !== collectionArg) return null;

  console.log("\n" + collection.name + " | ID " + collection.id);
  let processed = 0;
  let classifiedThisRun = 0;
  let reviewed = 0;
  const cards = payload.cards;

  let cursor = 0;
  let claimed = 0;
  let saveQueue = Promise.resolve();

  async function workerLoop(workerNumber) {
    const worker = { client: createClient() };
    try {
      while (true) {
        const i = cursor++;
        if (i >= cards.length) return;
        const card = cards[i];
        if (!card || typeof card !== "object") continue;
        const cardId = String(card.id ?? card.cardId ?? "");
        const pendingKey = String(collection.id) + ":" + cardId;
        if (pendingKeys && !pendingKeys.has(pendingKey)) continue;
        const url = getCardUrl(card);
        if (!url) {
          if (!card.needsReview) card.needsReview = true;
          reviewed++;
          continue;
        }

        if (card.metadataSource && card.supertype &&
            card.needsReview === false && !process.argv.includes("--force") && !pendingKeys) {
          continue;
        }
        if (claimed >= limit) return;
        claimed++;

        console.log("[worker " + workerNumber + "] [" + (i + 1) + "/" + cards.length + "] " + (card.name || url));
        const html = await getHtml(url, worker);
        const enriched = extractMetadata(html, card, collection);
        if (enriched.needsReview) reviewed++;
        else classifiedThisRun++;
        cards[i] = enriched;
        processed++;
        console.log("  -> " + (enriched.supertype || "sem categoria") + " | tipos: " + (enriched.types.join(", ") || "nenhum") + " | estágio: " + (enriched.stage || "não identificado") + " | " + (enriched.needsReview ? "PENDENTE" : "CLASSIFICADA"));

        if (!dryRun) {
          payload.cards = cards;
          payload.metadataUpdatedAt = new Date().toISOString();
          // Serializa gravações: workers nunca sobrescrevem alterações uns dos outros.
          saveQueue = saveQueue.then(() => atomicSave(cardsFile, payload));
          await saveQueue;
        }
        await sleep(WAIT_MS);
      }
    } finally {
      try { await worker.client.destroy(); } catch {}
    }
  }

  const workerCount = Math.min(CONCURRENCY, Math.max(1, cards.length));
  console.log("Concorrência: " + workerCount + " cartas simultâneas.");
  await Promise.all(Array.from({ length: workerCount }, (_, i) => workerLoop(i + 1)));

  const classified = cards.filter(card => card && card.supertype).length;
  const report = {
    collectionId: String(collection.id),
    collection: collection.name,
    totalCards: cards.length,
    processedThisRun: processed,
    classified,
    classifiedThisRun,
    pendingReview: cards.filter(card => !card || card.needsReview !== false).length,
    dryRun
  };
  console.log(JSON.stringify(report, null, 2));
  return report;
}

async function main() {
  if (!fs.existsSync(ROOT)) throw new Error("Biblioteca japonesa não encontrada: " + ROOT);
  if (pendingReportArg) {
    if (!fs.existsSync(pendingReportArg)) throw new Error("Relatório de pendências não encontrado: " + pendingReportArg);
    const pendingReport = JSON.parse(fs.readFileSync(pendingReportArg, "utf8"));
    if (!Array.isArray(pendingReport.pendingCards)) throw new Error("Relatório inválido: pendingCards[] ausente");
    pendingKeys = new Set(pendingReport.pendingCards.map(card => String(card.collectionId) + ":" + String(card.cardId)));
    console.log("MODO SOMENTE PENDÊNCIAS: " + pendingKeys.size + " chaves do relatório.");
  } else {
    console.log("MODO NORMAL: sem filtro de pendências.");
  }
  const folders = fs.readdirSync(ROOT, { withFileTypes: true })
    .filter(entry => entry.isDirectory())
    .map(entry => path.join(ROOT, entry.name));
  let totalProcessed = 0;
  let totalPending = 0;

  try {
    for (const folder of folders) {
      try {
        const report = await processCollection(folder);
        if (report) {
          totalProcessed += report.processedThisRun;
          totalPending += report.pendingReview;
        }
      } catch (error) {
        console.error("ERRO em " + folder + ": " + error.message);
      }
    }
  } finally {
    // Cada worker encerra seu próprio GhostClient ao terminar.
  }

  console.log("\nINDEXAÇÃO JP FINALIZADA");
  console.log("Cartas consultadas nesta execução: " + totalProcessed);
  if (pendingKeys) console.log("Filtro aplicado: somente IDs presentes no relatório de pendências.");
  console.log("Cartas pendentes de revisão: " + totalPending);
  console.log("Imagens não foram baixadas nem alteradas.");
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  main().catch(error => {
    console.error("ERRO FATAL:", error);
    process.exitCode = 1;
  });
}
