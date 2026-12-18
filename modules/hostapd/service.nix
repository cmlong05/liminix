{
  liminix,
  svc,
  hostapd,
  iw,
  output-template,
  writeText,
  lib,
}:
{ interface, params, txpower ? null, controller ? null, watch ? null }:
let
  inherit (liminix.services) longrun;
  inherit (lib) concatStringsSep mapAttrsToList;
  inherit (builtins)
    filter
    attrValues
    ;

  # This is not a friendly interface to configuring a wireless AP: it
  # just passes everything straight through to the hostapd config.
  # When we've worked out what the sensible options are to expose,
  # we'll add them as top-level attributes and rename params to
  # extraParams

  name = "${interface.name}.hostapd";
  defaults = {
    driver = "nl80211";
    logger_syslog = "-1";
    logger_syslog_level = 1;
    ctrl_interface = "/run/${name}";
    ctrl_interface_group = 0;
  };
  attrs = defaults // params;
  isOutputRef = o: builtins.isFunction o || (builtins.isAttrs o && o ? __functor);
  literal_or_output =
    o:
    if isOutputRef o then
      "output(${builtins.toJSON (o "service")}, ${builtins.toJSON (o "path")})"
    else
      builtins.toJSON o;

  conf = (
    writeText "hostapd.conf.in" (
      (concatStringsSep "\n" (mapAttrsToList (n: v: "${n}={{ ${literal_or_output v} }}") attrs)) + "\n"
    )
  );
  service = longrun {
    inherit name controller;
    dependencies = [ interface ];
    run = ''
      mkdir -p /run/${name}
      chmod 0700 /run/${name}
      if ! ${output-template}/bin/output-template '{{' '}}' < ${conf} > /run/${name}/hostapd.conf.new; then
        echo "${name}: failed to expand hostapd config template" >&2
        exit 1
      fi
      if [ ! -s /run/${name}/hostapd.conf.new ]; then
        echo "${name}: expanded hostapd config is empty" >&2
        exit 1
      fi
      mv /run/${name}/hostapd.conf.new /run/${name}/hostapd.conf
      ${
        if txpower == null then
          ""
        else
          ''
            phy=$(cat /sys/class/net/$(output ${interface} ifname)/phy80211/name)
            if ! ${iw}/bin/iw phy "$phy" set txpower limit ${toString (txpower * 100)}; then
              echo "${name}: failed to set txpower limit to ${toString txpower} dBm on $phy" >&2
              exit 1
            fi
          ''
      }
      exec ${hostapd}/bin/hostapd -i $(output ${interface} ifname) -P /run/${name}/hostapd.pid -S /run/${name}/hostapd.conf
    '';
  };
  watchList = if watch != null then watch else filter isOutputRef (attrValues attrs);
in
svc.secrets.subscriber.build {
  inherit service;
  watch = watchList;
  action = "restart-all";
}
