# The modprobe names an image's module tree loads, as three groups.
# `pkgs.liminix.modules.build` takes a list of these and lets depmod work out
# the order; ax6600-rootfs loads the `all` tree from rc-init.d before s6-rc and
# keeps a oneshot as firewall's dependency anchor.
#
# A target whose .ko the image's kernel does not build is a *build failure*,
# not a no-op: modules.build runs `modprobe --show-depends` for every name.
# That is why each target belongs to the group of images that build it:
#
#   * `wired` - conntrack/netfilter plus the NSS drivers. Every image builds
#     these.
#   * `wireless` - the AHB radio. It must be available during boot.
#   * `qcn` - the PCI QCN9074. It is loaded on demand by qcn-up after boot,
#     not from rc-init like the first two groups.
#
# Not here: the nft_* modules. They arrive through
# config.firewall.kernelModuleTargets, which the image appends to this list and
# then points firewall.kernelModules at, so one tree loads both and firewall
# does not build a second kmodloader.
let
  # ath11k calls symbols exported by qca-nss-drv; wired loads first.
  wired = [
    "nf_conntrack"
    "nf_defrag_ipv4"
    "nf_defrag_ipv6"
    "nf_nat"
    # ECM's classifier reads the conntrack DSCPREMARK extension; the kernel's
    # xt_DSCP target and xt_dscp match are what write and read it, and the
    # kernel autoloads them when nft rules use them. targets is now the set
    # of load-order roots whose closure is shipped, so listing both here keeps
    # their modules in the image for that autoload to find.
    "xt_DSCP"
    "xt_dscp"
    "qca-ssdk"
    "qca-nss-dp"
    "qca-nss-drv"
    "qca-nss-pppoe"
    "ecm"
  ];

  wireless = [
    "qcom_q6v5_wcss_sec"
    "ath11k_ahb"
  ];

  qcn = [
    "qrtr-mhi"
    "ath11k_pci"
  ];
in
{
  inherit wired wireless qcn;
  all = wired ++ wireless;
}
