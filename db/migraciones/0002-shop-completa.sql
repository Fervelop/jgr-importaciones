-- Migración: shop pasa a ser una tienda completa (se ejecuta UNA sola vez, ANTES de publicar el código nuevo).
--   npm run db:migrar:shop2
-- Haz antes un respaldo:  npx wrangler d1 export jgr-db --remote --output=respaldo-antes-de-shop.sql
--
-- Qué hace (no borra productos, precios, pedidos ni textos de JGR):
--   1. Las categorías pasan a ser de una tienda (columna store). Así shop puede tener las suyas
--      con los mismos nombres y direcciones (por ejemplo /categoria/tecnologia) sin chocar con JGR.
--   2. Los productos pasan a ser de una tienda (columna store). Los que ya existen quedan en JGR.
--   3. Los productos de JGR que shop vende (los que tienen precio en shop) ganan categoría de shop,
--      destacado y orden propios.
--   4. Shop recibe una copia de las categorías de JGR y de todos los ajustes de JGR (logo, colores,
--      inicio, textos, pagos, redes...), con su propio WhatsApp. Desde ahí cada tienda cambia lo suyo.
-- Si la vuelves a ejecutar, falla en la primera línea con "duplicate column name: store":
-- eso significa que ya estaba aplicada y no cambió nada.

PRAGMA defer_foreign_keys = on;

-- 2 (va primero a propósito: si la migración ya se aplicó, falla aquí sin tocar nada). Productos por tienda.
ALTER TABLE products ADD COLUMN store TEXT NOT NULL DEFAULT 'jgr';
CREATE INDEX IF NOT EXISTS idx_products_store ON products(store, visible, sort_order);

-- 1. Categorías por tienda. SQLite no deja cambiar una restricción UNIQUE, así que se rehace la tabla
--    guardando antes la categoría de cada producto (al borrar la tabla vieja, SQLite las dejaría vacías).
CREATE TABLE categorias_respaldo AS SELECT id, parent_id FROM categories;
CREATE TABLE productos_respaldo AS SELECT id, category_id FROM products;

CREATE TABLE categorias_nueva (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  store TEXT NOT NULL DEFAULT 'jgr',
  parent_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
  slug TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  image TEXT NOT NULL DEFAULT '',
  sort_order INTEGER NOT NULL DEFAULT 0,
  visible INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE (store, slug)
);
INSERT INTO categorias_nueva (id, store, parent_id, slug, name, description, image, sort_order, visible, created_at, updated_at)
  SELECT id, 'jgr', parent_id, slug, name, description, image, sort_order, visible, created_at, updated_at FROM categories;
DROP TABLE categories;
ALTER TABLE categorias_nueva RENAME TO categories;
CREATE INDEX IF NOT EXISTS idx_categories_parent ON categories(parent_id, sort_order);
CREATE INDEX IF NOT EXISTS idx_categories_store ON categories(store, sort_order);

UPDATE categories SET parent_id = (SELECT r.parent_id FROM categorias_respaldo r WHERE r.id = categories.id);
UPDATE products SET category_id = (SELECT r.category_id FROM productos_respaldo r WHERE r.id = products.id);
DROP TABLE categorias_respaldo;
DROP TABLE productos_respaldo;

-- 3. Ajustes propios de shop para los productos de JGR que vende.
ALTER TABLE store_prices ADD COLUMN category_id INTEGER;
ALTER TABLE store_prices ADD COLUMN featured INTEGER NOT NULL DEFAULT 0;
ALTER TABLE store_prices ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;

-- 4a. Copia de las categorías de JGR para shop (mismos nombres, direcciones, imágenes y orden).
INSERT INTO categories (store, parent_id, slug, name, description, image, sort_order, visible)
  SELECT 't2', NULL, slug, name, description, image, sort_order, visible FROM categories WHERE store = 'jgr';
UPDATE categories SET parent_id = (
    SELECT c2.id FROM categories j
      JOIN categories jp ON jp.id = j.parent_id
      JOIN categories c2 ON c2.store = 't2' AND c2.slug = jp.slug
    WHERE j.store = 'jgr' AND j.slug = categories.slug)
  WHERE store = 't2';

-- 4b. Los productos de JGR que ya se venden en shop quedan en la categoría equivalente de shop,
--     con el mismo destacado y orden que tenían en JGR.
UPDATE store_prices SET
  category_id = (SELECT c2.id FROM products p
                   JOIN categories cj ON cj.id = p.category_id
                   JOIN categories c2 ON c2.store = store_prices.store AND c2.slug = cj.slug
                 WHERE p.id = store_prices.product_id),
  featured = COALESCE((SELECT p.featured FROM products p WHERE p.id = store_prices.product_id), 0),
  sort_order = COALESCE((SELECT p.sort_order FROM products p WHERE p.id = store_prices.product_id), 0);

-- 4c. Copia de los ajustes de JGR para shop (clave "t2:seccion"). Lo que shop no tenga, lo sigue tomando de JGR.
INSERT OR IGNORE INTO settings (key, value)
  SELECT 't2:' || key, value FROM settings
  WHERE key IN ('brand','theme','home','store','payments','social','contact','testimonials','faq','legal','seo','analytics');

-- La colección de temporada de shop apunta a la categoría equivalente de shop.
UPDATE settings SET value = json_set(value, '$.seasonalCategoryId', (
    SELECT c2.id FROM categories cj JOIN categories c2 ON c2.store = 't2' AND c2.slug = cj.slug
    WHERE cj.store = 'jgr' AND cj.id = json_extract(settings.value, '$.seasonalCategoryId')))
  WHERE key = 't2:home' AND json_valid(value) AND json_extract(value, '$.seasonalCategoryId') IS NOT NULL;

-- El WhatsApp que ya tenía shop (guardado aparte en "tienda:t2") pasa a sus ajustes de tienda.
UPDATE settings SET value = json_set(value, '$.whatsapp', (
    SELECT json_extract(o.value, '$.whatsapp') FROM settings o WHERE o.key = 'tienda:t2'))
  WHERE key = 't2:store' AND json_valid(value)
    AND COALESCE((SELECT json_extract(o.value, '$.whatsapp') FROM settings o WHERE o.key = 'tienda:t2'), '') != '';
INSERT OR IGNORE INTO settings (key, value)
  SELECT 't2:store', json_object('whatsapp', json_extract(value, '$.whatsapp')) FROM settings
  WHERE key = 'tienda:t2' AND COALESCE(json_extract(value, '$.whatsapp'), '') != '';
