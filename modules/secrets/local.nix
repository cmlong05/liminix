# A secrets source that reads a plain JSON file from the running system
#
{
  liminix,
  lib,
  json-to-fstree,
}:
{
  name,
  path,
  seed ? null,
  interval ? 1,
}:
let
  inherit (liminix.services) longrun;
  pathStr = toString path;
  nameStr = toString name;
  path' = lib.escapeShellArg pathStr;
  dir' = lib.escapeShellArg (builtins.dirOf pathStr);
  name' = lib.escapeShellArg nameStr;
  lastGood' = lib.escapeShellArg "/run/${nameStr}.last-good";
  seed' = if seed != null then lib.escapeShellArg (toString seed) else "";

  seed-source = lib.optionalString (seed != null) ''
    seed_s=${seed'}
  '';
  seed-branch = lib.optionalString (seed != null) ''
    else
      if ! test -e "$path_s" ; then
        seed_tmp="$dir_s/.$name_s.seed.tmp"
        if cp "$seed_s" "$seed_tmp" 2>/dev/null && chmod 0600 "$seed_tmp" && mv -f "$seed_tmp" "$path_s" ; then
          :
        else
          rm -f "$seed_tmp" 2>/dev/null || true
        fi
      fi
      if ${json-to-fstree}/bin/json-to-fstree "file://$seed_s" ${placeholder "out"} ; then
        published=1
      fi
  '';
in
longrun {
  inherit name;
  buildInputs = [ json-to-fstree ];
  notification-fd = 10;
  run = ''
    ( in_outputs ${name'}
      path_s=${path'}
      dir_s=${dir'}
      name_s=${name'}
      last_good_s=${lastGood'}
      ${seed-source}
      ready=
      while : ; do
        published=
        if test -e "$path_s" && ${json-to-fstree}/bin/json-to-fstree "file://$path_s" ${placeholder "out"} ; then
          published=1
          last_good_tmp="$last_good_s.tmp"
          if cp "$path_s" "$last_good_tmp" 2>/dev/null && chmod 0600 "$last_good_tmp" && mv -f "$last_good_tmp" "$last_good_s" ; then
            :
          else
            rm -f "$last_good_tmp" 2>/dev/null || true
          fi
        elif test -e "$last_good_s" && ${json-to-fstree}/bin/json-to-fstree "file://$last_good_s" ${placeholder "out"} ; then
          published=1
        ${seed-branch}
        fi
        if test -n "$published" && test -z "$ready" ; then
          if echo ready >&10 ; then
            ready=1
          fi
        fi
        sleep ${builtins.toString (interval * 60)}
      done
    )
  '';
}
