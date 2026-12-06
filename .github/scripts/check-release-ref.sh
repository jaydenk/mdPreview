#!/usr/bin/env bash
# check-release-ref.sh <ref> <commit>: the release workflow's first check, before any tool is installed or any secret
# used. A tag must be refs/tags/vX.Y.Z (three numbers) on a commit that is an ancestor of origin/main, and then
# the script prints TAG_VERSION=X.Y.Z on standard output, which the workflow adds to the environment (release.sh
# refuses the run unless it equals MARKETING_VERSION). refs/heads/main, a dry run, passes and prints nothing. Anything
# else exits 1. Messages go to standard error; ::error:: is read by GitHub there as on standard output.
#
# The workflow passes the runner's own GITHUB_REF and GITHUB_SHA as arguments, never an expression written into a
# script. It runs in the checkout, which has main's history (fetch-depth: 0 brings every branch as origin/<name>).
# This guards against a mistaken tag; a tag on a commit whose copy of release.yml was changed would skip it, which
# only someone who can push tags can do. Tried by Scripts/test-release.sh against a throwaway repository.
set -euo pipefail

fail() { echo "::error::$*" >&2; exit 1; }

[[ $# -eq 2 ]] || { echo "usage: check-release-ref.sh <ref> <commit>" >&2; exit 2; }
ref="$1" commit="$2"

case "$ref" in
  refs/heads/main)
    echo "Dry run from main at $commit: no release is created" >&2
    ;;
  refs/tags/*)
    tag="${ref#refs/tags/}"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || fail "the tag '$tag' isn't of the form vX.Y.Z (three numbers, for example v0.1.0)"
    git rev-parse --verify --quiet "refs/remotes/origin/main^{commit}" >/dev/null \
      || fail "origin/main isn't in this checkout, so the tag can't be checked against it (checkout needs fetch-depth: 0)"
    git merge-base --is-ancestor "$commit" origin/main \
      || fail "the tag '$tag' is on commit $commit, which isn't on main; tag a commit on main"
    echo "Release ${tag#v} from $commit, on main" >&2
    echo "TAG_VERSION=${tag#v}"
    ;;
  *)
    fail "a release runs for a tag vX.Y.Z or a dry run from main, not $ref"
    ;;
esac
