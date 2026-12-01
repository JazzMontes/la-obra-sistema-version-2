// Resiliencia de los servicios de La Obra (tarea de la escuela) + medición para los dashboards.
//
// Toda petición de ApiService pasa por ResilienceService.run(). Según el servicio aplica:
//
//  · TIMEOUT (tiempo máximo de espera) — Catálogo de productos (8 s), Pedidos en curso (8 s), Corte de caja (10 s).
//      Si el servicio no responde a tiempo, se deja de esperar y se muestra un mensaje claro (sin errores técnicos).
//  · RETRY (reintentos automáticos) — Pedidos en curso: hasta 3 reintentos (esperando 0.8 s, 1.6 s y 3.2 s)
//      cuando la falla es temporal (tiempo agotado, sin red, error 5xx). Si alguno funciona, se usa ese resultado.
//  · CALLBACK (servicio alternativo) — Catálogo de productos: si el servicio principal (Supabase) falla,
//      se llama automáticamente a CatalogoRespaldoService (copia del último catálogo correcto en este equipo).
//      Si los dos fallan, mensaje controlado.
//
// Cada llamada se mide (tiempo, resultado, reintentos, uso del alternativo) para la pantalla "Servicios".
// En esa pantalla también se puede SIMULAR una falla (lento / falla temporal / caído) para demostrarlo.
import { Injectable } from '@angular/core';
import { RenderService } from './render';

export type ServiceId = 'catalogo' | 'pedidos' | 'corte' | 'ventas' | 'notas' | 'reportes' | 'rabbitmq';
export type Simulation = 'none' | 'slow' | 'flaky' | 'down';
export type Outcome = 'ok' | 'retry-ok' | 'fallback' | 'timeout' | 'error' | 'rejected';

export interface ServiceDef {
  id: ServiceId;
  name: string;
  icon: string;
  what: string;              // qué hace, en palabras sencillas
  match?: RegExp;            // ruta de la API que le corresponde
  timeoutMs: number | null;  // tiempo máximo de espera (null = el general de 20 s)
  retries: number;           // reintentos automáticos
  fallback: string | null;   // servicio alternativo
  testPath?: string;         // para "Probar ahora"
}

export const SERVICES: ServiceDef[] = [
  {
    id: 'catalogo', name: 'Catálogo de productos', icon: 'products', match: /^products\/index\.php$/,
    what: 'Trae los productos y precios para el punto de venta, pedidos y mermas.',
    timeoutMs: 8000, retries: 0, fallback: 'Catálogo de respaldo (copia del último catálogo correcto guardada en este equipo)',
    testPath: 'products/index.php',
  },
  {
    id: 'pedidos', name: 'Pedidos en curso', icon: 'orders', match: /^orders\/active\.php$/,
    what: 'Trae los pedidos que se están preparando o falta entregar (se actualiza cada 20 s).',
    timeoutMs: 8000, retries: 3, fallback: null, testPath: 'orders/active.php',
  },
  {
    id: 'corte', name: 'Corte de caja', icon: 'cash', match: /^cash\/cut\.php$/,
    what: 'Calcula lo que debe haber en caja y lo vendido por método de pago.',
    timeoutMs: 10000, retries: 0, fallback: null, testPath: 'cash/cut.php',
  },
  {
    id: 'ventas', name: 'Registrar venta', icon: 'pos', match: /^orders\/checkout\.php$/,
    what: 'Guarda la venta del punto de venta. No se reintenta sola para no cobrar dos veces.',
    timeoutMs: null, retries: 0, fallback: null,
  },
  {
    id: 'notas', name: 'Notas', icon: 'notes', match: /^notes\//,
    what: 'Listas de compra y recordatorios del equipo.', timeoutMs: null, retries: 0, fallback: null, testPath: 'notes/index.php',
  },
  {
    id: 'reportes', name: 'Reportes', icon: 'reports', match: /^reports\//,
    what: 'Ventas, productos y métodos de pago por periodo.', timeoutMs: null, retries: 0, fallback: null, testPath: 'reports/summary.php',
  },
  {
    id: 'rabbitmq', name: 'Mensajes (RabbitMQ)', icon: 'bell',
    what: 'Al crear un pedido se manda un mensaje a la cola de RabbitMQ; otro proceso lo recibe y genera una notificación.',
    timeoutMs: 3000, retries: 0, fallback: null,
  },
];

export const DEFAULT_TIMEOUT_MS = 20000;
const BACKOFF_MS = 800;
const STATS_KEY = 'la_obra_service_stats_v1';
const SIM_KEY = 'la_obra_service_sim_v1';
const SIM_MINUTES = 15;   // una simulación se apaga sola para no dejar la app "fallando" por olvido
const MAX_SAMPLES = 40;
const MAX_EVENTS = 60;

