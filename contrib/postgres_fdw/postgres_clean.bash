#!/usr/bin/env bash
pgbin="${PG_REMOTE_BINDIR:-testdata/pgsql/bin}"
if [ -d "testdata/pgdata" ] && [ -x "${pgbin}/pg_ctl" ] ; then
	env -u LD_LIBRARY_PATH "${pgbin}/pg_ctl" -D testdata/pgdata stop || true
	rm -rf testdata/pgdata
fi
rm -rf testdata/pglog
