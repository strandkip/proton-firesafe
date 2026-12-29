#!/bin/sh
#
# Copyright (c) 2026 Joe Abley
#
# Permission to use, copy, modify, and distribute this software for any
# purpose with or without fee is hereby granted, provided that the above
# copyright notice and this permission notice appear in all copies.
#
# THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
# WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
# MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
# ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
# WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
# ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
# OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
#
# Where any part of this software is not protected by copyright, the
# author claims no rights in it, and anyone may use, copy, modify and
# distribute it for any purpose without restriction. The disclaimer
# above applies to it too.
#
# Runs proton-firesafe through simulated weeks and months, with the stand-ins
# in tests/stubs for proton-drive, caffeinate, diskutil, msmtp and df.
# Prints TAP; exits non-zero if any test fails.
#
#   sh tests/run-tests.sh
#   TEST_SHELL=dash sh tests/run-tests.sh
#   TEST_SHELL="bash --posix" sh tests/run-tests.sh
#   TEST_AWK=original-awk sh tests/run-tests.sh
#
# TEST_AWK runs the script with another awk. macOS's awk is the original
# one, stricter than gawk or mawk; on Linux it is the original-awk
# package.

set -u

here=$(cd "$(dirname "$0")" && pwd)
script="$here/../proton-firesafe"
TEST_SHELL=${TEST_SHELL:-sh}
work=$(mktemp -d "${TMPDIR:-/tmp}/proton-firesafe-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT

export TZ=UTC
export PROTON_FIRESAFE_PATH="$here/stubs:/usr/bin:/bin:/usr/sbin:/sbin"
if [ -n "${TEST_AWK:-}" ]; then
    _awk=$(command -v "$TEST_AWK") || { echo "Bail out! no $TEST_AWK"; exit 1; }
    mkdir "$work/awk" && ln -s "$_awk" "$work/awk/awk" || exit 1
    PROTON_FIRESAFE_PATH="$work/awk:$PROTON_FIRESAFE_PATH"
fi
export PROTON_FIRESAFE_CONFIG="$work/config"
export PROTON_FIRESAFE_STATE="$work/state"
export PROTON_FIRESAFE_LOG="$work/log"
export PROTON_FIRESAFE_VOLUMES="$work/Volumes"
export STUB_SHELF="$work/shelf"
export STUB_MAILBOX="$work/mailbox"
export STUB_CALLS="$work/calls"
V=$PROTON_FIRESAFE_VOLUMES
HOST=$(hostname -s 2>/dev/null || hostname)

BASE=1793589420 # 2 November 2026, 03:17 UTC
DAY=86400
tests=0
failures=0

# ---- harness ------------------------------------------------------------------

ok() {
    tests=$((tests + 1))
    echo "ok $tests - $1"
}

not_ok() {
    tests=$((tests + 1))
    failures=$((failures + 1))
    echo "not ok $tests - $1"
}

check() {
    _desc=$1
    shift
    if "$@"; then ok "$_desc"; else not_ok "$_desc"; fi
}
refute() { ! "$@"; }
quietly() { "$@" >/dev/null 2>&1; }

# A fresh world: no disks, no state, no mail.
fresh() {
    echo "# $1"
    rm -rf "$work/state" "$work/log" "$work/Volumes" "$work/shelf" \
        "$work/mailbox" "$work/calls" "$work/list"
    mkdir -p "$V" "$STUB_SHELF"
    : >"$STUB_MAILBOX"
    cat >"$PROTON_FIRESAFE_CONFIG" <<EOF
MAILTO="backups@example.org"
SENDMAIL="msmtp -t"
PROTON_DRIVE=proton-drive
EOF
    marked=0
}

# day N [ARGS...]: run proton-firesafe on day N (which may be fractional
# via an hour offset: day 9 -1 means an hour before day 9).
day() {
    _n=$1
    shift
    _offset=0
    case ${1:-} in
    -[0-9]* | +[0-9]*)
        _offset=$(($1 * 3600))
        shift
        ;;
    esac
    # shellcheck disable=SC2086 # TEST_SHELL may carry options
    PROTON_FIRESAFE_NOW=$((BASE + _n * DAY + _offset)) $TEST_SHELL "$script" "$@"
}

# with NAME=VALUE... COMMAND...: run COMMAND, day for one, with these in
# the environment, for that command alone.  An assignment in front of a
# function call lasts after it in some shells: macOS's sh and OpenBSD's.
# shellcheck disable=SC2163 # the argument is NAME=VALUE
with() (
    while :; do
        case $1 in
        *=*) export "$1" ;;
        *) break ;;
        esac
        shift
    done
    "$@"
)

