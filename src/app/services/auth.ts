// Gestiona la sesión, el perfil y la contraseña mediante la API.

import { Injectable } from '@angular/core';
import axios from 'axios';
import { ApiConfigService } from './api-config';
import { BillingService } from './billing';

@Injectable({
  providedIn: 'root',
})
export class Auth {

  // Dependencias e inicio
  constructor(private apiConfig: ApiConfigService, private billing: BillingService) {}

  // Obtener dirección de la API
  private get apiUrl(): string {
    return this.apiConfig.getApiUrl();
  }

  // Iniciar sesión
  async login(username: string, password: string) {
    const response = await axios.post(
      `${this.apiUrl}/auth/login.php`,
      {
        username: username.trim(),
        password: password,
      },
      {
        headers: {
          'Content-Type': 'application/json',
        },
      }
    );

    const data = response.data;

    if (data.success && data.token) {
      localStorage.setItem('token', data.token);
      localStorage.setItem('user', JSON.stringify(data.user));
      // Plan y créditos del negocio: el menú y las pantallas los necesitan desde el inicio
      await this.billing.refresh();
    }

    return data;
  }

  // Recuperar contraseña · paso 1: manda un código de 6 dígitos al correo de la cuenta
  async forgotPassword(login: string) {
    const response = await axios.post(`${this.apiUrl}/auth/forgot-password.php`, { login: login.trim() }, {
      headers: { 'Content-Type': 'application/json' },
      timeout: 30000,
    });
    return response.data;
  }

  // Recuperar contraseña · paso 2: con el código se guarda la nueva contraseña
  async resetPassword(login: string, code: string, newPassword: string) {
    const response = await axios.post(`${this.apiUrl}/auth/reset-password.php`, {
      login: login.trim(),
      code: code.trim(),
      new_password: newPassword,
    }, { headers: { 'Content-Type': 'application/json' } });
    return response.data;
  }

  // Registrar usuario
  async register(
    name: string,
    username: string,
    email: string,
    password: string
  ) {
    const response = await axios.post(
      `${this.apiUrl}/auth/register.php`,
      {
        name: name.trim(),
        username: username.trim(),
        email: email.trim(),
        password: password,
      },
      {
        headers: {
          'Content-Type': 'application/json',
        },
      }
    );

    return response.data;
  }

  // Obtener token guardado
  getToken(): string | null {
    return localStorage.getItem('token');
  }

  // Obtener usuario guardado
  getStoredUser() {
    const user = localStorage.getItem('user');

    if (!user) {
      return null;
    }

    // Corrección (auditoría): si el dato guardado se corrompía, JSON.parse lanzaba un error y la
    // app se quedaba en blanco. Ahora se borra la sesión dañada y se regresa null (pide login).
    try {
      return JSON.parse(user);
    } catch {
      localStorage.removeItem('user');
      localStorage.removeItem('token');
      return null;
    }
  }

  // Consultar perfil
  async getMe() {
    const token = this.getToken();

    const response = await axios.get(`${this.apiUrl}/auth/me.php`, {
      headers: {
        Authorization: `Bearer ${token}`,
      },
    });

    const data = response.data;

    if (data.success && data.user) {
      localStorage.setItem('user', JSON.stringify(data.user));
    }

    return data;
  }

  // Actualizar perfil
  async updateProfile(name: string, username: string, email: string) {
    const token = this.getToken();

    const response = await axios.put(
      `${this.apiUrl}/auth/me.php`,
      {
        name: name.trim(),
        username: username.trim(),
        email: email.trim(),
      },
      {
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${token}`,
        },
      }
    );

    const data = response.data;

    if (data.success && data.user) {
      localStorage.setItem('user', JSON.stringify({ ...this.getStoredUser(), ...data.user }));
      window.dispatchEvent(new CustomEvent('la-obra-user-updated'));
    }

    return data;
  }

  // Foto de perfil: data URL (JPEG/PNG/WEBP) para guardarla o null para quitarla
  async setAvatar(dataUrl: string | null) {
    const token = this.getToken();
    const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` };
    const response = dataUrl
      ? await axios.post(`${this.apiUrl}/auth/avatar.php`, { image: dataUrl }, { headers, timeout: 30000 })
      : await axios.delete(`${this.apiUrl}/auth/avatar.php`, { headers });
    const data = response.data;
    if (data.success) {
      const user = this.getStoredUser();
      if (user) {
        user.avatar_path = data.avatar_path ?? null;
        localStorage.setItem('user', JSON.stringify(user));
      }
      // El menú lateral escucha este aviso para cambiar la foto al momento
      window.dispatchEvent(new CustomEvent('la-obra-user-updated'));
    }
    return data;
  }

  // Cambiar contraseña
  async changePassword(currentPassword: string, newPassword: string) {
    const token = this.getToken();

    const response = await axios.patch(
      `${this.apiUrl}/auth/password.php`,
      {
        current_password: currentPassword,
        new_password: newPassword,
      },
      {
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${token}`,
        },
      }
    );

    return response.data;
  }

  // Cerrar sesión
  async logout() {
    const token = this.getToken();

    try {
      const response = await axios.post(
        `${this.apiUrl}/auth/logout.php`,
        {},
        {
          headers: {
            Authorization: `Bearer ${token}`,
          },
        }
      );

      return response.data;
    } finally {
      localStorage.removeItem('token');
      localStorage.removeItem('user');
      this.billing.clear();
    }
  }

  // Comprobar sesión guardada
  isLoggedIn(): boolean {
    return this.getToken() !== null;
  }
}
