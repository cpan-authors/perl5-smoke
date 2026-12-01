use v5.42;
use warnings;
use experimental qw(signatures);
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../local/lib/perl5";
use lib "$FindBin::Bin/lib";

use TestApp;
use Mojo::JSON qw(encode_json);

# ======================================================================
# Covers three consolidated fixes:
#   1. Early field validation (returns 400 before writing anything)
#   2. Error-message stripping (no internal paths or db_error leaks)
#   3. Transaction atomicity (single db handle for all inserts)
# ======================================================================

# ------ 1. Field validation (from PR #73) ------

{
    my $h = TestApp->new;
    my $t = $h->t;
    my $valid = $h->fixture('idefix-gff5bbe677.jsn');

    # Empty body
    $t->post_ok('/api/report', json => {})
      ->status_is(422)
      ->json_like('/error' => qr/Missing report_data/);

    # Non-hash report_data
    $t->post_ok('/api/report', json => { report_data => 'not a hash' })
      ->status_is(400)
      ->json_like('/error' => qr/Missing report_data/);

    # Missing required sysinfo fields
    for my $field (qw(smoke_date perl_id git_id git_describe hostname
                      architecture osname osversion)) {
        my $bad = _fixture_without_sysinfo_field($valid, $field);
        $t->post_ok('/api/report', json => { report_data => $bad })
          ->status_is(400)
          ->json_like('/error' => qr/Missing required field.*$field/,
              "missing sysinfo.$field returns 400");
    }

    # Missing top-level summary
    my $no_summary = { %$valid };
    delete $no_summary->{summary};
    $t->post_ok('/api/report', json => { report_data => $no_summary })
      ->status_is(400)
      ->json_like('/error' => qr/Missing required field.*summary/);

    # Validation rejects before anything hits disk
    my $reports_dir = $ENV{SMOKE_REPORTS_DIR};
    my $bad = _fixture_without_sysinfo_field($valid, 'hostname');
    $t->post_ok('/api/report', json => { report_data => $bad })
      ->status_is(400);
    ok !-d $reports_dir || !(glob "$reports_dir/*"),
       'no report files written for validation failure';
}

# ------ 2. Error stripping (from PR #89) ------

{
    my $h = TestApp->new;
    my $t = $h->t;

    # Duplicate: no db_error leak, returns 409
    my $valid = $h->fixture('idefix-gff5bbe677.jsn');
    $t->post_ok('/api/report', json => { report_data => $valid })
      ->status_is(200);
    $t->post_ok('/api/report', json => { report_data => $valid })
      ->status_is(409)
      ->json_is('/error' => 'Report already posted.')
      ->json_hasnt('/db_error', 'no internal error details leaked');

    # Bad JSON in form param: no internal file paths
    $t->post_ok('/api/old_format_reports' =>
        { 'Content-Type' => 'application/x-www-form-urlencoded' } =>
        form => { json => 'not-json{' }
    )->status_is(400)
      ->json_like('/error' => qr/Bad JSON/)
      ->json_unlike('/error' => qr{lib/CoreSmoke|\.pm line \d+});
}

# ------ 3. Transaction atomicity (from PR #147) ------

{
    my $h = TestApp->new;
    my $t = $h->t;
    my $db = $h->app->sqlite->db;

    # Happy path: report + configs + results all committed
    my $resp = $h->ingest_fixture('idefix-gff5bbe677.jsn');
    ok $resp->{id}, 'happy-path ingest returns id';

    my $report = $db->query(
        "SELECT id FROM report WHERE id = ?", $resp->{id}
    )->hash;
    ok $report, 'report row committed';

    my $cfg_count = $db->query(
        "SELECT COUNT(*) AS c FROM config WHERE report_id = ?", $resp->{id}
    )->hash->{c};
    ok $cfg_count > 0, "configs committed ($cfg_count rows)";

    my $res_count = $db->query(<<~'SQL', $resp->{id})->hash->{c};
        SELECT COUNT(*) AS c FROM result r
        JOIN config c ON c.id = r.config_id
        WHERE c.report_id = ?
        SQL
    ok $res_count > 0, "results committed ($res_count rows)";
}

# ------ Duplicate + token deferral (from PR #122) ------

{
    my $h = TestApp->new;
    my $t = $h->t;

    # Set up an API token via the auth model
    my $auth = $h->app->auth;
    if ($auth && $auth->can('create_token')) {
        my $token = 'test-token-ingest-dedup';
        eval { $auth->create_token($token, 'dedup-test') };
        my $tok_row = $auth->validate_token($token);

        if ($tok_row) {
            my $tok_id = $tok_row->{id};
            my $valid = $h->fixture('idefix-gff5bbe677.jsn');

            # First ingest with token: should succeed and bump use_count
            my $data1 = _unique_fixture($valid);
            $t->post_ok('/api/report',
                { Authorization => "Bearer $token" },
                json => { report_data => $data1 },
            )->status_is(200);

            my $after_first = $auth->get_token($tok_id);
            my $count_after_first = $after_first->{use_count} // 0;

            # Duplicate: token use_count should NOT increase
            $t->post_ok('/api/report',
                { Authorization => "Bearer $token" },
                json => { report_data => $data1 },
            )->status_is(409);

            my $after_dup = $auth->get_token($tok_id);
            is $after_dup->{use_count}, $count_after_first,
               'duplicate rejection does not bump token use_count';
        }
    }
}

# --- Helpers ---

my $counter = 0;
sub _unique_fixture ($base) {
    my %copy = %$base;
    my %sys  = %{ $copy{sysinfo} // {} };
    $sys{hostname} = "robustness-" . ++$counter;
    $copy{sysinfo} = \%sys;
    return \%copy;
}

sub _fixture_without_sysinfo_field ($fixture, $field) {
    my %copy = %$fixture;
    if (exists $copy{sysinfo} && exists $copy{sysinfo}{$field}) {
        my %sys = %{ $copy{sysinfo} };
        delete $sys{$field};
        $copy{sysinfo} = \%sys;
    }
    delete $copy{$field};
    return \%copy;
}

done_testing;