# A newly formatted, encrypted, set-up disk, sitting on the shelf.
new_disk() {
    mkdir -p "$STUB_SHELF/$1"
    touch "$STUB_SHELF/$1/.proton-firesafe"
}
plug() { mv "$STUB_SHELF/$1" "$V/"; }
unplug() { mv "$V/$1" "$STUB_SHELF/"; }
where() { if [ -d "$V/$1" ]; then echo "$V/$1"; else echo "$STUB_SHELF/$1"; fi; }

# Complete takeouts on a disk, wherever it is. "! -name . -prune" keeps
# find to the top directory, as -maxdepth 1 would, which POSIX lacks.
takeouts_on() {
    find "$(where "$1")/." ! -name . -prune -type d -name 'takeout-*' ! -name '*.partial' |
        wc -l | tr -d ' '
}
partials_on() {
    find "$(where "$1")/." ! -name . -prune -name '*.partial' | wc -l | tr -d ' '
}
newest_on() {
    find "$(where "$1")/." ! -name . -prune -type d -name 'takeout-*' ! -name '*.partial' |
        sort | tail -n 1 | sed 's|.*/||'
}
stamp_of_day() { date -u -d "@$((BASE + $1 * DAY))" '+takeout-%Y%m%d-%H%M%S' 2>/dev/null ||
    date -u -r $((BASE + $1 * DAY)) '+takeout-%Y%m%d-%H%M%S'; }

mails() { grep -c '^Subject:' "$STUB_MAILBOX"; }
mark() { marked=$(mails); }
new_mails() { echo $(($(mails) - marked)); }
last_subject() { grep '^Subject:' "$STUB_MAILBOX" | tail -n 1 | sed 's/^Subject: \[proton-firesafe@[^]]*\] //'; }
new_subjects() {
    grep '^Subject:' "$STUB_MAILBOX" | tail -n "$(new_mails)" | sed 's/^Subject: \[proton-firesafe@[^]]*\] //'
}

# expect_mails DESCRIPTION SUBJECT-PATTERN...: exactly these new messages.
expect_mails() {
    _desc=$1
    shift
    _ok=yes
    [ "$(new_mails)" -eq $# ] || _ok=no
    for _p; do new_subjects | grep -q -- "$_p" || _ok=no; done
    if [ "$_ok" = yes ]; then
        ok "$_desc"
    else
        not_ok "$_desc (got: $(new_subjects | tr '\n' '|'))"
    fi
    mark
}
# The body of the newest message.
last_mail() {
    awk '/^----- end of message -----$/ { last = m; m = ""; next } { m = m $0 "\n" }
        END { printf "%s", last }' "$STUB_MAILBOX"
}

expect_mail() { # DESCRIPTION SUBJECT-PATTERN
    _new=$(new_mails)
    if [ "$_new" -eq 1 ] && last_subject | grep -q -- "$2"; then
        ok "$1"
    else
        not_ok "$1 (got $_new new message(s), last: $(last_subject))"
    fi
    mark
}

expect_no_mail() {
    _new=$(new_mails)
    if [ "$_new" -eq 0 ]; then
        ok "$1"
    else
        not_ok "$1 (got $_new: $(last_subject))"
    fi
    mark
}

mail_says() { last_mail | grep -q -- "$1"; }
mail_lacks() { ! last_mail | grep -q -- "$1"; }
mail_has_line() { last_mail | grep -qxF -- "$1"; }
# mail_lines_follow A B: some line A is immediately followed by line B.
mail_lines_follow() {
    last_mail | awk -v a="$1" -v b="$2" 'p && $0 == b { f = 1 } { p = ($0 == a) } END { exit !f }'
}
log_says() { grep -q -- "$1" "$PROTON_FIRESAFE_LOG"; }

# ---- the normal rotation ------------------------------------------------------

fresh "the normal rotation of two disks"

day 0
expect_mail "with no disk attached, asks for one" "no backup disk attached"
check "the request shows that no takeout has been made" mail_says "Firesafe-A: no takeout yet"

day 1
expect_no_mail "does not ask again the next day"

new_disk Firesafe-A
new_disk Firesafe-B
plug Firesafe-A
with STUB_TAKEOUT_FILES=1 day 2
expect_mail "takes out to a newly attached disk, and says so" "Firesafe-A is in place"
check "the disk has one takeout" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
check "the takeout is named by when it was made" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 2)" ]
check "no partial takeout is left behind" [ "$(partials_on Firesafe-A)" -eq 0 ]
check "the takeout has a manifest" [ -f "$V/Firesafe-A/$(stamp_of_day 2)/manifest.json" ]
check "the takeout's own log is kept beside it, on the disk" [ -f "$V/Firesafe-A/$(stamp_of_day 2).log" ]
check "takeout was asked for the default sections" \
    grep -q 'takeout run -i my-files -i devices -i photos ' "$STUB_CALLS"
