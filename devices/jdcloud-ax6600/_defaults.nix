# AX6600 各站点配置的共同部分。
#
# 本文件不是站点配置，不能直接 `-c`：它求值出来是个函数，不是 attrset。
#
# 站点文件这样写：
#
#   import ./_defaults.nix {
#     hostname = "home-ax6600";
#     lan = { address = "10.10.0.1"; dhcpRange = "..."; dhcpHosts = { ... }; };
#     wan = { vlan = 41; pppoe = { username = "..."; password = "..."; }; };
#     wifi.bands = { "24g" = { ssid = "..."; password = "..."; }; ... };
#   }
#
# 覆盖项与这里按 attrset 深度合并：嵌套的 attrset 逐键合并，列表和标量
# 整体替换。站点因此只需写出与这里不同的部分。
#
# 站点必须自己给出 hostname、lan.address、lan.dhcpRange、wan.pppoe 和各
# band 的 ssid/password —— 这些刻意不设默认值，缺了就是构建报错，而不是
# 悄悄沿用别的站点的值。
overrides:
let
  defaults = {
    # 默认公钥取自构建机 ~/.ssh/id_ed25519.pub（注释为 ssh-keygen 默认）。
    # 首次启动作为 /var/lib/liminix/ssh-authorized-keys.json 的种子；
    # 设备上该文件可手改热轮换（下个轮询周期生效），已存在不会被覆盖；
    # 删除后在本次启动内先用 /run 缓存，重启后才重新种回这里的值。
    sshAuthorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOxn/J3ne0pSmahqWAWe7/6HI6gBCNhrNvAadkSi9ooH your_email@example.com"
    ];

    hardware = {
      rootDevice = "PARTLABEL=rootfs";
      usbRootDevice = "PARTLABEL=liminix-root";
    };

    # 构建期开关：把 s6 日志流也写进 pstore pmsg，重启后仍可读。
    # 改它需要重建镜像，不是改配置能生效的。
    persistentLogging = true;

    # 构建期开关：是否编入并启用 sing-box 透明代理。站点可在自己的
    # config-*.nix 里写 `singBox.enable = false;` 关掉。改它需要重建镜像。
    singBox = {
      enable = true;
    };

    lan = {
      prefixLength = 24;

      # dhcpHosts / dnsHosts / dnsLocalOnly 不在这里给默认值：它们是站点的事实（主机地址
      # 跟网段走），深度合并只会覆盖同名键，放了条目就会被别的站点继承
      # 成不属于自己网段的地址。站点要用时自行给出整张表。
    };

    wan = {
      # 上联口；其余四个有线口都是 LAN
      interface = "wan";

      # 构建期开关：上联口同时作 WAN/LAN VLAN trunk，PPPoE 落在 int.<vlan>
      singleLine = {
        enable = false;
      };

      # 上联口需要的 802.1Q tag；null 即不带 tag
      vlan = null;

      # 光猫管理地址在未打标一侧，ppp0 到不了它，路由器在该子网取一个地址
      ont = {
        address = "192.168.1.2";
        prefixLength = 24;
      };

      # 同一条 PPPoE 上跑 DHCPv6-PD，再把前缀用 SLAAC 发给 LAN
      ipv6 = {
        enable = true;
      };

      # 额外的上游解析器
      extraResolvers = [
        "223.5.5.5"
        "119.29.29.29"
      ];
    };

    wifi = {
      countryCode = "CN";

      # 构建期开关：false 则开机不启 AP，留给手工
      autostart = true;

      # band 按 AHB pdev 划分。ssid 与 password 每站点不同，密文模式
      # （wpa2 | wpa2-wpa3 | open，构建期确定）和射频参数三站点一致。
      bands = {
        "24g" = {
          hw_mode = "g";
          channel = "6";
          txpower = 20;
          # The AHB 2.4G pdev is 2x2 11ax, so it gets the same HE setup as
          # the 5G bands. There is no VHT on 2.4G, so vht_capab is absent.
          # ht_capab has to be explicit as well: hostapd advertises the HT
          # capability field exactly as configured (default 0), so the value
          # has to list every capability we want (LDPC is not advertised here).
          ieee80211ax = 1;
          ht_capab = "[HT40+][SHORT-GI-20][SHORT-GI-40]";
          he_su_beamformer = 1;
          he_su_beamformee = 1;
          he_mu_beamformer = 1;
          security = "wpa2";
        };
        "58g" = {
          hw_mode = "a";
          channel = "149";
          txpower = 26;
          ieee80211ac = 1;
          ieee80211ax = 1;
          ht_capab = "[HT40+][SHORT-GI-20][SHORT-GI-40]";
          # hostapd advertises VHT caps exactly as given here (the default
          # is 0, so without this no AC capability is advertised at all),
          # and clears the HE beamformer bits from the firmware caps unless
          # he_*_beamformer is set. Both have to be explicit to enable
          # beamforming. The AHB 5G pdev's firmware advertises SU/MU
          # beamformer but NOT SU beamformee (VHT cap 0x338909b2 on
          # phy0), and hostapd refuses to start if a configured bit is
          # absent, so BFEE and BF-ANTENNA are deliberately left out.
          # Sounding dimensions are 2 (the firmware reports 1).
          vht_capab = "[MAX-MPDU-7991][SU-BEAMFORMER][SOUNDING-DIMENSION-2][RXLDPC][SHORT-GI-80][MAX-A-MPDU-LEN-EXP3][RX-ANTENNA-PATTERN][TX-ANTENNA-PATTERN][TX-STBC-2BY1][RX-STBC-1][MU-BEAMFORMER]";
          he_su_beamformer = 1;
          he_su_beamformee = 1;
          he_mu_beamformer = 1;
          vht_oper_chwidth = 1;
          vht_oper_centr_freq_seg0_idx = 155;
          he_oper_chwidth = 1;
          he_oper_centr_freq_seg0_idx = 155;
          security = "wpa2";
        };
        "52g" = {
          hw_mode = "a";
          channel = "36";
          # 20 dBm limit for the 160 MHz block on channels 36-64.
          txpower = 20;
          ieee80211ac = 1;
          ieee80211ax = 1;
          # 160 MHz on channels 36-64 (centre 50). Channels 52-64 are DFS
          # in CN, so ieee80211d/h enable regulatory + radar detection and
          # hostapd performs CAC at AP start; the AP may move away if radar
          # is detected. Keep ieee80211d=1 when ieee80211h=1 is set.
          ieee80211d = 1;
          ieee80211h = 1;
          ht_capab = "[HT40+][SHORT-GI-20][SHORT-GI-40]";
          # Same beamforming setup as 5.8G, but the QCN9074 is 4x4, hence
          # BF-ANTENNA-4 / SOUNDING-DIMENSION-4 (4 STS), plus the 160 MHz
          # bits: on the initial bring-up (not a channel switch) hostapd
          # does not add VHT_CAP_SUPP_CHAN_WIDTH_160MHZ by itself, so
          # [VHT160] is required for vht_oper_chwidth = 2 to be consistent.
          vht_capab = "[MAX-MPDU-7991][SU-BEAMFORMEE][SU-BEAMFORMER][BF-ANTENNA-4][SOUNDING-DIMENSION-4][RXLDPC][SHORT-GI-80][SHORT-GI-160][VHT160][MAX-A-MPDU-LEN-EXP3][RX-ANTENNA-PATTERN][TX-ANTENNA-PATTERN][TX-STBC-2BY1][RX-STBC-1][MU-BEAMFORMER]";
          he_su_beamformer = 1;
          he_su_beamformee = 1;
          he_mu_beamformer = 1;
          vht_oper_chwidth = 2;
          vht_oper_centr_freq_seg0_idx = 50;
          he_oper_chwidth = 2;
          he_oper_centr_freq_seg0_idx = 50;
          # BRINGUP N8: manual start, not at boot.
          autostart = false;
          security = "wpa2";
        };
      };
    };
  };

  merge =
    a: b:
    if builtins.isAttrs a && builtins.isAttrs b then
      a
      // builtins.mapAttrs (k: v: if builtins.hasAttr k a then merge a.${k} v else v) b
    else
      b;
in
merge defaults overrides
