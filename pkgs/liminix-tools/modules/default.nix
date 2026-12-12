# The one place that turns a set of `.ko` trees into a loadable module
# tree. In this repo `pkgs/kmodloader` goes through it: the oneshot that
# insmods after s6 is up (TFTP/phram images, wlan.module). A composition
# that needs the same tree for something else - loading modules from an
# /etc/rc-init.d hook, say - asks for it rather than copying the shell.
#
# Reached as `pkgs.liminix.modules.build pkgs { roots = ...; targets = ...; }`.
# `roots` is a list of trees containing `*.ko` somewhere (the `modulesupport`
# output of a kernel, or a `pkgs/kernel-module` output) and `targets` are
# modprobe names - `qca-ssdk`, not `qca-ssdk.ko`.
#
# Output:
#   lib/modules/0.0/*.ko   the load-order closure, plus modules.* metadata;
#                          modules outside the closure are not shipped
#   load-order             one path relative to lib/modules per line,
#                          e.g. "0.0/qca-ssdk.ko", dependencies first
#   load.sh / unload.sh    insmod/rmmod those from $O, where $O defaults
#                          to <tree>/lib/modules
{
  lib,
  runCommand,
  pkgsBuildBuild,
  # the caller's business. The defaults are what make partial application
  # work at all: Nix refuses to apply a function whose required arguments
  # are not all present, so `pkgs.liminix.modules.build pkgs` can only
  # return a builder if these are optional.
  roots ? [ ],
  targets ? [ ],
  moduleArgs ? { },
}:
let
  inherit (lib) concatStringsSep;
  moduleArgCases = concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: args: "${lib.escapeShellArg name}) args=${lib.escapeShellArg args} ;;"
    ) moduleArgs
  );
in
runCommand "kernel-modules"
  {
    nativeBuildInputs = with pkgsBuildBuild; [
      kmod
      gawk
    ];
    # Passed as files so that neither the roots nor the target names have
    # to survive shell quoting.
    passAsFile = [
      "moduleRoots"
      "moduleTargets"
    ];
    moduleRoots = concatStringsSep "\n" (map toString roots);
    moduleTargets = concatStringsSep "\n" targets;
  }
  ''
    set -eu
    # A target the tree has no module for must fail the build: without
    # pipefail, the awk reading modprobe's output drops its "not found"
    # status and a wrong name ships an image missing that module. A target
    # the kernel built in is not a failure - modprobe exits 0 and prints
    # "builtin <name>", which the awk discards.
    set -o pipefail
    mkdir -p "$out/lib/modules/0.0"
    stage=$(mktemp -d)
    mkdir -p "$stage/lib/modules/0.0"

    # `|| test -n` on both loops: the lists have no trailing newline, and
    # plain `while read` would read the last entry but never visit it.
    while read -r root || test -n "$root"; do
      test -n "$root" || continue
      # a kernel tree keeps its .ko files beside the sources and a module
      # package keeps them under lib/modules, so they are collected flat:
      # 0.0/ is the layout modprobe looks for. The same module name from
      # two roots is a conflict rather than a merge - modprobe would load
      # whichever one won and the image would carry the wrong binary, so
      # an identical duplicate is skipped and a differing one is fatal.
      while IFS= read -r ko; do
        base=''${ko##*/}
        if test -e "$stage/lib/modules/0.0/$base"; then
          cmp -s "$ko" "$stage/lib/modules/0.0/$base" || {
            echo "duplicate module $base: $ko differs from the one already collected" >&2
            exit 1
          }
        else
          cp "$ko" "$stage/lib/modules/0.0/$base"
        fi
      done < <(find "$root" -name '*.ko')
      # a kernel tree carries modules.* metadata, a module package only
      # its .ko files; Module.symvers is deliberately not copied here
      for meta in "$root"/modules.*; do
        test -e "$meta" && cp "$meta" "$stage/lib/modules/0.0/" || true
      done < /dev/null
    done < "$moduleRootsPath"

    # the devname map needs a /dev we do not have
    rm -f "$stage/lib/modules/0.0/modules.devname"
    depmod -b "$stage" 0.0

    # `modprobe --show-depends` prints "insmod /<top>/lib/modules/0.0/x.ko
    # [args]". Keep the part below lib/modules: that is how the tree is
    # found once it is mounted or embedded at /lib/modules. Resolve against
    # the staging tree, which still has every module from every root.
    while read -r target || test -n "$target"; do
      test -n "$target" || continue
      modprobe -S 0.0 -d "$stage" --show-depends "$target" \
        | awk '$1 == "insmod" {
                 i = index($2, "/lib/modules/")
                 if (i) print substr($2, i + length("/lib/modules/"))
               }'
    done < "$moduleTargetsPath" | awk '!seen[$0]++' > "$out/load-order"

    # An empty load-order is legitimate: every target built in is caught by
    # the pipefail above, so reaching this line means modprobe resolved
    # them all.

    # Ship only the closure. A kernel's modulesupport tree carries every
    # module it built, and two trees built from the same roots would
    # otherwise each copy all of them into the image.
    while read -r rel || test -n "$rel"; do
      test -n "$rel" || continue
      mkdir -p "$out/lib/modules/''${rel%/*}"
      cp "$stage/lib/modules/$rel" "$out/lib/modules/$rel"
    done < "$out/load-order"

    # modprobe needs to know which targets are built in even though they
    # have no .ko here; depmod regenerates the rest to match the trimmed
    # tree.
    for meta in modules.builtin modules.builtin.modinfo; do
      test -e "$stage/lib/modules/0.0/$meta" &&
        cp "$stage/lib/modules/0.0/$meta" "$out/lib/modules/0.0/$meta" || true
    done
    depmod -b "$out" 0.0

    test "$(find "$out/lib/modules/0.0" -name '*.ko' | wc -l)" -eq \
      "$(wc -l < "$out/load-order")"

    {
      echo '#!/bin/sh'
      echo 'O=''${O:-'$out'/lib/modules}'
      echo 'while read -r rel; do'
      echo '  module=''${rel##*/}'
      echo '  module=''${module%.ko}'
      echo '  args='
      echo '  case "$module" in'
      printf '%s\n' ${lib.escapeShellArg moduleArgCases}
      echo '  esac'
      echo '  cmdline_args='
      echo '  for arg in $(cat /proc/cmdline); do'
      echo '    case "$arg" in'
      echo '      "$module".*=*) cmdline_args="$cmdline_args ''${arg#*.}" ;;'
      echo '    esac'
      echo '  done'
      echo '  insmod "$O/$rel" $args $cmdline_args'
      echo 'done < "$O/../../load-order"'
    } > $out/load.sh
    {
      echo '#!/bin/sh'
      echo 'O=''${O:-'$out'/lib/modules}'
      tac $out/load-order | sed 's,^,rmmod $O/,g'
    } > $out/unload.sh
    chmod 0755 $out/load.sh $out/unload.sh
  ''
