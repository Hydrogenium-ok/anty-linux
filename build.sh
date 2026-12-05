#!/bin/sh
# build.sh — сборка Live-ISO "anty" на базе Alpine Linux.
# Хост сборки: CachyOS/Arch. Нужны: curl, cpio, squashfs-tools, xorriso, grub, mtools.
#
# Что получается:
#   anty.iso (v0.2) — загрузочный UEFI-образ с OpenRC, монохромным Sway,
#              foot, Waybar, fuzzel, cava, обоями из assets/wallpapers
#              и автологином anty.
#
# Переменные окружения:
#   ALPINE_VERSION — явно задать версию Alpine (по умолчанию latest-stable);
#   BRANCH         — ветка Alpine (по умолчанию latest-stable);
#   WORK_DIR       — каталог сборки (по умолчанию ./build);
#   OUT_ISO        — путь итогового образа (по умолчанию ./anty.iso).

set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WORK_DIR=${WORK_DIR:-$PROJECT_DIR/build}
OUT_ISO=${OUT_ISO:-$PROJECT_DIR/anty.iso}
ARCH=${ARCH:-x86_64}
BRANCH=${BRANCH:-latest-stable}

BASE_URL="https://dl-cdn.alpinelinux.org/alpine/$BRANCH"
RELEASES_URL="$BASE_URL/releases/$ARCH"
REPO_URL="$BASE_URL/main/$ARCH"
COMMUNITY_URL="$BASE_URL/community/$ARCH"
EDGE_TESTING_URL="https://dl-cdn.alpinelinux.org/alpine/edge/testing/$ARCH"

log() { printf '==> %s\n' "$*"; }
die() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "не найдена команда: $1"; }

for tool in curl tar gzip cpio awk sed dd sha256sum mksquashfs xorriso grub-mkstandalone mformat mmd mcopy sort find chroot; do
	need "$tool"
done
[ -d "$PROJECT_DIR/assets/wallpapers" ] || die "не найден каталог assets/wallpapers"

# --- рабочие каталоги -------------------------------------------------------
CACHE="$WORK_DIR/cache"
ROOTFS="$WORK_DIR/rootfs"
INITRD="$WORK_DIR/initrd"
ISODIR="$WORK_DIR/iso"
TOOLS="$WORK_DIR/tools"
LINUXDIR="$WORK_DIR/linux"

mkdir -p "$CACHE"
for d in "$ROOTFS" "$INITRD" "$ISODIR" "$TOOLS" "$LINUXDIR"; do
	rm -rf "$d"
done
mkdir -p "$ROOTFS" "$INITRD" "$ISODIR/boot" "$TOOLS" "$LINUXDIR"

# --- версии и загрузки ------------------------------------------------------
if [ -n "${ALPINE_VERSION:-}" ]; then
	ALPINE_VER=$ALPINE_VERSION
else
	log "Определяем актуальную версию Alpine ($BRANCH)..."
	ALPINE_VER=$(curl -fsSL "$RELEASES_URL/latest-releases.yaml" |
		awk '/^[[:space:]]+version:/ { print $2; exit }')
	[ -n "$ALPINE_VER" ] || die "не удалось определить версию Alpine"
fi
log "Alpine $ALPINE_VER ($ARCH)"

# Кэш привязан к версии: при смене версии файлы скачиваются заново.
CACHE="$CACHE/$ALPINE_VER"
mkdir -p "$CACHE"

fetch() {
	url=$1
	file=$2
	if [ -s "$file" ]; then
		log "из кэша: ${file##*/}"
		return 0
	fi
	log "скачивание: ${file##*/}"
	curl -fL --retry 3 --connect-timeout 20 -o "$file.part" "$url"
	mv "$file.part" "$file"
}

fetch "$REPO_URL/APKINDEX.tar.gz" "$CACHE/APKINDEX.tar.gz"
apk_version() {
	# APKINDEX хранит поля без пробела после двоеточия: "P:pkg", "V:1.2-r0".
	tar -xzOf "$CACHE/APKINDEX.tar.gz" APKINDEX |
		awk -v pkg="$1" '
			$1 == "P:" pkg { found = 1; next }
			found && /^V:/ { print substr($1, 3); exit }
		'
}

# Индекс community нужен для проверки необязательных пакетов (pipewire, pamixer).
fetch "$COMMUNITY_URL/APKINDEX.tar.gz" "$CACHE/APKINDEX-community.tar.gz"
tar -xzOf "$CACHE/APKINDEX.tar.gz" APKINDEX |
	awk -F: '$1 == "P" { print $2 }' > "$CACHE/pkgs-main.txt"
tar -xzOf "$CACHE/APKINDEX-community.tar.gz" APKINDEX |
	awk -F: '$1 == "P" { print $2 }' > "$CACHE/pkgs-community.txt"

apk_has_pkg() {
	grep -qx "$1" "$CACHE/pkgs-main.txt" ||
		grep -qx "$1" "$CACHE/pkgs-community.txt"
}
# Имена пакетов в Alpine иногда отличаются: берём первый существующий вариант.
apk_pick_pkg() {
	for p in "$@"; do
		if apk_has_pkg "$p"; then
			printf '%s\n' "$p"
			return 0
		fi
	done
	return 1
}

OPTIONAL_PKGS=
add_optional() {
	pkg=$(apk_pick_pkg "$@") || {
		log "WARN: пакет не найден в репозиториях ($*) — пропускаем"
		return 0
	}
	OPTIONAL_PKGS="$OPTIONAL_PKGS $pkg"
}
# Звук и Wi-Fi firmware: ставим только то, что реально есть в main/community.
add_optional pipewire
add_optional wireplumber
add_optional pipewire-pulse
add_optional pamixer
add_optional linux-firmware-iwlwifi linux-firmware-intel
add_optional linux-firmware-rtw88
add_optional linux-firmware-ath10k
add_optional linux-firmware-brcm
APK_TOOLS_VER=$(apk_version apk-tools-static)
LINUX_VER=$(apk_version linux-lts)
[ -n "$APK_TOOLS_VER" ] || die "не найден apk-tools-static в репозитории"
[ -n "$LINUX_VER" ] || die "не найден linux-lts в репозитории"

MINIROOT="alpine-minirootfs-$ALPINE_VER-$ARCH.tar.gz"
APK_TOOLS_APK="apk-tools-static-$APK_TOOLS_VER.apk"
LINUX_APK="linux-lts-$LINUX_VER.apk"

fetch "$RELEASES_URL/$MINIROOT" "$CACHE/$MINIROOT"
fetch "$RELEASES_URL/$MINIROOT.sha256" "$CACHE/$MINIROOT.sha256"
(cd "$CACHE" && sha256sum -c "$MINIROOT.sha256") || die "контрольная сумма minirootfs не совпала"
fetch "$REPO_URL/$APK_TOOLS_APK" "$CACHE/$APK_TOOLS_APK"
fetch "$REPO_URL/$LINUX_APK" "$CACHE/$LINUX_APK"

# cava отсутствует в стабильных репозиториях Alpine — берём только его .apk
# из edge/testing и ставим локальным файлом, чтобы зависимости остались
# из стабильных main/community (иначе apk потянул бы весь edge).
fetch "$EDGE_TESTING_URL/APKINDEX.tar.gz" "$CACHE/APKINDEX-edge-testing.tar.gz"
CAVA_VER=$(tar -xzOf "$CACHE/APKINDEX-edge-testing.tar.gz" APKINDEX |
	awk -v pkg=cava '$1 == "P:" pkg { found = 1; next } found && /^V:/ { print substr($1, 3); exit }')
[ -n "$CAVA_VER" ] || die "не найден cava в edge/testing"
CAVA_APK="cava-$CAVA_VER.apk"
fetch "$EDGE_TESTING_URL/$CAVA_APK" "$CACHE/$CAVA_APK"

# --- корневая файловая система ---------------------------------------------
log "Распаковка minirootfs и установка пакетов..."
tar -xzf "$CACHE/$MINIROOT" -C "$ROOTFS"
tar -xzf "$CACHE/$APK_TOOLS_APK" -C "$TOOLS" sbin/apk.static 2>/dev/null ||
	die "не удалось распаковать apk.static"
APK="$TOOLS/sbin/apk.static"
APK_REPOS="--repository $BASE_URL/main --repository $BASE_URL/community"
# Установка пакетов в оффлайн-rootfs. Триггер grub может упасть в chroot
# (grub-probe не видит /dev), поэтому перехватываем ошибку и проверяем бинарники.
if ! "$APK" --root "$ROOTFS" --arch "$ARCH" --no-cache $APK_REPOS add \
	openrc alpine-baselayout alpine-conf ssl_client ca-certificates \
	kmod eudev dbus seatd sway swaybg waybar foot fuzzel grim font-jetbrains-mono \
	mesa-dri-gallium linux-lts linux-firmware-nvidia \
	doas doas-sudo-shim newt e2fsprogs dosfstools sfdisk cfdisk parted mkinitfs \
	grub grub-efi efibootmgr util-linux tzdata fastfetch iwd $OPTIONAL_PKGS; then
	log "WARN: apk add вернул ошибку (вероятно trigger grub в оффлайн-chroot); проверяем наличие обязательных бинарников"
fi
# Локальный .apk cava: зависимости берутся из main/community стабильной ветки.
if ! "$APK" --root "$ROOTFS" --arch "$ARCH" --no-cache --force-non-repository \
	$APK_REPOS add "$CACHE/$CAVA_APK"; then
	log "WARN: установка cava вернула ошибку; проверяем бинарник"
fi

# --- контроль состава: пакеты не должны «потеряться» из образа ---------------
# Основной add выше переживает ошибку grub-триггера (в оффлайн-chroot нет
# /dev), но та же ошибка apk сопровождает I/O-сбой при извлечении файлов:
# в одной из сборок не встал usr/lib/libLLVM.so.23.1 (llvm23-libs), а mesa
# в базе осталась — ISO уезжал, и Sway падал с
# "Error relocating ... LLVMBuild...: symbol not found".
# Поэтому каждый запрошенный пакет проверяется по базе apk, а недостающее
# дозаказывается, пока всё не встанет; иначе сборка останавливается.
PKGS_REQUIRED="openrc alpine-baselayout alpine-conf ssl_client ca-certificates \
	kmod eudev dbus seatd sway swaybg waybar foot fuzzel grim font-jetbrains-mono \
	mesa-dri-gallium mesa llvm-libs linux-lts linux-firmware-nvidia \
	doas doas-sudo-shim newt e2fsprogs dosfstools sfdisk cfdisk parted mkinitfs \
	grub grub-efi efibootmgr util-linux tzdata fastfetch iwd $OPTIONAL_PKGS"
APK_DB=$ROOTFS/lib/apk/db/installed
[ -f "$APK_DB" ] || die "нет базы apk: $APK_DB"

apk_missing() {
	missing_pkgs=
	for p in $PKGS_REQUIRED; do
		grep -qxF "P:$p" "$APK_DB" || missing_pkgs="$missing_pkgs $p"
	done
}

# Явный дозаказ mesa/llvm-libs: mesa требует so:libLLVM.so.* (поле D: в APKINDEX).
log "Дозаказ mesa-dri-gallium + mesa + llvm-libs..."
"$APK" --root "$ROOTFS" --arch "$ARCH" --no-cache $APK_REPOS add \
	mesa-dri-gallium mesa llvm-libs ||
	log "WARN: add mesa/llvm-libs вернул ненулевой код — проверяем базу apk"

apk_missing
attempt=0
while [ -n "$missing_pkgs" ] && [ "$attempt" -lt 3 ]; do
	log "WARN: в базе apk отсутствуют:$missing_pkgs — повторяем (попытка $((attempt + 1))/3)"
	# shellcheck disable=SC2086
	"$APK" --root "$ROOTFS" --arch "$ARCH" --no-cache $APK_REPOS add $missing_pkgs || true
	apk_missing
	attempt=$((attempt + 1))
done
if [ -n "$missing_pkgs" ]; then
	die "apk не установил:$missing_pkgs — образ был бы неработоспособным (I/O ошибка при извлечении?)"
