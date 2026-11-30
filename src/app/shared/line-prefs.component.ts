// Preferencias y salsa de una línea del pedido (punto de venta y "Editar pedido").
//
// · Preferencias: solo se escriben (sin opciones). Cada una dice para cuántas piezas es ("1 sin cebolla").
//   Al tocar una preferencia se quita (queda tachada) y al tocarla otra vez se vuelve a poner.
// · Salsa: solo en los productos que la llevan (Macizas, Hotdog 3/4, Inge, Boneless…).
//   Cada pieza lleva hasta 3: BBQ, Búfalo, Mango habanero o Sin salsa. Tocar una salsa la pone o la quita.
//   Con varias piezas, cada una tiene su renglón y "Igual en todas" copia la de la primera.
//
// <app-line-prefs [line]="l"></app-line-prefs>   (l: { quantity, notes, saucePieces?, usesSauce? })
import { ChangeDetectionStrategy, Component, Input } from '@angular/core';
import { autoRefresh } from '../services/render';

export type SauceKey = 'bbq' | 'bufalo' | 'mango' | 'sin';
export interface PrefNote { quantity: number; note: string; off?: boolean; }
/** Como se guarda en el servidor: piezas con la misma combinación de salsas. */
export interface SauceGroup { sauces: SauceKey[]; quantity: number; }
/** saucePieces[i] = salsas de la pieza i (máximo 3). */
export interface PrefLine { quantity: number; notes: PrefNote[]; saucePieces?: SauceKey[][]; usesSauce?: boolean; }

export const MAX_SAUCES = 3;

export const SAUCES: { key: SauceKey; name: string; short: string }[] = [
  { key: 'bbq', name: 'BBQ', short: 'BBQ' },
  { key: 'bufalo', name: 'Búfalo', short: 'BUFF' },
  { key: 'mango', name: 'Mango habanero', short: 'MH' },
  { key: 'sin', name: 'Sin salsa', short: 'Sin' },
];
const KEYS = SAUCES.map(s => s.key);

export function sauceName(k: string): string {
  return SAUCES.find(s => s.key === k)?.name ?? k;
}

function sum(list: { quantity: number }[] | undefined): number {
  return (list ?? []).reduce((t, x) => t + (Number(x.quantity) || 0), 0);
}

function sortKeys(list: SauceKey[]): SauceKey[] {
  return [...new Set(list)].filter(k => KEYS.includes(k)).sort((a, b) => KEYS.indexOf(a) - KEYS.indexOf(b)).slice(0, MAX_SAUCES);
}

/** De lo que manda el servidor (también el formato anterior {sauce, quantity}) a una lista por pieza. */
export function piecesFromServer(list: any[] | null | undefined, quantity: number): SauceKey[][] {
  const out: SauceKey[][] = [];
  for (const g of list ?? []) {
    const keys = sortKeys(Array.isArray(g?.sauces) ? g.sauces : g?.sauce ? [g.sauce] : []);
    for (let i = 0; i < Number(g?.quantity) && out.length < quantity; i++) if (keys.length) out.push([...keys]);
  }
  return out;
}

/** Agrupa las piezas iguales: [{ sauces: ['bbq','bufalo'], quantity: 1 }, …] */
export function groupPieces(pieces: SauceKey[][] | undefined, quantity = Infinity): SauceGroup[] {
  const map = new Map<string, SauceGroup>();
  (pieces ?? []).slice(0, quantity).forEach(p => {
    const keys = sortKeys(p ?? []);
    if (!keys.length) return;
    const id = keys.join('+');
    const g = map.get(id);
    if (g) g.quantity++;
    else map.set(id, { sauces: keys, quantity: 1 });
  });
  return [...map.values()];
}

/** "1 BBQ + Búfalo · 2 Sin salsa" (acepta también el formato anterior). */
export function saucesText(list: any[] | null | undefined): string {
  return (list ?? []).map((g: any) => {
    const keys: string[] = Array.isArray(g?.sauces) ? g.sauces : g?.sauce ? [g.sauce] : [];
    return `${g.quantity} ${keys.map(sauceName).join(' + ')}`;
  }).join(' · ');
}

/** Preferencias que sí se guardan (las tachadas no). */
export function activeNotes(l: PrefLine): { quantity: number; note: string }[] {
  return (l.notes ?? []).filter(n => !n.off).map(n => ({ quantity: n.quantity, note: n.note }));
}

/** Salsas que se guardan (solo si el producto lleva salsa). */
export function lineSauces(l: PrefLine): SauceGroup[] {
  return l.usesSauce ? groupPieces(l.saucePieces, l.quantity) : [];
}

/** Piezas a las que les falta elegir salsa. */
export function missingSauce(l: PrefLine): number {
  if (!l.usesSauce) return 0;
  let n = 0;
  for (let i = 0; i < l.quantity; i++) if (!(l.saucePieces?.[i]?.length)) n++;
  return n;
}

