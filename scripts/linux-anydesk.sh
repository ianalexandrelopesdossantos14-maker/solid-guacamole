#!/usr/bin/env bash
# =============================================================================
# Efemero - AnyDesk no Linux, em um AMBIENTE GRAFICO SEPARADO do RealVNC.
#
#   Ambiente 1 (NAO e tocado por este script):  Xvnc :1  + KDE, usuario do runner  -> RealVNC
#   Ambiente 2 (criado aqui):                   Xvfb :2  + KDE, usuario efemero-ad -> AnyDesk
#
# Sao dois servidores X, dois usuarios, dois HOME e duas sessoes D-Bus diferentes.
# O AnyDesk so e executado no ambiente 2. Se qualquer passo falhar, o motivo real
# e enviado ao Supabase (pc_anydesk) e o ambiente 2 e desmontado; o ambiente 1 continua.
#
#   linux-anydesk.sh start    cria o ambiente 2, instala/inicia o AnyDesk e VERIFICA
#   linux-anydesk.sh status   confere o ambiente 2 e o AnyDesk
#   linux-anydesk.sh stop     encerra o ambiente 2 e o AnyDesk
#
# Variaveis do workflow: SB, KEY, PC_ID, SECRET (so para falar com o Supabase).
# A senha do AnyDesk e propria (nao e o SECRET nem a senha do VNC) e nunca vai para logs.
# =============================================================================
set -uo pipefail

