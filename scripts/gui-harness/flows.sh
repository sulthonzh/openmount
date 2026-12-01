#!/bin/bash
# GUI harness flows for the v0.2.1 defect sweep. Each flow function:
#   flow_<name> <app> <home> <expect: baseline|fixed>
# Seeds the isolated store, drives the real wizard window, and asserts
# the outcome text. Exit 0 = expectation met; 1 = mismatch.
# shellcheck shell=bash source=scripts/gui-harness/lib.sh
HARNESS_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/gui-harness/lib.sh
source "$HARNESS_DIR/lib.sh"

# Common: seed an empty-ish config with a custom rclone path (stub).
seed_base() {
  local home="$1" rclone_path="$2"
  harness_seed_config "$home" "{
    \"version\": 1,
    \"drives\": [],
    \"settings\": { \"launchAtLogin\": false, \"unmountAllOnQuit\": false, \"remountOnWake\": false,
                    \"showCacheUsage\": true, \"preferredRclonePath\": \"$rclone_path\" }
  }"
}

# ---------------------------------------------------------------------------
# U1: duplicate custom mount path must be caught at the options step.
# Uses S3 with bogus creds (a mountable-less provider, no OAuth needed).
# Seed: one existing drive already using the target custom path.
flow_u1_dup_path() {
  local app="$1" home="$2" expect="$3"
  local occupied="$home/mnt-occupied"
  mkdir -p "$occupied"
  harness_seed_config "$home" "{
    \"version\": 1,
    \"drives\": [{ \"id\": \"11111111-1111-1111-1111-111111111111\",
      \"name\": \"Existing Drive\", \"remoteName\": \"existing\", \"provider\": \"s3\",
      \"mountPath\": \"$occupied\", \"mountAtLogin\": false }],
    \"settings\": { \"launchAtLogin\": false, \"unmountAllOnQuit\": false, \"remountOnWake\": false,
                    \"showCacheUsage\": true, \"preferredRclonePath\": \"/usr/local/bin/rclone\" }
  }"
  harness_launch "$app" "$home" || return 1
  # Provider: S3 (4th card).
  harness_click "S3 / S3-compatible" || true; sleep 1
  # Advance to the account step, where the S3 fields exist.
  harness_click "Continue" || true; sleep 1.5
  # Account: fill the two required fields.
  harness_activate
  harness_fill_field "AKIA" "AKIAGUITEST" || true
  harness_fill_field "Secret key" "harness-secret" || true
  sleep 0.5
  harness_state | grep -E "Step [0-9]|text field.*Value|Required" | head -5 || true
  # Continue to options; fill the SAME custom path.
  harness_click "Continue" || true; sleep 1.5
  # Toggle "Custom mount path" ON (1st checkbox), then type the
  # occupying path into the now-enabled field.
  harness_click_checkbox 1 || true
  sleep 0.5
  harness_fill_field "mounts/drive" "$occupied" || true
  sleep 0.5
  local blocked
  if harness_window_text | grep -qiE "already mounts|already used|in use by"; then
    blocked=yes
  else
    blocked=no
  fi
  harness_quit_app
  if [ "$expect" = baseline ]; then
    [ "$blocked" = no ] && { echo "U1 baseline: NOT blocked (reproduced)"; return 0; }
    echo "U1 baseline: unexpectedly blocked"; return 1
  fi
  [ "$blocked" = yes ] && { echo "U1 fixed: blocked with guidance"; return 0; }
  echo "U1 fixed: STILL not blocked"; return 1
}

