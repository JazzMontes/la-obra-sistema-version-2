// Convierte una lista pegada tal cual (de WhatsApp, por ejemplo) en listas de compra por persona.
//
//   * Erick
//   80 Queso blanco
//   3 kilos de carne para asar
//   3 bolsas de carbón de $60 pesos ahí cerca de la frutería
//
//   * Jazz
//   60 pzas de pan
//
// · Un renglón con *, -, • o que termina en ":" es el nombre de quien compra (también un renglón que es solo un nombre del equipo).
// · Cada renglón es una cosa: cantidad, unidad (kilos, bolsas, galón…), qué es, precio ($60) y un comentario (ahí cerca de…).
// · "80 queso blanco" (número grande, sin unidad, de algo que se compra por peso) se entiende como $80 de queso.

export interface PastedItem {
  raw: string;
  qty: number | null;
  unit: string | null;        // como venía escrita ("kilos")
  name: string;               // "carne para asar"
  unitPrice: number | null;   // "$60 pesos" → 60 (cada uno)
  money: number | null;       // "80 queso blanco" → 80 (pesos de eso)
  comment: string;            // "ahí cerca de la frutería"
}

export interface PastedGroup {
  who: string;                // como venía escrito ("Jazz"); '' si no se puso nombre
  items: PastedItem[];
}

