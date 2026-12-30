# 构建命令

# uboot设置env从U盘启动，未插U盘，检测不到则从默认内部启动
# IPQ60XX DRAM地址映射从0x40000000起，再留部分余量给NSS和其他关键保留区
# uboot下
setenv bootcmd 'usb start; if fatload usb 0:1 0x44000000 fit.itb; then bootm 0x44000000; else mmc dev 0; mmc read 0x44000000 0x4222 0x3000; bootm 0x44000000; fi'
saveenv
printenv bootcmd
reset

# openwrt 或 liminix 下使用 fw_setenv,先验证
fw_printenv
fw_setenv bootcmd 'usb start; if fatload usb 0:1 0x44000000 fit.itb; then bootm 0x44000000; else mmc dev 0; mmc read 0x44000000 0x4222 0x3000; bootm 0x44000000; fi'
fw_printenv

## 如上设置，如果U盘中并无可启动内核，会返回mmc启动

### eMMC版 uimage rootfs
./build.sh

构建标识由 `build.sh` 自动写入：
- `/etc/liminix/build.json`：完整提交、提交日期、构建时间、站点与 hostname。
- `/proc/device-tree/chosen/liminix-build`：`liminix-build/<commit>/<构建日期>`，用于确认当前内核。

刷写前在构建机校验同一组产物：

    ./verify-build.sh
    ./verify-build.sh -u

刷写并重启后，在路由器上检查：

    cat /etc/liminix/build.json
    tr -d '\0' < /proc/device-tree/chosen/liminix-build; echo

两者中的 `liminix-build/<commit>/<日期>` 必须一致；不一致表示 kernel 和 rootfs 不是同一次构建（常见于只更新 userspace 或只刷内核）。

### eMMC 固定布局
# p16: 0:HLOS，只放 fit.itb（kernel + dtb + initramfs，cmdline 内嵌）
# p18: rootfs，ext4
### 修改分区名字后验证，确定与config.nix中的相同

### 上传 uimage
scp -O result-uimage root@10.10.x.1:/tmp/

# 刷写Kernel
uimage=/tmp/result-uimage
md5sum $uimage
size=$(wc -c < "$uimage")
# 验证
dd if=/dev/mmcblk0p16 bs="$size" count=1 | md5sum
# 刷写，之后再验证
dd if="$uimage" of=/dev/mmcblk0p16 bs=1M

### 上传 rootfs
scp -O result-rootfs root@10.10.x.1:/tmp/
# 刷写rootfs
image=/tmp/result-rootfs
# 先部分验证
dd if="$image" bs=4M count=10 | md5sum
# 刷写
dd if="$image" of=/dev/mmcblk0p18 bs=4M
# 部分验证一次
dd if=/dev/mmcblk0p18 bs=4M count=10 | md5sum

# 扩容到实际大小
e2fsck -f /dev/mmcblk0p18
resize2fs /dev/mmcblk0p18
e2fsck -f /dev/mmcblk0p18
sync

# 确保 mmcblk0p18 的 PARTLABEL 正确与config.nix中保持一致 PARTLABEL=rootfs
blkid | grep /dev/mmcblk0p18
# 如果不同，修改
sgdisk --change-name=18:rootfs /dev/mmcblk0

# 测试 eMMC 启动前拔掉 U 盘，U-Boot 会优先从 U 盘加载 fit.itb

### USB ext4 版
./build.sh -u

# U盘系统里的内容，两个分区（GPT 自己建，见下面"U 盘分区与刷写"）
# p1: FAT，只放 fit.itb（内核 FIT = kernel + dtb，cmdline 内嵌，U-Boot 按这个名字 fatload）
# p2: rootfs（ext4），GPT 分区名必须是 liminix-root（root=PARTLABEL=liminix-root）
### U 盘分区 
# 环境
nix shell nixpkgs#gptfdisk
# 或
nix-shell -p gptfdisk

# 如有必要，Use -g to override 强制重新分区
sudo sgdisk -o \
    -n 1:0:+64M   -c 1:boot            -t 1:ef00 \
    -n 2:0:0      -c 2:liminix-root    -t 2:8300 \
    /dev/sdX
# 重新探测
sudo partprobe /dev/sdX

# # 首次需要格式化 p1 p2 （下面设置的是LABEL，区别于sgdisk的PARTLABEL）
# 环境
nix shell nixpkgs#e2fsprogs
# 或
nix-shell -p e2fsprogs

sudo mkfs.vfat -F 16 -n BOOT /dev/sdX1
sudo mkfs.ext4 -m 1 -L liminix-root /dev/sdX2

### 部分更新
./build.sh -U
# --fast 通过 restart-services 执行 activate /，不重启设备
./result-updater/bin/update.sh --fast root@<device>