/** Si bajan las piezas, se quitan preferencias y salsas desde la última (igual que el servidor). */
export function trimLine(l: PrefLine) {
  let extra = sum((l.notes ?? []).filter(x => !x.off)) - l.quantity;
  l.notes = l.notes ?? [];
  for (let i = l.notes.length - 1; i >= 0 && extra > 0; i--) {
    if (l.notes[i].off) continue;
    const take = Math.min(extra, l.notes[i].quantity);
    l.notes[i].quantity -= take;
    extra -= take;
  }
  for (const x of l.notes) if (x.off) x.quantity = Math.min(x.quantity, l.quantity);
  l.notes = l.notes.filter(n => n.quantity > 0);
  if (l.saucePieces && l.saucePieces.length > l.quantity) l.saucePieces = l.saucePieces.slice(0, l.quantity);
}

@Component({
  changeDetection: ChangeDetectionStrategy.Default,
  selector: 'app-line-prefs',
  template: `
    <!-- Salsa: hasta 3 por pieza -->
    <div class="sauces" *ngIf="line.usesSauce">
      <div class="sauce-head">
        <span class="small strong">Salsa</span>
        <span class="small muted">hasta {{ max }} por pieza</span>
        <span class="small missing" *ngIf="missing">Falta elegir{{ line.quantity > 1 ? ' en ' + missing : '' }}</span>
        <span class="grow"></span>
        <button type="button" class="link small" *ngIf="canCopy" (click)="copyFirst()">Igual en todas</button>
      </div>
      <div class="piece" *ngFor="let i of rows" [class.empty]="!piece(i).length">
        <span class="piece-label small" *ngIf="line.quantity > 1">{{ i + 1 }}</span>
        <div class="sauce-row">
          <button type="button" class="sauce" *ngFor="let s of sauces" [class.on]="has(i, s.key)" [class.none]="s.key === 'sin'"
                  (click)="toggle(i, s.key)" [attr.aria-pressed]="has(i, s.key)"
                  [attr.aria-label]="(has(i, s.key) ? 'Quitar ' : 'Poner ') + s.name + (line.quantity > 1 ? ' en la pieza ' + (i + 1) : '')"
                  [title]="s.name">{{ line.quantity > 1 ? s.short : s.name }}</button>
        </div>
      </div>
      <div class="small hint" *ngIf="hint">{{ hint }}</div>
    </div>

    <!-- Preferencias escritas: tocar = quitar / volver a poner -->
    <div class="prefs" *ngIf="line.notes.length">
      <button type="button" class="pref" *ngFor="let n of line.notes; let i = index" [class.off]="n.off" (click)="toggleNote(i)"
              [attr.aria-pressed]="!n.off" [attr.aria-label]="(n.off ? 'Volver a poner ' : 'Quitar ') + n.note"
              [title]="n.off ? 'Toca para volver a ponerla' : 'Toca para quitarla'">
        <strong class="num">{{ n.quantity }}</strong> {{ n.note }}
      </button>
    </div>

    <button type="button" class="link small pref-add" *ngIf="!editing && freeForNote > 0" (click)="openEditor()">
      <app-icon name="note"></app-icon>{{ activeCount ? 'Otra preferencia' : 'Agregar preferencia' }}
    </button>
    <div class="pref-editor" *ngIf="editing">
      <input class="input" [(ngModel)]="text" placeholder="Escribe la preferencia, ej. sin cebolla" maxlength="120"
             (keyup.enter)="save()" [attr.aria-label]="'Preferencia para ' + (name || 'el producto')" />
      <div class="pref-actions">
        <div class="pref-qty" *ngIf="freeForNote > 1">
          <span class="small muted">¿Para cuántas?</span>
          <div class="stepper">
            <button type="button" (click)="step(-1)" aria-label="Menos"><app-icon name="minus"></app-icon></button>
            <span class="num">{{ qty }}</span>
            <button type="button" (click)="step(1)" aria-label="Más"><app-icon name="plus"></app-icon></button>
          </div>
          <span class="small muted">de {{ freeForNote }}</span>
        </div>
        <span class="grow"></span>
        <button class="btn btn-sm btn-ghost" type="button" (click)="editing = false">Cancelar</button>
        <button class="btn btn-sm btn-primary" type="button" (click)="save()" [disabled]="!text.trim()">Agregar</button>
      </div>
    </div>
  `,
  styles: [`
    :host { display: block; }
    .sauces { padding: 0 0 8px; }
    .sauce-head { display: flex; align-items: center; gap: 8px; margin-bottom: 6px; flex-wrap: wrap; }
    .grow { flex: 1; }
    .missing { color: var(--danger); font-weight: 650; }
    .piece { display: flex; align-items: center; gap: 8px; padding: 3px 0; }
    .piece-label { width: 22px; height: 22px; flex: none; border-radius: 99px; background: var(--surface-3); color: var(--text-2); font-weight: 700; display: grid; place-items: center; }
    .piece.empty .piece-label { background: var(--danger-soft); color: var(--danger); }
    .sauce-row { display: flex; flex-wrap: wrap; gap: 6px; }
    .sauce { height: 32px; padding: 0 12px; border-radius: 999px; border: 1px solid var(--border-strong); background: var(--surface); color: inherit;
             font: inherit; font-size: 13px; font-weight: 650; cursor: pointer; }
    .sauce.on { background: var(--ink); border-color: var(--ink); color: #fff; }
    .sauce.none.on { background: var(--text-2); border-color: var(--text-2); }
    .hint { color: var(--danger); margin-top: 4px; }
    .prefs { display: flex; flex-wrap: wrap; gap: 6px; padding: 0 0 6px; }
    .pref { display: inline-flex; align-items: center; gap: 4px; min-height: 28px; padding: 3px 11px; border-radius: 999px; border: 1px solid transparent;
            background: var(--warning-soft); color: #7a4900; font: inherit; font-size: 12.5px; font-weight: 600; cursor: pointer; }
    .pref.off { background: transparent; border: 1px dashed var(--border-strong); color: var(--faint); text-decoration: line-through; }
    .pref-add { display: inline-flex; align-items: center; gap: 5px; margin: 0 0 8px; }
    .pref-add app-icon { width: 14px; height: 14px; }
    .pref-editor { display: flex; flex-direction: column; gap: 8px; margin: 0 0 10px; padding: 10px; border-radius: 12px; background: var(--surface-3); }
    .pref-actions { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .pref-qty { display: flex; align-items: center; gap: 6px; }
    .pref-qty .stepper button { width: 28px; height: 28px; }
  `],
  standalone: false,
})
export class LinePrefsComponent {
  private readonly refresher = autoRefresh();

