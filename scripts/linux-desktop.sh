#!/usr/bin/env bash
# =============================================================================
# Efemero - desktop Linux: Ubuntu 26.04 + KDE Plasma 6 (sessao X11) em Xvnc,
# com VNC autenticado por senha individual do PC.
#
#   linux-desktop.sh install            instala KDE Plasma, apps, Firefox, idioma
#   linux-desktop.sh start              sobe VNC + Plasma, configura e VERIFICA tudo
#   linux-desktop.sh status             confere o desktop (saida != 0 se algo critico falhar)
#   linux-desktop.sh stop               encerra Plasma, VNC e o supervisor
#   linux-desktop.sh resize 1600x900    muda a resolucao da tela
#
# Variaveis: EFEMERO_WIDTH / EFEMERO_HEIGHT (padrao 1280x720), MINUTES (duracao do PC),
#            PASS (senha VNC; se ausente, e gerada), D (arquivo de diagnostico).
# A senha NUNCA e escrita em logs nem passada na linha de comando de processos.
# =============================================================================
set -uo pipefail

SELF=$(readlink -f "$0")
S=${EFEMERO_STATE:-/tmp/efemero}
D=${D:-/tmp/pc-diag.log}
W=${EFEMERO_WIDTH:-1280}
H=${EFEMERO_HEIGHT:-720}
VNC_PORT=${EFEMERO_VNC_PORT:-5901}
export DEBIAN_FRONTEND=noninteractive
mkdir -p "$S"

