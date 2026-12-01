// Punto de venta: tomar el pedido, cobrar y mandarlo a preparar.
// El inventario se descuenta cuando el pedido se entrega (aquí o en Pedidos).
import { ChangeDetectionStrategy, Component } from '@angular/core';
import { Router } from '@angular/router';
import { ApiService, errorMessage } from '../../services/api';
import { UiService } from '../../services/ui';
import { Auth } from '../../services/auth';
import { CashFund, CashFundService } from '../../services/cash-fund';
import { EventBusService } from '../../services/event-bus';
import { autoRefresh } from '../../services/render';
import { Memo } from '../../shared/memo';
import { PrefNote, SauceKey, activeNotes, lineSauces, missingSauce, trimLine } from '../../shared/line-prefs.component';
import { ExtraCharge, extrasTotal } from '../../shared/extras-editor.component';

// notes: preferencias escritas por pieza, ej. [{ quantity: 1, note: 'sin cebolla' }] (la suma nunca pasa de quantity)
// saucePieces: salsas de cada pieza (hasta 3) en los productos que la llevan, ej. [['bbq'], ['bbq','bufalo']]
interface CartLine { product: any; quantity: number; notes: PrefNote[]; saucePieces: SauceKey[][]; usesSauce: boolean; }

const RECENT_KEY = 'la_obra_pos_recent';
// Orden del punto de venta (copia en este equipo por si no hay conexión)
const LAYOUT_KEY = 'la_obra_pos_layout';
const LAYOUT_PENDING_KEY = 'la_obra_pos_layout_pending';

// Acomoda la lista según el orden guardado; lo que no está en el orden va al final, como venía
function byOrder<T extends { id: number }>(list: T[], order: number[]): T[] {
  const pos = new Map(order.map((id, i) => [id, i]));
  return list
    .map((x, i) => ({ x, i }))
    .sort((a, b) => (pos.get(a.x.id) ?? 1e6 + a.i) - (pos.get(b.x.id) ?? 1e6 + b.i))
    .map(e => e.x);
}

function readList(key: string): any[] {
  try {
    const v = JSON.parse(localStorage.getItem(key) || '[]');
    return Array.isArray(v) ? v : [];
  } catch {
    return [];
  }
}

function writeList(key: string, list: any[]) {
  try {
    localStorage.setItem(key, JSON.stringify(list));
  } catch {
    // Almacenamiento lleno o no disponible
  }
}

@Component({
  changeDetection: ChangeDetectionStrategy.Default,
  selector: 'app-pos',
  templateUrl: 'pos.page.html',
  styleUrls: ['pos.page.scss'],
  standalone: false,
})
export class PosPage {
  // Actualiza la vista al terminar peticiones y al entrar a la pantalla (Angular sin zone.js)
  private readonly memo = new Memo();
  private readonly refresher = autoRefresh();

  products: any[] = [];
  categories: any[] = [];
  methods: any[] = [];
  loading = true;
  query = '';
  // 'recent' = lo último que se vendió en este dispositivo
  category: number | 'recent' | null = null;
  recentIds: number[] = readList(RECENT_KEY).filter(x => Number.isInteger(x));

  cart: CartLine[] = [];
  // Ya no se elige "comer aquí / para llevar": todo se entrega en el local
  // Cargos extra de la cuenta (envío, desechables…): no son de un producto
  extras: ExtraCharge[] = [];
  customer = '';
  cartOpen = false;   // ticket en teléfono

  // Cobro
  payOpen = false;
  payLater = false;
  methodId: number | null = null;
  cash: number | null = null;
  deliverNow = false;
  paying = false;
  result: any = null;

  // Fondo de caja del día (se pide antes de la primera venta)
  fund: CashFund | null = null;
  fundChecked = false;
  fundOpen = false;
  fundAmount: number | null = null;
  fundError = '';
  savingFund = false;

  constructor(
    private api: ApiService,
    private ui: UiService,
    private router: Router,
    private auth: Auth,
    private funds: CashFundService,
    private bus: EventBusService
  ) {}

  ionViewWillEnter() {
    this.load();
    this.checkFund();
  }

  // ---------- Fondo de caja ----------

  async checkFund() {
    try {
      this.fund = await this.funds.get();
    } catch {
      this.fund = null;
    }
    this.fundChecked = true;
    if (!this.fund) this.askFund();
  }

  askFund() {
    this.fundAmount = this.fund ? this.fund.amount : null;
    this.fundError = '';
    this.fundOpen = true;
  }

  async saveFund() {
    if (this.savingFund) return;
    const v = this.fundAmount;
    if (v === null || (v as any) === '' || !Number.isFinite(Number(v)) || Number(v) < 0) {
      this.fundError = 'Escribe el efectivo con el que abres la caja (puede ser 0)';
      return;
    }
    this.savingFund = true;
    try {
      this.fund = await this.funds.set(Number(v), undefined, this.auth.getStoredUser()?.name);
      this.fundOpen = false;
      this.ui.success('Fondo de caja registrado');
    } catch (e) {
      this.fundError = errorMessage(e, 'No se pudo guardar el fondo');
    } finally {
      this.savingFund = false;
    }
  }

