// Versiones de servicios (tarea de la escuela).
// Muestra las dos versiones de los servicios que La Obra comparte con otras apps
// (Catálogo de productos y Pedidos en curso), qué cambió en la versión 2, y deja probar
// cómo le va a cada tipo de app consumidora:
//   · App nueva (pide la 2)             → funciona normal
//   · App vieja (pide la 1)             → sigue funcionando, con aviso de versión anterior
//   · App vieja sin versión             → se le responde la 1, con aviso
//   · App que pide la 3                 → versión no compatible: mensaje claro, sin errores técnicos
//   · "Sin versiones"                   → la app vieja recibe el formato nuevo y se rompe (lo que se evita)
// Cada llamada queda en la bitácora del servidor (supabase/23_versiones_servicios.sql).
import { ChangeDetectionStrategy, Component, OnInit } from '@angular/core';
import { autoRefresh } from '../../services/render';
import { ApiVersionsService, VersionCall, VersionedService } from '../../services/api-versions';

type Parser = 'v1' | 'v2';

interface Consumer {
  id: string;
  name: string;       // lo que se guarda en la bitácora
  label: string;
  detail: string;
  version: string | null;
  reads: Parser;      // cómo lee la respuesta esa app
}

interface Row { title: string; sub: string; right: string; broken: boolean; }

interface Outcome {
  kind: 'ok' | 'warn' | 'bad';
  title: string;
  text: string;
  status: number;
  ms: number;
  served: string | null;
  rows: Row[];
  empty: string | null;      // lo que ve la app cuando no hay filas
  problems: string[];
  json: string;
}

const CONSUMERS: Consumer[] = [
  { id: 'nueva', name: 'app-nueva', label: 'App nueva', detail: 'Pide la versión 2', version: '2', reads: 'v2' },
  { id: 'vieja', name: 'app-vieja', label: 'App vieja', detail: 'Pide la versión 1', version: '1', reads: 'v1' },
  { id: 'sin', name: 'app-vieja-sin-version', label: 'App vieja sin versión', detail: 'No dice qué versión usa', version: null, reads: 'v1' },
  { id: 'rara', name: 'app-version-3', label: 'App con versión que no existe', detail: 'Pide la versión 3', version: '3', reads: 'v2' },
  { id: 'rota', name: 'app-vieja-sin-control', label: 'Sin versiones (lo que pasaría)', detail: 'App vieja que recibe el formato nuevo', version: '2', reads: 'v1' },
];

// Si el servidor aún no tiene el archivo 23, la pantalla igual explica los cambios
const FALLBACK_INFO: any = {
  catalogo: { nombre: 'Catálogo de productos', ruta: 'servicio/catalogo.php', actual: '2', versiones: [] },
  pedidos: { nombre: 'Pedidos en curso', ruta: 'servicio/pedidos.php', actual: '2', versiones: [] },
};

const RESULT_LABEL: Record<string, { label: string; cls: string }> = {
  actual: { label: 'Versión actual', cls: 'ok' },
  anterior: { label: 'Versión anterior (con aviso)', cls: 'warn' },
  sin_version: { label: 'Sin versión → se usó la 1', cls: 'warn' },
  incompatible: { label: 'No compatible', cls: 'bad' },
};

@Component({
  changeDetection: ChangeDetectionStrategy.Default,
  selector: 'app-api-versions',
  templateUrl: 'api-versions.page.html',
  styleUrls: ['api-versions.page.scss'],
  standalone: false,
})
export class ApiVersionsPage implements OnInit {
  private readonly refresher = autoRefresh();

  readonly consumers = CONSUMERS;
  readonly serviceList: { id: VersionedService; label: string }[] = [
    { id: 'catalogo', label: 'Catálogo de productos' },
    { id: 'pedidos', label: 'Pedidos en curso' },
  ];

  service: VersionedService = 'catalogo';
  consumer: Consumer = CONSUMERS[0];
  calling = false;
  outcome: Outcome | null = null;
  showJson = false;

  info: any = FALLBACK_INFO;
  log: any[] = [];
  summary: Record<string, number> = {};
  loading = true;
  infoError = '';

  constructor(private versions: ApiVersionsService) {}

  ngOnInit() {
    void this.load();
  }

  get svc(): any {
    return this.info?.[this.service] ?? FALLBACK_INFO[this.service];
  }

  resultLabel(r: string) {
    return RESULT_LABEL[r] ?? { label: r, cls: '' };
  }

  serviceName(id: string): string {
    return this.info?.[id]?.nombre ?? id;
  }

  count(r: string): number {
    return this.summary?.[r] ?? 0;
  }

  async load() {
    this.loading = true;
    const r = await this.versions.info();
    this.loading = false;
    if (r.status === 200 && r.body?.servicios) {
      this.info = r.body.servicios;
      this.log = r.body.bitacora ?? [];
      this.summary = r.body.resumen ?? {};
      this.infoError = '';
    } else if (r.status === 404) {
      this.infoError = 'El servidor todavía no tiene las versiones. Corre supabase/23_versiones_servicios.sql en el SQL Editor de Supabase.';
    } else {
      this.infoError = r.body?.message || 'No se pudo consultar la bitácora.';
    }
    this.refresher.schedule();
  }

  async clearLog() {
    await this.versions.clearLog();
    await this.load();
  }

  selectService(id: VersionedService) {
    this.service = id;
    this.outcome = null;
  }

