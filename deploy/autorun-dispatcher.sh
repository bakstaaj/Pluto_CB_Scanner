#!/bin/sh
# PLUTO_AUTORUN_DISPATCHER_V1
# Run each persistent application fragment in its own subshell. This contains
# exit statements and failures so one application cannot suppress the others.

AUTORUN_DIR=/mnt/jffs2/autorun.d

for script in "$AUTORUN_DIR"/*.sh; do
  [ -f "$script" ] || continue
  (
    . "$script"
  ) || logger -t pluto-autorun "autorun fragment failed: $script"
done
