#!/usr/bin/env bash
# Prepared from audio filenames and verified MP3 track/title tags.
# Keeps every audio track; the range controls numbered chapter icons only.
set -euo pipefail
cd "$(dirname "$0")/.."
state_dir="$PWD/downloads/green_ember_import"
mkdir -p "$state_dir"

run_book() {
  local book_id="$1"
  shift
  local log="$state_dir/$book_id.log"
  if [[ -f "$state_dir/$book_id.done" ]]; then
    echo "Skipping completed book $book_id (see $log)"
    return
  fi
  # A completed import in the log also prevents repeating a playlist after interruption.
  if [[ -f "$log" ]] && grep -q "^Created playlist 'Green Ember:" "$log"; then
    touch "$state_dir/$book_id.done"
    echo "Skipping completed book $book_id (see $log)"
    return
  fi
  echo "Importing book $book_id"
  "$@" 2>&1 | tee "$log"
  grep -q "^Created playlist 'Green Ember:" "$log"
  touch "$state_dir/$book_id.done"
}

run_book 6 mix yotox.libro_to_yoto --source-dir '/Users/ryan/Programming/personal/yotox/downloads/green_ember_sources/6. The First Fowler' --title 'Green Ember: The First Fowler' --cover-image '/Users/ryan/Downloads/Green Ember MYO Yoto-2/Book Covers/GEA 2. The First Fowler.png' --first-chapter-track 2 --last-chapter-track 16 --upload-concurrency 5

run_book 7 mix yotox.libro_to_yoto --source-dir '/Users/ryan/Programming/personal/yotox/downloads/green_ember_sources/7. The Archer'"'"'s Cup' --title 'Green Ember: The Archer'"'"'s Cup' --cover-image '/Users/ryan/Downloads/Green Ember MYO Yoto-2/Book Covers/GEA 3. The Archer'"'"'s Cup.png' --first-chapter-track 2 --last-chapter-track 34 --upload-concurrency 5

run_book 8 mix yotox.libro_to_yoto --source-dir '/Users/ryan/Programming/personal/yotox/downloads/green_ember_sources/8. The Black Star of Kingston' --title 'Green Ember: The Black Star of Kingston' --cover-image '/Users/ryan/Downloads/Green Ember MYO Yoto-2/Book Covers/GEON 1. The Black Star of Kingston.png' --first-chapter-track 3 --last-chapter-track 21 --upload-concurrency 5

run_book 9 mix yotox.libro_to_yoto --source-dir '/Users/ryan/Programming/personal/yotox/downloads/green_ember_sources/9. The Wreck and Rise of Whitson Mariner' --title 'Green Ember: The Wreck and Rise of Whitson Mariner' --cover-image '/Users/ryan/Downloads/Green Ember MYO Yoto-2/Book Covers/GEON 2. The Wreck & Rise of Whitson Mariner.png' --first-chapter-track 4 --last-chapter-track 28 --upload-concurrency 5

run_book 10 mix yotox.libro_to_yoto --source-dir '/Users/ryan/Programming/personal/yotox/downloads/green_ember_sources/10. Prince Lander and the Dragon War' --title 'Green Ember: Prince Lander and the Dragon War' --cover-image '/Users/ryan/Downloads/Green Ember MYO Yoto-2/Book Covers/GEON 3. Prince Lander and the Dragon War.png' --first-chapter-track 4 --last-chapter-track 41 --upload-concurrency 5

run_book 11 mix yotox.libro_to_yoto --source-dir '/Users/ryan/Programming/personal/yotox/downloads/green_ember_sources/11. The Lost Key' --title 'Green Ember: The Lost Key' --cover-image '/Users/ryan/Downloads/Green Ember MYO Yoto-2/Book Covers/GELT 1. The Lost Key.png' --first-chapter-track 3 --last-chapter-track 15 --upload-concurrency 5

echo "All six Green Ember playlists completed."
