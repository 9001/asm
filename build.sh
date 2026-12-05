#!/bin/bash
set -e

# builds asm.usb (a raw image which can be written to a flashdrive)

msg()  { printf '\033[0;36;7m*\033[27m %s\033[0m%s\n' "$*" >&2; }
inf()  { printf '\033[1;92;7m+\033[27m %s\033[0m%s\n' "$*" >&2; }
warn() { printf '\033[0;33;7m!\033[27m %s\033[0m%s\n' "$*" >&2; }
err()  { printf '\033[1;91;7mx\033[27m %s\033[0m%s\n' "$*" >&2; }
absreal() { realpath "$1" || readlink -f "$1"; }


# macosx support; choose macports (ok) or homebrew (probably works too):
#   port install qemu coreutils findutils gnutar gsed gawk xorriso e2fsprogs mtools dosfstools
#   brew install qemu coreutils findutils gnu-tar gnu-sed gawk xorriso e2fsprogs mtools dosfstools
gtar=$(command -v gtar || command -v gnutar) || true
[ ! -z "$gtar" ] && command -v gfind >/dev/null && {
	tar()  { $gtar "$@"; }
	sed()  { gsed  "$@"; }
	find() { gfind "$@"; }
	sort() { gsort "$@"; }
	command -v grealpath >/dev/null && {
		realpath() { grealpath "$@"; }
        absreal() { grealpath "$@"; }
    }
    export PATH="/usr/local/opt/e2fsprogs/sbin:/opt/local/sbin:/opt/local/libexec/gnubin:$PATH"
    macos=1
}


t0=$(date +%s.%N)
td=$(mktemp --tmpdir -d asm.XXXXX || mktemp -d -t asm.XXXXX || mktemp -d)
cln() {
    trap - INT TERM EXIT
    cd; rm -rf $td; tput smam || printf '\033[?7h'
    [ $di_rm ] && $podman rmi -f $di_rm >/dev/null || true
    command -v losetup >/dev/null &&
        losetup -a | awk -F: '/asm\.usb \(deleted/{print$1}' | xargs -rl losetup -d || true
    exit
}
trap cln INT TERM EXIT

profile=
sz=1.8
asm_ekey=
asm_key=
efi_key=
efi_crt=
bvars=()
bvarf=
qa=
qm=3072
iso=
iso_out=
usb_out=asm.usb
cb=
di_rm=  # temp base-image to delet during cleanup
b=$td/b
mirror=https://mirror.leaseweb.com/alpine
mirror=http://mirror.accum.se/mirror/alpinelinux.org
mirror=https://mirrors.edge.kernel.org/alpine


help() {
    v=3.24.4
    sed -r $'s/^( +)(-\w+ +)([A-Z][A-Zi,=]* +)/\\1\\2\e[36m\\3\e[0m/; s/(.*default: )(.*)/\\1\e[35m\\2\e[0m/' <<EOF

arguments:
  -i ISO    original/input alpine release iso
  -p NAME   profile to apply, default: <NONE>
  -s GiB    fat32 partition size, default: $sz
  -m URL    mirror (for iso/APKs), default: $mirror
  -ou PATH  output path for usb image, default: ${usb_out:-DISABLED}
  -oi PATH  output path for isohybrid, default: ${iso_out:-DISABLED}

backend:
  -cb IMG   use podman/docker IMG instead of qemu; examples:
             -cb alpine:latest    # downloads from dockerhub
             -cb -                # builds from mirror (-m)
             -cb http://n/fs.tgz  # URL to minirootfs.tgz
  -qa ARGS  qemu: extra args for the builder vm
  -qm MiB   qemu: ram size, default: $qm
  -qk ARGS  qemu: extra kargs (unreliable); -qk console=ttyS0
  -b PATH   build-dir, default: $b
  -dv PATH  datavol; extra blkdev (qemu) or abspath (podman)
             made available at /media/dv during build

build-vars:
  -v A,B,C  export A, B and C into build env
  -v K=V    export K into build env (assigned to V)
  -vf PATH  is copied into /etc/profile.d/buildvars.sh

secureboot:
  -ak PATH  RSA pem-key for asm.sh, default: None/Unsigned
  -ek PATH  SB pem-key for the.efi, default: None/Unsigned
  -ec PATH  SB pem-cert for the.efi, default: None/Unsigned

notes:
  -s cannot be smaller than the source iso
  -v can be repeated, -vf cannot
  -qk can freeze build under nested virtualization

examples:
  $0 -i dl/alpine-extended-$v-x86_64.iso
  $0 -i dl/alpine-extended-$v-x86_64.iso -oi asm.iso -s 3.6 -b b
  $0 -i dl/alpine-standard-$v-x86_64.iso -cb -
  $0 -i dl/alpine-standard-$v-x86_64.iso -p webkiosk
  $0 -i dl/alpine-standard-$v-x86.iso -s 0.2 -p r0cbox

EOF
    exit 1
}


