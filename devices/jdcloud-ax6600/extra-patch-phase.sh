# 内核构建 extraPatchPhase 所用的原语集合：
#   - default.nix 按序调用这里的函数，完成打补丁与源码树装配
#   - kernel-checks.nix 依据各 SOURCES.nix 的 verify 记录生成检查调用
#
# 本文件被 source 而非直接执行：工作目录（解包后的内核源码树）、
# shell 与 errexit/pipefail 均继承自 stdenv 的 setup。

apply_patch() {
  patch -p1 --fuzz="$1" < "$2" || { echo "failed to apply $2"; exit 1; }
}

# Apply a patch whose rejected hunks are known and restored by a later
# compat patch. Exit code must be 0 or 1, only the named .rej files may be
# produced, and they must be non-empty; they are removed afterwards.
apply_patch_allow_rejects() {
  fuzz="$1"
  patchfile="$2"
  shift 2
  marker=".rej-marker.$$"
  touch "$marker"
  rc=0
  patch -p1 --fuzz="$fuzz" < "$patchfile" || rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
    rm -f "$marker"
    echo "failed to apply $patchfile (patch rc $rc)"
    exit 1
  fi
  for r in "$@"; do
    test -s "$r" || { rm -f "$marker"; echo "missing expected reject: $r ($patchfile)"; exit 1; }
  done
  for f in $(find . -name '*.rej' -newer "$marker"); do
    rel=${f#./}
    case " $* " in
      *" $rel "*) ;;
      *) rm -f "$marker"; echo "unexpected reject: $rel ($patchfile)"; exit 1 ;;
    esac
  done
  rm -f "$marker" "$@"
}

# Count occurrences of a needle that may span lines (compare check-patches.sh).
need_lines() {
  file="$1"; want="$2"; needle="$3"; label="$4"
  got=$(NEEDLE="$needle" awk '
    BEGIN { k = split(ENVIRON["NEEDLE"], pat, "\n") }
    { line[NR] = $0 }
    END {
      c = 0
      for (i = 1; i + k - 1 <= NR; i++) {
        for (j = 1; j <= k; j++)
          if (index(line[i + j - 1], pat[j]) == 0) break
        if (j > k) c++
      }
      print c
    }' "$file")
  test "$got" -eq "$want" || { echo "check failed: $label ($file): got $got want $want"; exit 1; }
}

# What a patch must have left in the tree. `need` greps a whole file,
# `need_once` requires exactly one occurrence of the needle, `need_file`
# only that the file exists.
need() {
  grep -q "$2" "$1" || { echo "check failed: $3 ($1)"; exit 1; }
}

need_once() {
  test "$(grep -c "$2" "$1" || true)" = 1 || { echo "check failed: $3 ($1)"; exit 1; }
}

need_file() {
  test -f "$1" || { echo "check failed: $2 ($1)"; exit 1; }
}

# `needle` within `window` lines from the line holding `anchor`. Some
# needles sit in short braced blocks, and some occur elsewhere in the same
# file too, so for those a whole-file grep would prove nothing.
in_entry() {
  awk -v anchor="$2" -v needle="$3" -v win="$5" '
    BEGIN { if (win == "") win = 25 }
    index($0, anchor) { hit = 1 }
    hit { if (index($0, needle)) found = 1
          if (found || ++n > win) exit }
    END { exit found ? 0 : 1 }
  ' "$1" || { echo "check failed: $4 ($1)"; exit 1; }
}

# Mainline's qcom,ipq6018-wcss-pil node has to still be in the tarball: 0905
# rewrites its body and 0906 uses it as trailing context.
require_wcss_pil_in_tarball() {
  grep -q "qcom,ipq6018-wcss-pil" arch/arm64/boot/dts/qcom/ipq6018.dtsi ||
    { echo "ipq6018 wcss compatible missing from ipq6018.dtsi"; exit 1; }
}

# --no-preserve=mode: the store's read-only directory modes would leave the
# source root unwritable for the .config write the configure phase does.
install_overlay() {
  cp -a --no-preserve=mode "$1"/. .
}
