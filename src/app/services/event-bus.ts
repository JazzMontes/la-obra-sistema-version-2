// RabbitMQ (tarea de la escuela): cuando se crea un pedido ("solicitud de servicio") la app avisa al
// puente de mensajes (servicios/rabbitmq/publicador.js), que lo pone en la cola "solicitudes_servicio".
// Otro proceso (servicios/rabbitmq/notificador.js) lo toma de la cola y genera una notificación, que
// vuelve por la cola "notificaciones". La app la recoge aquí y la muestra.
//
//   App ──POST /solicitudes──▶ publicador ──▶ [cola solicitudes_servicio] ──▶ notificador
//   App ◀──GET /notificaciones── publicador ◀── [cola notificaciones] ◀────────────┘
//
// Es opcional: si el puente no está encendido, la venta se guarda igual (solo se anota en "Servicios").
import { Injectable } from '@angular/core';
import { ResilienceService } from './resilience';
import { RenderService } from './render';
import { UiService } from './ui';

const CONF_KEY = 'la_obra_rabbitmq_v1';
const POLL_MS = 4000;

export interface BusNotification { id: number; texto: string; pedido_id?: number; creada: string; procesada_por?: string; }

@Injectable({ providedIn: 'root' })
export class EventBusService {
  url = 'http://localhost:3001';
  enabled = false;
  status: 'off' | 'connecting' | 'online' | 'offline' = 'off';
  rabbit: { conectado: boolean; colas?: any } | null = null;
  notifications: BusNotification[] = [];
  published = 0;
  private lastId = 0;
  private timer: any = null;

  constructor(private resilience: ResilienceService, private render: RenderService, private ui: UiService) {
    try {
      const c = JSON.parse(localStorage.getItem(CONF_KEY) || '{}');
      if (c.url) this.url = String(c.url);
      this.enabled = !!c.enabled;
      this.published = Number(c.published) || 0;
    } catch {}
  }

  private save() {
    try {
      localStorage.setItem(CONF_KEY, JSON.stringify({ url: this.url, enabled: this.enabled, published: this.published }));
    } catch {}
  }

  configure(url: string, enabled: boolean) {
    this.url = String(url || '').trim().replace(/\/+$/, '') || 'http://localhost:3001';
    this.enabled = enabled;
    this.save();
    this.start();
  }

  /** Empieza a escuchar las notificaciones (al abrir la app y al activar RabbitMQ). */
  start() {
    clearInterval(this.timer);
    this.timer = null;
    if (!this.enabled) {
      this.status = 'off';
      this.render.schedule();
      return;
    }
    this.status = 'connecting';
    void this.poll(true);
    this.timer = setInterval(() => void this.poll(false), POLL_MS);
  }

  private async fetchJson(path: string, init: RequestInit = {}, timeoutMs = 3000): Promise<any> {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), timeoutMs);
    try {
      const r = await fetch(this.url + path, { ...init, signal: ctrl.signal, headers: { 'Content-Type': 'application/json', ...(init.headers || {}) } });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      return await r.json();
    } finally {
      clearTimeout(t);
    }
  }

  // Trae las notificaciones nuevas que generó el otro proceso
  private async poll(first: boolean) {
    try {
      const r = await this.fetchJson(`/notificaciones?desde=${this.lastId}`);
      this.rabbit = r.rabbitmq ?? null;
      this.status = 'online';
      const nuevas: BusNotification[] = r.notificaciones ?? [];
      for (const n of nuevas) {
        this.lastId = Math.max(this.lastId, Number(n.id) || 0);
        if (!first) {
          this.ui.info('🔔 ' + n.texto);
          this.resilience.log('rabbitmq', 'Notificación recibida: ' + n.texto, 'ok');
        }
      }
      if (nuevas.length) this.notifications = [...nuevas.reverse(), ...this.notifications].slice(0, 30);
    } catch {
      if (this.status !== 'offline') this.resilience.log('rabbitmq', 'El puente de mensajes no responde (¿está encendido?)', 'bad');
      this.status = 'offline';
      this.rabbit = null;
    }
    this.render.schedule();
  }

  /**
   * Publica "se creó una solicitud de servicio" (un pedido). No detiene la venta si falla:
   * tiene su propio tiempo máximo (3 s) y el resultado se anota en el dashboard de RabbitMQ.
   */
  async publishOrder(order: any, items: { name: string; quantity: number }[], user?: string) {
    if (!this.enabled) return;
    const t0 = performance.now();
    const mensaje = {
      tipo: 'solicitud.creada',
      pedido: {
        id: order?.id ?? null,
        total: Number(order?.total) || 0,
        cliente: order?.customer_name || null,
        pago: order?.payment_status || null,
        productos: items.map(i => ({ nombre: i.name, cantidad: i.quantity })),
      },
      usuario: user || null,
      creado: new Date().toISOString(),
    };
    try {
      const r = await this.fetchJson('/solicitudes', { method: 'POST', body: JSON.stringify(mensaje) }, this.resilience.def('rabbitmq').timeoutMs ?? 3000);
      this.published++;
      this.save();
      this.resilience.record('rabbitmq', 'ok', performance.now() - t0);
      this.resilience.log('rabbitmq', `Mensaje publicado en la cola "${r.cola || 'solicitudes_servicio'}": pedido #${mensaje.pedido.id}`, 'ok');
    } catch (e: any) {
      const timeout = e?.name === 'AbortError';
      this.resilience.record('rabbitmq', timeout ? 'timeout' : 'error', performance.now() - t0);
      this.resilience.log('rabbitmq', timeout ? 'El puente de mensajes tardó más de 3 s; la venta sí se guardó' : 'No se pudo publicar el mensaje; la venta sí se guardó', 'bad');
    }
    this.render.schedule();
  }

  /** Para probar desde "Servicios" sin hacer una venta */
  async publishTest() {
    const id = Math.floor(Date.now() / 1000) % 100000;
    await this.publishOrder({ id, total: 150, customer_name: 'Prueba', payment_status: 'pending' }, [{ name: 'Hamburguesa (prueba)', quantity: 1 }], 'prueba');
  }
}