err=
while [ "$1" ]; do
    k="$1"; shift
    v="$1"; shift || true
    case "$k" in
        -i)  iso="$v";;
        -s)  sz="$v";;
        -b)  b="$v";;
        -cb) cb="$v";;
        -qa) qa="$v";;
        -qm) qm="$v";;
        -qk) qk="$v";;
        -p)  profile="$v";;
        -v)  bvars+=("$v");;
        -vf) bvarf="$v";;
        -dv) dv="$v";;
        -ak) asm_key="$v";;
        -ek) efi_key="$v";;
        -ec) efi_crt="$v";;
        -ou) usb_out="$v";;
        -oi) iso_out="$v";;
        -m)  mirror="${v%/}";;
        *)   err "unexpected argument: $k"; help;;
    esac
done

[ -z "$iso" ] && {
    err "need argument -i (path to original alpine iso, will be downloaded if it does not exist)"
    help
}

printf '%s\n' "$iso" | grep -q : && {
    err "the argument to -i should be a local path, not a URL -- it will be downloaded if it does not exist"
    help
}

not_mounted() {
    for f in /sys/class/block/*/loop/backing_file; do
        grep -F "$1" $f >/dev/null 2>&1 && return 1
    done
    return 0
}
not_mounted "$(realpath "$usb_out")" || {
    echo "output file $usb_out is mounted; trying to unmount..."
    umount "$usb_out" || true
    not_mounted "$usb_out" || {
        echo "failed; cannot continue"
        exit 1
    }
}

isoname="${iso##*/}"
read flavor fullver arch < <(echo "$isoname" | awk -F- '{sub(/.iso$/,"");print$2,$3,$4}')
ver=${fullver%.*}

echo "$arch" | grep -E '^(x86|x86_64|aarch64|armv7|riscv64|s390x|ppc64le|loongarch64)$' &&
echo "$fullver" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' || {
    err "unfamiliar iso filename: $isoname"
    exit 1
}

need() {
    command -v $1 >/dev/null || {
        err need $1
        err=1
    }
}
qemu=qemu-system-$arch
[ $arch = x86 ] && qemu=${qemu}_64
command -v $qemu >/dev/null || qemu=$(
    PATH="/usr/libexec:$PATH" command -v qemu-kvm || echo $qemu)

podman=$(
    command -v podman ||
    command -v docker ||
    true
)
if [ "$cb" ]; then
    need ${podman:-podman}
else
    need $qemu
fi
need bc
need truncate
need mkfs.ext3
[ "$iso_out" ] && need xorrisofs
[ $err ] && exit 1

need_root=
mkfs.ext3 -h 2>&1 | grep -qE '\[-d\b' ||
    need_root=1

[ $need_root ] && [ $(id -u) -ne 0 ] && {
    err "you must run this as root,"
    err "because your mkfs.ext3 is too old to have -d"
    exit 1
}

[ $macos ] && {
    $qemu -accel help | grep -q hvf &&
        accel="-M accel=hvf"
    video=""
} || {
    accel="-enable-kvm"
    video="-vga qxl"
}

mach=
cpu=host
[ "$cb" ] || {
    $qemu -cpu help | grep -qE '^[^ ]* *host\b' &&
        cpu=host || cpu=max

    $qemu --machine help > $td/machs
    grep -qE '^q35\b' $td/machs && mach='--machine q35 '

    # centos7 lies about q35 support (q35-acpi-dsdt.aml is missing)
    grep -q centos:7 /etc/os-release 2>/dev/null && mach=
}

mkdir -p "$(dirname "$iso")"
iso="$(absreal "$iso")"