# ---------------------------------------------------------------------------
# D1: a failed mount must show the real rclone error cause in the row
# (checked via config failure of an S3 drive with bogus creds - the
# service-level row text is asserted through the e2e; this flow asserts
# the wizard-side message when mount-now fails in-window [post UX fix]).
flow_d1_mount_failure() {
  local app="$1" home="$2" expect="$3"
  seed_base "$home" "/usr/local/bin/rclone"
  harness_launch "$app" "$home" || return 1
  harness_click "S3 / S3-compatible" || true; sleep 1
  harness_click "Continue" || true; sleep 1.5
  harness_activate
  harness_fill_field "AKIA" "AKIAGUITEST" || true
  harness_fill_field "Secret key" "harness-secret" || true
  sleep 0.5
  harness_click "Continue" || true; sleep 1.5
  harness_click "Continue" || true; sleep 1.5
  harness_click "Continue" || true; sleep 1.5
  # Add Drive (mount now on by default): bogus creds -> mount failure.
  harness_click "Add Drive" || true
  local cause
  if harness_wait_text "didn't find section" 30 || harness_wait_text "InvalidAccessKeyId" 30; then
    cause=yes
  else
    cause=no
  fi
  harness_quit_app
  [ "$expect" = fixed ] && { [ "$cause" = yes ] && { echo "D1 fixed: cause visible"; return 0; }; echo "D1 fixed: no cause"; return 1; }
  [ "$cause" = no ] && { echo "D1 baseline: cause hidden (reproduced)"; return 0; }
  echo "D1 baseline: cause visible"; return 1
}

# ---------------------------------------------------------------------------
# D5: reuse picker with a missing rclone section must warn/repair, not
# save a dead remote silently.
flow_d5_missing_section() {
  local app="$1" home="$2" expect="$3"
  # Drive in the store whose remote section does NOT exist in rclone.conf.
  harness_seed_config "$home" "{
    \"version\": 1,
    \"drives\": [{ \"id\": \"22222222-2222-2222-2222-222222222222\",
      \"name\": \"Ghost Drive\", \"remoteName\": \"ghost\", \"provider\": \"googleDrive\",
      \"mountPath\": \"$home/mnt-ghost\", \"mountAtLogin\": false }],
    \"settings\": { \"launchAtLogin\": false, \"unmountAllOnQuit\": false, \"remountOnWake\": false,
                    \"showCacheUsage\": true, \"preferredRclonePath\": \"/usr/local/bin/rclone\" }
  }"
  harness_launch "$app" "$home" || return 1
  # Google Drive card, then the account step shows the picker with ghost.
  harness_click "Google Drive, Personal and Shared" || true; sleep 1.5
  local warned
  if harness_window_text | grep -qiE "sign in again|missing|not found|re-|recreate"; then
    warned=yes
  else
    warned=no
  fi
  harness_quit_app
  [ "$expect" = fixed ] && { [ "$warned" = yes ] && { echo "D5 fixed: warned"; return 0; }; echo "D5 fixed: silent"; return 1; }
  [ "$warned" = no ] && { echo "D5 baseline: silent (reproduced)"; return 0; }
  echo "D5 baseline: warned"; return 1
}

# ---------------------------------------------------------------------------
# D9: Test Connection with crypt enabled must exercise the overlay.
flow_d9_crypt_test() {
  local app="$1" home="$2" expect="$3"
  seed_base "$home" "/usr/local/bin/rclone"
  harness_launch "$app" "$home" || return 1
  harness_click "S3 / S3-compatible" || true; sleep 1
  harness_click "Continue" || true; sleep 1.5
  harness_activate
  harness_fill_field "AKIA" "AKIAGUITEST" || true
  harness_fill_field "Secret key" "harness-secret" || true
  sleep 1
  harness_click "Continue" || true; sleep 1.5
  harness_click "Continue" || true; sleep 1.5
  # Enable encryption, generate a password, continue to review.
  harness_click "Encrypt this drive" || true; sleep 0.5
  harness_click "Generate Strong Password" || true; sleep 0.5
  harness_click "Continue" || true; sleep 1.5
  # Test Connection.
  harness_click "Test Connection" || true
  sleep 3
  local sections; sections=$(harness_conf_sections "$home")
  local overlay_created
  echo "$sections" | grep -q "_crypt" && overlay_created=yes || overlay_created=no
  harness_quit_app
  [ "$expect" = fixed ] && { [ "$overlay_created" = yes ] && { echo "D9 fixed: overlay created at test"; return 0; }; echo "D9 fixed: overlay missing"; return 1; }
  [ "$overlay_created" = no ] && { echo "D9 baseline: overlay not tested (reproduced)"; return 0; }
  echo "D9 baseline: overlay present"; return 1
}

