#!/bin/zsh
# Release Cowbell: scripts/release.sh X.Y.Z [--dry-run]
#   1. checks: version shape, gh logged in as VedangP57, clean tree, a "## X.Y.Z" entry in CHANGELOG.md, tag not used yet
#   2. writes VERSION, commits "Release X.Y.Z", tags vX.Y.Z
#   3. pushes to the GitHub remote for VedangP57/cowbell and publishes the GitHub release
#   4. points the Homebrew formula (VedangP57/homebrew-cowbell) at the new tarball and pushes it
# --dry-run stops after the checks.
set -euo pipefail
cd ${0:A:h:h}
v=${1:-}; dry=${2:-}
die() { print -u2 "release: $1"; exit 1; }

# sha256 of a downloaded file; never the hash of an empty or failed download
tarball_sha() {
  local sha="" i
  for i in {1..10}; do
    sha=$(curl -fsSL "$1" | shasum -a 256 | cut -d' ' -f1) || sha=""
    [[ ${#sha} == 64 && $sha != e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]] && { print -r -- $sha; return 0; }
    sleep ${COWBELL_RETRY_SECS:-3}
  done
  return 1
}
if [[ $v == --sha ]]; then COWBELL_RETRY_SECS=0 tarball_sha "$dry" || die "could not download $dry"; exit 0; fi

[[ $v =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "usage: scripts/release.sh X.Y.Z [--dry-run]"
# gh acts as whichever account is active, and that can be another account of yours. Publish as the
# repo's owner whatever is active, and refuse before anything is tagged or pushed if that can't work.
owner=VedangP57; gh=${COWBELL_GH:-gh}   # COWBELL_GH: a stand-in gh, for tests
GH_TOKEN=$($gh auth token -u $owner) || die "gh is not logged in as $owner: run 'gh auth login' (the active account can stay as it is)"
export GH_TOKEN
[[ $($gh api repos/$owner/cowbell --jq .permissions.push) == true ]] || die "the $owner login in gh can't push to $owner/cowbell"
grep -qx "## $v.*" CHANGELOG.md 2>/dev/null || grep -q "^## $v\b" CHANGELOG.md || die "CHANGELOG.md has no '## $v' entry"
[[ -z $(git status --porcelain) ]] || die "commit or stash your changes first"
git rev-parse -q --verify "refs/tags/v$v" >/dev/null && die "tag v$v already exists"
remote=$(git remote -v | awk '/[:\/]VedangP57\/cowbell(\.git)? \(push\)/ {print $1; exit}')
[[ -n $remote ]] || die "no git remote points at VedangP57/cowbell"
if [[ -z ${COWBELL_NO_FETCH:-} ]]; then
  git fetch -q $remote main
  [[ -z $(git ls-remote --tags $remote "v$v") ]] || die "tag v$v already exists on $remote"
fi
git merge-base --is-ancestor $remote/main HEAD || die "this branch is not built on $remote/main: pull or switch branch first"
if [[ $dry == --dry-run ]]; then print ok; exit 0; fi

print -r -- $v > VERSION
git add VERSION
git diff --cached --quiet || git commit -qm "Release $v"
git tag -a "v$v" -m "Cowbell $v"
git push -q --atomic $remote HEAD:main "v$v"

notes=$(mktemp)
awk -v v="$v" '$0 ~ "^## "v {on=1; next} /^## / && on {exit} on' CHANGELOG.md > $notes
$gh release create "v$v" --repo VedangP57/cowbell --title "Cowbell $v" --notes-file $notes
rm -f $notes

url="https://github.com/VedangP57/cowbell/archive/refs/tags/v$v.tar.gz"
sha=$(tarball_sha $url) || die "could not download $url"

tap=$(mktemp -d)
taprepo=$(git remote get-url $remote | sed 's|cowbell\(\.git\)\{0,1\}$|homebrew-cowbell.git|')
git clone -q $taprepo $tap
sed -i '' -E "s|^  url \".*\"|  url \"$url\"|; s|^  sha256 \".*\"|  sha256 \"$sha\"|" $tap/Formula/cowbell.rb
git -C $tap commit -qam "cowbell $v"
git -C $tap push -q
rm -rf $tap
print "Released Cowbell $v: brew install vedangp57/cowbell/cowbell"
