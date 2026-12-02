#!/usr/bin/env bash

set -e

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIGS="$ROOT/configs"

OS="$(uname -s)"

# Native Windows entry point: ./setup.ps1 (PowerShell), not this Unix installer.
source "$ROOT/scripts/vscodium.sh"
source "$ROOT/scripts/geul.sh"

function setup_targets {
    local target_list="all" opt OPTIND=1 OPTARG
    while getopts ":t:" opt; do
        case $opt in
            t) target_list=$OPTARG ;;
            :) echo "Error: -$OPTARG requires a target list" >&2; exit 1 ;;
            \?) echo "Invalid option: -$OPTARG" >&2; exit 1 ;;
        esac
    done

    # Resolve the entire list before running any setup function.
    local remaining="$target_list," target action
    local -a actions=()
    while [ -n "$remaining" ]; do
        target=${remaining%%,*}
        remaining=${remaining#*,}
        if [[ ! $target =~ ^[[:space:]]*([a-zA-Z0-9_]+)[[:space:]]*$ ]]; then
            echo "Error: Invalid setup target: '$target'" >&2
            exit 1
        fi
        target=${BASH_REMATCH[1]}

        if [ "$target" = "all" ]; then
            actions+=(setup)
        elif declare -F "${target}_setup" >/dev/null; then
            actions+=("${target}_setup")
        elif [ "$target" != "setup_targets" ] && declare -F "$target" >/dev/null; then
            actions+=("$target")
        else
            echo "Error: Unknown setup target: '$target'" >&2
            exit 1
        fi
    done

    for action in "${actions[@]}"; do
        "$action"
    done
}

