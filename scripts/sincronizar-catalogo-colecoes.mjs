// Mantém logos vetoriais SVG para renderização offline pelo flutter_svg.
import fs from 'node:fs/promises';
import path from 'node:path';
import { GhostClient } from 'ghostfetch';
import * as cheerio from 'cheerio';

const SOURCE = 'https://www.tcgcollector.com/sets/intl';
const INPUT = 'tcgcollector_362_ids.txt';
const DATA_OUT = 'assets/data/catalogo_colecoes.json';
const LOGO_OUT = 'assets/images/logos';
const RUNTIME_LOGOS = process.env.RUNTIME_LOGOS || (process.platform === 'android' ? '/sdcard/meuapp/logos' : null);
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

let client = new GhostClient({ browser: 'Chrome_131', timeout: 90000 });

async function getHtml(url) {
  let attempt = 0;
  while (true) {
    attempt++;
    try {
      const response = await client.fetch(url, {
        headers: {
          Referer: 'https://www.tcgcollector.com/',
          Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
        }
      });
      if (!response.ok) throw new Error('HTTP ' + response.status);
      return await response.text();
    } catch (error) {
      console.error('[HTML] tentativa ' + attempt + ': ' + error.message);
      try { await client.destroy(); } catch {}
      client = new GhostClient({ browser: 'Chrome_131', timeout: 90000 });
      await sleep(Math.min(5000 * attempt, 30000));
    }
  }
}

function parseDate(text) {
  const match = String(text).match(/\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+(\d{1,2}),\s+(\d{4})\b/i);
  if (!match) return null;
  const months = {jan:'01',feb:'02',mar:'03',apr:'04',may:'05',jun:'06',jul:'07',aug:'08',sep:'09',oct:'10',nov:'11',dec:'12'};
  return match[3] + '-' + months[match[1].toLowerCase()] + '-' + match[2].padStart(2, '0');
}

