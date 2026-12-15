name: pc
on:
  workflow_dispatch:
    inputs:
      pc_id: { required: true }
      secret: { required: true }
      minutes: { required: true }
      os: { required: true, default: linux }

env:
  SB: https://hnmhyyhsfvvhhkmpgfuf.supabase.co
  KEY: ${{ secrets.SUPABASE_ANON_KEY }}
  PC_ID: ${{ inputs.pc_id }}
  SECRET: ${{ inputs.secret }}
  MINUTES: ${{ inputs.minutes }}

jobs:
  # ================= LINUX (RealVNC Viewer) =================
  linux:
    if: ${{ inputs.os != 'windows' }}
    runs-on: ubuntu-26.04
    timeout-minutes: 300
    steps:
      - name: Preparar funcoes de diagnostico
        run: |
          cat > /tmp/lib.sh << 'LIB'
          D=/tmp/pc-diag.log
          stage() { echo "etapa: $1" | tee -a "$D"; }
          fail()  { echo "ERRO: $1" | tee -a "$D"; exit 1; }
          trap 'echo "ERRO: comando falhou na linha $LINENO: $BASH_COMMAND" >> "$D"' ERR
          LIB

      - name: Baixar scripts do repositorio
        uses: actions/checkout@v4
        with:
          sparse-checkout: scripts
          sparse-checkout-cone-mode: true

      - name: Instalar Xubuntu 26.04 (XFCE) e navegador
        id: pacotes
        timeout-minutes: 15
        run: bash scripts/linux-desktop.sh install

      - name: Iniciar servidor VNC e desktop
        id: vnc
        timeout-minutes: 6
        run: bash scripts/linux-desktop.sh start

      - name: Abrir tunel e testar acesso externo
        id: tunel
        timeout-minutes: 8
        run: |
          source /tmp/lib.sh
          LOCAL=5901
          clean() { sed 's/\x1b\[[0-9;]*m//g' "$1" 2>/dev/null || true; }
          parse() { clean "$1" | grep -oE 'listening at [a-z0-9.-]+:[0-9]+|tcp://[a-z0-9.-]+:[0-9]+|from serveo\.net:[0-9]+' | head -1 | sed -E 's#^(listening at |tcp://|from )##' || true; }
          check() {
            for i in $(seq 1 6); do
              B=$(timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2; head -c 11 <&3" 2>/dev/null || true)
              case "$B" in RFB*) return 0 ;; esac
              sleep 3
            done
            return 1
          }
          SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ServerAliveInterval=30 -o ConnectTimeout=15"
          stage "download bore"
          curl -fsSL -o bore.tgz https://github.com/ekzhang/bore/releases/download/v0.5.1/bore-v0.5.1-x86_64-unknown-linux-musl.tar.gz || stage "bore indisponivel para download"
          tar xzf bore.tgz 2>/dev/null || true
          OK=0; VIA=""; IP=""; TP=""
          for prov in bore pinggy:a.pinggy.io pinggy:free.pinggy.io; do
            stage "tunel: $prov"
            pkill -x bore 2>/dev/null || true
            pkill -f 'ssh .*-R' 2>/dev/null || true
            rm -f t.log
            case "$prov" in
              bore)     nohup ./bore local $LOCAL --to bore.pub > t.log 2>&1 & ;;
              pinggy:*) nohup ssh -p 443 $SSHO -R0:localhost:$LOCAL "tcp@${prov#pinggy:}" < /dev/null > t.log 2>&1 & ;;
              serveo)   nohup ssh $SSHO -R 0:localhost:$LOCAL serveo.net < /dev/null > t.log 2>&1 & ;;
            esac
            P=""
            for i in $(seq 1 12); do
              P=$(parse t.log)
              [ -n "$P" ] && break
              sleep 2
            done
            if [ -z "$P" ]; then
              stage "$prov sem porta: $(clean t.log | tail -n 2 | tr '\n"\\' '   ' | cut -c1-110)"
              continue
            fi
            TH=${P%:*}; TP=${P##*:}
            IP=$(getent ahostsv4 "$TH" | awk '{print $1; exit}')
            [ -n "$IP" ] || IP=$TH
            if check "$IP" "$TP"; then OK=1; VIA=${prov%%:*}; break; fi
            stage "$prov abriu a porta mas o VNC nao respondeu"
          done
          [ "$OK" = 1 ] || fail "nenhum tunel funcionou (bore e pinggy)"
          echo "HOST=$IP:$TP" >> "$GITHUB_ENV"
          echo "VIA=$VIA" >> "$GITHUB_ENV"
          stage "tunel verificado via $VIA"

      
      - name: Avisar que esta pronto
        id: pronto
        timeout-minutes: 1
        run: |
          source /tmp/lib.sh

          [ -n "${HOST:-}" ] || fail "HOST nao foi definido"
          [ -n "${VNC_PASSWORD:-}" ] || fail "VNC_PASSWORD nao chegou do linux-desktop.sh"
          [ -n "${VIA:-}" ] || fail "VIA nao foi definida"

          echo "::add-mask::$VNC_PASSWORD"

          BODY=$(jq -n \
            --arg id "$PC_ID" \
            --arg secret "$SECRET" \
            --arg host "$HOST" \
            --arg password "$VNC_PASSWORD" \
            --arg via "$VIA" \
            '{
              p_id: $id,
              p_secret: $secret,
              p_url: $host,
              p_info: {
                host: $host,
                password: $password,
                via: $via
              }
            }')

          R=$(curl -sS -o /tmp/pc-ready-response.txt -w '%{http_code}' \
            "$SB/rest/v1/rpc/pc_ready" \
            -H "apikey: $KEY" \
            -H "Content-Type: application/json" \
            -d "$BODY")

          [ "$R" = "204" ] || [ "$R" = "200" ] || fail "Supabase respondeu HTTP $R ao avisar: $(cat /tmp/pc-ready-response.txt | cut -c1-200)"

          stage "PC registrado no Supabase com senha VNC"


      - name: AnyDesk em ambiente separado (opcional, independente do RealVNC)
        id: anydesk
        continue-on-error: true
        timeout-minutes: 15
        run: bash scripts/linux-anydesk.sh start

      - name: AnyDesk - registrar indisponivel se a etapa nao terminou
        if: steps.anydesk.outcome != 'success'
        continue-on-error: true
        run: |
          if [ ! -f /tmp/efemero-ad/report-attempted ]; then
            curl -sS --max-time 20 -o /dev/null "$SB/rest/v1/rpc/pc_anydesk" \\
              -H "apikey: $KEY" -H "Content-Type: application/json" \\
              -d "{\\"p_id\\":\\"$PC_ID\\",\\"p_secret\\":\\"$SECRET\\",\\"p_anydesk\\":{\\"status\\":\\"indisponivel\\",\\"motivo\\":\\"a configuracao do AnyDesk nao terminou (tempo esgotado ou erro inesperado)\\"}}"
          fi

      - name: Manter ligado
        id: espera
        run: |
          END=$(( $(date +%s) + MINUTES * 60 ))
          while [ "$(date +%s)" -lt "$END" ]; do
            S=$(curl -s --max-time 15 "$SB/rest/v1/rpc/pc_status" -H "apikey: $KEY" -H "Content-Type: application/json" \
              -d "{\"p_id\":\"$PC_ID\",\"p_secret\":\"$SECRET\"}" | tr -d '"')
            echo "status: $S"
            case "$S" in apagado|expirado|erro|null) break ;; esac
            sleep 20
          done
          curl -s "$SB/rest/v1/rpc/pc_end" -H "apikey: $KEY" -H "Content-Type: application/json" \
            -d "{\"p_id\":\"$PC_ID\",\"p_secret\":\"$SECRET\"}"

      - name: Encerrar o ambiente separado do AnyDesk
        if: always()
        continue-on-error: true
        run: |
          [ -f scripts/linux-anydesk.sh ] && bash scripts/linux-anydesk.sh stop || true

      - name: Registrar falha no site
        if: failure()
        env:
          STEPS: "pacotes=${{ steps.pacotes.outcome }} vnc=${{ steps.vnc.outcome }} tunel=${{ steps.tunel.outcome }} pronto=${{ steps.pronto.outcome }} espera=${{ steps.espera.outcome }}"
        run: |
          DIAG=$(tail -n 10 /tmp/pc-diag.log 2>/dev/null | tr '\n' '|' | tr -cd '[:print:]' | tr -d '"\\' | cut -c1-480)
          [ -n "$PASS" ] && DIAG=${DIAG//$PASS/***}
          curl -s "$SB/rest/v1/rpc/pc_fail" -H "apikey: $KEY" -H "Content-Type: application/json" \
            -d "{\"p_id\":\"$PC_ID\",\"p_secret\":\"$SECRET\",\"p_msg\":\"linux: $STEPS :: $DIAG\"}"

  # ================= WINDOWS (Windows App / RDP) =================
  windows:
    if: ${{ inputs.os == 'windows' }}
    runs-on: windows-latest
    timeout-minutes: 300
    defaults:
      run:
        shell: pwsh
    steps:
      - name: Preparar usuario e RDP
        id: rdp
        timeout-minutes: 8
        run: |
          $ErrorActionPreference = 'Stop'
          $diag = Join-Path $env:RUNNER_TEMP 'pc-diag.txt'
          function Stage($n) { Add-Content -Path $diag -Value "etapa: $n"; Write-Host "etapa: $n" }
          try {
            Stage "versao: $([System.Environment]::OSVersion.VersionString)"
            Stage "senha"
            $pass = (-join ((48..57)+(65..90)+(97..122) | Get-Random -Count 12 | ForEach-Object {[char]$_})) + "aA1!"
            Write-Output "::add-mask::$pass"
            "PASS=$pass" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8

            Stage "usuario"
            $sec = ConvertTo-SecureString $pass -AsPlainText -Force
            if (Get-LocalUser -Name pc -ErrorAction SilentlyContinue) { Set-LocalUser -Name pc -Password $sec }
            else { New-LocalUser -Name pc -Password $sec -PasswordNeverExpires | Out-Null }
            Stage "grupos"
            foreach ($sid in 'S-1-5-32-544','S-1-5-32-555') {
              try { Add-LocalGroupMember -SID $sid -Member pc -ErrorAction Stop }
              catch {
                $gname = (New-Object System.Security.Principal.SecurityIdentifier $sid).Translate([System.Security.Principal.NTAccount]).Value.Split('\')[-1]
                $null = net localgroup "$gname" pc /add
              }
            }
            foreach ($sid in 'S-1-5-32-544','S-1-5-32-555') {
              $m = Get-LocalGroupMember -SID $sid -ErrorAction Stop | Where-Object { $_.Name -like '*\pc' }
              if (-not $m) { throw "usuario pc nao entrou no grupo $sid" }
            }

            Stage "registro RDP"
            Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0 -Force

            Stage "firewall"
            $null = netsh advfirewall firewall add rule name="Efemero-RDP" dir=in action=allow protocol=TCP localport=3389
            if ($LASTEXITCODE -ne 0) { throw "netsh falhou com codigo $LASTEXITCODE" }

            Stage "servico TermService"
            Set-Service -Name TermService -StartupType Automatic
            Start-Service -Name TermService
            (Get-Service TermService).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))

            Stage "porta 3389"
            $listen = $false
            for ($i = 0; $i -lt 20; $i++) {
              if (Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue) { $listen = $true; break }
              Start-Sleep -Seconds 2
            }
            if (-not $listen) { throw "nada ouvindo na porta 3389" }

            Stage "RDP ok"
            $global:LASTEXITCODE = 0
          } catch {
            Add-Content -Path $diag -Value ("ERRO: " + $_.Exception.Message)
            Write-Host ("ERRO: " + $_.Exception.Message)
            throw
          }

      - name: Abrir tunel e testar acesso externo
        id: tunel
        timeout-minutes: 12
        run: |
          $ErrorActionPreference = 'Stop'
          $diag = Join-Path $env:RUNNER_TEMP 'pc-diag.txt'
          function Stage($n) { Add-Content -Path $diag -Value "etapa: $n"; Write-Host "etapa: $n" }
          function Short($t, $n) {
            $t = (("$t" -replace '[^\x20-\x7E]', ' ') -replace '\s+', ' ' -replace '["\\]', '').Trim()
            if ($t.Length -gt $n) { return $t.Substring(0, $n) } else { return $t }
          }
          function Tail($t, $n) {
            $t = (("$t" -replace '[^\x20-\x7E]', ' ') -replace '\s+', ' ' -replace '["\\]', '').Trim()
            if ($t.Length -gt $n) { return $t.Substring($t.Length - $n) } else { return $t }
          }
          function Test-Rdp($h, $p) {
            try {
              $c = New-Object System.Net.Sockets.TcpClient
              $c.ReceiveTimeout = 5000; $c.SendTimeout = 5000
              $c.Connect($h, [int]$p)
              $s = $c.GetStream()
              [byte[]]$req = 0x03,0x00,0x00,0x13,0x0e,0xe0,0x00,0x00,0x00,0x00,0x00,0x01,0x00,0x08,0x00,0x00,0x00,0x00,0x00
              $s.Write($req, 0, $req.Length)
              $buf = New-Object byte[] 4
              $n = $s.Read($buf, 0, 4)
              $c.Close()
              return ($n -ge 1 -and $buf[0] -eq 3)
            } catch { return $false }
          }
          function Clean($f) {
            if (-not (Test-Path $f)) { return '' }
            $c = Get-Content $f -Raw
            if (-not $c) { return '' }
            return ($c -replace '\x1b\[[0-9;]*[A-Za-z]', '')
          }
          function Api-Text {
            try { return (Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 -Uri 'http://127.0.0.1:4300/urls').Content } catch { return '' }
          }
          function Parse-Tunnel($extra) {
            $t = (Clean 't.out') + (Clean 't.err') + $extra
            $m = [regex]::Match($t, 'tcp://([a-zA-Z0-9.-]+):(\d+)')
            if ($m.Success) { return @($m.Groups[1].Value.ToLower(), $m.Groups[2].Value) }
            return $null
          }
          try {
            Stage "RDP local"
            if (-not (Test-Rdp "127.0.0.1" 3389)) { throw "3389 local nao respondeu como RDP" }
            Stage ("ssh: " + (Short ((ssh -V 2>&1) | Out-String) 60))
            $key = Join-Path $env:RUNNER_TEMP 'pinggy_key'
            Remove-Item $key,"$key.pub" -ErrorAction SilentlyContinue
            Start-Process -FilePath ssh-keygen -ArgumentList '-t','ed25519','-N','""','-f',$key,'-q' -Wait -NoNewWindow
            if (-not (Test-Path $key)) { throw "ssh-keygen nao gerou a chave" }
            Stage "chave ssh gerada"

            $ok = $false; $ip = ""; $tp = ""
            foreach ($prov in @('api:a.pinggy.io', 'api:free.pinggy.io', 'shell:a.pinggy.io', 'shell:free.pinggy.io')) {
              if ($ok) { break }
              $mode, $h = $prov.Split(':')
              Stage "tunel: $prov"
              Get-Process ssh -ErrorAction SilentlyContinue | Stop-Process -Force
              Remove-Item t.out,t.err -ErrorAction SilentlyContinue
              $ssho = "-v -o BatchMode=yes -o IdentitiesOnly=yes -i `"$key`" -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL -o ServerAliveInterval=30 -o ConnectTimeout=15"
              if ($mode -eq 'api') { $cmd = "ssh -p 443 $ssho -N -L4300:localhost:4300 -R0:localhost:3389 tcp@$h < NUL > t.out 2> t.err" }
              else { $cmd = "ssh -p 443 $ssho -R0:localhost:3389 tcp@$h < NUL > t.out 2> t.err" }
              try { $null = Start-Process -FilePath cmd.exe -ArgumentList '/c', $cmd -WorkingDirectory (Get-Location).Path -WindowStyle Hidden }
              catch { Stage "$prov nao iniciou: $($_.Exception.Message)"; continue }

              $r = $null; $extra = ''
              for ($i = 0; $i -lt 12 -and -not $r; $i++) {
                if ($mode -eq 'api') { $extra = Api-Text }
                $r = Parse-Tunnel $extra
                if (-not $r) { Start-Sleep -Seconds 2 }
              }
              if (-not $r) {
                $alive = @(Get-Process ssh -ErrorAction SilentlyContinue).Count
                Stage ("$prov sem URL | ssh vivo=$alive | out=[" + (Tail (Clean 't.out') 60) + "] err=[" + (Tail (Clean 't.err') 190) + "] api=[" + (Short $extra 80) + "]")
                continue
              }
              $th = $r[0]; $tp = $r[1]
              try { $ip = ([System.Net.Dns]::GetHostAddresses($th) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1).IPAddressToString } catch { $ip = "" }
              if (-not $ip) { $ip = $th }
              for ($i = 0; $i -lt 6 -and -not $ok; $i++) {
                if (Test-Rdp $ip $tp) { $ok = $true } else { Start-Sleep -Seconds 3 }
              }
              if (-not $ok) { Stage "$prov abriu $th`:$tp mas o RDP nao respondeu" }
            }
            if (-not $ok) { throw "nenhum tunel funcionou (pinggy)" }
            "HOST=${ip}:$tp" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            "VIA=pinggy" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            Stage "tunel verificado via pinggy"
          } catch {
            Add-Content -Path $diag -Value ("ERRO: " + $_.Exception.Message)
            Write-Host ("ERRO: " + $_.Exception.Message)
            throw
          }

      - name: Avisar que esta pronto
        id: pronto
        timeout-minutes: 1
        run: |
          $body = @{ p_id = $env:PC_ID; p_secret = $env:SECRET; p_url = $env:HOST; p_info = @{ host = $env:HOST; user = "pc"; password = $env:PASS; via = $env:VIA } } | ConvertTo-Json -Depth 5
          $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$env:SB/rest/v1/rpc/pc_ready" -Headers @{ apikey = $env:KEY } -ContentType "application/json" -Body $body
          if ($r.StatusCode -ne 200 -and $r.StatusCode -ne 204) { throw "Supabase respondeu HTTP $($r.StatusCode)" }

      - name: AnyDesk (opcional, independente do RDP)
        id: anydesk
        continue-on-error: true
        timeout-minutes: 10
        run: |
          $ErrorActionPreference = 'Stop'
          $adpw = $null
          function Report($obj) {
            $body = @{ p_id = $env:PC_ID; p_secret = $env:SECRET; p_anydesk = $obj } | ConvertTo-Json -Depth 5
            return Invoke-RestMethod -Method Post -Uri "$env:SB/rest/v1/rpc/pc_anydesk" -Headers @{ apikey = $env:KEY } -ContentType 'application/json' -Body $body -TimeoutSec 20
          }
          function Unavailable($m) {
            $m = (("$m" -replace '[^\x20-\x7E]', ' ') -replace '["\\]', '').Trim()
            if ($adpw) { $m = $m.Replace($adpw, '***') }
            if ($m.Length -gt 180) { $m = $m.Substring(0, 180) }
            Write-Host "AnyDesk indisponivel: $m"
            try {
              $null = Report @{ status = 'indisponivel'; motivo = $m }
              New-Item -ItemType File -Path (Join-Path $env:RUNNER_TEMP 'anydesk-report-attempted') -Force | Out-Null
            } catch {}
            throw "AnyDesk indisponivel"
          }
          Write-Host "etapa: instalando AnyDesk"
          $dir = 'C:\Program Files (x86)\AnyDesk'
          $exe = Join-Path $dir 'AnyDesk.exe'
          $dl = Join-Path $env:RUNNER_TEMP 'AnyDesk.exe'
          try { Invoke-WebRequest -UseBasicParsing -Uri 'https://download.anydesk.com/AnyDesk.exe' -OutFile $dl -TimeoutSec 180 }
          catch { Unavailable "download do instalador falhou: $($_.Exception.Message)" }
          $sig = Get-AuthenticodeSignature -FilePath $dl
          if ($sig.Status -ne 'Valid' -or "$($sig.SignerCertificate.Subject)" -notmatch 'AnyDesk') { Unavailable "assinatura digital do instalador invalida ($($sig.Status))" }
          $null = Start-Process -FilePath $dl -ArgumentList "--install `"$dir`" --start-with-win --silent" -Wait -PassThru
          for ($i = 0; $i -lt 30 -and -not (Test-Path $exe); $i++) { Start-Sleep -Seconds 2 }
          if (-not (Test-Path $exe)) { Unavailable "a instalacao nao criou o AnyDesk.exe" }

          Write-Host "etapa: configurando acesso nao assistido"
          $svc = $null
          for ($i = 0; $i -lt 20 -and -not $svc; $i++) { $svc = Get-Service -Name AnyDesk -ErrorAction SilentlyContinue; if (-not $svc) { Start-Sleep -Seconds 2 } }
          if (-not $svc) { Unavailable "o servico AnyDesk nao foi criado" }
          if ($svc.Status -ne 'Running') { Start-Service -Name AnyDesk }
          (Get-Service -Name AnyDesk).WaitForStatus('Running', [TimeSpan]::FromSeconds(45))

          $online = $false; $supported = $false; $st = ''
          for ($i = 0; $i -lt 45 -and -not $online; $i++) {
            $st = ((& $exe --get-status | Out-String).Trim()).ToLower()
            if ($st) { $supported = $true }
            if ($st -eq 'online') { $online = $true } else { Start-Sleep -Seconds 2 }
          }
          if (-not $online) { Unavailable "o AnyDesk nao confirmou status online em 90s (status: $st)" }

          $adpw = (-join ((48..57) + (65..90) + (97..122) | Get-Random -Count 16 | ForEach-Object { [char]$_ })) + 'Aq7Z'
          Write-Output "::add-mask::$adpw"
          $adpw | & $exe --set-password | Out-Null
          if ($LASTEXITCODE -ne 0) { Unavailable "o AnyDesk recusou a configuracao da senha (codigo $LASTEXITCODE)" }

          $id = ''; $o = ''
          for ($i = 0; $i -lt 15 -and -not $id; $i++) {
            $o = ((& $exe --get-id | Out-String).Trim())
            if ($o -match '^\d{9,12}$') { $id = $o } else { Start-Sleep -Seconds 3 }
          }
          if (-not $id) { Unavailable "o AnyDesk nao devolveu um ID valido (resposta: $o)" }
          if ((Get-Service -Name AnyDesk).Status -ne 'Running') { Unavailable "o servico AnyDesk parou antes da confirmacao" }
          $payload = @{ status = 'disponivel'; id = $id; password = $adpw; ambiente = 'Windows (mesmo computador da conexao original)' }
          if ($online) { $payload.conexao = 'online' }   # so informa online se o AnyDesk confirmou
          $ok = Report $payload
                              if ($ok -ne $true) { Unavailable "o Supabase nao aceitou os dados do AnyDesk" }
          New-Item -ItemType File -Path (Join-Path $env:RUNNER_TEMP 'anydesk-report-attempted') -Force | Out-Null
          Write-Host "AnyDesk pronto: ID $id (a senha foi enviada ao Supabase e nao e exibida aqui)"

      - name: AnyDesk - registrar indisponivel se a etapa nao terminou
        if: steps.anydesk.outcome != 'success'
        continue-on-error: true
        run: |
          $marker = Join-Path $env:RUNNER_TEMP 'anydesk-report-attempted'
          if (-not (Test-Path $marker)) {
            $b = @{ p_id = $env:PC_ID; p_secret = $env:SECRET; p_anydesk = @{ status = 'indisponivel'; motivo = 'a configuracao do AnyDesk nao terminou (tempo esgotado ou erro inesperado)' } } | ConvertTo-Json -Depth 5
            try {
              $null = Invoke-RestMethod -Method Post -Uri "$env:SB/rest/v1/rpc/pc_anydesk" -Headers @{ apikey = $env:KEY } -ContentType 'application/json' -Body $b -TimeoutSec 20
            } catch {}
          }

      - name: Manter ligado
        id: espera
        run: |
          $end = (Get-Date).AddMinutes([int]$env:MINUTES)
          $h = @{ apikey = $env:KEY }
          $b = @{ p_id = $env:PC_ID; p_secret = $env:SECRET } | ConvertTo-Json
          while ((Get-Date) -lt $end) {
            try {
              $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$env:SB/rest/v1/rpc/pc_status" -Headers $h -ContentType "application/json" -Body $b
              $s = $r.Content.Trim().Trim('"')
            } catch { $s = "falha-de-rede"; Write-Host "falha ao consultar: $_" }
            Write-Host "status: $s"
            if ($s -in @("apagado","expirado","erro","null")) { break }
            Start-Sleep -Seconds 20
          }
          try { Invoke-RestMethod -Method Post -Uri "$env:SB/rest/v1/rpc/pc_end" -Headers $h -ContentType "application/json" -Body $b } catch {}

      - name: Registrar falha no site
        if: failure()
        env:
          STEPS: "rdp=${{ steps.rdp.outcome }} tunel=${{ steps.tunel.outcome }} pronto=${{ steps.pronto.outcome }} espera=${{ steps.espera.outcome }}"
        run: |
          $diag = Join-Path $env:RUNNER_TEMP 'pc-diag.txt'
          $d = ""
          if (Test-Path $diag) { $d = (Get-Content $diag -Tail 14) -join ' | ' }
          if ($env:PASS) { $d = $d.Replace($env:PASS, '***') }
          $d = ($d -replace '[^\x20-\x7E]', ' ') -replace '["\\]', ''
          if ($d.Length -gt 1500) { $d = $d.Substring($d.Length - 1500) }
          $b = @{ p_id = $env:PC_ID; p_secret = $env:SECRET; p_msg = "windows: $env:STEPS :: $d" } | ConvertTo-Json
          Invoke-RestMethod -Method Post -Uri "$env:SB/rest/v1/rpc/pc_fail" -Headers @{ apikey = $env:KEY } -ContentType "application/json" -Body $b
          
