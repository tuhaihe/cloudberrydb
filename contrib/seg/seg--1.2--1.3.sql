/* contrib/seg/seg--1.2--1.3.sql */

-- complain if script is sourced in psql, rather than via ALTER EXTENSION
\echo Use "ALTER EXTENSION seg UPDATE TO '1.3'" to load this file. \quit

--
-- Get rid of unnecessary compress and decompress support functions.
--
-- To be allowed to drop the opclass entry for a support function,
-- we must change the entry's dependency type from 'internal' to 'auto',
-- as though it were a loose member of the opfamily rather than being
-- bound into a particular opclass.  There's no SQL command for that,
-- so fake it with a manual update on pg_depend.
--
-- Cloudberry: catalog DML needs allow_system_table_mods, and a plain UPDATE
-- would change only the coordinator's pg_depend.  Run it in a helper
-- function, first on the coordinator and then on every segment.
--
CREATE FUNCTION seg_upgrade_1_3_amproc_deps(pg_catalog.text)
RETURNS SETOF pg_catalog.bool
LANGUAGE plpgsql VOLATILE EXECUTE ON COORDINATOR
SET search_path = pg_catalog, pg_temp
SET allow_system_table_mods = true
SET allow_segment_DML = true
AS $$
DECLARE
  my_schema pg_catalog.text := pg_catalog.quote_ident($1);
BEGIN
UPDATE pg_catalog.pg_depend
SET deptype = 'a'
WHERE classid = 'pg_catalog.pg_amproc'::pg_catalog.regclass
  AND objid =
    (SELECT objid
     FROM pg_catalog.pg_depend
     WHERE classid = 'pg_catalog.pg_amproc'::pg_catalog.regclass
       AND refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
       AND (refobjid = (my_schema || '.gseg_compress(internal)')::pg_catalog.regprocedure))
  AND refclassid = 'pg_catalog.pg_opclass'::pg_catalog.regclass
  AND deptype = 'i';

UPDATE pg_catalog.pg_depend
SET deptype = 'a'
WHERE classid = 'pg_catalog.pg_amproc'::pg_catalog.regclass
  AND objid =
    (SELECT objid
     FROM pg_catalog.pg_depend
     WHERE classid = 'pg_catalog.pg_amproc'::pg_catalog.regclass
       AND refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
       AND (refobjid = (my_schema || '.gseg_decompress(internal)')::pg_catalog.regprocedure))
  AND refclassid = 'pg_catalog.pg_opclass'::pg_catalog.regclass
  AND deptype = 'i';

RETURN NEXT true;
END
$$;

SELECT seg_upgrade_1_3_amproc_deps(pg_catalog.current_schema()::pg_catalog.text);
ALTER FUNCTION seg_upgrade_1_3_amproc_deps(pg_catalog.text) EXECUTE ON ALL SEGMENTS;
SELECT seg_upgrade_1_3_amproc_deps(pg_catalog.current_schema()::pg_catalog.text);
DROP FUNCTION seg_upgrade_1_3_amproc_deps(pg_catalog.text);

ALTER OPERATOR FAMILY gist_seg_ops USING gist drop function 3 (seg);
ALTER EXTENSION seg DROP function gseg_compress(pg_catalog.internal);
DROP function gseg_compress(pg_catalog.internal);

ALTER OPERATOR FAMILY gist_seg_ops USING gist drop function 4 (seg);
ALTER EXTENSION seg DROP function gseg_decompress(pg_catalog.internal);
DROP function gseg_decompress(pg_catalog.internal);

CREATE OPERATOR CLASS seg_ops
    DEFAULT FOR TYPE seg USING bitmap AS
        OPERATOR        1       < ,
        OPERATOR        2       <= ,
        OPERATOR        3       = ,
        OPERATOR        4       >= ,
        OPERATOR        5       > ,
        FUNCTION        1       seg_cmp(seg, seg);