export interface Sample { at: number; ms: number; outcome: Outcome; attempts: number; }
export interface ServiceEvent { at: number; service: ServiceId; text: string; kind: 'ok' | 'warn' | 'bad' | 'info'; }
export interface ServiceStats {
  calls: number; ok: number; failed: number; timeouts: number; retries: number; retryWins: number; fallbacks: number;
  totalMs: number; lastAt: number | null; lastOutcome: Outcome | null; samples: Sample[];
}

/** Error con un mensaje para la persona (nunca técnico). errorMessage() lo muestra tal cual. */
export class ServiceError extends Error {
  readonly friendly = true;
  constructor(message: string, readonly kind: 'timeout' | 'retries' | 'unavailable', readonly service: ServiceId) {
    super(message);
  }
}

const sleep = (ms: number) => new Promise<void>(r => setTimeout(r, ms));

function emptyStats(): ServiceStats {
  return { calls: 0, ok: 0, failed: 0, timeouts: 0, retries: 0, retryWins: 0, fallbacks: 0, totalMs: 0, lastAt: null, lastOutcome: null, samples: [] };
}

/** ¿La falla es temporal (vale la pena reintentar)? Tiempo agotado, sin red o error del servidor. */
export function isTransient(e: any): boolean {
  if (e instanceof ServiceError) return e.kind === 'timeout';
  if (e?.code === 'ECONNABORTED' || e?.code === 'ETIMEDOUT' || e?.code === 'ERR_NETWORK' || e?.code === 'SIMULATED') return true;
  if (e?.code === 'API_PAYLOAD_ERROR') return false;   // la app respondió con un aviso (datos, permisos)
  if (!e?.response) return true;                          // no hubo respuesta
  const st = Number(e.response.status) || 0;
  return st === 429 || (st >= 500 && st !== 501);
}

function isTimeout(e: any): boolean {
  return (e instanceof ServiceError && e.kind === 'timeout') || e?.code === 'ECONNABORTED' || e?.code === 'ETIMEDOUT';
}

function seconds(ms: number): string {
  return `${+(ms / 1000).toFixed(1)} s`;
}

// ---------- Servicio alternativo del catálogo ----------
const BACKUP_KEY = 'la_obra_catalogo_respaldo_v1';

/** Servicio alternativo: atiende la misma solicitud ("products/index.php") con la última respuesta correcta. */
@Injectable({ providedIn: 'root' })
export class CatalogoRespaldoService {
  guardar(data: any) {
    try {
      if (data && Array.isArray(data.products)) localStorage.setItem(BACKUP_KEY, JSON.stringify({ savedAt: Date.now(), data }));
    } catch {
      /* sin espacio: se queda la copia anterior */
    }
  }

  info(): { savedAt: number; count: number } | null {
    try {
      const b = JSON.parse(localStorage.getItem(BACKUP_KEY) || 'null');
      return b ? { savedAt: b.savedAt, count: b.data?.products?.length ?? 0 } : null;
    } catch {
      return null;
    }
  }

  async obtener(): Promise<any> {
    // Otro servicio (no depende de internet ni de Supabase). Para probar que fallen los dos,
    // en "Servicios" se puede borrar la copia de respaldo.
    await sleep(120);
    const b = JSON.parse(localStorage.getItem(BACKUP_KEY) || 'null');
    if (!b?.data?.products) throw new Error('Sin copia de respaldo');
    return { ...b.data, _respaldo: { savedAt: b.savedAt }, message: 'Catálogo de respaldo' };
  }

  borrar() {
    localStorage.removeItem(BACKUP_KEY);
  }
}

@Injectable({ providedIn: 'root' })
export class ResilienceService {
  stats: Record<ServiceId, ServiceStats> = Object.fromEntries(SERVICES.map(s => [s.id, emptyStats()])) as any;
  events: ServiceEvent[] = [];
  /** Último aviso para la persona (lo muestra la pantalla que hizo la petición o un toast) */
  notice: ((text: string, kind: 'info' | 'error') => void) | null = null;
  /** Mientras reintenta: "Reintentando pedidos en curso (2 de 3)…" */
  retrying: Partial<Record<ServiceId, string>> = {};

  private saveTimer: any = null;

  constructor(private render: RenderService, private respaldo: CatalogoRespaldoService) {
    try {
      const saved = JSON.parse(localStorage.getItem(STATS_KEY) || 'null');
      if (saved?.stats) for (const s of SERVICES) if (saved.stats[s.id]) this.stats[s.id] = { ...emptyStats(), ...saved.stats[s.id] };
      if (Array.isArray(saved?.events)) this.events = saved.events.slice(0, MAX_EVENTS);
    } catch {}
  }