if [ "$OS" = "Darwin" ]; then
    HOMEBREW_PREFIX="/usr/local"
    if [ "$(uname -m)" = "arm64" ]; then
        HOMEBREW_PREFIX="/opt/homebrew"
    fi
    HOMEBREW_BIN="$HOMEBREW_PREFIX/bin/brew"
    BREW_READY=0
    export HOMEBREW_NO_ASK=1

    function ensure_line {
        local line="$1"
        local file="$2"

        touch "$file"
        if ! grep -Fqx "$line" "$file"; then
            printf '\n%s\n' "$line" >>"$file"
        fi
    }

    function xcode_setup {
        echo "[*] xcode_setup"

        local clt_dir="/Library/Developer/CommandLineTools"
        if [ ! -x "$clt_dir/usr/bin/clang" ]; then
            echo "[+] Installing Xcode Command Line Tools"
            local clt_placeholder="/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
            touch "$clt_placeholder"

            local clt_label
            clt_label="$(softwareupdate -l 2>/dev/null | sed -n 's/^[[:space:]]*\* Label: //p' | grep -i "Command Line Tools" | sort -V | tail -n 1 || true)"
            if [ -n "$clt_label" ]; then
                echo "[+] Installing $clt_label"
                sudo softwareupdate -i "$clt_label" || true
            fi
            rm -f "$clt_placeholder"

            if [ ! -x "$clt_dir/usr/bin/clang" ]; then
                xcode-select --install || true
                echo "[!] Complete the Xcode Command Line Tools installation prompt to continue..."
                until [ -x "$clt_dir/usr/bin/clang" ]; do
                    sleep 5
                done
            fi
        fi

        local current_dev_dir
        current_dev_dir="$(xcode-select -p 2>/dev/null || true)"
        if [ "$current_dev_dir" != "$clt_dir" ]; then
            echo "[+] Switching active developer directory to $clt_dir"
            sudo xcode-select -s "$clt_dir"
        fi
    }

    function brew_setup {
        if [ "$BREW_READY" = "1" ]; then
            return
        fi

        echo "[*] brew_setup"

        if [ ! -x "$HOMEBREW_BIN" ]; then
            if command -v brew >/dev/null 2>&1; then
                local current_prefix
                current_prefix="$(brew --prefix 2>/dev/null || true)"
                if [ -n "$current_prefix" ] && [ "$current_prefix" != "$HOMEBREW_PREFIX" ]; then
                    echo "[!] Ignoring migrated Homebrew at $current_prefix"
                    echo "[!] Apple Silicon Homebrew must live at $HOMEBREW_PREFIX"
                fi
            fi

            echo "[+] Installing Homebrew at $HOMEBREW_PREFIX"
            /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        fi

        if [ ! -x "$HOMEBREW_BIN" ]; then
            echo "Error: expected Homebrew at $HOMEBREW_BIN"
            exit 1
        fi

        eval "$("$HOMEBREW_BIN" shellenv)"
        ensure_line "eval \"\$($HOMEBREW_BIN shellenv)\"" "$HOME/.zprofile"
        ensure_line "eval \"\$($HOMEBREW_BIN shellenv)\"" "$HOME/.bash_profile"
        ensure_line "eval \"\$($HOMEBREW_BIN shellenv)\"" "$HOME/.profile"
        brew update
        BREW_READY=1
    }

    function brew_install {
        brew_setup

        local package
        for package in "$@"; do
            if ! brew list --formula "$package" >/dev/null 2>&1; then
                brew install --yes "$package"
            fi
        done
    }

    function cask_present {
        local package="$1"

        case "$package" in
            visual-studio-code)
                [ -d "/Applications/Visual Studio Code.app" ]
                ;;
            vscodium)
                [ -d "/Applications/VSCodium.app" ]
                ;;
            docker)
                [ -d "/Applications/Docker.app" ]
                ;;
            google-chrome)
                [ -d "/Applications/Google Chrome.app" ]
                ;;
            iterm2)
                [ -d "/Applications/iTerm.app" ]
                ;;
            font-monaspice-nerd-font)
                compgen -G "$HOME/Library/Fonts/MonaspiceNeNerdFont-*.otf" >/dev/null
                ;;
            font-noto-sans-cjk)
                [ -f "$HOME/Library/Fonts/NotoSansCJK.ttc" ] || [ -f "/Library/Fonts/NotoSansCJK.ttc" ]
                ;;
            *)
                return 1
                ;;
        esac
    }

    function brew_install_cask {
        brew_setup

        local package
        for package in "$@"; do
            if ! brew list --cask "$package" >/dev/null 2>&1; then
                if ! brew install --cask --adopt --yes "$package"; then
                    if cask_present "$package"; then
                        echo "[!] $package appears to be installed outside Homebrew; continuing"
                    else
                        return 1
                    fi
                fi
            fi
        done
    }

    function git_setup {
        echo "[*] git_setup"
        brew_install git

        [ -f "$CONFIGS/git/gitconfig" ] && cp "$CONFIGS/git/gitconfig" "$HOME/.gitconfig"
        [ -f "$CONFIGS/git/gitmessage.txt" ] && cp "$CONFIGS/git/gitmessage.txt" "$HOME/.gitmessage.txt"
    }

    function gdb_setup {
        echo "[*] gdb_setup"
        brew_install gdb

        mkdir -p "$HOME/.config/gdb"
        [ -f "$CONFIGS/gdb/gdbinit" ] && cp "$CONFIGS/gdb/gdbinit" "$HOME/.config/gdb/gdbinit"
        [ -f "$CONFIGS/gdb/gdbinit" ] && cp "$CONFIGS/gdb/gdbinit" "$HOME/.gdbinit"
        [ -f "$CONFIGS/gdb/gdbinit-gef.py" ] && cp "$CONFIGS/gdb/gdbinit-gef.py" "$HOME/.gdbinit-gef.py"

        echo "[!] macOS requires code signing before gdb can debug local processes."
    }

    function vim_setup {
        echo "[*] vim_setup"
        brew_install vim

        [ -f "$CONFIGS/vim/vimrc" ] && cp "$CONFIGS/vim/vimrc" "$HOME/.vimrc"
    }

    function zsh_setup {
        echo "[*] zsh_setup"
        brew_install zsh fzf zoxide autojump fd

        echo "[+] oh-my-zsh setup"
        if [ ! -d "$HOME/.oh-my-zsh" ]; then
            if [ -f "$CONFIGS/zsh/ohmyzsh.sh" ]; then
                sh "$CONFIGS/zsh/ohmyzsh.sh" --unattended
            else
                sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
            fi
        fi

        echo "[+] installing plugins/themes"
        if [ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k" ]; then
            git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k"
        fi

        if [ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions" ]; then
            git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions"
        fi

        [ -f "$CONFIGS/zsh/zshrc" ] && cp "$CONFIGS/zsh/zshrc" "$HOME/.zshrc"
        [ -f "$CONFIGS/zsh/p10k.zsh" ] && cp "$CONFIGS/zsh/p10k.zsh" "$HOME/.p10k.zsh"

        touch "$HOME/.envvars"
        if ! grep -q "FZF_CONFIGS_COMMAND" "$HOME/.envvars"; then
            echo "export FZF_CONFIGS_COMMAND='fd -type f'" >>"$HOME/.envvars"
        fi

        local zsh_bin
        zsh_bin="$(command -v zsh)"
        if [ -n "$zsh_bin" ] && [ "$SHELL" != "$zsh_bin" ]; then
            if ! grep -Fqx "$zsh_bin" /etc/shells; then
                echo "[+] Adding $zsh_bin to /etc/shells"
                echo "$zsh_bin" | sudo tee -a /etc/shells >/dev/null
            fi
            echo "[+] Changing default shell to zsh"
            chsh -s "$zsh_bin"
        fi
    }

    function tmux_setup {
        echo "[*] tmux_setup"
        brew_install tmux

        [ -f "$CONFIGS/tmux/tmux.conf" ] && cp "$CONFIGS/tmux/tmux.conf" "$HOME/.tmux.conf"
        mkdir -p "$HOME/.config/tmux"
        [ -f "$CONFIGS/tmux/tmux.conf" ] && cp "$CONFIGS/tmux/tmux.conf" "$HOME/.config/tmux/tmux.conf"

        if [ -f "$CONFIGS/tmux/reseed-wayland.sh" ]; then
            cp "$CONFIGS/tmux/reseed-wayland.sh" "$HOME/.config/tmux/reseed-wayland.sh"
            chmod +x "$HOME/.config/tmux/reseed-wayland.sh"
        fi

        if [ ! -d "$HOME/.tmux/plugins/tpm" ]; then
            git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
        fi
    }

    function pyenv_setup {
        echo "[*] pyenv_setup"
        brew_install pyenv openssl readline sqlite xz zlib tcl-tk
    }

    function ranger_setup {
        echo "[*] ranger_setup"
        brew_install ranger
    }

    function w3m_setup {
        echo "[*] w3m_setup"
        brew_install w3m

        rm -rf "$HOME/.w3m"
        [ -d "$CONFIGS/w3m" ] && cp -r "$CONFIGS/w3m" "$HOME/.w3m"
    }

    function vscode_setup {
        echo "[*] vscode_setup"
        brew_install_cask visual-studio-code
        command -v python3 >/dev/null 2>&1 || brew_install python

        local code_cli
        code_cli="$(command -v code || true)"
        [ -n "$code_cli" ] || code_cli="/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
        PATH="$HOME/.local/bin:$PATH" python3 "$ROOT/scripts/vscodium.py" install --vscode --cli "$code_cli"
    }

    function lua_setup {
        echo "[*] lua_setup"
        brew_install lua luarocks
    }

    function nvim_setup {
        echo "[*] nvim_setup"
        brew_install neovim ripgrep fd node wget unzip cmake ninja lazygit

        rm -rf "$HOME/.config/nvim"
        mkdir -p "$HOME/.config"
        [ -d "$CONFIGS/nvim" ] && cp -r "$CONFIGS/nvim" "$HOME/.config/nvim"
    }

    function chrome_setup {
        echo "[*] chrome_setup"
        brew_install_cask google-chrome
    }

    function font_setup {
        echo "[*] font_setup"
        brew_install_cask font-monaspice-nerd-font font-noto-sans-cjk
    }

    function iterm2_setup {
        echo "[*] iterm2_setup"
        brew_install_cask iterm2

        # Deploy the dalbit colorscheme as an auto-loaded Dynamic Profile.
        # iTerm2 watches this folder and picks the profile up live; it inherits
        # font/keybindings/behaviour from the Default profile and overrides only
        # the colors. The Guid below must match "Guid" in dalbit.json.
        local dynamic_profiles="$HOME/Library/Application Support/iTerm2/DynamicProfiles"
        if [ -f "$CONFIGS/iterm2/dalbit.json" ]; then
            mkdir -p "$dynamic_profiles"
            cp "$CONFIGS/iterm2/dalbit.json" "$dynamic_profiles/dalbit.json"
            defaults write com.googlecode.iterm2 "Default Bookmark Guid" -string "dalbit-dotfiles"
            echo "[!] dalbit set as the default iTerm2 profile; restart iTerm2 to apply."
            echo "[!] Standalone preset: configs/iterm2/dalbit.itermcolors (double-click to import)."
        fi
    }

    function mdview_setup {
        echo "[*] mdview_setup"
        brew_install pandoc w3m

        mkdir -p "$HOME/.local/share"
        [ -d "$CONFIGS/mdview" ] && cp -r "$CONFIGS/mdview" "$HOME/.local/share/"
    }

    function rclone_setup {
        echo "[*] rclone_setup"
        brew_install rclone
        echo "[!] Configure launchd syncing manually if you need automatic macOS rclone sync."
    }

    function _docker_setup {
        echo "[*] docker_setup"
        brew_install_cask docker
        echo "[!] Start Docker.app once from Applications to finish setup."
    }

    function macos_skip {
        echo "[+] Skipping $1 on macOS"
    }

    function bash_setup {
        echo "[*] bash_setup"
        brew_install bash

        [ -f "$CONFIGS/bash/bashrc" ] && cp "$CONFIGS/bash/bashrc" "$HOME/.bashrc"
        ensure_line '[[ -f "$HOME/.bashrc" ]] && source "$HOME/.bashrc"' "$HOME/.bash_profile"
    }

    function nosudo { macos_skip nosudo; }
    function motd_setup { macos_skip motd; }
    function yay_setup { macos_skip yay; }
    function apt_setup { macos_skip apt; }
    function hyprland_setup { macos_skip hyprland; }
    function sddm_setup { macos_skip sddm; }
    function evince_setup { macos_skip evince; }
    function zathura_setup { macos_skip zathura; }
    function fcitx5_setup { macos_skip fcitx5; }
    function xclip_setup { macos_skip xclip; }
    function theme_setup { macos_skip theme; }

    function setup {
        set -e

        xcode_setup
        brew_setup
        git_setup
        gdb_setup
        vim_setup
        bash_setup
        zsh_setup
        tmux_setup
        pyenv_setup
        ranger_setup
        w3m_setup
        vscode_setup
        vscodium_setup
        _docker_setup
        lua_setup
        nvim_setup
        geul_setup
        chrome_setup
        font_setup
        iterm2_setup
        mdview_setup
    }

    setup_targets "$@"
    exit 0
fi

# Base directories that config deployment relies on (may be missing on a clean machine)
mkdir -p "$HOME/.config" "$HOME/.local/share" "$HOME/.local/bin"

# Distro detection
DISTRO=""
if [ -f /etc/os-release ]; then
    . /etc/os-release
    case "$ID" in
        arch|endeavouros|cachyos|garuda) DISTRO="arch" ;;
        ubuntu|debian|linuxmint|pop)     DISTRO="debian" ;;
        *)
            echo "Unsupported distro: $ID"
            exit 1
            ;;
    esac
