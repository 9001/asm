#!/bin/bash
set -e

#fastbuild=1  # skip expensive optional steps during prototyping

[ $IVER = 3.10 ] && a310=1 && fastbuild=1  # alpine-3.10 can't imshrink

# no265 ffmpeg
chk_no265() {
	[ $IVER = 3.10 ] && return
	gzip -dc < /mnt/apks/*/ffmpeg-libavdev* | grep -q arbeidspakke-20 ||
		die need ffmpeg from copyparty/scripts/docker/base/b/packages/x86_64.hub/
}
cp -pv /mnt/apk/*.pub /etc/apk/keys/
lfetch_apks /mnt/apk/$IARCH/ffmpeg-*.apk
rm -rf /mnt/apk
chk_no265

PKGS=(
	alsa-utils aria2 cdparanoia chntpw ddrescue device-mapper
	dmraid entr gcompat git ipcalc ipmitool irssi kbd-vlock
	lvm2 mdadm mtr nmap pingu py3-pillow ranger rpm2cpio rsync
	sox ttyd unionfs-fuse w3m xdelta3 xfsprogs-extra xorriso
)
[ $a310 ] && PKGS+=(
	p7zip py3-zmq sc
) || PKGS+=(
	7zip btrfs-compsize hexyl nyancat
	par2cmdline py3-pyzmq sc-im time tmatrix treedude
	tty-solitaire fbida-fbi font-{droid,terminus}
)
recommended_apks "${PKGS[@]}"
chk_no265

(cd /mnt/apks/ && rm -f  */*-pyc-*  */*-pycache-* )



[ $fastbuild ] || {

imshrink_zinfo  # compress kernel symbols (makes kernel debugging harder)

# remove large kmods from initramfs, saves 3 MiB
imshrink_filter_irmods '' '' '
	/\/scsi\/(lpfc|qla[24]xxx|elx|fnic)\//{next}  # big fw: fibre channel scsi (qlogic, emulex)
    /\/(chelsio|firmware)\/(libcxgb|cxgb[34])\//{next}  # netboot
	/\/firmware\/ql2[0-9]{3}_fw/{next}
	/\/(drivers|nvme)\/target\//{next}  # iscsi
    /\/nls_cp(932|936|949|950)/{next}  # cjk fat32
	/\/infiniband\//{next}
	/\/kernel\/sound\//{next}
	/\/(de4x5|dmfe|irdma|evbug|eth1394|i8xx-tco|via-ircc|snd-atiixp-modem|snd-intel8x0m|snd-via82xx-modem|snd-pcsp|hostap|hostap_cs|aty128fb|atyfb|radeonfb|i810fb|cirrusfb|intelfb|kyrofb|i2c-matroxfb|hgafb|nvidiafb|rivafb|savagefb|sstfb|neofb|tridentfb|tdfxfb|viafb|virgefb|vga16fb|matroxfb_base|vt8623fb|ohci1394|video1394|dv1394|hfcmulti|hfcpci|hfcsusb|e_powersaver|microcode|tiny_power_button)\.ko/{next}
'
# `-awk <i/etc/modprobe.d/blacklist.conf '/^blacklist /{printf"%s|",$2}'

# remove large useless kmods (but keep wifi and GPUs), saves 30 MiB
imshrink_filter_mods '' '' '
	/\/(rtl_bt|bluetooth|infiniband|hfi1)/{next}  # bt, infiniband
	/\/ath1[12]k\/QCN9[02]74\//{next}  # ap/router wifi
	/\/(mediatek|mt76)\/mt791[56]/{next}  # ap/router wifi
	/(raspberry|banana)pi|\.pine64/{next}  # arm sbc (normally covered by removing brcm)
	/\/intel\/ish\//{next}  # laptop sensors (rotation/brightness/proximity)
	/\/firmware\/cirrus\/cs35l/{next}  # big fw: sound/dsp
    /\/snd-soc-wm5102/{next}  # big fw: sound/dsp
	/\/firmware\/nvidia\//{next}  # nvidia gpus
	/\/drivers\/accel\//{next}  # ML/LLM junk
	/\/amdnpu\//{next}  # ML/LLM junk
	/\/intel\/vpu\//{next}  # ML/LLM junk
	/\/(netronome)\//{next}  # agilio smartnics
	/\/(ueagle-atm)\//{next}  # adsl modems
	/\/(ocfs2)\//{next}  # filesystems
    /\/nls_cp(932|936|949|950)/{next}  # cjk fat32
    /\/scsi\/(lpfc|qla[24]xxx|elx|fnic)\//{next}  # big fw: fibre channel scsi (qlogic, emulex)
	/\/firmware\/phanfw.bin\//{next}  # big fw: NetXen/QLogic 3000/3100, 10GbE anno 2000~2010 (proliant g6/g7)
	/\/(de4x5|dmfe|irdma|evbug|eth1394|i8xx-tco|via-ircc|snd-atiixp-modem|snd-intel8x0m|snd-via82xx-modem|snd-pcsp|hostap|hostap_cs|aty128fb|atyfb|radeonfb|i810fb|cirrusfb|intelfb|kyrofb|i2c-matroxfb|hgafb|nvidiafb|rivafb|savagefb|sstfb|neofb|tridentfb|tdfxfb|viafb|virgefb|vga16fb|matroxfb_base|vt8623fb|ohci1394|video1394|dv1394|hfcmulti|hfcpci|hfcsusb|e_powersaver|microcode|tiny_power_button)\.ko/{next}
'

}



bootmenu_title
grub_chainload shell.efi
grub_fwsetup
grub_beep

rm -rf /mnt/sm/how2build

mkdir /mnt/.fseventsd
touch /mnt/.fseventsd/no_log /mnt/.metadata_never_index



##
## add memtest86+

cat >>/mnt/boot/*/grub.cfg <<'EOF'

menuentry "memtest64.efi" {
insmod chain
chainloader /efi/boot/memtst64.efi
}
menuentry "memtest64.efi safemode" {
insmod chain
chainloader /efi/boot/memtst64.efi nosmp nosm nobench
}
menuentry "memtest64" {
linux /efi/boot/memtst64.efi
}
menuentry "memtest64 safemode" {
linux /efi/boot/memtst64.efi nosmp nosm nobench
}
EOF

cat >>/mnt/boot/*/syslinux.cfg <<'EOF'

LABEL mt64
MENU LABEL memtest64 (x86_64)
LINUX /efi/boot/memtst64.efi

LABEL mt64s
MENU LABEL memtest64 (x86_64) safemode
LINUX /efi/boot/memtst64.efi nosmp nosm nobench

LABEL mt32
MENU LABEL memtest32 (i686)
LINUX /efi/boot/memtst32.efi

LABEL mt32s
MENU LABEL memtest32 (i686) safemode
LINUX /efi/boot/memtst32.efi nosmp nosm nobench
EOF

sed -ri 's/^(set timeout=).*/\14/' /mnt/boot/grub/grub.cfg 



[ $a310 ] && {
	rm -rf /mnt/efi /mnt/boot/grub* /mnt/chiptunes
	cat /dev/zero >/mnt/n || true; sync; rm /mnt/n
}


[ $a310 ] || {
	uki_yolo
	[ -e /media/dv ] && mv -v /mnt/efi/boot/uki.efi /media/dv/
}


gensums sha1  # smoketest for corruption, not for security (even crc32 would be fine)
