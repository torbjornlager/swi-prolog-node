#!/bin/sh
# Local experiment. Requires the same atom-slot builder and reader runtime as the report.
set -eu
cd "$(dirname "$0")"
commit=cbac036f6ec8b84564c4cc1f2f519ee74fce5d1f
context=$(mktemp -d)
trap 'rm -rf "$context"' EXIT
cp Dockerfile "$context/"
curl --fail --silent --show-error --location \
  "https://github.com/SWI-Prolog/swipl-devel/commit/$commit.patch" \
  --output "$context/upstream.patch"
(cd "$context" && printf '%s  upstream.patch\n' \
   68fd60ba78612bde98150892f85c436c75d7310bae8b6d7524bb303c9d282162 | shasum -a 256 -c -)
docker build --network none --target builder -t trinity-local:index-builder "$context"
docker run --network none --rm --entrypoint /opt/swipl/bin/swipl \
  trinity-local:index-builder -q -f none -s /src/tests/db/test_jit.pl -g test_jit -t halt
docker build --network none -t trinity-local:pid-index "$context"
