# Sourced by setup.sh after ROOT and CONFIGS are defined.

GEUL_REPO="jongukc/geul"

function _geul_installed_version {
    local bin=""
    if command -v geul >/dev/null 2>&1; then
        bin="$(command -v geul)"
    elif [ -x "/Applications/Geul.app/Contents/MacOS/geul" ]; then
        bin="/Applications/Geul.app/Contents/MacOS/geul"
    fi
    [ -n "$bin" ] && "$bin" --version 2>/dev/null | awk '{print $2}' || true
}

function _geul_gh_ready {
    command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1
}

function _geul_latest_tag {
    if _geul_gh_ready; then
        gh release view -R "$GEUL_REPO" --json tagName -q .tagName 2>/dev/null || true
        return
    fi
    local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
    if [ -n "$token" ]; then
        curl -fsSL -H "Authorization: Bearer $token" \
            -H "Accept: application/vnd.github+json" \
            "https://api.github.com/repos/$GEUL_REPO/releases/latest" 2>/dev/null |
            sed -n 's/^[[:space:]]*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true
    fi
}

function _geul_download_asset {
    local pattern="$1"
    local dest_dir="$2"

    if _geul_gh_ready; then
        gh release download -R "$GEUL_REPO" --pattern "$pattern" --dir "$dest_dir" --clobber >/dev/null 2>&1 && return 0
    fi

    local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
    if [ -n "$token" ] && command -v python3 >/dev/null 2>&1; then
        local asset_info asset_id asset_name
        asset_info="$(
            curl -fsSL -H "Authorization: Bearer $token" \
                -H "Accept: application/vnd.github+json" \
                "https://api.github.com/repos/$GEUL_REPO/releases/latest" 2>/dev/null |
            python3 -c '
import fnmatch, json, sys
pat = sys.argv[1]
data = json.load(sys.stdin)
for a in data.get("assets", []):
    if fnmatch.fnmatch(a["name"], pat):
        print(a["id"], a["name"])
        break
' "$pattern" 2>/dev/null || true
        )"
        asset_id="${asset_info%% *}"
        asset_name="${asset_info#* }"
        if [ -n "$asset_id" ] && [ -n "$asset_name" ] && [ "$asset_id" != "$asset_name" ]; then
            curl -fsSL -L -H "Authorization: Bearer $token" \
                -H "Accept: application/octet-stream" \
                "https://api.github.com/repos/$GEUL_REPO/releases/assets/$asset_id" \
                -o "$dest_dir/$asset_name" && return 0
        fi
    fi

    return 1
}

function _geul_source_dir {
    if [ -n "${GEUL_SRC:-}" ] && [ -f "$GEUL_SRC/Cargo.toml" ]; then
        echo "$GEUL_SRC"
        return 0
    fi
    if [ -f "$HOME/code/geul/Cargo.toml" ]; then
        echo "$HOME/code/geul"
        return 0
    fi
    return 1
}

function _geul_install_macos {
    local arch latest_tag latest_ver installed_ver tmp dmg mount_dir src cloned=0
    arch="$(uname -m)"
    latest_tag="$(_geul_latest_tag)"
    latest_ver="${latest_tag#v}"
    installed_ver="$(_geul_installed_version)"

    if [ -d "/Applications/Geul.app" ] && { [ -z "$latest_ver" ] || [ "$installed_ver" = "$latest_ver" ]; }; then
        echo "[+] Geul ${installed_ver:-installed} is already up to date in /Applications/Geul.app"
    else
        tmp="$(mktemp -d)"
        if _geul_download_asset "Geul-*-macos-${arch}.dmg" "$tmp"; then
            dmg="$(find "$tmp" -maxdepth 1 -name 'Geul-*.dmg' | head -n1)"
            if [ -n "$dmg" ]; then
                echo "[+] Installing Geul from $(basename "$dmg")..."
                mount_dir="$tmp/mnt"
                mkdir -p "$mount_dir"
                hdiutil attach "$dmg" -mountpoint "$mount_dir" -nobrowse -quiet
                rm -rf "/Applications/Geul.app"
                cp -R "$mount_dir/Geul.app" "/Applications/Geul.app"
                hdiutil detach "$mount_dir" -quiet || true
                xattr -dr com.apple.quarantine "/Applications/Geul.app" 2>/dev/null || true
            fi
        elif command -v cargo >/dev/null 2>&1; then
            if src="$(_geul_source_dir)"; then
                :
            elif git clone --depth=1 "git@github.com:$GEUL_REPO.git" "$tmp/geul" >/dev/null 2>&1; then
                src="$tmp/geul"
                cloned=1
            fi
            if [ -n "${src:-}" ]; then
                echo "[+] Building Geul.app from source ($src)..."
                (cd "$src" && bash packaging/macos/build-dmg.sh)
                if [ -d "$src/dist/Geul.app" ]; then
                    rm -rf "/Applications/Geul.app"
                    cp -R "$src/dist/Geul.app" "/Applications/Geul.app"
                fi
            else
                echo "[!] Could not download or clone $GEUL_REPO (authenticate with 'gh auth login' or set GH_TOKEN)."
            fi
        else
            echo "[!] Could not download Geul release for macOS ($arch); authenticate with 'gh auth login' or install Rust to build from source."
        fi
        [ "$cloned" = "0" ] || rm -rf "$tmp/geul"
        rm -rf "$tmp"
    fi

    if [ -x "/Applications/Geul.app/Contents/MacOS/geul" ]; then
        mkdir -p "$HOME/.local/bin"
        ln -sf "/Applications/Geul.app/Contents/MacOS/geul" "$HOME/.local/bin/geul"
    fi
}

