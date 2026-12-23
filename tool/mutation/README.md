# Mutation testing

[mutation_test](https://pub.dev/packages/mutation_test) changes one thing
at a time in the hot files of the player (an operator, a condition, a
constant), runs the tests, and lists the mutants the tests let live: code
whose behavior no test pins.

    dart pub get -C tool/mutation
    flutter test -x network --coverage $(dart tool/mutation/bin/mutation.dart --tests <file>)
    dart tool/mutation/bin/mutation.dart --coverage coverage/lcov.info --only <file>

from the root of the package, with libmpv bundled as for the other tests.
The report is in `mutation-test-report`. `--dry` counts the mutants and
runs nothing. `--only <file>` keeps one file of the configuration.
`MAK_MUTATION_CONFIG` names another configuration in place of
`hot_files.xml`.

The files and the test command are in `hot_files.xml`; the files with tests
of their own are in `fileTests` of `bin/mutation.dart`. Comments and the
lines that only log are left alone. With the coverage, a mutant of a line
no test reaches is listed as not covered and not run.

The workflow Mutation runs it on Sundays and by hand, a job per file with
`--only`; a mutant that holds a pass of the tests past the limit of
`hot_files.xml` is a timeout. mutation_test counts a timeout and a mutant not covered as
undetected: the Score step of each job (`--score` on the run's output)
counts a timeout as detected and the mutants not covered apart. It reads,
never gates: it does not fail on mutants that live. A mutant that lives in
code that matters is a test to write.
