#!/bin/bash
# Writes the Homebrew tap's three files for a release: Formula/mdpreview.rb (the terminal tool, ready-built, with its
# manual and shell completions from 0.2.0), Casks/mdpreview-app.rb (the Mac app, updating itself from 0.2.0) and README.md (kept in
# Packaging/homebrew/README.md). The version and both checksums come from the release; the checksums are the 64 hex
# digits in the release's .sha256 files.
# Usage: Scripts/tap-files.sh <version> <dmg-sha256> <tool-sha256> <out-dir>
# Downloads come from the release at https://github.com/jaydenk/mdPreview/releases/download/v<version>/. For tests,
# MDP_DOWNLOAD_BASE replaces that folder's address (for example a file:// address); it is for tests only, the workflow
# never sets it, and the script refuses a value that could break out of the Ruby string it is written into. MDP_ROOT
# overrides the repository root.
set -euo pipefail

if [[ $# -ne 4 ]]; then
  echo "usage: tap-files.sh <version> <dmg-sha256> <tool-sha256> <out-dir>" >&2
  exit 2
fi
version="$1" dmg_sha="$2" tool_sha="$3" out="$4"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: '$version' is not a version like 0.1.0" >&2; exit 1; }
for named in "dmg checksum:$dmg_sha" "tool checksum:$tool_sha"; do
  [[ "${named#*:}" =~ ^[0-9a-f]{64}$ ]] || { echo "error: the ${named%%:*} '${named#*:}' is not 64 hex digits" >&2; exit 1; }
done
root="${MDP_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
readme="$root/Packaging/homebrew/README.md"
[[ -f "$readme" ]] || { echo "error: Packaging/homebrew/README.md not found" >&2; exit 1; }

# The folder the release's files are in. The cask says #{version} where the address has one, as casks do; a test's
# override is written as given.
repository="https://github.com/jaydenk/mdPreview"
# shellcheck disable=SC2016 # #{version} is Ruby's, for the generated file
base='https://github.com/jaydenk/mdPreview/releases/download/v#{version}'
# shellcheck disable=SC1003 # the backslash pattern is a literal backslash, not an escaped quote
case "${MDP_DOWNLOAD_BASE:-}" in
  *'"'* | *'\'* | *'#{'* | *$'\n'* | *$'\r'*)
    echo "error: MDP_DOWNLOAD_BASE must not hold a double quote, a backslash, #{ or a line break" >&2
    exit 1 ;;
esac
base="${MDP_DOWNLOAD_BASE:-$base}"
base="${base%/}"
# A formula's url is read before its version is known, so it carries the version itself (and the version is stated,
# because Homebrew would read 64 from macos-arm64); a cask's url is read after.
formula_base="${base//'#{version}'/$version}"

# ships_from <first version>: whether this release is that version or a later one. A file the release archive gained at
# some version is installed only by formulae for that version on, so a formula written again for an older release (or a
# tap rebuilt from older tags) never names a file its archive lacks, which would stop brew install. The one version
# gate in this script: every such line goes through it.
ships_from() {
  local standing
  standing=$("$(dirname "$0")/version-compare.sh" "$version" "$1") || exit 1
  [[ "$standing" != older ]]
}

# The formula's install lines. The man page and the shell completions are in the archive from 0.2.0. The file names are
# the ones each shell looks for: bash the command's name, zsh _mdpreview and fish mdpreview.fish (Homebrew's
# generate_completions_from_executable uses the same names).
install_lines='    bin.install "mdpreview"'
if ships_from 0.2.0; then
  install_lines+='
    man1.install "mdpreview.1"
    bash_completion.install "completions/mdpreview.bash" => "mdpreview"
    zsh_completion.install "completions/_mdpreview"
    fish_completion.install "completions/mdpreview.fish"'
fi

# The app updates itself with Sparkle from 0.2.0 (mdPreview ▸ Check for Updates…), which the Cask Cookbook asks a cask to
# state with auto_updates true; brew upgrade then leaves the app to it unless --greedy is given.
auto_updates_line=""
if ships_from 0.2.0; then auto_updates_line='
  auto_updates true'; fi
# Sparkle keeps its downloads under ~/Library/Caches/<bundle identifier>/org.sparkle-project.Sparkle (Sparkle 2.10.1,
# SPULocalCacheDirectory.m), so from 0.2.0 the zap also removes the app's cache folder (kept in alphabetical order).
zap_cache_line=""
if ships_from 0.2.0; then zap_cache_line='
    "~/Library/Caches/io.github.jaydenk.mdPreview",'; fi

echo "writing the Homebrew formula and cask for $version into $out" >&2
mkdir -p "$out/Formula" "$out/Casks"

cat >"$out/Formula/mdpreview.rb" <<RUBY
class Mdpreview < Formula
  desc "View Markdown and tick its checklists in the terminal"
  homepage "$repository"
  url "$formula_base/mdpreview-$version-macos-arm64.tar.gz"
  version "$version"
  sha256 "$tool_sha"
  license "MIT"

  depends_on arch: :arm64
  depends_on macos: :golden_gate

  def install
$install_lines
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/mdpreview --version")
  end
end
RUBY

# The cask's depends_on macos: is the bare symbol. The plan said ">= :golden_gate"; Homebrew's Cask Cookbook asks for the
# bare symbol, which it reads as the minimum release (an array would be an exact set), so that is what is written.
cat >"$out/Casks/mdpreview-app.rb" <<RUBY
cask "mdpreview-app" do
  version "$version"
  sha256 "$dmg_sha"

  url "$base/mdPreview-#{version}.dmg"
  name "mdPreview"
  desc "Markdown viewer with tickable checklists"
  homepage "$repository"

  livecheck do
    url :url
    strategy :github_latest
  end
$auto_updates_line
  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "mdPreview.app"

  zap trash: [
    "~/Library/Application Support/mdPreview",$zap_cache_line
    "~/Library/Preferences/io.github.jaydenk.mdPreview.plist",
    "~/Library/Saved Application State/io.github.jaydenk.mdPreview.savedState",
  ]
end
RUBY

cp "$readme" "$out/README.md"
