#!/bin/sh
# build.sh — сборка Live-ISO "anty" на базе Alpine Linux.
# Хост сборки: CachyOS/Arch. Нужны: curl, cpio, squashfs-tools, xorriso, grub, mtools.
#
# Что получается:
#   anty.iso (v0.5) — загрузочный UEFI-образ с OpenRC, монохромным Sway,
#              foot, yambar, fuzzel, cava, обоями из assets/wallpapers,
#              anty-config и автологином anty.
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

for tool in curl tar gzip cpio awk sed dd sha256sum mksquashfs xorriso grub-mkrescue mformat mmd mcopy sort find chroot; do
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
# Каталог сборки (терминология задачи): здесь рождаются squashfs-модули,
# например $BUILD_DIR/mod-firmware.
BUILD_DIR="$WORK_DIR"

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
# Звук: ставим только то, что реально есть в main/community.
# Прошивки linux-firmware-* сюда не входят — они собираются отдельным
# модулем firmware.squashfs (см. блок «модуль прошивок» ниже).
add_optional pipewire
add_optional wireplumber
add_optional pipewire-pulse
add_optional pamixer

# --- v0.5: панель, ежедневные утилиты и шрифты ------------------------------
# yambar — ультралёгкая панель без GTK (≈0.27 МБ против ≈1.9 МБ у waybar).
# Пакет есть в community; если его нет в выбранной ветке — fallback на waybar.
BAR_CMD=yambar
BAR_PKG=yambar
if ! apk_has_pkg yambar; then
	log "WARN: yambar не найден в $BRANCH — fallback на waybar"
	BAR_CMD=waybar
	BAR_PKG=waybar
fi
add_optional "$BAR_PKG"

# Постустановочный TUI-центр настройки: дисплей, Bluetooth, Wi-Fi.
add_optional wlr-randr
add_optional bluez
add_optional bluez-openrc
add_optional iwd-openrc

# Daily toolkit: файловый менеджер, просмотр картинок, архивы.
add_optional lf
add_optional imv
add_optional tar
add_optional unzip
add_optional xz
add_optional zstd
add_optional 7zip

# Полное покрытие Unicode/эмодзи и иконки для бара.
# Тяжёлый font-jetbrains-mono-nerd (~233 МБ) намеренно не входит в ISO.
add_optional font-dejavu
add_optional font-noto-emoji
add_optional font-awesome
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
	kmod eudev dbus seatd sway swaybg foot fuzzel grim font-jetbrains-mono \
	mesa-dri-gallium linux-lts linux-firmware-none \
	doas doas-sudo-shim nano newt e2fsprogs dosfstools sfdisk cfdisk parted mkinitfs \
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
	kmod eudev dbus seatd sway swaybg foot fuzzel grim font-jetbrains-mono \
	mesa-dri-gallium mesa llvm-libs linux-lts linux-firmware-none \
	doas doas-sudo-shim nano newt e2fsprogs dosfstools sfdisk cfdisk parted mkinitfs \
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
# Мета-пакет linux-firmware (105 подпакетов, ~1.3 ГБ файлов) не должна
# попасть в образ: linux-lts требует лишь виртуальный linux-firmware-any,
# и его закрывает пустой linux-firmware-none. Без такого пина apk3 сам
# выбирает мету по умолчанию — из-за этого корневая ФС и ISO раздувались.
if grep -qxF "P:linux-firmware" "$APK_DB"; then
	die "в rootfs попал мета-пакет linux-firmware (должен стоять linux-firmware-none)"
fi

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

# --- модуль прошивок: тяжёлые linux-firmware-* уезжают отдельным squashfs ----
# Основной rootfs остаётся лёгким (без linux-firmware-*), а компактный набор
# Wi-Fi/BT/iGPU собирается в отдельный каталог и упаковывается в
# anty/modules/firmware.squashfs: init монтирует модуль поверх системы при
# загрузке (см. initramfs init ниже).
BUILD_MOD="$BUILD_DIR/mod-firmware"
# Только компактные прошивки: Wi-Fi/BT (intel с iwlwifi, rtw88/rtw89,
# ath10k/ath11k, brcm, mediatek, realtek) и iGPU (i915, amdgpu). Мета-пакет
# linux-firmware (105 подпакетов), linux-firmware-nvidia и серверные
# прошивки в набор не входят — из-за них модуль весил бы сотни мегабайт.
PKGS_FIRMWARE_CANDIDATES="linux-firmware-intel linux-firmware-iwlwifi \
	linux-firmware-rtw88 linux-firmware-rtw89 linux-firmware-ath10k \
	linux-firmware-ath11k linux-firmware-brcm linux-firmware-mediatek \
	linux-firmware-realtek linux-firmware-i915 linux-firmware-amdgpu"
# Фильтрация по кэшированным спискам пакетов (build/cache/<ver>/pkgs-*.txt):
# часть имён в текущей ветке отсутствует — например, iwlwifi-прошивки
# входят в linux-firmware-intel, отдельного пакета linux-firmware-iwlwifi нет.
PKGS_FIRMWARE=
for p in $PKGS_FIRMWARE_CANDIDATES; do
	if apk_has_pkg "$p"; then
		PKGS_FIRMWARE="$PKGS_FIRMWARE $p"
	else
		log "WARN: пакет $p не найден в репозиториях ($BRANCH) — пропускаем"
	fi
done
PKGS_FIRMWARE=${PKGS_FIRMWARE# }
[ -n "$PKGS_FIRMWARE" ] || die "ни один пакет прошивок не найден в репозиториях ($BRANCH)"
log "Сборка модуля прошивок ($BUILD_MOD): $PKGS_FIRMWARE"
rm -rf "$BUILD_MOD"
mkdir -p "$BUILD_MOD/etc/apk"
# apk-tools 3 не создаёт базу от имени non-root без --usermode, а для
# подписи пакетов нужны ключи — берём их из основного rootfs (minirootfs).
[ -d "$ROOTFS/etc/apk/keys" ] || die "нет ключей apk в $ROOTFS/etc/apk/keys"
cp -a "$ROOTFS/etc/apk/keys" "$BUILD_MOD/etc/apk/keys"
APK_USERMODE=
if [ "$(id -u)" -ne 0 ]; then
	APK_USERMODE=--usermode
fi
MOD_FW_DB=$BUILD_MOD/lib/apk/db/installed
apk_missing_fw() {
	missing_fw=
	for p in $PKGS_FIRMWARE; do
		grep -qxF "P:$p" "$MOD_FW_DB" || missing_fw="$missing_fw $p"
	done
}
# Та же схема, что и для основного rootfs: add с перехватом ошибки,
# затем ретраи по базе apk и жёсткий die, если пакеты так и не встали.
if ! "$APK" --root "$BUILD_MOD" --initdb $APK_USERMODE --arch "$ARCH" --no-cache \
	$APK_REPOS add $PKGS_FIRMWARE; then
	log "WARN: add прошивок вернул ненулевой код — проверяем базу apk"
fi
attempt=0
apk_missing_fw
while [ -n "$missing_fw" ] && [ "$attempt" -lt 3 ]; do
	log "WARN: в модуле отсутствуют:$missing_fw — повторяем (попытка $((attempt + 1))/3)"
	# shellcheck disable=SC2086
	"$APK" --root "$BUILD_MOD" --initdb $APK_USERMODE --arch "$ARCH" --no-cache \
		$APK_REPOS add $missing_fw || true
	apk_missing_fw
	attempt=$((attempt + 1))
done
if [ -n "$missing_fw" ]; then
	die "apk не установил в модуль:$missing_fw (I/O ошибка при извлечении?)"
fi
log "Все пакеты прошивок присутствуют в базе apk модуля"
# Запрет «лишних» прошивок в модуле: мета linux-firmware (весь каталог,
# 105 подпакетов) и linux-firmware-nvidia сюда не входят. Поверх кандидатов
# apk докрутит только дочерние зависимости набора — они заранее известны
# (intel→dell/hp/lenovo, brcm→cypress/synaptics); остальное = ошибка.
if grep -qxF "P:linux-firmware" "$MOD_FW_DB"; then
	die "в модуль попал мета-пакет linux-firmware (ожидался компактный набор)"
fi
# Одна строка без переносов: в case-матчинге ниже разделитель — именно
# пробел, а backslash-newline внутри кавычек оставил бы перед lenovo таб.
FW_ALLOWED="$PKGS_FIRMWARE linux-firmware-dell linux-firmware-hp linux-firmware-lenovo linux-firmware-cypress linux-firmware-synaptics"
FW_EXTRA=
for fw in $(grep '^P:linux-firmware' "$MOD_FW_DB" | cut -d: -f2); do
	case " $FW_ALLOWED " in
		*" $fw "*) ;;
		*) FW_EXTRA="$FW_EXTRA $fw" ;;
	esac
done
if [ -n "$FW_EXTRA" ]; then
	die "в модуль попали лишние прошивки:$FW_EXTRA (nvidia/серверные в набор не входят)"
fi
log "Состав модуля прошивок соответствует компактному набору"
# Файловая страховка (как у libLLVM): база могла обновиться, а файлы —
# нет: I/O-сбой при извлечении оставляет запись в базе без данных.
FW_FILES=$(find "$BUILD_MOD/lib/firmware" -type f 2>/dev/null | wc -l)
[ "$FW_FILES" -ge 100 ] ||
	die "в модуле прошивок найдено файлов: $FW_FILES (ожидалось не меньше 100)"
log "Модуль прошивок готов: $FW_FILES файлов в lib/firmware"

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
linux-firmware-none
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
foot
fuzzel
grim
font-jetbrains-mono
mesa-dri-gallium
llvm-libs
doas
doas-sudo-shim
nano
newt
fastfetch
iwd
EOF
# pipewire/pamixer — только реально доступные в репозиториях пакеты.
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
# dm-mod обязателен для Ventoy: тот отдаёт содержимое ISO как /dev/dm-*,
# mmc_block+sdhci — чтобы initramfs увидел карт-ридеры (/dev/mmcblk*).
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
	kernel/drivers/md/dm-mod.ko.gz \
	kernel/drivers/mmc/core/mmc_block.ko.gz \
	kernel/drivers/mmc/host/sdhci.ko.gz \
	kernel/drivers/mmc/host/sdhci-pci.ko.gz \
	kernel/drivers/mmc/host/sdhci-acpi.ko.gz \
	kernel/drivers/mmc/host/rtsx_pci_sdmmc.ko.gz \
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
PRETTY_NAME="anty 0.5"
VERSION="0.5"
VERSION_ID="0.5"
EOF

printf 'anty\n' > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1	localhost anty
::1		localhost ip6-localhost ip6-loopback
EOF

# Панель (yambar) использует D-Bus и без machine-id пишет ошибку при каждом старте.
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
permit nopass keepenv { WAYLAND_DISPLAY XDG_RUNTIME_DIR SWAYSOCK } :wheel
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
# Wi-Fi (iwd) и Bluetooth (bluez) — только если пакет дал init-скрипт.
for svc in iwd bluetooth; do
	[ -f "$ROOTFS/etc/init.d/$svc" ] || continue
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

# У yambar нет $DISPLAY, поэтому GLib не может сам поднять сессионный D-Bus.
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

