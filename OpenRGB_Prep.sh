#!/usr/bin/env bash

###############################################################################
#
# OpenRGB Prep
#
# Prepares a Linux system for RGB control tools like OpenRGB by validating
# kernel configuration, installing dependencies, detecting hardware,
# enabling I²C access, and fixing permissions.
#
# Author: Moroni Gomez
# Version: 1.0
#
###############################################################################

set -euo pipefail

VERSION="1.0"

###############################################################################
# CLI arguments
###############################################################################

case "${1:-}" in
    --help|-h)
        echo ""
        echo "OpenRGB Prep v$VERSION"
        echo ""
        echo "Prepares a Linux system for OpenRGB by:"
        echo "  • Checking kernel SMBus access"
        echo "  • Installing required dependencies"
        echo "  • Detecting hardware"
        echo "  • Enabling I2C access"
        echo "  • Fixing permissions"
        echo ""
        echo "Usage:"
        echo "  ./OpenRGB_Prep.sh"
        echo ""
        exit 0
        ;;
    --version|-v)
        echo "OpenRGB Prep v$VERSION"
        exit 0
        ;;
esac

###############################################################################
# Logging helpers
###############################################################################

ok()   { echo "✔ $1"; }
warn() { echo "⚠ $1"; }
fail() { echo "✖ $1"; exit 1; }
info() { echo "➜ $1"; }

###############################################################################
# Phase display helper
###############################################################################

phase() {

    echo ""
    echo "--------------------------------------"
    echo " $1"
    echo "--------------------------------------"
    echo ""
}

###############################################################################
# Prevent running as root
###############################################################################

if [[ "$EUID" -eq 0 ]]; then
    echo ""
    echo "ERROR: Do not run this script with sudo."
    echo ""
    echo "Run it as your normal user instead:"
    echo ""
    echo "  ./OpenRGB_Prep.sh"
    echo ""
    echo "The script will automatically request sudo when required."
    echo ""
    exit 1
fi

###############################################################################
# Confirmation helper
###############################################################################

confirm() {
    read -rp "$1 (y/N): " response
    [[ "$response" =~ ^[Yy]$ ]]
}

###############################################################################
# SMBus kernel parameter
###############################################################################

check_kernel_param() {

    info "Checking SMBus kernel parameter"

    if grep -q "acpi_enforce_resources=lax" /proc/cmdline; then
        ok "Kernel parameter active"
        return
    fi

    warn "Kernel not booted with required SMBus parameter"

    echo ""
    echo "OpenRGB may require the kernel parameter:"
    echo "  acpi_enforce_resources=lax"
    echo ""

    if confirm "Modify GRUB configuration to enable SMBus access?"; then

        info "Creating GRUB backup"
        sudo cp /etc/default/grub /etc/default/grub.backup.$(date +%Y%m%d-%H%M%S)

        info "Updating GRUB kernel parameters"

        if ! grep -q "acpi_enforce_resources=lax" /etc/default/grub; then
            sudo sed -i \
            's/^GRUB_CMDLINE_LINUX="/GRUB_CMDLINE_LINUX="acpi_enforce_resources=lax /' \
            /etc/default/grub
        fi

        info "Rebuilding GRUB configuration"

        if [[ -f /boot/grub2/grub.cfg ]]; then
            sudo grub2-mkconfig -o /boot/grub2/grub.cfg
        elif [[ -f /boot/grub/grub.cfg ]]; then
            sudo grub-mkconfig -o /boot/grub/grub.cfg
        else
            warn "Unable to determine GRUB configuration path"
        fi

        echo ""
        echo "Reboot required. Run the script again after reboot."
    else
        warn "SMBus parameter not enabled."
    fi

    exit 0
}

###############################################################################
# Detect package manager
###############################################################################

detect_pkg_manager() {

    if command -v dnf >/dev/null 2>&1; then
        PKG_INSTALL="sudo dnf install -y"
        ok "Package manager: dnf"

    elif command -v apt >/dev/null 2>&1; then
        PKG_INSTALL="sudo apt install -y"
        ok "Package manager: apt"

    elif command -v pacman >/dev/null 2>&1; then
        PKG_INSTALL="sudo pacman -S --noconfirm"
        ok "Package manager: pacman"

    else
        fail "Unsupported package manager"
    fi
}