else
    echo "Cannot detect distro: /etc/os-release not found"
    exit 1
fi

echo "[*] Detected distro family: $DISTRO"

# Package name mapping: arch name -> debian equivalent
function pkg {
    local name="$1"
    if [ "$DISTRO" = "debian" ]; then
        case "$name" in
            base-devel)              echo "build-essential" ;;
            lua51)                   echo "lua5.1 liblua5.1-dev" ;;
            docker)                  echo "docker.io" ;;
            python)                  echo "python3" ;;
            visual-studio-code-bin)   echo "code" ;;
            google-chrome)           echo "google-chrome-stable" ;;
            noto-fonts-cjk)          echo "fonts-noto-cjk" ;;
            arc-gtk-theme)           echo "arc-theme" ;;
            xorg-xwayland)           echo "xwayland" ;;
            qt5-wayland)             echo "qtwayland5" ;;
            qt5-graphicaleffects)    echo "qml-module-qtgraphicaleffects" ;;
            qt5-quickcontrols2)      echo "qml-module-qtquick-controls2" ;;
            qt5-svg)                 echo "libqt5svg5" ;;
            hyprpolkitagent)         echo "polkitd" ;;
            fcitx5-gtk)              echo "fcitx5-frontend-gtk3 fcitx5-frontend-gtk4" ;;
            npm)                     echo "npm" ;;
            *)                       echo "$name" ;;
        esac
    else
        echo "$name"
    fi
}

