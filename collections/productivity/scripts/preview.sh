#!/bin/bash
# OFFLINE. Writes the draft productivity briefing and the full "All productivity graphics" page from the saved story and the newest eligible build.
# Usage: collections/productivity/scripts/preview.sh [--open]        (run from anywhere; the story is content/releases/productivity/story.md)
cd "$(dirname "$0")/../../.." || exit 1
python3 -m editor preview --page productivity --out collections/productivity/work/preview || exit 1
echo "Briefing:                  collections/productivity/work/preview/index.html"
echo "All productivity graphics: collections/productivity/work/preview/library.html"
[ "${1:-}" = "--open" ] && open collections/productivity/work/preview/index.html
exit 0
