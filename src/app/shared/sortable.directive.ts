// Acomodar arrastrando: se mantiene presionado un elemento (≈ medio segundo) y se arrastra a donde se quiera.
// Funciona con el dedo y con el mouse. Mientras no pase el medio segundo, el toque es normal
// (se puede desplazar la pantalla o tocar el producto como siempre).
//
// <div [appSortable]="lista" (sortChange)="lista = $event" (sortEnd)="guardar($event)">
//   <button *ngFor="let x of lista; trackBy: porId" [attr.data-sort-id]="x.id">…</button>
// </div>
//
// · sortChange: el nuevo orden mientras se arrastra (para verlo moverse en vivo)
// · sortEnd: el orden final al soltar (para guardarlo)
// Importante: el *ngFor debe usar trackBy por id para que el elemento que se arrastra no se vuelva a crear.
import { Directive, ElementRef, EventEmitter, HostListener, Input, OnDestroy, Output, inject } from '@angular/core';
import { RenderService } from '../services/render';

const HOLD_MS = 450;     // cuánto hay que mantener presionado
const SLOP_PX = 10;      // si se mueve más que esto antes de tiempo, es un desplazamiento normal

@Directive({ selector: '[appSortable]', standalone: false })
export class SortableDirective implements OnDestroy {
  private readonly host = inject(ElementRef<HTMLElement>).nativeElement as HTMLElement;
  private readonly render = inject(RenderService);

  @Input('appSortable') items: any[] = [];
  @Input() sortKey = 'id';
  @Input() sortDisabled = false;
  @Output() sortChange = new EventEmitter<any[]>();
  @Output() sortEnd = new EventEmitter<any[]>();

  private timer: any = null;
  private startX = 0;
  private startY = 0;
  private dragId: string | null = null;
  private dragEl: HTMLElement | null = null;
  private dragging = false;
  private current: any[] = [];
  private lastTarget: string | null = null;
  private moved = false;

  private readonly onTouchMove = (e: TouchEvent) => {
    const t = e.touches[0];
    if (!t) return;
    if (this.dragging) {
      e.preventDefault();   // mientras se arrastra, la pantalla no se desplaza
      this.dragTo(t.clientX, t.clientY);
    } else {
      this.checkSlop(t.clientX, t.clientY);
    }
  };
  private readonly onMouseMove = (e: MouseEvent) => {
    if (this.dragging) {
      e.preventDefault();
      this.dragTo(e.clientX, e.clientY);
    } else {
      this.checkSlop(e.clientX, e.clientY);
    }
  };
  private readonly onEnd = () => this.finish();
  private readonly swallowClick = (e: Event) => {
    e.stopPropagation();
    e.preventDefault();
  };

  @HostListener('touchstart', ['$event'])
  touchStart(e: TouchEvent) {
    if (e.touches.length !== 1) return this.cancel();
    const t = e.touches[0];
    this.start(e.target as HTMLElement, t.clientX, t.clientY);
  }

  @HostListener('mousedown', ['$event'])
  mouseDown(e: MouseEvent) {
    if (e.button !== 0 || (e as any).sourceCapabilities?.firesTouchEvents) return;
    this.start(e.target as HTMLElement, e.clientX, e.clientY);
  }

  // Mantener presionado en el teléfono abre el menú del navegador: aquí no
  @HostListener('contextmenu', ['$event'])
  contextMenu(e: Event) {
    if (this.dragId || this.dragging) e.preventDefault();
  }

  private start(target: HTMLElement, x: number, y: number) {
    if (this.sortDisabled || this.dragging) return;
    const el = target?.closest?.('[data-sort-id]') as HTMLElement | null;
    if (!el || !this.host.contains(el)) return;
    this.cancel();
    this.dragId = el.getAttribute('data-sort-id');
    this.dragEl = el;
    this.startX = x;
    this.startY = y;
    this.moved = false;
    document.addEventListener('touchmove', this.onTouchMove, { passive: false });
    document.addEventListener('mousemove', this.onMouseMove);
    document.addEventListener('touchend', this.onEnd);
    document.addEventListener('touchcancel', this.onEnd);
    document.addEventListener('mouseup', this.onEnd);
    this.timer = setTimeout(() => this.begin(), HOLD_MS);
  }

  private checkSlop(x: number, y: number) {
    if (Math.abs(x - this.startX) > SLOP_PX || Math.abs(y - this.startY) > SLOP_PX) this.cancel();
  }

  private begin() {
    this.timer = null;
    if (!this.dragEl) return;
    this.dragging = true;
    this.lastTarget = this.dragId;
    this.current = [...(this.items ?? [])];
    this.dragEl.classList.add('sort-dragging');
    this.host.classList.add('sorting');
    try {
      navigator.vibrate?.(25);
    } catch {}
  }

  private dragTo(x: number, y: number) {
    const under = document.elementFromPoint(x, y) as HTMLElement | null;
    const target = under?.closest?.('[data-sort-id]') as HTMLElement | null;
    if (!target || !this.host.contains(target)) {
      this.lastTarget = null;
      return;
    }
    const id = target.getAttribute('data-sort-id');
    // Solo se mueve al entrar a otro elemento (evita que dos tarjetas de distinto tamaño se intercambien sin parar)
    if (!id || id === this.dragId || id === this.lastTarget) return;
    this.lastTarget = id;
    const key = (x: any) => String(x?.[this.sortKey]);
    const from = this.current.findIndex(it => key(it) === this.dragId);
    const to = this.current.findIndex(it => key(it) === id);
    if (from < 0 || to < 0) return;
    const list = [...this.current];
    const [it] = list.splice(from, 1);
    list.splice(to, 0, it);
    this.current = list;
    this.moved = true;
    this.sortChange.emit(list);
    this.render.schedule();
  }

  private finish() {
    const wasDragging = this.dragging;
    const moved = this.moved;
    const list = this.current;
    this.cancel();
    if (!wasDragging) return;
    // El clic que sigue al soltar no debe sumar el producto ni cambiar la categoría
    window.addEventListener('click', this.swallowClick, true);
    setTimeout(() => window.removeEventListener('click', this.swallowClick, true), 400);
    if (moved) this.sortEnd.emit(list);
    this.render.schedule();
  }

  private cancel() {
    clearTimeout(this.timer);
    this.timer = null;
    this.dragEl?.classList.remove('sort-dragging');
    this.host.classList.remove('sorting');
    this.dragging = false;
    this.dragId = null;
    this.dragEl = null;
    this.lastTarget = null;
    document.removeEventListener('touchmove', this.onTouchMove);
    document.removeEventListener('mousemove', this.onMouseMove);
    document.removeEventListener('touchend', this.onEnd);
    document.removeEventListener('touchcancel', this.onEnd);
    document.removeEventListener('mouseup', this.onEnd);
  }

  ngOnDestroy() {
    this.cancel();
    window.removeEventListener('click', this.swallowClick, true);
  }
}