fi
log "Все обязательные пакеты присутствуют в базе apk"

# --- sanity-проверка: libgallium должен разрешаться musl-линковщиком ---------
# Хостовый ldd не годится: для musl-бинаря он ищет библиотеки в системе хоста
# и даёт ложный успех (libLLVM находится в /usr/lib хоста), а заодно и ложный
# "libc.musl-x86_64.so.1 => not found". Проверяем внутри chroot тем же
# /usr/bin/ldd, каким будет грузиться Sway: musl возвращает 0, только когда
# разрешились все DT_NEEDED и все символы (127 — иначе).
GALLIUM_SO=$(find "$ROOTFS/usr/lib" -maxdepth 1 -name 'libgallium-*.so' 2>/dev/null |
	sort | head -n 1)
[ -n "$GALLIUM_SO" ] || die "не найден libgallium-*.so в $ROOTFS/usr/lib (mesa-dri-gallium?)"
[ -f "$ROOTFS/usr/bin/ldd" ] || die "в образе нет /usr/bin/ldd (пакет musl)"
GALLIUM_REL=${GALLIUM_SO#"$ROOTFS"}
if [ "$(id -u)" -ne 0 ]; then
	log "WARN: проверка ldd пропущена — нужен root (chroot)"
else
	ldd_out=
	ldd_rc=0
	ldd_out=$(chroot "$ROOTFS" /usr/bin/ldd "$GALLIUM_REL" 2>&1) || ldd_rc=$?
	if [ "$ldd_rc" -ne 0 ] ||
		printf '%s\n' "$ldd_out" |
			grep -qE 'Error (relocating|loading shared library)|=> not found|symbol not found'; then
		printf '%s\n' "$ldd_out" >&2
		die "ldd $GALLIUM_REL: неразрешённые библиотеки/символы (код $ldd_rc)"
	fi
	log "ldd $GALLIUM_REL: все библиотеки (в т.ч. libLLVM) разрешены"
fi
# Файловая страховка: llvm-libs обязан оставить libLLVM.so.* (работает и без root).
find "$ROOTFS/usr/lib" -maxdepth 1 -name 'libLLVM.so.*' 2>/dev/null | grep -q . ||
	die "в $ROOTFS/usr/lib нет libLLVM.so.* (llvm23-libs не установлен?)"

# Проверка обязательных бинарников после установки
check_bin() {
	name=$1
	shift
	for p in "$@"; do
		if [ -x "$ROOTFS$p" ]; then
			return 0
		fi
	done
	die "не найден обязательный бинарник: $name (искали: $*)"
}
check_bin grub-install /usr/sbin/grub-install /usr/bin/grub-install
check_bin fastfetch /usr/bin/fastfetch /usr/sbin/fastfetch
check_bin doas /usr/bin/doas /usr/sbin/doas
check_bin whiptail /usr/bin/whiptail /usr/sbin/whiptail
check_bin setup-disk /usr/sbin/setup-disk /usr/bin/setup-disk
check_bin iwd /usr/libexec/iwd /usr/sbin/iwd /usr/bin/iwd
check_bin sfdisk /sbin/sfdisk /usr/sbin/sfdisk /usr/bin/sfdisk
check_bin cfdisk /sbin/cfdisk /usr/sbin/cfdisk /usr/bin/cfdisk
check_bin parted /usr/sbin/parted /usr/bin/parted
check_bin mkinitfs /sbin/mkinitfs /usr/sbin/mkinitfs /usr/bin/mkinitfs
check_bin grub-mkconfig /usr/sbin/grub-mkconfig /usr/bin/grub-mkconfig
check_bin apk /usr/sbin/apk /usr/bin/apk /sbin/apk
log "Обязательные бинарники проверены"

# --- apk/world, репозитории и сеть (нужны setup-disk в issetой системе) ------
# setup-disk читает /etc/apk/world и /etc/apk/repositories целевой системы.
# Если world пуст или репозитории не прописаны, установка падает уже после
# разметки диска. BRANCH можно переопределить: v3.21, edge, latest-stable.
mkdir -p "$ROOTFS/etc/apk" "$ROOTFS/etc/network"
cat > "$ROOTFS/etc/apk/world" <<'EOF'
alpine-base
linux-lts
linux-firmware-nvidia
openrc
alpine-baselayout
alpine-conf
ssl_client
ca-certificates
kmod
eudev
dbus
seatd
sfdisk
cfdisk
parted
mkinitfs
e2fsprogs
dosfstools
grub
grub-efi
efibootmgr
util-linux
tzdata
sway
swaybg
waybar
foot
fuzzel
grim
font-jetbrains-mono
mesa-dri-gallium
llvm-libs
doas
doas-sudo-shim
newt
fastfetch
iwd
EOF
# pipewire/pamixer/firmware — только реально доступные в репозиториях пакеты.
for p in $OPTIONAL_PKGS; do
	printf '%s\n' "$p" >> "$ROOTFS/etc/apk/world"
done
cat > "$ROOTFS/etc/apk/repositories" <<EOF
$BASE_URL/main
$BASE_URL/community
EOF
cat > "$ROOTFS/etc/network/interfaces" <<'EOF'
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
EOF
log "Настроены /etc/apk/world, /etc/apk/repositories и /etc/network/interfaces"

log "Распаковка ядра linux-lts..."
tar -xzf "$CACHE/$LINUX_APK" -C "$LINUXDIR" 2>/dev/null || die "не удалось распаковать linux-lts"
# Для linux-lts имя пакета может отличаться, ищем модули по стандартной структуре
KVER=$(basename "$(find "$LINUXDIR/lib/modules" -mindepth 1 -maxdepth 1 -type d | head -n 1)")
[ -n "$KVER" ] || die "не найден каталог модулей ядра"
cp "$LINUXDIR/boot/vmlinuz-lts" "$ISODIR/boot/vmlinuz-lts"

# Все модули ядра кладутся в /lib/modules/$KVER в том виде, в котором их
# поставляет Alpine (.ko.gz + modules.dep/bin). modprobe понимает такой набор
# без перегенерации depmod и не ругается при старте.
log "Установка модулей ядра в /lib/modules/$KVER ..."
mkdir -p "$ROOTFS/lib/modules"
rm -rf "$ROOTFS/lib/modules/$KVER"
cp -a "$LINUXDIR/lib/modules/$KVER" "$ROOTFS/lib/modules/$KVER"

# --- отбор модулей для initramfs --------------------------------------------
# Если брать модули из готового initramfs Alpine, в нём нет isofs/sr_mod.
# Поэтому берём модули из того же пакета, что и ядро, и раскладываем их
# в порядке зависимостей (по modules.dep) — insmod из busybox справится без kmod.
log "Подбор модулей ядра для initramfs ($KVER)..."
MODSRC="$LINUXDIR/lib/modules/$KVER"
MODDEP="$MODSRC/modules.dep"
[ -f "$MODDEP" ] || die "нет modules.dep"
MODULES=

add_module() {
	# Позиционные параметры в POSIX-shell локальны для функции — в отличие от
	# обычных переменных, их не перетирает рекурсивный вызов.
	case " $MODULES " in
	*" $1 "*) return 0 ;;
	esac
	deps=$(awk -v key="$1:" '$1 == key { $1 = ""; sub(/^[ \t]+/, ""); print; exit }' "$MODDEP")
	for d in $deps; do
		add_module "$d"
	done
	MODULES="$MODULES $1"
}

for seed in \
	kernel/drivers/cdrom/cdrom.ko.gz \
	kernel/drivers/scsi/sr_mod.ko.gz \
	kernel/drivers/ata/libata.ko.gz \
	kernel/drivers/ata/ata_piix.ko.gz \
	kernel/drivers/block/loop.ko.gz \
	kernel/fs/isofs/isofs.ko.gz \
	kernel/fs/squashfs/squashfs.ko.gz \
	kernel/fs/overlayfs/overlay.ko.gz \
	kernel/drivers/block/virtio_blk.ko.gz \
	kernel/drivers/scsi/virtio_scsi.ko.gz \
	kernel/drivers/usb/host/xhci-hcd.ko.gz \
	kernel/drivers/usb/host/xhci-pci.ko.gz \
	kernel/drivers/usb/host/ehci-hcd.ko.gz \
	kernel/drivers/usb/host/ehci-pci.ko.gz \
	kernel/drivers/usb/host/uhci-hcd.ko.gz \
	kernel/drivers/usb/host/ohci-hcd.ko.gz \
	kernel/drivers/usb/host/ohci-pci.ko.gz \
	kernel/drivers/usb/storage/usb-storage.ko.gz \
	kernel/drivers/usb/storage/uas.ko.gz \
	kernel/drivers/scsi/scsi_mod.ko.gz \
	kernel/drivers/scsi/sd_mod.ko.gz \
	kernel/drivers/nvme/host/nvme.ko.gz \
	kernel/drivers/nvme/host/nvme-core.ko.gz \
	kernel/fs/fat/vfat.ko.gz \
	kernel/fs/fat/fat.ko.gz \
	kernel/fs/fat/msdos.ko.gz \
	kernel/fs/exfat/exfat.ko.gz \
	kernel/fs/nls/nls_cp437.ko.gz \
	kernel/fs/nls/nls_utf8.ko.gz \
	kernel/fs/nls/nls_iso8859-1.ko.gz \
	kernel/drivers/hid/hid-generic.ko.gz \
	kernel/drivers/hid/usbhid/usbhid.ko.gz \
	kernel/drivers/input/evdev.ko.gz \
	kernel/drivers/input/keyboard/atkbd.ko.gz \
	kernel/drivers/input/serio/i8042.ko.gz \
	kernel/drivers/input/mouse/psmouse.ko.gz \
	kernel/drivers/i2c/i2c-hid.ko.gz \
	kernel/drivers/i2c/i2c-hid-acpi.ko.gz; do
	if [ -f "$MODSRC/$seed" ]; then
		add_module "$seed"
	fi
done

: > "$INITRD/modules.load"
for mod in $MODULES; do
	rel=${mod%.gz}
	dst="$INITRD/lib/modules/$KVER/$rel"
	mkdir -p "$(dirname "$dst")"
	gzip -dc "$MODSRC/$mod" > "$dst"
	printf '/lib/modules/%s/%s\n' "$KVER" "$rel" >> "$INITRD/modules.load"
done

# --- настройка системы ------------------------------------------------------
log "Настройка /etc (os-release, hostname, locale, motd, OpenRC, Sway)..."

cat > "$ROOTFS/etc/os-release" <<'EOF'
NAME="anty"
ID=anty
ID_LIKE=alpine
PRETTY_NAME="anty 0.2"
VERSION="0.2"
VERSION_ID="0.2"
EOF

printf 'anty\n' > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1	localhost anty
::1		localhost ip6-localhost ip6-loopback
EOF

# Waybar использует D-Bus и без machine-id пишет ошибку при каждом старте.
printf 'a11ce000000000000000000000000001\n' > "$ROOTFS/etc/machine-id"
chmod 444 "$ROOTFS/etc/machine-id"
mkdir -p "$ROOTFS/var/lib/dbus"
ln -sf /etc/machine-id "$ROOTFS/var/lib/dbus/machine-id"

# musl понимает C.UTF-8 из коробки — этого достаточно для кириллицы и UTF-8.
cat > "$ROOTFS/etc/profile.d/anty-locale.sh" <<'EOF'
# anty: корректный вывод символов логотипа (C.UTF-8 в musl).
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
EOF
cat > "$ROOTFS/etc/environment" <<'EOF'
LANG=C.UTF-8
LC_ALL=C.UTF-8
XDG_SESSION_TYPE=wayland
GTK_THEME=darkmono
EOF

if [ -s "$PROJECT_DIR/assets/logo.txt" ]; then
	cp "$PROJECT_DIR/assets/logo.txt" "$ROOTFS/etc/motd"
else
	# Фоллбэк, если assets/logo.txt отсутствует или пуст.
	cat > "$ROOTFS/etc/motd" <<'LOGO'
       _       _
        \     /
        #######
  __   # 0° °0 #   __
    \   #######   /
     \   #####   /
      \ #     # /
  -----#-------#-----
      / #     # \
     /   #####   \
    /   #######   \
 __/  #         #  \__
      #         #
       #       #
        #######