stage() { echo "etapa: $1" | tee -a "$D"; }
warn()  { echo "AVISO: $1" | tee -a "$D"; }
fail()  { echo "ERRO: $1" | tee -a "$D"; exit 1; }
have()  { apt-cache show "$1" >/dev/null 2>&1; }
slog()  { echo "$(date +%H:%M:%S) $1" >> "$S/supervisor.log"; }
# texto seguro para o diagnostico: uma linha, sem aspas/barras e sem a senha
san()   { local t; t=$(tr '\n"\\' '   ' | tr -cd '[:print:]' | cut -c1-"${1:-160}"); [ -n "${PASS:-}" ] && t=${t//$PASS/***}; printf '%s' "$t"; }
tailsan() { tail -n "${2:-3}" "$1" 2>/dev/null | san "${3:-160}"; }

# ============================================================== cliente VNC de teste
write_rfbcheck() {
cat > "$S/rfbcheck.py" << 'PYEOF'
#!/usr/bin/env python3
"""Cliente RFB minimo (so biblioteca padrao + DES). Modos:
  types HOST PORTA          -> tipos de seguranca oferecidos pelo servidor
  login HOST PORTA [PNG]    -> autentica com EFEMERO_VNC_PASS e le a tela (Raw)
  badlogin HOST PORTA       -> tenta uma senha errada (deve ser recusada)
  selftest                  -> confere o DES contra um vetor conhecido"""
import os, socket, struct, subprocess, sys, zlib


def recvn(s, n):
    buf = b""
    while len(buf) < n:
        c = s.recv(n - len(buf))
        if not c:
            raise EOFError("conexao encerrada")
        buf += c
    return buf


def des_ecb(key, data):
    try:
        try:
            from cryptography.hazmat.decrepit.ciphers.algorithms import TripleDES
        except Exception:
            from cryptography.hazmat.primitives.ciphers.algorithms import TripleDES
        from cryptography.hazmat.primitives.ciphers import Cipher, modes
        return Cipher(TripleDES(key * 3), modes.ECB()).encryptor().update(data)
    except Exception:
        r = subprocess.run(["openssl", "enc", "-des-ecb", "-K", key.hex(), "-nopad",
                            "-provider", "legacy", "-provider", "default"],
                           input=data, capture_output=True)
        if r.returncode != 0 or len(r.stdout) != len(data):
            raise RuntimeError("sem backend DES")
        return r.stdout


def des_ok():
    try:
        return des_ecb(bytes.fromhex("0123456789abcdef"), bytes.fromhex("4e6f772069732074")) == bytes.fromhex("3fa40e8a984d4815")
    except Exception:
        return False


def vnc_key(pw, mirrored):
    k = (pw.encode("latin-1", "replace") + b"\0" * 8)[:8]
    return bytes(int(format(b, "08b")[::-1], 2) for b in k) if mirrored else k


def handshake(host, port):
    s = socket.create_connection((host, int(port)), timeout=20)
    recvn(s, 12)
    s.sendall(b"RFB 003.008\n")
    n = recvn(s, 1)[0]
    if n == 0:
        raise SystemExit("servidor recusou: " + recvn(s, struct.unpack(">I", recvn(s, 4))[0]).decode("latin-1", "replace"))
    return s, list(recvn(s, n))


def vnc_auth(s, pw, mirrored):
    s.sendall(bytes([2]))
    ch = recvn(s, 16)
    k = vnc_key(pw, mirrored)
    s.sendall(des_ecb(k, ch[:8]) + des_ecb(k, ch[8:]))
    return struct.unpack(">I", recvn(s, 4))[0] == 0


def write_png(path, w, h, rgb):
    raw = b"".join(b"\x00" + rgb[y * w * 3:(y + 1) * w * 3] for y in range(h))
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def screenshot(s):
    s.sendall(b"\x01")
    w, h = struct.unpack(">HH", recvn(s, 4))
    recvn(s, 16)
    recvn(s, struct.unpack(">I", recvn(s, 4))[0])
    s.sendall(struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
    s.sendall(struct.pack(">BxHi", 2, 1, 0))
    s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))
    fb = bytearray(w * h * 3)
    got = 0
    while got < w * h:
        t = recvn(s, 1)[0]
        if t == 0:
            recvn(s, 1)
            for _ in range(struct.unpack(">H", recvn(s, 2))[0]):
                x, y, rw, rh, enc = struct.unpack(">HHHHi", recvn(s, 12))
                if enc != 0:
                    raise SystemExit("codificacao inesperada %d" % enc)
                data = recvn(s, rw * rh * 4)
                for row in range(rh):
                    base = (y + row) * w * 3 + x * 3
                    line = data[row * rw * 4:(row + 1) * rw * 4]
                    fb[base:base + rw * 3:3] = line[2::4]
                    fb[base + 1:base + rw * 3:3] = line[1::4]
                    fb[base + 2:base + rw * 3:3] = line[0::4]
                got += rw * rh
        elif t == 2:
            pass
        elif t == 3:
            recvn(s, 3); recvn(s, struct.unpack(">I", recvn(s, 4))[0])
        else:
            raise SystemExit("mensagem inesperada %d" % t)
    return w, h, fb


def stats(w, h, fb):
    step = 7
    n = dark = 0
    sr = sg = sb = 0
    for i in range(0, w * h, step):
        r, g, b = fb[i * 3], fb[i * 3 + 1], fb[i * 3 + 2]
        lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        n += 1; sr += r; sg += g; sb += b
        if lum < 16:
            dark += 1
    lum = 0.2126 * sr / n + 0.7152 * sg / n + 0.0722 * sb / n
    return "lum=%.0f dark=%.0f%% rgb=%d,%d,%d size=%dx%d" % (lum, 100.0 * dark / n, sr / n, sg / n, sb / n, w, h)


def main():
    mode = sys.argv[1]
    if mode == "selftest":
        print("des=" + ("ok" if des_ok() else "fail")); return 0
    host, port = sys.argv[2], sys.argv[3]
    s, types = handshake(host, port)
    if mode == "types":
        print("types=" + ",".join(map(str, types))); return 0
    if mode == "badlogin":
        if 2 not in types:
            print("badauth=sem-vncauth"); return 2
        print("badauth=ACEITA" if vnc_auth(s, "senha-errada-%d" % os.getpid(), True) else "badauth=recusada")
        return 0
    if mode == "login":
        if not des_ok():
            print("auth=sem-des"); return 3
        pw = os.environ.get("EFEMERO_VNC_PASS", "")
        if 2 not in types:
            print("auth=sem-vncauth"); return 2
        variant = "espelhada"
        ok = vnc_auth(s, pw, True)
        if not ok:
            s.close(); s, types = handshake(host, port)
            ok = vnc_auth(s, pw, False); variant = "direta"
        if not ok:
            print("auth=recusada"); return 1
        print("auth=ok variante=" + variant)
        w, h, fb = screenshot(s)
        print(stats(w, h, fb))
        if len(sys.argv) > 4:
            write_png(sys.argv[4], w, h, bytes(fb))
        return 0
    return 9


sys.exit(main())
PYEOF
}
rfb() { python3 "$S/rfbcheck.py" "$@"; }

# ============================================================== instalacao
do_install() {
  local T0=$SECONDS
  . /etc/os-release
  stage "sistema: $PRETTY_NAME, kernel $(uname -r), $(nproc) CPUs, $(free -m | awk '/Mem:/{print $2}') MB RAM"
  [ "$VERSION_ID" = "26.04" ] || warn "esperado Ubuntu 26.04, encontrado $VERSION_ID"

  sudo systemctl stop unattended-upgrades apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 >/dev/null 2>&1 || true

  stage "apt update"
  sudo apt-get update -y >"$S/apt-update.log" 2>&1 || { tailsan "$S/apt-update.log" 3 | tee -a "$D"; echo; fail "apt update falhou"; }

  # obrigatorios: sem eles nao existe desktop
  local CORE=(tigervnc-standalone-server tigervnc-common dbus-x11 xauth x11-xserver-utils
              plasma-workspace plasma-desktop kwin-x11 systemsettings dolphin konsole)
  # desejaveis: o script segue sem eles e avisa
  local EXTRA=(plasma-session-x11 kate ark spectacle plasma-systemmonitor htop
               kde-cli-tools kio-extras polkit-kde-agent-1 qt6-qpa-plugins breeze breeze-icon-theme
               plasma-workspace-wallpapers kubuntu-wallpapers papirus-icon-theme
               libgl1-mesa-dri x11-utils xdotool imagemagick xdg-utils xdg-user-dirs
               net-tools dnsutils iputils-ping traceroute curl wget jq gpg ca-certificates
               fonts-inter fonts-noto-core fonts-noto-color-emoji
               locales language-pack-pt-base language-pack-kde-pt-base python3-cryptography)
  local p LIST=()
  for p in "${CORE[@]}"; do
    have "$p" || fail "pacote obrigatorio ausente no Ubuntu 26.04: $p"
    LIST+=("$p")
  done
  for p in "${EXTRA[@]}"; do if have "$p"; then LIST+=("$p"); else warn "pacote opcional ausente: $p"; fi; done
  stage "instalando ${#LIST[@]} pacotes (sem recomendados, sem snap)"
  sudo apt-get install -y --no-install-recommends "${LIST[@]}" >"$S/apt-main.log" 2>&1 \
    || { tailsan "$S/apt-main.log" 5 220 | tee -a "$D"; echo; fail "apt install falhou"; }

  local b
  for b in Xvnc vncpasswd startplasma-x11 plasmashell dolphin konsole systemsettings; do
    command -v "$b" >/dev/null 2>&1 || fail "programa ausente apos instalar: $b"
  done
  command -v kwin_x11 >/dev/null 2>&1 || [ -x /usr/bin/kwin_x11 ] \
    || fail "kwin_x11 ausente: a sessao X11 do Plasma nao existe neste Ubuntu (pacote kwin-x11 sem binario)"
  command -v kwriteconfig6 >/dev/null 2>&1 || ls /usr/lib/*/libexec/kf6/kwriteconfig6 >/dev/null 2>&1 \
    || warn "kwriteconfig6 ausente: a aparencia usara so os padroes do KDE"
  stage "KDE Plasma $(plasmashell --version 2>/dev/null | awk '{print $2}') instalado"

  # Firefox: no Ubuntu e snap (nao funciona aqui). Usa o repositorio .deb oficial da Mozilla.
  stage "navegador: Firefox (repositorio oficial da Mozilla)"
  local FF=0
  if sudo install -d -m 0755 /etc/apt/keyrings \
     && wget -qO- https://packages.mozilla.org/apt/repo-signing-key.gpg | sudo tee /etc/apt/keyrings/packages.mozilla.org.asc >/dev/null \
     && echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" | sudo tee /etc/apt/sources.list.d/mozilla.list >/dev/null \
     && printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' | sudo tee /etc/apt/preferences.d/mozilla >/dev/null \
     && sudo apt-get update -y >"$S/apt-update2.log" 2>&1 \
     && sudo apt-get install -y firefox firefox-l10n-pt-br >"$S/apt-ff.log" 2>&1; then FF=1; fi
  if [ "$FF" = 1 ]; then
    sudo install -d /usr/lib/firefox/distribution
    sudo tee /usr/lib/firefox/distribution/policies.json >/dev/null << 'POL'
{"policies":{"DisableTelemetry":true,"DisableFirefoxStudies":true,"DontCheckDefaultBrowser":true,
"OverrideFirstRunPage":"","OverridePostUpdatePage":"","NoDefaultBookmarks":true,"DisableFirefoxAccounts":true,
"RequestedLocales":["pt-BR"],"Homepage":{"StartPage":"homepage"},
"Preferences":{"general.smoothScroll":{"Value":false,"Status":"default"},
"browser.tabs.warnOnClose":{"Value":false,"Status":"default"}}}}
POL
    stage "Firefox $(firefox --version 2>/dev/null | head -1) instalado"
  else
    warn "Firefox da Mozilla indisponivel ($(tailsan "$S/apt-ff.log" 2 100))"
  fi

  sudo sed -i 's/^# *pt_BR.UTF-8/pt_BR.UTF-8/' /etc/locale.gen 2>/dev/null || true
  sudo locale-gen pt_BR.UTF-8 >/dev/null 2>&1 || true
  sudo update-locale LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en >/dev/null 2>&1 || true
  sudo ln -sf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime 2>/dev/null || true
  locale -a | grep -qi 'pt_br.utf' && stage "idioma pt_BR.UTF-8 pronto" || warn "locale pt_BR nao foi gerado"
  stage "instalacao concluida em $((SECONDS - T0))s"
}

# ============================================================== ajudantes de start
KW=""
find_kw() {
  local c
  for c in kwriteconfig6 /usr/lib/*/libexec/kf6/kwriteconfig6; do
    if command -v "$c" >/dev/null 2>&1; then KW=$(command -v "$c"); return; fi
    [ -x "$c" ] && { KW=$c; return; }
  done
}
kw() { [ -n "$KW" ] || return 0; QT_QPA_PLATFORM=offscreen "$KW" --file "$1" --group "$2" --key "$3" "${4-}" 2>>"$S/kw.log" || true; }

cleanup_old() {
  pkill -f "[l]inux-desktop.sh supervise" 2>/dev/null || true
  local n
  for n in plasmashell kwin_x11 startplasma-x11 plasma_session ksmserver kded6 kglobalacceld \
           baloo_file dolphin konsole kate spectacle ksystemstats Xvnc; do pkill -u "$(id -u)" -x "$n" 2>/dev/null || true; done
  sleep 1
  rm -f /tmp/.X11-unix/X1 /tmp/.X1-lock "$S/stop" 2>/dev/null || true
}

xvnc_start() {  # $@ = opcoes extras. Sempre VncAuth com a senha do PC; nunca SecurityTypes None.
  nohup Xvnc :1 -geometry "${W}x${H}" -depth 24 -rfbport "$VNC_PORT" -SecurityTypes VncAuth \
    -rfbauth "$HOME/.vnc/passwd" -AlwaysShared -ac "$@" >"$S/xvnc.log" 2>&1 &
  echo $! > "$S/xvnc.pid"
}
xvnc_wait() {
  local i; for i in $(seq 1 20); do
    [ -S /tmp/.X11-unix/X1 ] && return 0
    kill -0 "$(cat "$S/xvnc.pid" 2>/dev/null)" 2>/dev/null || return 1
    sleep 1
  done; return 1
}
boot_xvnc() {
  local FLAGS="-pixelformat rgb888 -AcceptSetDesktopSize -FrameRate 30 -DeferUpdate 10 -CompareFB 2 -dpi 96" MODE=otimizado
  xvnc_start $FLAGS
  if ! xvnc_wait; then
    warn "Xvnc recusou opcoes avancadas: $(tailsan "$S/xvnc.log" 2 120)"
    pkill -x Xvnc 2>/dev/null; sleep 1; rm -f /tmp/.X11-unix/X1 /tmp/.X1-lock
    FLAGS=""; MODE=basico; xvnc_start
    xvnc_wait || { echo "ERRO: Xvnc nao iniciou: $(tailsan "$S/xvnc.log" 3 160)" | tee -a "$D"; return 1; }
  fi
  echo "$MODE" > "$S/xvnc.mode"; echo "$FLAGS" > "$S/xvnc.flags"
  DISPLAY=:1 xsetroot -solid '#12385c' 2>/dev/null || true   # nunca tela preta, nem por um instante
  return 0
}

session_env() {
  export DISPLAY=:1 LANG=pt_BR.UTF-8 LC_ALL=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en TZ=America/Sao_Paulo
  export XDG_SESSION_TYPE=x11 XDG_CURRENT_DESKTOP=KDE XDG_SESSION_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6
  export QT_QUICK_BACKEND=software LIBGL_ALWAYS_SOFTWARE=1 QT_XCB_GL_INTEGRATION=none KWIN_COMPOSE=N
  export GDK_BACKEND=x11 MOZ_ENABLE_WAYLAND=0 NO_AT_BRIDGE=1 QT_QPA_PLATFORM=xcb
  locale -a | grep -qi 'pt_br.utf' || { export LANG=C.UTF-8 LC_ALL=C.UTF-8; warn "sem pt_BR, usando C.UTF-8"; }
  export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
  if [ ! -d "$XDG_RUNTIME_DIR" ]; then
    sudo mkdir -p "$XDG_RUNTIME_DIR" && sudo chown "$(id -u):$(id -g)" "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR" \
      || { export XDG_RUNTIME_DIR=/tmp/runtime-$(id -u); mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"; }
  fi
  if [ -f /etc/xdg/menus/plasma-applications.menu ]; then export XDG_MENU_PREFIX=plasma-; else unset XDG_MENU_PREFIX; fi
}

save_env() {  # para o supervisor e para o status: sem senha
  local SP; SP=$(pgrep -u "$(id -u)" -x plasmashell | head -1)
  [ -n "$SP" ] && export DBUS_SESSION_BUS_ADDRESS=$(tr '\0' '\n' < "/proc/$SP/environ" 2>/dev/null | grep '^DBUS_SESSION_BUS_ADDRESS=' | cut -d= -f2-)
  {
    for v in DISPLAY LANG LC_ALL LANGUAGE TZ XDG_SESSION_TYPE XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP KDE_FULL_SESSION \
             KDE_SESSION_VERSION QT_QUICK_BACKEND LIBGL_ALWAYS_SOFTWARE QT_XCB_GL_INTEGRATION KWIN_COMPOSE GDK_BACKEND \
             MOZ_ENABLE_WAYLAND NO_AT_BRIDGE QT_QPA_PLATFORM XDG_RUNTIME_DIR XDG_MENU_PREFIX DBUS_SESSION_BUS_ADDRESS; do
      [ -n "${!v:-}" ] && printf 'export %s=%q\n' "$v" "${!v}"
    done
    printf 'export W=%s H=%s\n' "$W" "$H"
  } > "$S/env.sh"
}

boot_session() {
  setxkbmap -layout br -model abnt2 2>/dev/null || true
  nohup dbus-launch --exit-with-session startplasma-x11 >"$S/plasma.log" 2>&1 &
  echo $! > "$S/session.pid"
  local i
  for i in $(seq 1 90); do
    if pgrep -u "$(id -u)" -x kwin_x11 >/dev/null && pgrep -u "$(id -u)" -x plasmashell >/dev/null; then return 0; fi
    kill -0 "$(cat "$S/session.pid")" 2>/dev/null || { sleep 2; pgrep -x plasmashell >/dev/null && continue; break; }
    sleep 1
  done
  pgrep -x kwin_x11 >/dev/null || echo "ERRO: kwin_x11 nao iniciou: $(tailsan "$S/plasma.log" 3 150)" | tee -a "$D"
  pgrep -x plasmashell >/dev/null || echo "ERRO: plasmashell nao iniciou" | tee -a "$D"
  pgrep -x kwin_x11 >/dev/null && pgrep -x plasmashell >/dev/null
}

prepare_user() {
  find_kw
  mkdir -p "$HOME/.vnc" "$HOME/Desktop" "$HOME/Documentos" "$HOME/Downloads" "$HOME/Imagens" "$HOME/.config"
  # sessao
  kw startkderc General systemdBoot false          # nao depende de systemd --user (nao existe no runner)
  kw ksplashrc KSplash Engine none; kw ksplashrc KSplash Theme None
  kw klaunchrc BusyCursorSettings Bouncing false
  # janelas: sem compositor (nao ha GPU) e sem animacoes
  kw kwinrc Compositing Enabled false
  kw kwinrc Compositing OpenGLIsUnsafe true
  kw kwinrc org.kde.kdecoration2 ButtonsOnLeft ""
  kw kwinrc org.kde.kdecoration2 ButtonsOnRight IAX
  kw kwinrc Windows FocusPolicy ClickToFocus
  kw kdeglobals KDE AnimationDurationFactor 0
  # servicos que so gastam RAM/CPU num PC temporario
  kw baloofilerc "Basic Settings" Indexing-Enabled false
  kw kwalletrc Wallet Enabled false
  kw kscreenlockerrc Daemon Autolock false
  kw kscreenlockerrc Daemon LockOnResume false
  # aparencia clara e natural, azul tipo Windows 11
  [ -f /usr/share/color-schemes/BreezeLight.colors ] && kw kdeglobals General ColorScheme BreezeLight
  kw kdeglobals General AccentColor "0,120,212"
  kw kdeglobals KDE widgetStyle Breeze
  local ICON=breeze; [ -d /usr/share/icons/Papirus ] && ICON=Papirus
  kw kdeglobals Icons Theme "$ICON"
  if fc-list 2>/dev/null | grep -qi 'Inter'; then
    kw kdeglobals General font "Inter,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
    kw kdeglobals General menuFont "Inter,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
    kw kdeglobals General toolBarFont "Inter,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
    kw kdeglobals WM activeFont "Inter,10,-1,5,700,0,0,0,0,0,0,0,0,0,0,1"
  fi
  kw kcmfonts General forceFontDPI 96
  kw kcmfonts General XftAntialias true
  kw kcmfonts General XftHintStyle hintslight
  kw kcmfonts General XftSubPixel none                # sem franjas coloridas no VNC
  # idioma, teclado, navegador
  kw plasma-localerc Formats LANG pt_BR.UTF-8
  kw kxkbrc Layout Use true; kw kxkbrc Layout LayoutList br; kw kxkbrc Layout Model abnt2
  command -v firefox >/dev/null 2>&1 && kw kdeglobals General BrowserApplication firefox.desktop
  kw kdeglobals General TerminalApplication konsole
  echo "$ICON" > "$S/icons"
}

post_config() {  # depois que o Plasma subiu: painel, menu, papel de parede, atalhos
  local i
  for i in $(seq 1 30); do
    gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
      --method org.freedesktop.DBus.NameHasOwner org.kde.plasmashell 2>/dev/null | grep -q true && break
    sleep 1
  done
  # painel inferior centralizado (referencia visual ao Windows 11), menu, programas fixados, bandeja e relogio
  local JS='var ps = panels(); if (ps.length === 0) { var np = new Panel(); np.location = "bottom"; np.height = 44; np.addWidget("org.kde.plasma.kickoff"); np.addWidget("org.kde.plasma.icontasks"); np.addWidget("org.kde.plasma.marginsseparator"); np.addWidget("org.kde.plasma.systemtray"); np.addWidget("org.kde.plasma.digitalclock"); np.addWidget("org.kde.plasma.showdesktop"); ps = panels(); } var p = ps[0]; p.location = "bottom"; p.height = 44; p.alignment = "center"; p.floating = true; p.widgetIds.forEach(function(id) { var w = p.widgetById(id); if (w.type === "org.kde.plasma.icontasks") { w.currentConfigGroup = ["General"]; w.writeConfig("launchers", ["applications:org.kde.dolphin.desktop", "applications:firefox.desktop", "applications:org.kde.konsole.desktop", "applications:org.kde.kate.desktop", "applications:systemsettings.desktop"]); w.reloadConfig(); } }); print(ps.length);'
  plasma_eval "$JS" >"$S/layout.log" 2>&1 || warn "layout do painel: $(tailsan "$S/layout.log" 2 120)"
  # papel de parede: o do KDE se existir; senao um degrade gerado (nunca preto)
  local WP; WP=$(find /usr/share/wallpapers -path '*/contents/images/*' \( -iname '*.jpg' -o -iname '*.png' -o -iname '*.webp' \) 2>/dev/null \
                 | grep -iE 'next|kubuntu|resolute|altai|1920x1080' | head -1)
  [ -z "$WP" ] && WP=$(find /usr/share/wallpapers -path '*/contents/images/*' \( -iname '*.jpg' -o -iname '*.png' \) 2>/dev/null | head -1)
  if [ -z "$WP" ]; then WP=$(gen_wallpaper) || WP=""; fi
  echo "$WP" > "$S/wallpaper"
  if [ -n "$WP" ] && command -v plasma-apply-wallpaperimage >/dev/null 2>&1; then
    plasma-apply-wallpaperimage "$WP" >>"$S/layout.log" 2>&1 || warn "plasma-apply-wallpaperimage falhou"
  elif [ -n "$WP" ]; then
    local JW='var ds = desktops(); for (var i = 0; i < ds.length; i++) { ds[i].wallpaperPlugin = "org.kde.image"; ds[i].currentConfigGroup = ["Wallpaper", "org.kde.image", "General"]; ds[i].writeConfig("Image", "file://'"$WP"'"); }'
    plasma_eval "$JW" >>"$S/layout.log" 2>&1 || true
  fi
  # atalhos na area de trabalho
  local f
  for f in org.kde.dolphin org.kde.konsole org.kde.kate firefox; do
    [ -f "/usr/share/applications/$f.desktop" ] && { cp "/usr/share/applications/$f.desktop" "$HOME/Desktop/"; chmod +x "$HOME/Desktop/$f.desktop"; }
  done
  command -v xdg-settings >/dev/null 2>&1 && command -v firefox >/dev/null 2>&1 && xdg-settings set default-web-browser firefox.desktop 2>/dev/null || true
  kbuildsycoca6 >/dev/null 2>&1 || true
}

gen_wallpaper() {
  local IMB; IMB=$(command -v magick || command -v convert) || return 1
  local f="$HOME/Imagens/efemero.png"
  "$IMB" -size 1920x1080 gradient:'#0f3057-#2a9d8f' "$f" 2>/dev/null && echo "$f"
}

plasma_eval() {  # $1 = JavaScript do Plasma, sem aspas simples
  [ -f "$S/env.sh" ] && . "$S/env.sh"
  timeout 25 gdbus call --session --dest org.kde.plasmashell --object-path /PlasmaShell \
    --method org.kde.PlasmaShell.evaluateScript "'$1'"
}

# ============================================================== verificacoes (start e status)
FAILS=0; WARNS=0
res() { # nivel nome detalhe
  case "$1" in FAIL) FAILS=$((FAILS+1)) ;; WARN) WARNS=$((WARNS+1)) ;; esac
  printf '%-5s %s: %s\n' "$1" "$2" "$3"
}
vnc_pass() { printf '%s' "${PASS:-$(cat "$S/.vncpass" 2>/dev/null)}"; }