# --- помощники панели yambar -------------------------------------------------
# Раскладка EN/RU: yambar не умеет wildcard в sway-xkb, поэтому читаем
# активную раскладку через i3-IPC Sway и отдаём один тег.
cat > "$ROOTFS/usr/local/bin/anty-bar-layout" <<'EOF'
#!/bin/sh
# Печатает один yambar-тег: layout|string|EN (или RU).
layout=--
if command -v swaymsg >/dev/null 2>&1; then
	name=$(swaymsg -t get_inputs 2>/dev/null |
		sed -n 's/.*"xkb_active_layout_name": "\([^"]*\)".*/\1/p' |
		head -n 1)
	case "$name" in
	*Russian*) layout=RU ;;
	*English*) layout=EN ;;
	"") layout=-- ;;
	*) layout=$(printf '%.2s' "$name") ;;
	esac
fi
printf 'layout|string|%s\n\n' "$layout"
EOF
chmod +x "$ROOTFS/usr/local/bin/anty-bar-layout"

# Батарея: BAT*/capacity или "AC" на машинах без аккумулятора.
cat > "$ROOTFS/usr/local/bin/anty-bar-battery" <<'EOF'
#!/bin/sh
# Печатает один yambar-тег: battery|string|78% (+78%, =78%) или AC.
bat=
for d in /sys/class/power_supply/BAT*; do
	[ -d "$d" ] || continue
	bat=$d
	break
done
if [ -z "$bat" ]; then
	printf 'battery|string|AC\n\n'
	exit 0
fi
cap=
[ -r "$bat/capacity" ] && read -r cap < "$bat/capacity"
status=
[ -r "$bat/status" ] && read -r status < "$bat/status"
case "$cap" in ''|*[!0-9]*) cap=-- ;; esac
case "$status" in
Charging) mark="+" ;;
Discharging) mark="" ;;
Full) mark="=" ;;
*) mark="" ;;
esac
case "$cap" in
--) printf 'battery|string|--\n\n' ;;
*) printf 'battery|string|%s%s%%\n\n' "$mark" "$cap" ;;
esac
EOF
chmod +x "$ROOTFS/usr/local/bin/anty-bar-battery"

# --- установщик anty-install ------------------------------------------------
cat > "$ROOTFS/usr/local/bin/anty-install" <<'INSTALL'
#!/bin/sh
# anty-install — консольный TUI-установщик anty (POSIX shell + whiptail).
# Интерфейс локализован: язык выбирается на первом экране (en — по
# умолчанию, ru), все пользовательские строки живут в словаре set_lang().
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

# --- словарь интерфейса -----------------------------------------------------
# Все пользовательские строки установщика. Шаблоны с %s раскрываются
# printf'ом в месте вызова. set_lang вызывается до первого диалога:
# en — язык по умолчанию, затем пользователь выбирает язык на стартовом
# экране (он двуязычный и в словаре не нуждается).
set_lang() {
	case "$1" in
	ru)
		L_BACKTITLE="anty 0.5 установщик"
		L_ERR_TITLE="Ошибка"
		L_NEED_CMD="Не найдена команда: %s"
		L_ROOT_REQ="anty-install: нужен root (doas/sudo не найден)"

		L_WELCOME='Добро пожаловать в anty 0.5!

anty — сверхлёгкий дистрибутив на базе Alpine Linux,
созданный для скорости, ясности и малого потребления памяти.

  * Инициализация OpenRC: без systemd и тяжёлых демонов
  * Sway на Wayland с терминалом foot
  * Менее 150 МБ RAM в обычной работе
  * Строгие монохромные темы GTK3 / GTK4
  * Аудио PipeWire и прошивки Wi-Fi
  * Alt+Space переключает раскладку клавиатуры
  * Print мгновенно делает скриншот

ВНИМАНИЕ: выбранный диск будет
полностью стёрт. Все данные потеряны.

Да — начать установку, Нет — выйти.'

		L_T_USER="Учётная запись"
		L_P_USER="Имя пользователя:"
		L_BAD_USER="Недопустимое имя пользователя: %s"
		L_T_HOST="Имя компьютера"
		L_P_HOST="Имя компьютера (латиница, цифры, дефис):"
		L_BAD_HOST="Недопустимое имя хоста: %s"
		L_HOST_LEN="Имя хоста длиннее 63 символов."

		L_T_PASS="Пароль"
		L_P_PASS="Пароль для %s:"
		L_PASS_EMPTY="Пароль не может быть пустым."
		L_P_PASS2="Повторите пароль:"
		L_PASS_DIFF="Пароли не совпадают."

		L_T_TZ="Часовой пояс"
		L_P_TZ="Выберите часовой пояс:"
		L_TZ_MOSCOW="Москва"
		L_TZ_BERLIN="Берлин"
		L_TZ_NY="Нью-Йорк"
		L_TZ_MANUAL="Ввести вручную"
		L_P_TZ_MANUAL="Введите часовой пояс (например, Asia/Yekaterinburg):"
		L_BAD_TZ="Недопустимый часовой пояс: %s"
		L_TZ_NOTFOUND="Не найден часовой пояс: %s (пример: Asia/Yekaterinburg)"

		L_T_KB="Раскладка клавиатуры"
		L_P_KB="Выберите раскладку клавиатуры для устанавливаемой системы:"
		L_KB_US="Английская (US)"
		L_KB_US_RU="Английская / Русская"
		L_KB_US_DE="Английская / Немецкая"
		L_KB_US_FR="Английская / Французская"
		L_KB_US_ES="Английская / Испанская"
		L_KB_US_UA="Английская / Украинская"
		L_KB_CUSTOM="Вручную..."
		L_BACK_ITEM="Назад (предыдущий шаг)"
		L_P_KB_CUSTOM="Введите XKB-код раскладки (например, us,ru):"
		L_BAD_KB="Недопустимый код раскладки: %s"

		L_T_DISK="Выбор диска"
		L_P_DISK="Выберите целевой диск (ВСЕ ДАННЫЕ БУДУТ УДАЛЕНЫ):"
		L_LIVE_EXCL="Live-носитель %s исключён из списка."
		L_LIVE_UNKNOWN="Не удалось определить Live-носитель — проверьте выбор."
		L_NO_DISKS="Не найдено подходящих дисков для установки."
		L_T_MODE="Разметка диска"
		L_P_MODE="Как разметить диск %s:\n\n1. Auto — GPT: EFI 512M FAT32 + ext4 (остаток)\n2. Manual — вручную через cfdisk"
		L_MODE_AUTO="Auto (GPT + UEFI)"
		L_MODE_MANUAL="Manual (cfdisk)"
		L_T_MANUAL="Ручная разметка"
		L_P_MANUAL="Разметка диска %s будет изменена.\n\nВ cfdisk создайте раздел EFI (тип EFI System, ~512M) и корневой раздел (Linux filesystem), затем выберите Write и Quit.\n\nПосле выхода выберите оба раздела в списках."
		L_NO_PARTS="На диске %s не найдено разделов — повторите разметку."
		L_T_EFI="Раздел EFI"
		L_P_EFI="Выберите раздел для EFI (будет отформатирован в FAT32):"
		L_NO_ROOT2="Нужен второй раздел для корня — повторите разметку."
		L_T_ROOT="Корневой раздел"
		L_P_ROOT="Выберите корневой раздел (будет отформатирован в ext4):"
		L_FS_EMPTY="пусто"

		L_T_SUMMARY="Сводка и установка"
		L_SUMMARY='Проверьте параметры:

  Диск:         %s
  Разметка:     %s
  EFI:          %s
  Root:         %s
  Имя хоста:    %s
  Часовой пояс: %s
  Пользователь: %s
  Раскладка:    %s

ВНИМАНИЕ: данные на %s будут уничтожены!'
		L_INSTALL_DESC="Установить anty на %s"
		L_BACK_DESC="Назад — изменить параметры"
		L_T_CONFIRM="Подтверждение"
		L_CONFIRM="Диск %s (%s) будет полностью отформатирован.\n\nВсе данные будут потеряны. Продолжить?"

		L_NO_VMLINUZ="не найден /boot/vmlinuz-lts"
		L_T_COPY="Копирование системы"
		L_COPY_GAUGE="Копирование корневой ФС на %s..."
		L_COPY_ERR="ошибка копирования корневой ФС (см. %s)"
		L_MOD_ERR="ошибка копирования модулей из /mnt/modules (см. %s)"
		L_NO_BUSYBOX="копирование системы: отсутствует /bin/busybox"
		L_NO_INIT="копирование системы: отсутствует /sbin/init"
		L_NO_SWAY="копирование системы: отсутствует /usr/bin/sway"
		L_NO_CONFIG_TOOL="копирование системы: отсутствует /usr/local/bin/anty-config"
		L_NO_EFI_PART="не появился раздел EFI %s"
		L_NO_ROOT_PART="не появился root-раздел %s"
		L_NO_MODULES="не найдены модули ядра в %s"
		L_NO_EFI_UUID="не удалось получить UUID раздела EFI"
		L_NO_ROOT_UUID="не удалось получить UUID root-раздела"
		L_NO_INITRAMFS="mkinitfs не создал /boot/initramfs-lts"
		L_NO_GRUBCFG="grub-mkconfig не создал /boot/grub/grub.cfg"
		L_KB_APPLY_ERR="не удалось применить раскладку клавиатуры в %s"
		L_INSTALL_ERR="Установка anty завершилась с ошибкой (код %s).\n\nПоследние 15 строк %s:\n\n%s"
		L_T_DONE="Готово"
		L_DONE="Установка anty 0.5 завершена.\n\nПерезагрузить систему сейчас?"
		;;
	*)
		L_BACKTITLE="anty 0.5 installer"
		L_ERR_TITLE="Error"
		L_NEED_CMD="Command not found: %s"
		L_ROOT_REQ="anty-install: root required (doas/sudo not found)"

		L_WELCOME='Welcome to anty 0.5!

anty is an ultra-light Alpine Linux distro,
built for speed, clarity and low memory use.

  * OpenRC init: no systemd or heavy daemons
  * Sway on Wayland with the foot terminal
  * Under 150 MB RAM in everyday use
  * Strict monochrome GTK3 / GTK4 themes
  * PipeWire audio and Wi-Fi firmware
  * Alt+Space switches the keyboard layout
  * Print takes a screenshot instantly

WARNING: the selected disk will be
completely erased. All data is lost.

