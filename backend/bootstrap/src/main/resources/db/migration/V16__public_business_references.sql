-- The identity column numbers existing rows during the upgrade and new rows on insert.
-- Derive the displayed value from the stored number, independently of the internal UUID.
CREATE FUNCTION campus_reference(prefix text, n bigint)
RETURNS text LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$ SELECT prefix || '-' || lpad(n::text, greatest(6, length(n::text)), '0') $$;

ALTER TABLE seat_reservation ADD COLUMN reference_number bigint GENERATED ALWAYS AS IDENTITY;
ALTER TABLE seat_reservation ADD COLUMN reference text
    GENERATED ALWAYS AS (campus_reference('ZW', reference_number)) STORED UNIQUE NOT NULL;

ALTER TABLE room_application ADD COLUMN reference_number bigint GENERATED ALWAYS AS IDENTITY;
ALTER TABLE room_application ADD COLUMN reference text
    GENERATED ALWAYS AS (campus_reference('JS', reference_number)) STORED UNIQUE NOT NULL;

ALTER TABLE repair_order ADD COLUMN reference_number bigint GENERATED ALWAYS AS IDENTITY;
ALTER TABLE repair_order ADD COLUMN reference text
    GENERATED ALWAYS AS (campus_reference('BX', reference_number)) STORED UNIQUE NOT NULL;

CREATE VIEW campus_business_reference AS
    SELECT 'M1'::text AS resource_type, id, reference FROM seat_reservation
    UNION ALL SELECT 'ROOM_APPLICATION', id, reference FROM room_application
    UNION ALL SELECT 'REPAIR', id, reference FROM repair_order;
