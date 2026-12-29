#!/usr/bin/env bash
set -o pipefail

ssh_command=${SSH_COMMAND-ssh}

root_prefix=/
verbose=true

while [[ $# -gt 0 ]]; do
    case $1 in
	-r|--root)
	    root_prefix="$2"
	    shift
	    shift
	    ;;
	-q|--quiet)
	    verbose=""
	    shift
	    ;;
	-*|--*)
	    echo "Unknown option $1"
	    exit 1
	    ;;
	*)
	    if test -z "$target_host"; then
		target_host="$1"
	    else
		paths+=("$1") # save positional arg
	    fi
	    shift # past argument
	    ;;
    esac
done

progress() {
    if [ -n "$verbose" ]; then
	echo "$@"
    fi
}

if [ -z "$target_host" ] ; then
    echo Usage: min-copy-closure [--root /mnt] target-host paths
    exit 1
fi

if [ -z "$IN_NIX_BUILD" ] ; then
    # can't run nix-store in a derivation, so we have to
    # skip the requisites when running tests in hydra
    paths=$(nix-store -q --requisites "$paths")
fi
needed=()

coproc remote {
    ${ssh_command} -C -T ${target_host}
}

exec 10>&${remote[1]}

for p in $paths; do
    progress  -n Checking $(basename $p) ...
    printf 'test -e %s%s && echo skip || echo %s\n' "$root_prefix" "$p" "$p" >&10
    if ! read n <&${remote[0]} || [ -z "$n" ]; then
	echo "query failed" >&2
	exit 1
    fi
    case $n in
	skip)
	    progress skip
	    ;;
	*)
	    needed+=("$n")
	    progress will copy
	    ;;
    esac
done

if [ "${#needed[@]}" -eq 0 ] ; then
    echo Nothing to copy
	echo Consider if next step should continue
	echo Next step: install
    exit 0
fi

manifest=$(mktemp)
trap 'rm -f "$manifest"' EXIT

find "${needed[@]}" > "$manifest" || exit 1

stats=$(LC_ALL=C find "${needed[@]}" -printf '%y\t%s\t%p\0' | LC_ALL=C awk '
BEGIN { RS = "\0" }
{
    i = index($0, "\t")
    if (i == 0) next
    t = substr($0, 1, i - 1)
    rest = substr($0, i + 1)
    j = index(rest, "\t")
    if (j == 0) next
    sz = substr(rest, 1, j - 1)
    path = substr(rest, j + 1)
    n++
    data = (t == "f" || t == "l") ? sz : 0
    total += 110 + int((length(path) + 1 + 3) / 4) * 4
    total += int((data + 3) / 4) * 4
}
END {
    total += 122
    total = int((total + 511) / 512) * 512
    printf "%d %d\n", n, total
}') || exit 1
read -r file_count total_bytes <<< "$stats"
package_count=${#needed[@]}
size_mib=$(awk -v b="$total_bytes" 'BEGIN { printf "%.1f", b / 1048576 }')
progress "copying $package_count packages, $file_count files (${size_mib} MiB) ..."

# extract on the remote, reporting cpio's exit status on the ssh channel
printf '(cd %s && cpio -d -i >/dev/console); echo "__cpio_rc=$?"\n' "$root_prefix" >&10

pv_opts=(-s "$total_bytes")
if [ -n "$verbose" ]; then
    pv_opts+=(-f -p -t -e -r -b)
else
    pv_opts+=(-q)
fi
if ! cpio -H newc -o --quiet < "$manifest" | @pv@ "${pv_opts[@]}" >&10; then
    if [ -n "$verbose" ]; then
	printf '\n' >&2
    fi
    echo "copy failed" >&2
    exit 1
fi
if [ -n "$verbose" ]; then
    printf '\n' >&2
fi

cpio_rc=""
while :; do
    if ! IFS= read -r line <&${remote[0]}; then
	break
    fi
    case "$line" in
	__cpio_rc=*)
	    cpio_rc=${line#__cpio_rc=}
	    break
	    ;;
	*)
	    # ignore any noise printed on stdout before the status marker
	    ;;
    esac
done
if ! [[ "$cpio_rc" =~ ^[0-9]+$ ]] || [ "$cpio_rc" -ne 0 ]; then
    echo "copy failed" >&2
    exit 1
fi

# make sure the connection hasn't died
if ! printf 'echo finished\n' >&10; then
    echo "copy failed" >&2
    exit 1
fi
if ! IFS= read -r n <&${remote[0]} || [ "$n" != "finished" ]; then
    echo "copy failed" >&2
    exit 1
fi
echo "$n"
