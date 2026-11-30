use v5.42;
use warnings;
use experimental qw(signatures);
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../local/lib/perl5";
use lib "$FindBin::Bin/lib";

use CoreSmoke::Model::Plevel qw(sort_perl_ids_desc);
use CoreSmoke::Model::Reports;
use TestApp;
use CoreSmoke::Model::Matrix;
use Mojo::DOM;

# =========================================================================
# Part 1: sort_perl_ids_desc unit tests (Plevel.pm export)
# =========================================================================

is_deeply sort_perl_ids_desc([qw(5.9.0 5.42.0 5.10.1 5.40.0)]),
    [qw(5.42.0 5.40.0 5.10.1 5.9.0)],
    'numeric sort: 42 > 40 > 10 > 9';

is_deeply sort_perl_ids_desc([qw(5.41.9 5.41.10)]),
    [qw(5.41.10 5.41.9)],
    'patch level: 10 > 9 (not lexical)';

is_deeply sort_perl_ids_desc([]),
    [],
    'empty input returns empty';

is_deeply sort_perl_ids_desc([qw(5.42.0)]),
    [qw(5.42.0)],
    'single element';

{
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, $_[0] };
    my $sorted = sort_perl_ids_desc([qw(v5.42.0 v5.40.0 5.38.0)]);
    is_deeply $sorted,
        [qw(v5.42.0 v5.40.0 5.38.0)],
        'v-prefixed and plain versions sort correctly';
    is scalar @warnings, 0,
        'no "Argument isn\'t numeric" warnings with v-prefix';
}

# =========================================================================
# Part 2: _summary_buckets unit tests (Reports.pm private)
# =========================================================================

{
    my $buckets = CoreSmoke::Model::Reports->can('_summary_buckets')
        // sub { die '_summary_buckets not found' };

    is_deeply $buckets->(['PASS']),
        ['PASS'],
        'single PASS';

    is_deeply $buckets->(['FAIL(XF)']),
        ['FAIL(*)', 'FAIL(F)', 'FAIL(X)'],
        'FAIL letter splitting + wildcard';

    is_deeply $buckets->(['FAIL(Mm)']),
        ['FAIL(*)', 'FAIL(M)', 'FAIL(m)'],
        'case-sensitive M vs m';

    is_deeply $buckets->(['FAIL(XX)']),
        ['FAIL(*)', 'FAIL(X)'],
        'duplicate letters dedup';

    my $full = $buckets->(['PASS', 'FAIL(XF)', 'CONFIGERROR']);
    is_deeply $full,
        ['PASS', 'FAIL(*)', 'FAIL(F)', 'FAIL(X)', 'CONFIGERROR'],
        'combined: PASS first, FAIL(*), individual FAILs, then others';

    is_deeply $buckets->([]),
        [],
        'empty input';

    is_deeply $buckets->(['FAIL()']),
        ['FAIL(*)'],
        'empty parens yields wildcard only';
}

# =========================================================================
# Part 3: matrix picks correct top-5 with numeric sort
# =========================================================================

my $h  = TestApp->new;
my $db = $h->app->sqlite->db;
my $m  = CoreSmoke::Model::Matrix->new(sqlite => $h->app->sqlite);

my @versions = (
    { perl_id => '5.42.0', plevel => '5.042000zzz000' },
    { perl_id => '5.40.0', plevel => '5.040000zzz000' },
    { perl_id => '5.38.0', plevel => '5.038000zzz000' },
    { perl_id => '5.36.0', plevel => '5.036000zzz000' },
    { perl_id => '5.34.0', plevel => '5.034000zzz000' },
    { perl_id => '5.10.1', plevel => '5.010001zzz000' },
    { perl_id => '5.9.0',  plevel => '5.009000zzz000' },
);

for my $v (@versions) {
    $db->query(<<~'SQL',
        INSERT INTO report
            (perl_id, plevel, osname, osversion, hostname, architecture,
             git_id, git_describe, smoke_date, summary, report_hash)
        VALUES (?, ?, 'linux', '6.5', 'host-a', 'x86_64',
                'aaa', 'v5.42.0-1-gaaa', datetime('now'), 'PASS', ?)
        SQL
        $v->{perl_id}, $v->{plevel}, "hash_$v->{perl_id}",
    );
}

my $mat = $m->matrix;

is scalar @{ $mat->{perl_versions} }, 5,
    'matrix selects exactly 5 perl versions';

is_deeply $mat->{perl_versions},
    [qw(5.42.0 5.40.0 5.38.0 5.36.0 5.34.0)],
    'matrix top-5 are highest by numeric sort, not SQL plevel';

# =========================================================================
# Part 4: searchparameters returns perl_versions in numeric order
# =========================================================================

my $reports = $h->app->reports;
my $sp      = $reports->searchparameters;

is_deeply $sp->{perl_versions},
    [qw(5.42.0 5.40.0 5.38.0 5.36.0 5.34.0 5.10.1 5.9.0)],
    'searchparameters perl_versions sorted numerically descending';

# =========================================================================
# Part 5: template perl column carries plevel as sort value
# =========================================================================

my $t = $h->t;
$t->get_ok('/latest')->status_is(200);

my $dom = Mojo::DOM->new($t->tx->res->body);
my @perl_cells = $dom->find('td[data-sort-key="perl"]')->each;
ok @perl_cells, '/latest has perl sort cells';

for my $cell (@perl_cells) {
    my $sv = $cell->attr('data-sort-value');
    ok defined $sv, 'perl cell carries data-sort-value';
    like $sv, qr/^\d+\.\d{3}\d{3}/, 'sort value is zero-padded plevel';
}

done_testing;
