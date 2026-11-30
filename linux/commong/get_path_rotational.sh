#!/bin/sh
##################################################################################
# Overview and Usage
##################################################################################
# get_path_rotational.sh - is the disk behind a PATH a spinning disk (HDD)?
#
# Why this exists: get_ssd_present answers "is there a fast SSD somewhere on key
# system paths". That is the wrong question for a machine with an SSD root and a
# separate HDD data disk: tuning for a download directory must follow the disk
# that directory actually lives on.
#
# Prints exactly one word:
#   true   the backing device is rotational, OR it could not be determined
#          (network filesystem, tmpfs, unreadable sysfs, VM disk that reports
#          rotational=1). Unknown is treated as "slow" on purpose: tuning for a
#          slow disk is harmless on a fast one, the reverse is not.
#   false  the backing device reports queue/rotational=0 (SSD / NVMe)
#
# Usage:
#   IS_HDD=$(sh "$GETTER_DIR"/get_path_rotational.sh --path "$QB_INPROGRESS_DIR")
# The path does not have to exist yet; the nearest existing parent is used.
# Works for partitions, LVM, LUKS (dm-crypt) and btrfs subvolumes.

path=""
while [ $# -gt 0 ]; do
    case "$1" in
        --path)   path="${2:-}"; shift 2 ;;
        --path=*) path="${1#--path=}"; shift ;;
        *) echo "get_path_rotational.sh: unknown option: $1" >&2; exit 2 ;;
    esac
done

[ -n "$path" ] || { echo "get_path_rotational.sh: --path is required" >&2; exit 2; }

# Walk up until something exists (the download dir may not be created yet).
while [ ! -e "$path" ] && [ "$path" != "/" ]; do
    path=$(dirname "$path")
done

# findmnt prints the source device of the filesystem holding the path.
# btrfs appends the subvolume in brackets (/dev/sda3[/@home]); strip it.
src=$(findmnt -n -o SOURCE --target "$path" 2>/dev/null | head -n 1)
src=${src%%\[*}

# Only real block devices can be rotational. Anything else -> "slow/unknown".
case "$src" in
    /dev/*) ;;
    *) echo true; exit 0 ;;
esac

# /dev/mapper/luks-xxxx is a symlink to /dev/dm-0; sysfs is keyed by the real name.
real=$(readlink -f "$src")
name=${real##*/}
sysdir=$(readlink -f "/sys/class/block/$name" 2>/dev/null)
[ -n "$sysdir" ] || { echo true; exit 0; }

# A partition (sda3) has no queue/ directory of its own; its parent disk (sda) does.
# Climb the sysfs tree until a queue/rotational file shows up.
while [ "$sysdir" != "/" ] && [ ! -r "$sysdir/queue/rotational" ]; do
    sysdir=$(dirname "$sysdir")
done

if [ -r "$sysdir/queue/rotational" ]; then
    if [ "$(cat "$sysdir/queue/rotational")" = "1" ]; then echo true; else echo false; fi
else
    echo true
fi

##################################################################################
# Notes
##################################################################################
# - POSIX sh on purpose: getters are called with `sh`, so no bashisms here.
# - multi-disk btrfs reports only the first device; good enough for tuning.
##################################################################################
# Useful Links
##################################################################################
# https://www.kernel.org/doc/html/latest/admin-guide/abi-testing.html (queue/rotational)
##################################################################################
# Troubleshooting/Debugging/Testing/Commands
##################################################################################
#   findmnt -n -o SOURCE --target /some/path        # which device backs a path
#   lsblk -o NAME,ROTA,TYPE,MOUNTPOINTS             # ROTA 1 = rotational
#   cat /sys/class/block/sda/queue/rotational
