// Pruebas de la auditoría del código generado con IA (Vitest: `npx ng test` o `npx vitest run`).
// Cada prueba "E.." reproduce un error encontrado; antes de la corrección fallaba.
import { distanceMeters, toDms } from './geolocation';
import { toBase } from '../shared/units';
import { formatMoney, roundMoney } from '../shared/format.pipes';
import { clasificarHorario } from './context-rules';

describe('Auditoría · regresión', () => {
  it('P01 distancia Haversine Zócalo → Ángel ≈ 3.7 km', () => {
    const d = distanceMeters(19.4326, -99.1332, 19.427, -99.1677);
    expect(d).toBeGreaterThan(3500);
    expect(d).toBeLessThan(3800);
  });
  it('P02 coordenadas en grados, minutos y segundos', () => expect(toDms(19.4326077, true)).toBe(`19°25'57.4" N`));
  it('P04 formato de dinero', () => expect(formatMoney(1234.5)).toBe('$1,234.50'));
  it('P07 unidad con factor', () => expect(toBase({ unit: 'g', units: [{ id: 5, name: 'pieza', factor: 120 }] }, 5, 2)).toBe(240));
});

describe('Auditoría · errores corregidos', () => {
  it('E01 los segundos nunca llegan a 60', () => expect(toDms(19.433332, true)).toBe(`19°26'00.0" N`));
  it('E02 medida sin factor no da NaN', () => expect(Number.isFinite(toBase({ unit: 'g', units: [{ id: 7, name: 'bolsa' }] }, 7, 3))).toBe(true));
  it('E05 sumas de dinero sin error de decimales', () => expect(roundMoney(0.1 + 0.2)).toBe(0.3));
  it('E08 redondeo de centavos', () => expect(roundMoney(1.005)).toBe(1.01));
  it('E07 horario que cruza la medianoche', () => {
    const h = { inicio: '18:00', fin: '02:00' };
    expect(clasificarHorario(new Date(2026, 10, 29, 1, 0), h)).toBe('laboral');
    expect(clasificarHorario(new Date(2026, 10, 29, 10, 0), h)).toBe('fuera');
  });
});