LOGO
fi

# Последовательный терминал QEMU: раскомментируем getty на ttyS0; tty1 отдаём
# под автологин пользователя anty и автозапуск Sway.
awk '
	/^tty1::respawn:/ { print "tty1::respawn:/usr/local/bin/anty-autologin"; next }
	/^#ttyS0::respawn/ { sub(/^#/, ""); print; next }
	{ print }
' "$ROOTFS/etc/inittab" > "$ROOTFS/etc/inittab.new"
mv "$ROOTFS/etc/inittab.new" "$ROOTFS/etc/inittab"
grep -q '^tty1::respawn:/usr/local/bin/anty-autologin$' "$ROOTFS/etc/inittab" ||
	printf 'tty1::respawn:/usr/local/bin/anty-autologin\n' >> "$ROOTFS/etc/inittab"

# Вход root без пароля (живая система).
awk -F: 'BEGIN { OFS = ":" } $1 == "root" { $2 = "" } { print }' \
	"$ROOTFS/etc/shadow" > "$ROOTFS/etc/shadow.new"
mv "$ROOTFS/etc/shadow.new" "$ROOTFS/etc/shadow"

# --- пользователь anty и группы --------------------------------------------
log "Создание пользователя anty и групп..."
for g in anty:1000 seat:920 video:921 input:922 audio:923; do
	name=${g%%:*}
	gid=${g##*:}
	if ! grep -q "^$name:" "$ROOTFS/etc/group"; then
		printf '%s:x:%s:\n' "$name" "$gid" >> "$ROOTFS/etc/group"
	fi
done
# tty нужен для доступа к tty1 при автологине; wheel — для doas/sudo.
for g in seat video input audio tty wheel; do
	awk -F: -v g="$g" 'BEGIN { OFS = ":" }
		$1 == g && $4 !~ /(^|:)anty(:|$)/ { $4 = ($4 == "" ? "anty" : $4 ",anty") }
		{ print }
	' "$ROOTFS/etc/group" > "$ROOTFS/etc/group.new"
	mv "$ROOTFS/etc/group.new" "$ROOTFS/etc/group"
done
if ! grep -q '^anty:' "$ROOTFS/etc/passwd"; then
	printf 'anty:x:1000:1000:anty:/home/anty:/bin/ash\n' >> "$ROOTFS/etc/passwd"
	printf 'anty::20000:0:99999:7:::\n' >> "$ROOTFS/etc/shadow"
fi
mkdir -p "$ROOTFS/home/anty"
chown -R 1000:1000 "$ROOTFS/home/anty"

# --- doas/sudo --------------------------------------------------------------
mkdir -p "$ROOTFS/etc/doas.d"
cat > "$ROOTFS/etc/doas.d/doas.conf" <<'EOF'
permit nopass :wheel
EOF
chmod 600 "$ROOTFS/etc/doas.d/doas.conf"

# --- модули, загружаемые при старте -----------------------------------------
cat > "$ROOTFS/etc/modules" <<'EOF'
# anty: модули для реального железа x86_64 и загрузки с USB/Ventoy.
loop
squashfs
overlay
isofs
sr_mod
xhci-hcd
xhci-pci
ehci-pci
ehci-hcd
uhci-hcd
ohci-pci
ohci-hcd
usb-storage
uas
sd_mod
scsi_mod
nvme
nvme-core
vfat
fat
msdos
exfat
nls_cp437
nls_utf8
hid-generic
usbhid
evdev
atkbd
i8042
psmouse
i2c-hid
i2c-hid-acpi
EOF

# --- OpenRC: udev вместо mdev, seatd для Wayland -----------------------------
mkdir -p "$ROOTFS/etc/udev/rules.d"
cat > "$ROOTFS/etc/udev/rules.d/99-anty-dri.rules" <<'EOF'
# Права на DRM-устройства для пользователя seat/videо без logind.
SUBSYSTEM=="drm", GROUP="video", MODE="0660"
EOF

[ -f "$ROOTFS/etc/init.d/udev" ] || die "eudev не установил /etc/init.d/udev"
[ -f "$ROOTFS/etc/init.d/seatd" ] || die "seatd не установил /etc/init.d/seatd"
for level in sysinit boot default shutdown; do
	mkdir -p "$ROOTFS/etc/runlevels/$level"
done
rm -f "$ROOTFS/etc/runlevels/sysinit/mdev" "$ROOTFS/etc/runlevels/sysinit/hwdrivers"
for svc in devfs dmesg procfs sysfs udev udev-trigger udev-settle; do
	ln -sf "/etc/init.d/$svc" "$ROOTFS/etc/runlevels/sysinit/$svc"
done

# Права на /dev/input/ для группы input ( anesthetized доступ anty к устройствам)
cat > "$ROOTFS/etc/udev/rules.d/99-anty-input.rules" <<'EOF'
SUBSYSTEM=="input", GROUP="input", MODE="0660"
EOF
for svc in hostname bootmisc sysctl modules localmount; do
	ln -sf "/etc/init.d/$svc" "$ROOTFS/etc/runlevels/boot/$svc"
done
for svc in seatd networking; do
	ln -sf "/etc/init.d/$svc" "$ROOTFS/etc/runlevels/default/$svc"
done
for svc in killprocs mount-ro savecache; do
	ln -sf "/etc/init.d/$svc" "$ROOTFS/etc/runlevels/shutdown/$svc"
done

# --- обои -------------------------------------------------------------------
log "Установка обоев..."
mkdir -p "$ROOTFS/usr/share/backgrounds/anty"
for f in "$PROJECT_DIR"/assets/wallpapers/*; do
	[ -f "$f" ] || continue
	cp "$f" "$ROOTFS/usr/share/backgrounds/anty/"
done
FIRST_WALLPAPER=$(find "$PROJECT_DIR/assets/wallpapers" -maxdepth 1 -type f | sort | head -n 1)
[ -n "$FIRST_WALLPAPER" ] || die "в assets/wallpapers нет файлов"
FIRST_NAME=${FIRST_WALLPAPER##*/}
[ -f "$ROOTFS/usr/share/backgrounds/anty/$FIRST_NAME" ] || die "не удалось скопировать обои"

# --- тема GTK darkmono (монохром, рамки 1px, без скруглений) -----------------
log "Установка темы GTK darkmono..."
THEME_DIR="$ROOTFS/usr/share/themes/darkmono"
mkdir -p "$THEME_DIR/gtk-3.0" "$THEME_DIR/gtk-4.0"
# Готовые файлы темы из assets имеют приоритет — копируем их целиком.
if [ -d "$PROJECT_DIR/assets/darkmono-themes" ]; then
	cp -a "$PROJECT_DIR/assets/darkmono-themes/." "$THEME_DIR/"
fi

cat >> "$THEME_DIR/gtk-3.0/gtk.css" <<'GTK3'

/* darkmono — строгий монохром anty (GTK3). */
@define-color theme_bg_color #0d0d0d;
@define-color theme_fg_color #d4d4d4;
@define-color theme_base_color #141414;
@define-color theme_text_color #d4d4d4;
@define-color theme_selected_bg_color #4a4a4a;
@define-color theme_selected_fg_color #ffffff;
@define-color theme_unfocused_bg_color #0d0d0d;
@define-color theme_unfocused_fg_color #8a8a8a;
@define-color borders #3a3a3a;
@define-color warning_color #d4d4d4;
@define-color error_color #d4d4d4;
@define-color success_color #d4d4d4;

* {
	border-radius: 0;
	box-shadow: none;
	text-shadow: none;
	-gtk-icon-shadow: none;
}

window, .background {
	background-color: #0d0d0d;
	color: #d4d4d4;
}

headerbar, .titlebar, toolbar {
	background-color: #141414;
	background-image: none;
	color: #d4d4d4;
	border: none;
	border-bottom: 1px solid #3a3a3a;
	box-shadow: none;
	min-height: 0;
	padding: 2px 6px;
}

button, .button {
	background-image: none;
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
	padding: 4px 10px;
}