[ -s "$iso" ] || {
    iso_url="$mirror/v$ver/releases/$arch/$isoname"
    msg "iso not found; downloading from $iso_url"
    need wget
    need sha512sum
    [ $err ] && exit 1

    mkdir -p "$(dirname "$iso")"
    wget "$iso_url" -O "$iso" || {
        rm -f "$iso"; exit 1
    }
    wget "$iso_url.sha512" -O "$iso.sha512" || {
        rm -f "$iso.sha512"
        warn "iso.sha512 not found on mirror; trying the yaml"
        yaml_url="$mirror/v$ver/releases/$arch/latest-releases.yaml"
        wget "$yaml_url" -O "$iso.yaml" || {
            mv "$iso"{,.corrupt}
            rm -f "$iso.yaml"
            exit 1
        }
        awk -v iso="$isoname" '/^-/{o=0} $2==iso{o=1} o&&/sha512:/{print$2}' "$iso.yaml" > "$iso.sha512"
    }
    msg "verifying checksum:"
    (cat "$iso.sha512"; sha512sum "$iso") |
    awk '1;v&&v!=$1{exit 1}{v=$1}' || {
        err "sha512 verification of the downloaded iso failed"
        mv "$iso"{,.corrupt}
        exit 1
    }
}

[ "$profile" = - ] && exit 0  # exit-after-download

[ ! "$profile" ] || [ -e "p/$profile" ] || {
    err "selected profile does not exist: $PWD/p/$profile"
    exit 1
}

profile_ver="$(date -u +%Y-%m%d-%H%M)-$(git rev-parse --short HEAD || echo nogit)"

usb_out="$(absreal "$usb_out")"
[ "$iso_out" ] &&
    rm -f "$iso_out" &&
    iso_out="$(absreal "$iso_out")"

[ "$dv" ] &&
    bvars+=(b_dv=1) &&
    dv="$(absreal "$dv")"

# build-env: prepare apkovl
rm -rf $b
mkdir -p $b/fs/sm/img
cp -pR etc $b/
[ "$asm_key" = ram ] && asm_key= && asm_ekey=1 && bvars+=(ASM_EKEY=1)
[ "$asm_key" ] && cp -pv "$asm_key" $b/etc/asm.key
[ "$efi_key" ] && cp -pv "$efi_key" $b/etc/efi.key
[ "$efi_crt" ] && cp -pv "$efi_crt" $b/etc/efi.crt

# export -v|-vf
f=$b/etc/profile.d/buildvars.sh
mkdir -p $(dirname $f)
[ "$bvarf" ] && cat "$bvarf" >$f
for bvar in "${bvars[@]}"; do
    [[ $bvar == *=* ]] && {
        printf 'export %q\n' "$bvar"
        continue
    }
    printf '%s\n' "$bvar" | tr , '\n' | while IFS= read -r x; do
        printf 'export %q\n' "$x=${!x}"
    done
done >>$f

# live-env: add apkovl + asm contents
msg "copying sources to $b"
cp -pR etc sm $b/fs/sm/img/
rm -rf $b/fs/sm/img/etc/patches
pdir=.
[ "$profile" ] && {
    pdir=p/$profile
    # profiles can decline the default asm /etc/ contents by touching `etc/.standalone`
    [ -e $pdir/etc/.standalone ] &&
        rm -rf $b/fs/sm/img/etc
    (cd $pdir && tar -c .) |
    tar -xC $b/fs/sm/img/

    rm $b/fs/sm/img/symlinks-to-deref.txt 2>/dev/null &&
        (cd $pdir && tar -chT symlinks-to-deref.txt) |
        tar -xC $b/fs/sm/img/

    rm -f $b/fs/sm/img/etc/.standalone
}
rm -f $b/fs/sm/img/etc/README*.md

[ ! "$ASM_SWP_OK" ] && find $b -type f | grep -E '\.(orig|rej)$|/\..*\.sw[pon]$' && {
    err "found swapfiles/backupfiles; do you really want these in the image?"
    warn "to allow this, set envvar ASM_SWP_OK=1"
    exit 1
}

[ "$asm_key" ] &&  # derive pubkey from privkey
    mkdir -p $b/fs/sm/img/etc &&
    openssl rsa -in "$asm_key" -pubout > $b/fs/sm/img/etc/asm.pub

