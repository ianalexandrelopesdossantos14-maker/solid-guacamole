
#!/usr/bin/env bash
set -Eeuo pipefail

DISPLAY_NUM="${DISPLAY_NUM:-:1}"
VNC_PORT="${VNC_PORT:-5901}"
VNC_RESOLUTION="${VNC_RESOLUTION:-1280x800}"
VNC_DEPTH="${VNC_DEPTH:-24}"
WORK_DIR="${WORK_DIR:-$HOME/.pc-temporario}"
LOG_DIR="$WORK_DIR/logs"

mkdir -p "$LOG_DIR"

log() {
  echo "[$(date '+%H:%M:%S')] $*"
}

fail() {
  log "ERRO: $*"
  exit 1
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

apt_install() {
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    --no-install-recommends "$@"
}

do_install() {
  log "Iniciando instalação do ambiente Linux..."

  if [[ "$(id -u)" -ne 0 ]]; then
    if command_exists sudo; then
      SUDO="sudo"
    else
      fail "Execute como root ou instale sudo."
    fi
  else
    SUDO=""
  fi

  log "Atualizando lista de pacotes..."

  $SUDO apt-get update -y || {
    log "Primeira atualização falhou. Tentando novamente..."
    sleep 3
    $SUDO apt-get update -y || fail "Não foi possível atualizar os repositórios."
  }

  log "Instalando dependências principais..."

  CORE_PACKAGES=(
    xfce4
    xfce4-terminal
    dbus-x11
    tigervnc-standalone-server
    tigervnc-common
    xauth
    x11-xserver-utils
    xfonts-base
    xterm
    ca-certificates
    curl
    wget
    git
    unzip
    zip
    locales
    fonts-dejavu
    fonts-liberation
    procps
    psmisc
    net-tools
  )

  $SUDO apt_install "${CORE_PACKAGES[@]}" || {
    log "A instalação principal falhou."
    log "Tentando corrigir dependências..."
    $SUDO apt-get --fix-broken install -y || true
    $SUDO apt-get update -y || true
    $SUDO apt_install "${CORE_PACKAGES[@]}" || {
      log "Pacotes que não foram instalados:"
      for package in "${CORE_PACKAGES[@]}"; do
        if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
          grep -q "install ok installed"; then
          echo " - $package"
        fi
      done
      fail "Não foi possível instalar os pacotes essenciais."
    }
  }

  log "Instalando ferramentas opcionais..."

  OPTIONAL_PACKAGES=(
    htop
    nano
    file
    p7zip-full
    ffmpeg
  )

  for package in "${OPTIONAL_PACKAGES[@]}"; do
    $SUDO apt_install "$package" || \
      log "Aviso: pacote opcional $package não foi instalado."
  done

  log "Configurando idioma..."

  $SUDO sed -i 's/^# *pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' \
    /etc/locale.gen 2>/dev/null || true

  $SUDO locale-gen pt_BR.UTF-8 2>/dev/null || true

  log "Configurando navegador..."

  if ! command_exists firefox; then
    $SUDO apt_install firefox || \
      log "Aviso: Firefox não foi instalado."
  fi

  log "Preparando diretórios do ambiente..."

  mkdir -p "$HOME/.vnc"
  mkdir -p "$HOME/.config/xfce4"
  mkdir -p "$HOME/Desktop"

  cat > "$HOME/.vnc/xstartup" <<'EOF'
#!/usr/bin/env bash
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS

export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=XFCE
export XDG_SESSION_DESKTOP=xfce

exec dbus-launch --exit-with-session startxfce4
EOF

  chmod +x "$HOME/.vnc/xstartup"

  log "Verificando instalação do servidor VNC..."

  if ! command_exists Xtigervnc && ! command_exists Xvnc; then
    fail "Servidor TigerVNC não encontrado após a instalação."
  fi

  log "Instalação do Linux concluída."
}

find_vnc_server() {
  if command_exists Xtigervnc; then
    command -v Xtigervnc
  elif command_exists Xvnc; then
    command -v Xvnc
  else
    return 1
  fi
}

xvnc_start() {
  local server
  server="$(find_vnc_server)" || \
    fail "Não foi encontrado Xvnc ou Xtigervnc."

  mkdir -p "$LOG_DIR"
  mkdir -p "$HOME/.vnc"

  log "Iniciando servidor gráfico VNC..."

  if pgrep -f "[X]tigervnc $DISPLAY_NUM" >/dev/null ||
     pgrep -f "[X]vnc $DISPLAY_NUM" >/dev/null; then
    log "Servidor VNC já está em execução."
    return 0
  fi

  "$server" "$DISPLAY_NUM" \
    -geometry "$VNC_RESOLUTION" \
    -depth "$VNC_DEPTH" \
    -rfbport "$VNC_PORT" \
    -localhost yes \
    -SecurityTypes None \
    -AlwaysShared \
    -ac \
    > "$LOG_DIR/vnc.log" 2>&1 &

  echo $! > "$WORK_DIR/vnc.pid"
}

xvnc_wait() {
  log "Aguardando servidor VNC..."

  for attempt in $(seq 1 30); do
    if command_exists nc && nc -z 127.0.0.1 "$VNC_PORT" 2>/dev/null; then
      log "Servidor VNC está respondendo na porta $VNC_PORT."
      return 0
    fi

    if command_exists python3 &&
       python3 -c "import socket; s=socket.socket(); s.settimeout(1); s.connect(('127.0.0.1',$VNC_PORT)); s.close()" 2>/dev/null; then
      log "Servidor VNC está respondendo na porta $VNC_PORT."
      return 0
    fi

    sleep 2
  done

  log "Falha ao iniciar VNC. Últimas mensagens do log:"
  tail -n 60 "$LOG_DIR/vnc.log" 2>/dev/null || true
  fail "Servidor VNC não respondeu na porta $VNC_PORT."
}

banner() {
  echo
  echo "======================================"
  echo "       PC TEMPORÁRIO - LINUX"
  echo "======================================"
  echo "Ambiente: XFCE"
  echo "Display: $DISPLAY_NUM"
  echo "Porta VNC: $VNC_PORT"
  echo "Resolução: $VNC_RESOLUTION"
  echo "======================================"
  echo
}

do_start() {
  log "Preparando inicialização do desktop..."

  if [[ ! -f "$HOME/.vnc/xstartup" ]]; then
    log "Arquivo xstartup ausente. Criando configuração..."
    mkdir -p "$HOME/.vnc"

    cat > "$HOME/.vnc/xstartup" <<'EOF'
#!/usr/bin/env bash
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=XFCE
exec dbus-launch --exit-with-session startxfce4
EOF

    chmod +x "$HOME/.vnc/xstartup"
  fi

  xvnc_start
  xvnc_wait

  export DISPLAY="$DISPLAY_NUM"
  export XDG_SESSION_TYPE=x11
  export XDG_CURRENT_DESKTOP=XFCE

  log "Iniciando área de trabalho XFCE..."

  if ! pgrep -f "[s]tartxfce4" >/dev/null; then
    nohup "$HOME/.vnc/xstartup" \
      > "$LOG_DIR/xfce.log" 2>&1 &
    echo $! > "$WORK_DIR/xfce.pid"
  else
    log "XFCE já está em execução."
  fi

  sleep 5

  log "Verificando processos..."

  pgrep -af 'Xtigervnc|Xvnc|xfce4-session|xfwm4' || true

  log "Verificando porta VNC..."

  if command_exists ss; then
    ss -lntp 2>/dev/null | grep ":$VNC_PORT" || true
  fi

  banner

  log "Desktop Linux iniciado."
}

do_status() {
  echo "Estado do PC TEMPORÁRIO"
  echo

  if pgrep -af 'Xtigervnc|Xvnc' >/dev/null; then
    echo "VNC: em execução"
  else
    echo "VNC: parado"
  fi

  if pgrep -af 'xfce4-session' >/dev/null; then
    echo "XFCE: em execução"
  else
    echo "XFCE: parado"
  fi

  echo
  echo "Logs: $LOG_DIR"
}

case "${1:-}" in
  install)
    do_install
    ;;
  start)
    do_start
    ;;
  status)
    do_status
    ;;
  *)
    echo "Uso: $0 {install|start|status}"
    exit 1
    ;;
esac
