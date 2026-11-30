// vps2vpn (#83): a shared-isolate failure that passes when its file runs alone
// still means the first pass was not clean. Say so where CI readers look, and
// let a strict run fail on it.

/// What the first pass found, as text for the log, a GitHub annotation and
/// the job summary.
({String log, String annotation, String summary}) describeFirstPass({
  required int failedTests,
  required List<String> files,
  required bool? rerunPassed,
}) {
  final what =
      '$failedTests test(s) failed in the first, shared-isolate pass '
      '(${files.length} file(s))';
  final after = switch (rerunPassed) {
    true =>
      'Each file passes on its own, so this is order or shared-state '
          'trouble, not extra coverage and not a clean first pass.',
    false => 'Some still fail on their own.',
    null => 'No isolated retry ran.',
  };
  return (
    log:
        '\n==== FIRST PASS NOT CLEAN ====\n$what.\n$after\n'
        '${files.map((f) => '  $f').join('\n')}\n',
    annotation:
        '::warning title=First test pass not clean::'
        '${_escape('$what. $after')}',
    summary: [
      '### First test pass not clean',
      '',
      '$what. $after',
      '',
      for (final file in files) '- `$file`',
      '',
    ].join('\n'),
  );
}

/// `--strict` among the paths, or `VPS_TEST_STRICT=1`, makes a first-pass
/// failure fail the run even when every file passes alone.
bool strictFirstPass(List<String> paths, Map<String, String> environment) =>
    paths.contains('--strict') || environment['VPS_TEST_STRICT'] == '1';

String _escape(String text) =>
    text.replaceAll('%', '%25').replaceAll('\r', '%0D').replaceAll('\n', '%0A');
