#!/bin/sh
# shellcheck shell=dash

REPO="https://api.github.com/repos/faustyu1/podkop/releases/latest"
ENGINE_REPO="https://api.github.com/repos/podkop-net/podkop-engine/releases/latest"
SING_BOX_REQUIRED_VERSION="1.14.0"
DOWNLOAD_DIR="/tmp/podkop"
COUNT=3

# Cached flag to switch between ipk or apk package managers
PKG_IS_APK=0
command -v apk >/dev/null 2>&1 && PKG_IS_APK=1

rm -rf "$DOWNLOAD_DIR"
mkdir -p "$DOWNLOAD_DIR"

msg() {
    printf "\033[32;1m%s\033[0m\n" "$1"
}

pkg_is_installed () {
    local pkg_name="$1"

    if [ "$PKG_IS_APK" -eq 1 ]; then
        # grep -q should work without change based on example from documentation
        # apk list --installed --providers dnsmasq
        # <dnsmasq> dnsmasq-full-2.90-r3 x86_64 {feeds/base/package/network/services/dnsmasq} (GPL-2.0) [installed]
        apk list --installed | grep -q "$pkg_name"
    else
        opkg list-installed | grep -q "$pkg_name"
    fi
}

pkg_remove() {
    local pkg_name="$1"

    if [ "$PKG_IS_APK" -eq 1 ]; then
        # TODO: check --force-depends flag
        # Nothing here: https://openwrt.org/docs/guide-user/additional-software/opkg-to-apk-cheatsheet
        apk del "$pkg_name"
    else
        opkg remove --force-depends "$pkg_name"
    fi
}

pkg_list_update() {
    if [ "$PKG_IS_APK" -eq 1 ]; then
        apk update --allow-untrusted
    else
        opkg update
    fi
}

pkg_install() {
    local pkg_file="$1"

    if [ "$PKG_IS_APK" -eq 1 ]; then
        # Can't install without flag based on info from documentation
        # If you're installing a non-standard (self-built) package, use the --allow-untrusted option:
        apk add --allow-untrusted "$pkg_file"
    else
        opkg install "$pkg_file"
    fi
}

get_pkg_arch() {
    local arch=""
    if [ -r /etc/openwrt_release ]; then
        arch=$(sed -n "s/^DISTRIB_ARCH=['\"]*\([^'\"]*\)['\"]*$/\1/p" /etc/openwrt_release | head -n 1)
    fi
    if [ -z "$arch" ]; then
        if [ "$PKG_IS_APK" -eq 1 ]; then
            arch=$(apk --print-arch)
        else
            arch=$(opkg print-architecture | awk '/^arch / && $2 != "all" && $2 != "noarch" {arch=$2} END {print arch}')
        fi
    fi
    printf '%s\n' "$arch"
}

update_config() {
    printf "\033[48;5;196m\033[1m╔══════════════════════════════════════════════════════════════════════╗\033[0m\n"
    printf "\033[48;5;196m\033[1m║ ! Обнаружена старая версия podkop.                                   ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Если продолжите обновление, вам потребуется настроить Podkop заново. ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Старая конфигурация будет сохранена в /etc/config/podkop-070         ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Подробности: https://github.com/faustyu1/podkop                      ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Точно хотите продолжить?                                             ║\033[0m\n"
    printf "\033[48;5;196m\033[1m╚══════════════════════════════════════════════════════════════════════╝\033[0m\n"

    echo ""

    printf "\033[48;5;196m\033[1m╔══════════════════════════════════════════════════════════════════════╗\033[0m\n"
    printf "\033[48;5;196m\033[1m║ ! Detected old podkop version.                                       ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ If you continue the update, you will need to RECONFIGURE podkop.     ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Your old configuration will be saved to /etc/config/podkop-070       ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Details: https://github.com/faustyu1/podkop                          ║\033[0m\n"
    printf "\033[48;5;196m\033[1m║ Are you sure you want to continue?                                   ║\033[0m\n"
    printf "\033[48;5;196m\033[1m╚══════════════════════════════════════════════════════════════════════╝\033[0m\n"

    msg "Continue? (yes/no)"

    while true; do
            read -r -p '' CONFIG_UPDATE
            case $CONFIG_UPDATE in

            yes|y|Y)
                mv /etc/config/podkop /etc/config/podkop-070
                wget -O /etc/config/podkop https://raw.githubusercontent.com/faustyu1/podkop/refs/heads/main/podkop/files/etc/config/podkop
                msg "Podkop config has been reset to default. Your old config saved in /etc/config/podkop-070"
                break
                ;;
            *)
                msg "Exit"
                exit 1
                ;;
        esac
    done
}

