use v5.42;
use warnings;
use experimental qw(signatures);
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../local/lib/perl5";
use lib "$FindBin::Bin/lib";

use TestApp;

my $h  = TestApp->new;
my $t  = $h->t;
my $db = $h->app->sqlite->db;

# =========================================================================
# Seed data: two perl versions, three reports with failures in both
# perlio and stdio io_envs (mirrors t/68-matrix-crosstab.t seed pattern)
# =========================================================================

my @reports = (
    {
        perl_id  => 'v5.42.0', plevel => '5.042000',
        osname   => 'linux',   osversion => '6.5',
        hostname => 'pp-host-a', architecture => 'x86_64',
        git_id   => 'pp_a1', git_describe => 'v5.42.0-1-gpp_a1',
        summary  => 'FAIL(F)',
    },
    {
        perl_id  => 'v5.40.0', plevel => '5.040000',
        osname   => 'darwin',  osversion => '23.0',
        hostname => 'pp-host-b', architecture => 'arm64',
        git_id   => 'pp_b1', git_describe => 'v5.40.0-1-gpp_b1',
        summary  => 'PASS',
    },
    {
        perl_id  => 'v5.42.0', plevel => '5.042000',
        osname   => 'darwin',  osversion => '23.0',
        hostname => 'pp-host-c', architecture => 'arm64',
        git_id   => 'pp_c1', git_describe => 'v5.42.0-2-gpp_c1',
        summary  => 'FAIL(F)',
    },
);

my @rids;
for my $r (@reports) {
    $db->query(<<~'SQL',
        INSERT INTO report
            (perl_id, plevel, osname, osversion, hostname, architecture,
             git_id, git_describe, smoke_date, summary, report_hash,
             smoke_branch)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, datetime('now'), ?, ?, 'blead')
        SQL
        $r->{perl_id}, $r->{plevel}, $r->{osname}, $r->{osversion},
        $r->{hostname}, $r->{architecture}, $r->{git_id}, $r->{git_describe},
        $r->{summary}, $r->{git_id} . '_hash',
    );
    push @rids, $db->dbh->last_insert_id(undef, undef, 'report', undef);
}

my @cids;
for my $rid (@rids) {
    $db->query(
        "INSERT INTO config (report_id, arguments, debugging) VALUES (?, '', 'N')",
        $rid,
    );
    push @cids, $db->dbh->last_insert_id(undef, undef, 'config', undef);
}

my (@perlio_resids, @stdio_resids);
for my $cid (@cids) {
    $db->query(
        "INSERT INTO result (config_id, io_env, summary) VALUES (?, 'perlio', 'F')",
        $cid,
    );
    push @perlio_resids, $db->dbh->last_insert_id(undef, undef, 'result', undef);
    $db->query(
        "INSERT INTO result (config_id, io_env, summary) VALUES (?, 'stdio', 'F')",
        $cid,
    );
    push @stdio_resids, $db->dbh->last_insert_id(undef, undef, 'result', undef);
}

my %fid;
for my $f (['pp/magic.t', 'FAILED', undef],
           ['pp/stdio.t', 'FAILED', undef]) {
    $db->query(
        "INSERT INTO failure (test, status, extra) VALUES (?, ?, ?)",
        @$f,
    );
    $fid{ $f->[0] } = $db->dbh->last_insert_id(undef, undef, 'failure', undef);
}

# pp/magic.t -> perlio results for all three reports
for my $idx (0, 1, 2) {
    $db->query(
        "INSERT INTO failures_for_env (result_id, failure_id) VALUES (?, ?)",
        $perlio_resids[$idx], $fid{'pp/magic.t'},
    );
}

# pp/stdio.t -> stdio results for reports 0 and 1
for my $idx (0, 1) {
    $db->query(
        "INSERT INTO failures_for_env (result_id, failure_id) VALUES (?, ?)",
        $stdio_resids[$idx], $fid{'pp/stdio.t'},
    );
}

# =========================================================================
# 1. selected_summary passthrough in /api/latest
# =========================================================================

