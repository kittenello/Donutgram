set -euo pipefail

DISTDIR="$HOME/telegram-bazel-cache/distdir"
python3 build-system/Make/CacheBazelDependencies.py --best-effort "$DISTDIR"
if [ -d "$DISTDIR" ]; then
  printf '\ncommon --distdir=%s\n' "$DISTDIR" >> .bazelrc
  for archive_dir in "$DISTDIR"/*/; do
    [ -d "$archive_dir" ] || continue
    printf 'common --distdir=%s\n' "$archive_dir" >> .bazelrc
  done
fi
