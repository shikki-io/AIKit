#!/bin/bash
# Runs a `kagami test --scope A,B ...` command inside one of the Mac's two build slots.
# With REUSE_GREEN=1 on a pull request, scopes already green at this commit are left out.
set -euo pipefail

args=("$@")
if [ "${REUSE_GREEN:-0}" = 1 ] && [ "${CI_PIPELINE_EVENT:-}" = pull_request ]; then
    for i in "${!args[@]}"; do
        [ "${args[$i]}" = --scope ] || continue
        left=""
        IFS=, read -ra names <<<"${args[$((i + 1))]}"
        for name in "${names[@]}"; do
            if shi quality-gate is-green --scope "$name" --quiet 2>/dev/null; then
                echo "already green at ${CI_COMMIT_SHA:-HEAD} on this Mac: $name"
            else
                left="${left:+$left,}$name"
            fi
        done
        [ -n "$left" ] || exit 0
        args[$((i + 1))]="$left"
    done
fi
exec shi slot run --owner "ci ${CI_REPO_NAME:-local} ${CI_COMMIT_BRANCH:-}" --wait 2400 -- "${args[@]}"
