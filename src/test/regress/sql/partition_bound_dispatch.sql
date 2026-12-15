--
-- The coordinator evaluates a partition bound expression once and
-- dispatches the result.  The segments must store that same bound instead
-- of evaluating the expression again.
--
CREATE SCHEMA partition_bound_dispatch;
SET search_path TO partition_bound_dispatch;

-- Compare the bound stored on every segment with the coordinator's.
CREATE FUNCTION check_bound(rel regclass) RETURNS text AS $$
  SELECT format('%s segments, %s differ from the coordinator',
                count(*), count(*) FILTER (WHERE s.b IS DISTINCT FROM c.b))
  FROM (SELECT pg_get_expr(relpartbound, oid) AS b
          FROM gp_dist_random('pg_class') WHERE oid = rel) s,
       (SELECT pg_get_expr(relpartbound, oid) AS b
          FROM pg_catalog.pg_class WHERE oid = rel) c;
$$ LANGUAGE sql;

-- Range, list and multi-column range bounds with volatile expressions.
CREATE TABLE range_parent (i int) PARTITION BY RANGE (i) DISTRIBUTED BY (i);
CREATE TABLE range_volatile PARTITION OF range_parent
  FOR VALUES FROM (1) TO ((2 + random() * 999990)::int);
SELECT check_bound('range_volatile');

CREATE TABLE list_parent (i int) PARTITION BY LIST (i) DISTRIBUTED BY (i);
CREATE TABLE list_volatile PARTITION OF list_parent
  FOR VALUES IN ((random() * 1000000)::int, (random() * 1000000)::int);
SELECT check_bound('list_volatile');

CREATE TABLE multi_parent (a int, b int)
  PARTITION BY RANGE (a, b) DISTRIBUTED BY (a);
CREATE TABLE multi_volatile PARTITION OF multi_parent
  FOR VALUES FROM (MINVALUE, MINVALUE) TO ((random() * 1000000)::int, MAXVALUE);
SELECT check_bound('multi_volatile');

-- ATTACH PARTITION
CREATE TABLE range_attached (i int) DISTRIBUTED BY (i);
ALTER TABLE range_parent ATTACH PARTITION range_attached
  FOR VALUES FROM (-1000000 - (random() * 1000)::int) TO (0);
SELECT check_bound('range_attached');

-- A partition created from a function.
CREATE FUNCTION create_list_partition() RETURNS void AS $$
BEGIN
  CREATE TABLE list_from_function PARTITION OF list_parent
    FOR VALUES IN (-1 - (random() * 1000000)::int);
END $$ LANGUAGE plpgsql;
SELECT create_list_partition();
SELECT check_bound('list_from_function');

-- A function in the bound runs once, on the coordinator.  It writes to a
-- table, which a segment could not do.
CREATE TABLE bound_calls (n int) DISTRIBUTED BY (n);
CREATE FUNCTION upper_bound() RETURNS int AS $$
BEGIN
  INSERT INTO partition_bound_dispatch.bound_calls VALUES (1);
  RETURN 2000000;
END $$ LANGUAGE plpgsql VOLATILE;
CREATE TABLE range_function PARTITION OF range_parent
  FOR VALUES FROM (1000001) TO (upper_bound());
SELECT check_bound('range_function');
SELECT count(*) FROM bound_calls;

-- Also with an index on the new partition, and with ATTACH PARTITION.
TRUNCATE bound_calls;
CREATE TABLE range_function_pk PARTITION OF range_parent (PRIMARY KEY (i))
  FOR VALUES FROM (2000000) TO (upper_bound() + 1000000);
SELECT check_bound('range_function_pk');
SELECT count(*) FROM bound_calls;

TRUNCATE bound_calls;
CREATE TABLE range_attached_function (i int) DISTRIBUTED BY (i);
ALTER TABLE range_parent ATTACH PARTITION range_attached_function
  FOR VALUES FROM (3000000) TO (upper_bound() + 2000000);
SELECT check_bound('range_attached_function');
SELECT count(*) FROM bound_calls;

-- Legacy partitioning syntax
CREATE TABLE legacy_parent (i int) DISTRIBUTED BY (i)
  PARTITION BY RANGE (i) (START (1) END ((2 + random() * 1000000)::int));
ALTER TABLE legacy_parent ADD PARTITION
  START (2000000) END ((2000002 + random() * 1000000)::int);
SELECT check_bound(inhrelid) FROM pg_inherits
  WHERE inhparent = 'legacy_parent'::regclass;

RESET search_path;
SET client_min_messages TO warning;
DROP SCHEMA partition_bound_dispatch CASCADE;