Yes — start the install, No — quit.'

		L_T_USER="User Account"
		L_P_USER="Username:"
		L_BAD_USER="Invalid username: %s"
		L_T_HOST="System Hostname"
		L_P_HOST="Hostname (letters, digits, hyphen):"
		L_BAD_HOST="Invalid hostname: %s"
		L_HOST_LEN="Hostname longer than 63 characters."

		L_T_PASS="Password"
		L_P_PASS="Password for %s:"
		L_PASS_EMPTY="Password cannot be empty."
		L_P_PASS2="Repeat password:"
		L_PASS_DIFF="Passwords do not match."

		L_T_TZ="Timezone"
		L_P_TZ="Select a timezone:"
		L_TZ_MOSCOW="Moscow"
		L_TZ_BERLIN="Berlin"
		L_TZ_NY="New York"
		L_TZ_MANUAL="Enter manually"
		L_P_TZ_MANUAL="Enter a timezone (e.g. Asia/Yekaterinburg):"
		L_BAD_TZ="Invalid timezone: %s"
		L_TZ_NOTFOUND="Timezone not found: %s (example: Asia/Yekaterinburg)"

		L_T_KB="Keyboard Layout"
		L_P_KB="Select the keyboard layout for the installed system:"
		L_KB_US="English (US)"
		L_KB_US_RU="English / Russian"
		L_KB_US_DE="English / German"
		L_KB_US_FR="English / French"
		L_KB_US_ES="English / Spanish"
		L_KB_US_UA="English / Ukrainian"
		L_KB_CUSTOM="Custom..."
		L_BACK_ITEM="Back (previous step)"
		L_P_KB_CUSTOM="Enter an XKB layout code (e.g. us,ru):"
		L_BAD_KB="Invalid layout code: %s"

		L_T_DISK="Select Disk"
		L_P_DISK="Choose the target disk (ALL DATA WILL BE ERASED):"
		L_LIVE_EXCL="Live medium %s is excluded from the list."
		L_LIVE_UNKNOWN="Could not detect the live medium — check your selection."
		L_NO_DISKS="No suitable disks found for installation."
		L_T_MODE="Partitioning"
		L_P_MODE="How to partition %s:\n\n1. Auto — GPT: EFI 512M FAT32 + ext4 (the rest)\n2. Manual — via cfdisk"
		L_MODE_AUTO="Auto (GPT + UEFI)"
		L_MODE_MANUAL="Manual (cfdisk)"
		L_T_MANUAL="Manual Partitioning"
		L_P_MANUAL="The disk %s will be repartitioned.\n\nIn cfdisk create an EFI partition (type EFI System, ~512M) and a root partition (Linux filesystem), then choose Write and Quit.\n\nAfterwards pick both partitions in the lists."
		L_NO_PARTS="No partitions found on %s — redo the partitioning."
		L_T_EFI="EFI Partition"
		L_P_EFI="Select the EFI partition (will be formatted as FAT32):"
		L_NO_ROOT2="A second partition is needed for root — redo the partitioning."
		L_T_ROOT="Root Partition"
		L_P_ROOT="Select the root partition (will be formatted as ext4):"
		L_FS_EMPTY="empty"

		L_T_SUMMARY="Summary & Install"
		L_SUMMARY='Check the settings:

  Disk:         %s
  Partitioning: %s
  EFI:          %s
  Root:         %s
  Hostname:     %s
  Timezone:     %s
  User:         %s
  Keyboard:     %s

WARNING: all data on %s will be destroyed!'
		L_INSTALL_DESC="Install anty on %s"
		L_BACK_DESC="Back — change settings"
		L_T_CONFIRM="Confirmation"
		L_CONFIRM="%s (%s) will be completely formatted.\n\nAll data will be lost. Continue?"

		L_NO_VMLINUZ="/boot/vmlinuz-lts not found"
		L_T_COPY="Copying System"
		L_COPY_GAUGE="Copying the root filesystem to %s..."
		L_COPY_ERR="root filesystem copy failed (see %s)"
		L_MOD_ERR="module copy from /mnt/modules failed (see %s)"
		L_NO_BUSYBOX="copy: /bin/busybox missing"
		L_NO_INIT="copy: /sbin/init missing"
		L_NO_SWAY="copy: /usr/bin/sway missing"
		L_NO_CONFIG_TOOL="copy: /usr/local/bin/anty-config missing"
		L_NO_EFI_PART="EFI partition %s did not appear"
		L_NO_ROOT_PART="root partition %s did not appear"
		L_NO_MODULES="kernel modules not found in %s"
		L_NO_EFI_UUID="could not get the UUID of the EFI partition"
		L_NO_ROOT_UUID="could not get the UUID of the root partition"
		L_NO_INITRAMFS="mkinitfs did not create /boot/initramfs-lts"
		L_NO_GRUBCFG="grub-mkconfig did not create /boot/grub/grub.cfg"
		L_KB_APPLY_ERR="failed to apply the keyboard layout in %s"
		L_INSTALL_ERR="Installation failed (code %s).\n\nLast 15 lines of %s:\n\n%s"
		L_T_DONE="Done"
		L_DONE="anty 0.5 installation complete.\n\nReboot the system now?"
		;;
	esac
}
set_lang en
BACKTITLE=$L_BACKTITLE

errbox() { whiptail --backtitle "$BACKTITLE" --title "$L_ERR_TITLE" --msgbox "$1" 22 78 || true; }
die() { errbox "$1"; exit 1; }

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "$(printf "$L_NEED_CMD" "$1")"
}

if [ "$(id -u)" -ne 0 ]; then
	if command -v doas >/dev/null 2>&1; then
		exec doas "$0" "$@"
	elif command -v sudo >/dev/null 2>&1; then
		exec sudo "$0" "$@"
	else
		echo "$L_ROOT_REQ" >&2
		exit 1
	fi
fi

need_cmd whiptail

# --- выбор языка: самый первый экран, до приветствия ------------------------
# Строки этого экрана двуязычные — словарь ещё не выбран.
LANG_CHOICE=$(whiptail --backtitle "anty 0.5 installer / anty 0.5 установщик" \
	--title "Language / Язык" \
	--menu "Select the interface language / Выберите язык интерфейса:" \
	12 64 2 \
	"en" "English" \
	"ru" "Русский" \
	3>&1 1>&2 2>&3) || LANG_CHOICE=en
set_lang "$LANG_CHOICE"
BACKTITLE=$L_BACKTITLE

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
printf '%s\n' "$L_WELCOME" > "$RIGHT_TMP"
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

# --- мастер установки: шаги 1..7 --------------------------------------------
# STEP — состояние конечного автомата. Кнопка отмены ведёт на предыдущий
# шаг (в шаге 1 — выход), прогресс виден в --backtitle "Step X/7".
TOTAL_STEPS=7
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
XKB_LAYOUT=

