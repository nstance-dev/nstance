#!/usr/bin/env bash
# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

root="$RUNNER_TEMP/tf-sync"
mkdir -p "$root"
publish=()

# Token creation requests contents:write. Check installation scope, not user permissions.
repositories=$(gh api installation/repositories)
for provider in aws google; do
  repo="nstance-dev/terraform-$provider-nstance"
  jq -e --arg repo "$repo" 'any(.repositories[]; .full_name == $repo and .default_branch == "main")' <<< "$repositories" >/dev/null || {
    echo "::error::Expected $repo with default branch main in the App installation"
    exit 1
  }
  gh repo clone "$repo" "$root/$provider" -- --branch main --single-branch
  cd "$root/$provider"
  rsync -a --delete --exclude .git/ "/tmp/$provider/" ./
  git add --all
  tree=$(git write-tree)
  if [[ -n $RELEASE_TAG ]]; then
    git fetch origin --tags
    if git show-ref --verify --quiet "refs/tags/$RELEASE_TAG"; then
      if [[ $(git rev-parse "refs/tags/$RELEASE_TAG^{tree}") != "$tree" ]]; then
        echo "::error::$repo tag $RELEASE_TAG already exists with different contents"
        exit 1
      fi
      echo "$repo tag $RELEASE_TAG already matches $SOURCE_SHA"
      continue
    fi
  fi
  publish+=("$provider")
done
if [[ $PREFLIGHT == true ]]; then
  echo 'Both module repositories are accessible; no changes published.'
  exit 0
fi

for provider in "${publish[@]}"; do (
  repo="nstance-dev/terraform-$provider-nstance"
  cd "$root/$provider"
  tree=$(git write-tree)
  commit=$(git rev-parse HEAD)
  verified=$(gh api "repos/$repo/commits/$commit" --jq '.commit.verification.verified')
  if [[ $(git rev-parse 'HEAD^{tree}') != "$tree" || $verified != true ]]; then
    branch=main
    if [[ -n $RELEASE_TAG ]]; then
      # GitHub signs commits on branches. Never move main to an older release.
      branch="tf-release-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
      gh api --silent "repos/$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$commit"
      trap 'gh api --silent -X DELETE "repos/$repo/git/refs/heads/$branch"' EXIT
    fi

    # An empty change set gives an unsigned legacy export a signed successor.
    git diff --cached --no-renames --name-status -z HEAD |
      while IFS= read -r -d '' status && IFS= read -r -d '' path; do
        if [[ $status == D ]]; then
          jq -n --arg path "$path" '{path: $path}'
        else
          git show ":$path" | base64 -w0 | jq -Rs --arg path "$path" '{path: $path, contents: .}'
        fi
      done | jq -s --arg repo "$repo" --arg branch "$branch" --arg head "$commit" \
        --arg headline "Sync from nstance-dev/nstance@${SOURCE_SHA:0:8}" '{
        query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
        variables: {input: {
          branch: {repositoryNameWithOwner: $repo, branchName: $branch}, expectedHeadOid: $head,
          message: {headline: $headline},
          fileChanges: {additions: map(select(has("contents"))), deletions: map(select(has("contents") | not))}
        }}
      }' > "$root/commit.json"
    commit=$(gh api graphql --input "$root/commit.json" | jq -er '.data.createCommitOnBranch.commit.oid')
    gh api "repos/$repo/commits/$commit" | jq -e --arg tree "$tree" '
      .author.login == "nstance-tf-module-sync[bot]" and .commit.verification.verified == true and .commit.tree.sha == $tree
    ' >/dev/null || { echo "::error::Expected a verified sync App commit in $repo"; exit 1; }
    echo "Synced $repo at $commit"
  fi

  if [[ -n $RELEASE_TAG ]]; then
    tag=$(gh api "repos/$repo/git/tags" -f tag="$RELEASE_TAG" \
      -f message="Terraform modules for nstance-dev/nstance@$SOURCE_SHA" -f object="$commit" -f type=commit | jq -er .sha)
    gh api --silent "repos/$repo/git/refs" -f ref="refs/tags/$RELEASE_TAG" -f sha="$tag"
    echo "Published $repo tag $RELEASE_TAG"
  fi
); done
