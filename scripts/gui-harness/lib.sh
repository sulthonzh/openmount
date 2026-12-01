#!/bin/bash
# GUI harness library: osascript-based driving of the OpenMount wizard.
# Every helper targets the "New Connection" window of process OpenMount.
# Text is verified through the accessibility tree (System Events).

# --- process / window -------------------------------------------------------

# The System Events process name equals the executable's FILENAME: a
# bare build/baseline-OpenMount binary is a different process name than
# the bundled OpenMount. Set per app before launching.
HARNESS_PROC="OpenMount"
harness_set_app() {
  HARNESS_PROC="$(basename "$1")"
}

harness_app_pid() { pgrep -x "$HARNESS_PROC" | head -1; }

harness_quit_app() {
  local pid; pid=$(harness_app_pid)
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  for _ in $(seq 1 20); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.5
  done
  kill -9 "$pid" 2>/dev/null
}

# Launch the app binary DIRECTLY (never `open`: it scrubs the environment)
# with the isolated home; wait for the wizard window.
harness_launch() {
  local app="$1" home="$2"
  harness_set_app "$app"
  CFFIXED_USER_HOME="$home" "$app" >/dev/null 2>&1 &
  local pid=$!
  for _ in $(seq 1 40); do
    harness_ax "count of windows" | grep -qE "^[1-9]" && { echo "$pid"; return 0; }
    sleep 0.5
  done
  echo "ERROR: app window never appeared" >&2
  return 1
}

# --- accessibility ----------------------------------------------------------

# Run a System Events snippet against the OpenMount process.
harness_ax() {
  osascript -e "tell application \"System Events\"
    tell process \"$HARNESS_PROC\"
      $1
    end tell
  end tell" 2>/dev/null
}

# Full text of every window (the wizard), one element per line.
harness_window_text() {
  osascript -e 'tell application "System Events"
    tell process "$HARNESS_PROC"
      set out to ""
      repeat with w in windows
        set elems to entire contents of w
        repeat with e in elems
          try
            set t to (value of e as string)
            if t is not missing value and t is not "" then set out to out & t & linefeed
          end try
          try
            set d to (description of e as string)
            if d is not "" then set out to out & d & linefeed
          end try
        end repeat
      end repeat
      return out
    end tell
  end tell' 2>/dev/null
}

# Wait until the wizard text contains a string (or timeout).
harness_wait_text() {
  local needle="$1" timeout="${2:-20}"
  local deadline=$(( $(date +%s) + timeout ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if harness_window_text | grep -qF "$needle"; then return 0; fi
    sleep 0.5
  done
  return 1
}

# --- interactions -----------------------------------------------------------

# Click the first AXButton whose name/description/value contains the
# needle. Robust against element-order shifts.
harness_click() {
  local needle="$1"
  osascript -e "tell application \"System Events\"
    tell process \"$HARNESS_PROC\"
      repeat with w in windows
        set elems to entire contents of w
        repeat with e in elems
          try
            if (role of e as string) is \"AXButton\" then
              set d to ((description of e as string) & \" \" & (name of e as string) & \" \" & (value of e as string))
              if d contains \"$needle\" then
                set focused of e to true
                perform action \"AXPress\" of e
                return \"clicked\"
              end if
            end if
          end try
        end repeat
      end repeat
    end tell
  end tell
  return \"not-found: $needle\"" 2>/dev/null
}

# Type literal text into the currently focused field (brings app frontmost).
harness_type() {
  local text="$1"
  osascript -e "tell application \"System Events\"
    tell process \"$HARNESS_PROC\"
      set frontmost to true
    end tell
    keystroke \"$text\"
  end tell" >/dev/null 2>&1
}

# Set a text field by its accessibility placeholder (robust against
# element-order shifts): find the field whose description mentions the
# placeholder, focus it, type.
harness_fill_field() {
  local placeholder="$1" text="$2"
  osascript -e "tell application \"System Events\"
    tell process \"$HARNESS_PROC\"
      set frontmost to true
      repeat with w in windows
        set elems to entire contents of w
        repeat with e in elems
          try
            if (role of e as string) is \"AXTextField\" and (description of e as string) contains \"$placeholder\" then
              set focused of e to true
              set value of e to \"$text\"
              return \"filled\"
            end if
          end try
        end repeat
      end repeat
    end tell
  end tell
  return \"not-found: $placeholder\"" 2>/dev/null
}

# --- state inspection -------------------------------------------------------

# The isolated store paths.
harness_store_dir() { echo "$1/Library/Application Support/OpenMount"; }

harness_config_json() { echo "$(harness_store_dir "$1")/config.json"; }

# rclone.conf section names only (never values).
harness_conf_sections() {
  grep -E "^\[" "$(harness_store_dir "$1")/rclone.conf" 2>/dev/null | tr -d '[]' || true
}

# Seed the isolated home before launch.
harness_seed_config() {
  local home="$1" json="$2"
  mkdir -p "$(harness_store_dir "$home")"
  printf '%s' "$json" > "$(harness_config_json "$home")"
  touch "$(harness_store_dir "$home")/rclone.conf"
}