check "proton-firesafe's log does not name exported files" refute log_says "secret-plans"
check "the announcement says what the takeout holds" mail_says "holds 102 kB in 1 file\."
check "and how long it took" mail_says "It took less than a minute\."
check "and gives the date of the next takeout" mail_says "Next takeout: *11 November 2026"
check "and of the swap" mail_says "Swap due: *2 December 2026"

for n in 3 4 5 6 7 8; do day $n; done
expect_no_mail "sends nothing on the days between takeouts"
check "makes no takeout on the days between" [ "$(takeouts_on Firesafe-A)" -eq 1 ]

day 9 -1
check "takes out again a week later, an hour early by the clock" [ "$(takeouts_on Firesafe-A)" -eq 2 ]
expect_mail "reports a routine takeout" "takeout to Firesafe-A finished"
check "naming it" mail_says "The takeout, $(stamp_of_day 9 | sed 's/031700$/021700/'), holds"
check "giving the next takeout" mail_says "Next takeout: *18 November 2026"

day 16
check "keeps only two takeouts" [ "$(takeouts_on Firesafe-A)" -eq 2 ]
check "deletes the oldest takeout" [ ! -d "$V/Firesafe-A/$(stamp_of_day 2)" ]
check "deletes the oldest takeout's log" [ ! -f "$V/Firesafe-A/$(stamp_of_day 2).log" ]
expect_mail "reports the next one" "takeout to Firesafe-A finished"

day 23
expect_mail "and the next" "takeout to Firesafe-A finished"
day 29
expect_no_mail "does not ask for a swap a day early"
check "the disk is still attached on day 29" [ -d "$V/Firesafe-A" ]

day 30
expect_mail "asks for a swap four weeks after the disk was attached" "time to swap the backup disks"
check "takes out once more before the swap" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 30)" ]
check "ejects the disk" [ ! -d "$V/Firesafe-A" ]
check "the swap request names the disk to plug in" mail_says "plug in Firesafe-B"
check "the swap request gives the newest takeout" mail_says "Firesafe-A: newest takeout from 2 December 2026"
check "and says what it holds, as its only message" mail_says "The takeout, $(stamp_of_day 30), holds"

day 31
expect_no_mail "does not nag the day after the swap request"
day 36
expect_no_mail "nor six days after it"
day 37
expect_mail "reminds a week after the swap request" "no backup disk attached"

plug Firesafe-B
day 38
expect_mail "takes out to the other disk, and says so" "Firesafe-B is in place"
check "the other disk has a takeout" [ "$(takeouts_on Firesafe-B)" -eq 1 ]
check "the announcement lists both disks" mail_says "Firesafe-A: newest takeout from 2 December 2026"

for n in 45 52 59; do
    day $n
    expect_mail "reports the weekly takeout on day $n" "takeout to Firesafe-B finished"
done
day 65
expect_no_mail "and nothing in between"
day 66
expect_mail "asks for the next swap" "time to swap"
check "this time asks for Firesafe-A back" mail_says "plug in Firesafe-A"

# The wrong disk goes back in.
plug Firesafe-B
day 67
expect_mail "notices that the swapped-out disk came back" "Firesafe-B should be in the fire safe"
day 68
expect_no_mail "says so only once a week"
unplug Firesafe-B
plug Firesafe-A
day 69
expect_mail "is happy once the right disk is in" "Firesafe-A is in place"
check "which gets a fresh takeout" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 69)" ]

day 70 status >"$work/status"
check "status names the attached disk" grep -q '^Attached: *Firesafe-A, since 10 January 2027' "$work/status"
check "status says it is encrypted" grep -q '^Encrypted: *yes' "$work/status"
check "status gives the swap date" grep -q '^Swap due: *7 February 2027' "$work/status"
check "status gives the next takeout" grep -q '^Next takeout: *17 January 2027' "$work/status"
check "status lists the other disk" grep -q 'Firesafe-B: newest takeout from 7 January 2027' "$work/status"

check "every message is addressed properly" [ "$(grep -c '^To: backups@example.org$' "$STUB_MAILBOX")" -eq "$(mails)" ]
check "and comes from MAILTO, by default" [ "$(grep -c '^From: backups@example.org$' "$STUB_MAILBOX")" -eq "$(mails)" ]
check "every subject names proton-firesafe and the host" \
    [ "$(grep -c "^Subject: \[proton-firesafe@$HOST\] " "$STUB_MAILBOX")" -eq "$(mails)" ]
check "every message is signed with the host and version" \
    [ "$(grep -c "^proton-firesafe [0-9][0-9.]* on $HOST\$" "$STUB_MAILBOX")" -eq "$(mails)" ]