while :; do
	BACKTITLE="$L_BACKTITLE — Step $STEP/$TOTAL_STEPS"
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
					--title "$L_T_USER" \
					--inputbox "$L_P_USER" 10 60 "anty" \
					3>&1 1>&2 2>&3); then
					STEP=1
					break
				fi
				case "$USERNAME" in
				''|*[!a-z0-9_-]*|[!a-z_]*)
					errbox "$(printf "$L_BAD_USER" "$USERNAME")"
					continue
					;;
				esac
				sub=2
				;;
			2)
				if ! TARGET_HOSTNAME=$(whiptail --backtitle "$BACKTITLE" \
					--title "$L_T_HOST" \
					--inputbox "$L_P_HOST" \
					10 64 "anty" 3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				case "$TARGET_HOSTNAME" in
				''|*[!a-zA-Z0-9-]*|-*|*-)
					errbox "$(printf "$L_BAD_HOST" "$TARGET_HOSTNAME")"
					continue
					;;
				esac
				if [ "${#TARGET_HOSTNAME}" -gt 63 ]; then
					errbox "$L_HOST_LEN"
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
					--title "$L_T_PASS" \
					--passwordbox "$(printf "$L_P_PASS" "$USERNAME")" 10 60 \
					3>&1 1>&2 2>&3); then
					STEP=2
					break
				fi
				if [ -z "$PASS1" ]; then
					errbox "$L_PASS_EMPTY"
					continue
				fi
				sub=2
				;;
			2)
				if ! PASS2=$(whiptail --backtitle "$BACKTITLE" \
					--title "$L_T_PASS" \
					--passwordbox "$L_P_PASS2" 10 60 \
					3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				if [ "$PASS1" != "$PASS2" ]; then
					errbox "$L_PASS_DIFF"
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
					--title "$L_T_TZ" \
					--menu "$L_P_TZ" 18 72 8 \
					"UTC" "UTC" \
					"Europe/Moscow" "$L_TZ_MOSCOW" \
					"Europe/Berlin" "$L_TZ_BERLIN" \
					"America/New_York" "$L_TZ_NY" \
					"manual" "$L_TZ_MANUAL" \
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
					--title "$L_T_TZ" \
					--inputbox "$L_P_TZ_MANUAL" \
					10 70 "" 3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				;;
			esac
			case "$TIMEZONE" in
			''|/*|*..*)
				errbox "$(printf "$L_BAD_TZ" "$TIMEZONE")"
				continue
				;;
			esac
			if [ ! -f "/usr/share/zoneinfo/$TIMEZONE" ]; then
				errbox "$(printf "$L_TZ_NOTFOUND" "$TIMEZONE")"
				continue
			fi
			STEP=5
			break
		done
		;;
	5) # Раскладка клавиатуры устанавливаемой системы.
		# Выбранная раскладка подменит us,ru в конфиге Sway установленной
		# системы (см. блок «раскладка клавиатуры» в теле установки).
		sub=1
		while :; do
			case "$sub" in
			1)
				KB_CHOICE=$(whiptail --backtitle "$BACKTITLE" \
					--title "$L_T_KB" \
					--menu "$L_P_KB" 18 72 8 \
					"us" "$L_KB_US" \
					"us,ru" "$L_KB_US_RU" \
					"us,de" "$L_KB_US_DE" \
					"us,fr" "$L_KB_US_FR" \
					"us,es" "$L_KB_US_ES" \
					"us,ua" "$L_KB_US_UA" \
					"custom" "$L_KB_CUSTOM" \
					"back" "$L_BACK_ITEM" \
					3>&1 1>&2 2>&3) || {
					STEP=4
					break
				}
				case "$KB_CHOICE" in
				back)
					STEP=4
					break
					;;
				custom)
					sub=2
					;;
				*)
					XKB_LAYOUT=$KB_CHOICE
					STEP=6
					break
					;;
				esac
				;;
			2)
				if ! XKB_LAYOUT=$(whiptail --backtitle "$BACKTITLE" \
					--title "$L_T_KB" \
					--inputbox "$L_P_KB_CUSTOM" 10 64 "" \
					3>&1 1>&2 2>&3); then
					sub=1
					continue
				fi
				# XKB-код попадает в sed-подмену конфига Sway, поэтому
				# допускаются только буквы, цифры, запятая, _ и -.
				case "$XKB_LAYOUT" in
				''|,*|*,|*,,*|*[!A-Za-z0-9_,-]*)
					errbox "$(printf "$L_BAD_KB" "$XKB_LAYOUT")"
					continue
					;;
				esac
				STEP=6
				break
				;;
			esac
		done
		;;
	6) # Диск и разметка; Live-носитель в список не попадает.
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
			# Запасной вариант: ISO имеет метку ANTY (ANTY_ISO) либо
			# ISOIMAGE — такую ставит grub-mkrescue для гибридного ISO.
			for live_label in ANTY ANTY_ISO ISOIMAGE; do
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

		[ -n "$DISK_ITEMS" ] || die "$L_NO_DISKS"

		DISK_PROMPT=$L_P_DISK
		if [ -n "$LIVE_DISK" ]; then
			DISK_PROMPT="$(printf "$L_LIVE_EXCL" "$LIVE_DISK")\n\n$DISK_PROMPT"
		else
			DISK_PROMPT="$L_LIVE_UNKNOWN\n\n$DISK_PROMPT"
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
				[ -n "$pfs" ] || pfs="$L_FS_EMPTY"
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
				DISK=$(eval whiptail --backtitle '"$BACKTITLE"' --title '"$L_T_DISK"' \
					--menu '"$DISK_PROMPT"' 18 76 8 $DISK_ITEMS 3>&1 1>&2 2>&3) || {
					STEP=5
					break
				}
				sub=2
				;;
			2) # Режим разметки.
				MODE_PROMPT=$(printf "$L_P_MODE" "$DISK")
				MODE_CHOICE=$(whiptail --backtitle "$BACKTITLE" \
					--title "$L_T_MODE" \
					--menu "$MODE_PROMPT" 16 74 2 \
					"auto" "$L_MODE_AUTO" \
					"manual" "$L_MODE_MANUAL" \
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
				STEP=7
				break
				;;
			3) # Ручная разметка: cfdisk, затем выбор разделов.
				need_cmd cfdisk
				MANUAL_PROMPT=$(printf "$L_P_MANUAL" "$DISK")
				if ! whiptail --backtitle "$BACKTITLE" \
					--title "$L_T_MANUAL" \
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
					errbox "$(printf "$L_NO_PARTS" "$DISK")"
					continue
				fi
				sub=4
				;;
			4) # Раздел EFI.
				EFI_PROMPT=$L_P_EFI
				# shellcheck disable=SC2086
				EFI_PART=$(eval whiptail --backtitle '"$BACKTITLE"' --title '"$L_T_EFI"' \
					--menu '"$EFI_PROMPT"' 16 72 6 $PART_ITEMS 3>&1 1>&2 2>&3) || {
					sub=3
					continue
				}
				sub=5
				;;
			5) # Корневой раздел.
				ROOT_ITEMS=$(part_menu_items "$EFI_PART")
				if [ -z "$ROOT_ITEMS" ]; then
					errbox "$L_NO_ROOT2"
					sub=3
					continue
				fi
				ROOT_PROMPT=$L_P_ROOT
				ROOT_PART=$(eval whiptail --backtitle '"$BACKTITLE"' --title '"$L_T_ROOT"' \
					--menu '"$ROOT_PROMPT"' 16 72 6 $ROOT_ITEMS 3>&1 1>&2 2>&3) || {
					sub=4
					continue
				}
				MODE=manual
				PART1=$EFI_PART
				PART2=$ROOT_PART
				STEP=7
				break
				;;
			esac
		done
		;;
	7) # Сводка: <Install> или <Back>.
		case "$MODE" in
		auto) MODE_LABEL=$L_MODE_AUTO ;;
		*) MODE_LABEL=$L_MODE_MANUAL ;;
		esac
		SUMMARY=$(printf "$L_SUMMARY" "$DISK" "$MODE_LABEL" "$PART1" "$PART2" \
			"$TARGET_HOSTNAME" "$TIMEZONE" "$USERNAME" "$XKB_LAYOUT" "$DISK")
		CHOICE=$(whiptail --backtitle "$BACKTITLE" --title "$L_T_SUMMARY" \
			--menu "$SUMMARY" 22 76 2 \
			"Install" "$(printf "$L_INSTALL_DESC" "$DISK")" \
			"Back" "$L_BACK_DESC" \
			3>&1 1>&2 2>&3) || {
			STEP=6
			continue
		}
		if [ "$CHOICE" != Install ]; then
			STEP=6
			continue
		fi
		CONFIRM_PROMPT=$(printf "$L_CONFIRM" "$DISK" "$MODE_LABEL")
		if ! whiptail --backtitle "$BACKTITLE" --title "$L_T_CONFIRM" \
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
[ -f /boot/vmlinuz-lts ] || die "$L_NO_VMLINUZ"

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
		errbox "$(printf "$L_INSTALL_ERR" "$rc" "$LOG_FILE" "$SETUP_TAIL")" \
			2>/dev/null || true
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
[ -b "$PART1" ] || die "$(printf "$L_NO_EFI_PART" "$PART1")"
[ -b "$PART2" ] || die "$(printf "$L_NO_ROOT_PART" "$PART2")"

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
) | whiptail --backtitle "$BACKTITLE" --title "$L_T_COPY" \
	--gauge "$(printf "$L_COPY_GAUGE" "$DISK")" 8 70 0
copy_rc=0
wait "$COPY_PID" || copy_rc=$?
rm -f "$COPY_DONE"
exec >>"$LOG_FILE" 2>&1
set -x
[ "$copy_rc" -eq 0 ] || die "$(printf "$L_COPY_ERR" "$LOG_FILE")"

mkdir -p "$TARGET/proc" "$TARGET/sys" "$TARGET/dev" "$TARGET/dev/pts" \
	"$TARGET/run" "$TARGET/tmp" "$TARGET/mnt" "$TARGET/media" "$TARGET/boot/grub"
chmod 1777 "$TARGET/tmp"

[ -x "$TARGET/bin/busybox" ] || die "$L_NO_BUSYBOX"
[ -f "$TARGET/sbin/init" ] || die "$L_NO_INIT"
[ -f "$TARGET/usr/bin/sway" ] || die "$L_NO_SWAY"
[ -f "$TARGET/usr/local/bin/anty-config" ] || die "$L_NO_CONFIG_TOOL"
chmod +x "$TARGET/usr/local/bin/anty-config"

# --- модули .squashfs, подключённые в Live-системе --------------------------
# Основной tar выше копирует объединённый view overlayfs, но /mnt в нём
# исключён — содержимое смонтированных модулей переносим явно, чтобы
# прошивки Wi-Fi/GPU работали и после установки (слой поверх системы).
if [ -d /mnt/modules ]; then
	for mod_dir in /mnt/modules/*; do
		[ -d "$mod_dir" ] || continue
		( cd "$mod_dir" && tar -cf - . ) | ( cd "$TARGET" && tar -xf - ) ||
			die "$(printf "$L_MOD_ERR" "$LOG_FILE")"
	done
fi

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

# --- раскладка клавиатуры в конфиге Sway ------------------------------------
# Раскладка, выбранная на шаге Keyboard Layout, подменяет us,ru по
# умолчанию и в домашнем конфиге, и в системном: копия домашнего конфига
# новому пользователю сделает это ниже.
for sway_cfg in "$TARGET/home/anty/.config/sway/config" \
	"$TARGET/etc/sway/config"; do
	[ -f "$sway_cfg" ] || continue
	grep -q 'xkb_layout ' "$sway_cfg" ||
		die "$(printf "$L_KB_APPLY_ERR" "$sway_cfg")"
	sed -i "s/xkb_layout .*/xkb_layout $XKB_LAYOUT/" "$sway_cfg"
done

# Ядро и конфиг mkinitfs для реального железа.
cp /boot/vmlinuz-lts "$TARGET/boot/vmlinuz-lts"
rm -f "$TARGET/boot/initramfs.gz"
KVER=$(basename "$(find "$TARGET/lib/modules" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)")
[ -n "$KVER" ] || die "$(printf "$L_NO_MODULES" "$TARGET/lib/modules")"
mkdir -p "$TARGET/etc/mkinitfs"
cat > "$TARGET/etc/mkinitfs/mkinitfs.conf" <<'CONF'
features="base ata cdrom ext4 keymap kms mmc scsi usb virtio"
modules="ext4 jbd2 mbcache crc16 xhci-hcd xhci-pci ehci-hcd ehci-pci uhci-hcd usb-storage uas sd_mod scsi_mod nvme nvme-core vfat fat msdos exfat nls_cp437 nls_utf8"
CONF

# --- fstab по UUID ----------------------------------------------------------
EFI_UUID=$(blkid -s UUID -o value "$PART1")
ROOT_UUID=$(blkid -s UUID -o value "$PART2")
[ -n "$EFI_UUID" ] || die "$L_NO_EFI_UUID"
[ -n "$ROOT_UUID" ] || die "$L_NO_ROOT_UUID"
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
printf 'permit nopass keepenv { WAYLAND_DISPLAY XDG_RUNTIME_DIR SWAYSOCK } :wheel\n' > "$TARGET/etc/doas.d/doas.conf"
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
	for s in iwd bluetooth; do
		[ -f "/etc/init.d/$s" ] && rc-update add "$s" default 2>/dev/null || true
	done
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
[ -f "$TARGET/boot/initramfs-lts" ] || die "$L_NO_INITRAMFS"

chroot "$TARGET" /bin/sh -c 'grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=anty --no-nvram --removable'
chroot "$TARGET" /bin/sh -c 'grub-mkconfig -o /boot/grub/grub.cfg'
[ -f "$TARGET/boot/grub/grub.cfg" ] || die "$L_NO_GRUBCFG"

sync
set +x
exec 1>&8 2>&9
exec 8>&- 9>&-
LOG_FDS_SAVED=0
cleanup

if whiptail --backtitle "$BACKTITLE" --title "$L_T_DONE" \
	--yesno "$L_DONE" 10 60; then
	reboot
fi
INSTALL
chmod +x "$ROOTFS/usr/local/bin/anty-install"

# --- постустановочный центр настройки anty-config ---------------------------
# POSIX sh + whiptail, та же монохромная палитра, что и у anty-install.
cat > "$ROOTFS/usr/local/bin/anty-config" <<'ANTYCONFIG'
#!/bin/sh
# anty-config — TUI-центр настройки anty (POSIX shell + whiptail).
# Стиль darkmono: чёрный фон, белые 1px рамки, инверсия black-on-white.
set -u

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

VERSION=0.5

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

command -v whiptail >/dev/null 2>&1 || {
	printf 'anty-config: не найден whiptail (пакет newt)\n' >&2
	exit 1
}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/anty-config.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' 0 1 2 15
umask 077

# --- словарь интерфейса ------------------------------------------------------
set_lang() {
	case "$1" in
	ru)
		L_BACKTITLE="anty 0.5 — настройка"
		L_ERR_TITLE="Ошибка"
		L_DONE_TITLE="Готово"
		L_BACK="Назад"
		L_EXIT="Выход"
		L_NEED_CMD="Не найдена команда: %s"
		L_NO_ROOT="Нужны права root (doas/sudo не найден)."
		L_LANG_PROMPT="Выберите язык интерфейса:"

		L_MAIN_TITLE="anty 0.5 — центр настройки"
		L_MAIN_PROMPT="Выберите раздел:"
		M_NET="Сеть и Wi-Fi"
		M_NET_D="iwd: сканирование и подключение, проводная сеть"
		M_BT="Bluetooth"
		M_BT_D="bluez: включение, поиск и подключение устройств"
		M_DISPLAY="Экран и масштаб"
		M_DISPLAY_D="wlr-randr: разрешение и масштаб в Sway"
		M_AUDIO="Звук (PipeWire)"
		M_AUDIO_D="wpctl: устройство вывода и громкость"
		M_UPDATE="Обновление и информация"
		M_UPDATE_D="apk update && apk upgrade, версия и место"

		T_NET="Сеть и Wi-Fi"
		P_NET="Выберите действие:"
		N_SCAN="Сканировать и подключить Wi-Fi"
		N_STATUS="Состояние Wi-Fi"
		N_OFF="Отключить Wi-Fi"
		N_WIRED="Проводная сеть (DHCP)"
		N_RESTART="Перезапустить сетевые сервисы"
		N_SHOW="Показать адреса и маршруты"
		L_NO_IWD="Не найден iwctl (пакет iwd)."
		L_NO_WIFI="Не найден Wi-Fi адаптер."
		L_SCAN_WAIT="Сканирование Wi-Fi на %s..."
		L_SSID="Имя сети (SSID):"
		L_PASS="Пароль (пусто — открытая сеть):"
		L_CONN_OK="Подключение к %s выполнено."
		L_DISCONN_OK="Wi-Fi отключён."
		L_NO_ETH="Не найден проводной интерфейс."
		L_IFACE_PROMPT="Выберите проводной интерфейс:"
		L_IFACE_OK="Интерфейс %s настроен на DHCP."
		L_IFACE_EXISTS="Интерфейс %s уже настроен."
		L_RESTART_OK="Сетевые сервисы перезапущены."

		T_BT="Bluetooth"
		P_BT="Выберите действие:"
		B_STATUS="Состояние и устройства"
		B_ON="Включить Bluetooth"
		B_OFF="Выключить Bluetooth"
		B_SCAN="Сканировать и подключить"
		B_ENABLE="Включить автозапуск"
		L_NO_BT="Bluetooth не установлен (bluez / bluez-openrc)."
		L_BT_SCAN_WAIT="Сканирование Bluetooth (около 8 секунд)..."
		L_BT_MAC="MAC-адрес устройства (например, AA:BB:CC:DD:EE:FF):"
		L_BT_OK="Устройство %s подключено."
		L_BT_ON="Bluetooth включён."
		L_BT_OFF="Bluetooth выключен."
		L_BT_ENABLE="Автозапуск Bluetooth включён."

		T_DISP="Экран и масштаб"
		P_DISP="Выберите действие:"
		D_SHOW="Показать выходы и режимы"
		D_MODE="Установить разрешение"
		D_SCALE="Установить масштаб"
		L_NO_WLRRANDR="Не найден wlr-randr."
		L_NO_WAYLAND="Нужна сессия Sway/Wayland (WAYLAND_DISPLAY не задан)."
		L_NO_MODES="Не найдено доступных режимов."
		L_NO_OUTPUTS="Не найдено выходов."
		L_MODE="Выберите режим:"
		L_OUTPUT="Выберите выход:"
		L_SCALE_PROMPT="Выберите масштаб:"
		L_DISP_OK="Выход %s обновлён."
		L_DISP_FAIL="Не удалось применить настройки (см. вывод)."

		T_AUDIO="Звук (PipeWire)"
		P_AUDIO="Выберите действие:"
		A_STATUS="Показать устройства"
		A_SINK="Устройство вывода по умолчанию"
		A_VOL="Громкость"
		A_MUTE="Выключить/включить звук"
		L_NO_WPCTL="Не найден wpctl (wireplumber)."
		L_NO_SINK="Не найдено устройств вывода."
		L_VOL_PROMPT="Громкость в процентах (0-100), сейчас %s:"
		L_VOL_BAD="Нужно число от 0 до 100."
		L_VOL_OK="Громкость: %s%%."
		L_SINK_OK="Устройство вывода по умолчанию: %s."

		T_SYS="Система"
		P_SYS="Выберите действие:"
		S_INFO="Информация о системе"
		S_UPDATE="apk update && apk upgrade"
		L_UPDATE_CONFIRM="Обновить систему через apk?\n\nПотребуется сеть и права root."
		L_APK_RUN="Обновление пакетов, подождите..."
		L_APK_DONE="Система обновлена."
		L_APK_FAIL="apk завершился с кодом %s."
		L_NO_APK="Не найден apk."
		;;
	*)
		L_BACKTITLE="anty 0.5 — configuration"
		L_ERR_TITLE="Error"
		L_DONE_TITLE="Done"
		L_BACK="Back"
		L_EXIT="Exit"
		L_NEED_CMD="Command not found: %s"
		L_NO_ROOT="Root privileges required (doas/sudo not found)."
		L_LANG_PROMPT="Choose interface language:"

		L_MAIN_TITLE="anty 0.5 — configuration center"
		L_MAIN_PROMPT="Choose a section:"
		M_NET="Network & Wi-Fi"
		M_NET_D="iwd: scan and connect, wired networking"
		M_BT="Bluetooth"
		M_BT_D="bluez: power, scan and connect devices"
		M_DISPLAY="Display & Scaling"
		M_DISPLAY_D="wlr-randr: resolution and scale in Sway"
		M_AUDIO="Audio (PipeWire)"
		M_AUDIO_D="wpctl: output device and volume"
		M_UPDATE="System Update & Info"
		M_UPDATE_D="apk update && apk upgrade, version and free space"

		T_NET="Network & Wi-Fi"
		P_NET="Choose an action:"
		N_SCAN="Scan and connect Wi-Fi"
		N_STATUS="Wi-Fi status"
		N_OFF="Disconnect Wi-Fi"
		N_WIRED="Wired network (DHCP)"
		N_RESTART="Restart network services"
		N_SHOW="Show addresses and routes"
		L_NO_IWD="iwctl not found (package iwd)."
		L_NO_WIFI="No Wi-Fi adapter found."
		L_SCAN_WAIT="Scanning Wi-Fi on %s..."
		L_SSID="Network name (SSID):"
		L_PASS="Passphrase (empty for an open network):"
		L_CONN_OK="Connected to %s."
		L_DISCONN_OK="Wi-Fi disconnected."
		L_NO_ETH="No wired interface found."
		L_IFACE_PROMPT="Choose a wired interface:"
		L_IFACE_OK="Interface %s is configured for DHCP."
		L_IFACE_EXISTS="Interface %s is already configured."
		L_RESTART_OK="Network services restarted."

		T_BT="Bluetooth"
		P_BT="Choose an action:"
		B_STATUS="Status and devices"
		B_ON="Power on Bluetooth"
		B_OFF="Power off Bluetooth"
		B_SCAN="Scan and connect"
		B_ENABLE="Enable at boot"
		L_NO_BT="Bluetooth is not installed (bluez / bluez-openrc)."
		L_BT_SCAN_WAIT="Scanning Bluetooth (about 8 seconds)..."
		L_BT_MAC="Device MAC address (e.g. AA:BB:CC:DD:EE:FF):"
		L_BT_OK="Device %s connected."
		L_BT_ON="Bluetooth powered on."
		L_BT_OFF="Bluetooth powered off."
		L_BT_ENABLE="Bluetooth enabled at boot."

		T_DISP="Display & Scaling"
		P_DISP="Choose an action:"
		D_SHOW="Show outputs and modes"
		D_MODE="Set resolution"
		D_SCALE="Set scale"
		L_NO_WLRRANDR="wlr-randr not found."
		L_NO_WAYLAND="A Sway/Wayland session is required (WAYLAND_DISPLAY is not set)."
		L_NO_MODES="No modes available."
		L_NO_OUTPUTS="No outputs found."
		L_MODE="Choose a mode:"
		L_OUTPUT="Choose an output:"
		L_SCALE_PROMPT="Choose a scale:"
		L_DISP_OK="Output %s updated."
		L_DISP_FAIL="Failed to apply settings (see the output)."

		T_AUDIO="Audio (PipeWire)"
		P_AUDIO="Choose an action:"
		A_STATUS="Show devices"
		A_SINK="Default output device"
		A_VOL="Volume"
		A_MUTE="Toggle mute"
		L_NO_WPCTL="wpctl not found (wireplumber)."
		L_NO_SINK="No output devices found."
		L_VOL_PROMPT="Volume in percent (0-100), currently %s:"
		L_VOL_BAD="Enter a number between 0 and 100."
		L_VOL_OK="Volume: %s%%."
		L_SINK_OK="Default output device: %s."

		T_SYS="System"
		P_SYS="Choose an action:"
		S_INFO="System information"
		S_UPDATE="apk update && apk upgrade"
		L_UPDATE_CONFIRM="Update the system with apk?\n\nNetwork access and root are required."
		L_APK_RUN="Updating packages, please wait..."
		L_APK_DONE="System updated."
		L_APK_FAIL="apk exited with code %s."
		L_NO_APK="apk not found."
		;;
	esac
}

