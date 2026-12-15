
#!/usr/bin/env bash
# =============================================================================
# Efemero - Desktop Linux: Ubuntu 26.04 + KDE Plasma 6 (X11) + TigerVNC
#
# Comandos:
# linux-desktop.sh install
# linux-desktop.sh iniciar
# linux-desktop.sh status
# linux-desktop.sh parar
# linux-desktop.sh redimensionar 1600x900
#
# Variáveis:
#EFEMERO_STATE diretório de estado (padrão: /tmp/efemero)
#EFEMERO_WIDTH largura (padrão: 1280)
#EFEMERO_HEIGHT altura (padrão: 720)
#EFEMERO_VNC_PORT porta VNC (padrão: 5901)
# SENHA VNC individual
# SECRET alternativa compatível com o fluxo de trabalho
# D arquivo de diagnóstico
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

SENHA="${SENHA:-${SECRETO:-}}"
export PASS

export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none

mkdir -p "$S"
toque em "$D"

stage() { echo "etapa: $1" | tee -a "$D"; }
avisar() { echo "AVISO: $1" | tee -a "$D"; }
falha() { echo "ERRO: $1" | tee -a "$D"; exit 1; }
log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$S/desktop.log"; }

need_root_or_sudo() {
  comando -v sudo >/dev/null 2>&1 || falha "sudo não está instalado"
  sudo -v || fail "não foi possível obter permissão sudo"
}

have_package() {
  apt-cache policy "$1" 2>/dev/null |
    awk '/Candidato:/ { if ($2 != "(nenhum)") ok=1 }
         FIM { sair !ok }'
}