function imageUrl($, node, baseUrl) {
  let current = $(node);
  for (let depth = 0; depth < 8 && current.length; depth++, current = current.parent()) {
    const img = current.find('img').first();
    if (img.length) {
      const raw = img.attr('src') || img.attr('data-src') || img.attr('data-original') || img.attr('srcset')?.split(',')[0]?.trim().split(/\s+/)[0];
      if (raw) {
        try {
          const u = new URL(raw, baseUrl);
          if (u.protocol === 'https:' && /static\.tcgcollector\.com/i.test(u.hostname)) return u.href;
        } catch {}
      }
    }
    const style = current.find('[style*="background"]').first().attr('style') || '';
    const bg = style.match(/url\(['"]?(.*?)['"]?\)/i)?.[1];
    if (bg) {
      try {
        const u = new URL(bg, baseUrl);
        if (/static\.tcgcollector\.com/i.test(u.hostname)) return u.href;
      } catch {}
    }
  }
  return null;
}

function parseListing(html) {
  const $ = cheerio.load(html);
  const found = new Map();
  $('a[href*="/sets/"]').each((_, node) => {
    const href = $(node).attr('href') || '';
    const match = href.match(/\/sets\/(\d+)\/([^/?#]+)/);
    if (!match) return;
    const id = match[1];
    const name = $(node).text().replace(/\s+/g, ' ').trim() || $(node).find('img').attr('alt') || '';
    let current = $(node);
    let releaseDate = null;
    let series = null;
    for (let depth = 0; depth < 8 && current.length; depth++, current = current.parent()) {
      const text = current.text().replace(/\s+/g, ' ').trim();
      releaseDate ||= parseDate(text);
      if (!series) {
        const heading = current.find('h2,h3,h4').first().text().replace(/\s+/g, ' ').trim();
        if (heading && /series/i.test(heading)) series = heading;
      }
      if (releaseDate) break;
    }
    const logo = imageUrl($, node, SOURCE);
    const old = found.get(id);
    found.set(id, {
      id,
      nome: name || old?.nome || match[2].replace(/-/g, ' '),
      slug: match[2],
      pagina: new URL(href, SOURCE).href.split('?')[0],
      releaseDate: releaseDate || old?.releaseDate || null,
      series: series || old?.series || null,
      logoUrl: logo || old?.logoUrl || null
    });
  });
  return found;
}

function imageExtension(url, bytes) {
  const pathname = new URL(url).pathname.toLowerCase();
  const ext = path.extname(pathname);
  if (ext === '.svg') {
    const svg = bytes.subarray(0, Math.min(bytes.length, 4096)).toString('utf8');
    if (!/<svg[\s>]/i.test(svg)) throw new Error('SVG inválido');
    return '.svg';
  }
  if (['.webp','.png','.jpg','.jpeg'].includes(ext)) return ext;
  if (bytes.subarray(0, 4).toString() === 'RIFF') return '.webp';
  if (bytes.subarray(0, 8).toString('hex') === '89504e470d0a1a0a') return '.png';
  if (bytes.subarray(0, 3).toString('hex') === 'ffd8ff') return '.jpg';
  throw new Error('Formato de logo desconhecido');
}
async function downloadLogo(url, destination) {
  let last;
  for (let attempt = 1; attempt <= 5; attempt++) {
    try {
      const response = await fetch(url, {
        headers: { Referer: 'https://www.tcgcollector.com/', 'User-Agent': 'Mozilla/5.0' },
        signal: AbortSignal.timeout(30000)
      });
      if (!response.ok) throw new Error('HTTP ' + response.status);
      const bytes = Buffer.from(await response.arrayBuffer());
      if (bytes.length < 100) throw new Error('arquivo muito pequeno');
      const ext = imageExtension(url, bytes);
      const target = destination.replace(/\.[^.]+$/, '') + ext;
      await fs.writeFile(target, bytes);
      return path.basename(target);
    } catch (error) {
      last = error;
      await sleep(attempt * 1000);
    }
  }
  throw last;
}

async function main() {
  const sourceLines = (await fs.readFile(INPUT, 'utf8')).replace(/^\uFEFF/, '').split(/\r?\n/).filter(Boolean);
  const sourceSets = sourceLines.map(line => {
    const [id, nome, pagina] = line.split('\t');
    return { id: String(id || '').trim(), nome: String(nome || '').trim(), pagina: String(pagina || '').trim() };
  }).filter(x => /^\d+$/.test(x.id) && /^https?:\/\//i.test(x.pagina));
  if (!sourceSets.length) throw new Error('Lista de coleções vazia ou inválida.');

  console.log('Lendo catálogo oficial do TCG Collector...');
  const html = await getHtml(SOURCE);
  const scraped = parseListing(html);
  console.log('Coleções encontradas na página: ' + scraped.size);

  const records = sourceSets.map((set, originalIndex) => {
    const page = scraped.get(set.id);
    return {
      id: set.id, nome: page?.nome || set.nome,
      pagina: page?.pagina || set.pagina,
      slug: page?.slug || set.pagina.split('/').filter(Boolean).at(-1),
      releaseDate: page?.releaseDate || null,
      ano: page?.releaseDate?.slice(0, 4) || null,
      series: page?.series || null,
      logoUrl: page?.logoUrl || null,
      arquivo: null, _originalIndex: originalIndex
    };
  });

  // Coleções ainda não lançadas ficam depois de todas as coleções já lançadas.
  // Entre lançamentos futuros, manter a data mais próxima primeiro; sem data ficam no final.
  const today = new Date().toISOString().slice(0, 10);
  records.sort((a, b) => {
    const aFuture = a.releaseDate && a.releaseDate > today;
    const bFuture = b.releaseDate && b.releaseDate > today;
    const aKnown = Boolean(a.releaseDate);
    const bKnown = Boolean(b.releaseDate);
    if (aKnown && bKnown && !aFuture && !bFuture) {
      return b.releaseDate.localeCompare(a.releaseDate) || a._originalIndex - b._originalIndex;
    }
    if (aKnown && !aFuture && (!bKnown || bFuture)) return -1;
    if (bKnown && !bFuture && (!aKnown || aFuture)) return 1;
    if (aFuture && bFuture) {
      return a.releaseDate.localeCompare(b.releaseDate) || a._originalIndex - b._originalIndex;
    }
    if (aFuture && !bKnown) return -1;
    if (bFuture && !aKnown) return 1;
    if (aKnown && !bKnown) return -1;
    if (bKnown && !aKnown) return 1;
    return a._originalIndex - b._originalIndex;
  });

  await fs.mkdir(LOGO_OUT, { recursive: true });
  if (RUNTIME_LOGOS) await fs.mkdir(RUNTIME_LOGOS, { recursive: true });
  let downloaded = 0, missing = 0, errors = 0;

  for (const item of records) {
    if (!item.logoUrl) { missing++; continue; }
    const ext = path.extname(new URL(item.logoUrl).pathname) || '.webp';
    const filename = item.id + ext;
    const assetPath = path.join(LOGO_OUT, filename);
    try {
      let exists = false;
      try { const stat = await fs.stat(assetPath); exists = stat.size > 100; } catch {}
      if (!exists) {
        item.arquivo = await downloadLogo(item.logoUrl, assetPath);
        downloaded++;
      } else {
        item.arquivo = filename;
      }
      if (RUNTIME_LOGOS) {
        try { await fs.copyFile(path.join(LOGO_OUT, item.arquivo), path.join(RUNTIME_LOGOS, item.arquivo)); } catch {}
      }
    } catch (error) {
      errors++;
      console.error('[LOGO ' + item.id + '] ' + error.message);
      item.arquivo = null;
    }
  }

  const clean = records.map(({_originalIndex, ...item}, index) => ({...item, ordem: index + 1}));
  const json = JSON.stringify(clean, null, 2) + '\n';
  await fs.writeFile(DATA_OUT, json);
  if (RUNTIME_LOGOS) await fs.writeFile(path.join(RUNTIME_LOGOS, 'catalogo.json'), json);

  const dated = clean.filter(x => x.releaseDate).length;
  const withLogo = clean.filter(x => x.arquivo).length;
  const report = {
    total: clean.length, comDataDeLancamento: dated, semData: clean.length - dated,
    comLogo: withLogo, semLogo: clean.length - withLogo,
    logosBaixadosNestaExecucao: downloaded, logosSemFonte: missing, falhasDownload: errors,
    primeiro: clean[0], ultimo: clean.at(-1), saidaCatalogo: DATA_OUT,
    saidaRuntime: RUNTIME_LOGOS ? path.join(RUNTIME_LOGOS, 'catalogo.json') : null
  };
  await fs.writeFile('assets/data/relatorio_catalogo_colecoes.json', JSON.stringify(report, null, 2) + '\n');
  console.log(JSON.stringify(report, null, 2));
}

main().catch(error => {
  console.error('[ERRO]', error);
  process.exitCode = 1;
}).finally(async () => {
  try { await client.destroy(); } catch {}
});