check "after a signature separator" [ "$(grep -c '^-- $' "$STUB_MAILBOX")" -eq "$(mails)" ]
check "and the signature names the log" \
    [ "$(grep -c "^log: $PROTON_FIRESAFE_LOG\$" "$STUB_MAILBOX")" -eq "$(mails)" ]
check "every message has a Date" [ "$(grep -c '^Date: ' "$STUB_MAILBOX")" -eq "$(mails)" ]
check "every message has a unique Message-ID" \
    [ "$(grep '^Message-ID: ' "$STUB_MAILBOX" | sort -u | wc -l | tr -d ' ')" -eq "$(mails)" ]

# ---- failures -------------------------------------------------------------------

fresh "takeouts that fail"
new_disk Firesafe-A
plug Firesafe-A

with STUB_TAKEOUT=fail day 0
expect_mail "reports a failed takeout" "takeout to Firesafe-A failed"
check "keeps no failed takeout as a takeout" [ "$(takeouts_on Firesafe-A)" -eq 0 ]
check "keeps the takeout's output on the disk" grep -q "session expired" "$V/Firesafe-A/$(stamp_of_day 0).log"
check "the report does not name exported files" mail_lacks "secret-plans"
check "the report says where the output is" mail_says "$(stamp_of_day 0).log"

with STUB_TAKEOUT=fail day 1
expect_mail "reports it again the next day" "takeout to Firesafe-A failed"
check "leaves only the newest failed attempt behind" [ "$(partials_on Firesafe-A)" -eq 1 ]

day 2
expect_mail "announces the disk once a takeout works" "Firesafe-A is in place"
check "there is one takeout" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
check "and no partial one" [ "$(partials_on Firesafe-A)" -eq 0 ]
check "the logs of failed attempts are tidied up" [ ! -f "$V/Firesafe-A/$(stamp_of_day 0).log" ]

with STUB_TAKEOUT=partial day 9
expect_mail "reports a takeout in which some items failed" "finished with 3 failed item(s)"
check "but keeps it" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 9)" ]
check "and counts it as the newest takeout" [ "$(cat "$V/Firesafe-A/.last-takeout")" -eq $((BASE + 9 * DAY)) ]

day 10
expect_no_mail "does not retry a takeout that only partly failed"

with STUB_DF_FREE_KB=10 day 16
expect_mail "reports a disk too full for a new takeout" "Firesafe-A is too full"
check "deletes older takeouts to make room" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
check "but never the newest" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 9)" ]
with STUB_DF_FREE_KB=10 day 17
expect_no_mail "reports a full disk only once a week"
day 18
check "takes out when there is room again" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 18)" ]
expect_mail "and reports it" "takeout to Firesafe-A finished"

day 25
expect_mail "reports the next takeout" "takeout to Firesafe-A finished"
check "which will come early, for the swap" mail_says "Next takeout: *30 November 2026"
with STUB_EJECT_FAIL=1 day 28
expect_mails "reports a disk that will not eject, and the takeout before it" \
    "could not eject Firesafe-A" "takeout to Firesafe-A finished"
check "which is still attached" [ -d "$V/Firesafe-A" ]
day 29
expect_mail "ejects it on the next run" "time to swap"

fresh "a takeout that takes too long"
new_disk Firesafe-A
plug Firesafe-A
day 0
mark
with STUB_TAKEOUT_SECONDS=3 PROTON_FIRESAFE_WARN_SECONDS=1 day 7
expect_mails "warns about a takeout that is still running, then reports it" \
    "takeout to Firesafe-A is taking a long time" "takeout to Firesafe-A finished"
check "which still finishes" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 7)" ]
with PROTON_FIRESAFE_WARN_SECONDS=2 day 14
sleep 3
expect_mail "does not warn about a takeout that finished in time" "takeout to Firesafe-A finished"

fresh "reminders on runs that start a little early"
day 0
expect_mail "asks for a disk" "no backup disk attached"
day 7 -1
expect_mail "asks again a week later, though the run started an hour early" "no backup disk attached"
day 13
expect_no_mail "but not six days after that"

fresh "mail that cannot be sent"
with STUB_MAIL_FAIL=1 day 0
check "logs mail that could not be sent" log_says "FAILED to send mail: no backup disk attached"
day 1
expect_mail "and tries again on the next run" "no backup disk attached"

# ---- disks that cannot be used ------------------------------------------------------

fresh "disks that cannot be used"
mkdir -p "$V/Firesafe-A" "$V/Elsewhere"
touch "$V/Firesafe-A/.stub-unencrypted"
check "init refuses a volume not named in DISKS" refute quietly day 0 init "$V/Elsewhere"
check "init refuses an unencrypted volume" refute quietly day 0 init "$V/Firesafe-A"
check "and does not mark it" [ ! -f "$V/Firesafe-A/.proton-firesafe" ]

