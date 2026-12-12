{
  liminix,
  lib,
}:
{
  target,
  via,
  interface ? null,
  metric,
  wait-for ? null,
  wait-time ? 20,
}:
let
  inherit (liminix.services) longrun;
  inherit (lib) optional optionalString;
  with_dev = if interface != null then "dev $(output ${interface} ifname)" else "";
  target_hash = builtins.substring 0 12 (builtins.hashString "sha256" target);
  via_hash = builtins.substring 0 12 (builtins.hashString "sha256" via);
in
longrun {
  name = "route-${target_hash}-${
    builtins.substring 0 12 (
      builtins.hashString "sha256" "${via_hash}-${if interface != null then interface.name else ""}"
    )
  }";
  # via 和 wait-for 都是调用方给的 shell 表达式（"$(output ...)"），只能原样展开，
  # 转义后赋值得到的是字面量。IPv6 对端地址要等 IPV6CP 协商完才有，而 WAN 服务在
  # IPv4 通了之后就算是起来了。oneshot 超时后 exit 0 会被记为已 up，之后下一跳
  # 出现也不会再装路由；改成长期运行的服务，每 wait-time 秒重试一次，装好后常驻。
  # 依赖它的服务不会因失败被跳过（它们本来就没有需要等待这条路由的）。
  run = ''
    while : ; do
      ${optionalString (wait-for != null) ''
        if ! test -e "${wait-for}" ; then sleep ${toString wait-time} ; continue ; fi
      ''}
      via="${via}"
      if test -n "$via" && ip route replace ${target} via "$via" metric ${toString metric} ${with_dev} ; then
        break
      fi
      sleep ${toString wait-time}
    done
    while : ; do sleep 86400 & wait ; done
  '';
  # 不查 via：WAN 停掉后它的输出已经不可读，按 target/metric/dev 匹配即可，
  # 设备消失时内核也已经清掉这条路由。
  finish = ''
    ip route del ${target} metric ${toString metric} ${with_dev} || true
  '';
  dependencies = [ ] ++ optional (interface != null) interface;
}
