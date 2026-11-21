-- ==============================================================================
-- PLANTEAPP POS - SCRIPT DE INFRAESTRUCTURA DE SINCRONIZACIÓN Y MONTOS (SUPABASE)
-- Asegura que todas las columnas de montos, relaciones y artículos existan
-- de forma 100% IDEMPOTENTE (seguro de re-ejecutar en cualquier momento).
-- ==============================================================================

-- 1. TABLA: ventas
CREATE TABLE IF NOT EXISTS public.ventas (
    uuid TEXT PRIMARY KEY,
    folio_local TEXT,
    colaborador_uuid TEXT,
    fecha TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    estado TEXT NOT NULL DEFAULT 'completada',
    forma_pago TEXT DEFAULT 'Efectivo',
    cliente TEXT DEFAULT 'Cliente Mostrador',
    porcentaje_iva NUMERIC(5,2) DEFAULT 0.16,
    aplicar_iva BOOLEAN DEFAULT true,
    monto_pagado NUMERIC(12,2) DEFAULT 0.0,
    total NUMERIC(12,2) DEFAULT 0.0,
    notas TEXT DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

ALTER TABLE IF EXISTS public.ventas
    ADD COLUMN IF NOT EXISTS folio_local TEXT,
    ADD COLUMN IF NOT EXISTS colaborador_uuid TEXT,
    ADD COLUMN IF NOT EXISTS forma_pago TEXT DEFAULT 'Efectivo',
    ADD COLUMN IF NOT EXISTS cliente TEXT DEFAULT 'Cliente Mostrador',
    ADD COLUMN IF NOT EXISTS porcentaje_iva NUMERIC(5,2) DEFAULT 0.16,
    ADD COLUMN IF NOT EXISTS aplicar_iva BOOLEAN DEFAULT true,
    ADD COLUMN IF NOT EXISTS monto_pagado NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS total NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS notas TEXT DEFAULT '',
    ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_ventas_uuid ON public.ventas(uuid);
CREATE INDEX IF NOT EXISTS idx_ventas_fecha ON public.ventas(fecha);
CREATE INDEX IF NOT EXISTS idx_ventas_estado ON public.ventas(estado);

-- 2. TABLA: articulos_venta
CREATE TABLE IF NOT EXISTS public.articulos_venta (
    uuid TEXT PRIMARY KEY,
    venta_uuid TEXT NOT NULL,
    venta_id TEXT,
    producto_uuid TEXT NOT NULL,
    producto_id TEXT,
    cantidad INTEGER NOT NULL DEFAULT 1,
    precio_unitario NUMERIC(12,2) NOT NULL DEFAULT 0.0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

ALTER TABLE IF EXISTS public.articulos_venta
    ADD COLUMN IF NOT EXISTS venta_uuid TEXT,
    ADD COLUMN IF NOT EXISTS venta_id TEXT,
    ADD COLUMN IF NOT EXISTS producto_uuid TEXT,
    ADD COLUMN IF NOT EXISTS producto_id TEXT,
    ADD COLUMN IF NOT EXISTS cantidad INTEGER DEFAULT 1,
    ADD COLUMN IF NOT EXISTS precio_unitario NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_articulos_venta_uuid ON public.articulos_venta(uuid);
CREATE INDEX IF NOT EXISTS idx_articulos_venta_venta_uuid ON public.articulos_venta(venta_uuid);
CREATE INDEX IF NOT EXISTS idx_articulos_venta_producto_uuid ON public.articulos_venta(producto_uuid);

-- 3. TABLA: deudores
CREATE TABLE IF NOT EXISTS public.deudores (
    uuid TEXT PRIMARY KEY,
    codigo_local TEXT,
    venta_uuid TEXT NOT NULL,
    venta_id TEXT,
    nombre_cliente TEXT NOT NULL DEFAULT 'Cliente Mostrador',
    cliente TEXT,
    telefono TEXT DEFAULT '',
    monto_total NUMERIC(12,2) NOT NULL DEFAULT 0.0,
    monto_pagado NUMERIC(12,2) NOT NULL DEFAULT 0.0,
    saldo_pendiente NUMERIC(12,2) NOT NULL DEFAULT 0.0,
    estado TEXT NOT NULL DEFAULT 'PENDIENTE',
    fecha_limite TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

ALTER TABLE IF EXISTS public.deudores
    ADD COLUMN IF NOT EXISTS codigo_local TEXT,
    ADD COLUMN IF NOT EXISTS venta_uuid TEXT,
    ADD COLUMN IF NOT EXISTS venta_id TEXT,
    ADD COLUMN IF NOT EXISTS nombre_cliente TEXT DEFAULT 'Cliente Mostrador',
    ADD COLUMN IF NOT EXISTS cliente TEXT DEFAULT 'Cliente Mostrador',
    ADD COLUMN IF NOT EXISTS telefono TEXT DEFAULT '',
    ADD COLUMN IF NOT EXISTS monto_total NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS monto_pagado NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS saldo_pendiente NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS estado TEXT DEFAULT 'PENDIENTE',
    ADD COLUMN IF NOT EXISTS fecha_limite TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_deudores_uuid ON public.deudores(uuid);
CREATE INDEX IF NOT EXISTS idx_deudores_venta_uuid ON public.deudores(venta_uuid);
CREATE INDEX IF NOT EXISTS idx_deudores_estado ON public.deudores(estado);

-- 4. TABLA: abonos_venta
CREATE TABLE IF NOT EXISTS public.abonos_venta (
    uuid TEXT PRIMARY KEY,
    venta_uuid TEXT NOT NULL,
    venta_id TEXT,
    deudor_uuid TEXT,
    colaborador_uuid TEXT,
    monto NUMERIC(12,2) NOT NULL DEFAULT 0.0,
    metodo_pago TEXT NOT NULL DEFAULT 'Efectivo',
    fecha TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    deleted_at TIMESTAMPTZ
);

ALTER TABLE IF EXISTS public.abonos_venta
    ADD COLUMN IF NOT EXISTS venta_uuid TEXT,
    ADD COLUMN IF NOT EXISTS venta_id TEXT,
    ADD COLUMN IF NOT EXISTS deudor_uuid TEXT,
    ADD COLUMN IF NOT EXISTS colaborador_uuid TEXT,
    ADD COLUMN IF NOT EXISTS monto NUMERIC(12,2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS metodo_pago TEXT DEFAULT 'Efectivo',
    ADD COLUMN IF NOT EXISTS fecha TIMESTAMPTZ DEFAULT timezone('utc'::text, now()),
    ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_abonos_venta_uuid ON public.abonos_venta(uuid);
CREATE INDEX IF NOT EXISTS idx_abonos_venta_venta_uuid ON public.abonos_venta(venta_uuid);

-- 5. REPLICA IDENTITY FULL Y POLÍTICAS PERMISIVAS RLS
ALTER TABLE public.ventas REPLICA IDENTITY FULL;
ALTER TABLE public.articulos_venta REPLICA IDENTITY FULL;
ALTER TABLE public.deudores REPLICA IDENTITY FULL;
ALTER TABLE public.abonos_venta REPLICA IDENTITY FULL;

DO $$
DECLARE
    r RECORD;
    t text;
    tablas_alvo text[] := ARRAY['ventas', 'articulos_venta', 'deudores', 'abonos_venta'];
BEGIN
    FOR t IN SELECT unnest(tablas_alvo)
    LOOP
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
        -- Eliminar política universal previa si existe
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'Permitir todo a anon y authenticated en ' || t, t);
        -- Recrear política abierta
        EXECUTE format(
            'CREATE POLICY %I ON public.%I FOR ALL TO anon, authenticated USING (true) WITH CHECK (true)',
            'Permitir todo a anon y authenticated en ' || t,
            t
        );
    END LOOP;
END $$;