# Distro-aware package installer
function install {
    case "$DISTRO" in
        arch)
            yay -Sy --needed --noconfirm "$@"
            ;;
        debian)
            sudo apt install -y "$@"
            ;;
    esac
}

function nosudo {
    echo "[*] nosudo"

    echo "$USER ALL=(ALL) NOPASSWD:ALL" | sudo tee "/etc/sudoers.d/$USER-nopasswd"
}

function yay_setup {
    echo "[*] yay_setup"

    if [ "$DISTRO" = "debian" ]; then
        echo "[+] Skipping yay on Debian-based distro"
        return
    fi

    sudo pacman -Sy --needed --noconfirm git base-devel

    if ! command -v yay &>/dev/null; then
        echo "[-] yay not found, building from AUR..."
        rm -rf /tmp/yay
        git clone https://aur.archlinux.org/yay.git /tmp/yay
        pushd /tmp/yay
        makepkg -si --noconfirm
        popd
        rm -rf /tmp/yay
    else
        echo "[+] yay is already installed"
    fi
}

function apt_setup {
    echo "[*] apt_setup"

    if [ "$DISTRO" != "debian" ]; then
        echo "[+] Skipping apt_setup on Arch-based distro"
        return
    fi

    sudo apt update && sudo apt upgrade -y
    install $(pkg base-devel) curl wget git software-properties-common

    # VS Code repo
    if ! apt-cache policy code 2>/dev/null | grep -q "Candidate"; then
        echo "[+] Adding Microsoft VS Code repository"
        wget -qO- https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor >packages.microsoft.gpg
        sudo install -D -o root -g root -m 644 packages.microsoft.gpg /etc/apt/keyrings/packages.microsoft.gpg
        echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" | sudo tee /etc/apt/sources.list.d/vscode.list
        rm -f packages.microsoft.gpg
    fi

    # Google Chrome repo
    if ! apt-cache policy google-chrome-stable 2>/dev/null | grep -q "Candidate"; then
        echo "[+] Adding Google Chrome repository"
        wget -qO- https://dl.google.com/linux/linux_signing_key.pub | gpg --dearmor | sudo tee /etc/apt/keyrings/google-chrome.gpg >/dev/null
        echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/google-chrome.gpg] http://dl.google.com/linux/chrome/deb/ stable main" | sudo tee /etc/apt/sources.list.d/google-chrome.list
    fi

    sudo apt update
}