  // Sin fondo del día no se puede vender: se vuelve a pedir
  private needFund(): boolean {
    if (this.fund) return false;
    this.askFund();
    return true;
  }

  async load() {
    try {
      const [p, c, m] = await Promise.all([
        this.api.get('products/index.php'),
        this.api.get('categories/index.php'),
        this.api.get('payment-methods/index.php'),
      ]);
      const layout = await this.loadLayout();
      this.products = byOrder(p.products.filter((x: any) => x.status === 'active'), layout.products);
      const used = new Set(this.products.map(x => x.category?.id));
      this.categories = byOrder(c.categories.filter((x: any) => x.status === 'active' && used.has(x.id)), layout.categories);
      this.methods = m.payment_methods.filter((x: any) => x.status === 'active');
    } catch (e) {
      this.ui.error(errorMessage(e, 'No se pudo cargar el menú'));
    } finally {
      this.loading = false;
    }
  }

  // ---------- Acomodar productos y categorías (mantener presionado y arrastrar) ----------

  private async loadLayout(): Promise<{ products: number[]; categories: number[] }> {
    let local: any = {};
    try {
      local = JSON.parse(localStorage.getItem(LAYOUT_KEY) || '{}') || {};
    } catch {}
    const fromLocal = { products: Array.isArray(local.products) ? local.products : [], categories: Array.isArray(local.categories) ? local.categories : [] };
    // Si se acomodó sin conexión, primero se sube lo de este equipo
    if (localStorage.getItem(LAYOUT_PENDING_KEY)) {
      try {
        await this.api.put('pos/save-layout.php', fromLocal);
        localStorage.removeItem(LAYOUT_PENDING_KEY);
      } catch {
        return fromLocal;
      }
    }
    try {
      const l = (await this.api.get('pos/layout.php')).layout;
      const out = { products: l?.products ?? [], categories: l?.categories ?? [] };
      localStorage.setItem(LAYOUT_KEY, JSON.stringify(out));
      return out;
    } catch {
      return fromLocal;
    }
  }

  async saveLayout() {
    const data = { products: this.products.map(p => p.id), categories: this.categories.map(c => c.id) };
    try {
      localStorage.setItem(LAYOUT_KEY, JSON.stringify(data));
    } catch {}
    try {
      await this.api.put('pos/save-layout.php', data);
      localStorage.removeItem(LAYOUT_PENDING_KEY);
    } catch {
      try {
        localStorage.setItem(LAYOUT_PENDING_KEY, '1');
      } catch {}
      this.ui.info('El orden quedó en este equipo; se guardará para todos cuando haya conexión.');
    }
  }

  // Se arrastró un producto: se mueve dentro de lo que se ve (categoría o búsqueda) y se respeta el resto
  sortProducts(visibleNow: any[]) {
    const ids = new Set(visibleNow.map(p => p.id));
    const queue = [...visibleNow];
    this.products = this.products.map(p => (ids.has(p.id) ? queue.shift() : p));
  }

  sortCategories(list: any[]) {
    this.categories = list;
  }

  trackId = (_: number, x: any) => x.id;

  get visible(): any[] {
    return this.memo.get('visible', [this.products, this.query, this.category, this.recentIds], () => {
      const q = this.query.trim().toLowerCase();
      if (this.category === 'recent') return this.recentProducts.filter(p => !q || p.name.toLowerCase().includes(q));
      return this.products.filter(p => (!this.category || p.category?.id === this.category) && (!q || p.name.toLowerCase().includes(q)));
    });
  }

  // Productos vendidos hace poco en este dispositivo (el más reciente primero)
  get recentProducts(): any[] {
    return this.memo.get('recent', [this.products, this.recentIds], () => {
      const byId = new Map(this.products.map(p => [p.id, p]));
      return this.recentIds.map(id => byId.get(id)).filter(Boolean).slice(0, 16);
    });
  }

  private rememberRecent(ids: number[]) {
    const list = [...new Set([...ids, ...this.recentIds])].slice(0, 24);
    this.recentIds = list;
    writeList(RECENT_KEY, list);
  }

  // ---------- Salsa de los productos que la llevan ----------

  // Líneas a las que les falta elegir la salsa de alguna pieza
  get missingSauces(): { name: string; count: number }[] {
    return this.cart.filter(l => missingSauce(l) > 0).map(l => ({ name: l.product.name, count: missingSauce(l) }));
  }

  imageUrl(p: any): string | null {
    return p._imgError ? null : this.api.fileUrl(p.image_path);
  }

  qtyInCart(p: any): number {
    return this.cart.find(l => l.product.id === p.id)?.quantity ?? 0;
  }

  // Toque en la tarjeta: mitad derecha suma, mitad izquierda resta (nunca baja de 0)
  tap(p: any, ev: MouseEvent) {
    const el = ev.currentTarget as HTMLElement | null;
    // Teclado (Enter / espacio): siempre suma
    if (!el || ev.detail === 0) return this.add(p);
    const r = el.getBoundingClientRect();
    if (ev.clientX - r.left < r.width / 2) this.remove(p);
    else this.add(p);
  }

