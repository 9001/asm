# apkovl tampering goes here

die() {
    printf '\033[0;1;31;91m\nERROR: %s\n\033[0m\n' "$*"
    exit 1
}

f=etc/profile.d/asm-profile.sh
[ -e $f ] || f=asm-profile.sh
. $f

case $IVER in
	3.1[0-9]|3.2[0-4]) f=etc/profile.d/env.sh; [ -e $f ] && sed -ri s/:vim-classic/:vim/ $f;;
esac

# chainload profile-specific steps
f=sm/post-build-ovl-2.sh
[ ! -e $f ] || { echo "exec $f :"; . $f; }
