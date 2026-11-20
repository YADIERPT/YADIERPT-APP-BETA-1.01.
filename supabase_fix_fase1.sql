-- ==============================================================================
-- PLANTEAPP POS - SCRIPT DE INFRAESTRUCTURA Y SANEAMIENTO FASE 1 (SUPABASE)
-- 100% IDEMPOTENTE: Seguro de ejecutar múltiples veces sin errores.
-- ==============================================================================

-- ------------------------------------------------------------------------------
-- 1. TABLA: colaboradores (Agregar columna clave y columnas complementarias)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.colaboradores (
    uuid TEXT PRIMARY KEY,
    codigo_local TEXT,
    nombre TEXT NOT NULL,
    clave TEXT,
    rol TEXT DEFAULT 'empleado',
    auth_user_id TEXT,
    email TEXT,
    activo BOOLEAN DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

ALTER TABLE IF EXISTS public.colaboradores 
    ADD COLUMN IF NOT EXISTS clave TEXT,
    ADD COLUMN IF NOT EXISTS codigo_local TEXT,
    ADD COLUMN IF NOT EXISTS rol TEXT DEFAULT 'empleado',
    ADD COLUMN IF NOT EXISTS auth_user_id TEXT,
    ADD COLUMN IF NOT EXISTS email TEXT,
    ADD COLUMN IF NOT EXISTS activo BOOLEAN DEFAULT true,
    ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_colaboradores_codigo_local 
    ON public.colaboradores(codigo_local);

-- ------------------------------------------------------------------------------
-- 2. TABLA: cortes_caja (Creación con columnas exactas de SyncService)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.cortes_caja (
    uuid TEXT PRIMARY KEY,
    codigo_local TEXT,
    colaborador_uuid TEXT,
    dispositivo_id TEXT DEFAULT 'pos-tablet',
    monto_apertura NUMERIC(12,2) DEFAULT 0.0,
    monto_ventas_efectivo NUMERIC(12,2) DEFAULT 0.0,
    monto_abonos_efectivo NUMERIC(12,2) DEFAULT 0.0,
    monto_egresos NUMERIC(12,2) DEFAULT 0.0,
    monto_esperado NUMERIC(12,2) DEFAULT 0.0,
    monto_real NUMERIC(12,2) DEFAULT 0.0,
    diferencia NUMERIC(12,2) DEFAULT 0.0,
    estado TEXT DEFAULT 'ABIERTA',
    notas TEXT DEFAULT '',
    fecha_apertura TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    fecha_cierre TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_cortes_caja_colaborador 
    ON public.cortes_caja(colaborador_uuid);

CREATE INDEX IF NOT EXISTS idx_cortes_caja_fecha 
    ON public.cortes_caja(fecha_apertura);

-- ------------------------------------------------------------------------------
-- 3. TABLA: transacciones (Creación con columnas exactas de SyncService)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.transacciones (
    uuid TEXT PRIMARY KEY,
    tipo TEXT NOT NULL DEFAULT 'ingreso',
    monto NUMERIC(12,2) NOT NULL DEFAULT 0.0,
    concepto TEXT,
    descripcion TEXT,
    fecha TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    is_synced INTEGER DEFAULT 1,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_transacciones_fecha 
    ON public.transacciones(fecha);

-- ------------------------------------------------------------------------------
-- 4. POLÍTICAS RLS (Row Level Security) PERMISIVAS (anon + authenticated)
-- ------------------------------------------------------------------------------
-- Limpia políticas anteriores que bloqueaban con error 42501 y asigna acceso total.
DO $$
DECLARE
    r RECORD;
    t text;
    tablas_alvo text[] := ARRAY[
        'colaboradores',
        'productos',
        'ventas',
        'articulos_venta',
        'deudores',
        'abonos_venta',
        'cortes_caja',
        'transacciones',
        'movimientos_inventario'
    ];
BEGIN
    -- 1. Eliminar cualquier política previa en estas tablas para evitar conflictos
    FOR r IN 
        SELECT schemaname, tablename, policyname 
        FROM pg_policies 
        WHERE schemaname = 'public' 
          AND tablename = ANY(tablas_alvo)
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
    END LOOP;

    -- 2. Habilitar RLS y crear la política universal permisiva
    FOREACH t IN ARRAY tablas_alvo
    LOOP
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format(
            'CREATE POLICY %I ON public.%I FOR ALL TO anon, authenticated USING (true) WITH CHECK (true)',
            'Permitir todo a anon y authenticated en ' || t,
            t
        );
    END LOOP;
END $$;

-- ------------------------------------------------------------------------------
-- 5. BUCKET DE SUPABASE STORAGE Y POLÍTICAS RLS PARA IMÁGENES ('productos')
-- ------------------------------------------------------------------------------
-- Insertar o actualizar el bucket público 'productos'
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'productos',
    'productos',
    true,
    52428800, -- Límite de 50 MB por imagen
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/jpg']
)
ON CONFLICT (id) DO UPDATE 
SET public = true;

-- Habilitar RLS en storage.objects
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

-- Limpiar políticas previas en storage.objects asociadas al bucket productos
DROP POLICY IF EXISTS "Permitir lectura publica productos bucket" ON storage.objects;
DROP POLICY IF EXISTS "Permitir subida productos bucket" ON storage.objects;
DROP POLICY IF EXISTS "Permitir actualizacion productos bucket" ON storage.objects;
DROP POLICY IF EXISTS "Permitir borrado productos bucket" ON storage.objects;

-- Crear políticas permisivas para storage.objects
CREATE POLICY "Permitir lectura publica productos bucket"
ON storage.objects FOR SELECT
TO anon, authenticated
USING (bucket_id = 'productos');

CREATE POLICY "Permitir subida productos bucket"
ON storage.objects FOR INSERT
TO anon, authenticated
WITH CHECK (bucket_id = 'productos');

CREATE POLICY "Permitir actualizacion productos bucket"
ON storage.objects FOR UPDATE
TO anon, authenticated
USING (bucket_id = 'productos')
WITH CHECK (bucket_id = 'productos');

CREATE POLICY "Permitir borrado productos bucket"
ON storage.objects FOR DELETE
TO anon, authenticated
USING (bucket_id = 'productos');

-- ------------------------------------------------------------------------------
-- 6. HABILITAR SUPABASE REALTIME REACTIVO PARA DISPOSITIVOS MÓVILES
-- ------------------------------------------------------------------------------
-- REPLICA IDENTITY FULL permite que el evento WebSocket incluya todos los datos
ALTER TABLE public.productos REPLICA IDENTITY FULL;
ALTER TABLE public.ventas REPLICA IDENTITY FULL;
ALTER TABLE public.articulos_venta REPLICA IDENTITY FULL;
ALTER TABLE public.movimientos_inventario REPLICA IDENTITY FULL;
ALTER TABLE public.colaboradores REPLICA IDENTITY FULL;
ALTER TABLE public.cortes_caja REPLICA IDENTITY FULL;
ALTER TABLE public.transacciones REPLICA IDENTITY FULL;
ALTER TABLE public.deudores REPLICA IDENTITY FULL;
ALTER TABLE public.abonos_venta REPLICA IDENTITY FULL;

-- Agregar tablas a la publicación de Realtime de forma idempotente
DO $$
DECLARE
    t text;
    tablas_realtime text[] := ARRAY[
        'productos',
        'ventas',
        'articulos_venta',
        'movimientos_inventario',
        'colaboradores',
        'cortes_caja',
        'transacciones',
        'deudores',
        'abonos_venta'
    ];
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
        CREATE PUBLICATION supabase_realtime;
    END IF;

    FOREACH t IN ARRAY tablas_realtime
    LOOP
        IF NOT EXISTS (
            SELECT 1 
            FROM pg_publication_tables 
            WHERE pubname = 'supabase_realtime' 
              AND schemaname = 'public' 
              AND tablename = t
        ) THEN
            BEGIN
                EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
            EXCEPTION WHEN OTHERS THEN
                RAISE NOTICE 'Tabla % ya forma parte de supabase_realtime o advertencia: %', t, SQLERRM;
            END;
        END IF;
    END LOOP;
END $$;
