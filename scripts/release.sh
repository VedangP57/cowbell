#!/bin/zsh
# Release Cowbell: scripts/release.sh X.Y.Z [--dry-run]
#   1. checks: version shape, clean tree, a "## X.Y.Z" entry in CHANGELOG.md, tag not used yet
#   2. writes VERSION, commits "Release X.Y.Z", tags vX.Y.Z
#   3. pushes to the GitHub remote for VedangP57/cowbell and publishes the GitHub release
#   4. points the Homebrew formula (VedangP57/homebrew-cowbell) at the new tarball and pushes it
# --dry-run stops after the checks.
set -euo pipefail
cd ${0:A:h:h}
v=${1:-}; dry=${2:-}
die() { print -u2 "release: $1"; exit 1; }

[[ $v =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "usage: scripts/release.sh X.Y.Z [--dry-run]"
grep -qx "## $v.*" CHANGELOG.md 2>/dev/null || grep -q "^## $v\b" CHANGELOG.md || die "CHANGELOG.md has no '## $v' entry"
[[ -z $(git status --porcelain) ]] || die "commit or stash your changes first"
git rev-parse -q --verify "refs/tags/v$v" >/dev/null && die "tag v$v already exists"
remote=$(git remote -v | awk '/[:\/]VedangP57\/cowbell(\.git)? \(push\)/ {print $1; exit}')
[[ -n $remote ]] || die "no git remote points at VedangP57/cowbell"
if [[ $dry == --dry-run ]]; then print ok; exit 0; fi

print -r -- $v > VERSION
git add VERSION
git diff --cached --quiet || git commit -qm "Release $v"
git tag -a "v$v" -m "Cowbell $v"
git push -q $remote HEAD:main "v$v"

notes=$(mktemp)
awk -v v="$v" '$0 ~ "^## "v {on=1; next} /^## / && on {exit} on' CHANGELOG.md > $notes
gh release create "v$v" --repo VedangP57/cowbell --title "Cowbell $v" --notes-file $notes
rm -f $notes

url="https://github.com/VedangP57/cowbell/archive/refs/tags/v$v.tar.gz"
sha=""
for i in {1..10}; do sha=$(curl -fsSL $url | shasum -a 256 | cut -d' ' -f1) && [[ -n $sha ]] && break; sleep 3; done
[[ ${#sha} == 64 ]] || die "could not download $url"

tap=$(mktemp -d)
taprepo=$(git remote get-url $remote | sed 's|cowbell\(\.git\)\{0,1\}$|homebrew-cowbell.git|')
git clone -q $taprepo $tap
sed -i '' -E "s|^  url \".*\"|  url \"$url\"|; s|^  sha256 \".*\"|  sha256 \"$sha\"|" $tap/Formula/cowbell.rb
git -C $tap commit -qam "cowbell $v"
git -C $tap push -q
rm -rf $tap
print "Released Cowbell $v: brew install vedangp57/cowbell/cowbell"