# quick smoketests if profile mentions UKI
find $b/fs/sm/img/ -iname 'post-build*sh' -exec cat '{}' + | grep -qE '^export UKI=1|^\s*sign_asm([^(]|$)' && {
    [ -e $pdir/sm/asm.sh ] && sigbase=$pdir || sigbase=.
    [ -e $b/fs/sm/img/etc/asm.pub ] || [ "$asm_key" ] || [ "$asm_ekey" ] || {
        err "UKI was requested but there is no etc/asm.pub"
        warn "option 1) provide a privkey with [-ak ~/keys/asm.key]"
        warn "option 2) specify [-ak ram] to autogenerate an ephemeral single-use keypair"
        warn "option 3) create a keypair yourself and add your pubkey into the build (example below):"
        cat <<EOF
---------------------------------------------------------------------
mkdir -p ~/keys $sigbase/etc
openssl genrsa -out ~/keys/asm.key 4096
openssl rsa -in ~/keys/asm.key -pubout > ~/keys/asm.pub
cp -pv ~/keys/asm.pub $sigbase/etc/
---------------------------------------------------------------------
EOF
        exit 1
    }
    [ -e $b/fs/sm/img/sm/asm.sh.sig ] || [ "$asm_key" ] || [ "$asm_ekey" ] || {
        err "UKI was requested but there is no sm/asm.sh.sig"
        warn "either provide a privkey with -ak, or manually sign your asm.sh using your rsa privkey:"
        cat <<EOF
---------------------------------------------------------------------
openssl dgst -sha512 -sign ~/keys/asm.key -out $sigbase/sm/asm.sh.sig $sigbase/sm/asm.sh
---------------------------------------------------------------------
EOF
        exit 1
    }
}

pushd $b >/dev/null

# both-envs: add mirror and profile info
tee fs/sm/img/asm-profile.sh >fs/sm/asm.sh <<EOF
export IVER=$ver
export IARCH=$arch
export MIRROR=$mirror
export AN=$profile
export ANV=$profile_ver
EOF
mv fs/sm/img/{,etc/profile.d/}asm-profile.sh ||
rm fs/sm/img/asm-profile.sh

# live-env: finalize apkovl
( cd fs/sm/img
  f=sm/post-build-ovl.sh
  [ -e $f ] && $(command -v bash || echo $SHELL) $f
  tar -czf the.apkovl.tar.gz --numeric-owner --owner=0 --group=0 etc
  rm -rf etc )

# build-env: finalize apkovl (tty1 is ttyS0 due to -nographic)
sed -ri 's/^tty1/ttyS0/' etc/inittab
tar -czf fs/the.apkovl.tar.gz --numeric-owner --owner=0 --group=0 etc

cat >>fs/sm/asm.sh <<'EOF'
set -ex
eh() {
    r=$?
    trap - INT TERM EXIT
    [ $r -eq 0 ] && exit 0
    printf "\033[A\033[1;37;41m\n\n  asm build failed; blanking partition header  \n\033[0m\n"
    sync; head -c1024 /dev/zero >$vda || true
    poweroff
    exit
}
trap eh INT TERM EXIT

log hello from asm builder
c="apk add -q bash util-linux tar sfdisk syslinux dosfstools alpine-conf"
if ! $c 2>/dev/null; then
    wrepo
    $c
fi

if [ -e /z ]; then
    vda=$(cat /z/dev)
    vda1=${vda}p1
else
    vda=/dev/vda
    vda1=${vda}1
    [ "$b_dv" = 1 ] && {
        mkdir /media/dv && mount /dev/vdc /media/dv || {
            echo mounting datavol failed; exit 1
        }
    }
fi

sed -ri 's/for i in \$initrds; do/for i in ${initrds\/\/,\/ }; do/' $(command -v setup-bootable)

if command -v sfdisk; then
    echo ',,0c,*' | sfdisk -q --label dos $vda && [ -e $vda1 ] || {
        [ -e /z ] && log "was probably unable to 'modprobe loop max_part=63'; try losetup -D and verify with losetup -a"
        exit 1
    }
else
    # deadcode -- this branch is never taken --
    # left for reference if you REALLY cant install sfdisk
    printf '%s\n' o n p 1 '' '' t c a 1 w | fdisk -ub512 /dev/vda
fi
[ -e /z ] || mdev -s
mkfs.vfat -n ASM $vda1
volid=$(blkid $vda1 | sed 's/.* UUID="//;s/".*//')

