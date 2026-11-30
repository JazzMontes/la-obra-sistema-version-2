# Cambios del 30 de noviembre (salsas, cargos extra y reventa)

## Qué correr en Supabase (una sola vez)
SQL Editor → New query → pega **`supabase/21_salsas_extras_reventa.sql`** → Run.

- No borra nada: solo agrega columnas nuevas (opcionales) y actualiza funciones.
- Los pedidos, ventas, recetas, insumos y preferencias que ya tienes se quedan igual.
- La primera vez marca como "lleva salsa" a Macizas, Hotdog 3/4, Inge y Boneless (por nombre o porque su descripción dice "salsa a elegir").
  Si vuelves a correrlo, ya no toca esa marca (respeta lo que cambies a mano).
- `instalar_todo.sql` (y su .zip) ya incluye el 21, por si algún día instalas desde cero.

## Qué cambió en la app
1. **Cargos extra** en la cuenta (punto de venta y editar pedido): qué es y cuánto se cobra. Se suman al total, no van en ningún producto.
2. **Preferencias**: se tocan para quitarlas y se vuelven a tocar para ponerlas (quedan tachadas mientras están quitadas).
3. **Preferencias solo escritas** (ya no salen opciones). En los productos con salsa se elige **BBQ, Búfalo, Mango habanero o Sin salsa** por pieza; no deja cobrar si falta elegirla.
4. **Recetas según la salsa** (Productos → Receta): cada ingrediente va "con cualquier salsa" o "solo con BBQ / Búfalo / Mango habanero / Sin salsa". Al entregar se descuenta lo de la salsa elegida y se ve el costo con cada salsa.
5. **Reventa**: en el producto se ve la diferencia que entra a la caja por cada uno (precio − costo). En el corte de caja aparece cuánto entró por reventa, cuánto repone la compra y cuánto es ganancia.
6. **Fotos de producto a la mitad de alto** (punto de venta y Productos).
7. **Editar pedido**: ahora deja agregar/quitar preferencias (descripciones) a cada producto, cambiar la salsa y los cargos extra.

Archivos nuevos: `src/app/shared/line-prefs.component.ts`, `src/app/shared/extras-editor.component.ts`, `supabase/21_salsas_extras_reventa.sql`.
No se tocaron los archivos de conexión con GitHub Pages ni con Supabase.