AD_USER=${EFEMERO_AD_USER:-efemero-ad}
AD_DISPLAY=${EFEMERO_AD_DISPLAY:-:2}
MAIN_DISPLAY=${EFEMERO_MAIN_DISPLAY:-:1}
XDIR=${EFEMERO_XDIR:-/tmp/.X11-unix}
W=${EFEMERO_WIDTH:-1280}
H=${EFEMERO_HEIGHT:-720}
S=${EFEMERO_AD_STATE:-/tmp/efemero-ad}
mkdir -p "$S"; chmod 1777 "$S" 2>/dev/null || true
ADPW=""
DNUM=${AD_DISPLAY#:}

say()   { echo "etapa: $1"; }
report() {  # imprime "<corpo> <codigo http>"
  curl -sS --max-time 20 -w ' %{http_code}' "$SB/rest/v1/rpc/pc_anydesk" \
    -H "apikey: $KEY" -H "Content-Type: application/json" \
    -d "{\"p_id\":\"$PC_ID\",\"p_secret\":\"$SECRET\",\"p_anydesk\":$1}"
}
clean_msg() { local m; m=$(printf '%s' "$1" | tr '\n' ' ' | tr -cd '[:print:]' | tr -d '"\\' | cut -c1-180); [ -n "$ADPW" ] && m=${m//$ADPW/***}; printf '%s' "$m"; }
unavailable() {
  local m; m=$(clean_msg "$1")
  echo "AnyDesk indisponivel: $m"
  local RR
  RR=$(report "{\"status\":\"indisponivel\",\"motivo\":\"$m\"}" 2>/dev/null || true)
  case "$RR" in "true 200"|"true 204"|" 200"|" 204") touch "$S/report-attempted" 2>/dev/null || true ;; esac
  stop_env2 quiet
  exit 1
}
tailm() { tail -n "${2:-2}" "$1" 2>/dev/null | tr '\n' ' ' | cut -c1-"${3:-120}"; }

alive() {  # o PC ainda vale? Se o usuario encerrou ou o tempo acabou, para por aqui, sem tocar no ambiente 1
  local st; st=$(curl -sS --max-time 10 "$SB/rest/v1/rpc/pc_status" -H "apikey: $KEY" -H "Content-Type: application/json" \
    -d "{\"p_id\":\"$PC_ID\",\"p_secret\":\"$SECRET\"}" 2>/dev/null | tr -d '"\r\n ')
  case "$st" in
    apagado|expirado|erro|null)
      echo "o PC foi encerrado durante a configuracao do AnyDesk (estado: $st); parando"
      stop_env2 quiet; exit 0 ;;
  esac
}

# ---- pequenas ferramentas -----------------------------------------------------
as_ad() { sudo -u "$AD_USER" -H "$@"; }                       # roda como o usuario do ambiente 2
ad_uid() { id -u "$AD_USER" 2>/dev/null; }
ad_env() {                                                      # variaveis da sessao do ambiente 2
  local u; u=$(ad_uid)
  printf '%s\n' "DISPLAY=$AD_DISPLAY" "HOME=/home/$AD_USER" "USER=$AD_USER" "XDG_RUNTIME_DIR=/run/user/$u" \
    "XDG_SESSION_TYPE=x11" "XDG_CURRENT_DESKTOP=KDE" "XDG_SESSION_DESKTOP=KDE" "KDE_FULL_SESSION=true" "KDE_SESSION_VERSION=6" \
    "QT_QUICK_BACKEND=software" "LIBGL_ALWAYS_SOFTWARE=1" "QT_XCB_GL_INTEGRATION=none" "KWIN_COMPOSE=N" "QT_QPA_PLATFORM=xcb" \
    "GDK_BACKEND=x11" "NO_AT_BRIDGE=1" "LANG=${ADLANG:-C.UTF-8}" "LC_ALL=${ADLANG:-C.UTF-8}" "TZ=America/Sao_Paulo" \
    "XDG_MENU_PREFIX=plasma-" ${ADBUS:+"DBUS_SESSION_BUS_ADDRESS=$ADBUS"}
}
adkw() {  # arquivo grupo chave valor  (configuracao do KDE do ambiente 2)
  local kw; kw=$(command -v kwriteconfig6 || ls /usr/lib/*/libexec/kf6/kwriteconfig6 2>/dev/null | head -1)
  [ -n "$kw" ] || return 0
  as_ad env QT_QPA_PLATFORM=offscreen "$kw" --file "$1" --group "$2" --key "$3" "${4-}" 2>/dev/null || true
}
luminance() {  # $1 = display -> imprime 0..255 ou vazio
  local IM; IM=$(command -v magick || command -v convert) || return 0
  import -display "$1" -window root "$S/shot-${1#:}.png" 2>/dev/null || return 0
  "$IM" "$S/shot-${1#:}.png" -format '%[fx:int(255*(0.2126*mean.r+0.7152*mean.g+0.0722*mean.b))]' info: 2>/dev/null
}
anydesk_pids() { sudo pgrep -x anydesk 2>/dev/null; }
pid_display() { sudo cat "/proc/$1/environ" 2>/dev/null | tr '\0' '\n' | sed -n 's/^DISPLAY=//p' | head -1; }

# ---- encerramento do ambiente 2 (nunca mexe no ambiente 1) --------------------
stop_env2() {
  sudo systemctl stop anydesk >/dev/null 2>&1 || true
  sudo pkill -u "$AD_USER" >/dev/null 2>&1 || true
  sleep 1
  sudo pkill -9 -u "$AD_USER" >/dev/null 2>&1 || true
  sudo rm -f "$XDIR/X$DNUM" "/tmp/.X$DNUM-lock" >/dev/null 2>&1 || true
  [ "${1:-}" = quiet ] || echo "ambiente 2 (AnyDesk) encerrado; o ambiente 1 (RealVNC) nao foi tocado"
}

# ---- start -----------------------------------------------------------------------
do_start() {
  local T0=$SECONDS i
  rm -f "$S/report-attempted"
  for b in startplasma-x11 kwin_x11 plasmashell; do
    command -v "$b" >/dev/null 2>&1 || unavailable "o desktop KDE do ambiente 1 nao esta instalado ($b ausente); o ambiente 2 reutiliza os mesmos pacotes"
  done
  # fotografia do ambiente 1 para provar, no fim, que ele nao foi afetado
  local ENV1; ENV1=$(pgrep -u "$(id -u)" -x Xvnc 2>/dev/null | head -1)$(pgrep -u "$(id -u)" -x plasmashell 2>/dev/null | head -1)
  [ -n "$ENV1" ] || say "AVISO: ambiente 1 (Xvnc/plasmashell) nao encontrado; seguindo mesmo assim"

  alive
  say "instalando Xvfb e AnyDesk"
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends xvfb x11-utils xdotool imagemagick dbus-x11 xauth x11-xserver-utils >"$S/apt-base.log" 2>&1 \
    || unavailable "nao consegui instalar o Xvfb: $(tailm "$S/apt-base.log" 2)"
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL https://keys.anydesk.com/repos/DEB-GPG-KEY -o /etc/apt/keyrings/keys.anydesk.com.asc \
    || unavailable "nao consegui baixar a chave do repositorio do AnyDesk"
  sudo chmod a+r /etc/apt/keyrings/keys.anydesk.com.asc
  echo "deb [signed-by=/etc/apt/keyrings/keys.anydesk.com.asc] https://deb.anydesk.com all main" | sudo tee /etc/apt/sources.list.d/anydesk-stable.list >/dev/null
  sudo apt-get update -y >"$S/apt-update.log" 2>&1 || unavailable "apt update falhou: $(tailm "$S/apt-update.log" 1)"
  if ! sudo DEBIAN_FRONTEND=noninteractive apt-get install -y anydesk >"$S/install.log" 2>&1; then
    # instalacoes minimas podem ficar "half-configured": completa dependencias e reconfigura
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -f -y >>"$S/install.log" 2>&1
    sudo dpkg --configure -a >>"$S/install.log" 2>&1
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y anydesk >>"$S/install.log" 2>&1 \
      || unavailable "instalacao do anydesk falhou: $(tailm "$S/install.log" 2)"
  fi
  command -v anydesk >/dev/null 2>&1 || unavailable "programa anydesk ausente depois de instalar"

  alive
  say "criando o usuario e a tela do ambiente 2 ($AD_USER, $AD_DISPLAY)"
  id "$AD_USER" >/dev/null 2>&1 || sudo useradd -m -s /bin/bash "$AD_USER" || unavailable "nao consegui criar o usuario $AD_USER"
  sudo passwd -l "$AD_USER" >/dev/null 2>&1 || true
  # O usuario do ambiente AnyDesk nao recebe sudo irrestrito.
  sudo rm -f "/etc/sudoers.d/efemero-ad" 2>/dev/null || true
  local U; U=$(ad_uid); [ -n "$U" ] || unavailable "usuario $AD_USER nao existe depois de criar"
  sudo install -d -m 700 -o "$AD_USER" -g "$AD_USER" "/run/user/$U" || unavailable "nao consegui criar /run/user/$U"
  locale -a 2>/dev/null | grep -qi 'pt_br.utf' && ADLANG=pt_BR.UTF-8 || ADLANG=C.UTF-8

  sudo rm -f "$XDIR/X$DNUM" "/tmp/.X$DNUM-lock" 2>/dev/null || true
  as_ad env DISPLAY="$AD_DISPLAY" HOME="/home/$AD_USER" nohup nice -n 10 Xvfb "$AD_DISPLAY" -screen 0 "${W}x${H}x24" -nolisten tcp -ac +extension RANDR >"$S/xvfb.log" 2>&1 &
  for i in $(seq 1 20); do [ -S "$XDIR/X$DNUM" ] && break; sleep 1; done
  [ -S "$XDIR/X$DNUM" ] || unavailable "o Xvfb $AD_DISPLAY nao iniciou: $(tailm "$S/xvfb.log" 2)"

  alive
  say "iniciando a sessao KDE separada"
  adkw startkderc General systemdBoot false; adkw ksplashrc KSplash Engine none; adkw ksplashrc KSplash Theme None
  adkw kwinrc Compositing Enabled false; adkw kdeglobals KDE AnimationDurationFactor 0
  adkw baloofilerc "Basic Settings" Indexing-Enabled false; adkw kwalletrc Wallet Enabled false
  adkw kscreenlockerrc Daemon Autolock false; adkw kscreenlockerrc Daemon LockOnResume false
  adkw kdeglobals General ColorScheme BreezeLight
  local ENVARGS; mapfile -t ENVARGS < <(ad_env)
  as_ad env "${ENVARGS[@]}" nohup nice -n 10 dbus-launch --exit-with-session startplasma-x11 >"$S/plasma.log" 2>&1 &
  for i in $(seq 1 90); do
    pgrep -u "$AD_USER" -x kwin_x11 >/dev/null && pgrep -u "$AD_USER" -x plasmashell >/dev/null && break
    sleep 1
  done
  pgrep -u "$AD_USER" -x kwin_x11 >/dev/null || unavailable "a sessao KDE separada nao iniciou (kwin_x11): $(tailm "$S/plasma.log" 2)"
  pgrep -u "$AD_USER" -x plasmashell >/dev/null || unavailable "a sessao KDE separada nao iniciou (plasmashell): $(tailm "$S/plasma.log" 2)"
  local PP; PP=$(pgrep -u "$AD_USER" -x plasmashell | head -1)
  ADBUS=$(sudo cat "/proc/$PP/environ" 2>/dev/null | tr '\0' '\n' | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p' | head -1)
  mapfile -t ENVARGS < <(ad_env)
  sleep 4
  # a tela do ambiente 2 precisa estar desenhada (nunca preta)
  local L; L=$(luminance "$AD_DISPLAY")
  if [ -z "$L" ] || [ "$L" -lt 20 ]; then
    local IM WP="/home/$AD_USER/papel-de-parede.png"; IM=$(command -v magick || command -v convert)
    [ -n "$IM" ] && sudo "$IM" -size 1920x1080 gradient:'#0f3057-#2a9d8f' "$WP" 2>/dev/null && sudo chown "$AD_USER" "$WP" \
      && as_ad env "${ENVARGS[@]}" plasma-apply-wallpaperimage "$WP" >/dev/null 2>&1
    sleep 3; L=$(luminance "$AD_DISPLAY")
  fi
  [ -n "$L" ] && [ "$L" -ge 20 ] || unavailable "a tela separada $AD_DISPLAY ficou preta (luminosidade ${L:-?}/255)"

  alive
  say "iniciando o AnyDesk (servico + cliente no ambiente 2)"
  as_ad bash -c "mkdir -p ~/.anydesk && printf 'ad.features.unattended=true\nad.security.allow_logon_token=true\n' >> ~/.anydesk/user.conf"
  sudo systemctl enable --now anydesk >"$S/svc.log" 2>&1 || say "systemctl nao iniciou o servico; tentando anydesk --service"
  systemctl is-active --quiet anydesk || { (sudo nohup anydesk --service >"$S/svc2.log" 2>&1 &); sleep 3; }
  as_ad env "${ENVARGS[@]}" nohup nice -n 10 anydesk >"$S/anydesk-gui.log" 2>&1 &
  sleep 3
  local ON=0 ST=""
  for i in $(seq 1 45); do
    ST=$(sudo anydesk --get-status 2>/dev/null | tr -d ' \r\n' | tr 'A-Z' 'a-z')
    [ "$ST" = "online" ] && { ON=1; break; }
    [ $((i % 10)) = 0 ] && alive
    sleep 2
  done
  [ "$ON" = 1 ] || unavailable "o AnyDesk nao ficou online em 90s (status: ${ST:-vazio})"

  ADPW="$(openssl rand -hex 8)Aq7Z"          # senha propria do AnyDesk; nao e o SECRET nem a senha do VNC
  echo "::add-mask::$ADPW"
  printf '%s\n' "$ADPW" | sudo anydesk --set-password >"$S/pw.log" 2>&1 \
    || unavailable "nao consegui definir a senha do acesso nao assistido: $(tailm "$S/pw.log" 2)"
  grep -qiE 'requires administrator|not set|failed' "$S/pw.log" && unavailable "o AnyDesk recusou a senha: $(tailm "$S/pw.log" 2)"

  local ID=""
  for i in $(seq 1 15); do
    ID=$(sudo anydesk --get-id 2>/dev/null | tr -d ' \r\n')
    [[ "$ID" =~ ^[0-9]{9,12}$ ]] && break
    ID=""; sleep 3
  done
  [ -n "$ID" ] || unavailable "o AnyDesk nao devolveu um ID valido"

  # ---- verificacoes finais: so reporta "disponivel" se TUDO isto for verdade ----
  local pids p dp onlyad=0 any=0
  systemctl is-active --quiet anydesk || unavailable "o servico do AnyDesk nao esta ativo"
  ST=$(sudo anydesk --get-status 2>/dev/null | tr -d ' \r\n' | tr 'A-Z' 'a-z'); [ "$ST" = "online" ] || unavailable "o AnyDesk saiu do ar antes da confirmacao (status: ${ST:-vazio})"
  pgrep -u "$AD_USER" -x anydesk >/dev/null || unavailable "o cliente do AnyDesk nao esta rodando no ambiente 2"
  for p in $(pgrep -u "$AD_USER" -x anydesk); do dp=$(pid_display "$p"); [ "$dp" = "$AD_DISPLAY" ] && any=1; done
  [ "$any" = 1 ] || unavailable "o cliente do AnyDesk nao esta ligado a tela $AD_DISPLAY"
  pgrep -u "$(id -u)" -x anydesk >/dev/null && unavailable "o AnyDesk apareceu no ambiente 1 (RealVNC), que deve ficar sem ele"
  for p in $(anydesk_pids); do [ "$(pid_display "$p")" = "$MAIN_DISPLAY" ] && unavailable "um processo do AnyDesk esta ligado a tela do RealVNC ($MAIN_DISPLAY)"; done
  if [ -n "$ENV1" ]; then
    pgrep -u "$(id -u)" -x Xvnc >/dev/null || unavailable "o ambiente 1 (Xvnc) deixou de rodar durante a configuracao do AnyDesk"
  fi

  alive
  local R; R=$(report "{\"status\":\"disponivel\",\"id\":\"$ID\",\"password\":\"$ADPW\",\"conexao\":\"online\",\"ambiente\":\"sessao grafica separada (Xvfb $AD_DISPLAY, usuario $AD_USER)\"}")
  case "$R" in
    "true 200") touch "$S/report-attempted"; echo "AnyDesk pronto em $((SECONDS - T0))s: ID $ID, ambiente separado $AD_DISPLAY (a senha foi enviada ao Supabase e nao e exibida aqui)" ;;
    *) unavailable "o Supabase nao aceitou os dados do AnyDesk (resposta: $(printf '%s' "$R" | tail -c 30))" ;;
  esac
}

do_status() {
  local f=0 L ST p ok=0
  chk() { if [ "$1" = ok ]; then echo "PASS $2"; else echo "FAIL $2"; f=1; fi; }
  systemctl is-active --quiet anydesk && chk ok "servico anydesk ativo" || chk no "servico anydesk ativo"
  ST=$(sudo anydesk --get-status 2>/dev/null | tr -d ' \r\n' | tr 'A-Z' 'a-z'); [ "$ST" = online ] && chk ok "AnyDesk online" || chk no "AnyDesk online (status: ${ST:-vazio})"
  sudo anydesk --get-id 2>/dev/null | tr -d ' \r\n' | grep -Eq '^[0-9]{9,12}$' && chk ok "ID valido" || chk no "ID valido"
  [ -S "$XDIR/X$DNUM" ] && chk ok "tela separada $AD_DISPLAY existe" || chk no "tela separada $AD_DISPLAY existe"
  pgrep -u "$AD_USER" -x plasmashell >/dev/null && pgrep -u "$AD_USER" -x kwin_x11 >/dev/null && chk ok "sessao KDE separada rodando" || chk no "sessao KDE separada rodando"
  for p in $(pgrep -u "$AD_USER" -x anydesk); do [ "$(pid_display "$p")" = "$AD_DISPLAY" ] && ok=1; done
  [ "$ok" = 1 ] && chk ok "cliente AnyDesk ligado a $AD_DISPLAY" || chk no "cliente AnyDesk ligado a $AD_DISPLAY"
  pgrep -u "$(id -u)" -x anydesk >/dev/null && chk no "ambiente 1 sem AnyDesk" || chk ok "ambiente 1 sem AnyDesk"
  L=$(luminance "$AD_DISPLAY"); [ -n "$L" ] && [ "$L" -ge 20 ] && chk ok "tela $AD_DISPLAY nao esta preta ($L/255)" || chk no "tela $AD_DISPLAY nao esta preta (${L:-?}/255)"
  exit $f
}

case "${1:-}" in
  start)  do_start ;;
  status) do_status ;;
  stop)   stop_env2 ;;
  *)      echo "uso: linux-anydesk.sh start|status|stop"; exit 2 ;;
esac
