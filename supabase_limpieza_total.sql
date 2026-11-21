-- ==============================================================================
-- PLANTEAPP POS - SCRIPT DE LIMPIEZA TOTAL Y REINICIO EN SUPABASE
-- 100% SEGURO: Evita el error 'storage.protect_delete()' al desactivar
-- temporalmente la replicación de triggers para esta sesión.
-- ==============================================================================

BEGIN;

-- 1. Desactivar temporalmente triggers y restricciones de FK durante el vaciado
-- (Esto previene llamadas a funciones de storage como storage.protect_delete()
-- y evita conflictos de llaves foráneas o triggers de inventario)
SET session_replication_role = 'replica';

-- 2. Vaciar todas las tablas transaccionales y de catálogo
DELETE FROM public.abonos_venta;
DELETE FROM public.deudores;
DELETE FROM public.articulos_venta;
DELETE FROM public.movimientos_inventario;
DELETE FROM public.transacciones;
DELETE FROM public.cortes_caja;
DELETE FROM public.ventas;
DELETE FROM public.productos;

-- 3. Limpieza de colaboradores: Preservar ÚNICAMENTE al Dueño (VO-4092)
-- Paso A: Si ya existe un Dueño con su PIN hasheado, normalizamos su UUID y código
UPDATE public.colaboradores
SET uuid = '00000000-0000-4000-8000-000000000001',
    codigo_local = 'VO-4092',
    nombre = COALESCE(NULLIF(nombre, ''), 'Admin Vivero'),
    rol = 'dueno',
    activo = true
WHERE codigo_local ILIKE 'VO-4092' 
   OR uuid = '00000000-0000-4000-8000-000000000001';

-- Paso B: Eliminar cualquier colaborador de prueba o duplicado que no sea el Dueño oficial
DELETE FROM public.colaboradores
WHERE uuid != '00000000-0000-4000-8000-000000000001'
  AND (codigo_local IS NULL OR codigo_local NOT ILIKE 'VO-4092');

-- Paso C: Si no existía el registro de Dueño, insertarlo con UUID constante
INSERT INTO public.colaboradores (
    uuid,
    codigo_local,
    nombre,
    rol,
    activo,
    created_at,
    updated_at
)
VALUES (
    '00000000-0000-4000-8000-000000000001',
    'VO-4092',
    'Admin Vivero',
    'dueno',
    true,
    timezone('utc'::text, now()),
    timezone('utc'::text, now())
)
ON CONFLICT (uuid) DO NOTHING;

-- 4. Reactivar el comportamiento normal de triggers y restricciones
SET session_replication_role = 'origin';

COMMIT;

-- ==============================================================================
-- 5. VERIFICACIÓN FINAL (Comprueba que todo esté en 0 y solo 1 dueño)
-- ==============================================================================
SELECT 'productos' AS tabla, count(*) AS registros FROM public.productos
UNION ALL
SELECT 'ventas', count(*) FROM public.ventas
UNION ALL
SELECT 'articulos_venta', count(*) FROM public.articulos_venta
UNION ALL
SELECT 'movimientos_inventario', count(*) FROM public.movimientos_inventario
UNION ALL
SELECT 'deudores', count(*) FROM public.deudores
UNION ALL
SELECT 'abonos_venta', count(*) FROM public.abonos_venta
UNION ALL
SELECT 'cortes_caja', count(*) FROM public.cortes_caja
UNION ALL
SELECT 'transacciones', count(*) FROM public.transacciones
UNION ALL
SELECT 'colaboradores (solo dueño)', count(*) FROM public.colaboradores;