function git_setup {
    echo "[*] git_setup"
    install git

    [ -f "$CONFIGS/git/gitconfig" ] && cp "$CONFIGS/git/gitconfig" "$HOME/.gitconfig"
}

function gdb_setup {
    echo "[*] gdb_setup"
    install gdb

    mkdir -p "$HOME/.config/gdb"
    [ -f "$CONFIGS/gdb/gdbinit" ] && cp "$CONFIGS/gdb/gdbinit" "$HOME/.config/gdb/gdbinit"
    [ -f "$CONFIGS/gdb/gdbinit-gef.py" ] && cp "$CONFIGS/gdb/gdbinit-gef.py" "$HOME/.gdbinit-gef.py"
}

# Debian/Ubuntu package kitty 0.32, which predates Wayland fractional-scale support
# (kitty 0.34): at Hyprland's 1.25/1.67 scales it renders at 2x and the compositor
# downsamples it, blurring all text. Install kitty's official build into /opt
# instead; re-running this upgrades it to the current release. kitty-terminfo
# still comes from apt so root/sudo programs know TERM=xterm-kitty.
function kitty_official_install {
    local ver arch tmp f
    ver=$(curl -fsSL https://sw.kovidgoyal.net/kitty/current-version.txt)
    case "$(uname -m)" in
        aarch64) arch=arm64 ;;
        *)       arch=x86_64 ;;
    esac
    if [ "$(/opt/kitty.app/bin/kitty --version 2>/dev/null | awk '{print $2}')" != "$ver" ]; then
        echo "[+] Installing kitty $ver (official build) into /opt/kitty.app..."
        tmp=$(mktemp -d)
        curl -fsSL "https://github.com/kovidgoyal/kitty/releases/download/v$ver/kitty-$ver-$arch.txz" -o "$tmp/kitty.txz"
        mkdir "$tmp/kitty.app"
        tar xJf "$tmp/kitty.txz" -C "$tmp/kitty.app"
        sudo rm -rf /opt/kitty.app
        sudo mv "$tmp/kitty.app" /opt/kitty.app
        sudo chown -R root:root /opt/kitty.app
        rm -rf "$tmp"
    fi

    # /usr/local/bin comes before /usr/bin, so this kitty wins over any apt one
    sudo ln -sf /opt/kitty.app/bin/kitty /opt/kitty.app/bin/kitten /usr/local/bin/
    # same desktop-file IDs as apt's, so these take precedence in launchers
    sudo mkdir -p /usr/local/share/applications
    for f in kitty.desktop kitty-open.desktop; do
        sed -e 's|^TryExec=kitty|TryExec=/usr/local/bin/kitty|' \
            -e 's|^Exec=kitty|Exec=/usr/local/bin/kitty|' \
            -e 's|^Icon=kitty$|Icon=/opt/kitty.app/share/icons/hicolor/256x256/apps/kitty.png|' \
            "/opt/kitty.app/share/applications/$f" | sudo tee "/usr/local/share/applications/$f" >/dev/null
    done
    sudo update-alternatives --install /usr/bin/x-terminal-emulator x-terminal-emulator /usr/local/bin/kitty 60
    sudo update-alternatives --set x-terminal-emulator /usr/local/bin/kitty
}