  remove(p: any) {
    const line = this.cart.find(l => l.product.id === p.id);
    if (!line) return;
    this.change(line, -1);
  }

  add(p: any) {
    if (this.needFund()) return;
    if (!p.is_available) {
      this.ui.info(`${p.name} no está disponible hoy`);
      return;
    }
    const line = this.cart.find(l => l.product.id === p.id);
    if (line) line.quantity++;
    else this.cart.push({ product: p, quantity: 1, notes: [], saucePieces: [], usesSauce: !!p.uses_sauce });
  }

  change(line: CartLine, delta: number) {
    line.quantity = Math.max(0, line.quantity + delta);
    if (line.quantity <= 0) {
      this.cart = this.cart.filter(l => l !== line);
    } else {
      trimLine(line);
    }
  }

  clear() {
    this.cart = [];
    this.extras = [];
    this.customer = '';
  }

  get count(): number {
    return this.cart.reduce((s, l) => s + l.quantity, 0);
  }

  // Solo productos
  get subtotal(): number {
    return Math.round(this.cart.reduce((s, l) => s + l.quantity * Number(l.product.price), 0) * 100) / 100;
  }

  get extrasAmount(): number {
    return extrasTotal(this.extras);
  }

  // Productos + cargos extra
  get total(): number {
    return Math.round((this.subtotal + this.extrasAmount) * 100) / 100;
  }

  // ---------- Cobro ----------

  get method(): any {
    return this.methods.find(m => m.id === this.methodId);
  }

  get isCash(): boolean {
    return String(this.method?.name ?? '').trim().toLowerCase() === 'efectivo';
  }

  // Comisión que cobra la terminal con este método (ej. 4 % con tarjeta); null si no tiene
  get feePercent(): number {
    return Number(this.method?.commission_percent) || 0;
  }

  get fee(): number | null {
    return this.feePercent > 0 ? Math.round(this.total * this.feePercent) / 100 : null;
  }

  get changeDue(): number | null {
    if (!this.isCash || this.cash === null) return null;
    return Math.round((Number(this.cash) - this.total) * 100) / 100;
  }

  get quickCash(): number[] {
    return this.memo.get('quickCash', [this.total], () => this.computeQuickCash());
  }

  private computeQuickCash(): number[] {
    const t = this.total;
    const opts = [t, ...[50, 100, 200, 500, 1000].filter(v => v > t)];
    return [...new Set(opts.map(v => Math.ceil(v)))].slice(0, 5);
  }

  openPay() {
    if (!this.cart.length) return;
    if (this.needFund()) return;
    const miss = this.missingSauces;
    if (miss.length) {
      this.ui.error('Falta elegir la salsa: ' + miss.map(m => m.name + (m.count > 1 ? ` (${m.count})` : '')).join(', '));
      // En teléfono se abre el pedido para elegirla (en tableta y computadora ya está a la vista)
      if (!window.matchMedia('(min-width: 900px)').matches) this.cartOpen = true;
      return;
    }
    this.cartOpen = false;
    this.payLater = false;
    this.methodId = this.methods.find(m => m.name.trim().toLowerCase() === 'efectivo')?.id ?? this.methods[0]?.id ?? null;
    this.cash = null;
    this.deliverNow = false;
    this.result = null;
    this.payOpen = true;
  }

  async checkout() {
    if (this.paying) return;
    if (!this.payLater) {
      if (!this.methodId) return this.ui.error('Elige el método de pago');
      if (this.isCash && (this.cash === null || Number(this.cash) < this.total)) return this.ui.error('El efectivo recibido no cubre el total');
    }
    this.paying = true;
    try {
      const r = await this.api.post('orders/checkout.php', {
        items: this.cart.map(l => ({
          product_id: l.product.id,
          quantity: l.quantity,
          notes: activeNotes(l),
          sauces: lineSauces(l),
        })),
        extras: this.extras.map(x => ({ concept: x.concept, amount: x.amount })),
        delivery_mode: 'local',
        customer_name: this.customer.trim() || null,
        deliver_now: this.deliverNow,
        payment: this.payLater ? null : { payment_method_id: this.methodId, cash_received: this.isCash ? Number(this.cash) : null },
      });
      this.result = { ...r.order, items: this.count, customer: this.customer.trim() };
      // RabbitMQ: avisa "se creó una solicitud de servicio" (no detiene la venta si el puente está apagado)
      void this.bus.publishOrder(
        { ...r.order, customer_name: this.customer.trim() || null },
        this.cart.map(l => ({ name: l.product.name, quantity: l.quantity })),
        this.auth.getStoredUser()?.name
      );
      this.rememberRecent(this.cart.map(l => l.product.id));
      this.clear();
    } catch (e) {
      this.ui.error(errorMessage(e, 'No se pudo registrar la venta'));
    } finally {
      this.paying = false;
    }
  }

  newSale() {
    this.payOpen = false;
    this.result = null;
  }

  goOrders() {
    this.payOpen = false;
    this.result = null;
    this.router.navigateByUrl('/orders');
  }
}
