#!/usr/bin/env bash
# =============================================================================
# Efemero - adaptacao Ubuntu do Termux Desktop (ayush0x1/termux-desktop)
# Base visual: Openbox + Polybar + Alacritty + PCManFM + Rofi + Firefox.
# Mantem a interface esperada pelo workflow atual:
#   linux-desktop.sh install|start|status|stop|resize 1600x900
# Variaveis: EFEMERO_STATE, EFEMERO_WIDTH, EFEMERO_HEIGHT,
# EFEMERO_VNC_PORT, EFEMERO_DISPLAY, PASS ou SECRET, D.
# =============================================================================

set -Eeuo pipefail

S=${EFEMERO_STATE:-/tmp/efemero}
D=${D:-/tmp/pc-diag.log}
W=${EFEMERO_WIDTH:-1280}
H=${EFEMERO_HEIGHT:-720}
VNC_PORT=${EFEMERO_VNC_PORT:-5901}
DISPLAY_NUM=${EFEMERO_DISPLAY:-:1}
DISPLAY_SOCKET="/tmp/.X11-unix/X${DISPLAY_NUM#:}"
VNC_PASS_FILE="${HOME}/.vnc/passwd"
PASS="${PASS:-${SECRET:-}}"
export PASS

export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
mkdir -p "$S"
touch "$D"

