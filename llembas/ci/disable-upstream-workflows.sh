#!/usr/bin/env bash
# Switch off every GitHub Actions workflow in a repository except ours (llembas-term.yml).
#
#   llembas/ci/disable-upstream-workflows.sh <owner>/<repository>
#
# WezTerm's own workflow files stay in .github/workflows untouched, so that merging upstream
# never conflicts there. They must not run on our repository (nightly builds, documentation
# pages, issue housekeeping), and GitHub keeps "disabled" as a setting of the repository, not
# of the file. Run this once after the repository is made, and again after a merge from
# upstream that brought a new workflow file. Needs `gh`, signed in with rights on the repository.
set -euo pipefail
repo="${1:?usage: disable-upstream-workflows.sh <owner>/<repository>}"

gh workflow list --repo "$repo" --all --json name,path,state --jq '.[] | [.path, .state] | @tsv' |
  while IFS=$'\t' read -r path state; do
    case "$path" in
      .github/workflows/llembas-term.yml)
        [ "$state" = active ] || gh workflow enable "$path" --repo "$repo"
        echo "ours, on:   $path"
        ;;
      *)
        [ "$state" = active ] && gh workflow disable "$path" --repo "$repo"
        echo "upstream, off: $path"
        ;;
    esac
  done