iso=/z/src.iso
[ -e $iso ] || iso=/media/cdrom/
log setup-bootable $iso
setup-bootable -v $iso $vda1
echo 1 | fsck.vfat -w $vda1 | grep -vE '^  , '

log disabling modloop verification
mount -t vfat $vda1 /mnt
( cd /mnt/boot;
for f in */syslinux.cfg */grub.cfg; do sed -ri '
    s/( quiet)( .*|$)/ volid=UUID='$volid' modloop_verify=no\1\2/;
    s/(^TIMEOUT )[0-9]{2}$/\110/;
    s/(^set timeout=)[0-9]$/\11/;
    ' $f; 
done )

c32=/usr/share/syslinux/menu.c32
[ -e $c32 ] && (
    log adding syslinux menu
    cd /mnt/boot/syslinux
    cp $c32 .
    ( cat <<'EOF2'
UI menu.c32
MENU TITLE kernel selection
MENU AUTOBOOT now booting...
MENU TABMSG to edit options, keep tapping [Down] or [Tab] before this appears
MENU COLOR border 36;44 #40000000 #00000000 std
MENU COLOR tabmsg 35;40 #90ffff00 #00000000 std
EOF2
    cat syslinux.cfg ) >/tf
    cat /tf >syslinux.cfg
)

log setting grub searchpath [$volid]
f=/mnt/boot/grub/grub.cfg
(echo "search --no-floppy --set=root --fs-uuid $volid"
  grep -vE '\bsearch\b.*--set=root\b' $f
)>/tf; cat /tf >$f

log adding ./sm/
(cd $AF/sm/img && tar --exclude 'sm/post-build*' -c .) |
tar --no-same-permissions -xoC /mnt
mkdir -p /mnt/sm/bin

f=$AF/sm/img/sm/post-build.sh
[ -e $f ] && log $f && $(command -v bash || echo $SHELL) $f

log all done -- shutting down
sync
fstrim -v /mnt || true
echo; df -h /mnt; echo
umount /mnt
poweroff
EOF
chmod 755 fs/sm/asm.sh

# user-provided; ceil to 16k
sz=$(echo "(($sz*1024*1024*1024+16383)/16384)*16384" | tr , . | LC_ALL=C bc)
truncate -s ${sz} asm.usb

if [ "$cb" ]; then
    # building with podman/docker was requested
    case "$cb" in
        -) url=$mirror/v$ver/releases/$arch/alpine-minirootfs-$fullver-$arch.tar.gz;;
        htt*://*) url="$cb";;
        *:*) url=;;
        *) err "invalid value for -cb: [$cb]"; help;;
    esac

    [ "$url" ] && {
        # create temporary base-image
        cb=asm:$(base64 /dev/urandom | tr -dc a-z | head -c9)
        di_rm=$cb  # delete during cleanup
        $podman import "$url" $cb
    }

    [ "$dv" ] &&
        qa="-v $dv:/media/dv:z $qa"

    rmmod loop 2>&1 | grep -v 'not currently load' || true
    modprobe loop max_part=63
    # setup-bootable must be able to losetup inside the container as well,
    # but doing this one out here makes cleanup easier (and shows intent)
    losetup -f --show asm.usb >dev
    ln "$iso" src.iso 2>/dev/null || cp "$iso" src.iso
    rm -f /dev/shm/once
    $podman run \
        --privileged -v /dev:/dev \
        -v .:/z:z -i --rm $qa "$cb" /bin/ash <<'EOF'
mkdir -p /media/rd
echo apkovl...; tar -xf /z/fs/the.apkovl.tar.gz -C/
echo files...; tar -cC /z/fs sm | tar --no-same-permissions -xC /media/rd
echo exec...; . /etc/strap.sh
EOF
    losetup -d $(cat dev)