day 0
expect_mail "a mounted disk that is not set up does not count" "no backup disk attached"
check "the reminder says how to set it up" mail_has_line "  proton-firesafe init $V/Firesafe-A"
check "followed by a blank line" mail_lines_follow "  proton-firesafe init $V/Firesafe-A" ""
check "then the newest takeouts" mail_lines_follow "" "Newest takeouts:"

rm "$V/Firesafe-A/.stub-unencrypted"
check "init accepts an encrypted volume" quietly day 1 init "$V/Firesafe-A/"
check "and marks it" [ -f "$V/Firesafe-A/.proton-firesafe" ]

touch "$V/Firesafe-A/.stub-unencrypted"
day 2
expect_mail "refuses to take out to a disk that is not encrypted" "Firesafe-A is not encrypted"
check "and writes nothing to it" [ "$(takeouts_on Firesafe-A)" -eq 0 ]
rm "$V/Firesafe-A/.stub-unencrypted"
day 3
expect_mail "takes out once the disk is encrypted" "Firesafe-A is in place"

fresh "a disk macOS will not let it write to"
new_disk Firesafe-A
plug Firesafe-A
# A directory where the takeout's log should go makes writing the log fail,
# as macOS does when the launcher has no Full Disk Access.
mkdir "$V/Firesafe-A/$(stamp_of_day 0).log"
day 0 2>/dev/null
expect_mail "reports the failed takeout" "takeout to Firesafe-A failed"
check "suggests Full Disk Access" mail_says "proton-firesafe-launch needs Full"
check "and does not point at a log that is not there" mail_lacks "is in $V"
check "proton-drive never ran" refute grep -q 'takeout run' "$STUB_CALLS"

fresh "a locked disk"
printf '%s\n' "/dev/disk5 (synthesized):" \
    "   #:                       TYPE NAME                    SIZE       IDENTIFIER" \
    "   0:      APFS Container Scheme -                      +2.0 TB     disk5" \
    "   1:                APFS Volume $(printf '\342\201\250')Firesafe-B$(printf '\342\201\251')              1.0 TB     disk5s1" >"$work/list"
with STUB_DISKUTIL_LIST="$work/list" day 0
expect_mail "asks for a disk when the attached one is locked" "no backup disk attached"
check "and says it is probably locked" mail_says "Firesafe-B is attached but not mounted"
check "and does not suggest Firesafe-A is locked" mail_lacks "Firesafe-A is attached"

# ---- locking -----------------------------------------------------------------------

fresh "overlapping runs"
new_disk Firesafe-A
plug Firesafe-A
mkdir -p "$work/state"
echo $$ >"$work/state/lock"
day 0 2>/dev/null
check "leaves a running takeout alone" [ "$(takeouts_on Firesafe-A)" -eq 0 ]
check "and says so in the log" log_says "is still going"
check "and leaves its lock alone" [ "$(cat "$work/state/lock")" = $$ ]
echo 999999 >"$work/state/lock"
echo 999998 >"$work/state/lock.999998"
echo $$ >"$work/state/lock.$$"
day 0
check "breaks a stale lock" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
check "clears a pid file left by a run that has gone" [ ! -e "$work/state/lock.999998" ]
check "but not one whose run is still going" [ -e "$work/state/lock.$$" ]
rm -f "$work/state/lock.$$"
check "and removes the lock afterwards" [ ! -e "$work/state/lock" ]
check "and leaves no pid file of its own behind" [ -z "$(find "$work/state" -name 'lock.*' -print)" ]

fresh "locks from 0.5.1"
new_disk Firesafe-A
plug Firesafe-A
mkdir -p "$work/state/lock"
echo $$ >"$work/state/lock/pid"
day 0 2>/dev/null
check "leaves a running takeout alone" [ "$(takeouts_on Firesafe-A)" -eq 0 ]
echo 999999 >"$work/state/lock/pid"
day 0
check "breaks a stale lock" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
check "and removes the lock afterwards" [ ! -e "$work/state/lock" ]

# ---- commands and configuration ----------------------------------------------------

fresh "commands and configuration"
day 0 test-mail >/dev/null
expect_mail "test-mail sends a message" "test message"

new_disk Firesafe-A
plug Firesafe-A
day 0 takeout >"$work/takeout.out"
check "takeout says what the takeout holds" grep -q 'holds 102 kB in 1000 files' "$work/takeout.out"
check "takeout makes a takeout on demand" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
day 0 eject >/dev/null
check "eject ejects the disk" [ ! -d "$V/Firesafe-A" ]
plug Firesafe-A
day 1
expect_mail "and counts as a swap" "Firesafe-A should be in the fire safe"