function hyprland_setup {
    echo "[*] hyprland_setup"

    if [ "$DISTRO" = "debian" ]; then
        echo "[+] Installing Hyprland build dependencies on Debian..."
        install meson ninja-build cmake-extras cmake gettext gettext-base \
            fontconfig libfontconfig-dev libffi-dev libxml2-dev libdrm-dev \
            libxkbcommon-x11-dev libxkbregistry-dev libxkbcommon-dev libpixman-1-dev \
            libudev-dev libseat-dev seatd libxcb-dri3-dev libvulkan-dev \
            libegl-dev libgles2 libegl1-mesa-dev glslang-tools libinput-bin \
            libinput-dev libxcb-composite0-dev libavutil-dev libavcodec-dev \
            libavformat-dev libxcb-ewmh2 libxcb-ewmh-dev libxcb-present-dev \
            libxcb-icccm4-dev libxcb-render-util0-dev libxcb-res0-dev \
            libxcb-xinput-dev libpango1.0-dev libtomlplusplus-dev \
            $(pkg xorg-xwayland)

        echo ""
        echo "========================================================"
        echo "[!] Hyprland must be built from source on Ubuntu."
        echo "[!] See: https://wiki.hyprland.org/Getting-Started/Installation/"
        echo "========================================================"
        echo ""
        echo "[!] After installing Hyprland, re-run: ./setup.sh -t hyprland"
        echo "[!] to deploy configs."
    else
        install hyprland hyprpaper hyprlock hypridle
        install $(pkg xorg-xwayland)
        install xdg-desktop-portal-hyprland $(pkg hyprpolkitagent)
        install cpio cmake meson
    fi

    # Common packages (both distros)
    install waybar grim slurp wl-clipboard light mako
    install $(pkg qt5-wayland) $(pkg qt6-wayland)
    install rofi-wayland
    # kitty is the primary terminal (Hyprland $terminal); foot stays as a fallback
    install foot
    if [ "$DISTRO" = "arch" ]; then
        install kitty
    else
        install kitty-terminfo
        kitty_official_install
    fi

    # Deploy configs (identical for both distros)
    mkdir -p "$HOME/.config"
    rm -rf "$HOME/.config/hypr"
    rm -rf "$HOME/.config/rofi"
    rm -rf "$HOME/.config/waybar"
    rm -rf "$HOME/.config/kitty"
    rm -rf "$HOME/.config/foot"
    rm -rf "$HOME/.config/mako"

    cp -r "$CONFIGS/hypr" "$HOME/.config/"
    cp -r "$CONFIGS/rofi" "$HOME/.config/"
    cp -r "$CONFIGS/waybar" "$HOME/.config/"
    cp -r "$CONFIGS/kitty" "$HOME/.config/"
    cp -r "$CONFIGS/foot" "$HOME/.config/"
    cp -r "$CONFIGS/mako" "$HOME/.config/"

    mkdir -p "$HOME/.screen"
    [ -f "$ROOT/bg.png" ] && cp "$ROOT/bg.png" "$HOME/.screen"
}

function sddm_setup {
    echo "[*] sddm_setup"

    install sddm $(pkg qt5-graphicaleffects) $(pkg qt5-quickcontrols2) $(pkg qt5-svg)

    if [ "$DISTRO" = "arch" ]; then
        install sddm-silent-theme
    fi

    sudo touch /etc/sddm.conf
    cat <<EOF | sudo tee /etc/sddm.conf >/dev/null
[General]
InputMethod=qtvirtualkeyboard
GreeterEnvironment=QML2_IMPORT_PATH=/usr/share/sddm/themes/silent/components/,QT_IM_MODULE=qtvirtualkeyboard

[Theme]
Current=silent

EOF
    sudo systemctl enable sddm
}

function vim_setup {
    echo "[*] vim_setup"
    install vim
    [ -f "$CONFIGS/vim/vimrc" ] && cp "$CONFIGS/vim/vimrc" "$HOME/.vimrc"
}

function bash_setup {
    echo "[*] bash_setup"
    [ -f "$CONFIGS/bash/bashrc" ] && cp "$CONFIGS/bash/bashrc" "$HOME/.bashrc"
}