# --- общие помощники ---------------------------------------------------------
msgbox() { whiptail --backtitle "$BACKTITLE" --title "$1" --msgbox "$2" 20 76; }
errbox() { whiptail --backtitle "$BACKTITLE" --title "$L_ERR_TITLE" --msgbox "$1" 20 76 || true; }
yesno() { whiptail --backtitle "$BACKTITLE" --title "$1" --yesno "$2" 12 72; }
textbox() { whiptail --backtitle "$BACKTITLE" --title "$1" --scrolltext --textbox "$2" 24 82 || true; }
infobox() { whiptail --backtitle "$BACKTITLE" --title "$1" --infobox "$2" 8 70; }

as_root() {
	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	elif command -v doas >/dev/null 2>&1; then
		doas "$@"
	elif command -v sudo >/dev/null 2>&1; then
		sudo "$@"
	else
		return 127
	fi
}

wifi_dev() {
	for d in /sys/class/net/*; do
		[ -e "$d/wireless" ] || continue
		printf '%s\n' "${d##*/}"
		return 0
	done
	return 1
}

# --- сеть и Wi-Fi ------------------------------------------------------------
net_scan() {
	if ! command -v iwctl >/dev/null 2>&1; then
		errbox "$L_NO_IWD"
		return 0
	fi
	dev=$(wifi_dev) || { errbox "$L_NO_WIFI"; return 0; }
	as_root rc-service iwd start >/dev/null 2>&1 || true
	as_root rc-update add iwd default >/dev/null 2>&1 || true
	infobox "$T_NET" "$(printf "$L_SCAN_WAIT" "$dev")"
	as_root iwctl station "$dev" scan >/dev/null 2>&1 || true
	sleep 2
	iwctl station "$dev" get-networks >"$WORK/wifi.txt" 2>&1 || true
	textbox "$T_NET" "$WORK/wifi.txt"
	ssid=$(whiptail --backtitle "$BACKTITLE" --title "$T_NET" \
		--inputbox "$L_SSID" 10 64 3>&1 1>&2 2>&3) || return 0
	[ -n "$ssid" ] || return 0
	pass=$(whiptail --backtitle "$BACKTITLE" --title "$T_NET" \
		--passwordbox "$L_PASS" 10 64 3>&1 1>&2 2>&3) || return 0
	rc=0
	if [ -n "$pass" ]; then
		as_root iwctl --passphrase "$pass" station "$dev" connect "$ssid" \
			>"$WORK/wifi-conn.txt" 2>&1 || rc=$?
	else
		as_root iwctl station "$dev" connect "$ssid" \
			>"$WORK/wifi-conn.txt" 2>&1 || rc=$?
	fi
	if [ "$rc" -eq 0 ]; then
		msgbox "$L_DONE_TITLE" "$(printf "$L_CONN_OK" "$ssid")"
	else
		textbox "$L_ERR_TITLE" "$WORK/wifi-conn.txt"
	fi
}

net_status() {
	dev=$(wifi_dev) || { errbox "$L_NO_WIFI"; return 0; }
	{
		printf '== iwd ==\n'
		iwctl station "$dev" show 2>&1 || true
		printf '\n== addresses ==\n'
		ip addr 2>&1 || true
		printf '\n== routes ==\n'
		ip route 2>&1 || true
	} >"$WORK/net.txt"
	textbox "$T_NET" "$WORK/net.txt"
}

