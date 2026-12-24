#!/usr/bin/env bash
set -euo pipefail
m=maintenance/archive-test-20261224.json
repo="$(jq -r .repo "$m")"
test "$GITHUB_REPOSITORY" = "$repo"
test "$GITHUB_REF" = refs/heads/archive/test-history-2026-12-24
test "$(gh api "repos/$repo/branches/archive%2Ftest-history-2026-12-24" --jq .commit.sha)" = "$GITHUB_SHA"
gh api "repos/$repo/pulls?state=open&per_page=100" > /tmp/lat-prs.json
gh api "repos/$repo/git/matching-refs/tags" | jq -S '[.[]|{ref,object:.object.sha}]|sort_by(.ref)' > /tmp/lat-tags-before.json
# No code may be lost: every branch tip must already be an ancestor of the durable archive head.
while IFS=$'\t' read -r name sha; do
  test "$(gh api "repos/$repo/branches/$name" --jq .commit.sha)" = "$sha"
  git merge-base --is-ancestor "$sha" "$GITHUB_SHA"
  test "$(gh api "repos/$repo/branches/$name" --jq .protected)" = false
  jq -e --arg b "$name" 'all(.[]; .head.ref!=$b and .base.ref!=$b)' /tmp/lat-prs.json
done < <(jq -r '.deleteBranches[]|[.name,.sha]|@tsv' "$m")
while IFS=$'\t' read -r name sha; do
  test "$(gh api "repos/$repo/branches/$name" --jq .commit.sha)" = "$sha"
done < <(jq -r '.keepBranches[]|[.name,.sha]|@tsv' "$m")
if test "$repo" = tedchalosse/tracker; then
  test "$(gh api repos/tedchalosse/tracker/releases/latest --jq .id)" = 493422565
  test "$(gh api repos/tedchalosse/tracker/git/ref/tags/v1.2.2 --jq .object.sha)" = aac88a352e0b97825f9ba4c1f418ac20b4c2ea66
else
  gh api "repos/$repo/releases?per_page=100" > /tmp/lat-releases-before.json
  python - "$m" /tmp/lat-releases-before.json /tmp/lat-tags-before.json <<'PY'
import json,sys,re
m,r,t=(json.load(open(p)) for p in sys.argv[1:])
assert set(x['id'] for x in r)=={x['id'] for x in m['keepReleases']+m['deleteReleases']},'Release inventory changed'
by={x['id']:x for x in r}; refs={x['ref'] for x in t}
for want in m['deleteReleases']:
 x=by[want['id']]
 assert x['tag_name']==want['tag'] and x['name']==want['name'] and not x['draft'] and re.fullmatch(r'v\d+\.\d+\.\d+-test\.\d+',x['tag_name']) and '-test.' in x['name']
 assert 'refs/tags/'+x['tag_name'] in refs,'Source tag missing'
for want in m['keepReleases']:
 x=by[want['id']]
 assert x['tag_name']==want['tag'] and x['prerelease'] and not x['draft']
 assert sorted((a['name'],a['size'],a['digest']) for a in x['assets'])==sorted((a['name'],a['size'],a['digest']) for a in want['assets'])
print('PASS exact release inventory, source tags, two retained verified assets')
PY
  # The owner explicitly retained only Test.23/24. Delete release records, never their git tags.
  while IFS=$'\t' read -r id tag; do
    test "$(gh api "repos/$repo/releases/$id" --jq .tag_name)" = "$tag"
    gh api --method DELETE "repos/$repo/releases/$id"
    echo "Release removed: $tag (tag retained)"
  done < <(jq -r '.deleteReleases[]|[.id,.tag]|@tsv' "$m")
fi
# All tips are preserved in the archive commit history. Do not remove any other branch.
while IFS=$'\t' read -r name sha; do
  test "$(gh api "repos/$repo/branches/$name" --jq .commit.sha)" = "$sha"
  gh api --method DELETE "repos/$repo/git/refs/heads/$name"
  echo "Branch archived: $name $sha"
done < <(jq -r '.deleteBranches[]|[.name,.sha]|@tsv' "$m")
gh api "repos/$repo/git/matching-refs/tags" | jq -S '[.[]|{ref,object:.object.sha}]|sort_by(.ref)' > /tmp/lat-tags-after.json
cmp /tmp/lat-tags-before.json /tmp/lat-tags-after.json
gh api "repos/$repo/branches?per_page=100" > /tmp/lat-branches-after.json
if test "$repo" = tedchalosse/tracker-test; then
 gh api "repos/$repo/releases?per_page=100" > /tmp/lat-releases-after.json
else
 echo '[]' > /tmp/lat-releases-after.json
fi
python - "$m" /tmp/lat-branches-after.json /tmp/lat-releases-after.json <<'PY'
import json,sys
m,b,r=(json.load(open(p)) for p in sys.argv[1:])
by={x['name']:x['commit']['sha'] for x in b}
assert all(x['name'] not in by for x in m['deleteBranches'])
assert all(by.get(x['name'])==x['sha'] for x in m['keepBranches'])
assert sorted(x['id'] for x in r)==sorted(x['id'] for x in m['keepReleases'])
for want in m['keepReleases']:
 x=next(x for x in r if x['id']==want['id'])
 assert x['tag_name']==want['tag'] and x['prerelease'] and not x['draft']
 assert sorted((a['name'],a['size'],a['digest']) for a in x['assets'])==sorted((a['name'],a['size'],a['digest']) for a in want['assets'])
print('PASS',len(m['deleteBranches']),'branches archived,',len(m['deleteReleases']),'old releases removed; all git tags and retained heads/assets intact')
PY
