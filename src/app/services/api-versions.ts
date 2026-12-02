// Versiones de servicios (tarea de la escuela). Llama a los servicios que La Obra comparte con
// otras apps, pidiendo la versión que usaría cada "consumidor":
//   servicio/catalogo.php?version=2&consumidor=app-nueva
//   servicio/pedidos.php?version=1&consumidor=app-vieja
// Quien decide qué responder es Supabase (supabase/23_versiones_servicios.sql); aquí solo se
// pide y se devuelve la respuesta completa, también cuando es 400 (versión no compatible),
// para mostrarla tal cual en la pantalla "Versiones de servicios".
import { Injectable } from '@angular/core';
import axios from 'axios';
import { ApiConfigService } from './api-config';

export type VersionedService = 'catalogo' | 'pedidos';

export interface VersionCall {
  status: number;      // 0 = sin conexión
  body: any;
  ms: number;
}

@Injectable({ providedIn: 'root' })
export class ApiVersionsService {
  constructor(private config: ApiConfigService) {}

  private headers() {
    return { Authorization: `Bearer ${localStorage.getItem('token') ?? ''}` };
  }

  private async send(method: 'get' | 'post', path: string, params?: Record<string, string>): Promise<VersionCall> {
    const t0 = performance.now();
    try {
      const cfg: any = {
        params,
        headers: this.headers(),
        timeout: 15000,
        resilient: true,              // sin la ventana técnica de diagnóstico: la pantalla muestra su propio mensaje
        validateStatus: () => true,   // también queremos ver el 400 de "versión no compatible"
      };
      const url = `${this.config.getApiUrl()}/${path}`;
      const r = method === 'get' ? await axios.get(url, cfg) : await axios.post(url, {}, cfg);
      return { status: r.status, body: r.data, ms: Math.round(performance.now() - t0) };
    } catch {
      return { status: 0, body: { success: false, message: 'Sin conexión con el servidor. Revisa tu internet e intenta otra vez.' }, ms: Math.round(performance.now() - t0) };
    }
  }

  /** version = null: la app consumidora no manda versión (como las apps viejas) */
  call(service: VersionedService, version: string | null, consumer: string): Promise<VersionCall> {
    const params: Record<string, string> = { consumidor: consumer };
    if (version !== null) params['version'] = version;
    return this.send('get', `servicio/${service}.php`, params);
  }

  /** Versiones, cambios y bitácora */
  info(): Promise<VersionCall> {
    return this.send('get', 'servicio/versiones.php');
  }

  clearLog(): Promise<VersionCall> {
    return this.send('post', 'servicio/limpiar-bitacora.php');
  }
}
