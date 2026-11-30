// Preferencias y salsa de una línea del pedido (punto de venta y "Editar pedido").
//
// · Preferencias: solo se escriben (sin opciones). Cada una dice para cuántas piezas es ("1 sin cebolla").
//   Al tocar una preferencia se quita (queda tachada) y al tocarla otra vez se vuelve a poner.
// · Salsa: solo en los productos que la llevan (Macizas, Hotdog 3/4, Inge, Boneless…):
//   BBQ, Búfalo, Mango habanero o Sin salsa. Al tocar una salsa se pone o se quita;
//   con varias piezas, los botones − / + reparten cuántas llevan cada una.
//
// <app-line-prefs [line]="l"></app-line-prefs>   (l: { quantity, notes, sauces?, usesSauce? })
import { ChangeDetectionStrategy, Component, Input } from '@angular/core';
import { autoRefresh } from '../services/render';

export type SauceKey = 'bbq' | 'bufalo' | 'mango' | 'sin';
export interface PrefNote { quantity: number; note: string; off?: boolean; }
export interface SauceCount { sauce: SauceKey; quantity: number; }
export interface PrefLine { quantity: number; notes: PrefNote[]; sauces?: SauceCount[]; usesSauce?: boolean; }

export const SAUCES: { key: SauceKey; name: string; short: string }[] = [
  { key: 'bbq', name: 'BBQ', short: 'BBQ' },
  { key: 'bufalo', name: 'Búfalo', short: 'BUFF' },
  { key: 'mango', name: 'Mango habanero', short: 'MH' },
  { key: 'sin', name: 'Sin salsa', short: 'Sin salsa' },
];

export function sauceName(k: string): string {
  return SAUCES.find(s => s.key === k)?.name ?? k;
}

function sum(list: { quantity: number }[] | undefined): number {
  return (list ?? []).reduce((t, x) => t + (Number(x.quantity) || 0), 0);
}

/** Preferencias que sí se guardan (las tachadas no). */
export function activeNotes(l: PrefLine): { quantity: number; note: string }[] {
  return (l.notes ?? []).filter(n => !n.off).map(n => ({ quantity: n.quantity, note: n.note }));
}

/** Salsas que se guardan (solo si el producto lleva salsa). */
export function lineSauces(l: PrefLine): SauceCount[] {
  return l.usesSauce ? (l.sauces ?? []).filter(s => s.quantity > 0).map(s => ({ sauce: s.sauce, quantity: s.quantity })) : [];
}

/** Piezas a las que les falta elegir salsa. */
export function missingSauce(l: PrefLine): number {
  return l.usesSauce ? Math.max(0, l.quantity - sum(l.sauces)) : 0;
}

/** Si bajan las piezas, se quitan preferencias y salsas desde la última (igual que el servidor). */
export function trimLine(l: PrefLine) {
  const cut = (list: { quantity: number; off?: boolean }[]) => {
    let extra = sum(list.filter(x => !x.off)) - l.quantity;
    for (let i = list.length - 1; i >= 0 && extra > 0; i--) {
      if (list[i].off) continue;
      const take = Math.min(extra, list[i].quantity);
      list[i].quantity -= take;
      extra -= take;
    }
    for (const x of list) if (x.off) x.quantity = Math.min(x.quantity, l.quantity);
  };
  l.notes = l.notes ?? [];
  cut(l.notes);
  l.notes = l.notes.filter(n => n.quantity > 0);
  if (l.sauces?.length) {
    cut(l.sauces);
    l.sauces = l.sauces.filter(x => x.quantity > 0);
  }
}