function _geul_install_debian {
    local arch latest_tag latest_ver installed_ver tmp deb src
    arch="$(dpkg --print-architecture)"
    latest_tag="$(_geul_latest_tag)"
    latest_ver="${latest_tag#v}"
    installed_ver="$(_geul_installed_version)"

    if command -v geul >/dev/null 2>&1 && { [ -z "$latest_ver" ] || [ "$installed_ver" = "$latest_ver" ]; }; then
        echo "[+] Geul ${installed_ver:-installed} is already up to date"
        return
    fi

    tmp="$(mktemp -d)"
    if _geul_download_asset "geul_*_${arch}.deb" "$tmp"; then
        deb="$(find "$tmp" -maxdepth 1 -name 'geul_*.deb' | head -n1)"
        if [ -n "$deb" ]; then
            echo "[+] Installing Geul from $(basename "$deb")..."
            sudo apt install -y "$deb"
            rm -rf "$tmp"
            return
        fi
    fi

    if command -v cargo >/dev/null 2>&1; then
        if src="$(_geul_source_dir)"; then
            :
        elif git clone --depth=1 "git@github.com:$GEUL_REPO.git" "$tmp/geul" >/dev/null 2>&1; then
            src="$tmp/geul"
        fi
        if [ -n "${src:-}" ]; then
            echo "[+] Building Geul .deb from source ($src)..."
            install libxcb1-dev libxkbcommon-dev libxkbcommon-x11-dev libfontconfig1-dev libvulkan-dev pkg-config dpkg-dev
            (cd "$src" && bash packaging/linux/build-deb.sh)
            deb="$(ls -t "$src/dist"/geul_*_"$arch".deb 2>/dev/null | head -n1 || true)"
            [ -n "$deb" ] && sudo apt install -y "$deb"
        else
            echo "[!] Could not download or clone $GEUL_REPO (authenticate with 'gh auth login' or set GH_TOKEN)."
        fi
    else
        echo "[!] Could not download Geul .deb ($arch); authenticate with 'gh auth login' or install Rust to build from source."
    fi
    rm -rf "$tmp"
}

function _geul_install_arch {
    local latest_tag latest_ver installed_ver tmp src
    install libxcb libxkbcommon libxkbcommon-x11 fontconfig vulkan-icd-loader
    latest_tag="$(_geul_latest_tag)"
    latest_ver="${latest_tag#v}"
    installed_ver="$(_geul_installed_version)"

    if command -v geul >/dev/null 2>&1 && { [ -z "$latest_ver" ] || [ "$installed_ver" = "$latest_ver" ]; }; then
        echo "[+] Geul ${installed_ver:-installed} is already up to date"
        return
    fi

    tmp="$(mktemp -d)"
    if command -v cargo >/dev/null 2>&1; then
        if src="$(_geul_source_dir)"; then
            :
        elif git clone --depth=1 "git@github.com:$GEUL_REPO.git" "$tmp/geul" >/dev/null 2>&1; then
            src="$tmp/geul"
        fi
        if [ -n "${src:-}" ]; then
            echo "[+] Building Geul from source ($src)..."
            if command -v rustup >/dev/null 2>&1; then
                rustup target add x86_64-unknown-linux-musl aarch64-unknown-linux-musl || true
            fi
            (cd "$src" && cargo build --release --workspace)
            sudo install -Dm755 "$src/target/release/geul" /usr/local/bin/geul
            sudo install -Dm755 "$src/target/release/geuld" /usr/local/bin/geuld
            sudo mkdir -p /usr/local/share/geul/runtime /usr/local/lib/geul
            sudo cp -a "$src/runtime/." /usr/local/share/geul/runtime/
            sudo /usr/local/bin/geul --install-pdfium /usr/local/lib/geul || true
            if [ -f "$src/packaging/assets/geul.png" ]; then
                sudo install -Dm644 "$src/packaging/assets/geul.png" /usr/local/share/icons/hicolor/512x512/apps/geul.png
            fi
            sudo mkdir -p /usr/local/share/applications
            cat <<'EOF' | sudo tee /usr/local/share/applications/geul.desktop >/dev/null
[Desktop Entry]
Type=Application
Name=Geul
GenericName=Text Editor
Comment=Standalone GPUI + Lua modal text editor with native PDF viewer and remote SSH
Icon=geul
Exec=geul %F
Terminal=false
Categories=Development;TextEditor;Utility;
MimeType=text/plain;text/x-csrc;text/x-c++src;text/x-rust;text/x-python;text/x-tex;text/markdown;application/pdf;
StartupWMClass=geul
EOF
            rm -rf "$tmp"
            return
        fi
    fi

    echo "[!] Could not build Geul on Arch; ensure Rust and SSH access to $GEUL_REPO are available."
    rm -rf "$tmp"
}

function _geul_deploy_config {
    if [ -d "$CONFIGS/geul" ]; then
        mkdir -p "$HOME/.config"
        rm -rf "$HOME/.config/geul"
        cp -r "$CONFIGS/geul" "$HOME/.config/geul"
        echo "[+] Deployed Geul config to $HOME/.config/geul"
    fi
}

function geul_setup {
    echo "[*] geul_setup"
    if [ "$(uname -s)" = "Darwin" ]; then
        _geul_install_macos
    elif [ "$DISTRO" = "arch" ]; then
        _geul_install_arch
    else
        _geul_install_debian
    fi
    _geul_deploy_config
}
