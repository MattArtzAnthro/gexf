# Tests

`scripts/check.sh` checks the schemas in `specs/` in two ways.

- **Drift.** The `.rng` and `.xsd` files in each version folder must be exactly what trang generates
  from that folder's `gexf.rnc`. Edit the `.rnc` source, then run `specs/build.sh VERSION`.
- **Verdicts.** Each schema exists in three forms: `.rnc` and `.rng`, checked with jing, and `.xsd`,
  checked with xmllint. All three must give the expected verdict on:
  - every file in `corpus/VERSION/valid/`, which must be accepted;
  - every file in `corpus/VERSION/invalid/`, which must be rejected;
  - `primer/VERSION/simple.gexf` and each complete example in the primer (an `lstlisting` holding a
    `gexf` root element and no `...`), which must be accepted.

Every checked file must be well-formed XML.

## Running

Install trang, jing, xmllint and perl (`brew install jing-trang libxml2` on macOS,
`apt-get install trang jing libxml2-utils` on Debian and Ubuntu), then:

```bash
scripts/check.sh      # summary
scripts/check.sh -v   # every verdict
```

The run first checks that each check can fail: a tampered schema must be reported as drift, a valid
file declared invalid must be reported, a known issue that no longer occurs must be reported, a
known issue naming no case must be reported, and a malformed file must be reported.

## Adding a case

Put one `.gexf` file in `corpus/VERSION/valid/` or `corpus/VERSION/invalid/`, with a comment on its
second line saying what it checks. Cases that follow a changelog entry quote it.

An invalid case must name a **twin**: a file in `valid/` that it differs from by one edit. The
comment line starts `<!-- twin: NAME.gexf. ` and the gate checks that the twin exists and that the
two files differ in no more than two places. A form that rejects the twin cannot show why the case
is rejected, so that verdict is reported as not testable instead of being counted. A valid case
listed in `known-issues.txt` must name a twin in the same way.

Instance validation cannot tell some rules apart. For example, `xsd:float` and `xsd:double` accept
the same lexical values, so no case can show that the edge weight is a double.

## Primer examples

Primer examples are checked after removing `xsi:schemaLocation` and, for 1.1draft, after mapping
the primer's namespace and its `datefrom` and `dateto` attributes to the schema's. Each of those
differences has its own case in `corpus/`, so the rest of every example is still checked. Every
complete example must have a unique `label=`.

## Known issues

`known-issues.txt` lists the verdicts expected to differ from the default, one per line:

```
FORM CASE  # reason
```

`FORM` is `rnc`, `rng` or `xsd`, and `CASE` is the file path. The run fails when a listed verdict
no longer occurs, so fixing an issue means deleting its lines.