net_off() {
	dev=$(wifi_dev) || { errbox "$L_NO_WIFI"; return 0; }
	as_root iwctl station "$dev" disconnect >/dev/null 2>&1 || true
	msgbox "$L_DONE_TITLE" "$L_DISCONN_OK"
}

net_wired() {
	set --
	for d in /sys/class/net/*; do
		[ -e "$d/device" ] || continue
		[ -e "$d/wireless" ] && continue
		name=${d##*/}
		set -- "$@" "$name" "$name"
	done
	[ "$#" -gt 0 ] || { errbox "$L_NO_ETH"; return 0; }
	iface=$(whiptail --backtitle "$BACKTITLE" --title "$T_NET" \
		--menu "$L_IFACE_PROMPT" 16 64 6 "$@" 3>&1 1>&2 2>&3) || return 0
	if grep -q "^auto $iface\$" /etc/network/interfaces 2>/dev/null; then
		msgbox "$L_DONE_TITLE" "$(printf "$L_IFACE_EXISTS" "$iface")"
		return 0
	fi
	printf '\nauto %s\niface %s inet dhcp\n' "$iface" "$iface" |
		as_root tee -a /etc/network/interfaces >/dev/null
	as_root rc-update add networking default >/dev/null 2>&1 || true
	as_root rc-service networking restart >/dev/null 2>&1 || true
	msgbox "$L_DONE_TITLE" "$(printf "$L_IFACE_OK" "$iface")"
}

net_restart() {
	{
		as_root rc-service networking restart
		as_root rc-service iwd restart
	} >"$WORK/net-restart.txt" 2>&1 || true
	textbox "$T_NET" "$WORK/net-restart.txt"
}

net_menu() {
	while :; do
		CH=$(whiptail --backtitle "$BACKTITLE" --title "$T_NET" --menu "$P_NET" \
			20 78 8 \
			scan "$N_SCAN" \
			status "$N_STATUS" \
			off "$N_OFF" \
			wired "$N_WIRED" \
			restart "$N_RESTART" \
			show "$N_SHOW" \
			back "$L_BACK" 3>&1 1>&2 2>&3) || return 0
		case "$CH" in
		scan) net_scan ;;
		status) net_status ;;
		off) net_off ;;
		wired) net_wired ;;
		restart) net_restart ;;
		show)
			{
				ip addr 2>&1 || true
				printf '\n'
				ip route 2>&1 || true
			} >"$WORK/net-show.txt"
			textbox "$T_NET" "$WORK/net-show.txt"
			;;
		back|"") return 0 ;;
		esac
	done
}

# --- Bluetooth ---------------------------------------------------------------
bt_ready() {
	[ -f /etc/init.d/bluetooth ] && command -v bluetoothctl >/dev/null 2>&1
}

bt_start() {
	bt_ready || { errbox "$L_NO_BT"; return 1; }
	as_root rc-service bluetooth start >/dev/null 2>&1 || true
	as_root rc-update add bluetooth default >/dev/null 2>&1 || true
	as_root bluetoothctl power on >/dev/null 2>&1 || true
	return 0
}

bt_status() {
	bt_ready || { errbox "$L_NO_BT"; return 0; }
	{
		as_root rc-service bluetooth status 2>&1 || true
		printf '\n'
		as_root bluetoothctl show 2>&1 || true
		printf '\n== devices ==\n'
		as_root bluetoothctl devices 2>&1 || true
	} >"$WORK/bt.txt"
	textbox "$T_BT" "$WORK/bt.txt"
}

bt_power_on() {
	bt_start || return 0
	msgbox "$L_DONE_TITLE" "$L_BT_ON"
}

bt_power_off() {
	bt_ready || { errbox "$L_NO_BT"; return 0; }
	as_root bluetoothctl power off >/dev/null 2>&1 || true
	msgbox "$L_DONE_TITLE" "$L_BT_OFF"
}

bt_enable() {
	bt_ready || { errbox "$L_NO_BT"; return 0; }
	as_root rc-update add bluetooth default >/dev/null 2>&1 || true
	as_root rc-service bluetooth start >/dev/null 2>&1 || true
	msgbox "$L_DONE_TITLE" "$L_BT_ENABLE"
}

bt_scan() {
	bt_start || return 0
	infobox "$T_BT" "$L_BT_SCAN_WAIT"
	as_root bluetoothctl --timeout 8 scan on >"$WORK/bt-scan.txt" 2>&1 || true
	as_root bluetoothctl devices >"$WORK/bt-devices.txt" 2>&1 || true
	textbox "$T_BT" "$WORK/bt-devices.txt"
	mac=$(whiptail --backtitle "$BACKTITLE" --title "$T_BT" \
		--inputbox "$L_BT_MAC" 10 68 3>&1 1>&2 2>&3) || return 0
	[ -n "$mac" ] || return 0
	{
		as_root bluetoothctl pair "$mac"
		as_root bluetoothctl trust "$mac"
		as_root bluetoothctl connect "$mac"
	} >"$WORK/bt-conn.txt" 2>&1
	if grep -qi 'successful\|connected' "$WORK/bt-conn.txt"; then
		msgbox "$L_DONE_TITLE" "$(printf "$L_BT_OK" "$mac")"
	else
		textbox "$L_ERR_TITLE" "$WORK/bt-conn.txt"
	fi
}

bt_menu() {
	while :; do
		CH=$(whiptail --backtitle "$BACKTITLE" --title "$T_BT" --menu "$P_BT" \
			18 74 7 \
			status "$B_STATUS" \
			on "$B_ON" \
			off "$B_OFF" \
			scan "$B_SCAN" \
			enable "$B_ENABLE" \
			back "$L_BACK" 3>&1 1>&2 2>&3) || return 0
		case "$CH" in
		status) bt_status ;;
		on) bt_power_on ;;
		off) bt_power_off ;;
		scan) bt_scan ;;
		enable) bt_enable ;;
		back|"") return 0 ;;
		esac
	done
}

# --- экран и масштаб (wlr-randr) --------------------------------------------
disp_ready() {
	if ! command -v wlr-randr >/dev/null 2>&1; then
		errbox "$L_NO_WLRRANDR"
		return 1
	fi
	if [ -z "${WAYLAND_DISPLAY:-}" ]; then
		errbox "$L_NO_WAYLAND"
		return 1
	fi
	return 0
}

disp_refresh() {
	wlr-randr >"$WORK/randr.txt" 2>&1 || true
}

disp_outputs() {
	disp_ready || return 0
	disp_refresh
	textbox "$T_DISP" "$WORK/randr.txt"
}

disp_choose_output() {
	disp_refresh
	awk '/^[^[:space:]]/ { print $1 }' "$WORK/randr.txt" >"$WORK/outputs.txt"
	set --
	while read -r out; do
		set -- "$@" "$out" "$out"
	done <"$WORK/outputs.txt"
	[ "$#" -gt 0 ] || { errbox "$L_NO_OUTPUTS"; return 1; }
	whiptail --backtitle "$BACKTITLE" --title "$T_DISP" --menu "$L_OUTPUT" \
		16 64 6 "$@" 3>&1 1>&2 2>&3
}

disp_mode() {
	disp_ready || return 0
	disp_refresh
	awk '
		/^[^[:space:]]/ { out=$1 }
		/^[[:space:]]+[0-9]+x[0-9]+ px,/ {
			hz=$3
			sub(/,$/, "", hz)
			print out, $1, hz
		}' "$WORK/randr.txt" >"$WORK/modes.txt"
	set --
	while read -r out mode hz; do
		set -- "$@" "$out|$mode@$hz" "$out  $mode @ $hz Hz"
	done <"$WORK/modes.txt"
	[ "$#" -gt 0 ] || { errbox "$L_NO_MODES"; return 0; }
	choice=$(whiptail --backtitle "$BACKTITLE" --title "$T_DISP" --menu "$L_MODE" \
		22 82 12 "$@" 3>&1 1>&2 2>&3) || return 0
	out=${choice%%|*}
	mode=${choice#*|}
	rc=0
	wlr-randr --output "$out" --mode "$mode" >"$WORK/disp.txt" 2>&1 || rc=$?
	if [ "$rc" -eq 0 ]; then
		msgbox "$L_DONE_TITLE" "$(printf "$L_DISP_OK" "$out")"
	else
		textbox "$L_ERR_TITLE" "$WORK/disp.txt"
	fi
}

disp_scale() {
	disp_ready || return 0
	out=$(disp_choose_output) || return 0
	[ -n "$out" ] || return 0
	scale=$(whiptail --backtitle "$BACKTITLE" --title "$T_DISP" \
		--menu "$L_SCALE_PROMPT" 16 64 5 \
		1 "1.00" 1.25 "1.25" 1.5 "1.50" 1.75 "1.75" 2 "2.00" \
		3>&1 1>&2 2>&3) || return 0
	rc=0
	wlr-randr --output "$out" --scale "$scale" >"$WORK/disp.txt" 2>&1 || rc=$?
	if [ "$rc" -eq 0 ]; then
		msgbox "$L_DONE_TITLE" "$(printf "$L_DISP_OK" "$out")"
	else
		textbox "$L_ERR_TITLE" "$WORK/disp.txt"
	fi
}

disp_menu() {
	while :; do
		CH=$(whiptail --backtitle "$BACKTITLE" --title "$T_DISP" --menu "$P_DISP" \
			18 74 6 \
			show "$D_SHOW" \
			mode "$D_MODE" \
			scale "$D_SCALE" \
			back "$L_BACK" 3>&1 1>&2 2>&3) || return 0
		case "$CH" in
		show) disp_outputs ;;
		mode) disp_mode ;;
		scale) disp_scale ;;
		back|"") return 0 ;;
		esac
	done
}

# --- звук (PipeWire / WirePlumber) ------------------------------------------
audio_status() {
	if ! command -v wpctl >/dev/null 2>&1; then
		errbox "$L_NO_WPCTL"
		return 0
	fi
	wpctl status >"$WORK/audio-status.txt" 2>&1 || true
	textbox "$T_AUDIO" "$WORK/audio-status.txt"
}

