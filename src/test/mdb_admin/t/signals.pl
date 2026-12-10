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

# Which backends members of pg_signal_backend and of mdb_admin may signal.
#
# Cloudberry: #1363 let members of mdb_admin terminate superuser-owned
# autovacuum workers and superuser sessions whose application_name is 'MDB'.
# The CVE-2023-5870 backport (#1504, e03c66deb04) replaced that check in
# pg_signal_backend() with upstream's: only a superuser may signal a process
# owned by a superuser or advertising no role (autovacuum launcher and
# workers).  No mdb_admin exemption is left, so this test pins that both
# kinds of role are refused for those targets and still allowed for an
# ordinary user's session.
use strict;
use warnings;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;
use Time::HiRes qw(usleep);

my $node = PostgreSQL::Test::Cluster->new('primary');
$node->init();
# Keep autovacuum workers busy for a long time once they start: every dirtied
# page costs more than the limit, so the worker sleeps after nearly each one.
$node->append_conf(
	'postgresql.conf', qq{
autovacuum_naptime = 1
autovacuum_vacuum_cost_limit = 1
autovacuum_vacuum_cost_delay = 100
});
$node->start;

$node->safe_psql(
	'postgres', q{
    CREATE DATABASE regress;
    CREATE ROLE mdb_admin;
    CREATE ROLE mdb_reg_lh_1;
    CREATE ROLE mdb_reg_lh_2;
    CREATE ROLE mdb_reg_user LOGIN;
    GRANT pg_signal_backend TO mdb_admin;
    GRANT pg_signal_backend TO mdb_reg_lh_1;
    GRANT mdb_admin TO mdb_reg_lh_2;
});

# Run pg_terminate_backend($pid) as $role and return psql's exit code and
# stderr.
sub terminate_as
{
	my ($role, $pid) = @_;
	my ($ret, $stdout, $stderr) = $node->psql(
		'regress', qq{
    SET ROLE $role;
    SELECT pg_terminate_backend($pid);
});
	return ($ret, $stderr);
}

# Try to terminate $pid, a process with superuser importance, as a
# pg_signal_backend member and as an mdb_admin member.  Return the outcomes so
# the caller can decide whether they count before asserting on them.
sub try_refused
{
	my ($pid) = @_;
	return map { [ $_, terminate_as($_, $pid) ] }
	  ('mdb_reg_lh_1', 'mdb_reg_lh_2');
}

my $su_error = 'permission denied to terminate process';
my $su_detail = 'Only roles with the SUPERUSER attribute may terminate '
  . 'processes of roles with the SUPERUSER attribute.';

# Check that both attempts from try_refused() failed with the superuser error.
sub check_refused
{
	my ($what, @results) = @_;

	foreach my $r (@results)
	{
		my ($role, $ret, $stderr) = @$r;
		isnt($ret, 0, "$role may not terminate $what");
		like(
			$stderr,
			qr/ERROR:  $su_error\n.*DETAIL:  \Q$su_detail\E/s,
			"$role gets the superuser error for $what");
	}
}

# Return whether a backend with this pid is still running.
sub pid_alive
{
	my ($pid) = @_;
	return $node->safe_psql('postgres',
		"SELECT count(*) FROM pg_stat_activity WHERE pid = $pid") eq '1';
}

# A superuser session that #1363 exempted for mdb_admin.
my $su_session = $node->background_psql('postgres');
$su_session->query_safe("SET application_name = 'MDB'");
my $su_pid = $su_session->query_safe('SELECT pg_backend_pid()');
check_refused("a superuser session with application_name MDB",
	try_refused($su_pid));
ok(pid_alive($su_pid), "superuser session is still running");
$su_session->quit;

# The autovacuum launcher advertises no role, so it is treated as superuser.
$node->poll_query_until('postgres',
	"SELECT count(*) = 1 FROM pg_stat_activity "
	  . "WHERE backend_type = 'autovacuum launcher'")
  or die "timed out waiting for the autovacuum launcher";
my $launcher_pid = $node->safe_psql('postgres',
	"SELECT pid FROM pg_stat_activity "
	  . "WHERE backend_type = 'autovacuum launcher'");
check_refused("the autovacuum launcher", try_refused($launcher_pid));
ok(pid_alive($launcher_pid), "autovacuum launcher is still running");

# An autovacuum worker, which #1363 exempted for mdb_admin.  Cloudberry only
# autovacuums catalog tables, so leave plenty of dead catalog tuples behind:
# with the cost settings above the worker then takes minutes to finish.
$node->safe_psql(
	'regress', q{
    DO $$
    DECLARE
        cols text;
    BEGIN
        SELECT string_agg('c' || i || ' int', ', ') INTO cols
        FROM generate_series(1, 1000) i;
        FOR i IN 1..20 LOOP
            EXECUTE format('CREATE TABLE bloat_%s (%s)', i, cols);
            EXECUTE format('DROP TABLE bloat_%s', i);
        END LOOP;
    END $$;
});

# A worker that exits on its own between the lookup and the attempts would turn
# the superuser error into a "not a PostgreSQL backend" warning, so only count
# attempts on a worker that is still running afterwards, or that one of the
# attempts did terminate.  With the bloat above that takes one try in practice.
my $worker_checked = 0;
my $deadline = time() + $PostgreSQL::Test::Utils::timeout_default;
while (!$worker_checked && time() < $deadline)
{
	my $worker_pid = $node->safe_psql('postgres',
		"SELECT pid FROM pg_stat_activity "
		  . "WHERE backend_type = 'autovacuum worker' LIMIT 1");
	if ($worker_pid eq '')
	{
		usleep(100_000);
		next;
	}

	my @results = try_refused($worker_pid);
	next
	  unless pid_alive($worker_pid)
	  || grep { $_->[1] == 0 } @results;

	check_refused("an autovacuum worker", @results);
	$worker_checked = 1;
}
ok($worker_checked, "found an autovacuum worker to run the checks on");

# Both roles may still signal an ordinary user's session.
my $user_session = $node->background_psql('postgres',
	extra_params => [ '-U', 'mdb_reg_user' ]);
my $user_pid = $user_session->query_safe('SELECT pg_backend_pid()');

my ($ret, $stdout, $stderr) = $node->psql(
	'regress', qq{
    SET ROLE mdb_reg_lh_1;
    SELECT pg_cancel_backend($user_pid);
});
is($ret, 0, "pg_signal_backend member may cancel a non-superuser session");
is($stdout, 't', "pg_cancel_backend reports success");

($ret, $stderr) = terminate_as('mdb_reg_lh_2', $user_pid);
is($ret, 0, "mdb_admin member may terminate a non-superuser session");
$node->poll_query_until('postgres',
	"SELECT count(*) = 0 FROM pg_stat_activity WHERE pid = $user_pid")
  or die "timed out waiting for the user session to exit";
$user_session->quit;

done_testing();