run_checks() {
  FAILS=0; WARNS=0
  [ -f "$S/env.sh" ] && . "$S/env.sh"
  export DISPLAY=:1
  local o

  # --- processos da sessao
  pgrep -u "$(id -u)" -x Xvnc >/dev/null && res PASS "Xvnc" "rodando ($(cat "$S/xvnc.mode" 2>/dev/null))" || res FAIL "Xvnc" "nao esta rodando"
  pgrep -u "$(id -u)" -x kwin_x11 >/dev/null && res PASS "KWin (gerenciador de janelas)" "rodando" || res FAIL "KWin" "kwin_x11 nao esta rodando"
  pgrep -u "$(id -u)" -x plasmashell >/dev/null && res PASS "Plasma" "plasmashell rodando" || res FAIL "Plasma" "plasmashell nao esta rodando"

  # --- VNC: sem acesso anonimo, com senha
  local cmd; cmd=$(pgrep -a -u "$(id -u)" -x Xvnc 2>/dev/null | head -1)
  if echo "$cmd" | grep -q 'SecurityTypes VncAuth' && ! echo "$cmd" | grep -qi 'SecurityTypes[= ]*None'; then
    res PASS "VNC so com senha" "Xvnc iniciado com VncAuth"
  else res FAIL "VNC so com senha" "Xvnc fora do modo VncAuth"; fi
  o=$(rfb types 127.0.0.1 "$VNC_PORT" 2>&1)
  case "$o" in
    "types=2") res PASS "VNC sem acesso anonimo" "servidor oferece apenas autenticacao por senha" ;;
    types=*)   res FAIL "VNC sem acesso anonimo" "tipos oferecidos: ${o#types=} (esperado so 2)" ;;
    *)         res FAIL "VNC responde" "$(printf '%s' "$o" | san 100)" ;;
  esac
  if [ "$(rfb selftest 2>&1)" = "des=ok" ]; then
    o=$(rfb badlogin 127.0.0.1 "$VNC_PORT" 2>&1)
    [ "$o" = "badauth=recusada" ] && res PASS "Senha errada e recusada" "ok" || res FAIL "Senha errada e recusada" "$(printf '%s' "$o" | san 80)"
    o=$(EFEMERO_VNC_PASS="$(vnc_pass)" rfb login 127.0.0.1 "$VNC_PORT" "$S/tela-vnc.png" 2>&1)
    if echo "$o" | grep -q '^auth=ok'; then
      res PASS "Login VNC com a senha do PC" "$(echo "$o" | head -1) (imagem lida pelo protocolo VNC)"
      local lum dark; lum=$(echo "$o" | sed -n 's/.*lum=\([0-9]*\).*/\1/p'); dark=$(echo "$o" | sed -n 's/.*dark=\([0-9]*\)%.*/\1/p')
      if [ -n "$lum" ] && [ "$lum" -ge 20 ] && [ "${dark:-100}" -lt 85 ]; then
        res PASS "Tela nao esta preta" "luminosidade $lum/255, pixels escuros ${dark}% ($(echo "$o" | sed -n 's/.*rgb=\([0-9,]*\).*/RGB medio \1/p'))"
      else res FAIL "Tela nao esta preta" "luminosidade ${lum:-?}/255, pixels escuros ${dark:-?}%"; fi
    else
      res FAIL "Login VNC com a senha do PC" "$(printf '%s' "$o" | san 100)"
    fi
  else
    res WARN "Teste de login VNC" "sem backend DES (instale python3-cryptography); so foi verificado que o servidor exige senha"
    import -display :1 -window root "$S/tela-x11.png" 2>/dev/null
    local IM; IM=$(command -v magick || command -v convert)
    local m; m=$("$IM" "$S/tela-x11.png" -format '%[fx:int(255*(0.2126*mean.r+0.7152*mean.g+0.0722*mean.b))]' info: 2>/dev/null)
    [ -n "$m" ] && [ "$m" -ge 20 ] && res PASS "Tela nao esta preta (X11)" "luminosidade $m/255" || res FAIL "Tela nao esta preta (X11)" "luminosidade ${m:-?}/255"
  fi

  # --- painel, menu e papel de parede via Plasma
  o=$(plasma_eval 'var ps = panels(); var t = []; if (ps.length > 0) { ps[0].widgetIds.forEach(function(i) { t.push(ps[0].widgetById(i).type); }); } print(ps.length + "|" + t.join(","));' 2>&1)
  local np; np=$(echo "$o" | grep -o '[0-9]*|' | head -1 | tr -d '|')
  if [ -n "$np" ] && [ "$np" -ge 1 ]; then
    res PASS "Painel" "$np painel(is) ativo(s)"
    echo "$o" | grep -Eq 'org\.kde\.plasma\.(kickoff|kicker|kickerdash)' && res PASS "Menu de aplicativos" "widget do menu presente no painel" || res FAIL "Menu de aplicativos" "sem widget de menu no painel"
    echo "$o" | grep -q 'org.kde.plasma.digitalclock' && res PASS "Relogio e bandeja" "presentes no painel" || res WARN "Relogio" "widget de relogio ausente"
  else res FAIL "Painel" "nenhum painel do Plasma ($(printf '%s' "$o" | san 90))"; fi
  local wp; wp=$(cat "$S/wallpaper" 2>/dev/null)
  [ -n "$wp" ] && [ -f "$wp" ] && res PASS "Papel de parede" "$(basename "$wp")" || res WARN "Papel de parede" "arquivo de imagem nao encontrado"
  [ -f /usr/share/applications/org.kde.dolphin.desktop ] && [ -f /usr/share/applications/org.kde.konsole.desktop ] && [ -f /etc/xdg/menus/plasma-applications.menu ] \
    && res PASS "Menu de aplicativos (arquivos)" "plasma-applications.menu e atalhos presentes" || res WARN "Menu de aplicativos (arquivos)" "arquivo do menu ou atalhos ausentes"

  [ "${SKIP_APPS:-0}" = 1 ] || run_app_checks

  # --- uso de recursos (informativo)
  res INFO "Recursos" "RAM usada $(free -m | awk '/Mem:/{print $3}') MB, CPU ocupada $((100 - $(vmstat 1 3 2>/dev/null | tail -n 2 | awk '{s+=$15} END{printf "%.0f", s/NR}')))%"
  [ "$FAILS" = 0 ]
}