audio_sink() {
	if ! command -v wpctl >/dev/null 2>&1; then
		errbox "$L_NO_WPCTL"
		return 0
	fi
	wpctl status >"$WORK/audio-status.txt" 2>&1 || true
	# Убираем префикс до первого цифрового ID: так не зависим от того,
	# как sed в busybox обрабатывает многобайтные символы рамок wpctl.
	sed -n '/Sinks:/,/Sources:/p' "$WORK/audio-status.txt" |
		sed 's/^[^0-9]*//' |
		grep -E '^[0-9]+\.' >"$WORK/sinks.txt"
	set --
	while IFS= read -r line; do
		id=${line%%.*}
		desc=${line#*. }
		set -- "$@" "$id" "$desc"
	done <"$WORK/sinks.txt"
	[ "$#" -gt 0 ] || { errbox "$L_NO_SINK"; return 0; }
	id=$(whiptail --backtitle "$BACKTITLE" --title "$T_AUDIO" \
		--menu "$A_SINK" 20 78 8 "$@" 3>&1 1>&2 2>&3) || return 0
	wpctl set-default "$id" >/dev/null 2>&1 || true
	msgbox "$L_DONE_TITLE" "$(printf "$L_SINK_OK" "$id")"
}

audio_volume() {
	if ! command -v wpctl >/dev/null 2>&1; then
		errbox "$L_NO_WPCTL"
		return 0
	fi
	cur=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null |
		awk '{ v = $2 * 100; printf "%d", v }')
	[ -n "$cur" ] || cur=0
	vol=$(whiptail --backtitle "$BACKTITLE" --title "$T_AUDIO" \
		--inputbox "$(printf "$L_VOL_PROMPT" "$cur")" 10 64 "$cur" \
		3>&1 1>&2 2>&3) || return 0
	case "$vol" in ''|*[!0-9]*) errbox "$L_VOL_BAD"; return 0 ;; esac
	[ "$vol" -le 100 ] || { errbox "$L_VOL_BAD"; return 0; }
	wpctl set-volume @DEFAULT_AUDIO_SINK@ "$vol%" >/dev/null 2>&1 || true
	msgbox "$L_DONE_TITLE" "$(printf "$L_VOL_OK" "$vol")"
}

audio_mute() {
	if ! command -v wpctl >/dev/null 2>&1; then
		errbox "$L_NO_WPCTL"
		return 0
	fi
	wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle >/dev/null 2>&1 || true
	audio_status
}

audio_menu() {
	while :; do
		CH=$(whiptail --backtitle "$BACKTITLE" --title "$T_AUDIO" --menu "$P_AUDIO" \
			18 74 6 \
			status "$A_STATUS" \
			sink "$A_SINK" \
			vol "$A_VOL" \
			mute "$A_MUTE" \
			back "$L_BACK" 3>&1 1>&2 2>&3) || return 0
		case "$CH" in
		status) audio_status ;;
		sink) audio_sink ;;
		vol) audio_volume ;;
		mute) audio_mute ;;
		back|"") return 0 ;;
		esac
	done
}

# --- система: информация и обновление ---------------------------------------
sys_info() {
	{
		printf 'anty %s\n' "$VERSION"
		sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' /etc/os-release 2>/dev/null || true
		printf '\n== kernel ==\n'
		uname -a 2>/dev/null || true
		printf '\n== uptime ==\n'
		uptime 2>/dev/null || true
		printf '\n== memory (MiB) ==\n'
		free -m 2>/dev/null || true
		printf '\n== disk ==\n'
		df -h / 2>/dev/null || true
		printf '\n== packages ==\n'
		apk info 2>/dev/null | wc -l
	} >"$WORK/info.txt"
	textbox "$T_SYS" "$WORK/info.txt"
}

sys_update() {
	if ! command -v apk >/dev/null 2>&1; then
		errbox "$L_NO_APK"
		return 0
	fi
	yesno "$T_SYS" "$L_UPDATE_CONFIRM" || return 0
	infobox "$T_SYS" "$L_APK_RUN"
	rc=0
	{
		as_root apk update
		as_root apk upgrade
	} </dev/null >"$WORK/update.txt" 2>&1 || rc=$?
	if [ "$rc" -eq 0 ]; then
		msgbox "$L_DONE_TITLE" "$L_APK_DONE"
	elif [ "$rc" -eq 127 ]; then
		errbox "$L_NO_ROOT"
	else
		errbox "$(printf "$L_APK_FAIL" "$rc")"
	fi
	tail -n 40 "$WORK/update.txt" >"$WORK/update-tail.txt"
	textbox "$T_SYS" "$WORK/update-tail.txt"
}

sys_menu() {
	while :; do
		CH=$(whiptail --backtitle "$BACKTITLE" --title "$T_SYS" --menu "$P_SYS" \
			16 74 4 \
			info "$S_INFO" \
			update "$S_UPDATE" \
			back "$L_BACK" 3>&1 1>&2 2>&3) || return 0
		case "$CH" in
		info) sys_info ;;
		update) sys_update ;;
		back|"") return 0 ;;
		esac
	done
}

# --- главное меню ------------------------------------------------------------
main_menu() {
	while :; do
		CH=$(whiptail --backtitle "$BACKTITLE" --title "$L_MAIN_TITLE" \
			--menu "$L_MAIN_PROMPT" 22 80 8 \
			network "$M_NET" \
			bluetooth "$M_BT" \
			display "$M_DISPLAY" \
			audio "$M_AUDIO" \
			system "$M_UPDATE" \
			exit "$L_EXIT" 3>&1 1>&2 2>&3) || return 0
		case "$CH" in
		network) net_menu ;;
		bluetooth) bt_menu ;;
		display) disp_menu ;;
		audio) audio_menu ;;
		system) sys_menu ;;
		exit|"") return 0 ;;
		esac
	done
}

# --- старт -------------------------------------------------------------------
LANG_CHOICE=$(whiptail --backtitle "anty $VERSION" --title "anty $VERSION" \
	--menu "Choose language / Выберите язык:" 12 64 2 \
	en "English" ru "Русский" 3>&1 1>&2 2>&3) || exit 0
set_lang "${LANG_CHOICE:-en}"
BACKTITLE=$L_BACKTITLE
main_menu
exit 0
ANTYCONFIG
chmod +x "$ROOTFS/usr/local/bin/anty-config"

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

output "*" bg #000000 solid_color

# Строгий монохром: фон #000000, рамки и текст #FFFFFF.
client.focused          #ffffff #000000 #ffffff #ffffff
client.focused_inactive #666666 #000000 #ffffff #666666
client.unfocused        #333333 #000000 #c0c0c0 #333333
client.urgent           #ffffff #000000 #ffffff #ffffff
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

# Нижняя панель yambar (ультралёгкая, без GTK).
exec_always @BAR_CMD@

# Клавиши.
# --to-code привязывает комбинации к физическим скан-кодам клавиатуры,
# поэтому они работают одинаково в раскладках us и ru.
bindsym --to-code $mod+Return exec $term
bindsym --to-code $mod+d exec fuzzel
bindsym --to-code $mod+e exec $term -e lf
bindsym --to-code $mod+Shift+c exec $term -e anty-config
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
sed -i "s|@BAR_CMD@|$BAR_CMD|g" \
	"$ROOTFS/home/anty/.config/sway/config"
if grep -q '@WALLPAPER@\|@BAR_CMD@' "$ROOTFS/home/anty/.config/sway/config"; then
	die "в конфиге Sway остались незаменённые @WALLPAPER@/@BAR_CMD@"
fi
cp "$ROOTFS/home/anty/.config/sway/config" "$ROOTFS/etc/sway/config"
# Sanity-проверка: конфиг должен быть целым, иначе Sway уйдёт в fallback-режим.
for pat in \
	"exec_always $BAR_CMD" \
	"exec_always swaybg -i /usr/share/backgrounds/anty/" \
	"exec_always sh -c 'sleep 0.5 && pkill -x swaybg 2>/dev/null; swaybg -i /usr/share/backgrounds/anty/" \
	"sleep 1.5 && swaymsg output" \
	"bindsym --to-code \$mod+Return exec \$term" \
	"bindsym --to-code \$mod+d exec fuzzel" \
	"bindsym --to-code \$mod+e exec \$term -e lf" \
	"bindsym --to-code \$mod+Shift+c exec \$term -e anty-config" \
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

# --- конфиг панели yambar (монохром без GTK) --------------------------------
# Единственная палитра: фон #000000, текст и рамки #FFFFFF, скруглений нет.
if [ "$BAR_CMD" = yambar ]; then
	mkdir -p "$ROOTFS/home/anty/.config/yambar"
	cat > "$ROOTFS/home/anty/.config/yambar/config.yml" <<'YAMBAR'
# anty — yambar: ультралёгкая монохромная панель.
# Палитра: 000000 (фон), ffffff (текст/рамки). Без градиентов и акцентов.
bar:
  height: 22
  location: bottom
  layer: bottom
  background: 000000ff
  foreground: ffffffff
  font: JetBrains Mono:pixelsize=11
  spacing: 10
  left-margin: 8
  right-margin: 8
  border:
    top-width: 1
    bottom-width: 1
    color: ffffffff

  left:
    - i3:
        spacing: 4
        persistent:
          - "1"
          - "2"
          - "3"
          - "4"
          - "5"
        content:
          "":
            map:
              default:
                string:
                  margin: 6
                  text: "{name}"
                  on-click: swaymsg --quiet workspace {name}
              conditions:
                state == focused:
                  string:
                    margin: 6
                    text: "{name}"
                    foreground: 000000ff
                    deco:
                      background:
                        color: ffffffff
                    on-click: swaymsg --quiet workspace {name}
                state == urgent:
                  string:
                    margin: 6
                    text: "{name}!"
                    on-click: swaymsg --quiet workspace {name}

  right:
    - script:
        path: /usr/local/bin/anty-bar-layout
        poll-interval: 2000
        content:
          string:
            text: "layout {layout}"
    - pipewire:
        content:
          map:
            default:
              empty: {}
            conditions:
              type == "sink":
                map:
                  default:
                    string:
                      text: "vol {linear_volume}%"
                      on-click:
                        left: pamixer --toggle-mute
                        wheel-up: pamixer --increase 2
                        wheel-down: pamixer --decrease 2
                  conditions:
                    muted:
                      string:
                        text: "vol mute"
                        on-click:
                          left: pamixer --toggle-mute
    - network:
        poll-interval: 2000
        content:
          map:
            default:
              empty: {}
            conditions:
              ssid != "":
                string:
                  text: "wifi {ssid}"
              name == "lo":
                empty: {}
              state == "up":
                string:
                  text: "{name}"
    - script:
        path: /usr/local/bin/anty-bar-battery
        poll-interval: 30000
        content:
          map:
            default:
              string:
                text: "bat {battery}"
            conditions:
              battery == "AC":
                empty: {}
    - clock:
        time-format: "%d.%m.%Y %H:%M"
        content:
          string:
            text: "{time}"
            on-click: foot -e anty-config
YAMBAR
	for pat in \
		"background: 000000ff" \
		"foreground: ffffffff" \
		"top-width: 1" \
		"bottom-width: 1" \
		"anty-bar-layout" \
		"anty-bar-battery" \
		"i3:" \
		"pipewire:" \
		"network:" \
		"clock:" \
		"anty-config"; do
		grep -qF "$pat" "$ROOTFS/home/anty/.config/yambar/config.yml" ||
			die "в конфиге yambar отсутствует: $pat"
	done
	# Настоящая проверка парсером yambar (бинарь уже установлен в rootfs).
	if [ -x "$ROOTFS/usr/bin/yambar" ] && [ "$(id -u)" -eq 0 ]; then
		if YAMBAR_OUT=$(chroot "$ROOTFS" /usr/bin/yambar -C -s \
			-c /home/anty/.config/yambar/config.yml 2>&1); then
			log "yambar -C: конфиг панели валиден"
		elif printf '%s\n' "$YAMBAR_OUT" | grep -qi 'error'; then
			printf '%s\n' "$YAMBAR_OUT" >&2
			die "yambar -C: ошибка в config.yml"
		else
			log "WARN: yambar -C не смог проверить конфиг"
			printf '%s\n' "$YAMBAR_OUT" >&2
		fi
	fi