export function norm(s: string): string {
  return String(s ?? '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/\s+/g, ' ').trim();
}

// Unidades escritas de muchas formas → una sola
const UNIT_WORDS: Record<string, string> = {
  kilo: 'kg', kilos: 'kg', kg: 'kg', kgs: 'kg', 'k': 'kg', kilogramo: 'kg', kilogramos: 'kg',
  gramo: 'g', gramos: 'g', gr: 'g', grs: 'g', g: 'g',
  litro: 'l', litros: 'l', lt: 'l', lts: 'l', l: 'l',
  mililitro: 'ml', mililitros: 'ml', ml: 'ml',
  galon: 'galon', galones: 'galon', gal: 'galon',
  bolsa: 'bolsa', bolsas: 'bolsa',
  bote: 'bote', botes: 'bote',
  pza: 'pza', pzas: 'pza', pz: 'pza', pieza: 'pza', piezas: 'pza', pzs: 'pza',
  paquete: 'paquete', paquetes: 'paquete', paq: 'paquete',
  caja: 'caja', cajas: 'caja',
  ramo: 'ramo', ramos: 'ramo', manojo: 'ramo', manojos: 'ramo',
  cartera: 'cartera', carteras: 'cartera', carton: 'cartera', cartones: 'cartera', tapa: 'cartera', tapas: 'cartera',
  docena: 'docena', docenas: 'docena',
  rollo: 'rollo', rollos: 'rollo',
  lata: 'lata', latas: 'lata',
  frasco: 'frasco', frascos: 'frasco',
  sobre: 'sobre', sobres: 'sobre',
  costal: 'costal', costales: 'costal',
  bulto: 'bulto', bultos: 'bulto',
  charola: 'charola', charolas: 'charola',
  garrafa: 'garrafa', garrafas: 'garrafa',
  botella: 'botella', botellas: 'botella',
  barra: 'barra', barras: 'barra',
  cubeta: 'cubeta', cubetas: 'cubeta',
  tira: 'tira', tiras: 'tira',
};

const NUMBER_WORDS: Record<string, number> = {
  medio: 0.5, media: 0.5, un: 1, una: 1, uno: 1, dos: 2, tres: 3, cuatro: 4, cinco: 5, seis: 6, siete: 7, ocho: 8, nueve: 9, diez: 10,
  doce: 12, quince: 15, veinte: 20,
};

/** La unidad escrita, en su forma común (kilos → kg, pzas → pza). null si no es unidad. */
export function canonUnit(word: string | null | undefined): string | null {
  const w = norm(word ?? '').replace(/\.$/, '');
  return UNIT_WORDS[w] ?? null;
}

const COMMENT_START = /\s+(?=(ah[ií]|alla|all[aá]|cerca|en la |en el |del? la tienda|por fa|porfa|de preferencia|que sea|\())/i;

function parseItem(line: string): PastedItem | null {
  let s = line.replace(/^[\s\-–•·*]+/, '').replace(/\s+/g, ' ').trim();
  if (!s) return null;
  const raw = s;
  let qty: number | null = null;
  let unit: string | null = null;
  let unitPrice: number | null = null;
  let comment = '';

  // Cantidad: 3 · 1.5 · 1,5 · 1/2 · 1 1/2 · "medio", "una"…
  let m = s.match(/^(\d+)\s+(\d+)\s*\/\s*(\d+)\b\s*/);
  if (m) {
    qty = Number(m[1]) + Number(m[2]) / Number(m[3]);
    s = s.slice(m[0].length);
  } else if ((m = s.match(/^(\d+)\s*\/\s*(\d+)\b\s*/))) {
    qty = Number(m[1]) / Number(m[2]);
    s = s.slice(m[0].length);
  } else if ((m = s.match(/^(\d+(?:[.,]\d+)?)\s*/))) {
    qty = Number(m[1].replace(',', '.'));
    s = s.slice(m[0].length);
  } else if ((m = s.match(/^([a-záéíóú]+)\s+/i)) && NUMBER_WORDS[norm(m[1])] !== undefined) {
    qty = NUMBER_WORDS[norm(m[1])];
    s = s.slice(m[0].length);
  }

  // Unidad pegada o separada ("3kg", "3 kilos de")
  m = s.match(/^([a-záéíóú.]+)\s*/i);
  if (m && canonUnit(m[1]) && s.slice(m[0].length).trim()) {
    unit = m[1].replace(/\.$/, '');
    s = s.slice(m[0].length);
  }
  s = s.replace(/^de\s+/i, '');

  // Precio: "$60", "$ 60 pesos", "60 pesos" → por cada uno; lo que sigue es comentario
  m = s.match(/\s*(?:de|a|como)?\s*\$\s*(\d+(?:[.,]\d+)?)(?:\s*pesos)?|\s*(?:de|a)?\s*(\d+(?:[.,]\d+)?)\s*pesos/i);
  if (m && m.index !== undefined) {
    unitPrice = Number((m[1] ?? m[2]).replace(',', '.'));
    comment = s.slice(m.index + m[0].length).trim();
    s = s.slice(0, m.index).trim();
  }
  // Comentario sin precio: "… ahí cerca de la frutería", "(la grande)"
  const c = s.search(COMMENT_START);
  if (c > 0) {
    comment = [s.slice(c).trim(), comment].filter(Boolean).join(' ');
    s = s.slice(0, c).trim();
  }
  const name = s.replace(/\s+(de|del|para|y)$/i, '').replace(/[.,;:]+$/, '').trim();
  if (!name) return null;
  comment = comment.replace(/^[,.;:\s-]+/, '').replace(/^(y|que)\s+/i, '').trim();
  return { raw, qty, unit, name, unitPrice, money: null, comment };
}

/** ¿Este renglón es el nombre de quien compra? */
function headerOf(line: string, people: string[]): string | null {
  const t = line.trim();
  let m = t.match(/^[\*\-•#·]+\s*(.+?)\s*:?\s*$/);
  if (m && !/^\d/.test(m[1]) && m[1].split(/\s+/).length <= 3 && !canonUnit(m[1].split(/\s+/)[0])) return m[1];
  m = t.match(/^([^\d:]{2,40}):\s*$/);
  if (m) return m[1].trim();
  if (!/^\d/.test(t) && t.split(/\s+/).length <= 2 && people.some(p => samePerson(p, t))) return t;
  return null;
}

/** "Jazz" ↔ "Jazmín Montes", "Saúl" ↔ "Saul Pérez" */
export function samePerson(fullName: string, written: string): boolean {
  const w = norm(written).replace(/[^a-z ]/g, '');
  if (!w) return false;
  const names = norm(fullName).replace(/[^a-z ]/g, '').split(' ').filter(Boolean);
  if (names.join(' ') === w) return true;
  return names.some(n => {
    if (n === w || n.startsWith(w) || w.startsWith(n)) return true;
    let k = 0;
    while (k < n.length && k < w.length && n[k] === w[k]) k++;
    return k >= 3 && k >= Math.min(n.length, w.length) * 0.6;
  });
}

export function parsePastedList(text: string, people: string[] = []): PastedGroup[] {
  const groups: PastedGroup[] = [];
  let cur: PastedGroup | null = null;
  for (const line of String(text ?? '').split(/\r?\n/)) {
    if (!line.trim()) continue;
    const who = headerOf(line, people);
    if (who !== null) {
      cur = { who, items: [] };
      groups.push(cur);
      continue;
    }
    const it = parseItem(line);
    if (!it) continue;
    if (!cur) {
      cur = { who: '', items: [] };
      groups.push(cur);
    }
    cur.items.push(it);
  }
  return groups.filter(g => g.items.length);
}

// ---------- Encontrar el insumo ----------
const STOP = new Set(['de', 'del', 'la', 'el', 'los', 'las', 'para', 'con', 'y', 'en', 'a', 'al']);

function singular(w: string): string {
  if (w.length > 4 && w.endsWith('es') && !w.endsWith('ces')) return w.slice(0, -2);
  if (w.length > 4 && w.endsWith('ces')) return w.slice(0, -3) + 'z';
  if (w.length > 3 && w.endsWith('s')) return w.slice(0, -1);
  return w;
}

// Formas distintas de escribir lo mismo
const ALIAS: Record<string, string> = { catchup: 'catsup', ketchup: 'catsup', catchu: 'catsup', mayo: 'mayonesa', jitomate: 'tomate', papita: 'papa' };

function tokens(s: string): string[] {
  return norm(s).replace(/[^a-z0-9ñ ]/g, ' ').split(' ').filter(w => w && !STOP.has(w)).map(w => ALIAS[w] ?? w).map(singular);
}

/** El insumo que más se parece (o null si ninguno se parece lo suficiente). */
export function bestInput<T extends { name: string }>(name: string, catalog: T[]): T | null {
  const a = tokens(name);
  if (!a.length) return null;
  const aj = a.join(' ');
  let best: T | null = null;
  let bestScore = 0;
  for (const c of catalog) {
    const b = tokens(c.name);
    if (!b.length) continue;
    const bj = b.join(' ');
    let score: number;
    if (aj === bj) score = 1;
    else {
      const common = a.filter(w => b.some(x => x === w || (w.length >= 4 && x.length >= 4 && (x.startsWith(w) || w.startsWith(x))))).length;
      score = common / Math.max(a.length, b.length);
      // "pan" dentro de "pan para hotdog": que el primer término coincida pesa más
      if (common && a[0] === b[0]) score += 0.25;
      if (bj.includes(aj) || aj.includes(bj)) score = Math.max(score, 0.7);
    }
    if (score > bestScore) {
      bestScore = score;
      best = c;
    }
  }
  return bestScore >= 0.5 ? best : null;
}
