# example post-build steps, and/or:
# a library of functions to reuse in daisychained post-build steps


die() {
    printf '\033[0;1;31;91m\nERROR: %s\n\033[0m\n' "$*"
    exit 1
}

pb_fastpack=  # set 1 for prototyping (fast initramfs/modloop compression)

. /etc/profile.d/buildvars.sh


grow_tmpfs() {
    # default size of `/` is 50% of RAM; make it 75%
    mount -o remount,size=$(awk '/^MemTotal:/{printf "%d\n",(($2*3)/4)}' /proc/meminfo)K /
}


##
# helper to drop pkgs that are only needed at build time

bdep_add() {
    local n=$1; shift
    ( cd /mnt/apks/*; find -maxdepth 1 -iname '*.apk' ) | sort > ~/.at$n.1
    apk add -t $n "$@"
    ( cd /mnt/apks/*; find -maxdepth 1 -iname '*.apk' ) | sort > ~/.at$n.2
}
bdep_del() {
    apk del $1
    comm ~/.at$1.* -13 | while IFS= read -r x; do rm -v /mnt/apks/*/"$x"; done
    rm ~/.at$1.*
}


##
# pop a reverse shell in the build env
#
# call this with one of your host IPs as arg1
# and start listening on your host:
#   ncat -lvp 4321
# or better yet,
#   socat file:$(tty),raw,echo=0 tcp-l:4321
# and finally override assumed size (`stty size`),
#   stty -F$(tty) rows 34 cols 160

rshell() {
    ip r | grep -q default || dhcp
    if apka socat; then
        log socat rshell
        socat exec:$SHELL' -li',pty,stderr,setsid,sigint,sane tcp:$1:4321,connect-timeout=1
    elif [ "$SHELL" = /bin/bash ]; then
        log bash rshell
        bash -i >&/dev/tcp/$1/4321 0>&1
    else
        log ash rshell
        local f=$(mktemp);rm $f;mkfifo $f;cat $f|ash -i 2>&1|nc $1 4321 >$f
    fi
}


##
# download extra APKs

read_apkidx() {
    tar -xOf $1 APKINDEX | awk -F: '
        function pr() {if (p) {print p,v,i;p="";i=""}}
        !/^[PVi]|^$/{next}
        /^$/{pr();next}
        /^P:/{p=$2;next}
        /^V:/{v=$2;next}
        /^i:/{i=$2;gsub(/=[^ ]+/,"",i);next}
        END{pr()}
    ';
}

lfetch_apks() {
    cd /mnt/apks/*
    setup-apkcache /mnt/apks/*
    wrepo
    apk policy '*' | awk '/^[^ ]/{p=$1}/\/installed$/{print p}' > /lfa
    bdep_add .lfa !pyc "$@"
    apk policy '*' | awk '/^[^ ]/{p=$1}/\/installed$/{print p}' > /lfb
    bdep_del .lfa
    comm /lfa /lfb -13 | grep -v '^\.lfa$' | xargs -r apk fetch --repositories-file=/etc/apk/w
    mv -v "$@" /mnt/apks/*/  # replace fetched with local
    rm /lfa /lfb
}

fetch_apks() {
    local e=0  # defer errors until end of function (to build proxy cache)
    cd /mnt/apks/*
    setup-apkcache /mnt/apks/*
    wrepo
    #echo "$@"; rshell 192.168.122.1
    log DL $*
    apk fetch --repositories-file=/etc/apk/w -R "$@" || e=1

    log checking conditional deps
    for f in APKINDEX.*.tar.gz; do read_apkidx $f; done | grep -vE '^[^ ]+-pyc ' | LC_ALL=C sort > /dev/shm/npis
    (set +x; for f in *.apk; do gzip -d <"$f" 2>/dev/null | awk '/^pkgname = /{print$3;exit}'; done >/dev/shm/apks)
    # read on-disk apks into array t; if all 'i:' (install-if) of any pkg are in t, download it
    (sed -r 's/^/- /' /dev/shm/apks; cat /dev/shm/npis) |
        awk '/^- /{t[$2]=1;next} !t[$1] && $3 && t[$3] && (!$4||t[$4]) && (!$5||t[$5]) && (!$6||t[$6]) {print$1}' |
    xargs -r apk fetch --repositories-file=/etc/apk/w -R || e=1

    log upgrading on-disk pkgs
    awk '{print$1,$2}' </dev/shm/npis >/dev/shm/nps
    read_apkidx APKINDEX.tar.gz | awk '{print$1,$2}' | LC_ALL=C sort > /dev/shm/ops
    comm -23 /dev/shm/ops /dev/shm/nps > /dev/shm/dps
    if [ $did_filter_apks ]; then # dont pull them back in
        while read a b; do
            rm -- "$a-$b.apk" 2>/dev/null && echo "$a $b"
        done </dev/shm/dps >/dev/shm/dps2
        mv /dev/shm/dps{2,}
    else
    awk '{printf "%s-%s.apk\n",$1,$2}' </dev/shm/dps | xargs rm -f --
    fi
    cut -d' ' -f1 /dev/shm/dps | xargs -r apk fetch --repositories-file=/etc/apk/w -R || e=1
    for f in APKINDEX.*.tar.gz; do gzip -d <$f | grep -qE "^P:apk-tools$" && cp -pv $f APKINDEX.tar.gz; done

    return $e
}

recommended_apks() {
    local pkgs=(
        bash coreutils util-linux
        brotli bzip2 gzip pigz xxhash xz zstd
        apache2-utils bmon curl ethtool inetutils-telnet iperf3 iproute2 iputils
          net-tools nmap-ncat proxychains-ng rsync socat sshfs sshpass tcpdump
        acpica dmidecode libcpuid-tool lm-sensors lshw nvme-cli
          pciutils sgdisk smartmontools testdisk tinyalsa usbutils
        efibootmgr efivar mokutil sbsigntool
        mimalloc2 mimalloc3 mimalloc3-insecure
        cryptsetup fuse fuse3 nbd nbd-client partclone sfdisk
        btrfs-progs dosfstools e2fsprogs-extra exfatprogs
          mtools ntfs-3g ntfs-3g-progs squashfs-tools xfsprogs
        bc diffutils file findutils grep hexdump htop jq less lsof mc ncdu
          patch picocom procps-ng psmisc pv sl sqlite strace tar tmux vim vim-classic
        "$@"
    )
    local excl=()
    grep -E '^3\.2[5-9]\.|^3\.[3-9]' /etc/alpine-release && excl+=(
        vim
    )
    grep -E '^3\.1|^3\.2[0-4]\.' /etc/alpine-release && excl+=(
        mimalloc3{,-insecure} vim-classic
    )
    grep -E '^3\.1[0-6]\.' /etc/alpine-release && excl+=(
        inetutils-telnet libcpuid-tool mokutil procps-ng
        mimalloc2
    )
    grep -E '^3\.1[0-4]\.' /etc/alpine-release && excl+=(
        partclone
    )
    grep -E '^3\.1[0-2]\.' /etc/alpine-release && excl+=(
        efibootmgr efivar exfatprogs hexdump
        lm-sensors ranger sbsigntool tinyalsa
    )
    [ $excl ] && {
        printf '%s\n' "${pkgs[@]}" >/dev/shm/plst
        for x in "${excl[@]}"; do
            sed -ri "/^$x$/d" /dev/shm/plst
        done
        readarray -t pkgs </dev/shm/plst
    }
    fetch_apks "${pkgs[@]}"

    # suggestions:
    #  +15.8M py3-requests ranger
    #  +14.3M grub-bios grub-efi
    #   +4.9M sbctl sbsigntool
    #   +1.9M lvm2
    #   +1.5M aria2
    #   +1.5M net-snmp-tools
    #
    # py3-requests ranger aria2
}


##
# :^)

party() {
    mkdir -p /mnt/sm/bin
    cd /mnt/sm/bin
    wget https://github.com/9001/r0c/releases/latest/download/r0c.py \
        https://github.com/9001/copyparty/releases/latest/download/copyparty-sfx.py \
        https://github.com/9001/copyparty/raw/hovudstraum/bin/up2k.py \
        https://github.com/9001/copyparty/raw/hovudstraum/bin/copyparty-fuse.py
}


##
# kernel-cmdline modding

get_kargs() {
    awk -vv="$*" '/boot\/vmlinuz-/ {
        sub(/[^-]+/,"");
        sub(/[^ ]+ /,"");
        print $0 v
    }' </mnt/boot/grub/grub.cfg
}

add_kargs() {
    ( cd /mnt/boot
    v="$(printf '%s\n' "$1" | sed 's/[\/&]/\\&/g')"
    for f in */syslinux.cfg */grub.cfg; do sed -ri "s/( quiet)( .*|$)/ $v\1\2/;" $f;
    done )
}