###############################################################################
# Dependency checker
###############################################################################

require_tool() {

    if command -v "$1" >/dev/null 2>&1; then
        ok "$1 detected"
        return
    fi

    warn "$1 not found"

    if confirm "Install $2?"; then
        $PKG_INSTALL "$2"
    fi
}

###############################################################################
# Optional OpenRGB detection
###############################################################################

check_openrgb() {

    if command -v openrgb >/dev/null 2>&1; then
        ok "OpenRGB detected"
        return
    fi

    warn "OpenRGB not installed"

    if confirm "Install OpenRGB?"; then
        $PKG_INSTALL openrgb || warn "OpenRGB installation failed"
    fi
}

###############################################################################
# Hardware detection
###############################################################################

detect_cpu() {

    cpu=$(grep -m1 "model name" /proc/cpuinfo | cut -d: -f2 | xargs)

    [[ -n "$cpu" ]] && ok "CPU:$cpu" || warn "CPU detection failed"
}

detect_motherboard() {

    vendor=$(sudo dmidecode -s baseboard-manufacturer 2>/dev/null || echo "Unknown")
    model=$(sudo dmidecode -s baseboard-product-name 2>/dev/null || echo "Unknown")

    ok "Motherboard:$vendor $model"
}

detect_ram() {

    ram=$(sudo dmidecode --type memory 2>/dev/null \
        | awk -F: '/Size:|Manufacturer:/ {print $2}' \
        | xargs)

    [[ -n "$ram" ]] && ok "RAM detected" || warn "RAM detection incomplete"
}

detect_gpu() {

    gpu=$(lspci | grep -Ei 'vga|3d|display' | head -n1)

    [[ -n "$gpu" ]] && ok "GPU:$gpu" || warn "GPU detection failed"
}

detect_smbus() {

    smbus=$(lspci | grep -i smbus || true)

    if [[ -n "$smbus" ]]; then
        ok "SMBus controller:$smbus"
    else
        warn "SMBus controller not detected"
    fi
}

detect_hardware() {

    info "Detecting hardware"

    detect_cpu
    detect_motherboard
    detect_ram
    detect_gpu
    detect_smbus
}

###############################################################################
# Enable I2C subsystem
###############################################################################

enable_i2c() {

    info "Checking I²C subsystem"

    if ! lsmod | grep -q i2c_dev; then
        sudo modprobe i2c-dev
        ok "Loaded i2c-dev module"
    else
        ok "i2c-dev already loaded"
    fi

    if lspci | grep -qi intel; then
        sudo modprobe i2c-i801 2>/dev/null || true
    elif lspci | grep -qi amd; then
        sudo modprobe i2c-piix4 2>/dev/null || true
    fi

    info "Available I²C buses:"
    i2cdetect -l || true
}

###############################################################################
# Fix I2C permissions
###############################################################################

check_i2c_permissions() {

    info "Checking I2C permissions"

    if ! getent group i2c >/dev/null; then
        sudo groupadd i2c
    fi

    if groups "$USER" | grep -q i2c; then
        ok "User already in i2c group"
    else
        sudo usermod -aG i2c "$USER"
        warn "Log out and back in for group changes"
    fi
}

###############################################################################
# Script start
###############################################################################

echo ""
echo "======================================"
echo "        OpenRGB Prep v$VERSION"
echo "======================================"
echo ""

phase "PHASE 1 — Kernel Environment"
check_kernel_param

phase "PHASE 2 — Package Manager"
detect_pkg_manager

phase "PHASE 3 — Dependencies"
require_tool lspci pciutils
require_tool i2cdetect i2c-tools
require_tool dmidecode dmidecode

phase "PHASE 4 — OpenRGB"
check_openrgb

phase "PHASE 5 — Hardware Detection"
detect_hardware

phase "PHASE 6 — I²C Subsystem"
enable_i2c

phase "PHASE 7 — Permissions"
check_i2c_permissions

echo ""
echo "======================================"
echo "OpenRGB Prep completed successfully"
echo "======================================"
echo ""

echo "Your system is now prepared for OpenRGB."
echo ""
echo "Run:"
echo ""
echo "  openrgb"
echo ""
