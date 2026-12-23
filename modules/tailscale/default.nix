## Tailscale
## =========
##
## WireGuard-based mesh VPN. Provides the tailscaled daemon and, only if
## an auth key is supplied, a one-shot login at boot: without one the
## first `tailscale up` is run by hand on the running system, and the
## node state that keeps that login alive lives under stateDir.

{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (pkgs) liminix;
  inherit (pkgs.pseudofile) dir symlink;
in
{
  options.system.service.tailscale = mkOption {
    type = liminix.lib.types.serviceDefn;
  };

  config = lib.mkMerge [
    {
      # tailscaled creates tailscale0 through /dev/net/tun
      kernel.config.TUN = "y";

      # tailscaled cannot be driven from a shell without it; the list is
      # a listOf, so this appends to whatever the composition sets
      defaultProfile.packages = [ pkgs.tailscale ];

      # tailscale and tailscaled both default to
      # /var/run/tailscale/tailscaled.sock; /var/run pointing at /run is
      # what lets them agree on a root that is read-only apart from /run
      filesystem = dir {
        var = dir {
          run = symlink "/run";
        };
      };

      system.service.tailscale = config.system.callService ./service.nix {
        name = mkOption {
          type = types.str;
          default = "tailscale";
        };
        stateDir = mkOption {
          type = types.path;
          default = "/var/lib/tailscale";
          description = ''
            where the node key and the rest of tailscaled's state live. The
            service tightens this directory to 0700, so do not point it at a
            shared directory. If it is unwritable, state falls back to a
            separate /run directory and the login is lost on reboot.
          '';
        };
        socket = mkOption {
          type = types.path;
          default = "/var/run/tailscale/tailscaled.sock";
          description = "CLI socket; its parent directory is kept separate from stateDir";
        };
        port = mkOption {
          type = types.port;
          default = 41641;
          description = ''
            UDP port tailscaled listens on; any firewall rule for direct
            connections must match it.
          '';
        };
        authKey = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            Tailscale auth key used for a login at boot. The value is
            written into the nix store and therefore into the image, so
            leaving it null and logging in by hand is usually the better
            trade.
          '';
        };
        upArgs = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = ''
            extra arguments for tailscale up, one argv element per list
            item. Values are passed literally, without shell expansion.
          '';
        };
      };
    }
    (lib.mkIf (config ? firewall) {
      # the firewall's default chains jump to these (see modules/firewall
      # /default-rules.nix), so importing this module is what brings the
      # rules in - and not importing it takes them out again
      #
      # appendRules throws for chains missing from the ruleset, so a
      # composition that replaces the default ruleset must carry the four
      # *-modules chains these names expect (or override firewall.rules
      # only partially)
      #
      # keyed on the interface rather than on saddr: with
      # --netfilter-mode=off tailscale installs no subnet-route SNAT, so
      # traffic forwarded between two advertised subnets arrives sourced
      # from the sender's LAN address and never matches 100.64.0.0/10.
      # tailscale0 is an encrypted tunnel whose peers the tailnet ACL
      # already gates, so the interface is the boundary to trust.
      firewall.appendRules = {
        input-ip4-modules = [
          "iifname \"tailscale0\" accept"
        ];
        forward-ip4-modules = [
          "iifname \"tailscale0\" accept"
          "oifname \"tailscale0\" accept"
        ];
        input-ip6-modules = [
          "iifname \"tailscale0\" accept"
        ];
        forward-ip6-modules = [
          "iifname \"tailscale0\" accept"
          "oifname \"tailscale0\" accept"
        ];
      };
    })
  ];
}