button:hover { background-color: #1a1a1a; }
button:active, button:checked { background-color: #d4d4d4; color: #0d0d0d; }
button:disabled { background-color: #0d0d0d; color: #6a6a6a; border-color: #242424; }

entry, spinbutton, .entry {
	background-image: none;
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
	caret-color: #d4d4d4;
}

entry:focus, spinbutton:focus { border-color: #d4d4d4; }
entry selection { background-color: #4a4a4a; color: #ffffff; }

menu, menubar, .menu, popover, popover.background {
	background-color: #141414;
	background-image: none;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
}

menuitem { padding: 4px 8px; }
menuitem:hover { background-color: #4a4a4a; color: #ffffff; }
menu separator { background-color: #3a3a3a; }

tooltip {
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
}

scrollbar { background-color: #0d0d0d; border: none; }
scrollbar slider { background-color: #3a3a3a; border: none; min-width: 6px; min-height: 6px; }
scrollbar slider:hover { background-color: #6a6a6a; }

treeview, list, .list, view, iconview, textview text {
	background-color: #0d0d0d;
	color: #d4d4d4;
}
treeview:selected, list row:selected, .list row:selected { background-color: #4a4a4a; color: #ffffff; }

notebook, notebook header, notebook tab {
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
}
notebook tab:checked { background-color: #0d0d0d; color: #ffffff; }

switch { background-color: #141414; border: 1px solid #3a3a3a; }
switch:checked { background-color: #d4d4d4; }
switch slider { background-color: #d4d4d4; border: 1px solid #3a3a3a; }
switch:checked slider { background-color: #0d0d0d; }

check, radio, checkbutton, radiobutton { color: #d4d4d4; }
check:checked, radio:checked { background-color: #d4d4d4; color: #0d0d0d; border: 1px solid #3a3a3a; }

progressbar trough { background-color: #141414; border: 1px solid #3a3a3a; }
progressbar progress { background-color: #d4d4d4; }

scale trough { background-color: #141414; border: 1px solid #3a3a3a; }
scale highlight { background-color: #d4d4d4; }
scale slider { background-color: #d4d4d4; border: 1px solid #3a3a3a; }

separator { background-color: #3a3a3a; min-width: 1px; min-height: 1px; }
frame, .frame { border: 1px solid #3a3a3a; }
GTK3

cat >> "$THEME_DIR/gtk-4.0/gtk.css" <<'GTK4'

/* darkmono — строгий монохром anty (GTK4). */
@define-color theme_bg_color #0d0d0d;
@define-color theme_fg_color #d4d4d4;
@define-color theme_base_color #141414;
@define-color theme_text_color #d4d4d4;
@define-color theme_selected_bg_color #4a4a4a;
@define-color theme_selected_fg_color #ffffff;
@define-color theme_unfocused_bg_color #0d0d0d;
@define-color theme_unfocused_fg_color #8a8a8a;
@define-color borders #3a3a3a;

* {
	border-radius: 0;
	box-shadow: none;
	text-shadow: none;
}

window, .background {
	background-color: #0d0d0d;
	color: #d4d4d4;
}

headerbar, .titlebar {
	background-color: #141414;
	background-image: none;
	color: #d4d4d4;
	border: none;
	border-bottom: 1px solid #3a3a3a;
	box-shadow: none;
	min-height: 0;
	padding: 2px 6px;
}

button {
	background-image: none;
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
	padding: 4px 10px;
}
button:hover { background-color: #1a1a1a; }
button:active, button:checked { background-color: #d4d4d4; color: #0d0d0d; }
button:disabled { background-color: #0d0d0d; color: #6a6a6a; border-color: #242424; }

entry {
	background-image: none;
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
	caret-color: #d4d4d4;
}
entry:focus { border-color: #d4d4d4; }
entry > text > selection { background-color: #4a4a4a; color: #ffffff; }

popover, popover.background, menu {
	background-color: #141414;
	background-image: none;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
}
popover > contents { background-color: #141414; border: none; }
popover modelbutton:hover, popover menu item:hover { background-color: #4a4a4a; color: #ffffff; }

tooltip {
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
}

scrollbar { background-color: #0d0d0d; border: none; }
scrollbar slider { background-color: #3a3a3a; border: none; min-width: 6px; min-height: 6px; }
scrollbar slider:hover { background-color: #6a6a6a; }

listview, columnview, .view, textview > text {
	background-color: #0d0d0d;
	color: #d4d4d4;
}
listview > row:selected, columnview > row:selected, row:selected {
	background-color: #4a4a4a;
	color: #ffffff;
}

notebook > header { background-color: #141414; color: #d4d4d4; }
notebook > header > tabs > tab { border: 1px solid #3a3a3a; padding: 4px 10px; }
notebook > header > tabs > tab:checked { background-color: #0d0d0d; color: #ffffff; }

switch { background-color: #141414; border: 1px solid #3a3a3a; }
switch:checked { background-color: #d4d4d4; }
switch > slider { background-color: #d4d4d4; border: 1px solid #3a3a3a; }
switch:checked > slider { background-color: #0d0d0d; }

checkbutton check, checkbutton radio {
	background-color: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
}
checkbutton check:checked, checkbutton radio:checked { background-color: #d4d4d4; color: #0d0d0d; }

progressbar trough { background-color: #141414; border: 1px solid #3a3a3a; }
progressbar progress { background-color: #d4d4d4; }

scale trough { background-color: #141414; border: 1px solid #3a3a3a; }
scale highlight { background-color: #d4d4d4; }
scale slider { background-color: #d4d4d4; border: 1px solid #3a3a3a; }

separator { background-color: #3a3a3a; min-width: 1px; min-height: 1px; }
frame { border: 1px solid #3a3a3a; }
GTK4

if [ ! -f "$THEME_DIR/index.theme" ]; then
	cat > "$THEME_DIR/index.theme" <<'EOF'
[Desktop Entry]
Type=X-GNOME-Metatheme
Name=darkmono
Comment=Monochrome theme for anty
Encoding=UTF-8

[X-GNOME-Metatheme]
GtkTheme=darkmono
EOF
fi

# Пользовательские оверрайды: тот же CSS + обязательные настройки темы.
mkdir -p "$ROOTFS/home/anty/.config/gtk-3.0" "$ROOTFS/home/anty/.config/gtk-4.0"
cp "$THEME_DIR/gtk-3.0/gtk.css" "$ROOTFS/home/anty/.config/gtk-3.0/gtk.css"
cp "$THEME_DIR/gtk-4.0/gtk.css" "$ROOTFS/home/anty/.config/gtk-4.0/gtk.css"

cat > "$ROOTFS/home/anty/.config/gtk-3.0/settings.ini" <<'EOF'
[Settings]
gtk-theme-name=darkmono
gtk-application-prefer-dark-theme=1
gtk-button-images=0
gtk-menu-images=0
gtk-enable-animations=0
EOF

cat > "$ROOTFS/home/anty/.config/gtk-4.0/settings.ini" <<'EOF'
[Settings]
gtk-theme-name=darkmono
gtk-application-prefer-dark-theme=1
gtk-enable-animations=0
EOF

# --- скрипты автологина и смены обоев ---------------------------------------
mkdir -p "$ROOTFS/usr/local/bin"

cat > "$ROOTFS/usr/local/bin/anty-autologin" <<'EOF'
#!/bin/sh
# tty1: подготовить XDG_RUNTIME_DIR и войти пользователем anty без пароля.
mkdir -p /run/user/1000
chown anty:anty /run/user/1000
chmod 700 /run/user/1000

# eudev создаёт /dev/dri с правами root:root 0600, а seatd меняет их только
# после подключения клиента. Sway не может открыть DRM раньше, чем seatd
# увидит клиент, поэтому выдаём доступ заранее.
i=0
while [ ! -e /dev/dri/card0 ] && [ "$i" -lt 50 ]; do
	sleep 0.1
	i=$((i + 1))
done
for dev in /dev/dri/*; do
	[ -e "$dev" ] || continue
	chgrp video "$dev" 2>/dev/null || true
	chmod 660 "$dev" 2>/dev/null || true
done

exec /bin/su - anty -c /usr/local/bin/anty-start
EOF
chmod +x "$ROOTFS/usr/local/bin/anty-autologin"

cat > "$ROOTFS/usr/local/bin/anty-start" <<'EOF'
#!/bin/sh
# Сеанс anty: запуск Sway на реальном железе (в т.ч. NVIDIA).
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export XDG_RUNTIME_DIR=/run/user/1000
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=sway
export GTK_THEME=darkmono
export WLR_NO_HARDWARE_CURSORS=1

# У Waybar нет $DISPLAY, поэтому GLib не может сам поднять сессионный D-Bus.
if [ ! -S /run/user/1000/bus ]; then
	/usr/bin/dbus-daemon --session --fork \
		--address=unix:path=/run/user/1000/bus >/dev/null 2>&1 || true
fi
i=0
while [ ! -S /run/user/1000/bus ] && [ "$i" -lt 20 ]; do
	sleep 0.1
	i=$((i + 1))
done
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus

# Явный путь к конфигу: сессия не зависит от HOME/XDG_CONFIG_HOME.
exec /usr/bin/sway -c /etc/sway/config --unsupported-gpu
EOF
chmod +x "$ROOTFS/usr/local/bin/anty-start"
chown 1000:1000 "$ROOTFS/usr/local/bin/anty-start"

cat > "$ROOTFS/usr/local/bin/anty-wallpaper" <<'EOF'
#!/bin/sh
# Циклическая смена обоев ($mod+w = Alt+w). Состояние в XDG_RUNTIME_DIR.
set -eu
DIR=/usr/share/backgrounds/anty
STATE=${XDG_RUNTIME_DIR:-/tmp}/anty-wallpaper-index
files=$(find "$DIR" -maxdepth 1 -type f | sort)
count=$(printf '%s\n' "$files" | grep -c .)
[ "$count" -gt 0 ] || exit 0
idx=0
if [ -f "$STATE" ]; then
	read -r idx < "$STATE" || idx=0
fi
case "$idx" in ''|*[!0-9]*) idx=0 ;; esac
next=$(( (idx + 1) % count ))
file=$(printf '%s\n' "$files" | sed -n "$((next + 1))p")
printf '%s\n' "$next" > "$STATE"
killall swaybg 2>/dev/null || true
swaybg -i "$file" -m fill >/dev/null 2>&1 &
EOF
chmod +x "$ROOTFS/usr/local/bin/anty-wallpaper"

cat > "$ROOTFS/usr/local/bin/anty-screenshot" <<'EOF'
#!/bin/sh
# Снимок всего экрана через grim: ~/screenshot-YYYYmmdd-HHMMSS.png
set -eu
dir=${HOME:-/home/anty}
exec grim "$dir/screenshot-$(date +%Y%m%d-%H%M%S).png"
EOF
chmod +x "$ROOTFS/usr/local/bin/anty-screenshot"

# --- установщик anty-install ------------------------------------------------
cat > "$ROOTFS/usr/local/bin/anty-install" <<'INSTALL'
#!/bin/sh
# anty-install — консольный TUI-установщик anty (POSIX shell + whiptail).
set -eu

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

export NEWT_COLORS='
root=,black
window=,black
shadow=,black
border=white,black
title=white,black
textbox=white,black
button=black,white
actbutton=black,white
compactbutton=white,black
listbox=white,black
actlistbox=black,white
sellistbox=black,white
actsellistbox=black,white
checkbox=white,black
actcheckbox=black,white
entry=white,black
label=white,black
'

LOGO_FILE=/etc/motd
BACKTITLE="anty 0.2 installer"

errbox() { whiptail --backtitle "$BACKTITLE" --title "Ошибка" --msgbox "$1" 22 78 || true; }
die() { errbox "$1"; exit 1; }

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "Не найдена команда: $1"
}

if [ "$(id -u)" -ne 0 ]; then
	if command -v doas >/dev/null 2>&1; then
		exec doas "$0" "$@"
	elif command -v sudo >/dev/null 2>&1; then
		exec sudo "$0" "$@"
	else
		echo "anty-install: нужен root (doas/sudo не найден)" >&2
		exit 1
	fi
fi

need_cmd whiptail
need_cmd lsblk
need_cmd setup-disk
need_cmd mktemp
need_cmd awk
need_cmd blkid

LOGO_TEXT=""
if [ -f "$LOGO_FILE" ]; then
	LOGO_TEXT=$(cat "$LOGO_FILE")
fi

# Первое окно: логотип в левой колонке, приветствие — в правой.
# Ширина левой колонки 24 символа (логотип занимает максимум 22).
LOGO_TMP=$(mktemp "${TMPDIR:-/tmp}/anty-logo.XXXXXX")
RIGHT_TMP=$(mktemp "${TMPDIR:-/tmp}/anty-welcome.XXXXXX")
printf '%s\n' "$LOGO_TEXT" > "$LOGO_TMP"
cat > "$RIGHT_TMP" <<'WELCOME'
Welcome to anty 0.2!

anty is an ultra-light Alpine Linux distro,
built for speed, clarity and low memory use.

  * OpenRC init: no systemd or heavy daemons
  * Sway on Wayland with the foot terminal
  * Under 150 MB RAM in everyday use
  * Strict monochrome GTK3 / GTK4 themes
  * PipeWire audio and Wi-Fi firmware
  * Alt+Space toggles US / RU layout
  * Print takes a screenshot instantly

WARNING: the selected disk will be
completely erased. All data is lost.

Yes — start the install, No — quit.
WELCOME
WELCOME_BODY=$(awk '
	FNR == NR { logo[FNR] = $0; if (FNR > n) n = FNR; next }
	{ right[FNR] = $0; if (FNR > m) m = FNR }
	END {
		total = (n > m) ? n : m
		for (i = 1; i <= total; i++) {
			left = (i <= n) ? logo[i] : ""
			text = (i <= m) ? right[i] : ""
			sub(/[[:space:]]+$/, "", left)
			# busybox awk считает байты, поэтому ° (2 байта) заменяем
			# на однобайтовый символ только для расчёта ширины.
			width = left
			gsub(/°/, "x", width)
			pad = 24 - length(width)
			if (pad < 1) pad = 1
			printf "%s", left
			for (j = 0; j < pad; j++) printf " "
			print text
		}
	}
' "$LOGO_TMP" "$RIGHT_TMP")
rm -f "$LOGO_TMP" "$RIGHT_TMP"

# --- мастер установки: шаги 1..6 --------------------------------------------
# STEP — состояние конечного автомата. Кнопка отмены ведёт на предыдущий
# шаг (в шаге 1 — выход), прогресс виден в --backtitle "Step X/6".
TOTAL_STEPS=6
STEP=1
DO_INSTALL=0
DISK=
MODE=
PART1=
PART2=
TARGET_HOSTNAME=
TIMEZONE=
USERNAME=
PASS1=
PASS2=

while :; do
	BACKTITLE="anty 0.2 installer — Step $STEP/$TOTAL_STEPS"
	case "$STEP" in
	1) # Приветствие: логотип слева, описание справа.
		if whiptail --backtitle "$BACKTITLE" --title "anty" \
			--yesno "$WELCOME_BODY" 24 78; then
			STEP=2
		else
			exit 0
		fi
		;;
	2) # Пользователь и имя компьютера: отмена на имени хоста
		# возвращает к вводу имени пользователя.
		sub=1
		while :; do
			case "$sub" in
			1)
				if ! USERNAME=$(whiptail --backtitle "$BACKTITLE" \
					--title "User Account" \
					--inputbox "Имя пользователя:" 10 60 "anty" \
					3>&1 1>&2 2>&3); then
					STEP=1
					break
				fi
				case "$USERNAME" in
				''|*[!a-z0-9_-]*|[!a-z_]*)
					errbox "Недопустимое имя пользователя: $USERNAME"
					continue
					;;
				esac
				sub=2
				;;
			2)
				if ! TARGET_HOSTNAME=$(whiptail --backtitle "$BACKTITLE" \
					--title "System Hostname" \
					--inputbox "Имя компьютера (латиница, цифры, дефис):" \
					10 64 "anty" 3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				case "$TARGET_HOSTNAME" in
				''|*[!a-zA-Z0-9-]*|-*|*-)
					errbox "Недопустимое имя хоста: $TARGET_HOSTNAME"
					continue
					;;
				esac
				if [ "${#TARGET_HOSTNAME}" -gt 63 ]; then
					errbox "Имя хоста длиннее 63 символов."
					continue
				fi
				STEP=3
				break
				;;
			esac
		done
		;;
	3) # Пароль: отмена на повторе возвращает к первому вводу.
		sub=1
		while :; do
			case "$sub" in
			1)
				if ! PASS1=$(whiptail --backtitle "$BACKTITLE" \
					--title "Пароль" \
					--passwordbox "Пароль для $USERNAME:" 10 60 \
					3>&1 1>&2 2>&3); then
					STEP=2
					break
				fi
				if [ -z "$PASS1" ]; then
					errbox "Пароль не может быть пустым."
					continue
				fi
				sub=2
				;;
			2)
				if ! PASS2=$(whiptail --backtitle "$BACKTITLE" \
					--title "Пароль" \
					--passwordbox "Повторите пароль:" 10 60 \
					3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				if [ "$PASS1" != "$PASS2" ]; then
					errbox "Пароли не совпадают."
					sub=1
					continue
				fi
				STEP=4
				break
				;;
			esac
		done
		;;
	4) # Часовой пояс.
		sub=1
		while :; do
			case "$sub" in
			1)
				TZ_CHOICE=$(whiptail --backtitle "$BACKTITLE" \
					--title "Часовой пояс" \
					--menu "Выберите часовой пояс:" 18 72 8 \
					"UTC" "UTC" \
					"Europe/Moscow" "Москва" \
					"Europe/Berlin" "Берлин" \
					"America/New_York" "Нью-Йорк" \
					"manual" "Ввести вручную" \
					3>&1 1>&2 2>&3) || {
					STEP=3
					break
				}
				if [ "$TZ_CHOICE" = manual ]; then
					sub=2
					continue
				fi
				TIMEZONE=$TZ_CHOICE
				;;
			2)
				if ! TIMEZONE=$(whiptail --backtitle "$BACKTITLE" \
					--title "Часовой пояс" \
					--inputbox "Введите часовой пояс (например, Asia/Yekaterinburg):" \
					10 70 "" 3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				;;
			esac
			case "$TIMEZONE" in
			''|/*|*..*)
				errbox "Недопустимый часовой пояс: $TIMEZONE"
				continue
				;;
			esac
			if [ ! -f "/usr/share/zoneinfo/$TIMEZONE" ]; then
				errbox "Не найден часовой пояс: $TIMEZONE (пример: Asia/Yekaterinburg)"
				continue
			fi
			STEP=5
			break
		done
		;;
	5) # Диск и разметка; Live-носитель в список не попадает.
		# --- определение Live-носителя -------------------------------------
		# Корень Live-системы — overlay, поэтому ищем исходный ISO/squashfs,
		# смонтированный в /media/cdrom. Диск этого носителя нельзя
		# предлагать для установки: иначе можно затереть загрузочную флешку.
		LIVE_SOURCE=
		if [ -r /proc/mounts ]; then
			LIVE_SOURCE=$(awk '$2 == "/media/cdrom" { print $1; exit }' /proc/mounts)
		fi
		if [ -z "$LIVE_SOURCE" ] && command -v findmnt >/dev/null 2>&1; then
			LIVE_SOURCE=$(findmnt -n -o SOURCE /media/cdrom 2>/dev/null || true)
		fi
		if [ -z "$LIVE_SOURCE" ] && command -v blkid >/dev/null 2>&1; then
			# Запасной вариант: ISO имеет метку ANTY (или ANTY_ISO).
			for live_label in ANTY ANTY_ISO; do
				LIVE_SOURCE=$(blkid -L "$live_label" 2>/dev/null | head -n 1 || true)
				if [ -n "$LIVE_SOURCE" ]; then
					break
				fi
			done
		fi
		LIVE_DISK=
		case "$LIVE_SOURCE" in
		/dev/*)
			LIVE_DISK=$(lsblk -n -o PKNAME "$LIVE_SOURCE" 2>/dev/null |
				awk 'NF { print $1; exit }')
			if [ -n "$LIVE_DISK" ]; then
				case "$LIVE_DISK" in
				/dev/*) ;;
				*) LIVE_DISK="/dev/$LIVE_DISK" ;;
				esac
			else
				# Fallback, если lsblk не отдал родительский диск.
				case "$LIVE_SOURCE" in
				/dev/nvme*n*p[0-9]*|/dev/mmcblk*p[0-9]*)
					LIVE_DISK=${LIVE_SOURCE%%p[0-9]*}
					;;
				/dev/sd[a-z][0-9]*|/dev/vd[a-z][0-9]*)
					LIVE_DISK=${LIVE_SOURCE%%[0-9]*}
					;;
				*)
					LIVE_DISK=$LIVE_SOURCE
					;;
				esac
			fi
			;;
		esac

		# --- список дисков --------------------------------------------------
		# lsblk -b отдаёт размер в байтах: порог 512 МиБ сравнивается
		# с байтами, а в меню размер переводится в человекочитаемый вид.
		DISK_ITEMS=""
		while IFS= read -r line; do
			[ -n "$line" ] || continue
			name=$(printf '%s\n' "$line" | awk '{print $1}')
			size=$(printf '%s\n' "$line" | awk '{print $2}')
			model=$(printf '%s\n' "$line" | awk '{$1=""; $2=""; sub(/^[ \t]+/, ""); print}')
			# Виртуальные и вспомогательные устройства не годятся как цель:
			# в QEMU так встречается /dev/fd0 размером 4K.
			case "$name" in
			/dev/fd*|/dev/loop*|/dev/ram*|/dev/zram*|/dev/sr*) continue ;;
			esac
			case "$size" in
			''|*[!0-9]*) continue ;;
			esac
			[ "$size" -ge 536870912 ] || continue
			[ -b "$name" ] || continue
			if [ -n "$LIVE_DISK" ] && [ "$name" = "$LIVE_DISK" ]; then
				continue
			fi
			[ -n "$model" ] || model="disk"
			size=$(awk -v b="$size" 'BEGIN {
				if (b >= 1099511627776) printf "%.1fT", b / 1099511627776
				else if (b >= 1073741824) printf "%.1fG", b / 1073741824
				else if (b >= 1048576) printf "%.1fM", b / 1048576
				else if (b >= 1024) printf "%.1fK", b / 1024
				else printf "%dB", b
			}')
			DISK_ITEMS="${DISK_ITEMS} ${name} \"${size} ${model}\""
		done <<DISKS
$(lsblk -d -p -n -b -o NAME,SIZE,MODEL)
DISKS

		[ -n "$DISK_ITEMS" ] || die "Не найдено подходящих дисков для установки."

		DISK_PROMPT="Выберите целевой диск (ВСЕ ДАННЫЕ БУДУТ УДАЛЕНЫ):"
		if [ -n "$LIVE_DISK" ]; then
			DISK_PROMPT="Live-носитель $LIVE_DISK исключён из списка.\n\n$DISK_PROMPT"
		else
			DISK_PROMPT="Не удалось определить Live-носитель — проверьте выбор.\n\n$DISK_PROMPT"
		fi

		# Меню разделов диска для ручной разметки (смонтированные не предлагаем).
		part_menu_items() {
			skip=$1
			items=
			while IFS= read -r line; do
				[ -n "$line" ] || continue
				pname=$(printf '%s\n' "$line" | awk '{print $1}')
				psize=$(printf '%s\n' "$line" | awk '{print $2}')
				ptype=$(printf '%s\n' "$line" | awk '{print $3}')
				pfs=$(printf '%s\n' "$line" | awk '{print $4}')
				[ "$ptype" = part ] || continue
				case "$pname" in
				/dev/*) ;;
				*) pname="/dev/$pname" ;;
				esac
				[ -b "$pname" ] || continue
				[ "$pname" != "$skip" ] || continue
				if [ -r /proc/mounts ] && awk -v p="$pname" \
					'$1 == p { found = 1 } END { exit !found }' /proc/mounts; then
					continue
				fi
				[ -n "$pfs" ] || pfs="пусто"
				items="${items} ${pname} \"${psize} ${pfs}\""
			done <<PARTS
$(lsblk -p -l -n -o NAME,SIZE,TYPE,FSTYPE "$DISK")
PARTS
			printf '%s' "$items"
		}

		PART_ITEMS=
		sub=1
		while :; do
			case "$sub" in
			1)
				# shellcheck disable=SC2086
				DISK=$(eval whiptail --backtitle '"$BACKTITLE"' --title '"Выбор диска"' \
					--menu '"$DISK_PROMPT"' 18 76 8 $DISK_ITEMS 3>&1 1>&2 2>&3) || {
					STEP=4
					break
				}
				sub=2
				;;
			2) # Режим разметки.
				MODE_PROMPT="Как разметить диск $DISK:\n\n1. Auto — GPT: EFI 512M FAT32 + ext4 (остаток)\n2. Manual — вручную через cfdisk"
				MODE_CHOICE=$(whiptail --backtitle "$BACKTITLE" \
					--title "Разметка диска" \
					--menu "$MODE_PROMPT" 16 74 2 \
					"auto" "Auto (GPT + UEFI)" \
					"manual" "Manual (cfdisk)" \
					3>&1 1>&2 2>&3) || {
					sub=1
					continue
				}
				if [ "$MODE_CHOICE" = manual ]; then
					sub=3
					continue
				fi
				MODE=auto
				case "$DISK" in
				/dev/nvme*n*|/dev/mmcblk*)
					PART1="${DISK}p1"
					PART2="${DISK}p2"
					;;
				*)
					PART1="${DISK}1"
					PART2="${DISK}2"
					;;
				esac
				STEP=6
				break
				;;
			3) # Ручная разметка: cfdisk, затем выбор разделов.
				need_cmd cfdisk
				MANUAL_PROMPT="Разметка диска $DISK будет изменена.\n\nВ cfdisk создайте раздел EFI (тип EFI System, ~512M) и корневой раздел (Linux filesystem), затем выберите Write и Quit.\n\nПосле выхода выберите оба раздела в списках."
				if ! whiptail --backtitle "$BACKTITLE" \
					--title "Ручная разметка" \
					--yesno "$MANUAL_PROMPT" 18 76; then
					sub=2
					continue
				fi
				if ! cfdisk "$DISK"; then
					sub=2
					continue
				fi
				PART_ITEMS=$(part_menu_items "")
				if [ -z "$PART_ITEMS" ]; then
					errbox "На диске $DISK не найдено разделов — повторите разметку."
					continue
				fi
				sub=4
				;;
			4) # Раздел EFI.
				EFI_PROMPT="Выберите раздел для EFI (будет отформатирован в FAT32):"
				# shellcheck disable=SC2086
				EFI_PART=$(eval whiptail --backtitle '"$BACKTITLE"' --title '"Раздел EFI"' \
					--menu '"$EFI_PROMPT"' 16 72 6 $PART_ITEMS 3>&1 1>&2 2>&3) || {
					sub=3
					continue
				}
				sub=5
				;;
			5) # Корневой раздел.
				ROOT_ITEMS=$(part_menu_items "$EFI_PART")
				if [ -z "$ROOT_ITEMS" ]; then
					errbox "Нужен второй раздел для корня — повторите разметку."
					sub=3
					continue
				fi
				ROOT_PROMPT="Выберите корневой раздел (будет отформатирован в ext4):"
				ROOT_PART=$(eval whiptail --backtitle '"$BACKTITLE"' --title '"Корневой раздел"' \
					--menu '"$ROOT_PROMPT"' 16 72 6 $ROOT_ITEMS 3>&1 1>&2 2>&3) || {
					sub=4
					continue
				}
				MODE=manual
				PART1=$EFI_PART
				PART2=$ROOT_PART
				STEP=6
				break
				;;
			esac
		done
		;;
	6) # Сводка: <Install> или <Back>.
		case "$MODE" in
		auto) MODE_LABEL="Auto (GPT + UEFI)" ;;
		*) MODE_LABEL="Manual (cfdisk)" ;;
		esac
		SUMMARY="Проверьте параметры:\n\n  Диск:         $DISK\n  Разметка:     $MODE_LABEL\n  EFI:          $PART1\n  Root:         $PART2\n  Имя хоста:    $TARGET_HOSTNAME\n  Часовой пояс: $TIMEZONE\n  Пользователь: $USERNAME\n\nВНИМАНИЕ: данные на $DISK будут уничтожены!"
		CHOICE=$(whiptail --backtitle "$BACKTITLE" --title "Сводка и установка" \
			--menu "$SUMMARY" 22 76 2 \
			"Install" "Установить anty на $DISK" \
			"Back" "Назад — изменить параметры" \
			3>&1 1>&2 2>&3) || {
			STEP=5
			continue
		}
		if [ "$CHOICE" != Install ]; then
			STEP=5
			continue
		fi
		CONFIRM_PROMPT="Диск $DISK ($MODE_LABEL) будет полностью отформатирован.\n\nВсе данные будут потеряны. Продолжить?"
		if ! whiptail --backtitle "$BACKTITLE" --title "Подтверждение" \
			--yesno "$CONFIRM_PROMPT" 12 72; then
			continue
		fi
		DO_INSTALL=1
		break
		;;
	esac
done

[ "$DO_INSTALL" = 1 ] || exit 0

# --- установка --------------------------------------------------------------
# setup-disk в Live-окружении может падать из-за отсутствующих apks в
# /media/cdrom/apks, отсутствия сети/репозиториев и интерактивных вопросов.
# Поэтому установка делается явно и прозрачно, без чёрного ящика.
for tool in parted mkfs.vfat mkfs.ext4 blkid tar chroot adduser addgroup chpasswd \
	id rc-update mount umount mkinitfs grub-install grub-mkconfig find sort tail du; do
	need_cmd "$tool"
done
[ -f /boot/vmlinuz-lts ] || die "не найден /boot/vmlinuz-lts"

TARGET=/mnt/target
LOG_FILE=/tmp/anty-install.log
LOG_FDS_SAVED=0

cleanup() {
	umount "$TARGET/boot/efi" 2>/dev/null || true
	umount "$TARGET/dev/pts" 2>/dev/null || true
	umount "$TARGET/dev" 2>/dev/null || true
	umount "$TARGET/sys" 2>/dev/null || true
	umount "$TARGET/proc" 2>/dev/null || true
	umount "$TARGET" 2>/dev/null || true
}

on_exit() {
	rc=$?
	trap - 0 1 2 3 15
	set +x
	if [ "$LOG_FDS_SAVED" = 1 ]; then
		exec 1>&8 2>&9 2>/dev/null || true
		exec 8>&- 9>&- 2>/dev/null || true
		LOG_FDS_SAVED=0
	fi
	cleanup 2>/dev/null || true
	if [ "$rc" -ne 0 ]; then
		SETUP_TAIL=$(tail -n 15 "$LOG_FILE" 2>/dev/null || true)
		errbox "Установка anty завершилась с ошибкой (код $rc).

Последние 15 строк $LOG_FILE:

$SETUP_TAIL" 2>/dev/null || true
	fi
	exit "$rc"
}
trap on_exit 0
trap 'exit 130' 2
trap 'exit 143' 15
trap 'exit 129' 1

: > "$LOG_FILE"
exec 8>&1 9>&2
LOG_FDS_SAVED=1
exec >"$LOG_FILE" 2>&1
set -x

# Если диск уже был смонтирован — отмонтируем.
umount -R "$TARGET" 2>/dev/null || true
umount "$PART1" 2>/dev/null || true
umount "$PART2" 2>/dev/null || true

# --- разметка ---------------------------------------------------------------
# Auto: GPT + EFI 512M FAT32 + ext4 остаток. Manual: разделы уже созданы
# в cfdisk на шаге «Диск и разметка».
if [ "$MODE" = auto ]; then
	parted -s "$DISK" mklabel gpt
	parted -s -a optimal "$DISK" mkpart primary fat32 1MiB 513MiB
	parted -s "$DISK" set 1 esp on
	parted -s -a optimal "$DISK" mkpart primary ext4 513MiB 100%

	# Ждём появления разделов.
	i=0
	while { [ ! -b "$PART1" ] || [ ! -b "$PART2" ]; } && [ "$i" -lt 40 ]; do
		sleep 0.5
		i=$((i + 1))
	done
	command -v udevadm >/dev/null 2>&1 && udevadm settle || true
fi
[ -b "$PART1" ] || die "не появился раздел EFI $PART1"
[ -b "$PART2" ] || die "не появился root-раздел $PART2"

# --- форматирование и монтирование ------------------------------------------
mkfs.vfat -F32 "$PART1"
mkfs.ext4 -F "$PART2"

mkdir -p "$TARGET"
mount -t ext4 "$PART2" "$TARGET"
mkdir -p "$TARGET/boot/efi"
mount -t vfat "$PART1" "$TARGET/boot/efi"

# --- копирование работающей Live-системы ------------------------------------
# Оценка объёма: du -x не переходит в /proc, /sys, /dev, /run, /media/cdrom
# и /mnt/target — это отдельные файловые системы.
SRC_KB=$(du -skx / 2>/dev/null | awk 'NR == 1 { print $1 }')
[ -n "$SRC_KB" ] || SRC_KB=1
for skip in /tmp /mnt /media; do
	[ -d "$skip" ] || continue
	skip_kb=$(du -skx "$skip" 2>/dev/null | awk '{print $1}')
	[ -n "$skip_kb" ] || skip_kb=0
	SRC_KB=$((SRC_KB - skip_kb))
done
[ "$SRC_KB" -gt 0 ] || SRC_KB=1

COPY_DONE=/tmp/anty-copy-done.$$
rm -f "$COPY_DONE"

# Копирование идёт в фоне и пишет полный лог, а gauge получает проценты
# по фактическому размеру уже записанных данных.
set +x
exec 1>&8 2>&9
(
	trap 'rc=$?; : > "$COPY_DONE"; exit $rc' 0
	cd / && tar -cf - \
		--exclude ./proc --exclude ./sys --exclude ./dev --exclude ./run \
		--exclude ./tmp --exclude ./mnt --exclude ./media . |
		( cd "$TARGET" && tar -xf - )
) </dev/null >>"$LOG_FILE" 2>&1 &
COPY_PID=$!
(
	printf '0\n'
	while [ ! -f "$COPY_DONE" ] && kill -0 "$COPY_PID" 2>/dev/null; do
		sleep 1
		used=$(du -skx "$TARGET" 2>/dev/null | awk '{print $1}')
		[ -n "$used" ] || used=0
		pct=$(awk -v u="$used" -v t="$SRC_KB" \
			'BEGIN { p = int(u * 100 / t); if (p > 99) p = 99; if (p < 0) p = 0; print p }')
		printf '%s\n' "$pct"
	done
	printf '100\n'
) | whiptail --backtitle "$BACKTITLE" --title "Копирование системы" \
	--gauge "Копирование корневой ФС на $DISK..." 8 70 0
copy_rc=0
wait "$COPY_PID" || copy_rc=$?
rm -f "$COPY_DONE"
exec >>"$LOG_FILE" 2>&1
set -x
[ "$copy_rc" -eq 0 ] || die "ошибка копирования корневой ФС (см. $LOG_FILE)"

mkdir -p "$TARGET/proc" "$TARGET/sys" "$TARGET/dev" "$TARGET/dev/pts" \
	"$TARGET/run" "$TARGET/tmp" "$TARGET/mnt" "$TARGET/media" "$TARGET/boot/grub"
chmod 1777 "$TARGET/tmp"

[ -x "$TARGET/bin/busybox" ] || die "копирование системы: отсутствует /bin/busybox"
[ -f "$TARGET/sbin/init" ] || die "копирование системы: отсутствует /sbin/init"
[ -f "$TARGET/usr/bin/sway" ] || die "копирование системы: отсутствует /usr/bin/sway"

# --- hostname и часовой пояс в установленной системе ------------------------
printf '%s\n' "$TARGET_HOSTNAME" > "$TARGET/etc/hostname"
cat > "$TARGET/etc/hosts" <<EOF
127.0.0.1	localhost $TARGET_HOSTNAME
::1		localhost ip6-localhost ip6-loopback
EOF
printf '%s\n' "$TIMEZONE" > "$TARGET/etc/timezone"
cat "/usr/share/zoneinfo/$TIMEZONE" > "$TARGET/etc/localtime"
chmod 644 "$TARGET/etc/hostname" "$TARGET/etc/hosts" \
	"$TARGET/etc/timezone" "$TARGET/etc/localtime"

# Ядро и конфиг mkinitfs для реального железа.
cp /boot/vmlinuz-lts "$TARGET/boot/vmlinuz-lts"
rm -f "$TARGET/boot/initramfs.gz"
KVER=$(basename "$(find "$TARGET/lib/modules" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)")
[ -n "$KVER" ] || die "не найдены модули ядра в $TARGET/lib/modules"
mkdir -p "$TARGET/etc/mkinitfs"
cat > "$TARGET/etc/mkinitfs/mkinitfs.conf" <<'CONF'
features="base ata cdrom ext4 keymap kms mmc scsi usb virtio"
modules="ext4 jbd2 mbcache crc16 xhci-hcd xhci-pci ehci-hcd ehci-pci uhci-hcd usb-storage uas sd_mod scsi_mod nvme nvme-core vfat fat msdos exfat nls_cp437 nls_utf8"
CONF

# --- fstab по UUID ----------------------------------------------------------
EFI_UUID=$(blkid -s UUID -o value "$PART1")
ROOT_UUID=$(blkid -s UUID -o value "$PART2")
[ -n "$EFI_UUID" ] || die "не удалось получить UUID раздела EFI"
[ -n "$ROOT_UUID" ] || die "не удалось получить UUID root-раздела"
cat > "$TARGET/etc/fstab" <<EOF
UUID=$ROOT_UUID / ext4 rw,relatime 0 1
UUID=$EFI_UUID /boot/efi vfat rw,relatime,fmask=0022,dmask=0022,codepage=437,iocharset=utf8,shortname=mixed,errors=remount-ro 0 2
EOF

# --- пользователь, пароль и права ------------------------------------------
chroot "$TARGET" /bin/sh -c "
	id '$USERNAME' >/dev/null 2>&1 || adduser -D -s /bin/ash '$USERNAME'
	addgroup wheel 2>/dev/null || true
	for g in wheel seat video input audio tty; do addgroup '$USERNAME' \"\$g\" 2>/dev/null || true; done
"
if [ "$USERNAME" != anty ] && [ -d "$TARGET/home/anty" ]; then
	mkdir -p "$TARGET/home/$USERNAME"
	cp -a "$TARGET/home/anty/." "$TARGET/home/$USERNAME/"
	# Явно дублируем конфиги fuzzel и GTK darkmono в дом нового пользователя.
	if [ -f "$TARGET/home/anty/.config/fuzzel/fuzzel.ini" ]; then
		mkdir -p "$TARGET/home/$USERNAME/.config/fuzzel"
		cp -f "$TARGET/home/anty/.config/fuzzel/fuzzel.ini" \
			"$TARGET/home/$USERNAME/.config/fuzzel/fuzzel.ini"
	fi
	for v in gtk-3.0 gtk-4.0; do
		if [ -d "$TARGET/home/anty/.config/$v" ]; then
			mkdir -p "$TARGET/home/$USERNAME/.config/$v"
			cp -a "$TARGET/home/anty/.config/$v/." \
				"$TARGET/home/$USERNAME/.config/$v/"
		fi
	done
fi
UID_U=$(chroot "$TARGET" id -u "$USERNAME")
GID_U=$(chroot "$TARGET" id -g "$USERNAME")
chroot "$TARGET" chown -R "$UID_U:$GID_U" "/home/$USERNAME"
# Не логируем пароль в set -x.
set +x
printf '%s:%s\n' "$USERNAME" "$PASS1" | chroot "$TARGET" chpasswd
set -x

mkdir -p "$TARGET/etc/doas.d"
printf 'permit nopass :wheel\n' > "$TARGET/etc/doas.d/doas.conf"
chmod 600 "$TARGET/etc/doas.d/doas.conf"

# --- OpenRC -----------------------------------------------------------------
chroot "$TARGET" /bin/sh -c '
	for s in devfs dmesg procfs sysfs udev udev-trigger udev-settle; do
		rc-update add "$s" sysinit 2>/dev/null || true
	done
	for s in hostname bootmisc sysctl modules localmount; do
		rc-update add "$s" boot 2>/dev/null || true
	done
	rc-update add seatd default 2>/dev/null || true
	rc-update add dbus default 2>/dev/null || true
	rc-update add networking default 2>/dev/null || true
'

# --- chroot: initramfs и GRUB ------------------------------------------------
mount -t proc proc "$TARGET/proc"
mount -t sysfs sysfs "$TARGET/sys"
mount -o bind /dev "$TARGET/dev"
[ -d /dev/pts ] && mount -o bind /dev/pts "$TARGET/dev/pts" 2>/dev/null || true

cat > "$TARGET/etc/default/grub" <<'EOF'
GRUB_DEFAULT=0
GRUB_TIMEOUT=2
GRUB_CMDLINE_LINUX_DEFAULT="rootfstype=ext4 console=tty0"
GRUB_DISABLE_OS_PROBER=true
EOF

chroot "$TARGET" /bin/sh -c "mkinitfs -o /boot/initramfs-lts '$KVER'"
[ -f "$TARGET/boot/initramfs-lts" ] || die "mkinitfs не создал /boot/initramfs-lts"

chroot "$TARGET" /bin/sh -c 'grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=anty --no-nvram --removable'
chroot "$TARGET" /bin/sh -c 'grub-mkconfig -o /boot/grub/grub.cfg'
[ -f "$TARGET/boot/grub/grub.cfg" ] || die "grub-mkconfig не создал /boot/grub/grub.cfg"

sync
set +x
exec 1>&8 2>&9
exec 8>&- 9>&-
LOG_FDS_SAVED=0
cleanup

if whiptail --backtitle "$BACKTITLE" --title "Готово" \
	--yesno "Установка anty 0.2 завершена.\n\nПерезагрузить систему сейчас?" 10 60; then
	reboot
fi
INSTALL
chmod +x "$ROOTFS/usr/local/bin/anty-install"

# --- конфиг Sway ------------------------------------------------------------
mkdir -p "$ROOTFS/home/anty/.config/sway" "$ROOTFS/etc/sway"
cat > "$ROOTFS/home/anty/.config/sway/config" <<'SWAY'
# anty — монохромный брутализм.
set $mod Mod1
set $term foot

input "*" {
	xkb_layout us,ru
	repeat_delay 500
	repeat_rate 25
}

output "*" bg #0d0d0d solid_color

# Строгий монохром: фон #0d0d0d, капсулы/акценты #1a1a1a, текст #d4d4d4.
client.focused          #4a4a4a #1a1a1a #d4d4d4 #4a4a4a
client.focused_inactive #151515 #151515 #9a9a9a #2a2a2a
client.unfocused        #242424 #101010 #8a8a8a #242424
client.urgent           #1a1a1a #1a1a1a #d4d4d4 #d4d4d4
# Sway игнорирует client.placeholder/client.background: фон задан через output bg.

# Тонкие серые рамки 1px, без заголовков.
default_border pixel 1
default_floating_border pixel 1
hide_edge_borders smart
xwayland disable
gaps inner 6
gaps outer 2

# Обои: первый файл из /usr/share/backgrounds/anty.
# Дополнительный запуск с задержкой: Sway иногда инициализирует outputs позже exec_always.
exec_always swaybg -i @WALLPAPER@ -m fill
exec_always sh -c 'sleep 0.5 && pkill -x swaybg 2>/dev/null; swaybg -i @WALLPAPER@ -m fill &'

# Звук PipeWire (запускается в пользовательской сессии).
exec pipewire
exec pipewire-pulse
exec wireplumber

# Нижняя панель Waybar.
exec_always waybar

# Клавиши.
# --to-code привязывает комбинации к физическим скан-кодам клавиатуры,
# поэтому они работают одинаково в раскладках us и ru.
bindsym --to-code $mod+Return exec $term
bindsym --to-code $mod+d exec fuzzel
bindsym --to-code Print exec /usr/local/bin/anty-screenshot
bindsym --to-code $mod+c exec $term -e cava
bindsym --to-code $mod+w exec /usr/local/bin/anty-wallpaper
bindsym --to-code $mod+space input "*" xkb_switch_layout next
bindsym --to-code $mod+q kill
bindsym --to-code $mod+Shift+q kill
bindsym --to-code $mod+f fullscreen toggle
bindsym --to-code $mod+Shift+space floating toggle
bindsym --to-code $mod+1 workspace 1
bindsym --to-code $mod+2 workspace 2
bindsym --to-code $mod+3 workspace 3
bindsym --to-code $mod+4 workspace 4
bindsym --to-code $mod+5 workspace 5
bindsym --to-code $mod+Shift+1 move container to workspace 1
bindsym --to-code $mod+Shift+2 move container to workspace 2
bindsym --to-code $mod+Shift+3 move container to workspace 3
bindsym --to-code $mod+Shift+4 move container to workspace 4
bindsym --to-code $mod+Shift+5 move container to workspace 5
bindsym --to-code XF86AudioRaiseVolume exec pamixer --increase 5
bindsym --to-code XF86AudioLowerVolume exec pamixer --decrease 5
bindsym --to-code XF86AudioMute exec pamixer --toggle-mute
bindsym --to-code $mod+Shift+r reload

# Финальная страховка: к этому моменту outputs уже инициализированы.
# Принудительно задаём фон и перезапускаем swaybg, если он не стартовал.
exec_always sh -c 'sleep 1.5 && swaymsg output "*" bg @WALLPAPER@ fill && pkill -x swaybg 2>/dev/null; swaybg -i @WALLPAPER@ -m fill &'
SWAY
# Флаг g: в строке-страховке два вхождения @WALLPAPER@ (swaymsg и swaybg).
sed -i "s|@WALLPAPER@|/usr/share/backgrounds/anty/$FIRST_NAME|g" \
	"$ROOTFS/home/anty/.config/sway/config"
if grep -q '@WALLPAPER@' "$ROOTFS/home/anty/.config/sway/config"; then
	die "в конфиге Sway остались незаменённые @WALLPAPER@"
fi
cp "$ROOTFS/home/anty/.config/sway/config" "$ROOTFS/etc/sway/config"
# Sanity-проверка: конфиг должен быть целым, иначе Sway уйдёт в fallback-режим.
for pat in \
	"exec_always waybar" \
	"exec_always swaybg -i /usr/share/backgrounds/anty/" \
	"exec_always sh -c 'sleep 0.5 && pkill -x swaybg 2>/dev/null; swaybg -i /usr/share/backgrounds/anty/" \
	"sleep 1.5 && swaymsg output" \
	"bindsym --to-code \$mod+Return exec \$term" \
	"bindsym --to-code \$mod+d exec fuzzel" \
	"bindsym --to-code Print exec /usr/local/bin/anty-screenshot" \
	"bindsym --to-code \$mod+q kill" \
	"bindsym --to-code \$mod+Shift+q kill" \
	"bindsym --to-code \$mod+Shift+space floating toggle" \
	"bindsym --to-code \$mod+space input \"*\" xkb_switch_layout next" \
	"xkb_layout us,ru" \
	"sleep 1.5 && swaymsg output \"*\" bg /usr/share/backgrounds/anty/$FIRST_NAME fill && pkill -x swaybg 2>/dev/null; swaybg -i /usr/share/backgrounds/anty/$FIRST_NAME -m fill &"; do
	grep -qF "$pat" "$ROOTFS/home/anty/.config/sway/config" ||
		die "в конфиге Sway отсутствует строка: $pat"
done
cmp -s "$ROOTFS/home/anty/.config/sway/config" "$ROOTFS/etc/sway/config" ||
	die "конфиг Sway в /home/anty и /etc/sway различается"

# Настоящая проверка парсером Sway (бинарь уже установлен в rootfs).
# sway -C не запускает композитор: только читает конфиг и возвращает код ошибки.
if [ -x "$ROOTFS/usr/bin/sway" ] || [ -x "$ROOTFS/usr/sbin/sway" ]; then
	SWAY_CHECK=/usr/bin/sway
	[ -x "$ROOTFS/usr/sbin/sway" ] && SWAY_CHECK=/usr/sbin/sway
	if SWAY_OUT=$(chroot "$ROOTFS" /bin/sh -c \
		"HOME=/home/anty XDG_RUNTIME_DIR=/tmp WLR_BACKENDS=headless exec $SWAY_CHECK -C -c /etc/sway/config" 2>&1); then
		log "sway -C: конфиг Sway валиден"
	elif printf '%s\n' "$SWAY_OUT" | grep -q "Error on line"; then
		printf '%s\n' "$SWAY_OUT" >&2
		die "sway -C: ошибка в /etc/sway/config"
	else
		# Например, chroot без /dev/dri: конфиг проверить не удалось.
		log "WARN: sway -C не смог проверить конфиг (см. вывод ниже)"
		printf '%s\n' "$SWAY_OUT" >&2
	fi
fi

# --- конфиг Waybar ----------------------------------------------------------
mkdir -p "$ROOTFS/home/anty/.config/waybar"
cat > "$ROOTFS/home/anty/.config/waybar/config" <<'WAYBAR'
{
	"layer": "bottom",
	"position": "bottom",
	"height": 32,
	"modules-left": ["sway/workspaces"],
	"modules-center": [],
	"modules-right": ["sway/language", "pulseaudio", "network", "battery", "clock"],
	"sway/workspaces": {
		"format": "{name}",
		"all-outputs": true,
		"persistent-workspaces": {
			"1": [],
			"2": [],
			"3": [],
			"4": [],
			"5": []
		}
	},
	"clock": {
		"format": "{:%d.%m.%Y | %H:%M}",
		"interval": 60
	},
	"battery": {
		"format": "{capacity}%",
		"interval": 30
	},
	"network": {
		"format-wifi": "wifi",
		"format-ethernet": "eth",
		"format-linked": "link",
		"format-disconnected": "offline"
	},
	"sway/language": {
		"format": "{short}",
		"format-us": "US",
		"format-ru": "RU",
		"tooltip": false
	},
	"pulseaudio": {
		"format": "{volume}%",
		"format-muted": "mute",
		"on-click": "pamixer --toggle-mute",
		"on-scroll-up": "pamixer --increase 2",
		"on-scroll-down": "pamixer --decrease 2"
	}
}
WAYBAR
if command -v python3 >/dev/null 2>&1; then
	python3 -m json.tool "$ROOTFS/home/anty/.config/waybar/config" >/dev/null ||
		die "невалидный JSON в конфиге Waybar"
elif command -v jq >/dev/null 2>&1; then
	jq -e . "$ROOTFS/home/anty/.config/waybar/config" >/dev/null ||
		die "невалидный JSON в конфиге Waybar"
fi

cat > "$ROOTFS/home/anty/.config/waybar/style.css" <<'CSS'
* {
	border: none;
	border-radius: 0;
	font-family: "JetBrains Mono";
	font-size: 12px;
	min-height: 20px;
}

window#waybar {
	background: transparent;
	color: #d4d4d4;
}

#workspaces,
#clock,
#battery,
#network,
#language,
#pulseaudio {
	background: #141414;
	color: #d4d4d4;
	border: 1px solid #3a3a3a;
	border-radius: 0;
	margin: 0 3px 8px 3px;
	padding: 0 10px;
}

#workspaces button {
	background: transparent;
	color: #8a8a8a;
	border: none;
	padding: 0 6px;
}

#workspaces button.focused,
#workspaces button.active {
	background: #d4d4d4;
	color: #0d0d0d;
	border-radius: 0;
}

#workspaces button.persistent {
	color: #6a6a6a;
}

#battery.charging,
#battery.full {
	color: #d4d4d4;
}

#network.disconnected {
	color: #6a6a6a;
}

#pulseaudio.muted {
	color: #6a6a6a;
}
CSS
# GTK CSS не поддерживает text-transform: waybar падает при разборе style.css.
if grep -q "text-transform" "$ROOTFS/home/anty/.config/waybar/style.css"; then
	die "waybar/style.css: GTK не знает свойство text-transform (waybar упадёт)"
fi

# --- конфиг foot ------------------------------------------------------------
mkdir -p "$ROOTFS/home/anty/.config/foot"
cat > "$ROOTFS/home/anty/.config/foot/foot.ini" <<'FOOT'
[main]
font=JetBrains Mono:size=10
term=foot

[colors-dark]
background=0d0d0d
foreground=d4d4d4
regular0=0d0d0d
regular1=6a6a6a
regular2=8a8a8a
regular3=a6a6a6
regular4=8a8a8a
regular5=a6a6a6
regular6=c4c4c4
regular7=d4d4d4
bright0=6a6a6a
bright1=8a8a8a
bright2=8a8a8a
bright3=a6a6a6
bright4=a6a6a6
bright5=c4c4c4
bright6=c4c4c4
bright7=d4d4d4
FOOT

# --- конфиг fuzzel (монохромный лаунчер приложений) -------------------------
mkdir -p "$ROOTFS/home/anty/.config/fuzzel"
cat > "$ROOTFS/home/anty/.config/fuzzel/fuzzel.ini" <<'FUZZEL'
[main]
font=JetBrains Mono:size=11
icons-enabled=no
prompt="> "
lines=8
width=36
inner-pad=12

[colors]
background=0d0d0dff
text=d4d4d4ff
match=ffffffff
selection=1a1a1aff
selection-text=ffffffff
border=4a4a4aff

[border]
width=1
radius=0
FUZZEL

# --- конфиг fastfetch -------------------------------------------------------
mkdir -p "$ROOTFS/home/anty/.config/fastfetch"
cat > "$ROOTFS/home/anty/.config/fastfetch/config.jsonc" <<'FASTFETCH'
{
  "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": {
    "type": "file-raw",
    "source": "/etc/motd",
    "color": {
      "1": "white"
    }
  },
  "display": {
    "separator": " : ",
    "color": {
      "keys": "white",
      "title": "white"
    }
  },
  "modules": [
    "title",
    "separator",
    "os",
    "host",
    "kernel",
    "uptime",
    "packages",
    "shell",
    "display",
    "wm",
    "terminal",
    "cpu",
    "gpu",
    "memory",
    "disk",
    "localip",
    "break",
    "colors"
  ]
}
FASTFETCH

# Автозапуск fastfetch в интерактивном shell.
cat > "$ROOTFS/home/anty/.ashrc" <<'EOF'
# ~/.ashrc — anty
[ -n "$PS1" ] || return 0
[ -t 1 ] || return 0
if command -v fastfetch >/dev/null 2>&1; then
	fastfetch
fi
EOF
cat > "$ROOTFS/etc/profile.d/anty-fastfetch.sh" <<'EOF'
# anty: автозапуск fastfetch в интерактивном shell
case "$-" in
	*i*) ;;
	*) return 0 ;;
esac
[ -t 1 ] || return 0
if command -v fastfetch >/dev/null 2>&1; then
	fastfetch
fi
EOF
# ash читает ENV для интерактивных не-login shell
grep -q 'ENV=' "$ROOTFS/etc/profile" 2>/dev/null || \
	printf '\nexport ENV="$HOME/.ashrc"\n' >> "$ROOTFS/etc/profile"
chown -R 1000:1000 "$ROOTFS/home/anty"

# --- initramfs со своим /init -----------------------------------------------
log "Сборка initramfs..."
mkdir -p "$INITRD/bin" "$INITRD/lib" "$INITRD/dev" "$INITRD/proc" "$INITRD/sys" \
	"$INITRD/media/cdrom" "$INITRD/sysroot" "$INITRD/newroot" "$INITRD/run"
cp "$ROOTFS/bin/busybox" "$INITRD/bin/busybox"
# /init — shell-скрипт с шебангом #!/bin/sh: интерпретатор должен существовать
# до запуска /init (иначе ядро падает с "Failed to execute /init (error -2)").
ln -sf busybox "$INITRD/bin/sh"
cp -a "$ROOTFS/lib/ld-musl-x86_64.so.1" "$INITRD/lib/"
cp -a "$ROOTFS/lib/libc.musl-x86_64.so.1" "$INITRD/lib/"

cat > "$INITRD/init" <<'INIT'
#!/bin/sh
# anty: initramfs init. Монтирует ISO -> squashfs -> overlay и зовёт OpenRC.
PATH=/bin:/usr/bin:/sbin:/usr/sbin
export PATH

say() { printf 'anty: %s\n' "$*"; }
fail() {
	say "ОШИБКА: $*"
	say "аварийная оболочка (exit — продолжить)"
	exec /bin/sh
}

/bin/busybox --install -s /bin 2>/dev/null

mkdir -p /dev /proc /sys /media/cdrom /sysroot /newroot /run
mount -t proc -o noexec,nosuid,nodev proc /proc 2>/dev/null || true
mount -t sysfs -o noexec,nosuid,nodev sysfs /sys 2>/dev/null || true
mount -t devtmpfs -o mode=0755 devtmpfs /dev 2>/dev/null || true

say "загрузка модулей ядра"
while read -r mod; do
	[ -z "$mod" ] && continue
	insmod "$mod" 2>/dev/null || true
done < /modules.load
sleep 0.2

# Ждём появления блочных устройств (USB/оптический привод/Ventoy).
i=0
while [ "$i" -lt 80 ]; do
	[ -b /dev/sr0 ] || [ -b /dev/sda ] || [ -b /dev/sdb ] || [ -b /dev/nvme0n1 ] && break
	sleep 0.1
	i=$((i + 1))
done
sleep 0.5

say "поиск образа anty.sqfs"
found=
attempt=0
while [ "$attempt" -lt 20 ]; do
	for dev in \
		/dev/sr[0-9] /dev/sr[0-9][0-9] \
		/dev/sd[a-z] /dev/sd[a-z][0-9] /dev/sd[a-z][0-9][0-9] \
		/dev/nvme[0-9]*n[0-9]*p[0-9]* /dev/nvme[0-9]*n[0-9]* \
		/dev/vd[a-z] /dev/vd[a-z][0-9] /dev/vd[a-z][0-9][0-9] \
		/dev/mmcblk[0-9]*p[0-9]* /dev/mmcblk[0-9]*; do
		[ -b "$dev" ] || continue
		mounted=
		for fstype in iso9660 vfat exfat ext4 auto; do
			if mount -o ro -t "$fstype" "$dev" /media/cdrom 2>/dev/null; then
				mounted=1
				break
			fi
		done
		[ -n "$mounted" ] || continue
		if [ -f /media/cdrom/anty.sqfs ]; then
			found=$dev
			break
		fi
		umount /media/cdrom 2>/dev/null || true
	done
	[ -n "$found" ] && break
	attempt=$((attempt + 1))
	[ "$attempt" -lt 20 ] && sleep 0.5
done
[ -n "$found" ] || fail "не найден anty.sqfs на доступных носителях"
say "носитель: $found"

mount -t squashfs -o ro,loop /media/cdrom/anty.sqfs /sysroot ||
	fail "не удалось смонтировать squashfs"

# Нижний слой — squashfs (ro), верхний — tmpfs (rw).
mkdir -p /run/anty
mount -t tmpfs -o mode=0755 none /run/anty || fail "не удалось смонтировать tmpfs"
mkdir -p /run/anty/upper /run/anty/work
mount -t overlay -o lowerdir=/sysroot,upperdir=/run/anty/upper,workdir=/run/anty/work \
	overlay /newroot || fail "не удалось смонтировать overlay"

for d in /proc /sys /dev /media/cdrom; do
	[ -d "$d" ] || continue
	mkdir -p "/newroot$d"
	mount -o move "$d" "/newroot$d" 2>/dev/null || true
done

say "передача управления /sbin/init"
exec switch_root /newroot /sbin/init
INIT
chmod +x "$INITRD/init"
(cd "$INITRD" && find . -print | cpio -o -H newc --quiet | gzip -9 -n > "$ISODIR/boot/initramfs.gz")

log "Упаковка корневой ФС в squashfs..."
# xz — самый компактный вариант; BCJ-фильтр x86 заметно уменьшает бинарники.
mksquashfs "$ROOTFS" "$ISODIR/anty.sqfs" -noappend -comp xz -Xbcj x86 -Xdict-size 100% -b 1M -no-progress

# --- GRUB/UEFI --------------------------------------------------------------
log "Создание EFI-загрузчика GRUB (grub-mkstandalone)..."
GRUB_MODULES="iso9660 fat part_msdos part_gpt linux normal configfile search search_fs_file search_label minicmd echo halt reboot"

cat > "$WORK_DIR/grub.cfg" <<'EOF'
set default=0
set timeout=0

menuentry "anty 0.2" {
	# Метка ISO задаётся в xorriso (-V ANTY). Поиск по метке надёжнее, чем
	# поиск файла: не зависит от порядка разделов и не требует `||` (которого
	# нет в GRUB script language без модуля sh).
	search --no-floppy --label --set=root ANTY
	linux ($root)/boot/vmlinuz-lts console=tty0
	initrd ($root)/boot/initramfs.gz
}
EOF

# Конфиг встраивается прямо в EFI-приложение (memdisk: /boot/grub/grub.cfg).
grub-mkstandalone \
	-O x86_64-efi \
	--compress=xz --fonts= --locales= --themes= \
	--install-modules="$GRUB_MODULES" --modules="$GRUB_MODULES" \
	-o "$WORK_DIR/BOOTX64.EFI" \
	"/boot/grub/grub.cfg=$WORK_DIR/grub.cfg"

# Дублируем загрузчик и конфиг в корень ISO.
mkdir -p "$ISODIR/EFI/BOOT" "$ISODIR/efi/boot" "$ISODIR/boot/grub"
cp "$WORK_DIR/BOOTX64.EFI" "$ISODIR/EFI/BOOT/BOOTX64.EFI"
cp "$WORK_DIR/BOOTX64.EFI" "$ISODIR/efi/boot/bootx64.efi"
cp "$WORK_DIR/grub.cfg" "$ISODIR/boot/grub/grub.cfg"

# FAT12-образ (2.88 МБ) с тем же standalone-загрузчиком для El Torito UEFI.
EFI_IMG="$ISODIR/efi.img"
dd if=/dev/zero of="$EFI_IMG" bs=1024 count=2880 2>/dev/null
mformat -i "$EFI_IMG" -f 2880 ::
mmd -i "$EFI_IMG" ::/EFI
mmd -i "$EFI_IMG" ::/EFI/BOOT
mcopy -i "$EFI_IMG" "$WORK_DIR/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
mmd -i "$EFI_IMG" ::/boot
mmd -i "$EFI_IMG" ::/boot/grub
mcopy -i "$EFI_IMG" "$WORK_DIR/grub.cfg" ::/boot/grub/grub.cfg

# --- ISO --------------------------------------------------------------------
log "Сборка $OUT_ISO ..."
# Пишем во временный файл и переименовываем: так сборка не падает на старом
# root-owned anty.iso и не оставляет пользователю «старый» образ.
OUT_TMP="${OUT_ISO}.tmp"
rm -f "$OUT_TMP" 2>/dev/null || true
xorriso -as mkisofs \
	-o "$OUT_TMP" \
	-V ANTY -J -r \
	-e efi.img -no-emul-boot -boot-load-size 4 \
	-c boot.catalog \
	"$ISODIR"
mv -f "$OUT_TMP" "$OUT_ISO"

log "Готово: $OUT_ISO ($(du -h "$OUT_ISO" | awk '{ print $1 }'))"
log "Запуск: ./run.sh"
