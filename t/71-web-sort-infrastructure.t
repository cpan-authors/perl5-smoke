use v5.42;
use warnings;
use experimental qw(signatures);
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../local/lib/perl5";
use lib "$FindBin::Bin/lib";

use TestApp;

my $h = TestApp->new;
my $t = $h->t;

$h->ingest_fixture('idefix-gff5bbe677.jsn');

# /latest table headers carry data-sort-key so app.js can wire column sort
$t->get_ok('/latest')->status_is(200)
  ->element_exists('th[data-sort-key="host"]',   'host header sortable')
  ->element_exists('th[data-sort-key="arch"]',   'arch header sortable')
  ->element_exists('th[data-sort-key="os"]',     'os header sortable')
  ->element_exists('th[data-sort-key="perl"]',   'perl header sortable')
  ->element_exists('th[data-sort-key="status"]', 'status header sortable')
  ->element_exists('th[data-sort-key="date"]',   'date header sortable');

# Each report row carries matching data-sort-key on <td>s
$t->get_ok('/latest')->status_is(200)
  ->element_exists('td[data-sort-key="host"]',   'host cell has sort key')
  ->element_exists('td[data-sort-key="status"]',  'status cell has sort key')
  ->element_exists('td[data-sort-key="date"]',    'date cell has sort key');

# Status cells carry data-sort-value for non-text comparison
$t->get_ok('/latest')->status_is(200)
  ->element_exists('td[data-sort-key="status"][data-sort-value]',
                   'status cell carries data-sort-value');

# Date cells carry data-sort-value for ISO-format comparison
$t->get_ok('/latest')->status_is(200)
  ->element_exists('td[data-sort-key="date"][data-sort-value]',
                   'date cell carries data-sort-value');

# /search table has the same sort infrastructure
$t->get_ok('/search')->status_is(200)
  ->element_exists('th[data-sort-key="host"]',   'search host header sortable')
  ->element_exists('td[data-sort-key="host"]',   'search host cell has sort key');

# Infinite-scroll fragment preserves sort keys on new rows
$t->get_ok('/latest' => { 'HX-Request' => 'true' })
  ->status_is(200)
  ->element_exists('td[data-sort-key="host"]',
                   'htmx fragment rows carry sort keys');

done_testing;