else
	# Fallback, если в выбранной ветке Alpine вдруг нет yambar.
	# Минимальный Waybar в той же монохромной палитре.
	mkdir -p "$ROOTFS/home/anty/.config/waybar"
	cat > "$ROOTFS/home/anty/.config/waybar/config" <<'WAYBAR'
{
	"layer": "bottom",
	"position": "bottom",
	"height": 24,
	"modules-left": ["sway/workspaces"],
	"modules-right": ["sway/language", "pulseaudio", "network", "battery", "clock"],
	"sway/workspaces": {"format": "{name}"},
	"sway/language": {"format": "{short}"},
	"pulseaudio": {"format": "{volume}%"},
	"network": {"format-wifi": "wifi", "format-ethernet": "eth", "format-disconnected": "offline"},
	"battery": {"format": "{capacity}%"},
	"clock": {"format": "{:%d.%m.%Y %H:%M}"}
}
WAYBAR
	if command -v python3 >/dev/null 2>&1; then
		python3 -m json.tool "$ROOTFS/home/anty/.config/waybar/config" >/dev/null ||
			die "невалидный JSON в fallback-конфиге Waybar"
	elif command -v jq >/dev/null 2>&1; then
		jq -e . "$ROOTFS/home/anty/.config/waybar/config" >/dev/null ||
			die "невалидный JSON в fallback-конфиге Waybar"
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
	background: #000000;
	color: #ffffff;
	border-top: 1px solid #ffffff;
	border-bottom: 1px solid #ffffff;
}
#workspaces button.focused,
#workspaces button.active {
	background: #ffffff;
	color: #000000;
}
CSS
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

# Ждём появления блочных устройств: devtmpfs создаёт узлы сразу после
# загрузки драйверов, а dm-mod поднимает /dev/dm-* (Ventoy, LVM).
i=0
while [ "$i" -lt 50 ]; do
	for probe in /dev/dm-0 /dev/sr0 /dev/sda /dev/vda /dev/nvme0n1 /dev/mmcblk0; do
		[ -b "$probe" ] && break 2
	done
	sleep 0.1
	i=$((i + 1))
done

# Поиск загрузочного носителя: до 15 попыток с паузой 1 с. Перебираются
# все блочные устройства, включая /dev/dm-* и /dev/mapper/* — Ventoy
# отдаёт содержимое ISO через device-mapper, а не через /dev/sr0.
say "поиск anty/filesystem.squashfs (до 15 с)"
found=
SQFILE=
attempt=0
while [ "$attempt" -lt 15 ]; do
	for dev in \
		/dev/dm-* /dev/mapper/* \
		/dev/sr* /dev/sd* \
		/dev/nvme* /dev/vd* /dev/mmcblk*; do
		[ -b "$dev" ] || continue
		mounted=
		# Без -t ядро само перебирает ФС (mount(2) с пустым типом);
		# явные типы — fallback, если автоопределение не сработало.
		if mount -o ro "$dev" /media/cdrom 2>/dev/null; then
			mounted=1
		elif mount -o ro -t iso9660 "$dev" /media/cdrom 2>/dev/null; then
			mounted=1
		elif mount -o ro -t vfat "$dev" /media/cdrom 2>/dev/null; then
			mounted=1
		fi
		[ -n "$mounted" ] || continue
		if [ -f /media/cdrom/anty/filesystem.squashfs ]; then
			SQFILE=/media/cdrom/anty/filesystem.squashfs
		else
			# Запасной вариант имени корневого слоя: *.sqfs.
			for f in /media/cdrom/anty/*.sqfs; do
				[ -f "$f" ] || continue
				SQFILE=$f
				break
			done
		fi
		if [ -n "$SQFILE" ]; then
			found=$dev
			break
		fi
		# Носитель есть, но нужного файла нет (например, раздел Ventoy
		# с самим ISO-файлом) — отмонтируем и пробуем следующий.
		umount /media/cdrom 2>/dev/null || true
	done
	[ -n "$found" ] && break
	attempt=$((attempt + 1))
	[ "$attempt" -lt 15 ] && sleep 1
done
[ -n "$found" ] || fail "не найден anty/filesystem.squashfs на доступных носителях"
say "носитель: $found"

mount -t squashfs -o ro,loop "$SQFILE" /sysroot ||
	fail "не удалось смонтировать squashfs"

# --- модули .squashfs из /anty/modules на носителе ---------------------------
# Любой желающий может положить свой модуль на флешку — он ляжет поверх
# системы без пересборки ISO. Порядок: файлы сортируются (глоб раскрывает
# отсортированно), каждый новый модуль встаёт ПЕРЕД предыдущими в lowerdir,
# т.е. последний по сортировке — верхний слой; корень — последним.
mkdir -p /mnt/modules
LOWER=
for sq in /media/cdrom/anty/modules/*.squashfs; do
	[ -f "$sq" ] || continue
	name=${sq##*/}
	name=${name%.squashfs}
	mkdir -p "/mnt/modules/$name"
	if mount -t squashfs -o ro,loop "$sq" "/mnt/modules/$name" 2>/dev/null; then
		say "модуль: $name"
		if [ -n "$LOWER" ]; then
			LOWER="/mnt/modules/$name:$LOWER"
		else
			LOWER="/mnt/modules/$name"
		fi
	else
		say "ОШИБКА: не удалось смонтировать модуль $name — пропускаем"
	fi
done

# Нижний слой — squashfs (+ модули, если есть), верхний — tmpfs (rw).
mkdir -p /run/anty
mount -t tmpfs -o mode=0755 none /run/anty || fail "не удалось смонтировать tmpfs"
mkdir -p /run/anty/upper /run/anty/work
if [ -n "$LOWER" ]; then
	LOWER="$LOWER:/sysroot"
else
	LOWER=/sysroot
fi
mount -t overlay -o "lowerdir=$LOWER,upperdir=/run/anty/upper,workdir=/run/anty/work" \
	overlay /newroot || fail "не удалось смонтировать overlay"
if [ -n "$LOWER" ] && [ "$LOWER" != /sysroot ]; then
	say "слои: $LOWER"
fi

# Модули переносим в новый корень, чтобы /mnt/modules остался виден в
# Live-системе (anty-install явно копирует содержимое модулей на диск).
# Даже если перенос не удастся, файлы модулей уже входят в overlay.
for m in /mnt/modules/*; do
	[ -d "$m" ] || continue
	mkdir -p "/newroot$m"
	mount -o move "$m" "/newroot$m" 2>/dev/null || true
done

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

log "Упаковка корневой ФС и модулей в squashfs..."
# xz — самый компактный вариант; BCJ-фильтр x86 заметно уменьшает бинарники.
mkdir -p "$ISODIR/anty/modules"
mksquashfs "$ROOTFS" "$ISODIR/anty/filesystem.squashfs" \
	-noappend -comp xz -Xbcj x86 -Xdict-size 100% -b 1M -no-progress
log "Упаковка модуля firmware.squashfs..."
# Кэш apk (var/cache/apk) модулю не нужен: он только раздувает squashfs.
rm -rf "$BUILD_MOD/var/cache/apk"/* 2>/dev/null || true
mksquashfs "$BUILD_MOD" "$ISODIR/anty/modules/firmware.squashfs" \
	-noappend -comp xz -Xbcj x86 -Xdict-size 100% -b 1M -no-progress

# --- GRUB: гибридный ISO (UEFI + Legacy BIOS) -------------------------------
# grub-mkrescue сам находит все платформы в /usr/lib/grub хоста (i386-pc,
# x86_64-efi, i386-efi) и собирает: El Torito для CD/DVD, isohybrid-MBR и
# GPT-ESP для dd-записи на флешку — загрузка работает и под UEFI, и под
# Legacy BIOS (на Ventoy в том числе). Каталоги обеих основных платформ
# обязательны — иначе ISO вышел бы без Legacy BIOS и dd-запись не загрузилась.
log "Сборка гибридного загрузчика GRUB (grub-mkrescue)..."
command -v grub-mkrescue >/dev/null 2>&1 ||
	die "не найдена команда grub-mkrescue (пакет grub на хосте)"
[ -d /usr/lib/grub/i386-pc ] && [ -d /usr/lib/grub/x86_64-efi ] ||
	die "нет модулей GRUB /usr/lib/grub/{i386-pc,x86_64-efi} (пакет grub на хосте)"
# Список общий для всех платформ: grub-mkrescue применяет --install-modules
# к каждой платформе, а efi_gop есть только на EFI, vbe — только на BIOS.
# all_video ставится везде и тянет свои зависимости (vbe для i386-pc,
# efi_gop для x86_64-efi); test нужен для `[` в grub.cfg.
GRUB_MODULES="iso9660 fat part_msdos part_gpt linux normal configfile search search_fs_file search_label test minicmd echo halt reboot all_video"

cat > "$WORK_DIR/grub.cfg" <<'EOF'
set default=0
set timeout=0

menuentry "anty 0.5" {
	# Видеомодули зависят от платформы: UEFI отдаёт GOP, Legacy BIOS — VBE.
	# grub-mkrescue кладёт модули обеих платформ в /boot/grub/<платформа>,
	# поэтому insmod на своей платформе всегда находит файл.
	if [ "${grub_platform}" = "efi" ]; then
		insmod efi_gop
	else
		insmod vbe
		insmod all_video
	fi
	# Метка ISO у grub-mkrescue — ISOIMAGE, поэтому ищем сам файл: он есть
	# и на CD, и на dd-флешке, и на Ventoy (/dev/dm-*, /dev/mapper/ventoy).
	search --no-floppy --file --set=root /anty/filesystem.squashfs
	linux ($root)/boot/vmlinuz-lts console=tty0
	initrd ($root)/boot/initramfs.gz
}
EOF

mkdir -p "$ISODIR/boot/grub"
cp "$WORK_DIR/grub.cfg" "$ISODIR/boot/grub/grub.cfg"

# --- ISO --------------------------------------------------------------------
log "Сборка $OUT_ISO ..."
# Пишем во временный файл и переименовываем: так сборка не падает на старом
# root-owned anty.iso и не оставляет пользователю «старый» образ.
OUT_TMP="${OUT_ISO}.tmp"
rm -f "$OUT_TMP" 2>/dev/null || true
grub-mkrescue -o "$OUT_TMP" \
	--modules="$GRUB_MODULES" --install-modules="$GRUB_MODULES" \
	--themes= --locales= \
	"$ISODIR"
mv -f "$OUT_TMP" "$OUT_ISO"

# Размеры фиксируем сразу после сборки, пока build/iso не очищен (каталог
# стирается при следующем запуске build.sh) — иначе squashfs не показать.
log "Размеры образов:"
log "  anty/filesystem.squashfs:  $(du -h "$ISODIR/anty/filesystem.squashfs" | awk '{print $1}')"
log "  anty/modules/firmware.squashfs: $(du -h "$ISODIR/anty/modules/firmware.squashfs" | awk '{print $1}')"
log "  ${OUT_ISO##*/}: $(du -h "$OUT_ISO" | awk '{print $1}')"

log "Готово: $OUT_ISO ($(du -h "$OUT_ISO" | awk '{ print $1 }'))"
log "Запуск: ./run.sh"
