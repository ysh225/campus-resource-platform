-- Human-facing labels may change without invalidating a grant or its audit trail.
ALTER TABLE access_role ADD COLUMN display_name text;
