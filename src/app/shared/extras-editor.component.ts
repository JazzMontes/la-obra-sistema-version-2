// Cargos extra de la cuenta (no son de un producto): qué es y cuánto se cobra.
// Ej. "Envío $20", "Desechables $5". Se suman al total del pedido.
//
// <app-extras-editor [extras]="extras"></app-extras-editor>   (extras: ExtraCharge[], se modifica en su lugar)
import { ChangeDetectionStrategy, Component, Input } from '@angular/core';
import { autoRefresh } from '../services/render';

export interface ExtraCharge { concept: string; amount: number; }

export function extrasTotal(list: ExtraCharge[] | null | undefined): number {
  return Math.round((list ?? []).reduce((t, x) => t + (Number(x.amount) || 0), 0) * 100) / 100;
}

@Component({
  changeDetection: ChangeDetectionStrategy.Default,
  selector: 'app-extras-editor',
  template: `
    <div class="extras">
      <div class="extra" *ngFor="let x of extras; let i = index">
        <app-icon name="plus"></app-icon>
        <span class="grow">{{ x.concept }}</span>
        <span class="num strong">{{ x.amount | money }}</span>
        <button type="button" class="btn btn-ghost btn-icon x" (click)="remove(i)" [attr.aria-label]="'Quitar ' + x.concept"><app-icon name="close"></app-icon></button>
      </div>

      <button type="button" class="link small add" *ngIf="!adding" (click)="open()">
        <app-icon name="plus"></app-icon>{{ extras.length ? 'Otro cargo extra' : 'Cargo extra (envío, desechables…)' }}
      </button>

      <div class="extra-form" *ngIf="adding">
        <div class="row-fields">
          <input class="input grow" [(ngModel)]="concept" placeholder="¿Qué se cobra? Ej. envío" maxlength="80" aria-label="Qué se cobra" (keyup.enter)="save()" />
          <div class="input-group amount">
            <span class="addon">$</span>
            <input class="input" type="number" inputmode="decimal" min="0" step="any" [(ngModel)]="amount" placeholder="0" aria-label="Cuánto se cobra" (keyup.enter)="save()" />
          </div>
        </div>
        <div class="form-error small" *ngIf="error">{{ error }}</div>
        <div class="actions">
          <button class="btn btn-sm btn-ghost" type="button" (click)="adding = false">Cancelar</button>
          <button class="btn btn-sm btn-primary" type="button" (click)="save()">Agregar a la cuenta</button>
        </div>
      </div>
    </div>
  `,
  styles: [`
    :host { display: block; }
    .extra { display: flex; align-items: center; gap: 8px; padding: 6px 0; font-size: 14px; }
    .extra > app-icon { width: 14px; height: 14px; color: var(--muted); }
    .extra .x { width: 28px; height: 28px; }
    .extra .x app-icon { width: 14px; height: 14px; }
    .add { display: inline-flex; align-items: center; gap: 5px; margin: 4px 0; }
    .add app-icon { width: 14px; height: 14px; }
    .extra-form { display: flex; flex-direction: column; gap: 8px; margin: 6px 0; padding: 10px; border-radius: 12px; background: var(--surface-3); }
    .row-fields { display: flex; gap: 8px; }
    .row-fields .grow { min-width: 0; }
    .amount { width: 120px; flex: none; }
    .actions { display: flex; justify-content: flex-end; gap: 8px; }
  `],
  standalone: false,
})
export class ExtrasEditorComponent {
  private readonly refresher = autoRefresh();

  @Input() extras: ExtraCharge[] = [];

  adding = false;
  concept = '';
  amount: number | null = null;
  error = '';

  open() {
    this.adding = true;
    this.concept = '';
    this.amount = null;
    this.error = '';
  }

  save() {
    const concept = this.concept.trim().replace(/\s+/g, ' ').slice(0, 80);
    const amount = Math.round(Number(this.amount) * 100) / 100;
    if (!concept) return void (this.error = 'Escribe qué se cobra');
    if (this.amount === null || (this.amount as any) === '' || !(amount > 0)) return void (this.error = 'Escribe cuánto se cobra');
    if (amount > 99999) return void (this.error = 'La cantidad es demasiado grande');
    if (this.extras.length >= 15) return void (this.error = 'Máximo 15 cargos extra');
    this.extras.push({ concept, amount });
    this.adding = false;
  }

  remove(i: number) {
    this.extras.splice(i, 1);
  }
}