check "version prints the version" sh -c "'$script' version | grep -q '^proton-firesafe [0-9]'"
check "the script refuses to run before make install fills in its paths" \
    refute quietly env -u PROTON_FIRESAFE_STATE "$script" status
check "and says so" sh -c "env -u PROTON_FIRESAFE_LOG '$script' status 2>&1 | grep -q 'make install'"
check "an unknown command fails with status 2" sh -c "'$script' frobnicate 2>/dev/null; [ \$? -eq 2 ]"

echo 'SWAP_AFTER_DAYS=fortnight' >>"$PROTON_FIRESAFE_CONFIG"
check "rejects a setting that is not a number" refute quietly day 2 status

fresh "no MAILTO"
echo 'MAILTO=""' >>"$PROTON_FIRESAFE_CONFIG"
day 0
expect_no_mail "sends nothing without MAILTO"
check "but logs what it would have sent" log_says "MAILTO is not set, so not sending: no backup disk attached"
check "test-mail fails without MAILTO" refute quietly day 0 test-mail

fresh "takeouts that look incomplete"
new_disk Firesafe-A
plug Firesafe-A
day 0
day 7
mark
with STUB_TAKEOUT=mostly day 14
expect_mail "reports a takeout that lacks many items" "takeout to Firesafe-A looks incomplete"
check "and why" mail_says "More than one in ten"
check "and what it keeps" mail_says "So $(stamp_of_day 7) will be kept"
check "and how to say that nothing is wrong" mail_has_line "  proton-firesafe accept"
check "keeps two takeouts" [ "$(takeouts_on Firesafe-A)" -eq 2 ]
with STUB_TAKEOUT=empty day 21
expect_mail "reports a takeout with nothing in it" "takeout to Firesafe-A looks incomplete"
check "and compares it with the last good one" mail_says "less than half of what $(stamp_of_day 7) does"
check "the last good takeout is still there" [ -f "$V/Firesafe-A/$(stamp_of_day 7)/manifest.json" ]
check "and the newest" [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 21)" ]
check "and no other" [ "$(takeouts_on Firesafe-A)" -eq 2 ]
day 22 status >"$work/list"
check "status marks the one that looks incomplete" \
    grep -qx "  $(stamp_of_day 21) (looks incomplete)" "$work/list"
check "and not the other" grep -qx "  $(stamp_of_day 7)" "$work/list"
quietly with STUB_DF_FREE_KB=10 day 23 takeout
check "makes room by deleting the incomplete one, not the good one" \
    [ "$(newest_on Firesafe-A)" = "$(stamp_of_day 7)" ]
quietly day 24 takeout
check "a good takeout has no doubt about it" \
    refute test -e "$V/Firesafe-A/$(stamp_of_day 24)/.proton-firesafe-doubt"

fresh "a takeout with every file but little in them"
new_disk Firesafe-A
plug Firesafe-A
day 0
mark
with STUB_TAKEOUT_BYTES=51200 day 7
expect_mail "half the bytes is not too few" "takeout to Firesafe-A finished"
mark
with STUB_TAKEOUT_BYTES=25599 day 14
expect_mail "less than half is" "takeout to Firesafe-A looks incomplete"

fresh "a first takeout that looks incomplete"
new_disk Firesafe-A
plug Firesafe-A
mark
with STUB_TAKEOUT=mostly day 0
check "says that there is nothing to fall back on" \
    mail_says "no good takeout on Firesafe-A to fall back on"

fresh "a smaller takeout that is right"
echo 'KEEP_TAKEOUTS=1' >>"$PROTON_FIRESAFE_CONFIG"
new_disk Firesafe-A
plug Firesafe-A
day 0
with STUB_TAKEOUT=empty day 7
check "keeps one takeout too many rather than lose the good one" [ "$(takeouts_on Firesafe-A)" -eq 2 ]
day 8 accept >"$work/list"
check "accept says what it accepted" grep -q "^$(stamp_of_day 7) counts" "$work/list"
mark
with STUB_TAKEOUT=empty day 14
expect_mail "the next takeout like it is an ordinary one" "takeout to Firesafe-A finished"
check "and the old ones go" [ "$(takeouts_on Firesafe-A)" -eq 1 ]
day 15 accept >"$work/list"
check "accept says so if there is nothing to accept" grep -q "^No takeout" "$work/list"

