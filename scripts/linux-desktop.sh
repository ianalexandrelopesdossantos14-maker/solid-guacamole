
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

# Suporte a execução como root ou usuário comum com sudo.
if [[ "$(id -u)" -eq 0 ]]; then
  SUDO=()
else
  command_exists sudo || {
    echo "ERRO: sudo não está instalado."
    exit 1
  }
  SUDO=(sudo)
fi

apt_install() {
  DEBIAN_FRONTEND=noninteractive \
    "${SUDO[@]}" apt-get install -y --no-install-recommends "$@"
}

configure_xstartup() {
  local config

  config="$HOME/.config/tigervnc"
  mkdir -p "$config" "$HOME/.vnc"

  cat > "$config/xstartup" <<'EOF'
#!/bin/sh

unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS

export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=XFCE
export XDG_SESSION_DESKTOP=xfce
export DESKTOP_SESSION=xfce
export XKL_XMODMAP_DISABLE=1

if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- startxfce4
elif command -v dbus-launch >/dev/null 2>&1; then
    exec dbus-launch --exit-with-session startxfce4
else
    exec startxfce4
fi
EOF

  chmod +x "$config/xstartup"

  # Compatibilidade com versões antigas do TigerVNC.
  cp "$config/xstartup" "$HOME/.vnc/xstartup"
  chmod +x "$HOME/.vnc/xstartup"
}

do_install() {
  log "Iniciando instalação do ambiente Linux..."

  log "Atualizando repositórios..."
  "${SUDO[@]}" apt-get update -y ||
    fail "Não foi possível atualizar os repositórios."

  log "Instalando XFCE, VNC e dependências..."

  CORE_PACKAGES=(
    xfce4
    xfce4-terminal
    dbus
    dbus-daemon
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
    python3
  )

  apt_install "${CORE_PACKAGES[@]}" || {
    log "Tentando corrigir dependências..."
    "${SUDO[@]}" apt-get --fix-broken install -y || true
    "${SUDO[@]}" apt-get update -y || true
    apt_install "${CORE_PACKAGES[@]}" ||
      fail "Falha na instalação dos pacotes essenciais."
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
    apt_install "$package" ||
      log "Aviso: não foi possível instalar $package."
  done

  log "Configurando idioma..."

  "${SUDO[@]}" sed -i \
    's/^# *pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' \
    /etc/locale.gen 2>/dev/null || true

  "${SUDO[@]}" locale-gen pt_BR.UTF-8 2>/dev/null || true

  log "Configurando diretórios e sessão gráfica..."

  mkdir -p "$HOME/Desktop"
  configure_xstartup

  log "Verificando TigerVNC..."

  if ! command_exists tigervncserver; then
    fail "Comando tigervncserver não encontrado."
  fi

  if ! command_exists startxfce4; then
    fail "Comando startxfce4 não encontrado."
  fi

  if ! command_exists dbus-run-session &&
     ! command_exists dbus-launch; then
    fail "Não foi encontrado um iniciador de sessão D-Bus."
  fi

  log "Instalação concluída."
}

vnc_is_running() {
  tigervncserver -list 2>/dev/null |
    grep -Fq "$DISPLAY_NUM"
}

wait_for_vnc() {
  log "Aguardando VNC na porta $VNC_PORT..."

  for attempt in $(seq 1 30); do
    if command_exists python3 &&
       python3 -c "
import socket
s = socket.socket()
s.settimeout(1)
s.connect(('127.0.0.1', $VNC_PORT))
s.close()
" 2>/dev/null; then
      log "VNC está respondendo."
      return 0
    fi

    sleep 2
  done

  log "Últimas mensagens do log VNC:"
  find "$HOME/.config/tigervnc" "$HOME/.vnc" \
    -maxdepth 1 -type f -name '*.log' \
    -exec tail -n 40 {} \; 2>/dev/null || true

  fail "VNC não respondeu na porta $VNC_PORT."
}

do_start() {
  log "Preparando ambiente gráfico..."

  command_exists tigervncserver ||
    fail "TigerVNC não está instalado."

  command_exists startxfce4 ||
    fail "XFCE não está instalado."

  configure_xstartup

  export DISPLAY="$DISPLAY_NUM"
  export XDG_SESSION_TYPE=x11
  export XDG_CURRENT_DESKTOP=XFCE

  if vnc_is_running; then
    log "Já existe uma sessão VNC. Encerrando para reiniciar..."

    tigervncserver -kill "$DISPLAY_NUM" ||
      log "Aviso: não foi possível encerrar a sessão anterior."

    sleep 2
  fi

  log "Iniciando TigerVNC com XFCE..."

  tigervncserver "$DISPLAY_NUM" \
    -geometry "$VNC_RESOLUTION" \
    -depth "$VNC_DEPTH" \
    -localhost yes \
    -SecurityTypes None \
    -AlwaysShared ||
    fail "TigerVNC não conseguiu iniciar a sessão."

  wait_for_vnc

  sleep 5

  log "Verificando sessão XFCE..."

  if pgrep -u "$(id -u)" -f 'xfce4-session' >/dev/null; then
    log "Sessão XFCE encontrada."
  else
    log "AVISO: processo xfce4-session não encontrado."
    log "Verifique os logs de inicialização."
    find "$HOME/.config/tigervnc" "$HOME/.vnc" \
      -maxdepth 1 -type f -name '*.log' \
      -exec tail -n 50 {} \; 2>/dev/null || true

    fail "A sessão XFCE não permaneceu em execução."
  fi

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

  log "Desktop Linux iniciado."
}

do_status() {
  echo "Estado do PC TEMPORÁRIO"
  echo

  if vnc_is_running; then
    echo "VNC: em execução"
  else
    echo "VNC: parado"
  fi

  if pgrep -u "$(id -u)" -f 'xfce4-session' >/dev/null; then
    echo "XFCE: em execução"
  else
    echo "XFCE: parado"
  fi

  echo
  echo "Logs: $HOME/.config/tigervnc"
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
