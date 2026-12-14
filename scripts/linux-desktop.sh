
#!/usr/bin/env bash
# =============================================================================
# Efemero - Linux desktop: Ubuntu 26.04 + KDE Plasma 6 (X11) + TigerVNC
#
# Comandos:
#   linux-desktop.sh install
#   linux-desktop.sh start
#   linux-desktop.sh status
#   linux-desktop.sh stop
#   linux-desktop.sh resize 1600x900
#
# Variaveis:
#   EFEMERO_STATE       diretorio de estado (padrao: /tmp/efemero)
#   EFEMERO_WIDTH       largura (padrao: 1280)
#   EFEMERO_HEIGHT      altura (padrao: 720)
#   EFEMERO_VNC_PORT    porta VNC (padrao: 5901)
#   PASS                senha VNC individual
#   SECRET              alternativa compativel com o workflow
#   D                   arquivo de diagnostico
# =============================================================================

set -uo pipefail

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

need_root_or_sudo() {
  command -v sudo >/dev/null 2>&1 || fail "sudo nao esta instalado"
  sudo -v || fail "nao foi possivel obter permissao sudo"
}

have_package() {
  apt-cache policy "$1" 2>/dev/null |
    awk '/Candidate:/ { if ($2 != "(none)") ok=1 }
         END { exit !ok }'
}