# boot faster, may destroy graphics
nomodeset() {
    add_kargs 'nomodeset i915.modeset=0 nouveau.modeset=0 module_blacklist=i915,snd_hda_codec_hdmi'
}


##
# grub/syslinux/isolinux: change the boot-entry title;
# defaults to "profilename datetime-gitrevision" if no args

bootmenu_title() {
    local kern= v= t="$1"
    [ "$t" ] || t="$AN $ANV"
    t="$(printf '%s\n' "$t" | sed 's/[\/&]/\\&/g')"
    v=$(uname -r)
    v=${v##*-}
    for f in /mnt/boot/*/{grub,syslinux}.cfg; do sed -ri "s/\bLinux $v\b/$t/" $f; done
}


##
# grub: add some modules
#  * play: emitting beeps from the menu
#  * chain+efinet: booting other .efi files
#  * efifwsetup: reboot into bios settings

grub_efimods() {
    [ -e /mnt/boot/grub/*-efi/chain.mod ] && return

    bdep_add .gb grub-efi
    ( cd /usr/lib/grub
      tar -c ./*-efi/{chain,efifwsetup,efinet,play}.mod
    ) | tar -xvoC /mnt/boot/grub
    bdep_del .gb
}


##
# grub: add an .efi file to the menu

grub_chainload() {
    grub_efimods
    [ "$1" ] || return 0
    cat >> /mnt/boot/grub/grub.cfg <<EOF

menuentry "$1" {
insmod chain
chainloader /efi/boot/$1
}
EOF
}


##
# grub: add menu entry for rebooting into bios settings

grub_fwsetup() {
    grub_efimods
    cat >> /mnt/boot/grub/grub.cfg <<EOF

menuentry "uefi-firmware-settings" {
insmod efifwsetup
fwsetup
}
EOF
}


##
# grub: beep at menu

grub_beep() {
    grub_efimods
    cat >> /mnt/boot/grub/grub.cfg <<EOF

insmod play
play 1920 330 1
EOF
}


##
# building an i386 image and adding support for 64bit EFI by inserting
# a 64bit grub? in that case, it's important to remove the 32bit grub:

grub64() {
    [ -e /mnt/efi/boot/bootx64.efi ] || {
        echo
        ls -al /mnt/efi/boot
        die "64bit grub not found; image would become unbootable"
    }
    rm -rf /mnt/efi/boot/bootia32.efi /mnt/boot/grub/i386-efi
}


##
# generate a checksums-file for runtime verification
# (`mod.sh -cs` is better if you can spare the sudo)

gensums() {
    ( cd /mnt
    case $1 in
        md5) cmd=md5sum; sums=MD5SUMS;;
        sha1) cmd=sha1sum; sums=SHA1SUMS;;
        sha256) cmd=sha256sum; sums=SHA256SUMS;;
        sha512) cmd=sha512sum; sums=SHA512SUMS;;
        b2) cmd=b2sum; sums=B2SUMS;;
        b2:*) cmd="b2sum -l ${cs:3}"; sums=B2SUMS;;
        *) die "invalid -cs";;
    esac
    echo "creating $sums with $cmd"

    find -type f | cut -c3- | grep -vE "^$sums$" |
    LC_ALL=C sort | tr '\n' '\0' | xargs -0 $cmd -- >$sums
)}


########################################################################
# image shrinkers;
# each of these are optional
#
# imshrink_filter_apks is the least hacky / least likely thing to fail in the future

imshrink_unpack_gz_kmods() {
    # shaves ~9 MiB
    # uncompress kernel modules so squashfs can compress better,
    # will only affect ancient alpine versions (*.ko.gz)
    cd ~/x2
    printf '\033[?7h'
    log uncompressing gz kmods using $CORES cores
    find -type f -iname '*.gz' > ~/l
    [ -s ~/l ] || return 0
    local nc=0
    while true; do
        awk \$NR%$CORES==$nc ~/l |
        while IFS= read -r x; do
            printf .
            gzip -d "$x"
            pigz -0 "${x%.*}"
        done &
        nc=$((nc+1))
        [ $nc -ge $CORES ] && break
    done
    wait
    echo
}

imshrink_unpack_zst_kmods() {
    # shaves ~13 MiB
    # uncompress kmods/firmwares so squashfs can compress better
    cd ~/x2
    printf '\033[?7h'
    log uncompressing zst kmods/FWs using $CORES cores
    find -type f -iname '*.zst' > ~/l
    [ -s ~/l ] || return 0
    local nc=0
    while true; do
        awk \$NR%$CORES==$nc ~/l |
        while IFS= read -r x; do
            printf .
            zstd -dq --rm "$x"
        done &
        nc=$((nc+1))
        [ $nc -ge $CORES ] && break
    done
    wait
    echo
}

imshrink_resym_kmods() {
    cd ~/x2
    find -L -type l | while IFS= read -r a; do
        b="$(readlink "$a")"
        a2="$(echo "$a" | sed -r 's/\.(gz|zst)$//')"
        b2="$(echo "$b" | sed -r 's/\.(gz|zst)$//')"
        [ "$a" = "$a2" ] && [ "$b" = "$b2" ] && continue
        rm "$a"
        [ -e "$a2" ] && continue
        ln -ns "$b2" "$a2"
    done 
}

imshrink_zinfo() {
    # shaves ~3 MiB by compressing symbols (only useful for debugging kernel bugs)
    log compressing kernel info
    [ $pb_fastpack ] && return
    bdep_add .zki xz
    cd /mnt/boot
    xz -z9 System.map* &
    xz -z9 config* &
    wait
    cd
    bdep_del .zki
}

imshrink_rmkinfo() {
    # or shave 3.7 MiB by just deleting them entirely
    rm -f /mnt/boot/System.map* /mnt/boot/config*
}

imshrink_filter_mods() {
    # shaves ~79 MiB
    # shrink modloop by removing rarely-useful stuff + doing imshrink_unpack_*_kmods
    # (recommendation: combine with imshrink_filter_irmods to do initramfs too)
    #
    # accepts one, two, or three optional args:
    #   arg 1: regex of additional mods to remove
    #   arg 2: regex of mods to keep (override remove)
    #   arg 3: replaces all default rules if given, empty or not
    #
    # the directory separator `/` should not be escaped in arg 1 and 2,
    # but arg 3 is raw awk code so it must be escaped to `\/`
    #
    # example:
    #   imshrink_filter_mods '/(vmwgfx|arcnet|isdn|sound)/'
    #   (note the unescaped directory separators)
    #
    bdep_add .ml squashfs-tools pigz zstd pv
    grow_tmpfs || echo "NOTE: unable to boost tmpfs ramdisk size; compensate with more ram if build fails with ENOSPC"
    cd; rm -rf x x2; mkdir x x2
    local ml=$(echo /mnt/boot/modloop-*)
    [ -f $ml ] || die 'could not find modloop'
    mount -o loop $ml x
    cd x

    drop="$(printf '%s\n' "$1" | sed -r 's`/`\\/`g')"
    keep="$(printf '%s\n' "$2" | sed -r 's`/`\\/`g')"
    [ "$drop" ] && drop="/$drop/{next}"
    [ "$keep" ] && keep="/$keep/{print;next}"
    base='
        /\/(brcm|mrvl|ath1[0-9]k|ti-connectivity|rtlwifi|rtl_bt|wireless|bluetooth)\/|iwlwifi/{next}  # wifi/bt
        /\/(amdgpu|radeon|nvidia|nouveau)\//{next}  # pcie gpus
        /\/(netronome)\//{next}  # agilio smartnics
        /\/(infiniband)\//{next}  # enterprise networking
        /\/ath1[12]k\/QCN9[02]74\//{next}  # ap/router wifi
        /\/(mediatek|mt76)\/mt791[56]/{next}  # ap/router wifi
        /\/(drivers\/multimedia|kernel\/drivers\/media)\//{next}  # capturecards, webcams
        /\/(ueagle-atm)\//{next}  # adsl modems
        /\/(ocfs2)\//{next}  # filesystems
    '
    [ $# -ge 3 ] && base="$3"

    log unpacking modloop
    find -type f -or -type l | (set -x; awk "${keep}${base}${drop}1") | tar -cT- | tar -xC ../x2
    imshrink_unpack_gz_kmods
    imshrink_unpack_zst_kmods
    imshrink_resym_kmods
    cd
    # https://github.com/alpinelinux/alpine-conf/blob/b511518795b03520248d9a64ff488716e3f01c38/update-kernel.in#L326
    case $ARCH in
        armhf) mksfs="-Xbcj arm" ;;
        armv7|aarch64) mksfs="-Xbcj arm,armthumb" ;;
        x86|x86_64) mksfs="-Xbcj x86" ;;
        *) mksfs=
    esac
    # sort by size for faster loading from cdrom (and save ~110K)
    (cd x2 && find -type f -size +32k) | cut -c3- | while IFS= read -r x; do
        sz=$(stat -c%s "x2/$x")
        printf '%s %d\n' "$x" $((sz/4096))
    done >/modsort
    comp="xz"
    [ $pb_fastpack ] &&
        comp="zstd -Xcompression-level 3"

    free -m; df -h /
    (sleep 1; pv -i0.3 -d $(pidof mksquashfs):3) &
    mksquashfs x2/ x3 -sort /modsort -comp $comp -b 1024k -exit-on-error $mksfs
    umount x
    mv x3 $ml
    cd; rm -rf x x2 x3
    bdep_del .ml
}

imshrink_filter_apks() {
    # shaves ~10 MiB when going from virt to just alpine-base;
    # reduces the on-disk apk selection
    did_filter_apks=1
    cd; rm -rf x; mkdir x; cd x
    local web=
    [ -e /z ] && web=1
    [ $1 = -w ] && shift && web=1
    [ $web ] &&
        cp -p /etc/apk/repositories r ||
        grep -vE 'https?://' </etc/apk/repositories >r

    log keeping $*
    apk fetch --repositories-file=r -R "$@"

    rm /mnt/apks/*/*.apk
    mv *.apk /mnt/apks/*/
    cd; rm -rf x
}

imshrink_nosig() {
    # shaves 1~3 MiB
    # remove modloop signature from initramfs to avoid pulling in openssl
    # (also increases boot speed since it disables the modloop sigcheck)
    edit_initramfs 1
}

imshrink_filter_irmods() {
    # shaves 300 KiB and then does imshrink_nosig too,
    # gets better if you give it a regex for additional modules to remove,
    # takes the same args as imshrink_filter_mods
    edit_initramfs 3 "$@"
}

edit_initramfs() {
    case $1 in
        1) nosig=1;fmod= ;;  # mode 1: just remove modloop signature
        2) nosig= ;fmod=1;;  # mode 2: just remove some kernel modules
        3) nosig=1;fmod=1;;  # mode 3: both 1 and 2
    esac
    shift

    bdep_add .msig zstd xz zstd patch
    cd; mkdir x; cd x
    f=$(echo /mnt/boot/initramfs-*)
    log unpacking initramfs
    gzip -d < $f | cpio -idm

    [ $nosig ] &&
        rm -f var/cache/misc/modloop-*.SIGN.RSA.*

    [ $fmod ] && {
        drop="$(printf '%s\n' "$1" | sed -r 's`/`\\/`g')"
        keep="$(printf '%s\n' "$2" | sed -r 's`/`\\/`g')"
        [ "$drop" ] && drop="/$drop/{next}"
        [ "$keep" ] && keep="/$keep/{print;next}"
        base='
        	/\/(drivers|nvme)\/target\//{next}  # iscsi
            /\/infiniband\//{next}  # enterprise networking
        '
        [ $# -ge 3 ] && base="$3"

        find -type f -or -type l | tee /l1 | (set -x; awk "${keep}${base}${drop}1") >/l2
        diff -aU0 /l1 /l2 | awk 'NR>2&&/^-/{print substr($0,2)}' | tr '\n' '\0' | xargs -0 rm --
        rm /l1 /l2
    }

    grep -q volblk= init || {
        cp init{,a}
        patch -F0 init </etc/patches/init-findfs.patch &&
            rm inita || mv init{a,}
        rm -f init.{rej,orig}
    }
    grep -qF '/strap.sh$/d' init || {
        cp init{,a}
        patch -F0 init </etc/patches/init-strap-s0.patch &&
            rm inita || mv init{a,}
        rm -f init.{rej,orig}
    }

    log repacking initramfs
    free -m
    local m=$(awk '/^MemAvailable:/{printf("%d\n",($2*0.9)/1024)}' < /proc/meminfo)
    # https://github.com/alpinelinux/mkinitfs/blob/a5f05c98f690d95374b69ae5405052b250305fdf/mkinitfs.in#L177
    umask 0077
    comp="zstd -19 -T0"     # boots ~.5sec / 10% faster, --long/--ultra can OOM
    comp="xz -C crc32 -T0 -M${m}MiB"  # 320k..3M smaller
    [ $pb_fastpack ] && comp="zstd -3 -T0"
    # note: xbcj is counterproductive here
    find . | sort | cpio --renumber-inodes -o -H newc | $comp > $f
    cd; rm -rf x
    bdep_del .msig
}


########################################################################
# uki / secureboot

efi_arch() {
    case $(uname -m) in
		x86|i686) echo ia32;;
		x86_64) echo x64;;
		arm*) echo arm;;
		aarch64) echo aa64;;
		*) die "uki: unknown arch: $(uname -m)";;
	esac
}

uki_make() {
    # must be done after all initramfs / apkovl tweaks
    pkgs=(cmd:objcopy xz zstd openssl patch efi-mkuki)

    local efistub="/usr/lib/gummiboot/linux*.efi.stub"
    [ -e $efistub ] || case $IVER in
        3.21)
            die 'on Alpine v3.21, the apk `gummiboot-efistub` must be installed from the v3.20 repos before calling `uki_make`';;
        3.1* | 3.20)
            pkgs+=(gummiboot-efistub);
            gummi=1;;
        *)
            pkgs+=(systemd-efistub);
            efistub="/usr/lib/systemd/boot/efi/linux*.efi.stub";;
    esac
    bdep_add .sbs "${pkgs[@]}"

    local sec=
    [ $# -gt 0 ] && sec=" panic secure"

    local cmdline=/dev/shm/cmdline
    get_kargs " apkovl=/the.apkovl.tar.gz pkgs=openssl$sec" | tee $cmdline
    # for qemu -nographic, add console=ttyS0,115200,n8 debug_init=1

    # sign modloop
    local rsa=/dev/shm/modloop
    local ml=$(echo /mnt/boot/modloop-*)
    [ -f $ml ] || die 'could not find modloop'
    openssl genrsa -out $rsa.priv 4096
    openssl rsa -in $rsa.priv -pubout > $rsa.pub
    openssl dgst -sha512 -sign $rsa.priv -out $ml.sig $ml

    # add modloop pubkey into apkovl, then move apkovl into initramfs
    cd; rm -rf x; mkdir x; cd x
    f=$(echo /mnt/boot/initramfs-*)
    [ -e "$f" ] || die could not find initramfs

    log unpacking initramfs
    (gzip -d < $f || xz -d < $f) | cpio -idm
    patch -F0 init </etc/patches/init-uki.patch
    patch -F0 init </etc/patches/init-cmdline.patch
    patch -F0 init </etc/patches/init-no-ml-pgp.patch
    [ "$sec" ] && patch -F0 init </etc/patches/init-passwd.patch
    patch -F0 init </etc/patches/init-uki-cosmetic.patch || true
    grep -q volblk= init ||
        patch -F0 init </etc/patches/init-findfs.patch
    rm -f init.orig init.rej

    cp /dev/shm/cmdline .
    rm -rf x; mkdir x; cd x
    tar -xzf /mnt/the.apkovl.tar.gz
    cp -pv /dev/shm/modloop.pub .
    tar -czf ../the.apkovl.tar.gz --numeric-owner .
    cd ..; rm -rf x

    log repacking initramfs
    free -m
    local m=$(awk '/^MemAvailable:/{printf("%d\n",($2*0.9)/1024)}' < /proc/meminfo)
    # https://github.com/alpinelinux/mkinitfs/blob/a5f05c98f690d95374b69ae5405052b250305fdf/mkinitfs.in#L177
    umask 0077
    comp="xz -C crc32 -T0 -M${m}MiB"
    [ $pb_fastpack ] && comp="zstd -3 -T0"
    find . | sort | cpio --renumber-inodes -o -H newc | $comp > $f
    cd; rm -rf x

    # based on https://github.com/jirutka/efi-mkuki/blob/master/efi-mkuki
    local osrel=/etc/os-release
    local march=$(efi_arch)
    [ -f $efistub ] || die "could not find efistub $efistub"

    local linux=$(echo /mnt/boot/vmlinuz-*)
    local initrd=$(echo /mnt/boot/initramfs-*)
    [ -f $linux ] && [ -f $initrd ] || die "could not find linux $linux or initrd $initrd"

    #rshell 192.168.122.1

    local efi_out=/mnt/efi/boot/boot$march.efi
    mv $efi_out /mnt/efi/boot/grub$march.efi

    #if [ $gummi ]; then _mkuki_gummi; else _mkuki_sysd; fi
    efi-mkuki -o $efi_out -c $cmdline -r $osrel -S $efistub $linux $initrd

    bdep_del .sbs
}

_mkuki_gummi() {
    # unused alternative to efi-mkuki:
    # 3.21 only (due to init patch)
    objcopy \
        --add-section .osrel="$osrel"     --change-section-vma .osrel=0x20000    \
        --add-section .cmdline="$cmdline" --change-section-vma .cmdline=0x30000  \
        --add-section .linux="$linux"     --change-section-vma .linux=0x40000    \
        --add-section .initrd="$initrd"   --change-section-vma .initrd=0x3000000 \
        $efistub $efi_out
}

_mkuki_sysd() {
    # unused alternative to efi-mkuki:
    # 3.22 and newer (a third alternative is ukify)
    local ofs=$(objdump -h -w $efistub | awk 'END{print("0x"$3)+("0x"$4)}')
    local args=()
    for section in \
        ".osrel=$osrel" \
        ".cmdline=$cmdline" \
        ".linux=$linux" \
        ".initrd=$initrd" \
    ;do
        local name="${section%%=*}" value="${section#*=}"
        ofs=0x$(printf '%x\n' $(( ( 1 + $ofs / 0x1000 ) * 0x1000 )) )
        args+=( --add-section "$section" --change-section-vma $name=$ofs )
        local sz=$(stat -c%s "$value")
        ofs=$((ofs+sz))
    done
    objcopy "${args[@]}" $efistub $efi_out
    #objcopy --adjust-vma 0 $efi_out
}

uki_yolo() {
    # make simple insecure uki.efi for prototyping;
    # `uki_make` is the safer and less-buggy alternative

    bdep_add .sbs efi-mkuki

    local ua=$(efi_arch)
    local linux=$(echo /mnt/boot/vmlinuz-*)
    local initrd=$(echo /mnt/boot/initramfs-*)
    local efistub=$(echo /usr/lib/systemd/boot/efi/linux$ua.efi.stub)
    [ -f $linux ] && [ -f $initrd ] && [ -f $efistub ] ||
        die "could not find linux $linux or initrd $initrd or efistub $efistub"

    local cmdline=/dev/shm/cmdline
    get_kargs | tee $cmdline

    efi-mkuki -o /mnt/efi/boot/uki.efi -c $cmdline -r /etc/os-release -S $efistub $linux $initrd

    bdep_del .sbs
}

uki_only() {
    # drop grub and bios support to save ~30 MiB
    rm -rf \
        /mnt/the.apkovl.tar.gz \
        /mnt/ldlinux* \
        /mnt/efi/boot/grub*.efi \
        /mnt/boot/grub \
        /mnt/boot/syslinux \
        /mnt/boot/dtbs-* \
        /mnt/boot/vmlinuz-* \
        /mnt/boot/initramfs-*
}

sign_asm() {
    local f=/mnt/sm/asm.sh

    [ -e /etc/asm.key ] || [ "$ASM_EKEY" = 1 ] || {
        log "WARNING: cannot sign $f because asm privkey (-ak) was not provided"
        return 0
    }

    bdep_add .asig openssl
    if [ "$ASM_EKEY" != 1 ]; then
        log signing $f with provided privkey
    else
        log signing $f with ephemeral privkey
        openssl genrsa -out /etc/asm.key 4096
        openssl rsa -in /etc/asm.key -pubout > /etc/asm.pub
        (
            cd; rm -rf x; mkdir x; cd x
            tar -xzf /mnt/the.apkovl.tar.gz
            cp /etc/asm.pub etc/
            tar -czf /mnt/the.apkovl.tar.gz --numeric-owner .
        )
    fi
    openssl dgst -sha512 -sign /etc/asm.key -out $f.sig $f
    bdep_del .asig
}

sign_efi() {
    local tf=/mnt/efi/boot/s.efi
    local efi=$(echo /mnt/efi/boot/boot*.efi)

    [ -e /etc/efi.key ] && [ -e /etc/efi.crt ] || {
        log "WARNING: cannot sign $tf because either the efi cert (-ec) or key (-ek) was not provided"
        return 0
    }

    log signing the.efi with provided privkey
    bdep_add .esig sbsigntool

    sbsign --cert /etc/efi.crt --key /etc/efi.key --output $tf $efi
    touch -r $efi $tf
    mv $tf $efi
    bdep_del .esig
}

##
########################################################################


#recommended_apks
#rshell 192.168.122.1
#party


# chainload profile-specific steps
f=$AF/sm/img/sm/post-build-2.sh
[ ! -e $f ] || { log $f; . $f; }
