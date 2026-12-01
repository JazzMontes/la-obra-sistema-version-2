// Servicios (tarea de la escuela): un dashboard por servicio con lo que se midió en este equipo
// (peticiones, tiempos de respuesta, tiempos agotados, reintentos, uso del servicio alternativo)
// y el panel de RabbitMQ. Desde aquí se puede probar cada servicio y simular fallas para demostrar
// el Timeout, el Retry y el Callback (servicio alternativo). La lógica está en services/resilience.ts.
import { ChangeDetectionStrategy, Component, OnDestroy } from '@angular/core';
import { ApiService, errorMessage } from '../../services/api';
import { autoRefresh } from '../../services/render';
import { Memo } from '../../shared/memo';
import {
  CatalogoRespaldoService, DEFAULT_TIMEOUT_MS, Outcome, ResilienceService, SERVICES, Sample, ServiceDef, ServiceId, Simulation, simLabel,
} from '../../services/resilience';
import { EventBusService } from '../../services/event-bus';

interface Bar { x: number; y: number; w: number; h: number; cls: string; label: string; }

const OUTCOME: Record<Outcome, { label: string; cls: string }> = {
  ok: { label: 'Respondió a tiempo', cls: 'ok' },
  'retry-ok': { label: 'Funcionó con reintento', cls: 'retry' },
  fallback: { label: 'Respondió el alternativo', cls: 'fallback' },
  timeout: { label: 'Tiempo agotado', cls: 'bad' },
  error: { label: 'Falló', cls: 'bad' },
  rejected: { label: 'Respondió con aviso', cls: 'ok' },
};

@Component({
  changeDetection: ChangeDetectionStrategy.Default,
  selector: 'app-services',
  templateUrl: 'services.page.html',
  styleUrls: ['services.page.scss'],
  standalone: false,
})
export class ServicesPage implements OnDestroy {
  private readonly refresher = autoRefresh();
  private readonly memo = new Memo();

  readonly services = SERVICES;
  readonly sims: { id: Simulation; label: string }[] = [
    { id: 'none', label: 'Normal' },
    { id: 'slow', label: 'Lento' },
    { id: 'flaky', label: 'Falla temporal' },
    { id: 'down', label: 'Caído' },
  ];
  readonly legend = [
    { cls: 'ok', label: 'A tiempo' },
    { cls: 'retry', label: 'Con reintento' },
    { cls: 'fallback', label: 'Alternativo' },
    { cls: 'bad', label: 'Tiempo agotado / falla' },
  ];

  selected: ServiceId = 'catalogo';
  testing = false;
  testResult: { ok: boolean; text: string } | null = null;
  busUrl = '';
  busEnabled = false;
  private tick: any;

  constructor(
    private api: ApiService,
    public res: ResilienceService,
    public respaldo: CatalogoRespaldoService,
    public bus: EventBusService
  ) {
    this.busUrl = bus.url;
    this.busEnabled = bus.enabled;
    // Para que "hace 5 s" y el tiempo que queda de la simulación se actualicen
    this.tick = setInterval(() => this.refresher.schedule(), 5000);
  }

  ngOnDestroy() {
    clearInterval(this.tick);
  }

  get def(): ServiceDef {
    return this.res.def(this.selected);
  }

  select(id: ServiceId) {
    this.selected = id;
    this.testResult = null;
  }

  stats(id: ServiceId) {
    return this.res.stats[id];
  }

  // ---------- Indicadores ----------
  successRate(id: ServiceId): number | null {
    const s = this.stats(id);
    return s.calls ? Math.round(((s.ok + s.fallbacks) / s.calls) * 100) : null;
  }

  avgMs(id: ServiceId): number | null {
    const s = this.stats(id);
    return s.calls ? Math.round(s.totalMs / s.calls) : null;
  }

  limitMs(id: ServiceId): number {
    return this.res.def(id).timeoutMs ?? DEFAULT_TIMEOUT_MS;
  }

  // Estado general del servicio (con texto: nunca solo color)
  status(id: ServiceId): { label: string; cls: string } {
    const s = this.stats(id);
    if (id === 'rabbitmq' && this.bus.enabled) {
      if (this.bus.status === 'online') return this.bus.rabbit?.conectado === false ? { label: 'Sin RabbitMQ', cls: 'bad' } : { label: 'Conectado', cls: 'ok' };
      if (this.bus.status === 'offline') return { label: 'Puente apagado', cls: 'bad' };
    }
    if (!s.calls) return { label: 'Sin datos', cls: 'none' };
    if (s.lastOutcome === 'timeout' || s.lastOutcome === 'error') return { label: 'Con fallas', cls: 'bad' };
    if (s.lastOutcome === 'fallback') return { label: 'Usando alternativo', cls: 'warn' };
    if (s.lastOutcome === 'retry-ok') return { label: 'Recuperado', cls: 'warn' };
    const avg = this.avgMs(id) ?? 0;
    if (avg > this.limitMs(id) * 0.6) return { label: 'Lento', cls: 'warn' };
    return { label: 'Funcionando', cls: 'ok' };
  }

  outcomeLabel(o: Outcome | null): string {
    return o ? OUTCOME[o].label : '—';
  }

