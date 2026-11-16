#!/bin/bash
# The VM gets this host's time zone by a name its tzdata has (detect_timezone in host/common/seed.sh,
# with host/common/timezone.py). Each case uses a zoneinfo folder made here, so this host's own zone
# doesn't matter.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# ALNUM, which detect_timezone uses
eval "$(grep -E '^(DIGIT|ALNUM)=' "$REPO_DIR/host/names.sh")"
fn="$(sed -n '/^detect_timezone() {$/,/^}$/p' "$REPO_DIR/host/common/seed.sh")"
[ -n "$fn" ] || { bad "host/common/seed.sh has no detect_timezone"; exit 1; }
eval "$fn"

# A zoneinfo folder with one current zone, and an old name with the same rules
Z="$T/zoneinfo"
mkdir -p "$Z/America" "$Z/US" "$Z/Etc"
printf 'UTC rules\n' >"$Z/Etc/UTC"
printf 'New York rules\n' >"$Z/America/New_York"
cp "$Z/America/New_York" "$Z/US/Eastern"
printf '#codes\tcoordinates\tTZ\nUS\t+404251-0740023\tAmerica/New_York\n' >"$Z/zone1970.tab"

# zone CASE LINK WANT_ZONE WANT_NOTE: /etc/localtime as a link to LINK
zone() {
    rm -f "$T/localtime"
    ln -s "$2" "$T/localtime"
    detect_timezone "$T/localtime" "$T/no-timezone-file"
    # WANT_NOTE is a pattern
    # shellcheck disable=SC2254
    case "$TIMEZONE/$TIMEZONE_NOTE" in
      "$3"/$4) ;;
      *) bad "$1: got $TIMEZONE ($TIMEZONE_NOTE)" ;;
    esac
}
zone "a current name" "$Z/America/New_York" America/New_York "this host's"
zone "an old name" "$Z/US/Eastern" America/New_York "this host's US/Eastern, by its current name"
# A name it can't use, but rules it knows: it says so, with no made-up name
cp "$Z/America/New_York" "$Z/Bad Name"
zone "no name it can read" "$Z/Bad Name" America/New_York "the same rules as this host's zone, *"
printf 'other rules\n' >"$Z/US/Other"
zone "rules it doesn't know" "$Z/US/Other" Etc/UTC "this host's zone US/Other isn't one *"

[ "$FAILED" -ne 0 ] || echo "the VM's time zone: ok"
exit "$FAILED"