run_app_checks() {  # avisos: aplicativos nao impedem o desktop de funcionar
  export DISPLAY=:1
  local x
  smoke dolphin "dolphin --new-window $HOME" dolphin
  smoke konsole "konsole" konsole
  command -v firefox >/dev/null 2>&1 && res PASS "Firefox" "$(firefox --version 2>/dev/null | head -1)" || res WARN "Firefox" "nao instalado"
  for x in kate ark spectacle systemsettings plasma-systemmonitor; do command -v "$x" >/dev/null 2>&1 || res WARN "Aplicativo $x" "nao instalado"; done

}

smoke() {  # nome comando classe
  local name=$1 cmd=$2 cls=$3 i ok=0
  command -v "$name" >/dev/null 2>&1 || { res WARN "$name" "nao instalado"; return; }
  nohup $cmd >"$S/app-$name.log" 2>&1 &
  for i in $(seq 1 20); do
    xdotool search --onlyvisible --class "$cls" >/dev/null 2>&1 && { ok=1; break; }
    sleep 1
  done
  if [ "$ok" = 1 ]; then res PASS "$name abre" "janela visivel"; else res WARN "$name abre" "sem janela em 20s ($(tailsan "$S/app-$name.log" 2 90))"; fi
  pkill -u "$(id -u)" -x "$name" 2>/dev/null || true
}

