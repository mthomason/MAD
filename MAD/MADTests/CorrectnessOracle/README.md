# Independent correctness oracle

`fixtures.json` holds compact, deterministic inputs (schema and row statements,
seed `20261220`). `expectations.json` holds hand-derived expectations computed
from those inputs using ordinary integer / exact-decimal arithmetic; no MAD
grouping, pagination, comparison or aggregate implementation derives them.

Regression coverage lives in `MAD/MADTests/MADCorrectnessOracleTests.m`. Run it
with the MAD Apple scheme:

```sh
xcodebuild -workspace Reports.xcworkspace -scheme MAD -configuration Debug \
  -destination 'platform=macOS' test \
  -only-testing:MADTests/MADCorrectnessOracleTests
```

The tests also contain a deliberate wrong-value/swapped-row negative control
proving the comparator reports a divergence rather than accepting the mutation.