@Component({
  changeDetection: ChangeDetectionStrategy.Default,
  selector: 'app-line-prefs',
  template: `
    <!-- Salsa -->
    <div class="sauces" *ngIf="line.usesSauce">
      <div class="sauce-head">
        <span class="small strong">Salsa</span>
        <span class="small missing" *ngIf="missing">Falta elegir {{ line.quantity > 1 ? 'en ' + missing : '' }}</span>
      </div>
      <div class="sauce-row">
        <div class="sauce" *ngFor="let s of sauces" [class.on]="count(s.key) > 0" [class.none]="s.key === 'sin'">
          <button type="button" class="sauce-btn" (click)="toggleSauce(s.key)" [attr.aria-pressed]="count(s.key) > 0"
                  [attr.aria-label]="(count(s.key) ? 'Quitar ' : 'Poner ') + s.name">
            <span class="num cnt" *ngIf="line.quantity > 1 && count(s.key)">{{ count(s.key) }}</span>{{ s.name }}
          </button>
          <span class="sauce-step" *ngIf="line.quantity > 1 && count(s.key) > 0">
            <button type="button" (click)="stepSauce(s.key, -1)" [attr.aria-label]="'Una menos con ' + s.name">−</button>
            <button type="button" (click)="stepSauce(s.key, 1)" [disabled]="!missing" [attr.aria-label]="'Una más con ' + s.name">+</button>
          </span>
        </div>
      </div>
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
    .sauce-head { display: flex; align-items: center; gap: 8px; margin-bottom: 6px; }
    .missing { color: var(--danger); font-weight: 650; }
    .sauce-row { display: flex; flex-wrap: wrap; gap: 6px; }
    .sauce { display: inline-flex; align-items: center; border-radius: 999px; border: 1px solid var(--border-strong); background: var(--surface); overflow: hidden; }
    .sauce.on { background: var(--ink); border-color: var(--ink); color: #fff; }
    .sauce.none.on { background: var(--text-2); border-color: var(--text-2); }
    .sauce-btn { height: 32px; padding: 0 12px; border: 0; background: transparent; color: inherit; font: inherit; font-size: 13px; font-weight: 650; cursor: pointer; display: inline-flex; align-items: center; gap: 6px; }
    .cnt { min-width: 20px; height: 20px; padding: 0 5px; border-radius: 99px; background: var(--brand); color: var(--brand-ink); font-size: 12px; display: inline-grid; place-items: center; }
    .sauce-step { display: inline-flex; border-left: 1px solid rgba(255,255,255,.25); }
    .sauce-step button { width: 28px; height: 32px; border: 0; background: transparent; color: inherit; font: inherit; font-size: 16px; font-weight: 700; cursor: pointer; }
    .sauce-step button:disabled { opacity: .35; cursor: default; }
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
  editing = false;
  text = '';
  qty = 1;

  // ---------- Salsa ----------

  count(k: SauceKey): number {
    return this.line.sauces?.find(s => s.sauce === k)?.quantity ?? 0;
  }

  get missing(): number {
    return missingSauce(this.line);
  }

  private setCount(k: SauceKey, n: number) {
    const list = (this.line.sauces ?? []).filter(s => s.sauce !== k);
    if (n > 0) list.push({ sauce: k, quantity: n });
    // Siempre en el mismo orden: BBQ, Búfalo, Mango habanero, Sin salsa
    this.line.sauces = list.sort((a, b) => SAUCES.findIndex(s => s.key === a.sauce) - SAUCES.findIndex(s => s.key === b.sauce));
  }

  // Tocar: si ya está, se quita; si no, se pone en las piezas que faltan
  // (si ya no falta ninguna, se le pasa una pieza de otra salsa)
  toggleSauce(k: SauceKey) {
    if (this.count(k) > 0) return this.setCount(k, 0);
    const free = this.missing;
    if (free > 0) return this.setCount(k, free);
    if (this.line.quantity === 1) {
      this.line.sauces = [];
      return this.setCount(k, 1);
    }
    const from = [...(this.line.sauces ?? [])].reverse().find(s => s.quantity > 0);
    if (from) this.setCount(from.sauce, from.quantity - 1);
    this.setCount(k, 1);
  }

  stepSauce(k: SauceKey, d: number) {
    if (d > 0 && !this.missing) return;
    this.setCount(k, Math.max(0, this.count(k) + d));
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