else
    echo
    msg "ovl size calculation..."
    # 32 KiB per inode + apparentsize x1.1 + 8 MiB padding, ceil to 512b
    osz=$(find fs -printf '%s\n' | awk '{n++;s+=$1}END{print int((n*32*1024+s*1.1+8*1024*1024)/512)*512}')
    msg "ovl size estimate $osz"
    truncate -s $osz ovl.img
    a="-T big -I 128 -O ^ext_attr"
    mkfs.ext3 -Fd fs $a ovl.img || {
        mkfs.ext3 -F $a ovl.img
        mkdir m
        mount ovl.img m
        cp -prT fs m
        umount m
        rmdir m
    }

    [ "$dv" ] && {
        qa="-drive format=raw,if=virtio,discard=unmap,file=$dv $qa"
    }

    [ "$qk" ] && {
        mkfifo s.{in,out}
        qa="$qa -serial pipe:s"
        [ $flavor = virt ] && kern=virt || kern=lts
        echo $ver | grep -qE '^3\.(10|[3-9])$' && kern=vanilla
        (awk '1;/^ISOLINUX/{exit}' <s.out; echo "$kern $qk" >s.in; cat s.out) &
    }

    if command -v lscpu >/dev/null; then
        cores=$(lscpu -p | awk -F, '/^[0-9]+,/{t[$2":"$3":"$4]=1} END{n=0;for(v in t)n++;print n}')
    else
        cores=$(sysctl -a | awk '/machdep.cpu.core_count/{n=$2} END{print n+0}')
    fi

    $qemu $accel -nographic \
        $mach -cpu $cpu -smp $cores -m $qm -cdrom "$iso" \
        -device virtio-rng-pci \
        -drive format=raw,if=virtio,discard=unmap,detect-zeroes=unmap,file=asm.usb \
        -drive format=raw,if=virtio,discard=unmap,file=ovl.img \
        -netdev user,id=n1 -device virtio-net-pci,netdev=n1 \
        $qa
fi

# builder nukes the partition header on error; check if it did
od -v <asm.usb | awk 'NR>4{exit e}{$1=""}/[^0 ]/{e=1}END{exit e}' && {
    err some of the build steps failed
    exit 1
}

popd >/dev/null
mv -f $b/asm.usb "$usb_out"
rm -rf $b

if [ "$iso_out" ]; then
    ./u2i.sh "$usb_out" "$iso_out" -td "$b" && du -sk "$iso_out" ||
        warn "conversion to iso failed (but the usb image is fine)"
fi

du -sk "$usb_out"

btime=$(awk "END{printf \"%.2f\", $(date +%s.%N)-$t0}" /dev/null)

cat <<EOF

=======================================================================

alpine-service-mode was built successfully in ${btime}s (nice)

you can now write the image to a usb flashdrive:
  cat $usb_out >/dev/sdi && sync

or compress it for uploading:
  pigz $usb_out

or try it in qemu:
  $qemu $accel $mach$video -cpu $cpu -smp 4 -drive format=raw,file=$usb_out -m 512
  $qemu $accel $mach$video -cpu $cpu -smp 4 -drive format=raw,file=$usb_out -net bridge,br=virhost0 -net nic,model=virtio -m 192
  $qemu $accel $mach$video -cpu $cpu -smp 4 -device virtio-blk-pci,drive=asm,bootindex=1 -drive id=asm,if=none,format=raw,file=$usb_out -bios /usr/share/OVMF/OVMF_CODE.fd -m 512

better uefi example for newer qemu versions:
  cp /usr/share/OVMF/OVMF_VARS.fd $usb_out.efivars &&
  $qemu $accel $mach$video -cpu $cpu -smp 4 \\
    -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE.fd \\
    -drive if=pflash,format=raw,unit=1,file=$usb_out.efivars \\
    -device virtio-blk-pci,drive=asm,bootindex=1 -drive id=asm,if=none,format=raw,file=$usb_out -m 512

some useful qemu args:
  -nic user   -nographic   -serial stdio   -display gtk,zoom-to-fit=on   -audio pa,model=hda

activate host-only-network if necessary:
  ./doc/setup-virhost.sh

EOF


# sound: -device ich9-intel-hda,id=sound0 -device hda-duplex,id=sound0-codec0,bus=sound0.0,cad=0 -global ICH9-LPC.disable_s3=1 -global ICH9-LPC.disable_s4=1
# pcspk: --machine q35,pcspk-audiodev=au1 -audiodev pa,id=au1  # -device AC97,audiodev=au1  # see pavucontrol
# fixed-res: -display sdl -vga none -device virtio-vga,xres=1024,yres=600
# autoscale: -vga none -device virtio-vga  # maximize asap
# debug secureboot: -debugcon file:/dev/stdout -global isa-debugcon.iobase=0x402