  @Input() line!: PrefLine;
  @Input() name = '';

  readonly sauces = SAUCES;
  readonly max = MAX_SAUCES;
  editing = false;
  text = '';
  qty = 1;
  hint = '';
  private hintTimer: any = null;
  private rowsCache: number[] = [];

  // ---------- Salsa ----------

  // [0, 1, …, cantidad − 1] (misma lista mientras no cambie la cantidad)
  get rows(): number[] {
    if (this.rowsCache.length !== this.line.quantity) this.rowsCache = Array.from({ length: this.line.quantity }, (_, i) => i);
    return this.rowsCache;
  }

  piece(i: number): SauceKey[] {
    return this.line.saucePieces?.[i] ?? [];
  }

  has(i: number, k: SauceKey): boolean {
    return this.piece(i).includes(k);
  }

  get missing(): number {
    return missingSauce(this.line);
  }

  // "Igual en todas": la primera pieza ya tiene salsa y alguna otra es distinta
  get canCopy(): boolean {
    if (this.line.quantity < 2 || !this.piece(0).length) return false;
    const first = this.piece(0).join('+');
    return this.rows.some(i => this.piece(i).join('+') !== first);
  }

  private setPiece(i: number, keys: SauceKey[]) {
    const list = [...(this.line.saucePieces ?? [])];
    while (list.length < this.line.quantity) list.push([]);
    list[i] = sortKeys(keys);
    this.line.saucePieces = list.slice(0, this.line.quantity);
  }

  // Tocar: si ya está, se quita; si no, se pone (máximo 3 por pieza)
  toggle(i: number, k: SauceKey) {
    const cur = this.piece(i);
    if (cur.includes(k)) return this.setPiece(i, cur.filter(x => x !== k));
    if (cur.length >= MAX_SAUCES) {
      this.hint = `Máximo ${MAX_SAUCES} salsas por pieza: quita una para poner otra.`;
      clearTimeout(this.hintTimer);
      this.hintTimer = setTimeout(() => { this.hint = ''; this.refresher.schedule(); }, 2500);
      return;
    }
    this.setPiece(i, [...cur, k]);
  }

  copyFirst() {
    const first = this.piece(0);
    this.line.saucePieces = this.rows.map(() => [...first]);
  }

  // ---------- Preferencias ----------

  get activeCount(): number {
    return this.line.notes.filter(n => !n.off).length;
  }

  // Piezas que aún no tienen preferencia
  get freeForNote(): number {
    return Math.max(0, this.line.quantity - sum(this.line.notes.filter(n => !n.off)));
  }

  toggleNote(i: number) {
    const n = this.line.notes[i];
    if (!n) return;
    if (!n.off) {
      n.off = true;
      return;
    }
    // Al volver a ponerla, solo para las piezas que siguen libres
    const free = this.freeForNote;
    if (free <= 0) return;
    n.quantity = Math.min(n.quantity, free);
    n.off = false;
  }

  openEditor() {
    this.editing = true;
    this.text = '';
    this.qty = 1;
  }

  step(d: number) {
    this.qty = Math.max(1, Math.min(this.freeForNote, this.qty + d));
  }

  save() {
    const text = this.text.trim().replace(/\s+/g, ' ').slice(0, 120);
    const free = this.freeForNote;
    if (!text || free <= 0) return;
    const qty = Math.max(1, Math.min(this.qty, free));
    const same = this.line.notes.find(n => n.note.toLowerCase() === text.toLowerCase());
    if (same && !same.off) same.quantity += qty;
    else if (same) {
      same.quantity = qty;
      same.off = false;
    } else this.line.notes.push({ quantity: qty, note: text });
    this.editing = false;
  }
}
