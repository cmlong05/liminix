{
  liminix,
  dnsmasq,
  serviceFns,
  lib,
  svc,
}:
{
  interface,
  user,
  domain,
  group,
  ranges,
  hosts,
  upstreams,
  resolvconf,
  resolvFile,
  hostsFile,
  addnHosts,
  localDomains,
}:
let
  name = "${interface.name}.dnsmasq";
  inherit (liminix.services) longrun;
  inherit (lib) concatStrings concatStringsSep escapeShellArg mapAttrsToList;
  hostOpt =
    name:
    {
      mac,
      v4,
      v6,
      leasetime,
    }:
    let
      v6s = concatStrings (map (a: ",[${a}]") v6);
    in
    "--dhcp-host=${mac},${v4}${v6s},${name},${builtins.toString leasetime}";
  autoconfig = svc.ipv6.autoconfig.build {
    inherit interface;
    role = "router";
  };
in
longrun {
  inherit name;
  dependencies = [
    interface
    autoconfig
  ];
  run = ''
    ${dnsmasq}/bin/dnsmasq \
    --user=${user} \
    --domain=${domain} \
    --group=${group} \
    --interface=$(output ${interface} ifname) \
    --bind-interfaces \
    ${lib.concatStringsSep " " (builtins.map (r: "--dhcp-range=${r}") ranges)} \
    ${lib.concatStringsSep " " (builtins.map (r: "--server=${r}") upstreams)} \
    ${lib.concatStringsSep " " (builtins.map (d: "--local=/${d}/") localDomains)} \
    --keep-in-foreground \
    --dhcp-authoritative \
    ${
      if resolvFile != null then
        "--resolv-file=${escapeShellArg resolvFile}"
      else if resolvconf != null then
        "--resolv-file=$(output_path ${resolvconf} resolv.conf)"
      else
        "--no-resolv"
    } \
    ${lib.concatStringsSep " " (mapAttrsToList hostOpt hosts)} \
    ${if hostsFile != null then "--dhcp-hostsfile=${escapeShellArg hostsFile}" else ""} \
    ${lib.concatStringsSep " " (map (f: "--addn-hosts=${escapeShellArg f}") addnHosts)} \
    --no-hosts \
    --log-dhcp \
    --enable-ra \
    --log-facility=- \
    --dhcp-leasefile=$(mkstate ${name})/leases \
    --pid-file=/run/${name}.pid
  '';
}