subtest 'selected_summary in REST /api/latest' => sub {
    my $all = $t->get_ok('/api/latest')->status_is(200)->tx->res->json;
    ok $all->{report_count} >= 3, 'unfiltered returns all seeded reports';

    my $pass = $t->get_ok('/api/latest?selected_summary=pass')
        ->status_is(200)->tx->res->json;
    for my $r (@{ $pass->{reports} }) {
        like $r->{summary}, qr/^PASS/, "pass filter: $r->{summary} starts with PASS";
    }

    my $fail = $t->get_ok('/api/latest?selected_summary=fail')
        ->status_is(200)->tx->res->json;
    for my $r (@{ $fail->{reports} }) {
        like $r->{summary}, qr/^FAIL/, "fail filter: $r->{summary} starts with FAIL";
    }
};

subtest 'selected_summary in JSONRPC latest' => sub {
    my $rpc = $t->post_ok('/api', json => {
        jsonrpc => '2.0', id => 100,
        method  => 'latest',
        params  => { selected_summary => 'pass' },
    })->status_is(200)->tx->res->json->{result};

    for my $r (@{ $rpc->{reports} }) {
        like $r->{summary}, qr/^PASS/, "JSONRPC pass filter: $r->{summary}";
    }
};

# =========================================================================
# 2. include_stdio passthrough in /api/matrix
# =========================================================================

subtest 'include_stdio in REST /api/matrix' => sub {
    my $default = $t->get_ok('/api/matrix')->status_is(200)->tx->res->json;
    my @tests_default = map { $_->{test} } @{ $default->{rows} };
    ok !(grep { $_ eq 'pp/stdio.t' } @tests_default),
        'pp/stdio.t excluded by default';

    my $with = $t->get_ok('/api/matrix?include_stdio=1')
        ->status_is(200)->tx->res->json;
    my @tests_with = map { $_->{test} } @{ $with->{rows} };
    ok( (grep { $_ eq 'pp/stdio.t' } @tests_with),
        'pp/stdio.t included when include_stdio=1');
};

subtest 'include_stdio in JSONRPC matrix' => sub {
    my $default = $t->post_ok('/api', json => {
        jsonrpc => '2.0', id => 200,
        method  => 'matrix',
        params  => {},
    })->status_is(200)->tx->res->json->{result};
    my @tests_default = map { $_->{test} } @{ $default->{rows} };
    ok !(grep { $_ eq 'pp/stdio.t' } @tests_default),
        'JSONRPC: pp/stdio.t excluded by default';

    my $with = $t->post_ok('/api', json => {
        jsonrpc => '2.0', id => 201,
        method  => 'matrix',
        params  => { include_stdio => 1 },
    })->status_is(200)->tx->res->json->{result};
    my @tests_with = map { $_->{test} } @{ $with->{rows} };
    ok( (grep { $_ eq 'pp/stdio.t' } @tests_with),
        'JSONRPC: pp/stdio.t included when include_stdio=1');
};

# =========================================================================
# 3. submatrix limit passthrough
# =========================================================================

subtest 'submatrix limit in REST /api/submatrix' => sub {
    my $all = $t->get_ok('/api/submatrix?test=pp/magic.t')
        ->status_is(200)->tx->res->json;
    is scalar @$all, 3, 'submatrix returns all 3 matching reports by default';

    my $limited = $t->get_ok('/api/submatrix?test=pp/magic.t&limit=1')
        ->status_is(200)->tx->res->json;
    is scalar @$limited, 1, 'submatrix limit=1 returns 1 row';
};

subtest 'submatrix limit in JSONRPC' => sub {
    my $all = $t->post_ok('/api', json => {
        jsonrpc => '2.0', id => 300,
        method  => 'submatrix',
        params  => { test => 'pp/magic.t' },
    })->status_is(200)->tx->res->json->{result};
    is scalar @$all, 3, 'JSONRPC submatrix returns 3 without limit';

    my $limited = $t->post_ok('/api', json => {
        jsonrpc => '2.0', id => 301,
        method  => 'submatrix',
        params  => { test => 'pp/magic.t', limit => 2 },
    })->status_is(200)->tx->res->json->{result};
    is scalar @$limited, 2, 'JSONRPC submatrix limit=2 returns 2 rows';
};

done_testing;