# ============================================================== start / stop / supervisor
do_start() {
  local T0=$SECONDS
  PASS=${PASS:-$(openssl rand -hex 4)}
  echo "::add-mask::$PASS"
  [ -n "${GITHUB_ENV:-}" ] && echo "PASS=$PASS" >> "$GITHUB_ENV"
  ( umask 077; printf '%s' "$PASS" > "$S/.vncpass" )
  mkdir -p "$HOME/.vnc"
  printf '%s\n' "$PASS" | vncpasswd -f > "$HOME/.vnc/passwd" 2>>"$D" || fail "vncpasswd falhou"
  chmod 600 "$HOME/.vnc/passwd"; [ -s "$HOME/.vnc/passwd" ] || fail "arquivo de senha VNC vazio"

  stage "limpando sessoes antigas"
  cleanup_old
  write_rfbcheck
  session_env
  prepare_user

  stage "Xvnc ${W}x${H} 24 bits, VNC com senha"
  boot_xvnc || fail "Xvnc nao iniciou"
  stage "iniciando KDE Plasma 6 (X11, renderizacao por software)"
  boot_session || { echo "ERRO: sessao Plasma incompleta: $(tailsan "$S/plasma.log" 4 200)" | tee -a "$D"; fail "KDE Plasma nao iniciou"; }
  save_env
  sleep 3
  stage "aplicando painel, tema e papel de parede"
  post_config
  save_env

  # verificacao final: tenta algumas vezes, pois o Plasma ainda pode estar terminando de carregar
  local attempt OUT=""
  for attempt in 1 2 3; do
    OUT=$(SKIP_APPS=1 run_checks); local rc=$?
    echo "$OUT" > "$S/checks.txt"
    [ "$rc" = 0 ] && break
    stage "verificacao $attempt/3 com falhas; aguardando"; sleep 12
  done
  if ! echo "$OUT" | grep -q '^FAIL'; then
    OUT="$OUT"$'\n'"$(run_app_checks)"; echo "$OUT" > "$S/checks.txt"   # Dolphin, Konsole, Firefox: uma vez so
  fi
  echo "$OUT" | grep -E '^(FAIL|WARN)' | while IFS= read -r l; do warn "$(printf '%s' "$l" | san 150)"; done
  if echo "$OUT" | grep -q '^FAIL'; then
    echo "$OUT" | grep '^FAIL' | head -3 | while IFS= read -r l; do echo "ERRO: $(printf '%s' "$l" | san 160)" | tee -a "$D"; done
    fail "o desktop KDE nao passou nas verificacoes (veja os itens FAIL)"
  fi

  # mantem a sessao viva e encerra no fim do tempo do PC
  echo $(( $(date +%s) + ${MINUTES:-60} * 60 + 900 )) > "$S/deadline"
  setsid nohup bash "$SELF" supervise >>"$S/supervisor.log" 2>&1 < /dev/null &
  printf 'boot_s=%s\nram_mb=%s\nmodo=%s\nicones=%s\nresolucao=%sx%s\nplasma=%s\n' \
    "$((SECONDS - T0))" "$(free -m | awk '/Mem:/{print $3}')" "$(cat "$S/xvnc.mode")" "$(cat "$S/icons")" "$W" "$H" \
    "$(plasmashell --version 2>/dev/null | awk '{print $2}')" > "$S/metrics.txt"
  stage "desktop KDE pronto em $((SECONDS - T0))s, $(grep -c '^PASS' "$S/checks.txt") verificacoes ok"
}