stage() { echo "etapa: $1" | tee -a "$D"; }
warn()  { echo "AVISO: $1" | tee -a "$D"; }
fail()  { echo "ERRO: $1" | tee -a "$D"; exit 1; }
log()   { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$S/desktop.log"; }

sanitize() {
  local value
  value=$(tr '\n\r' '  ' | tr -cd '[:print:]' | cut -c1-"${1:-180}")
  if [ -n "${PASS:-}" ]; then value=${value//"$PASS"/'[oculto]'}; fi
  printf '%s' "$value"
}

tail_sanitize() { tail -n "${2:-6}" "$1" 2>/dev/null | sanitize "${3:-180}"; }

need_root_or_sudo() {
  command -v sudo >/dev/null 2>&1 || fail "sudo nao esta instalado"
  sudo -v || fail "nao foi possivel obter permissao sudo"
}

have_package() {
  apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ { if ($2 != "(none)") ok=1 } END { exit !ok }'
}

check_dimensions() {
  [[ "$W" =~ ^[0-9]+$ ]] || fail "largura invalida: $W"
  [[ "$H" =~ ^[0-9]+$ ]] || fail "altura invalida: $H"
  (( W >= 640 && W <= 3840 )) || fail "largura deve estar entre 640 e 3840"
  (( H >= 480 && H <= 2160 )) || fail "altura deve estar entre 480 e 2160"
}

find_vnc_password_tool() {
  command -v tigervncpasswd 2>/dev/null || command -v vncpasswd 2>/dev/null || return 1
}

write_vnc_password() {
  local tool VNC_PASSWORD
  [ -n "${PASS:-}" ] || fail "variavel PASS/SECRET nao foi definida"
  tool=$(find_vnc_password_tool) || fail "tigervncpasswd/vncpasswd nao encontrado"
  mkdir -p "$HOME/.vnc"
  chmod 700 "$HOME/.vnc"
  VNC_PASSWORD="${PASS:0:8}"
  [ -n "$VNC_PASSWORD" ] || fail "senha VNC ficou vazia"
  echo "::add-mask::$VNC_PASSWORD"
  printf '%s\n' "$VNC_PASSWORD" | "$tool" -f > "$VNC_PASS_FILE" 2>"$S/vncpasswd.log" ||
    fail "nao foi possivel criar a senha VNC: $(tail_sanitize "$S/vncpasswd.log" 4 140)"
  [ -s "$VNC_PASS_FILE" ] || fail "arquivo de senha VNC ficou vazio"
  chmod 600 "$VNC_PASS_FILE"
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf 'VNC_PASSWORD=%s\n' "$VNC_PASSWORD" >> "$GITHUB_ENV" || fail "nao foi possivel exportar VNC_PASSWORD"
  fi
  export VNC_PASSWORD
}

install_packages() {
  need_root_or_sudo
  stage "atualizando lista de pacotes"
  sudo apt-get update -y >"$S/apt-update.log" 2>&1 ||
    fail "apt update falhou: $(tail_sanitize "$S/apt-update.log" 6 180)"

  # Pacotes que formam o desktop original: Openbox, Polybar e utilitarios.
  local required=(
    tigervnc-standalone-server tigervnc-common tigervnc-tools
    openbox polybar alacritty feh xcompmgr pcmanfm rofi
    dbus-x11 xauth x11-xserver-utils x11-xkb-utils x11-utils
    python3 python3-tk curl ca-certificates wget unzip zip git
    fonts-noto-core fonts-dejavu-core
  )
  local optional=(
    firefox geany neofetch jp2a cowsay obconf fonts-noto-color-emoji
    papirus-icon-theme numlockx pavucontrol pulseaudio-utils
    xdotool imagemagick jq locales
  )
  local packages=() p

  for p in "${required[@]}"; do
    have_package "$p" || fail "pacote obrigatorio indisponivel no Ubuntu: $p"
    packages+=("$p")
  done

  stage "instalando ${#packages[@]} pacotes obrigatorios do desktop Openbox"
  sudo apt-get install -y --no-install-recommends "${packages[@]}" >"$S/apt-install.log" 2>&1 ||
    fail "instalacao falhou: $(tail_sanitize "$S/apt-install.log" 8 180)"

  for p in "${optional[@]}"; do
    if have_package "$p"; then
      if ! sudo apt-get install -y --no-install-recommends "$p" >>"$S/apt-optional.log" 2>&1; then
        warn "nao foi possivel instalar pacote opcional: $p"
      fi
    else
      warn "pacote opcional indisponivel: $p"
    fi
  done

  local bin
  for bin in Xvnc openbox-session openbox polybar alacritty pcmanfm rofi; do
    command -v "$bin" >/dev/null 2>&1 || fail "executavel ausente depois da instalacao: $bin"
  done

  if [ -f /etc/locale.gen ] && command -v locale-gen >/dev/null 2>&1; then
    sudo sed -i 's/^[# ]*pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' /etc/locale.gen || true
    sudo locale-gen pt_BR.UTF-8 >/dev/null 2>&1 || warn "nao foi possivel gerar pt_BR.UTF-8"
  fi
  sudo ln -sf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime 2>/dev/null || true
  configure_termux_style
  stage "instalacao Openbox + Polybar concluida"
}

configure_termux_style() {
  mkdir -p "$HOME/.config/openbox" "$HOME/.config/polybar" "$HOME/.themes/Prismatic-Night/openbox-3"
  mkdir -p "$HOME/Desktop" "$HOME/Downloads" "$HOME/Documents" "$HOME/Pictures" "$HOME/Videos" "$HOME/Projects" "$HOME/Public"

  # Tema escuro leve de fallback para a identidade visual Prismatic-Night.
  cat > "$HOME/.themes/Prismatic-Night/openbox-3/themerc" <<'THEME'
border.width: 2
border.color: #7652c8
window.active.title.bg: flat solid
window.active.title.bg.color: #171426
window.active.label.text.color: #f4f0ff
window.active.button.unpressed.bg: flat solid
window.active.button.unpressed.bg.color: #171426
window.inactive.title.bg: flat solid
window.inactive.title.bg.color: #242038
window.inactive.label.text.color: #bdb6d7
window.inactive.button.unpressed.bg: flat solid
window.inactive.button.unpressed.bg.color: #242038
menu.items.bg: flat solid
menu.items.bg.color: #171426
menu.items.text.color: #eeeaff
menu.items.active.bg: flat solid
menu.items.active.bg.color: #6841b8
menu.items.active.text.color: #ffffff
menu.border.color: #7652c8
menu.border.width: 1
osd.bg: flat solid
osd.bg.color: #171426
osd.label.text.color: #ffffff
THEME

  if [ ! -f "$HOME/.config/openbox/rc.xml" ] && [ -f /etc/xdg/openbox/rc.xml ]; then
    cp /etc/xdg/openbox/rc.xml "$HOME/.config/openbox/rc.xml"
  fi
  if [ -f "$HOME/.config/openbox/rc.xml" ]; then
    sed -i '/<theme>/,/<\/theme>/ s|<name>.*</name>|<name>Prismatic-Night</name>|' "$HOME/.config/openbox/rc.xml" || true
  fi

  cat > "$HOME/.config/polybar/config.ini" <<'POLYBAR'
[colors]
background = #e8171426
background-alt = #332d4a
foreground = #f4f0ff
primary = #a78bfa
secondary = #60a5fa
alert = #fb7185

[bar/main]
width = 100%
height = 28
radius = 0
fixed-center = true
background = ${colors.background}
foreground = ${colors.foreground}
line-size = 2
border-size = 0
padding-left = 2
padding-right = 2
module-margin = 1
font-0 = Noto Sans:size=9;2
modules-left = xworkspaces
modules-center = date
modules-right = cpu memory
tray-position = right
tray-padding = 2
cursor-click = pointer

[module/xworkspaces]
type = internal/xworkspaces
label-active = %name%
label-active-background = ${colors.background-alt}
label-active-underline = ${colors.primary}
label-active-padding = 2
label-occupied = %name%
label-occupied-padding = 2
label-empty = %name%
label-empty-foreground = #77718d
label-empty-padding = 2

[module/cpu]
type = internal/cpu
interval = 3
format-prefix = "CPU "
format-prefix-foreground = ${colors.primary}
label = %percentage:2%%

[module/memory]
type = internal/memory
interval = 3
format-prefix = "RAM "
format-prefix-foreground = ${colors.secondary}
label = %percentage_used:2%%

[module/date]
type = internal/date
interval = 5
date = %d/%m/%Y%
time = %H:%M
label = %date%  %time%
label-foreground = ${colors.foreground}
POLYBAR

  # Atalho de menu e terminal no Openbox.
  if [ -f "$HOME/.config/openbox/rc.xml" ]; then
    : # Preserva os atalhos existentes do arquivo padrao do Openbox.
  fi

  # Wallpaper padrao escuro; feh substitui por imagem local se existir.
  if command -v firefox >/dev/null 2>&1; then
    mkdir -p "$HOME/.mozilla/firefox"
  fi
}

stop_desktop() {
  stage "encerrando desktop anterior"
  if [ -s "$S/session.pid" ]; then
    local pid
    pid=$(cat "$S/session.pid" 2>/dev/null || true)
    if [[ "$pid" =~ ^[0-9]+$ ]]; then
      kill -- -"$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true
    fi
  fi
  if [ -s "$S/xvnc.pid" ]; then
    local xpid
    xpid=$(cat "$S/xvnc.pid" 2>/dev/null || true)
    [[ "$xpid" =~ ^[0-9]+$ ]] && kill "$xpid" 2>/dev/null || true
  fi
  pkill -u "$(id -u)" -f "Xvnc ${DISPLAY_NUM}" 2>/dev/null || true
  pkill -u "$(id -u)" -x openbox 2>/dev/null || true
  pkill -u "$(id -u)" -x polybar 2>/dev/null || true
  pkill -u "$(id -u)" -x xcompmgr 2>/dev/null || true
  sleep 1
  rm -f "$S/xvnc.pid" "$S/session.pid" "$S/ready"
}

prepare_environment() {
  export DISPLAY="$DISPLAY_NUM"
  export XDG_SESSION_TYPE=x11
  export XDG_CURRENT_DESKTOP=Openbox
  export XDG_SESSION_DESKTOP=openbox
  export LANG=pt_BR.UTF-8
  export LANGUAGE=pt_BR:pt:en
  export TZ=America/Sao_Paulo
  export GDK_BACKEND=x11
  export QT_QPA_PLATFORM=xcb
  export MOZ_ENABLE_WAYLAND=0
  export NO_AT_BRIDGE=1
  export XDG_RUNTIME_DIR="/tmp/runtime-$(id -u)"
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
}

wait_for_port() {
  local i
  for i in $(seq 1 30); do
    if python3 - "$VNC_PORT" <<'PY'
import socket,sys
s=socket.socket(); s.settimeout(1)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
    sys.exit(0)
except Exception:
    sys.exit(1)
finally:
    s.close()
PY
    then return 0; fi
    sleep 1
  done
  return 1
}

write_session_launcher() {
  cat > "$S/session.sh" <<'SESSION'
#!/usr/bin/env bash
set -e
export DISPLAY="${DISPLAY_NUM:-:1}"
export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=Openbox
export XDG_SESSION_DESKTOP=openbox
export LANG=pt_BR.UTF-8
export LANGUAGE=pt_BR:pt:en
export TZ=America/Sao_Paulo
export GDK_BACKEND=x11
export QT_QPA_PLATFORM=xcb
export MOZ_ENABLE_WAYLAND=0
export NO_AT_BRIDGE=1
export XDG_RUNTIME_DIR="/tmp/runtime-$(id -u)"
mkdir -p "$XDG_RUNTIME_DIR" "$HOME/.config/openbox" "$HOME/.config/polybar"
chmod 700 "$XDG_RUNTIME_DIR"
xsetroot -solid '#171426' 2>/dev/null || true
setxkbmap -layout br -model abnt2 2>/dev/null || setxkbmap -layout br 2>/dev/null || true
if command -v feh >/dev/null 2>&1; then
  WALL=$(find /usr/share/backgrounds "$HOME/Pictures" -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' \) 2>/dev/null | head -1 || true)
  [ -n "$WALL" ] && feh --bg-fill "$WALL" >/dev/null 2>&1 || true
fi
if command -v xcompmgr >/dev/null 2>&1; then xcompmgr -c -f >/tmp/efemero-xcompmgr.log 2>&1 & fi
if command -v polybar >/dev/null 2>&1; then
  (sleep 1; polybar main -c "$HOME/.config/polybar/config.ini" >/tmp/efemero-polybar.log 2>&1) &
fi
exec dbus-launch --exit-with-session openbox-session
SESSION
  chmod +x "$S/session.sh"
}

wait_for_desktop() {
  local i
  for i in $(seq 1 45); do
    if pgrep -u "$(id -u)" -x openbox >/dev/null 2>&1; then return 0; fi
    if [ -s "$S/session.pid" ] && ! kill -0 "$(cat "$S/session.pid")" 2>/dev/null; then break; fi
    sleep 1
  done
  return 1
}

start_desktop() {
  check_dimensions
  need_root_or_sudo
  command -v Xvnc >/dev/null 2>&1 || fail "Xvnc nao instalado; execute install"
  command -v openbox-session >/dev/null 2>&1 || fail "Openbox nao instalado; execute install"
  command -v polybar >/dev/null 2>&1 || fail "Polybar nao instalado; execute install"
  write_vnc_password
  stop_desktop
  prepare_environment
  configure_termux_style
  write_session_launcher

  stage "iniciando Xvnc ${W}x${H} na porta ${VNC_PORT}"
  nohup Xvnc "$DISPLAY_NUM" -geometry "${W}x${H}" -depth 24 \
    -rfbport "$VNC_PORT" -SecurityTypes VncAuth -rfbauth "$VNC_PASS_FILE" \
    -AlwaysShared >"$S/xvnc.log" 2>&1 &
  echo $! > "$S/xvnc.pid"

  local i
  for i in $(seq 1 30); do
    [ -S "$DISPLAY_SOCKET" ] && break
    if ! kill -0 "$(cat "$S/xvnc.pid")" 2>/dev/null; then
      fail "Xvnc encerrou: $(tail_sanitize "$S/xvnc.log" 8 180)"
    fi
    sleep 1
  done
  [ -S "$DISPLAY_SOCKET" ] || fail "Xvnc nao criou socket X11: $(tail_sanitize "$S/xvnc.log" 5 160)"
  wait_for_port || fail "porta VNC ${VNC_PORT} nao abriu: $(tail_sanitize "$S/xvnc.log" 5 160)"

  stage "iniciando Openbox + Polybar"
  if command -v setsid >/dev/null 2>&1; then
    nohup setsid env DISPLAY_NUM="$DISPLAY_NUM" bash "$S/session.sh" >"$S/session.log" 2>&1 &
  else
    nohup env DISPLAY_NUM="$DISPLAY_NUM" bash "$S/session.sh" >"$S/session.log" 2>&1 &
  fi
  echo $! > "$S/session.pid"
  wait_for_desktop || fail "Openbox nao ficou pronto: $(tail_sanitize "$S/session.log" 8 180)"

  printf '%s\n' "$W" > "$S/width"
  printf '%s\n' "$H" > "$S/height"
  date +%s > "$S/started-at"
  touch "$S/ready"
  stage "desktop Openbox pronto; VNC autenticado por senha individual"
  echo "OK: Termux Desktop adaptado (Openbox + Polybar, ${W}x${H}, porta ${VNC_PORT})" | tee -a "$D"
}

desktop_status() {
  local ok=1
  echo "Efemero Linux status"
  if [ -s "$S/xvnc.pid" ] && kill -0 "$(cat "$S/xvnc.pid")" 2>/dev/null; then echo "Xvnc=running"; else echo "Xvnc=stopped"; ok=0; fi
  if pgrep -u "$(id -u)" -x openbox >/dev/null 2>&1; then echo "Openbox=running"; else echo "Openbox=stopped"; ok=0; fi
  if pgrep -u "$(id -u)" -x polybar >/dev/null 2>&1; then echo "Polybar=running"; else echo "Polybar=stopped"; fi
  if [ -s "$S/ready" ]; then echo "Ready=yes"; else echo "Ready=no"; ok=0; fi
  return "$((1-ok))"
}

resize_desktop() {
  local size=${1:-}
  [[ "$size" =~ ^([0-9]{3,4})x([0-9]{3,4})$ ]] || fail "use: $0 resize 1600x900"
  W=${BASH_REMATCH[1]}; H=${BASH_REMATCH[2]}
  check_dimensions
  if command -v xrandr >/dev/null 2>&1 && DISPLAY="$DISPLAY_NUM" xrandr --fb "${W}x${H}" 2>/dev/null; then
    printf '%s\n' "$W" > "$S/width"; printf '%s\n' "$H" > "$S/height"
    stage "resolucao alterada para ${W}x${H}"; return 0
  fi
  fail "nao foi possivel redimensionar; este servidor Xvnc pode exigir reinicio"
}

case "${1:-}" in
  install) install_packages ;;
  start) start_desktop ;;
  status) desktop_status ;;
  stop) stop_desktop; stage "desktop encerrado" ;;
  resize) resize_desktop "${2:-}" ;;
  *) echo "Uso: $0 {install|start|status|stop|resize LARGURAxALTURA}" >&2; exit 2 ;;
esac
