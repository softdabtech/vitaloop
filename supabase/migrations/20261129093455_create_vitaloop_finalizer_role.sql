DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_roles
    WHERE rolname = 'vitaloop_finalizer'
  ) THEN
    CREATE ROLE vitaloop_finalizer
      NOLOGIN
      NOINHERIT
      NOCREATEROLE
      NOCREATEDB;
  END IF;
END
$$;

GRANT vitaloop_finalizer
TO postgres
WITH INHERIT FALSE, SET TRUE;

-- Required temporarily while baseline transfers function ownership.
GRANT USAGE, CREATE
ON SCHEMA public
TO vitaloop_finalizer;