  selectConsumer(c: Consumer) {
    this.consumer = c;
    this.outcome = null;
  }

  async run() {
    if (this.calling) return;
    this.calling = true;
    this.outcome = null;
    this.showJson = false;
    const c = this.consumer;
    const r = await this.versions.call(this.service, c.version, c.name);
    this.outcome = this.describe(r, c);
    this.calling = false;
    await this.load();   // la bitácora ya tiene esta llamada
  }

  // ---------- Qué ve la app consumidora ----------
  private describe(r: VersionCall, c: Consumer): Outcome {
    const json = JSON.stringify(r.body, null, 2);
    const base = { status: r.status, ms: r.ms, json, served: r.body?.api?.version_respondida ?? null, rows: [] as Row[], empty: null as string | null, problems: [] as string[] };

    if (r.status === 404) {
      return { ...base, kind: 'bad', title: 'Falta instalar en Supabase', text: 'Corre supabase/23_versiones_servicios.sql en el SQL Editor de Supabase y vuelve a probar.' };
    }
    if (r.status === 400 && r.body?.codigo === 'VERSION_NO_COMPATIBLE') {
      return {
        ...base, kind: 'bad', title: 'Versión no compatible',
        text: r.body.message,
        empty: 'La app consumidora muestra este mensaje en lugar de romperse. La llamada quedó en la bitácora.',
      };
    }
    if (r.status !== 200 || !r.body?.success) {
      return { ...base, kind: 'bad', title: 'No se pudo consultar', text: r.body?.message || 'El servicio no respondió bien. Intenta otra vez.' };
    }

    const view = this.read(r.body, c.reads);
    const aviso: string | null = r.body?.aviso ?? r.body?.api?.aviso ?? null;

    if (view.problems.length) {
      return {
        ...base, ...view, kind: 'bad', title: 'La app vieja se rompió',
        text: 'El servidor respondió bien (versión 2), pero esta app espera el formato de la versión 1. '
          + 'Sin versiones, todas las apps viejas quedarían así al cambiar el JSON. Por eso existe la versión 1.',
      };
    }
    if (aviso) {
      return { ...base, ...view, kind: 'warn', title: 'Funciona, con aviso de versión anterior', text: aviso };
    }
    return { ...base, ...view, kind: 'ok', title: 'Funciona con la versión actual', text: `Respondió la versión ${base.served ?? '2'} en ${(r.ms / 1000).toFixed(2)} s.` };
  }

  /** Lee la respuesta como lo haría una app que espera la versión 1 o la 2 */
  private read(body: any, reads: Parser): { rows: Row[]; empty: string | null; problems: string[] } {
    const problems: string[] = [];
    const money = (n: any) => (typeof n === 'number' ? `$${n.toFixed(2)}` : `$${String(n)}`);
    let rows: Row[] = [];

    if (this.service === 'catalogo') {
      if (reads === 'v1') {
        if (!Array.isArray(body.products)) problems.push('Busca la lista "products", pero ahora se llama "productos". Su menú sale vacío.');
        const list: any[] = Array.isArray(body.products) ? body.products : [];
        rows = list.map(p => ({ title: String(p.name), sub: String(p.category), right: money(p.price), broken: typeof p.price !== 'number' }));
        if (!problems.length && list.some(p => typeof p.price !== 'number')) problems.push('"price" ya no es un número: ahora es "precio": { monto, moneda, texto }.');
      } else {
        const list: any[] = Array.isArray(body.productos) ? body.productos : [];
        rows = list.map(p => ({
          title: p.nombre, sub: `${p.categoria?.nombre ?? ''} · ${p.tipo}${p.salsas?.usa_salsa ? ' · lleva salsa' : ''}`,
          right: p.precio?.texto ?? money(p.precio?.monto), broken: false,
        }));
      }
    } else {
      if (reads === 'v1') {
        if (!Array.isArray(body.orders)) problems.push('Busca la lista "orders", pero ahora se llama "pedidos". No ve ningún pedido.');
        const list: any[] = Array.isArray(body.orders) ? body.orders : [];
        rows = list.map(o => ({ title: `#${o.id} ${o.customer_name || 'Sin nombre'}`, sub: `${o.items} · ${o.status}`, right: money(o.total), broken: false }));
      } else {
        const list: any[] = Array.isArray(body.pedidos) ? body.pedidos : [];
        rows = list.map(o => ({
          title: `#${o.id} ${o.cliente || 'Sin nombre'}`,
          sub: `${(o.productos ?? []).map((x: any) => `${x.cantidad}x ${x.nombre}`).join(', ')} · pago ${o.estado?.pago}, entrega ${o.estado?.entrega} · ${o.modo} · ${o.minutos_esperando} min`,
          right: money(o.total?.monto), broken: false,
        }));
      }
    }

    const what = this.service === 'catalogo' ? 'productos' : 'pedidos en curso';
    const empty = rows.length ? null : problems.length ? `La app no muestra ${what}: no encontró los datos donde los buscaba.` : `No hay ${what} por ahora.`;
    return { rows: rows.slice(0, 8), empty, problems };
  }

  fecha(iso: string): string {
    const d = new Date(String(iso).replace(' ', 'T'));
    return isNaN(d.getTime()) ? String(iso ?? '') : new Intl.DateTimeFormat('es-MX', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', second: '2-digit' }).format(d);
  }
}