  def(id: ServiceId): ServiceDef {
    return SERVICES.find(s => s.id === id)!;
  }

  serviceFor(path: string): ServiceDef | null {
    const p = String(path || '').replace(/^\/+/, '').split('?')[0];
    return SERVICES.find(s => s.match?.test(p)) ?? null;
  }

  // ---------- Simulación (para la demostración) ----------
  simulation(id: ServiceId): Simulation {
    try {
      const all = JSON.parse(localStorage.getItem(SIM_KEY) || '{}');
      const s = all[id];
      if (!s || Date.now() > s.until) return 'none';
      return s.mode as Simulation;
    } catch {
      return 'none';
    }
  }

  simulationLeft(id: ServiceId): number {
    try {
      const s = JSON.parse(localStorage.getItem(SIM_KEY) || '{}')[id];
      return s ? Math.max(0, Math.ceil((s.until - Date.now()) / 60000)) : 0;
    } catch {
      return 0;
    }
  }

  setSimulation(id: ServiceId, mode: Simulation) {
    let all: any = {};
    try {
      all = JSON.parse(localStorage.getItem(SIM_KEY) || '{}') || {};
    } catch {}
    if (mode === 'none') delete all[id];
    else all[id] = { mode, until: Date.now() + SIM_MINUTES * 60000 };
    localStorage.setItem(SIM_KEY, JSON.stringify(all));
    this.log(id, mode === 'none' ? 'Simulación apagada' : `Simulación: ${simLabel(mode)} (${SIM_MINUTES} min)`, 'info');
  }

  // ---------- La parte importante ----------
  /**
   * Ejecuta la petición de un servicio con su política.
   * request(timeoutMs) debe hacer la petición real; recibe el tiempo máximo para pasarlo a axios.
   */
  async run<T>(path: string, method: string, request: (timeoutMs: number, signal: AbortSignal) => Promise<T>): Promise<T> {
    const def = this.serviceFor(path);
    if (!def) return request(DEFAULT_TIMEOUT_MS, new AbortController().signal);

    const isRead = method.toUpperCase() === 'GET';
    const timeoutMs = def.timeoutMs ?? DEFAULT_TIMEOUT_MS;
    const maxRetries = isRead ? def.retries : 0;   // escribir (cobrar, guardar) nunca se reintenta solo
    const sim = this.simulation(def.id);
    const started = performance.now();
    let attempt = 0;
    let lastError: any = null;

    while (attempt <= maxRetries) {
      attempt++;
      try {
        const data = await this.attempt(def, timeoutMs, sim, attempt, request);
        const ms = performance.now() - started;
        delete this.retrying[def.id];
        if (def.id === 'catalogo') this.respaldo.guardar(data);
        if (attempt > 1) {
          this.record(def.id, 'retry-ok', ms, attempt);
          this.log(def.id, `Funcionó en el reintento ${attempt - 1} de ${maxRetries} (${seconds(ms)})`, 'warn');
        } else {
          this.record(def.id, 'ok', ms, attempt);
        }
        return data;
      } catch (e: any) {
        lastError = e;
        // Errores de la app (datos inválidos, sin permiso): no se reintentan ni se cambian por otro servicio
        if (!isTransient(e)) {
          delete this.retrying[def.id];
          this.record(def.id, 'rejected', performance.now() - started, attempt);
          throw e;
        }
        if (isTimeout(e)) this.log(def.id, `Tiempo agotado: no respondió en ${seconds(timeoutMs)}${attempt > 1 ? ` (reintento ${attempt - 1})` : ''}`, 'bad');
        else this.log(def.id, `Falló${attempt > 1 ? ` el reintento ${attempt - 1}` : ''}: ${e?.code === 'SIMULATED' ? 'falla simulada' : 'sin respuesta del servidor'}`, 'bad');
        if (attempt <= maxRetries) {
          const wait = BACKOFF_MS * 2 ** (attempt - 1);
          this.stats[def.id].retries++;
          this.retrying[def.id] = `Reintentando ${def.name.toLowerCase()} (${attempt} de ${maxRetries})…`;
          this.log(def.id, `Reintento ${attempt} de ${maxRetries} en ${seconds(wait)}`, 'warn');
          this.render.schedule();
          await sleep(wait);
        }
      }
    }
    delete this.retrying[def.id];

    // Callback: el principal falló → servicio alternativo
    if (def.id === 'catalogo') {
      try {
        const data: any = await this.respaldo.obtener();
        const ms = performance.now() - started;
        this.record(def.id, 'fallback', ms, attempt);
        const when = new Intl.DateTimeFormat('es-MX', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }).format(new Date(data._respaldo.savedAt)).replace(/\.$/, '');
        this.log(def.id, `El principal falló: respondió el catálogo de respaldo (copia del ${when})`, 'warn');
        this.notice?.(`El catálogo no respondió; se muestra la copia guardada del ${when}. Los precios pueden no estar al día.`, 'info');
        return data as T;
      } catch {
        this.log(def.id, 'También falló el servicio alternativo (no hay copia de respaldo)', 'bad');
        this.record(def.id, isTimeout(lastError) ? 'timeout' : 'error', performance.now() - started, attempt);
        throw new ServiceError('No se pudo cargar el catálogo de productos ni su copia de respaldo. Revisa tu conexión e inténtalo de nuevo en un momento.', 'unavailable', def.id);
      }
    }