fresh "settings in the config file"
cat >>"$PROTON_FIRESAFE_CONFIG" <<'EOF'
DISKS="Vault-1 Vault-2 Vault-3"
SECTIONS="my-files revisions"
TAKEOUT_EVERY_DAYS=1
SWAP_AFTER_DAYS=3
KEEP_TAKEOUTS=1
STATUS_EVERY_DAYS=2
MAILFROM="Firesafe <firesafe@example.org>"
EOF
new_disk Vault-2
plug Vault-2
day 0
expect_mail "uses the disks named in the config file" "Vault-2 is in place"
check "and MAILFROM" grep -qx 'From: Firesafe <firesafe@example.org>' "$STUB_MAILBOX"
check "and the sections" grep -q 'takeout run -i my-files -i revisions ' "$STUB_CALLS"
day 1
check "takes out as often as asked" [ "$(newest_on Vault-2)" = "$(stamp_of_day 1)" ]
check "keeps as few takeouts as asked" [ "$(takeouts_on Vault-2)" -eq 1 ]
expect_mail "reports each takeout" "takeout to Vault-2 finished"
day 2
expect_mail "which counts as a status report" "takeout to Vault-2 finished"
day 3
expect_mail "swaps as often as asked" "time to swap"
check "naming the other disks" mail_says "plug in Vault-1 or Vault-3"

fresh "status reports"
echo 'TAKEOUT_EVERY_DAYS=14' >>"$PROTON_FIRESAFE_CONFIG"
new_disk Firesafe-A
plug Firesafe-A
day 0
expect_mail "announces the disk" "Firesafe-A is in place"
day 6
expect_no_mail "sends nothing for six days"
day 7
expect_mail "sends a status report after a week without mail" "status: Firesafe-A attached"
check "saying it is still running" mail_says "just to say that it is still running"
check "giving the next takeout" mail_says "Next takeout: *16 November 2026"
check "and the swap" mail_says "Swap due: *30 November 2026"
check "and the room left" mail_says "has [0-9]* GB free"
day 13
expect_no_mail "then nothing for six days"
day 14
expect_mail "reports the fortnightly takeout" "takeout to Firesafe-A finished"
day 21
expect_mail "and another status report a week after that" "status: Firesafe-A attached"

fresh "no status reports"
printf 'TAKEOUT_EVERY_DAYS=14\nSTATUS_EVERY_DAYS=0\n' >>"$PROTON_FIRESAFE_CONFIG"
new_disk Firesafe-A
plug Firesafe-A
day 0
mark
day 7
expect_no_mail "STATUS_EVERY_DAYS=0 turns them off"

fresh "times that are not numbers"
new_disk Firesafe-A
plug Firesafe-A
day 0
# shellcheck disable=SC2016 # the text is meant to stay as it is
for t in 'x[$(touch '"$work"'/ran)]' '' '-5' '012' '12 34' '99999999999999999999'
do
    printf '%s\n' "$t" >"$V/Firesafe-A/.last-takeout"
    out=$(day 1 status 2>&1)
    check "\"$t\" as a disk's last takeout counts as none" \
        [ "$(printf '%s\n' "$out" | grep -c 'Next takeout: on the next run')" -eq 1 ]
    check "and prints no error" refute grep -q 'proton-firesafe: ' <<EOF
$out
EOF
done
check "and nothing in it is run" [ ! -e "$work/ran" ]
printf 'x\n' >"$V/Firesafe-A/.last-takeout"
day 1
check "the next run makes a takeout, and puts the time right" \
    [ "$(cat "$V/Firesafe-A/.last-takeout")" -eq $((BASE + DAY)) ]
echo 'x[1]' >"$PROTON_FIRESAFE_STATE/attached-since"
echo 'x[1]' >"$PROTON_FIRESAFE_STATE/last-mail"
quietly day 2
check "nor does such text in the state directory stop a run" [ $? -eq 0 ]

fresh "file modes"
(
    umask 022
    new_disk Firesafe-A
    plug Firesafe-A
    day 0
)
check "nobody else can read the log" [ -z "$(find "$PROTON_FIRESAFE_LOG" -perm -004)" ]
check "or the state" [ -z "$(find "$PROTON_FIRESAFE_STATE" -perm -004)" ]
check "or a takeout" [ -z "$(find "$V/Firesafe-A/$(newest_on Firesafe-A)" -perm -004)" ]

fresh "heartbeats"
day 0
check "no heartbeat without HEARTBEAT_URL" refute grep -qs '^curl' "$STUB_CALLS"
echo 'HEARTBEAT_URL=https://hc-ping.example/abc' >>"$PROTON_FIRESAFE_CONFIG"
: >"$STUB_CALLS"
day 1
check "a heartbeat at the start and end of every run" \
    [ "$(grep -c '^curl .* https://hc-ping.example/abc$' "$STUB_CALLS")" -eq 2 ]
