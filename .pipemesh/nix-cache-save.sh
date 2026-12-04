#!/usr/bin/env bash
# The `nix` job's cache: the store paths this job built, as a binary cache
# in the workspace (.nix-cache), which the job's cache saves and the next
# run reads as an extra substituter (.pipemesh/nix-install.yaml). What
# cache.nixos.org serves (toolchains, nixpkgs) isn't kept: it downloads
# faster than a cache entry would restore it, and leaving it out keeps the
# entry under Pipemesh's 2 GiB cap. The locally built paths are the crate
# sources, the dependency build and the binary: most of the job's time.
#
# Kept: every path the store marks `ultimate` (built here) but the Nix
# profile's own, and every path of the restored cache this run used (it is
# in the store again), each with its runtime closure (a binary cache refuses
# a path whose references it lacks; a build's outputs reference runtime
# paths such as glibc, not the toolchains that built them). A restored path
# this run didn't need is dropped, so the cache doesn't grow run by run.
set -euo pipefail

dir=$PWD/.nix-cache
new=$PWD/.nix-cache.new
list=$(mktemp)
rm -rf "$new"
# Nix 2.36 deprecates `--json` without a format; older releases have no flag.
# The jq below reads either shape (an array, or an object keyed by path).
json=(--json)
if nix path-info --help 2>/dev/null | grep -q -- --json-format; then json+=(--json-format 1); fi
{
  nix path-info --all "${json[@]}" | jq -r '
    if type == "array" then .[] | select(.ultimate == true) | .path
    else to_entries[] | select(.value.ultimate == true) | .key end'
  if [ -d "$dir" ]; then
    find "$dir" -maxdepth 1 -name '*.narinfo' -exec sed -n 's/^StorePath: //p' {} +
  fi
} | grep -vE '\.drv$|-user-environment$|-env-manifest\.nix$|-nixpkgs$' | sort -u | while read -r path; do
  if [ -e "$path" ]; then echo "$path"; fi
done >"$list"
echo "nix-cache-save: $(wc -l <"$list") store paths"
xargs nix copy --no-check-sigs --to "file://$new?compression=zstd" <"$list"
rm -rf "$dir"
mv "$new" "$dir"
rm -f "$list"
du -sh "$dir"