main() {
    check_system

    /usr/sbin/ntpd -q -p 194.190.168.1 -p 216.239.35.0 -p 216.239.35.4 -p 162.159.200.1 -p 162.159.200.123

    pkg_list_update || msg "Warning: some package feeds failed to update, continuing..."

    sing_box

    if [ -f "/etc/init.d/podkop" ]; then
        msg "Podkop is already installed. Upgrading..."
    else
        msg "Installing podkop..."
    fi

    if command -v curl >/dev/null 2>&1; then
        check_response=$(curl -s "$REPO")

        if echo "$check_response" | grep -q 'API rate limit '; then
            msg "You've reached the GitHub rate limit. Repeat in five minutes."
            exit 1
        fi
    fi

    local pkg_ext
    if [ "$PKG_IS_APK" -eq 1 ]; then
        pkg_ext=apk
    else
        pkg_ext=ipk
    fi

    # Download assets through api.github.com, not browser_download_url: the 302 from
    # github.com carries a ~9KB Content-Security-Policy header and uclient-fetch
    # (/usr/bin/wget) stalls until timeout on header lines over its 4KB read buffer
    wget -qO- "$REPO" | tr '{' '\n' \
        | sed -n "s|.*\"url\":\"\([^\"]*/releases/assets/[0-9]*\)\".*\"name\":\"\([^\"]*\.$pkg_ext\)\".*|\1 \2|p" \
        | while read -r url filename; do
        filepath="$DOWNLOAD_DIR/$filename"

        attempt=0
        while [ $attempt -lt $COUNT ]; do
            msg "Download $filename (count $((attempt+1)))..."
            if wget -q --header="Accept: application/octet-stream" -O "$filepath" "$url"; then
                if [ -s "$filepath" ]; then
                    msg "$filename successfully downloaded"
                    break
                fi
            fi
            msg "Download error for $filename. Retrying..."
            rm -f "$filepath"
            attempt=$((attempt+1))
        done

        if [ $attempt -eq $COUNT ]; then
            msg "Failed to download $filename after $COUNT attempts"
        fi
    done

    # Check if any files were downloaded
    if ! ls "$DOWNLOAD_DIR"/*podkop* >/dev/null 2>&1; then
        msg "No packages were downloaded successfully"
        exit 1
    fi

    for pkg in podkop luci-app-podkop; do
        file=""
        for f in "$DOWNLOAD_DIR"/"$pkg"*; do
            if [ -f "$f" ]; then
                file=$(basename "$f")
                break
            fi
        done
        if [ -n "$file" ]; then
            msg "Installing $file..."
            pkg_install "$DOWNLOAD_DIR/$file"
            sleep 3
        fi
    done

    ru=""
    for f in "$DOWNLOAD_DIR"/luci-i18n-podkop-ru*; do
        if [ -f "$f" ]; then
            ru=$(basename "$f")
            break
        fi
    done
    if [ -n "$ru" ]; then
        if pkg_is_installed luci-i18n-podkop-ru; then
                msg "Upgrading Russian translation..."
                pkg_remove luci-i18n-podkop*
                pkg_install "$DOWNLOAD_DIR/$ru"
        else
            msg "Русский язык интерфейса ставим? y/n (Install the Russian interface language?)"
            while true; do
                read -r -p '' RUS
                case $RUS in
                y)
                    pkg_remove luci-i18n-podkop*
                    pkg_install "$DOWNLOAD_DIR/$ru"
                    break
                    ;;
                n)
                    break
                    ;;
                *)
                    echo "Введите y или n"
                    ;;
                esac
            done
        fi
    fi

    find "$DOWNLOAD_DIR" -type f -name '*podkop*' -exec rm {} \;
}

check_system() {
    # Get router model
    MODEL=$(cat /tmp/sysinfo/model)
    msg "Router model: $MODEL"

    # Check OpenWrt version
    openwrt_version=$(cat /etc/openwrt_release | grep DISTRIB_RELEASE | cut -d"'" -f2 | cut -d'.' -f1)
    if [ "$openwrt_version" = "23" ]; then
        msg "OpenWrt 23.05 не поддерживается начиная с podkop 0.5.0"
        msg "Для OpenWrt 23.05 используйте podkop версии 0.4.11 или устанавливайте зависимости и podkop вручную"
        msg "Подробности: https://podkop.net/docs/install/#%d1%83%d1%81%d1%82%d0%b0%d0%bd%d0%be%d0%b2%d0%ba%d0%b0-%d0%bd%d0%b0-2305"
        exit 1
    fi

    # Check available space
    AVAILABLE_SPACE=$(df /overlay | awk 'NR==2 {print $4}')
    REQUIRED_SPACE=15360 # 15MB in KB

    if [ "$AVAILABLE_SPACE" -lt "$REQUIRED_SPACE" ]; then
        msg "Error: Insufficient space in flash"
        msg "Available: $((AVAILABLE_SPACE/1024))MB"
        msg "Required: $((REQUIRED_SPACE/1024))MB"
        exit 1
    fi

    if ! nslookup google.com >/dev/null 2>&1; then
        msg "DNS is not working."
        exit 1
    fi

    # Check version
    if command -v podkop > /dev/null 2>&1; then
        local version
        version=$(/usr/bin/podkop show_version 2> /dev/null)
        if [ -n "$version" ]; then
            version=$(echo "$version" | sed 's/^v//')
            local major
            local minor
            local patch
            major=$(echo "$version" | cut -d. -f1)
            minor=$(echo "$version" | cut -d. -f2)
            patch=$(echo "$version" | cut -d. -f3)

            # Compare version: must be >= 0.7.0
            if [ "$major" -gt 0 ] ||
                [ "$major" -eq 0 ] && [ "$minor" -gt 7 ] ||
                [ "$major" -eq 0 ] && [ "$minor" -eq 7 ] && [ "$patch" -ge 0 ]; then
                msg "Podkop version >= 0.7.0"
                break
            else
                msg "Podkop version < 0.7.0"
                update_config
            fi
        else
            msg "Unknown podkop version"
            update_config
        fi
    fi

    if pkg_is_installed https-dns-proxy; then
        msg "Conflicting package detected: https-dns-proxy. Remove?"

        while true; do
                read -r -p '' DNSPROXY
                case $DNSPROXY in

                yes|y|Y)
                    pkg_remove luci-app-https-dns-proxy
                    pkg_remove https-dns-proxy
                    pkg_remove luci-i18n-https-dns-proxy*
                    break
                    ;;
                *)
                    msg "Exit"
                    exit 1
                    ;;
        esac
    done
    fi
}

sing_box() {
    local pkg_ext pkgarch pe_flavor engine_json engine_tag tag_no_v expected_sb_ver
    local current_full="" current_base="" pe_asset pe_url pe_filename pe_filepath attempt

    if [ "$PKG_IS_APK" -eq 1 ]; then
        pkg_ext="apk"
    else
        pkg_ext="ipk"
    fi

    pkgarch=$(get_pkg_arch)
    pe_flavor="${PODKOP_ENGINE_FLAVOR:-}"
    if [ -z "$pe_flavor" ]; then
        if pkg_is_installed "podkop-engine-full"; then
            pe_flavor="podkop-engine-full"
        else
            pe_flavor="podkop-engine"
        fi
    fi

    if command -v sing-box >/dev/null 2>&1; then
        current_full=$(sing-box version 2>/dev/null | head -n 1 | awk '{print $3}')
        current_base="${current_full#v}"
        current_base="${current_base%%-*}"
    fi

    msg "Checking latest sing-box 1.14+ (podkop-engine) release..."
    engine_json=$(wget -qO- "$ENGINE_REPO" || true)
    engine_tag=$(printf '%s' "$engine_json" | sed -n 's/.*"tag_name":"\([^"]*\)".*/\1/p' | head -n 1)

    if [ -n "$engine_tag" ]; then
        tag_no_v="${engine_tag#v}"
        expected_sb_ver=$(printf '%s' "$tag_no_v" | sed 's/-/-pdk-/')
        if [ -n "$current_full" ] && [ "$current_full" = "$expected_sb_ver" ]; then
            msg "sing-box $current_full (podkop-engine) is already up to date."
            return 0
        fi
    fi

    if [ -n "$engine_json" ] && [ -n "$pkgarch" ]; then
        pe_asset=$(
            printf '%s' "$engine_json" | tr '{' '\n' \
                | sed -n "s|.*\"url\":\"\([^\"]*/releases/assets/[0-9]*\)\".*\"name\":\"\(${pe_flavor}_[^\"_]*_openwrt_${pkgarch}\.${pkg_ext}\)\".*|\1 \2|p" \
                | head -n 1
        )
    fi

    if [ -n "$pe_asset" ]; then
        pe_url="${pe_asset%% *}"
        pe_filename="${pe_asset#* }"
        pe_filepath="$DOWNLOAD_DIR/$pe_filename"

        attempt=0
        while [ "$attempt" -lt "$COUNT" ]; do
            msg "Downloading $pe_filename (attempt $((attempt + 1))/$COUNT)..."
            if wget -q --header="Accept: application/octet-stream" -O "$pe_filepath" "$pe_url" && [ -s "$pe_filepath" ]; then
                msg "$pe_filename successfully downloaded."
                break
            fi
            rm -f "$pe_filepath"
            attempt=$((attempt + 1))
        done

        if [ -s "$pe_filepath" ]; then
            if [ "$PKG_IS_APK" -eq 1 ]; then
                pkg_install "$pe_filepath"
            else
                if [ -x /etc/init.d/podkop ]; then
                    service podkop stop 2>/dev/null || true
                fi
                if pkg_is_installed "^sing-box"; then
                    opkg remove --force-depends sing-box sing-box-tiny 2>/dev/null || true
                fi
                pkg_install "$pe_filepath"
            fi
            rm -f "$pe_filepath"
            return 0
        fi
        msg "Failed to download $pe_filename after $COUNT attempts."
    fi

    if [ -n "$current_base" ] && [ "$(printf '%s\n%s\n' "$current_base" "$SING_BOX_REQUIRED_VERSION" | sort -V | head -n 1)" = "$SING_BOX_REQUIRED_VERSION" ]; then
        msg "Keeping installed sing-box $current_full (>= $SING_BOX_REQUIRED_VERSION)."
        return 0
    fi

    msg "Error: sing-box >= $SING_BOX_REQUIRED_VERSION is required and podkop-engine package could not be installed for architecture '${pkgarch:-unknown}'."
    exit 1
}

main