check "curl reads no ~/.curlrc" [ "$(grep -c '^curl -q ' "$STUB_CALLS")" -eq 2 ]
with STUB_CURL_FAIL=1 day 2
check "a failed heartbeat does not stop the run" [ $? -eq 0 ]
check "but is logged" log_says "heartbeat to https://hc-ping.example/abc failed"
: >"$STUB_CALLS"
day 3 status >/dev/null
check "other commands send no heartbeat" refute grep -qs '^curl' "$STUB_CALLS"

# ---- the launcher ---------------------------------------------------------------

if command -v cc >/dev/null 2>&1; then
    echo "# the launcher"
    cat >"$work/fake-firesafe" <<'EOF'
#!/bin/sh
printf '%s\n' "$0" "$@" >"$LAUNCH_OUT"
[ -z "${LAUNCH_KILL:-}" ] || kill -TERM $$
exit "${LAUNCH_STATUS:-0}"
EOF
    chmod +x "$work/fake-firesafe"
    cc -DSCRIPT="\"$work/fake-firesafe\"" -o "$work/launch" "$here/../proton-firesafe-launch.c"
    cc -DSCRIPT="\"$work/nonexistent\"" -o "$work/launch-nothing" "$here/../proton-firesafe-launch.c"

    LAUNCH_OUT="$work/launch.out" "$work/launch" run 'two words'
    check "runs the script compiled into it" [ "$(sed -n 1p "$work/launch.out")" = "$work/fake-firesafe" ]
    check "passes its arguments on" [ "$(sed -n '2,3p' "$work/launch.out" | tr '\n' '|')" = "run|two words|" ]
    LAUNCH_OUT=/dev/null LAUNCH_STATUS=3 "$work/launch" run
    check "exits as the script does" [ $? -eq 3 ]
    LAUNCH_OUT=/dev/null LAUNCH_KILL=1 "$work/launch" run
    check "exits 128 + n when the script is killed by signal n" [ $? -eq 143 ]
    "$work/launch-nothing" run 2>/dev/null
    check "exits 127 when there is no script" [ $? -eq 127 ]
else
    echo "# skipping the launcher: no cc"
fi

# ---- make install -----------------------------------------------------------------

if command -v make >/dev/null 2>&1; then
    echo "# make install"
    src="$work/src"
    mkdir "$src"
    cp "$here/../Makefile" "$here/../proton-firesafe" "$here/../proton-firesafe.1" \
        "$here/../proton-firesafe-launch.c" "$here/../config.example" "$src"

    # make in the copy, untouched by the settings of a make running the tests.
    in_src() {
        (
            unset MAKEFLAGS MFLAGS MAKELEVEL
            cd "$src" && make PREFIX=/usr/local LOCALSTATEDIR=/var \
                DESTDIR="$work/dest" AGENT_USER="$(id -un)" "$@"
        ) >"$work/make.out" 2>&1
    }
    # Whether make install refuses, saying why, and installs nothing.
    install_refuses() {
        rm -rf "$work/dest"
        ! in_src install "$@" && grep -q 'Run make first' "$work/make.out" &&
            [ ! -e "$work/dest" ]
    }
    # age FILE MINUTE: set a file's time, to the second.
    age() { touch -t "2026110203$2.00" "$src/$1"; }

    check "make install refuses before make" install_refuses
    # A stand-in for the launcher, so that this needs no compiler.
    in_src proton-firesafe.out .script.conf .launch.conf
    echo launcher >"$src/proton-firesafe-launch"

    for f in proton-firesafe proton-firesafe.out proton-firesafe-launch.c proton-firesafe-launch
    do
        age "$f" 17
    done
    check "make install takes files built in the second their sources changed" in_src install
    check "and installs the script" \
        cmp -s "$src/proton-firesafe.out" "$work/dest/usr/local/bin/proton-firesafe"
    check "and the launcher" \
        cmp -s "$src/proton-firesafe-launch" "$work/dest/usr/local/libexec/proton-firesafe-launch"

    age proton-firesafe 18
    check "but refuses if the script has changed since" install_refuses
    age proton-firesafe 17
    age proton-firesafe-launch.c 18
    check "or the launcher's source has" install_refuses
    age proton-firesafe-launch.c 17
    mv "$src/proton-firesafe-launch" "$src/aside"
    check "or the launcher is missing" install_refuses
    mv "$src/aside" "$src/proton-firesafe-launch"
    mv "$src/proton-firesafe.out" "$src/aside"
    check "or the script is" install_refuses
    mv "$src/aside" "$src/proton-firesafe.out"
    check "or the settings differ" install_refuses PREFIX=/opt/elsewhere
else
    echo "# skipping make install: no make"
fi

echo "1..$tests"
[ "$failures" -eq 0 ] || echo "# $failures of $tests tests failed"
[ "$failures" -eq 0 ]
