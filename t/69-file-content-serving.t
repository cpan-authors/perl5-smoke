use v5.42;
use warnings;
use experimental qw(signatures);
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../local/lib/perl5";
use lib "$FindBin::Bin/lib";

use Mojo::JSON qw(decode_json);
use Mojo::File qw();

use TestApp;

my $h = TestApp->new;
my $t = $h->t;

my $fixture = $h->fixture('idefix-gff5bbe677.jsn');

my $log_content = "Smoking patch blead-v5.37.9-182-gff5bbe677\nAll tests successful.\nFiles=2777, Tests=1234567\n";
my $out_content = "Started smoke at 2024-03-01 12:00:00\nFinished at 2024-03-01 13:05:12\nDuration: 1h 5m 12s\n";

$fixture->{log_file} = $log_content;
$fixture->{out_file} = $out_content;

my $resp = $t->post_ok('/api/report', json => { report_data => $fixture })
    ->status_is(200)->tx->res->json;
my $rid = $resp->{id};
ok $rid, "ingested report with log_file and out_file, rid=$rid";

# Happy path: log_file is served with decompressed content
$t->get_ok("/file/log_file/$rid")->status_is(200)
  ->content_like(qr/Smoking patch blead/, 'log_file content served')
  ->content_like(qr/All tests successful/, 'log_file contains full text');

# Happy path: out_file is served with decompressed content
$t->get_ok("/file/out_file/$rid")->status_is(200)
  ->content_like(qr/Started smoke at/, 'out_file content served')
  ->content_like(qr/Duration: 1h 5m 12s/, 'out_file contains full text');

# Verify content renders inside the code_block component (HTML page)
$t->get_ok("/file/log_file/$rid")->status_is(200)
  ->element_exists('pre', 'content rendered in a <pre> block')
  ->text_like('title' => qr/log_file/i, 'page title includes field name');

$t->get_ok("/file/out_file/$rid")->status_is(200)
  ->element_exists('pre', 'out_file also in a <pre> block')
  ->text_like('title' => qr/out_file/i, 'out_file page title');

# 404 for nonexistent rid
$t->get_ok('/file/log_file/999999')->status_is(404);
$t->get_ok('/file/out_file/999999')->status_is(404);

# 404 for a report that exists but has no file (ingest without log_file)
my $fixture2 = $h->fixture('idefix-gff5bbe677.jsn');
delete $fixture2->{log_file};
delete $fixture2->{out_file};
$fixture2->{sysinfo}{hostname} = 'nofiles-host';
my $resp2 = $t->post_ok('/api/report', json => { report_data => $fixture2 })
    ->status_is(200)->tx->res->json;
my $rid2 = $resp2->{id};
ok $rid2, "ingested report without file content, rid=$rid2";

$t->get_ok("/file/log_file/$rid2")->status_is(404, 'no log_file returns 404');
$t->get_ok("/file/out_file/$rid2")->status_is(404, 'no out_file returns 404');

# Verify the files are actually on disk (round-trip through xz)
my $rf = $h->app->report_files;
my $hash = $h->app->sqlite->db->query(
    'SELECT report_hash FROM report WHERE id = ?', $rid
)->hash->{report_hash};

ok $rf->has_file($hash, 'log_file'), 'log_file.xz exists on disk';
ok $rf->has_file($hash, 'out_file'), 'out_file.xz exists on disk';

my $raw_log = $rf->read_by_hash($hash, 'log_file');
is $raw_log, $log_content, 'model-level read matches original content';

done_testing;
