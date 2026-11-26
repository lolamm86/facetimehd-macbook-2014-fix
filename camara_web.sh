#!/usr/bin/env bash
# Instala firmware + calibración + driver facetimehd (bcwc_pcie) para la cámara
# FaceTime HD de MacBooks antiguos en Debian.
# El driver se instala con DKMS, así que se recompila solo al actualizar el kernel.
#
# Uso:  ./camara_web_debian.sh        (como usuario normal; usa sudo cuando hace falta)
# Variables opcionales:
#   BOOTCAMP_SHA256=<hash>   aborta si el ZIP de Boot Camp no coincide
#   FORCE=1                  reinstala firmware y calibración aunque ya existan

set -Eeuo pipefail

BOOTCAMP_URL="https://download.info.apple.com/Mac_OS_X/031-30890-20150812-ea191174-4130-11e5-a125-930911ba098f/bootcamp5.1.5769.zip"
FW_REPO="https://github.com/patjak/facetimehd-firmware.git"
DRIVER_REPO="https://github.com/patjak/bcwc_pcie.git"
FW_DIR="/usr/lib/firmware/facetimehd"
KVER="$(uname -r)"

# Offsets y tamaños dentro de AppleCamera.sys (válidos solo para bootcamp5.1.5769)
DATS=(9112_01XX.dat 1771_01XX.dat 1871_01XX.dat 1874_01XX.dat)
declare -A OFFSET=([9112_01XX.dat]=1663920 [1771_01XX.dat]=1644880 [1871_01XX.dat]=1606800 [1874_01XX.dat]=1625840)
declare -A SIZE=([9112_01XX.dat]=33060 [1771_01XX.dat]=19040 [1871_01XX.dat]=19040 [1874_01XX.dat]=19040)

info() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[aviso]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

WORK=""
limpiar() { [[ -n $WORK && -d $WORK ]] && rm -rf -- "$WORK"; return 0; }
trap limpiar EXIT
trap 'die "Falló un comando en la línea $LINENO."' ERR

# --- 0. Comprobaciones previas ------------------------------------------------
[[ -f /etc/debian_version ]] || die "Este script es solo para Debian."
[[ $EUID -ne 0 ]] || die "Ejecútalo como usuario normal (usa sudo internamente)."
command -v sudo >/dev/null || die "Necesitas sudo instalado."
sudo -v

mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}"
WORK="$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/facetimehd-XXXXXX")"

# --- 1. Dependencias ------------------------------------------------------------
info "Instalando dependencias..."
sudo apt-get update

# 'unrar' está en el componente non-free de Debian
apt-cache show unrar >/dev/null 2>&1 \
    || die "El paquete 'unrar' no está disponible. Activa 'non-free' en /etc/apt/sources.list (o /etc/apt/sources.list.d/) y ejecuta 'sudo apt update'."

ARCH="$(dpkg --print-architecture)"
# linux-headers-<arch> es el metapaquete que mantiene las cabeceras al día,
# necesario para que DKMS recompile el driver tras cada actualización de kernel.
sudo apt-get install -y build-essential git curl unzip unrar xz-utils cpio dkms pciutils \
    "linux-headers-$KVER" "linux-headers-$ARCH"

[[ -d /lib/modules/$KVER/build ]] \
    || die "Faltan las cabeceras para el kernel en ejecución ($KVER). Si acabas de actualizar el kernel, reinicia y vuelve a ejecutar."

pci="$(lspci -nn 2>/dev/null || true)"
grep -qi '14e4:1570' <<<"$pci" \
    || warn "No detecto la cámara Broadcom 720p (14e4:1570). Continúo, pero puede que este equipo no la tenga."

if command -v mokutil >/dev/null; then
    sb="$(mokutil --sb-state 2>/dev/null || true)"
    grep -qi 'enabled' <<<"$sb" \
        && warn "Secure Boot está activo: el módulo sin firmar no se cargará salvo que lo firmes (MOK)."
fi

# --- 2. Firmware ----------------------------------------------------------------
if [[ -f $FW_DIR/firmware.bin && -z ${FORCE:-} ]]; then
    info "Firmware ya instalado (usa FORCE=1 para reinstalar)."
else
    info "Compilando e instalando el firmware..."
    git clone --depth 1 "$FW_REPO" "$WORK/fw"
    make -C "$WORK/fw"
    sudo make -C "$WORK/fw" install
fi

# --- 3. Calibración (.dat) desde Boot Camp -------------------------------------------
faltan=0
for f in "${DATS[@]}"; do [[ -f $FW_DIR/$f ]] || faltan=1; done

if (( faltan == 0 )) && [[ -z ${FORCE:-} ]]; then
    info "Archivos de calibración ya instalados (usa FORCE=1 para reinstalar)."