do_stop() {
  touch "$S/stop"
  pkill -f "[l]inux-desktop.sh supervise" 2>/dev/null || true
  local n; for n in plasmashell kwin_x11 startplasma-x11 plasma_session ksmserver kded6 kglobalacceld baloo_file dolphin konsole Xvnc; do
    pkill -u "$(id -u)" -x "$n" 2>/dev/null || true
  done
  sleep 1
  pkill -9 -u "$(id -u)" -x Xvnc 2>/dev/null || true
  rm -f /tmp/.X11-unix/X1 /tmp/.X1-lock
  slog "sessao encerrada"
}

do_supervise() {
  slog "supervisor iniciado (pid $$)"
  local deadline; deadline=$(cat "$S/deadline" 2>/dev/null || echo 0)
  while :; do
    [ -f "$S/stop" ] && { slog "parada solicitada"; exit 0; }
    if [ "$deadline" -gt 0 ] && [ "$(date +%s)" -ge "$deadline" ]; then slog "tempo do PC esgotado: encerrando"; do_stop; exit 0; fi
    [ -f "$S/env.sh" ] && . "$S/env.sh"
    if ! pgrep -u "$(id -u)" -x Xvnc >/dev/null; then
      slog "Xvnc caiu: reiniciando VNC e sessao"
      rm -f /tmp/.X11-unix/X1 /tmp/.X1-lock
      PASS=$(cat "$S/.vncpass" 2>/dev/null); boot_xvnc && session_env && boot_session && save_env && slog "sessao restaurada" || slog "falha ao restaurar"
    else
      pgrep -u "$(id -u)" -x kwin_x11 >/dev/null || { slog "kwin_x11 caiu: reiniciando"; (DISPLAY=:1 nohup kwin_x11 --replace >"$S/kwin.log" 2>&1 &); }
      pgrep -u "$(id -u)" -x plasmashell >/dev/null || { slog "plasmashell caiu: reiniciando"; (DISPLAY=:1 nohup plasmashell --replace >"$S/plasmashell.log" 2>&1 &); }
    fi
    sleep 10
  done
}