    const ms = performance.now() - started;
    if (isTimeout(lastError)) {
      this.record(def.id, 'timeout', ms, attempt);
      throw new ServiceError(
        maxRetries
          ? `${def.name} no respondió después de ${maxRetries} reintentos. Revisa tu conexión; se volverá a intentar en un momento.`
          : `${def.name} tardó más de ${seconds(timeoutMs)} en responder. Revisa tu conexión e inténtalo de nuevo.`,
        maxRetries ? 'retries' : 'timeout', def.id);
    }
    this.record(def.id, 'error', ms, attempt);
    throw new ServiceError(
      maxRetries
        ? `${def.name} no está disponible por ahora (se intentó ${maxRetries + 1} veces). Inténtalo de nuevo en un momento.`
        : `${def.name} no está disponible por ahora. Revisa tu conexión e inténtalo de nuevo.`,
      'unavailable', def.id);
  }

  // Un intento, con su tiempo máximo. Si se pasa, se cancela la petición (AbortController) y se deja de esperar.
  private async attempt<T>(def: ServiceDef, timeoutMs: number, sim: Simulation, attempt: number,
                           request: (timeoutMs: number, signal: AbortSignal) => Promise<T>): Promise<T> {
    const ctrl = new AbortController();
    let timer: any;
    const timeout = new Promise<never>((_, reject) => {
      timer = setTimeout(() => {
        ctrl.abort();
        reject(new ServiceError(`${def.name} tardó demasiado`, 'timeout', def.id));
      }, timeoutMs);
    });
    const work = (async () => {
      if (sim === 'slow') await sleep(timeoutMs + 3000);                 // nunca llega a tiempo
      if (sim === 'down') throw Object.assign(new Error('Falla simulada'), { code: 'SIMULATED' });
      if (sim === 'flaky' && attempt <= 2) throw Object.assign(new Error('Falla simulada'), { code: 'SIMULATED' });
      return request(timeoutMs + 1000, ctrl.signal);                     // axios también tiene su límite, un poco mayor
    })();
    try {
      return await Promise.race([work, timeout]);
    } finally {
      clearTimeout(timer);
      work.catch(() => {});   // si se dejó de esperar, su error ya no importa
    }
  }

  // ---------- Medición ----------
  record(id: ServiceId, outcome: Outcome, ms: number, attempts = 1) {
    const s = this.stats[id];
    s.calls++;
    s.totalMs += ms;
    s.lastAt = Date.now();
    s.lastOutcome = outcome;
    if (outcome === 'ok' || outcome === 'retry-ok' || outcome === 'rejected') s.ok++;
    if (outcome === 'retry-ok') s.retryWins++;
    if (outcome === 'fallback') s.fallbacks++;
    if (outcome === 'timeout') s.timeouts++;
    if (outcome === 'timeout' || outcome === 'error') s.failed++;
    s.samples = [...s.samples, { at: Date.now(), ms: Math.round(ms), outcome, attempts }].slice(-MAX_SAMPLES);
    this.persist();
  }

  log(id: ServiceId, text: string, kind: ServiceEvent['kind']) {
    this.events = [{ at: Date.now(), service: id, text, kind }, ...this.events].slice(0, MAX_EVENTS);
    this.persist();
  }

  reset(id?: ServiceId) {
    if (id) {
      this.stats[id] = emptyStats();
      this.events = this.events.filter(e => e.service !== id);
    } else {
      for (const s of SERVICES) this.stats[s.id] = emptyStats();
      this.events = [];
    }
    this.persist();
  }

  private persist() {
    this.render.schedule();
    clearTimeout(this.saveTimer);
    this.saveTimer = setTimeout(() => {
      try {
        localStorage.setItem(STATS_KEY, JSON.stringify({ stats: this.stats, events: this.events }));
      } catch {}
    }, 400);
  }
}

export function simLabel(m: Simulation): string {
  return m === 'slow' ? 'lento (no responde a tiempo)' : m === 'flaky' ? 'falla temporal (fallan los 2 primeros intentos)'
    : m === 'down' ? 'caído (falla siempre)' : 'sin simulación';
}