function zsh_setup {
    echo "[*] zsh_setup"
    install zsh fzf $(pkg autojump)

    echo "[+] oh-my-zsh setup"

    if [ ! -d "$HOME/.oh-my-zsh" ]; then
        if [ -f "$CONFIGS/zsh/ohmyzsh.sh" ]; then
            sh "$CONFIGS/zsh/ohmyzsh.sh" --unattended
        else
            sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
        fi
    fi

    echo "[+] installing plugins/themes"
    if [ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k" ]; then
        git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k"
    fi

    if [ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions" ]; then
        git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions"
    fi

    rm -f "$HOME/.zshrc"
    [ -f "$CONFIGS/zsh/zshrc" ] && cp "$CONFIGS/zsh/zshrc" "$HOME/.zshrc"
    [ -f "$CONFIGS/zsh/p10k.zsh" ] && cp "$CONFIGS/zsh/p10k.zsh" "$HOME/.p10k.zsh"

    touch "$HOME/.envvars"
    if ! grep -q "FZF_CONFIGS_COMMAND" "$HOME/.envvars"; then
        echo "export FZF_CONFIGS_COMMAND='fd -type f'" >>"$HOME/.envvars"
    fi

    echo "[+] Changing default shell to zsh"
    sudo chsh -s "$(which zsh)" "$USER"
}

function motd_setup {
    echo "[*] motd_setup"

    # ~/.hushlogin hides the system MOTD for this account only; ~/.zshrc prints
    # ours on SSH logins instead
    touch "$HOME/.hushlogin"
    if [ -f "$CONFIGS/motd/motd" ]; then
        cp "$CONFIGS/motd/motd" "$HOME/.local/bin/motd"
        chmod +x "$HOME/.local/bin/motd"
    fi
}

function tmux_setup {
    echo "[*] tmux_setup"
    install tmux xclip

    # tmux sources every config it finds, so drop the legacy ~/.tmux.conf
    rm -f "$HOME/.tmux.conf"

    mkdir -p "$HOME/.config/tmux"
    [ -f "$CONFIGS/tmux/tmux.conf" ] && cp "$CONFIGS/tmux/tmux.conf" "$HOME/.config/tmux/tmux.conf"

    if [ -f "$CONFIGS/tmux/reseed-wayland.sh" ]; then
        cp "$CONFIGS/tmux/reseed-wayland.sh" "$HOME/.config/tmux/reseed-wayland.sh"
        chmod +x "$HOME/.config/tmux/reseed-wayland.sh"
    fi

    if [ ! -d "$HOME/.tmux/plugins/tpm" ]; then
        git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
    fi
}

function evince_setup {
    echo "[*] evince_setup"
    install evince
}

function zathura_setup {
    echo "[*] zathura_setup"
    install zathura zathura-pdf-mupdf

    mkdir -p "$HOME/.config/zathura"
    [ -f "$CONFIGS/zathura/zathurarc" ] && cp "$CONFIGS/zathura/zathurarc" "$HOME/.config/zathura/zathurarc"
}

function fcitx5_setup {
    echo "[*] fcitx5_setup"
    install fcitx5 fcitx5-configtool fcitx5-hangul $(pkg fcitx5-gtk)

    mkdir -p "$HOME/.config"
    [ -d "$CONFIGS/fcitx5" ] && cp -r "$CONFIGS/fcitx5" "$HOME/.config"
}

function rclone_setup {
    echo "[*] rclone_setup"
    install rclone inotify-tools

    echo "[+] configure rclone, type absolute path to local directory you want to mount:"
    read -r LOCAL_DIR

    echo "[*] setup google-drive"
    rclone config

    mkdir -p "$LOCAL_DIR"
    rclone sync --verbose "google-drive:/" "$LOCAL_DIR"

    echo "[*] setup automatic syncing"
    mkdir -p "$HOME/.config/rclone"
    SYNC_SCRIPT="$HOME/.config/rclone/rclone-sync.sh"
    [ -f "$CONFIGS/rclone/rclone-sync.sh" ] && cp "$CONFIGS/rclone/rclone-sync.sh" "$SYNC_SCRIPT"
    chmod +x "$SYNC_SCRIPT"

    sudo loginctl enable-linger "$USER"

    mkdir -p "$HOME/.config/systemd/user"
    SERVICE_FILE="$HOME/.config/systemd/user/rclone_sync.google-drive.service"

    if [ -f "$SERVICE_FILE" ]; then
        echo "[-] Unit file already exists: $SERVICE_FILE - Not overwriting"
    else
        cat <<EOF >"$SERVICE_FILE"
[Unit]
Description=rclone-sync google-drive

[Service]
ExecStart=$SYNC_SCRIPT google-drive: $LOCAL_DIR

[Install]
WantedBy=default.target
EOF
    fi
    systemctl --user daemon-reload
    systemctl --user enable --now rclone_sync.google-drive
}

function pyenv_setup {
    echo "[*] pyenv_setup"

    if [ "$DISTRO" = "debian" ]; then
        if [ ! -d "$HOME/.pyenv" ]; then
            curl https://pyenv.run | bash
        fi
    else
        install pyenv
    fi
}

function ranger_setup {
    echo "[*] ranger_setup"
    install ranger
}

function w3m_setup {
    echo "[*] w3m_setup"
    install w3m

    rm -rf "$HOME/.w3m"
    [ -d "$CONFIGS/w3m" ] && cp -r "$CONFIGS/w3m" "$HOME/.w3m"
}

function _docker_setup {
    install $(pkg docker)

    sudo systemctl enable --now docker.service
    sudo usermod -aG docker "$USER"

    sleep 3

    sudo docker run hello-world
}

function vscode_setup {
    echo "[*] vscode_setup"

    command -v code >/dev/null 2>&1 || install $(pkg visual-studio-code-bin)
    command -v python3 >/dev/null 2>&1 || install "$(pkg python)"

    PATH="$HOME/.local/bin:$PATH" python3 "$ROOT/scripts/vscodium.py" install --vscode
}

function xclip_setup {
    echo "[*] xclip setup"
    install xclip

    echo "[*] setup listening on port 19988"

    mkdir -p "$HOME/.config/xclip"
    XCLIP_SCRIPT="$HOME/.config/xclip/xclip-listener.sh"
    [ -f "$CONFIGS/xclip/xclip-listener.sh" ] && cp "$CONFIGS/xclip/xclip-listener.sh" "$XCLIP_SCRIPT"
    chmod +x "$XCLIP_SCRIPT"

    sudo loginctl enable-linger "$USER"

    mkdir -p "$HOME/.config/systemd/user"
    SERVICE_FILE="$HOME/.config/systemd/user/xclip_listener.service"

    if [ -f "$SERVICE_FILE" ]; then
        echo "[-] Unit file already exists: $SERVICE_FILE - Not overwriting"
    else
        cat <<EOF >"$SERVICE_FILE"
[Unit]
Description=Network copy backend for tmux based on xclip
After=syslog.target network.target sockets.target network-online.target multi-user.target

[Service]
ExecStart=$XCLIP_SCRIPT

[Install]
WantedBy=default.target
EOF
    fi

    systemctl --user daemon-reload
    systemctl --user enable --now xclip_listener.service
}

function lua_setup() {
    echo "[*] lua setup"

    install $(pkg lua51) $(pkg base-devel) wget unzip

    wget https://luarocks.org/releases/luarocks-3.12.2.tar.gz
    tar zxpf luarocks-3.12.2.tar.gz
    pushd luarocks-3.12.2 >/dev/null
    ./configure --lua-version=5.1 && make && sudo make install
    popd >/dev/null

    rm -rf luarocks-3.12.2*
}

function nvim_setup() {
    echo "[*] nvim setup"

    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y

    . "$HOME/.cargo/env"
    rustup update stable

    install $(pkg npm)
    sudo npm install -g dockerfile-language-server-nodejs

    # nvim-treesitter (main branch) shells out to the tree-sitter CLI to build parsers
    sudo npm install -g tree-sitter-cli

    # Mason installs Python-based servers (basedpyright, ruff) into a venv;
    # Ubuntu ships python3 without ensurepip, so venv creation fails without these
    if [ "$DISTRO" = "debian" ]; then
        install python3-venv python3-pip python3-dev
    else
        install python python-pip
    fi

    cargo install --git https://github.com/MordechaiHadad/bob.git

    "$HOME/.cargo/bin/bob" install stable
    "$HOME/.cargo/bin/bob" use stable

    # LazyGit for <leader>gg; Debian/Ubuntu get its release binary in ~/.local/bin
    if [ "$DISTRO" = "arch" ]; then
        install lazygit
    else
        PATH="$HOME/.local/bin:$PATH" python3 "$ROOT/scripts/vscodium.py" lazygit
    fi

    mkdir -p "$HOME/.config"
    rm -rf "$HOME/.config/nvim"
    [ -d "$CONFIGS/nvim" ] && cp -r "$CONFIGS/nvim" "$HOME/.config/nvim"
}

function chrome_setup {
    echo "[*] chrome_setup"

    install $(pkg google-chrome)
}

function font_setup {
    echo "[*] font_setup"

    install $(pkg noto-fonts-cjk)

    # "MonaspiceNe NF" is Nerd Fonts' build of GitHub Next's Monaspace Neon (renamed
    # for the font's reserved name). Unlike GitHub Next's own "Monaspace Neon NF" it
    # has the larger, non-Mono icons; texture healing (calt) is kept. Arch packages it;
    # Debian gets the release tarball.
    if [ "$DISTRO" = "arch" ]; then
        install otf-monaspace-nerd
    else
        local font_dir="$HOME/.local/share/fonts/MonaspiceNeNerdFont"
        if [ ! -f "$font_dir/MonaspiceNeNerdFont-Regular.otf" ]; then
            echo "[+] Installing MonaspiceNe Nerd Font manually..."
            local tmp
            tmp=$(mktemp -d)
            curl -fsSL https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Monaspace.tar.xz -o "$tmp/Monaspace.tar.xz"
            mkdir -p "$font_dir"
            tar xJf "$tmp/Monaspace.tar.xz" -C "$font_dir" --wildcards 'MonaspiceNeNerdFont-*'
            rm -rf "$tmp"
            fc-cache -f "$font_dir"
        fi
    fi
}

function mdview_setup {
    echo "[*] mdview_setup"

    [ -d "$CONFIGS/mdview" ] && sudo cp -r "$CONFIGS/mdview" /usr/share/
}

function theme_setup {
    echo "[*] theme_setup"

    install $(pkg arc-gtk-theme)

    if [ "$DISTRO" = "debian" ]; then
        install nwg-look
    else
        install nwg-look
    fi

    mkdir -p "$HOME/.config"
    rm -rf "$HOME/.config/nwg-look"

    cp -r "$CONFIGS/nwg-look" "$HOME/.config/"
}
###############################################################################

function setup {
    set -e

    nosudo

    if [ "$DISTRO" = "arch" ]; then
        yay_setup
    else
        apt_setup
    fi

    git_setup
    gdb_setup
    hyprland_setup
    sddm_setup
    vim_setup
    bash_setup
    zsh_setup
    motd_setup
    tmux_setup
    evince_setup
    zathura_setup
    fcitx5_setup
    ranger_setup
    w3m_setup
    xclip_setup
    pyenv_setup
    _docker_setup
    vscode_setup
    vscodium_setup
    lua_setup
    nvim_setup
    geul_setup
    chrome_setup
    font_setup
    theme_setup
    mdview_setup
    # rclone_setup
}

setup_targets "$@"