sanitize() {
  local value
  value=$(tr '\n\r' '  ' | tr -cd '[:print:]' | cut -c1-"${1:-180}")
  if [ -n "${PASS:-}" ]; then value=${value//"$PASS"/'[oculto]'}; fi
  printf '%s' "$value"
}

tail_sanitize() {
  tail -n "${2:-5}" "$1" 2>/dev/null | sanitize "${3:-180}"
}

check_dimensions() {
  [[ "$W" =~ ^[0-9]+$ ]] || fail "largura invalida: $W"
  [[ "$H" =~ ^[0-9]+$ ]] || fail "altura invalida: $H"
  (( W >= 640 && W <= 3840 )) || fail "largura deve estar entre 640 e 3840"
  (( H >= 480 && H <= 2160 )) || fail "altura deve estar entre 480 e 2160"
}

find_vnc_password_tool() {
  if command -v tigervncpasswd >/dev/null 2>&1; then
    command -v tigervncpasswd
  elif command -v vncpasswd >/dev/null 2>&1; then
    command -v vncpasswd
  else
    return 1
  fi
}

write_vnc_password() {
  local tool VNC_PASSWORD
  [ -n "${PASS:-}" ] || fail "variavel PASS/SECRET nao foi definida"

  tool=$(find_vnc_password_tool) ||
    fail "tigervncpasswd/vncpasswd nao encontrado"

  mkdir -p "$HOME/.vnc"
  chmod 700 "$HOME/.vnc"

  # TigerVNC considera somente os primeiros 8 bytes da senha.
  VNC_PASSWORD="${PASS:0:8}"

  [ -n "$VNC_PASSWORD" ] || fail "senha VNC ficou vazia"

  echo "::add-mask::$VNC_PASSWORD"

  if ! printf '%s\n' "$VNC_PASSWORD" |
    "$tool" -f > "$VNC_PASS_FILE" 2>"$S/vncpasswd.log"; then
    fail "nao foi possivel criar a senha VNC: $(tail_sanitize "$S/vncpasswd.log" 3 140)"
  fi

  [ -s "$VNC_PASS_FILE" ] ||
    fail "arquivo de senha VNC ficou vazio"

  chmod 600 "$VNC_PASS_FILE"

  # Disponibiliza a MESMA senha usada pelo TigerVNC nas proximas etapas.
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf 'VNC_PASSWORD=%s\n' "$VNC_PASSWORD" >> "$GITHUB_ENV" ||
      fail "nao foi possivel exportar VNC_PASSWORD para o GitHub Actions"
  fi

  export VNC_PASSWORD
}

install_packages() {
  need_root_or_sudo

  stage "atualizando lista de pacotes"
  sudo apt-get update -y >"$S/apt-update.log" 2>&1 ||
    fail "apt update falhou: $(tail_sanitize "$S/apt-update.log" 5 180)"

  local required=(
    tigervnc-standalone-server
    tigervnc-common
    tigervnc-tools
    dbus-x11
    xauth
    x11-xserver-utils
    x11-utils
    plasma-workspace
    plasma-desktop
    kwin-x11
    dolphin
    konsole
    python3
    curl
    ca-certificates
    fonts-noto-core
    locales
  )

  local optional=(
    plasma-session-x11
    systemsettings
    kate
    ark
    spectacle
    htop
    kde-cli-tools
    kio-extras
    polkit-kde-agent-1
    breeze
    breeze-icon-theme
    papirus-icon-theme
    libgl1-mesa-dri
    xdotool
    imagemagick
    xdg-utils
    xdg-user-dirs
    net-tools
    dnsutils
    iputils-ping
    traceroute
    wget
    jq
    fonts-noto-color-emoji
    language-pack-pt-base
  )

  local packages=() p

  for p in "${required[@]}"; do
    have_package "$p" || fail "pacote obrigatorio indisponivel: $p"
    packages+=("$p")
  done

  for p in "${optional[@]}"; do
    if have_package "$p"; then
      packages+=("$p")
    else
      warn "pacote opcional indisponivel: $p"
    fi
  done

  stage "instalando ${#packages[@]} pacotes"
  sudo apt-get install -y --no-install-recommends "${packages[@]}" \
    >"$S/apt-install.log" 2>&1 ||
    fail "instalacao falhou: $(tail_sanitize "$S/apt-install.log" 7 180)"

  local bin
  for bin in Xvnc startplasma-x11 plasmashell kwin_x11; do
    command -v "$bin" >/dev/null 2>&1 ||
      fail "executavel ausente depois da instalacao: $bin"
  done

  if [ -f /etc/locale.gen ]; then
    sudo sed -i 's/^[# ]*pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' /etc/locale.gen || true
    sudo locale-gen pt_BR.UTF-8 >/dev/null 2>&1 ||
      warn "nao foi possivel gerar pt_BR.UTF-8"
  fi

  sudo ln -sf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime 2>/dev/null || true

  stage "instalacao concluida"
}

stop_desktop() {
  stage "encerrando desktop anterior"

  if [ -s "$S/xvnc.pid" ]; then
    kill "$(cat "$S/xvnc.pid")" 2>/dev/null || true
  fi

  if [ -s "$S/session.pid" ]; then
    kill "$(cat "$S/session.pid")" 2>/dev/null || true
  fi

  pkill -u "$(id -u)" -f "Xvnc ${DISPLAY_NUM}" 2>/dev/null || true
  pkill -u "$(id -u)" -f "startplasma-x11" 2>/dev/null || true
  pkill -u "$(id -u)" -f "plasmashell" 2>/dev/null || true
  pkill -u "$(id -u)" -f "kwin_x11" 2>/dev/null || true

  sleep 1
  rm -f "$S/xvnc.pid" "$S/session.pid" "$S/ready"
}

prepare_environment() {
  export DISPLAY="$DISPLAY_NUM"
  export XDG_SESSION_TYPE=x11
  export XDG_CURRENT_DESKTOP=KDE
  export XDG_SESSION_DESKTOP=KDE
  export KDE_FULL_SESSION=true
  export KDE_SESSION_VERSION=6
  export LANG=pt_BR.UTF-8
  export LANGUAGE=pt_BR:pt:en
  export TZ=America/Sao_Paulo
  export QT_QPA_PLATFORM=xcb
  export QT_QUICK_BACKEND=software
  export QT_XCB_GL_INTEGRATION=none
  export LIBGL_ALWAYS_SOFTWARE=1
  export KWIN_COMPOSE=N
  export GDK_BACKEND=x11
  export MOZ_ENABLE_WAYLAND=0
  export NO_AT_BRIDGE=1
  export XDG_RUNTIME_DIR="/tmp/runtime-$(id -u)"

  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
}

configure_plasma() {
  mkdir -p "$HOME/.config" "$HOME/Desktop" "$HOME/Downloads" \
    "$HOME/Documents" "$HOME/Imagens" "$HOME/Documentos"

  if command -v kwriteconfig6 >/dev/null 2>&1; then
    kwriteconfig6 --file kwinrc --group Compositing --key Enabled false || true
    kwriteconfig6 --file kwinrc --group Compositing --key Backend QPainter || true
    kwriteconfig6 --file kdeglobals --group KDE --key AnimationDurationFactor 0 || true
    kwriteconfig6 --file baloofilerc --group "Basic Settings" --key Indexing-Enabled false || true
    kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false || true
    kwriteconfig6 --file startkderc --group General --key systemdBoot false || true
  fi
}

wait_for_port() {
  local i

  for i in $(seq 1 30); do
    if python3 - "$VNC_PORT" <<'PY'
import socket,sys
s=socket.socket()
s.settimeout(1)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
    sys.exit(0)
except Exception:
    sys.exit(1)
finally:
    s.close()
PY
    then
      return 0
    fi

    sleep 1
  done

  return 1
}

wait_for_desktop() {
  local i

  for i in $(seq 1 90); do
    if pgrep -u "$(id -u)" -x kwin_x11 >/dev/null 2>&1 &&
       pgrep -u "$(id -u)" -x plasmashell >/dev/null 2>&1; then
      return 0
    fi

    if [ -s "$S/session.pid" ] &&
       ! kill -0 "$(cat "$S/session.pid")" 2>/dev/null; then
      break
    fi

    sleep 1
  done

  return 1
}

start_desktop() {
  check_dimensions
  need_root_or_sudo

  command -v Xvnc >/dev/null 2>&1 ||
    fail "Xvnc nao instalado; execute install"

  command -v startplasma-x11 >/dev/null 2>&1 ||
    fail "KDE Plasma X11 nao instalado; execute install"

  write_vnc_password
  stop_desktop
  prepare_environment
  configure_plasma

  stage "iniciando Xvnc ${W}x${H} na porta ${VNC_PORT}"

  nohup Xvnc "$DISPLAY_NUM" \
    -geometry "${W}x${H}" \
    -depth 24 \
    -rfbport "$VNC_PORT" \
    -SecurityTypes VncAuth \
    -rfbauth "$VNC_PASS_FILE" \
    -AlwaysShared \
    >"$S/xvnc.log" 2>&1 &

  echo $! > "$S/xvnc.pid"

  local i

  for i in $(seq 1 30); do
    if [ -S "$DISPLAY_SOCKET" ]; then
      break
    fi

    if ! kill -0 "$(cat "$S/xvnc.pid")" 2>/dev/null; then
      fail "Xvnc encerrou: $(tail_sanitize "$S/xvnc.log" 8 180)"
    fi

    sleep 1
  done

  [ -S "$DISPLAY_SOCKET" ] ||
    fail "Xvnc nao criou o socket X11: $(tail_sanitize "$S/xvnc.log" 5 160)"

  wait_for_port ||
    fail "porta VNC ${VNC_PORT} nao abriu: $(tail_sanitize "$S/xvnc.log" 5 160)"

  export DISPLAY="$DISPLAY_NUM"

  xsetroot -solid '#12385c' 2>/dev/null || true
  setxkbmap -layout br -model abnt2 2>/dev/null || true

  stage "iniciando KDE Plasma 6 (X11, renderizacao por software)"

  nohup dbus-launch --exit-with-session startplasma-x11 \
    >"$S/plasma.log" 2>&1 &

  echo $! > "$S/session.pid"

  wait_for_desktop ||
    fail "KDE nao ficou pronto: $(tail_sanitize "$S/plasma.log" 8 180)"

  printf '%s\n' "$W" > "$S/width"
  printf '%s\n' "$H" > "$S/height"
  date +%s > "$S/started-at"
  touch "$S/ready"

  stage "KDE pronto; VNC autenticado por senha individual"
  echo "OK: desktop Linux pronto (${W}x${H}, porta ${VNC_PORT})" | tee -a "$D"
}

desktop_status() {
  local ok=1

  echo "Efemero Linux status"

  if [ -s "$S/xvnc.pid" ] &&
     kill -0 "$(cat "$S/xvnc.pid")" 2>/dev/null; then
    echo "Xvnc=running"
  else
    echo "Xvnc=stopped"
    ok=0
  fi

  if pgrep -u "$(id -u)" -x plasmashell >/dev/null 2>&1; then
    echo "Plasma=running"
  else
    echo "Plasma=stopped"
    ok=0
  fi

  if [ -s "$S/ready" ]; then
    echo "Ready=yes"
  else
    echo "Ready=no"
    ok=0
  fi

  return "$((1-ok))"
}

resize_desktop() {
  local size=${1:-}

  [[ "$size" =~ ^([0-9]{3,4})x([0-9]{3,4})$ ]] ||
    fail "use: linux-desktop.sh resize 1600x900"

  W=${BASH_REMATCH[1]}
  H=${BASH_REMATCH[2]}

  check_dimensions

  if command -v xrandr >/dev/null 2>&1; then
    DISPLAY="$DISPLAY_NUM" xrandr --fb "${W}x${H}" 2>/dev/null &&
      {
        printf '%s\n' "$W" > "$S/width"
        printf '%s\n' "$H" > "$S/height"
        stage "resolucao alterada para ${W}x${H}"
        return 0
      }
  fi

  fail "nao foi possivel redimensionar; este servidor Xvnc pode exigir reinicio"
}

case "${1:-}" in
  install)
    install_packages
    ;;
  start)
    start_desktop
    ;;
  status)
    desktop_status
    ;;
  stop)
    stop_desktop
    stage "desktop encerrado"
    ;;
  resize)
    resize_desktop "${2:-}"
    ;;
  *)
    echo "Uso: $0 {install|start|status|stop|resize LARGURAxALTURA}" >&2
    exit 2
    ;;
esac
