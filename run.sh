#!/bin/sh
# run.sh — запуск anty.iso в QEMU с UEFI (OVMF), 512 МБ ОЗУ и графическим окном.
# По умолчанию используется ./anty.iso; путь к образу можно передать первым аргументом.
# Остальные аргументы передаются qemu-system-x86_64 как есть.
# QEMU и OVMF_CODE можно переопределить через окружение.
# ANTY_HEADLESS=1 включает старый режим -nographic (только ttyS0).

set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ISO=${1:-$HERE/anty.iso}
if [ "$#" -gt 0 ]; then
	shift
fi

if [ ! -f "$ISO" ]; then
	printf 'run.sh: не найден образ %s\n' "$ISO" >&2
	printf 'run.sh: сначала выполните ./build.sh\n' >&2
	exit 1
fi

QEMU=${QEMU:-qemu-system-x86_64}
if ! command -v "$QEMU" >/dev/null 2>&1; then
	printf 'run.sh: не найден %s (нужен пакет qemu-system-x86)\n' "$QEMU" >&2
	exit 1
fi

if [ -n "${OVMF_CODE:-}" ]; then
	FW=$OVMF_CODE
else
	FW=
	for candidate in \
		/usr/share/edk2/x64/OVMF_CODE.4m.fd \
		/usr/share/edk2-ovmf/x64/OVMF_CODE.fd \
		/usr/share/edk2-ovmf/OVMF_CODE.fd \
		/usr/share/OVMF/OVMF_CODE.fd \
		/usr/share/qemu/OVMF_CODE.fd; do
		if [ -f "$candidate" ]; then
			FW=$candidate
			break
		fi
	done
fi

if [ ! -f "$FW" ]; then
	printf 'run.sh: не найден OVMF_CODE[.4m].fd (установите edk2-ovmf или задайте OVMF_CODE)\n' >&2
	exit 1
fi

# По умолчанию — графическое окно с virtio-vga. Для отладки через последова-
# ную консоль можно явно задать ANTY_HEADLESS=1.
if [ "${ANTY_HEADLESS:-0}" = 1 ]; then
	set -- -nographic "$@"
else
	set -- -vga virtio -usb -device usb-tablet "$@"
	if [ -n "${QEMU_DISPLAY:-}" ]; then
		set -- -display "$QEMU_DISPLAY" "$@"
	fi
fi

printf 'run.sh: %s (UEFI: %s, RAM: 512M, режим: %s)\n' \
	"$ISO" "$FW" "${ANTY_HEADLESS:+headless}${ANTY_HEADLESS:-gui}"
exec "$QEMU" \
	-enable-kvm -enable-kvm -m 512M \
	-drive "if=pflash,format=raw,readonly=on,file=$FW" \
	-cdrom "$ISO" \
	-boot d \
	"$@"