# ---------------------------------------------------------------------------
# D4: after the browser sign-in (stubbed), a finishing state must be
# visible; Continue stays disabled while it runs.
flow_d4_finishing() {
  local app="$1" home="$2" expect="$3" stub="$4"
  seed_base "$home" "$stub"
  STUB_AUTHORIZE_DELAY=3 "$stub" --selftest >/dev/null 2>&1 || true
  harness_launch "$app" "$home" || return 1
  harness_click "Google Drive, Personal and Shared" || true; sleep 1.5
  harness_click "Sign in with Google Drive" || true
  sleep 1
  local finishing
  if harness_window_text | grep -qiE "finishing|resolving|creating|identifying"; then
    finishing=yes
  else
    finishing=no
  fi
  harness_wait_text "Signed in" 15 || true
  harness_quit_app
  [ "$expect" = fixed ] && { [ "$finishing" = yes ] && { echo "D4 fixed: finishing state shown"; return 0; }; echo "D4 fixed: silent"; return 1; }
  [ "$finishing" = no ] && { echo "D4 baseline: silent (reproduced)"; return 0; }
  echo "D4 baseline: finishing shown"; return 1
}

# ---------------------------------------------------------------------------
# D6: cancelling right after the stubbed sign-in must not leave an
# orphan section in rclone.conf.
flow_d6_cancel_orphan() {
  local app="$1" home="$2" expect="$3" stub="$4"
  seed_base "$home" "$stub"
  harness_launch "$app" "$home" || return 1
  harness_click "Google Drive, Personal and Shared" || true; sleep 1.5
  STUB_AUTHORIZE_DELAY=6 harness_click "Sign in with Google Drive" || true
  sleep 8   # token captured, remote being created
  harness_click "Cancel" || true  # Cancel (header) during the completion phase
  sleep 2
  harness_quit_app
  local sections; sections=$(harness_conf_sections "$home")
  local orphan
  echo "$sections" | grep -qE "google-drive" && orphan=yes || orphan=no
  [ "$expect" = fixed ] && { [ "$orphan" = no ] && { echo "D6 fixed: no orphan section"; return 0; }; echo "D6 fixed: orphan left: $sections"; return 1; }
  [ "$orphan" = yes ] && { echo "D6 baseline: orphan section (reproduced)"; return 0; }
  echo "D6 baseline: clean"; return 1
}

# ---------------------------------------------------------------------------
# D7: intentional cancels must not pop an error alert.
flow_d7_cancel_alert() {
  local app="$1" home="$2" expect="$3" stub="$4"
  seed_base "$home" "$stub"
  harness_launch "$app" "$home" || return 1
  harness_click "Google Drive, Personal and Shared" || true; sleep 1.5
  STUB_AUTHORIZE_DELAY=6 harness_click "Sign in with Google Drive" || true
  sleep 2
  # "Cancel sign-in" button while the stub delays.
  harness_click "Cancel sign-in" || true
  sleep 3
  local alerted
  if harness_window_text | grep -qiE "Something went wrong"; then
    alerted=yes
  else
    alerted=no
  fi
  harness_quit_app
  [ "$expect" = fixed ] && { [ "$alerted" = no ] && { echo "D7 fixed: no alert"; return 0; }; echo "D7 fixed: alert shown"; return 1; }
  [ "$alerted" = yes ] && { echo "D7 baseline: alert on cancel (reproduced)"; return 0; }
  echo "D7 baseline: no alert"; return 1
}