  // ---------- Gráfica: tiempo de respuesta de las últimas peticiones ----------
  readonly chartW = 600;
  readonly chartH = 160;

  get chart(): { bars: Bar[]; limitY: number; maxLabel: string; limitLabel: string; showMax: boolean } {
    const s = this.stats(this.selected);
    return this.memo.get('chart:' + this.selected, [s.samples], () => {
      const limit = this.limitMs(this.selected);
      const max = Math.max(limit * 1.15, ...s.samples.map(x => x.ms), 1);
      const n = 40;
      const slot = this.chartW / n;
      const w = Math.max(4, slot - 2);   // 2 px de separación entre barras
      const bars = s.samples.map((x: Sample, i: number) => {
        const h = Math.max(3, (Math.min(x.ms, max) / max) * (this.chartH - 8));
        const o = OUTCOME[x.outcome];
        const when = new Intl.DateTimeFormat('es-MX', { hour: '2-digit', minute: '2-digit', second: '2-digit' }).format(new Date(x.at));
        return {
          x: (n - s.samples.length + i) * slot + 1, y: this.chartH - h, w, h, cls: o.cls,
          label: `${when} · ${(x.ms / 1000).toFixed(2)} s · ${o.label}${x.attempts > 1 ? ` · ${x.attempts} intentos` : ''}`,
        };
      });
      const limitY = this.chartH - (limit / max) * (this.chartH - 8);
      return {
        bars,
        limitY,
        showMax: limitY > 30,   // si la línea del límite queda arriba, no se encima con la etiqueta del máximo
        maxLabel: `${(max / 1000).toFixed(1)} s`,
        limitLabel: `máx. ${(limit / 1000).toFixed(0)} s`,
      };
    });
  }

  get events() {
    return this.memo.get('ev:' + this.selected, [this.res.events], () => this.res.events.filter(e => e.service === this.selected).slice(0, 15));
  }

  ago(at: number | null): string {
    if (!at) return 'nunca';
    const s = Math.round((Date.now() - at) / 1000);
    if (s < 60) return `hace ${s} s`;
    if (s < 3600) return `hace ${Math.round(s / 60)} min`;
    return new Intl.DateTimeFormat('es-MX', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }).format(new Date(at));
  }

  // La hora que manda el notificador viene en UTC ("…Z"): se muestra en la hora de este equipo
  isoTime(iso: string): string {
    const d = new Date(iso);
    return isNaN(d.getTime()) ? '' : this.time(d.getTime());
  }

  time(at: number): string {
    return new Intl.DateTimeFormat('es-MX', { hour: '2-digit', minute: '2-digit', second: '2-digit' }).format(new Date(at));
  }

  // ---------- Pruebas ----------
  get canSimulate(): boolean {
    return this.selected === 'catalogo' || this.selected === 'pedidos' || this.selected === 'corte';
  }

  simulation(): Simulation {
    return this.res.simulation(this.selected);
  }

  setSim(m: Simulation) {
    this.res.setSimulation(this.selected, m);
    this.testResult = null;
  }

  simText(): string {
    return simLabel(this.simulation());
  }

  async test() {
    const path = this.def.testPath;
    if (!path || this.testing) return;
    this.testing = true;
    this.testResult = null;
    const t0 = performance.now();
    try {
      const r: any = await this.api.get(path);
      const secs = ((performance.now() - t0) / 1000).toFixed(2);
      this.testResult = r?._respaldo
        ? { ok: true, text: `El principal falló; respondió el servicio alternativo (catálogo de respaldo, ${r.products?.length ?? 0} productos) en ${secs} s.` }
        : this.res.stats[this.selected].lastOutcome === 'retry-ok'
          ? { ok: true, text: `Falló al principio y respondió gracias a los reintentos automáticos (${this.res.stats[this.selected].samples.at(-1)?.attempts ?? 2} intentos, ${secs} s).` }
          : { ok: true, text: `Respondió correctamente en ${secs} s.` };
    } catch (e) {
      // Mensaje controlado (el mismo que vería quien usa la app)
      this.testResult = { ok: false, text: errorMessage(e, 'El servicio no está disponible por ahora.') };
    } finally {
      this.testing = false;
    }
  }

  clearBackup() {
    this.respaldo.borrar();
    this.res.log('catalogo', 'Se borró la copia de respaldo (para probar que fallen los dos servicios)', 'info');
  }

  reset() {
    this.res.reset(this.selected);
    this.testResult = null;
  }

  // ---------- RabbitMQ ----------
  saveBus() {
    this.bus.configure(this.busUrl, this.busEnabled);
  }

  busStatusText(): string {
    if (!this.bus.enabled) return 'Apagado en este equipo';
    if (this.bus.status === 'connecting') return 'Conectando…';
    if (this.bus.status === 'offline') return 'El puente de mensajes no responde. ¿Corriste "npm start" en servicios/rabbitmq?';
    return this.bus.rabbit?.conectado === false ? 'El puente responde, pero no está conectado a RabbitMQ' : 'Conectado a RabbitMQ';
  }

  queueCount(name: string): number | null {
    const q = this.bus.rabbit?.colas?.[name];
    return q === undefined || q === null ? null : Number(q);
  }
}
