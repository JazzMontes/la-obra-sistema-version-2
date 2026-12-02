# Versiones de servicios · La Obra

La Obra comparte dos servicios con otras apps (consumidores):

| Servicio | Ruta | Versión actual | Versión anterior |
|---|---|---|---|
| Catálogo de productos | `servicio/catalogo.php` | 2 | 1 (se retira el 2027-03-01) |
| Pedidos en curso | `servicio/pedidos.php` | 2 | 1 (se retira el 2027-03-01) |

La app consumidora dice qué versión usa con el parámetro `version`, y su nombre con `consumidor`:

```
servicio/catalogo.php?version=2&consumidor=menu-digital
```

## Reglas de compatibilidad

| La app pide | Qué responde La Obra | Código | En la bitácora |
|---|---|---|---|
| `version=2` | Formato nuevo (versión 2) | 200 | `actual` |
| `version=1` | Formato de siempre + `deprecated: true` + `aviso` | 200 | `anterior` |
| *(no manda versión)* | Versión 1 + `aviso` (las apps viejas nunca mandaban versión) | 200 | `sin_version` |
| `version=3` u otra | Mensaje claro con las versiones que sí existen | 400 | `incompatible` |

Se acepta `2`, `v2`, `V2` o `2.0` como lo mismo.

Las rutas internas de la app (`products/index.php`, `orders/active.php`) **no cambiaron**.

## Cambios de la versión 1 a la 2

### Catálogo de productos

| Versión 1 | Versión 2 | Tipo de cambio |
|---|---|---|
| `products: [...]` | `productos: [...]` | Se renombró |
| `name` | `nombre` | Se renombró |
| — | `descripcion` | Nueva |
| `price: 35` | `precio: { monto: 35, moneda: "MXN", texto: "$35.00" }` | Cambió la estructura |
| `category: "Hotdogs"` | `categoria: { id: 1, nombre: "Hotdogs" }` | Cambió la estructura |
| `available` | `disponible` | Se renombró |
| — | `tipo: "preparado" \| "reventa"` | Nueva |
| — | `salsas: { usa_salsa, max_por_pieza }` | Nueva |
| — | `total` (cuántos productos) | Nueva |

Ejemplo versión 1:
```json
{ "success": true, "deprecated": true,
  "aviso": "Estás usando la versión 1 de \"Catálogo de productos\", que es una versión anterior…",
  "products": [ { "id": 1, "name": "Hotdog sencillo", "price": 35, "category": "Hotdogs", "available": true } ] }
```

Ejemplo versión 2:
```json
{ "success": true, "total": 1,
  "productos": [ { "id": 1, "nombre": "Hotdog sencillo", "descripcion": "Con salsa",
    "categoria": { "id": 1, "nombre": "Hotdogs" },
    "precio": { "monto": 35, "moneda": "MXN", "texto": "$35.00" },
    "disponible": true, "tipo": "preparado",
    "salsas": { "usa_salsa": true, "max_por_pieza": 3 } } ] }
```

### Pedidos en curso

| Versión 1 | Versión 2 | Tipo de cambio |
|---|---|---|
| `orders: [...]` | `pedidos: [...]` | Se renombró |
| `customer_name` | `cliente` | Se renombró |
| `total: 70` | `total: { monto: 70, moneda: "MXN" }` | Cambió la estructura |
| `status: "pendiente de pago"` | `estado: { pago: "pendiente", entrega: "pendiente" }` | Se separó en dos |
| `items: "2x Hotdog, 1x Papas"` (texto) | `productos: [ { nombre, cantidad, precio_unitario, salsas, notas } ]` | De texto a lista |
| — | `modo: "comer aquí" \| "para llevar"` | Nueva |
| — | `creado`, `minutos_esperando` | Nuevas |
| — | `total_pedidos` | Nueva |

## Todas las respuestas correctas traen `api`

```json
"api": { "servicio": "catalogo", "consumidor": "app-vieja",
         "version_pedida": "1", "version_respondida": "1", "version_actual": "2",
         "estado": "anterior", "aviso": "Estás usando la versión 1…",
         "documentacion": "DOCS/API-VERSIONES.md" }
```

## Versión no compatible

```json
HTTP 400
{ "success": false, "codigo": "VERSION_NO_COMPATIBLE",
  "message": "Tu app pidió la versión \"3\" de \"Pedidos en curso\", que no existe. Las versiones disponibles son la 2 (actual) y la 1 (anterior).",
  "versiones_disponibles": ["2", "1"], "version_actual": "2" }
```

## Bitácora

Cada llamada se guarda en la tabla `la_obra_v2.api_version_log`: fecha, servicio, app consumidora,
versión que pidió, versión que se respondió, resultado y mensaje. Se ve en la app en
**Escuela → Versiones de servicios** (o con `servicio/versiones.php`, solo administrador).

## Dónde está en el código

| Qué | Archivo |
|---|---|
| Servicios, versiones, reglas y bitácora | `supabase/23_versiones_servicios.sql` |
| Llamadas desde la app | `src/app/services/api-versions.ts` |
| Pantalla de demostración | `src/app/pages/api-versions/` |
