#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
work_root="$(mktemp -d "${TMPDIR:-/tmp}/no-fate-content-fallbacks.XXXXXX")"
trap 'rm -rf -- "$work_root"' EXIT

if ! command -v hugo >/dev/null 2>&1; then
  echo "Content fallback checks require Hugo." >&2
  exit 1
fi

site="$work_root/site"
mkdir -p "$site/content/posts" "$work_root/themes"
ln -s "$repo_root" "$work_root/themes/no-fate"

# These consumer settings and pages contain no No Fate parameters.
cat > "$site/hugo.toml" <<'EOF'
baseURL = "https://content-fallbacks.example.invalid/"
title = "Existing content"
locale = "en-AU"
theme = "no-fate"

[outputs]
  home = ["HTML", "RSS", "JSON"]
EOF

write_page() {
  local path="$1" title="$2" metadata="$3" body="$4"
  printf '%s\n' '---' "title: ${title}" "$metadata" '---' "$body" \
    > "$site/content/$path"
}

write_page about.md 'About this existing site' '' \
  'An ordinary, undated about page needs no additional front matter.'
write_page empty.md 'Page without an excerpt or date' '' ''
write_page posts/automatic.md 'Automatic summary' 'date: 2024-01-01' \
  'Automatic **summary** from existing Markdown.'
write_page posts/description.md 'Description fallback' \
  $'date: 2024-01-02\ndescription: "Description *provides* the listing excerpt."' \
  'The description body should stay off the listing.'
write_page posts/manual.md 'Manual summary' 'date: 2024-01-03' \
  $'Manual **excerpt** from a Hugo summary divider.\n\n<!--more-->\n\nThe post-divider body should stay off the listing.'
write_page posts/manual-and-explicit.md 'Manual and explicit summary' \
  $'date: 2024-01-03\nsummary: The superseded summary should stay off the listing.' \
  $'Hugo manual dividers still control explicit summaries.\n\n<!--more-->\n\nThe manual-and-explicit body should stay off the listing.'
write_page posts/explicit.md 'Explicit summary' \
  $'date: 2024-01-04\nsummary: "Explicit **front matter** summary wins."\nsubtitle: The explicit-summary subtitle should stay off the listing.\ndescription: The explicit-summary description should stay off the listing.' \
  'The explicit-summary body should stay off the listing.'
write_page posts/subtitle.md 'Subtitle fallback' \
  $'date: 2024-01-05\nsubtitle: "Existing **subtitle** still wins."\ndescription: The subtitle-page description should stay off the listing.' \
  'The subtitle-page body should stay off the listing.'
# A standard Hugo type may match a theme format without opting into its rules.
write_page posts/typed.md 'Existing typed page' $'date: 2024-01-06\ntype: note' \
  'A standard Hugo type does not require a leaf bundle.'

build_site() {
  hugo --source "$site" --themesDir "$work_root/themes" \
    --panicOnWarning --cleanDestinationDir
}

require_text() {
  local file="$1" expected="$2"
  if ! grep -Fq -- "$expected" "$file"; then
    echo "Missing expected content fallback in ${file#"$site/"}: ${expected}" >&2
    exit 1
  fi
}

reject_pattern() {
  local file="$1" unexpected="$2"
  if grep -Eq -- "$unexpected" "$file"; then
    echo "Unexpected content in ${file#"$site/"}: ${unexpected}" >&2
    exit 1
  fi
}

require_build() {
  if ! build_site > "$work_root/build.log" 2>&1; then
    cat "$work_root/build.log" >&2
    echo "Ordinary Hugo content must build with warnings treated as errors." >&2
    exit 1
  fi
}

require_build
listing="$site/public/posts/index.html"
require_text "$site/public/about/index.html" "An ordinary, undated about page"
require_text "$site/public/empty/index.html" "Page without an excerpt or date"
require_text "$site/public/posts/automatic/index.html" 'data-page-mode="editorial"'
require_text "$listing" '<dd>Posts</dd>'
require_text "$listing" '<dd>Note</dd>'
reject_pattern "$site/public/about/index.html" 'datePublished|dateModified|0001-01-01'
require_text "$site/public/posts/automatic/index.html" '"datePublished":"2024-01-01T'
require_text "$site/public/posts/automatic/index.html" '"dateModified":"2024-01-01T'
require_text "$site/public/index.xml" '<pubDate>Mon, 01 Jan 2024'
awk -v RS='</item>' '/<title>About this existing site<\/title>/ { print }' \
  "$site/public/index.xml" > "$work_root/about-rss.xml"
require_text "$work_root/about-rss.xml" '<title>About this existing site</title>'
reject_pattern "$work_root/about-rss.xml" '<pubDate>'

for excerpt in \
  "Automatic summary from existing Markdown." \
  "Description provides the listing excerpt." \
  "Manual excerpt from a Hugo summary divider." \
  "Hugo manual dividers still control explicit summaries." \
  "Explicit front matter summary wins." \
  "Existing subtitle still wins."; do
  require_text "$listing" "$excerpt"
  require_text "$site/public/index.json" "\"summary\":\"${excerpt}"
done
reject_pattern "$listing" 'should stay off the listing'

# Explicit theme metadata remains authoritative when consumers opt into it.
mkdir -p "$site/content/posts/themed"
write_page posts/themed/index.md 'Explicit theme format' \
  $'date: 2024-01-07\ncontent:\n  format: essay\nvisual:\n  mode: poster' \
  'An explicit format overrides the ordinary posts type.'
require_build
require_text "$listing" '<dd>Essay</dd>'
require_text "$site/public/posts/themed/index.html" 'data-page-mode="poster"'

expect_warning() {
  local name="$1" metadata="$2" warning="$3"
  local log="$work_root/${name}.log"
  write_page posts/invalid.md 'Invalid explicit metadata' \
    "$(printf '%s\n' 'date: 2024-01-08' "$metadata")" \
    'Existing content should still validate explicit theme metadata.'

  if build_site > "$log" 2>&1; then
    echo "Invalid explicit ${name} unexpectedly passed --panicOnWarning." >&2
    exit 1
  fi
  require_text "$log" "$warning"
  rm "$site/content/posts/invalid.md"
}

expect_warning mode $'visual:\n  mode: unsupported-mode' \
  'unsupported visual.mode "unsupported-mode"'
expect_warning accent $'visual:\n  accent: unsupported-accent' \
  'unsupported visual.accent "unsupported-accent"'
expect_warning hero-alt $'visual:\n  hero: illustration.jpg' \
  'visual.hero_alt is required when visual.hero is set'
expect_warning leaf-bundle $'content:\n  format: note' \
  'note content should use a leaf page bundle with index.md'

# A feed containing only undated pages must not invent publication dates.
rm -rf "$site/content/posts"
require_build
require_text "$site/public/index.xml" '<title>About this existing site</title>'
reject_pattern "$site/public/index.xml" '<pubDate>|<lastBuildDate>|0001'

echo "Standard Hugo content fallbacks and explicit metadata validation passed."