do_status() {
  [ -d "$S" ] || { echo "FAIL desktop: nunca foi iniciado (rode: start)"; exit 1; }
  [ -f "$S/rfbcheck.py" ] || write_rfbcheck
  session_env
  local out rc; out=$(run_checks); rc=$?
  echo "$out"
  echo "---"; echo "resumo: $(echo "$out" | grep -c '^FAIL') falha(s), $(echo "$out" | grep -c '^WARN') aviso(s)"
  exit "$rc"
}

do_resize() {
  local r=${1:-}; [[ "$r" =~ ^[0-9]{3,4}x[0-9]{3,4}$ ]] || fail "uso: resize LARGURAxALTURA (ex.: 1600x900)"
  DISPLAY=:1 xrandr --fb "$r" 2>>"$D" || fail "xrandr nao conseguiu mudar para $r"
  sed -i "s/^export W=.*/export W=${r%x*} H=${r#*x}/" "$S/env.sh" 2>/dev/null || true
  stage "resolucao alterada para $r"
}

case "${1:-}" in
  install)   do_install ;;
  start)     do_start ;;
  status)    do_status ;;
  stop)      do_stop ;;
  supervise) do_supervise ;;
  resize)    do_resize "${2:-}" ;;
  *)         fail "uso: linux-desktop.sh install|start|status|stop|resize LARGURAxALTURA" ;;
esac
