{
  liminix,
  lib,
  lim,
  s6,
  s6-rc,
  watch-outputs,
  s6-rc-up-tree,
}:
{
  watch,
  service,
  action,
  dontWait ? [ ],
  wait-timeout ? null,
}:
let
  inherit (liminix.services) longrun;
  inherit (builtins) map;
  inherit (lib) optional concatStringsSep;
  inherit (service) name;

  restart-flag =
    {
      restart = "-r";
      restart-all = "-R";
      "hup" = "-s 1";
      "int" = "-s 2";
      "quit" = "-s 3";
      "kill" = "-s 9";
      "term" = "-s 15";
      "winch" = "-s 20";
      "usr1" = "-s usr1";
      "usr2" = "-s usr2";
    }
    .${action};

  watcher =
    let
      name' = "restart-${name}";
      refs = concatStringsSep " " (map (s: "${s "service"}:${s "path"}") watch);
    in
    longrun {
      name = name';
      run = ''
        dir=/run/service/${name}
        
        # oneshot services have no supervise directory to wait for
        if test -d $dir ; then
          echo waiting for $dir
          if test -e $dir/notification-fd; then flag="-U"; else flag="-u"; fi
          ${if wait-timeout == null then ''
            # A service that never becomes ready blocks the watcher (and
            # so no output change is ever noticed) until s6 restarts it.
            ${s6}/bin/s6-svwait $flag $dir || exit
          '' else ''
            # s6-rc may have downed the service after its timeout-up; do
            # not wait forever for readiness, or a value that appears
            # later would never be seen.
            ${s6}/bin/s6-svwait -t ${toString wait-timeout} $flag $dir || true
          ''}
        fi

        PATH=${s6-rc}/bin:${s6}/bin:${s6-rc-up-tree}/bin:$PATH
        ${watch-outputs}/bin/watch-outputs ${restart-flag} ${name} ${refs}
      '';
    };

  # match by name, not structural equality: comparing service values
  # with == is fragile when they contain non-comparable members
  dontWaitNames = map (w: w.name) dontWait;
in
service.overrideAttrs (o: {
  buildInputs = (lim.orEmpty o.buildInputs) ++ optional (watch != [ ]) watcher;
  dependencies =
    (lim.orEmpty o.dependencies)
    ++ optional (watch != [ ]) watcher
    ++ map (s: s "service") (
      builtins.filter (s: !(builtins.elem (s "service").name dontWaitNames)) watch
    );
})