else
    info "Descargando Boot Camp desde Apple (archivo grande)..."
    ZIP="$WORK/bootcamp.zip"
    curl -fL --retry 3 --progress-bar -o "$ZIP" "$BOOTCAMP_URL"

    hash="$(sha256sum "$ZIP" | cut -d' ' -f1)"
    info "SHA256 del ZIP: $hash"
    if [[ -n ${BOOTCAMP_SHA256:-} && $hash != "${BOOTCAMP_SHA256,,}" ]]; then
        die "El SHA256 no coincide con BOOTCAMP_SHA256. Abortando."
    fi

    info "Extrayendo archivos de calibración..."
    mkdir -p "$WORK/cam"
    unzip -q -j "$ZIP" 'BootCamp/Drivers/Apple/AppleCamera64.exe' -d "$WORK/cam"
    ( cd "$WORK/cam" && unrar x -y -idq AppleCamera64.exe )
    [[ -f $WORK/cam/AppleCamera.sys ]] || die "No se extrajo AppleCamera.sys del .exe."
    rm -f "$ZIP"

    for f in "${DATS[@]}"; do
        dd if="$WORK/cam/AppleCamera.sys" of="$WORK/cam/$f" \
           iflag=skip_bytes,count_bytes skip="${OFFSET[$f]}" count="${SIZE[$f]}" status=none
        [[ $(stat -c %s "$WORK/cam/$f") -eq ${SIZE[$f]} ]] \
            || die "$f tiene un tamaño inesperado: ¿cambió el ZIP de Boot Camp?"
        sudo install -Dm644 "$WORK/cam/$f" "$FW_DIR/$f"
    done
    echo "Calibración instalada en $FW_DIR."
fi

# --- 4. Driver con DKMS -------------------------------------------------------------
info "Instalando el driver vía DKMS..."
git clone --depth 1 "$DRIVER_REPO" "$WORK/drv"
VER="git.$(git -C "$WORK/drv" rev-parse --short HEAD)"
SRC="/usr/src/facetimehd-$VER"

# Quitar versiones DKMS anteriores para no acumular
while read -r v; do
    [[ -n $v ]] || continue
    sudo dkms remove "facetimehd/$v" --all || true
    sudo rm -rf "/usr/src/facetimehd-$v"
done < <(dkms status facetimehd 2>/dev/null | awk -F'[/,]' '{print $2}' | sort -u)

sudo mkdir -p "$SRC"
git -C "$WORK/drv" archive HEAD | sudo tar -x -C "$SRC"
sudo tee "$SRC/dkms.conf" >/dev/null <<EOF
PACKAGE_NAME="facetimehd"
PACKAGE_VERSION="$VER"
BUILT_MODULE_NAME[0]="facetimehd"
DEST_MODULE_LOCATION[0]="/updates/dkms"
AUTOINSTALL="yes"
EOF

sudo dkms add "facetimehd/$VER"
sudo dkms install "facetimehd/$VER"

# --- 5. Carga y persistencia ---------------------------------------------------------
info "Configurando carga del módulo..."
echo "blacklist bdc_pci" | sudo tee /etc/modprobe.d/facetimehd.conf >/dev/null
echo "facetimehd"        | sudo tee /etc/modules-load.d/facetimehd.conf >/dev/null

sudo modprobe -r bdc_pci 2>/dev/null || true
sudo modprobe facetimehd || warn "No se pudo cargar el módulo. Revisa: sudo dmesg | tail -30"

# --- 6. Verificación -----------------------------------------------------------------
info "Comprobando la cámara..."
DEV=""
for _ in {1..10}; do
    for d in /sys/class/video4linux/video*; do
        [[ -e $d ]] || continue
        if grep -qi facetime "$d/name" 2>/dev/null \
           || [[ "$(readlink -f "$d/device/driver" 2>/dev/null)" == *facetimehd ]]; then
            DEV="/dev/${d##*/}"
            break 2
        fi
    done
    sleep 1
done

if [[ -n $DEV ]]; then
    echo "✅ Cámara detectada en $DEV."
    if command -v mpv >/dev/null; then
        read -rp "¿Probarla con mpv? [s/N] " r || r=""
        [[ $r =~ ^[sS]$ ]] && mpv "av://v4l2:$DEV" --profile=low-latency --untimed || true
    else
        echo "Para probarla: mpv av://v4l2:$DEV --profile=low-latency --untimed  (sudo apt install mpv)"
    fi
else
    warn "La cámara no apareció todavía. Reinicia y revisa: lsmod | grep facetimehd ; sudo dmesg | grep -i facetime"
fi

info "Listo. Se recomienda reiniciar para comprobar que carga sola al arrancar."
