#!/usr/bin/env bash
#
# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.
#
# Start the plain PostgreSQL server that gp2pg_postgres_fdw connects to.
#
# gp2pg_postgres_fdw runs postgres_fdw in Cloudberry against a PostgreSQL
# server, not against Cloudberry itself.  Set PG_REMOTE_BINDIR to the bin
# directory of a PostgreSQL installation, such as a distribution package, to
# use it.  Otherwise the first run downloads the PostgreSQL source, checks it
# and builds it into testdata/pgsql; later runs reuse that build.  Each run
# starts a new server on port $PG_PORT with an empty contrib_regression
# database.  postgres_clean.bash stops it.

set -euo pipefail

PG_VERSION=16.16
PG_PORT=${PG_PORT:-5432}

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTDATA="${DIR}/testdata"
PGBIN="${PG_REMOTE_BINDIR:-${TESTDATA}/pgsql/bin}"

mkdir -p "${TESTDATA}"
cd "${TESTDATA}"

if [ -z "${PG_REMOTE_BINDIR:-}" ] && [ ! -x "${PGBIN}/postgres" ]; then
	src="postgresql-${PG_VERSION}"
	url="https://ftp.postgresql.org/pub/source/v${PG_VERSION}/${src}.tar.bz2"

	curl -fsSL --retry 3 -o "${src}.tar.bz2" "${url}"
	curl -fsSL --retry 3 -o "${src}.tar.bz2.sha256" "${url}.sha256"
	sha256sum -c "${src}.tar.bz2.sha256"

	rm -rf "${src}"
	tar -xjf "${src}.tar.bz2"
	# Build outside of the Cloudberry make that runs this script, so that
	# its make flags and variables don't leak into the PostgreSQL build.
	(
		cd "${src}"
		env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
			./configure --prefix="${TESTDATA}/pgsql" \
				--without-readline --without-icu
		env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
			make -j"$(nproc)" install
	) > pgbuild.log 2>&1 || { tail -50 pgbuild.log; exit 1; }
	rm -rf "${src}" "${src}.tar.bz2" "${src}.tar.bz2.sha256"
fi

# PGOPTIONS may carry Cloudberry settings such as optimizer, which
# PostgreSQL rejects, and LD_LIBRARY_PATH may point to Cloudberry's libpq.
export PGOPTIONS=''
unset LD_LIBRARY_PATH

# A server may be left over from an earlier run; stop it first.
if [ -d pgdata ]; then
	"${PGBIN}/pg_ctl" -D pgdata -m immediate stop || true
	rm -rf pgdata
fi

"${PGBIN}/initdb" -D pgdata -A trust > /dev/null
"${PGBIN}/pg_ctl" -D pgdata -l pglog -o "-p ${PG_PORT} -k /tmp" -w start
"${PGBIN}/createdb" -h /tmp -p "${PG_PORT}" contrib_regression