sanitize() {
  valor local
  valor=$(tr '\n\r' ' ' | tr -cd '[:print:]' | cut -c1-"${1:-180}")
  se [ -n "${PASS:-}" ]; então valor=${valor//"$PASS"/'[oculto]'}; fi
  printf '%s' "$value"
}

tail_sanitize() {
  tail -n "${2:-5}" "$1" 2>/dev/null | sanitize "${3:-180}"
}

verificar_dimensões() {
  [[ "$W" =~ ^[0-9]+$ ]] || falha "largura invalida: $W"
  [[ "$H" =~ ^[0-9]+$ ]] || falha "altura invalida: $H"
  (( W >= 640 && W <= 3840 )) || falhar "largura deve estar entre 640 e 3840"
  (( H >= 480 && H <= 2160 )) || falhar "altura deve estar entre 480 e 2160"
}

find_vnc_password_tool() {
  se o comando -v tigervncpasswd >/dev/null 2>&1; então
    comando -v tigervncpasswd
  elif command -v vncpasswd >/dev/null 2>&1; então
    comando -v vncpasswd
  outro
    retornar 1
  fi
}

write_vnc_password() {
  ferramenta local VNC_PASSWORD
  [ -n "${PASS:-}" ] || fail "variavel PASS/SECRET não foi definido"

  ferramenta=$(find_vnc_password_tool) ||
    falha "tigervncpasswd/vncpasswd não encontrado"

  mkdir -p "$HOME/.vnc"
  chmod 700 "$HOME/.vnc"

  # TigerVNC considera somente os primeiros 8 bytes da senha.
  VNC_PASSWORD="${PASS:0:8}"

  [ -n "$VNC_PASSWORD"] || fail "senha VNC ficou vazia"

  echo "::add-mask::$VNC_PASSWORD"

  se ! printf '%s\n' "$VNC_PASSWORD" |
    "$tool" -f > "$VNC_PASS_FILE" 2>"$S/vncpasswd.log"; então
    fail "não foi possível criar a senha VNC: $(tail_sanitize "$S/vncpasswd.log" 3 140)"
  fi

  [ -s "$VNC_PASS_FILE" ] ||
    fail "arquivo de senha VNC ficou vazio"

  chmod 600 "$VNC_PASS_FILE"

  # Disponibiliza uma senha MESMA usada pelo TigerVNC nas próximas etapas.
  se [ -n "${GITHUB_ENV:-}" ]; então
    printf 'VNC_PASSWORD=%s\n' "$VNC_PASSWORD" >> "$GITHUB_ENV" ||
      fail "não foi possível exportar VNC_PASSWORD para o GitHub Actions"
  fi

  export VNC_PASSWORD
}

instalar_pacotes() {
  precisa_de_root_ou_sudo

  etapa "atualizando lista de pacotes"
  sudo apt-get update -y >"$S/apt-update.log" 2>&1 ||
    falha "apt update falhou: $(tail_sanitize "$S/apt-update.log" 5 180)"

  local required=(
    tigervnc-servidor-autônomo
    tigervnc-comum
    tigervnc-tools
    dbus-x11
    xauth
    x11-xserver-utils
    x11-utils
    espaço de trabalho do plasma
    plasma-desktop
    kwin-x11
    golfinho
    console
    python3
    curl
    ca-certificados
    fonts-noto-core
    locais
  )

  local opcional=(
    plasma-session-x11
    configurações do sistema
    Kate
    Arca
    espetáculo
    topo
    kde-cli-tools
    kio-extras
    polkit-kde-agent-1
    brisa
    tema de ícone de brisa
    Tema de ícone papirus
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
    pacote de idiomas - base PT
  )

  pacotes locais=() p

  para p em "${required[@]}"; faça
    have_package "$p" || falhar "pacote obrigatório indisponivel: $p"
    pacotes+=("$p")
  concluído

  para p em "${optional[@]}"; faça
    se have_package "$p"; então
      pacotes+=("$p")
    outro
      avisar "pacote opcional indisponivel: $p"
    fi
  concluído

  stage "instalando ${#packages[@]} pacotes"
  sudo apt-get install -y --no-install-recommends "${packages[@]}" \
    >"$S/apt-install.log" 2>&1 ||
    fail "instalação falhou: $(tail_sanitize "$S/apt-install.log" 7 180)"

  lixeira local
  para bin em Xvnc startplasma-x11 plasmashell kwin_x11; faça
    comando -v "$bin" >/dev/null 2>&1 ||
      fail "executavel ausente depois da instalação: $bin"
  concluído

  se [ -f /etc/locale.gen ]; então
    sudo sed -i 's/^[# ]*pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' /etc/locale.gen || true
    sudo locale-gen pt_BR.UTF-8 >/dev/null 2>&1 ||
      avisar "não foi possível gerar pt_BR.UTF-8"
  fi

  sudo ln -sf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime 2>/dev/null || true

  etapa "instalação concluída"
}

stop_desktop() {
  estágio "encerrando desktop anterior"

  se [ -s "$S/xvnc.pid" ]; então
    matar "$(cat "$S/xvnc.pid")" 2>/dev/null || true
  fi

  se [ -s "$S/session.pid" ]; então
    matar "$(cat "$S/session.pid")" 2>/dev/null || true
  fi

  pkill -u "$(id -u)" -f "Xvnc ${DISPLAY_NUM}" 2>/dev/null || true
  pkill -u "$(id -u)" -f "startplasma-x11" 2>/dev/null || true
  pkill -u "$(id -u)" -f "plasmashell" 2>/dev/null || true
  pkill -u "$(id -u)" -f "kwin_x11" 2>/dev/null || true

  dormir 1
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
    "$HOME/Documentos" "$HOME/Imagens" "$HOME/Documentos"

  se o comando -v kwriteconfig6 >/dev/null 2>&1; então
    kwriteconfig6 --file kwinrc --group Compositing --key Enabled false || true
    kwriteconfig6 --file kwinrc --group Compositing --key Backend QPainter || true
    kwriteconfig6 --file kdeglobals --group KDE --key AnimationDurationFactor 0 || true
    kwriteconfig6 --file baloofilerc --group "Configurações Básicas" --key Indexação-Ativada false || true
    kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false || true
    kwriteconfig6 --file startkderc --group General --key systemdBoot false || true
  fi
}

wait_for_port() {
  local i

  para i em $(seq 1 30); faça
    se python3 - "$VNC_PORT" <<'PY'
import socket,sys
s=socket.socket()
s.settimeout(1)
tente:
    s.connect(("127.0.0.1", int(sys.argv[1])))
    sys.exit(0)
exceto Exceção:
    sys.exit(1)
finalmente:
    s.close()
PY
    então
      retornar 0
    fi

    dormir 1
  concluído

  retornar 1
}

wait_for_desktop() {
  local i

  para i em $(seq 1 90); faça
    se pgrep -u "$(id -u)" -x kwin_x11 >/dev/null 2>&1 &&
       pgrep -u "$(id -u)" -x plasmashell >/dev/null 2>&1; então
      retornar 0
    fi

    se [ -s "$S/session.pid" ] &&
       ! kill -0 "$(cat "$S/session.pid")" 2>/dev/null; então
      quebrar
    fi

    dormir 1
  concluído

  retornar 1
}

start_desktop() {
  verificar_dimensões
  precisa_de_root_ou_sudo

  comando -v Xvnc >/dev/null 2>&1 ||
    falha "Xvnc não instalado; execute instalação"

  comando -v startplasma-x11 >/dev/null 2>&1 ||
    falha "KDE Plasma X11 não instalado; execute install"

  write_vnc_password
  stop_desktop
  prepare_environment
  configure_plasma

  stage "iniciando Xvnc ${W}x${H} na porta ${VNC_PORT}"

  nohup Xvnc "$DISPLAY_NUM" \
    -geometria "L x A" \
    -profundidade 24 \
    -rfbport "$VNC_PORT" \
    -SecurityTypes VncAuth \
    -rfbauth "$VNC_PASS_FILE" \
    -AlwaysShared \
    >"$S/xvnc.log" 2>&1 &

  eco $! > "$S/xvnc.pid"

  local i

  para i em $(seq 1 30); faça
    se [ -S "$DISPLAY_SOCKET" ]; então
      quebrar
    fi

    se ! kill -0 "$(cat "$S/xvnc.pid")" 2>/dev/null; então
      falha "Xvnc encerrou: $(tail_sanitize "$S/xvnc.log" 8 180)"
    fi

    dormir 1
  concluído

  [ -S "$DISPLAY_SOCKET" ] ||
    fail "Xvnc não criou o soquete X11: $(tail_sanitize "$S/xvnc.log" 5 160)"

  wait_for_port ||
    fail "porta VNC ${VNC_PORT} não aberta: $(tail_sanitize "$S/xvnc.log" 5 160)"

  export DISPLAY="$DISPLAY_NUM"

  xsetroot -solid '#12385c' 2>/dev/null || true
  setxkbmap -layout br -model abnt2 2>/dev/null || true

  stage "iniciando KDE Plasma 6 (X11, renderização por software)"

  nohup dbus-launch --exit-with-session startplasma-x11 \
    >"$S/plasma.log" 2>&1 &

  eco $! > "$S/session.pid"

  wait_for_desktop ||
    fail "KDE não ficou pronto: $(tail_sanitize "$S/plasma.log" 8 180)"

  printf '%s\n' "$W" > "$S/largura"
  printf '%s\n' "$H" > "$S/altura"
  data +%s > "$S/iniciou-em"
  toque em "$S/ready"

  estágio "KDE pronto; VNC autenticado por senha individual"
  echo "OK: desktop Linux pronto (${W}x${H}, porta ${VNC_PORT})" | tee -a "$D"
}

desktop_status() {
  local ok=1

  eco "Status do Efemero Linux"

  se [ -s "$S/xvnc.pid" ] &&
     kill -0 "$(cat "$S/xvnc.pid")" 2>/dev/null; então
    echo "Xvnc=running"
  outro
    echo "Xvnc=parado"
    ok=0
  fi

  se pgrep -u "$(id -u)" -x plasmashell >/dev/null 2>&1; então
    echo "Plasma=running"
  outro
    echo "Plasma=parado"
    ok=0
  fi

  se [ -s "$S/pronto" ]; então
    echo "Pronto=sim"
  outro
    echo "Pronto=não"
    ok=0
  fi

  return "$((1-ok))"
}

redimensionar_desktop() {
  local size=${1:-}

  [[ "$size" =~ ^([0-9]{3,4})x([0-9]{3,4})$ ]] ||
    falha "use: linux-desktop.sh resize 1600x900"

  W=${BASH_REMATCH[1]}
  H=${BASH_REMATCH[2]}

  verificar_dimensões

  se o comando -v xrandr >/dev/null 2>&1; então
    EXIBIR="$DISPLAY_NUM" xrandr --fb "${W}x${H}" 2>/dev/null &&
      {
        printf '%s\n' "$W" > "$S/largura"
        printf '%s\n' "$H" > "$S/altura"
        stage "resolução alterada para ${W}x${H}"
        retornar 0
      }
  fi

  fail "não foi possível redimensionar; este servidor Xvnc pode exigir reinício"
}

caso "${1:-}" em
  instalar)
    instalar_pacotes
    ;;
  início)
    start_desktop
    ;;
  status)
    desktop_status
    ;;
  parar)
    stop_desktop
    palco "desktop encerrado"
    ;;
  redimensionar)
    redimensionar_desktop "${2:-}"
    ;;
  *)
    echo "Uso: $0 {install|start|status|stop|resize LARGURAxALTURA}" >&2
    sair 2
    ;;
esac