# update.sh 在复制 closure 前会先读设备的 /proc/sys/kernel/hostname，与构建期 config.hostname 比较，不一致就拒绝更新，防止把配置推到别的设备。设备 hostname 由 runtime-config 提供，首次刷机、改名或推到另一台同型号板子时可能不同，此时显式放行：
ALLOW_HOSTNAME_MISMATCH=1 ./result-updater/bin/update.sh --fast root@<device>
# 该变量在运行 update.sh 的构建机上读取，无需重建镜像，只有精确值 1 生效

# 部署参数在建构时固定：改 config.nix，或用 -c 换配置文件
#   ./build.sh -c home            # config-home.nix
#   ./build.sh -c wuhan           # config-wuhan.nix
#   ./build.sh -c <任意路径.nix>
# 站点之间只有 hostname/网段/拨号/VLAN/SSID/口令/静态租约不同，共同项在
# devices/jdcloud-ax6600/_defaults.nix；新增站点复制任一 config-*.nix 改差异即可。
# 直接调 nix-build 时用 -I liminix-deployment=<file>，不带则用 config.nix。
# 然后重新构建并更新镜像。运行时不读取 /etc/liminix/config.json。
# 站点防火墙规则：-c <站点> 会用 config_firewall-<站点>.nix（存在时），
# 也可用 -f 指定，-f none 表示不带任何站点放行规则
#   ./build.sh -c home -f home
#   ./build.sh -f none
# update-usb.sh 全量同步 p2，但保留 /var/lib/liminix 状态。
# kernel/initramfs 变化刷新 p16；完整 rootfs 镜像变化刷新 p18；仅 userspace
# 变化可使用 updater。

# WAN 侧：s6 oneshot wan-if 按 wan/vlan 决定 PPPoE 跑在 wan 还是新建的 wan.<vid> 上
# （MTU/MRU 随之 1488 / 1492），所以 PPPoE 服务名是 wan-if.pppoe：
s6-rc -d change wan-if.pppoe   # 停
s6-rc -u change wan-if.pppoe   # 起
# wan/vlan 变更需要重新构建镜像

# 检查wifi状态：
iw dev
hostapd_cli -i wlan24g status    # wlan24g=2.4G，wlan58g=5.8G
cat /run/art/mac.24g /run/art/mac.58g
# 服务名形如 wlan24g.link.hostapd / wlan58g.link.hostapd，用 s6-rc list 查：
s6-rc -d change wlan24g.link.hostapd   # 停
s6-rc -u change wlan24g.link.hostapd   # 起

### ttl 命令
sudo nix-shell -p picocom --run "picocom -b 115200 /dev/ttyUSB0"


# 设备上首次配置tailscale的流程

# 直连：tailscaled 监听 UDP 端口由站点配置 tailscale.port 决定（office 22374 / home 49280 / wuhan 52238）；
# 只有 WAN 的 IPv6 入站放行该端口（ax6600-rootfs.nix 按 deployment.tailscale.port 生成），用来直连；
# 改端口只改站点配置即可。

# tailscale up 需要浏览器授权，在路由器上就跑成「打印链接」的形式
#    --netfilter-mode=off：不让 tailscaled 去 fork iptables 管理 ts-input/ts-forward，防火墙交给 liminix 自己的 nftables。
#    --accept-dns=false：/etc/resolv.conf 是软链到 /run/resolv.conf、由 WAN 的 resolvconf 服务在管，别让 tailscale 接管。
#    --force-reauth #非必要
tailscale up --netfilter-mode=off --accept-dns=false --accept-routes --advertise-routes=10.10.x.x/24
tailscale status
ip addr show tailscale0


# 内核Kernal和用户态同时更新的升级方式：
update.sh 里的选项说明：
--no-reboot
  = 复制新 closure
  + 执行 /bin/install
  + 建立时间戳配置链接
  + 不 activate、不重启

--no-reboot + /activate /
  = 上面全部
  + 更新 /etc、/bin 等 FHS 文件
  + 把 /etc/s6-rc/compiled 指向新服务数据库
  + 但不切换当前运行中的 s6 数据库，也不重启服务

--fast
  = 上面的“安装 + activate”
  + s6-rc-update 切换到新数据库
  + 重启发生变化的服务
  + 启动 default 服务集合
  + 不重启设备

## 修复updator bug后
直接不带参数，会自动完成所有任务
install + activate / + reboot
  = --no-reboot
  + 重启


# 内核和用户态同时更新
## 旧方式
./result-updater/bin/update.sh --no-reboot root@<device>
ssh root@<device> '/activate /'
# 手动刷入同一配置构建的 fit.itb 到 p16
ssh root@<device> 'sync; reboot'

## 更新bug后的方式
# 先手动刷入同一配置构建的 fit.itb
./result-updater/bin/update.sh root@<device>


## firewall 防火墙 排查
# 首先检查对应IP是什么设备
cat /run/services/state/int.link.dnsmasq/leases
# 或者持久化位置
cat /var/lib/liminix/services/state/int.link.dnsmasq/leases

### 查看上一次重启或崩溃前留下的日志：
ls -l /run/log/previous-boot
cat /run/log/previous-boot
