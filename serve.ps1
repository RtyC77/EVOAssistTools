$port     = if ($env:PORT) { [int]$env:PORT } else { 8080 }
$root     = $PSScriptRoot
$apiToken = 'EvoAssist2025InternalToken'   # shared secret for API endpoints

# ── Logs directory ─────────────────────────────────────────────────────────────
$logsDir = Join-Path $root 'Logs'
if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir | Out-Null }

# ── Users registry file ────────────────────────────────────────────────────────
$usersFile = Join-Path $root 'users.json'
if (-not (Test-Path $usersFile)) { Set-Content -Path $usersFile -Value '[]' -Encoding UTF8 }

# ── Admin account (first start) ────────────────────────────────────────────────
# No admin password is kept in the code. When users.json has no admin with a password yet,
# the password comes from the EVO_ADMIN_PASSWORD env var or is asked for here, once.
# It is stored only as a SHA-256 hash, the same one the login page sends.
# (ConvertFrom-Json in Windows PowerShell 5.1 returns a JSON list as one item: unroll it)
try { $usersNow = @((Get-Content -Path $usersFile -Raw -Encoding UTF8 | ConvertFrom-Json) | ForEach-Object { $_ } | Where-Object { $_ }) } catch { $usersNow = @() }
if (-not ($usersNow | Where-Object { ([string]$_.email) -eq 'admin' -and ([string]$_.passwordHash) -ne '' })) {
  $adminPlain = [string]$env:EVO_ADMIN_PASSWORD
  while (-not $adminPlain) {
    Write-Host ''
    Write-Host '  First start: choose the password for the "admin" account.' -ForegroundColor Yellow
    if (-not [Environment]::UserInteractive -or ([Environment]::GetCommandLineArgs() -contains '-NonInteractive')) {
      throw 'No admin account yet. Start serve.cmd in a console window, or set EVO_ADMIN_PASSWORD.'
    }
    $p1 = Read-Host '  Admin password' -AsSecureString
    $p2 = Read-Host '  Type it again ' -AsSecureString
    $t1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1))
    $t2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2))
    if ($t1.Length -lt 8)  { Write-Host '  Use at least 8 characters.' -ForegroundColor Red }
    elseif ($t1 -ne $t2)   { Write-Host '  The two passwords are different.' -ForegroundColor Red }
    else                   { $adminPlain = $t1 }
  }
  $sha = [Security.Cryptography.SHA256]::Create()
  $adminHash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($adminPlain)) | ForEach-Object { $_.ToString('x2') })
  $adminPlain = $null
  $nowMs = [long]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
  $usersNow = @($usersNow | Where-Object { ([string]$_.email) -ne 'admin' }) + @([pscustomobject]@{
    email = 'admin'; name = 'Administrator'; username = 'admin'; role = 'admin'
    passwordHash = $adminHash; createdAt = $nowMs; updatedAt = $nowMs
  })
  Set-Content -Path $usersFile -Value (ConvertTo-Json -InputObject $usersNow -Depth 4) -Encoding UTF8
  Write-Host '  Admin password saved.' -ForegroundColor Green
}

# ── Google sign-in config ──────────────────────────────────────────────────────
# Set the OAuth Web Client ID in google-auth.json ({ "clientId": "..." }) or in
# the EVO_GOOGLE_CLIENT_ID env var. Empty = Google button hidden on the login page.
# Only Google accounts in $googleDomain are accepted (checked here, server-side).
$googleDomain   = 'lanevo.com.br'
$googleClientId = [string]$env:EVO_GOOGLE_CLIENT_ID
$googleCfgFile  = Join-Path $root 'google-auth.json'
if (-not $googleClientId -and (Test-Path $googleCfgFile)) {
  try { $googleClientId = [string]((Get-Content -Path $googleCfgFile -Raw -Encoding UTF8 | ConvertFrom-Json).clientId) } catch {}
}
$googleClientId = $googleClientId.Trim()

# ── Companies registry file ────────────────────────────────────────────────────
$companiesFile = Join-Path $root 'companies.json'
if (-not (Test-Path $companiesFile)) { Set-Content -Path $companiesFile -Value '[]' -Encoding UTF8 }

# ── Detect LAN IP ──────────────────────────────────────────────────────────────
# Prefer the adapter that actually owns the default route (the real uplink) —
# picking by "highest prefix length" alone is ambiguous whenever a VPN or a
# virtualization NAT adapter (VMware/Hyper-V/VirtualBox) shares the same /24
# size as the real Wi-Fi/Ethernet adapter, and Windows does not guarantee
# enumeration order across reboots. Landing on the wrong one here silently
# hands out an IP nobody else on the network can reach — indistinguishable
# from "the site is down" to whoever is testing it.
$lanIP = $null
try {
  $defaultRoute = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
                  Sort-Object -Property RouteMetric | Select-Object -First 1
  if ($defaultRoute) {
    $lanIP = (Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $defaultRoute.InterfaceIndex -ErrorAction SilentlyContinue |
              Select-Object -First 1).IPAddress
  }
} catch {}
if (-not $lanIP) {
  # Fallback for a machine with no default route (offline): best-effort guess,
  # now also excluding virtualization/VPN adapters by name.
  $lanIP = (Get-NetIPAddress -AddressFamily IPv4 |
            Where-Object { $_.InterfaceAlias -notmatch 'Loopback|Bluetooth|vEthernet|VMware|Virtual|Hyper-V|VPN' -and
                           $_.IPAddress      -notmatch '^169\.' } |
            Sort-Object PrefixLength -Descending |
            Select-Object -First 1).IPAddress
}
if (-not $lanIP) { $lanIP = '127.0.0.1' }

# ── Firewall (no admin needed) ─────────────────────────────────────────────────
# The server itself never needs admin: listening on a TCP port above 1024 is
# allowed for a standard user. Only *creating* an inbound firewall rule is an
# admin operation, so we no longer try to (no UAC prompt). If the rule is
# missing, the site still works on this PC and we just say how to open it up.
$ruleName = "EVO ASSIST Web Server (port $port)"
$hasRule  = $false
try { $hasRule = [bool](Get-NetFirewallRule -DisplayName $ruleName -ErrorAction Stop) } catch {}
if (-not $hasRule) {
  Write-Host "  Note: no firewall rule for port $port - other PCs may not reach this server."
  Write-Host "        To allow them, an admin can run once:"
  Write-Host "        New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow"
  Write-Host ""
}

# ── HTTPS certificate (no admin needed) ────────────────────────────────────────
# Google sign-in only works on https:// with a domain name (or on localhost),
# never on a bare IP. So we serve HTTPS too, on the SAME port (each connection
# is sniffed: TLS starts with byte 0x16), which means no new firewall rule.
#
# Name : <ip-with-dashes>.sslip.io — a free public DNS name that resolves to the
#        IP written inside it (192-168-1-50.sslip.io -> 192.168.1.50).
# Cert : a local "EVO ASSIST Local CA" (created once, 10 years) signs a server
#        certificate for that name + localhost. Both live in the CURRENT USER's
#        certificate store, so no admin is needed. Other PCs trust it by
#        installing EVO-ASSIST-CA.cer once (Current User > Trusted Root).
#        If the IP changes, only the server certificate is reissued; the CA
#        (and what people already installed) stays the same.
$secureHost = ($lanIP -replace '\.', '-') + '.sslip.io'
$secureUrl  = "https://${secureHost}:$port"
$caName     = 'EVO ASSIST Local CA'
$leafName   = 'EVO ASSIST Server'
$caFile     = Join-Path $root 'EVO-ASSIST-CA.cer'
$serverCert = $null
try {
  $ca = Get-ChildItem Cert:\CurrentUser\My |
        Where-Object { $_.Subject -eq "CN=$caName" -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
  if (-not $ca) {
    Write-Host "  Creating the local HTTPS certificate authority (one time)..."
    $ca = New-SelfSignedCertificate -Subject "CN=$caName" -FriendlyName $caName `
            -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy Exportable `
            -KeyUsage CertSign, CRLSign, DigitalSignature -KeyUsageProperty Sign `
            -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
            -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0') `
            -NotAfter (Get-Date).AddYears(10)
  }
  [System.IO.File]::WriteAllBytes($caFile, $ca.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))

  $wantDns = @('localhost', $secureHost)
  $serverCert = Get-ChildItem Cert:\CurrentUser\My |
    Where-Object {
      $_.Subject -eq "CN=$leafName" -and $_.HasPrivateKey -and $_.Issuer -eq $ca.Subject -and
      $_.NotAfter -gt (Get-Date).AddDays(30)
    } | Where-Object { $c = $_; @($wantDns | Where-Object { $c.DnsNameList.Unicode -notcontains $_ }).Count -eq 0 } |
    Sort-Object NotAfter -Descending | Select-Object -First 1
  if (-not $serverCert) {
    # Drop older server certs from this tool so they don't pile up.
    Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq "CN=$leafName" } | Remove-Item -ErrorAction SilentlyContinue
    $san = "DNS=localhost&DNS=$secureHost&IPAddress=127.0.0.1&IPAddress=$lanIP"
    $serverCert = New-SelfSignedCertificate -Subject "CN=$leafName" -FriendlyName $leafName `
                    -Signer $ca -CertStoreLocation Cert:\CurrentUser\My `
                    -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
                    -KeyUsage DigitalSignature, KeyEncipherment `
                    -TextExtension @("2.5.29.17={text}$san", '2.5.29.37={text}1.3.6.1.5.5.7.3.1') `
                    -NotAfter (Get-Date).AddDays(825)
  }
} catch {
  Write-Host "  Note: HTTPS is off - could not create the certificate ($($_.Exception.Message))."
  $serverCert = $null
}
if (-not $serverCert) { $secureUrl = '' }

# ── MIME types ─────────────────────────────────────────────────────────────────
$mimeTypes = @{
  '.html' = 'text/html; charset=utf-8'
  '.css'  = 'text/css'
  '.js'   = 'application/javascript'
  '.json' = 'application/json'
  '.png'  = 'image/png'
  '.jpg'  = 'image/jpeg'
  '.jpeg' = 'image/jpeg'
  '.gif'  = 'image/gif'
  '.svg'  = 'image/svg+xml'
  '.ico'  = 'image/x-icon'
  '.cer'  = 'application/x-x509-ca-cert'
}

# ── Helpers ────────────────────────────────────────────────────────────────────
function Send-Response($stream, $status, $contentType, $bodyBytes) {
  $hdrs = [System.Text.Encoding]::UTF8.GetBytes(
    "HTTP/1.1 $status`r`nContent-Type: $contentType`r`nContent-Length: $($bodyBytes.Length)`r`nAccess-Control-Allow-Origin: *`r`nCache-Control: no-cache`r`nConnection: close`r`n`r`n"
  )
  $stream.Write($hdrs, 0, $hdrs.Length)
  $stream.Write($bodyBytes, 0, $bodyBytes.Length)
}

function Json-Response($stream, $json) {
  Send-Response $stream '200 OK' 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
}

# Read a request body correctly in BYTES (headers are ASCII, so the CRLFCRLF char
# index equals the body's byte offset). Fixes UTF-8 bodies (e.g. accented names)
# where char-count != byte-count would otherwise mis-size the Content-Length top-up.
function Read-RequestBody($stream, $req, $buf, $read) {
  $sep = $req.IndexOf("`r`n`r`n")
  if ($sep -lt 0) { return '' }
  $bodyStart = $sep + 4
  $cl = 0
  if ($req -match '(?im)^Content-Length:\s*(\d+)') { $cl = [int]$Matches[1] }
  $bytes = New-Object System.Collections.Generic.List[byte]
  for ($i = $bodyStart; $i -lt $read; $i++) { [void]$bytes.Add($buf[$i]) }
  if ($cl -gt 0) {
    while ($bytes.Count -lt $cl) {
      $tmp = New-Object byte[] ($cl - $bytes.Count)
      $n = $stream.Read($tmp, 0, $tmp.Length)
      if ($n -le 0) { break }
      for ($j = 0; $j -lt $n; $j++) { [void]$bytes.Add($tmp[$j]) }
    }
  }
  return [System.Text.Encoding]::UTF8.GetString($bytes.ToArray())
}

# ── TPI helpers ─────────────────────────────────────────────────────────────
# Escape a string for embedding inside manually-built JSON.
function Esc-Json($s) {
  if ($null -eq $s) { return '' }
  $s = [string]$s
  $s = $s -replace '\\', '\\'
  $s = $s -replace '"',  '\"'
  $s = $s -replace "`r", '\r'
  $s = $s -replace "`n", '\n'
  $s = $s -replace "`t", '\t'
  # JSON forbids every other control character (U+0000-U+001F) raw inside a
  # string; kiosk values occasionally carry one, which made the whole response
  # unparseable in the browser.
  $s = [regex]::Replace($s, '[\x00-\x1f]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
  return $s
}

# Convert a backEnd config object ({ Section: { Key: Value } }) to INI text.
function ConvertTo-Ini($obj) {
  if ($null -eq $obj) { return $null }
  $sb = New-Object System.Text.StringBuilder
  foreach ($section in $obj.PSObject.Properties) {
    [void]$sb.AppendLine("[$($section.Name)]")
    $val = $section.Value
    if ($val -and $val.PSObject) {
      foreach ($kv in $val.PSObject.Properties) {
        $v = $kv.Value
        # Skip nested arrays/objects (e.g. General.openTime) — not representable in INI
        if ($v -is [System.Array] -or $v -is [System.Management.Automation.PSCustomObject]) { continue }
        [void]$sb.AppendLine("$($kv.Name)=$v")
      }
    }
    [void]$sb.AppendLine("")
  }
  return $sb.ToString().TrimEnd() + "`r`n"
}

# Fetch a single kiosk's backend config as INI text (read-only). Returns $null
# when the kiosk has no backend config on the server.
function Get-KioskConfigIni($base, $tok, $emp, $userName, $kioskObj) {
  $body = @{ token = $tok; empId = $emp; userName = $userName; computer = $kioskObj } | ConvertTo-Json -Compress -Depth 6
  $cfg  = Invoke-RestMethod -Uri "$base/kioskv15/getKioskConfig" -Method POST -Body $body -ContentType 'application/json' -TimeoutSec 20
  if ($cfg.body -and $cfg.body.backEnd) { return ConvertTo-Ini $cfg.body.backEnd }
  return $null
}

# Fetch a kiosk image (thumbnail or button-set background) and return it as a
# data: URI. The Config Engine returns images as a Node Buffer { type, data:[bytes] }.
function Get-KioskImageB64($base, $tok, $emp, $un, $endpoint, $name) {
  try {
    $b = @{ token = $tok; empId = $emp; userName = $un; name = $name } | ConvertTo-Json -Compress
    $r = Invoke-RestMethod -Uri "$base/$endpoint" -Method POST -Body $b -ContentType 'application/json' -TimeoutSec 20
    if ($r.body -and $r.body.data) {
      $bytes = [byte[]]$r.body.data
      $mime  = if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xD8) { 'image/jpeg' } else { 'image/png' }
      return 'data:' + $mime + ';base64,' + [Convert]::ToBase64String($bytes)
    }
  } catch {}
  return $null
}

# ── Screen image disk cache ───────────────────────────────────────────────────
# Loading a kiosk used to re-download every background every single time — about
# 40 files and ~15 MB, each one preceded by its own login round-trip. Images now
# live on this machine under ImageCache/ and are only re-fetched when they are
# missing or older than the TTL.
#
# The key is host + screen set + language + filename, which is exactly what
# kioskv15/getScreen keys on. It deliberately does NOT include the kiosk name:
# two kiosks pointing at the same screen set serve identical bytes, so they
# share the cached files instead of storing them twice.
$imageCacheRoot   = Join-Path $root 'ImageCache'
$imageCacheMaxAge = [TimeSpan]::FromDays(1)

# Path segments come from the request body, so they are reduced to a safe
# charset — otherwise a crafted name could walk out of the cache directory.
function Sanitize-Part($s) {
  $t = ([string]$s) -replace '^https?://', ''
  $t = $t -replace '[^A-Za-z0-9._-]', '_'
  if ($t -eq '' -or $t -eq '.' -or $t -eq '..') { $t = '_' }
  if ($t.Length -gt 80) { $t = $t.Substring(0, 80) }
  return $t
}

function Get-ImageCachePath($hostUrl, $sset, $lng, $nm) {
  $s = if ([string]$sset -eq '') { '_default' } else { $sset }
  $l = if ([string]$lng  -eq '') { '_default' } else { $lng }
  $dir = Join-Path $imageCacheRoot (Sanitize-Part $hostUrl)
  $dir = Join-Path $dir (Sanitize-Part $s)
  $dir = Join-Path $dir (Sanitize-Part $l)
  return (Join-Path $dir (Sanitize-Part $nm))
}

# Returns a data: URI when a fresh copy exists on disk, otherwise $null so the
# caller falls through to the network.
function Read-ImageCache($path) {
  try {
    if (-not (Test-Path $path -PathType Leaf)) { return $null }
    $age = (Get-Date) - (Get-Item $path).LastWriteTime
    if ($age -gt $imageCacheMaxAge) { return $null }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ($bytes.Length -lt 4) { return $null }
    $mime = if ($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xD8) { 'image/jpeg' } else { 'image/png' }
    return 'data:' + $mime + ';base64,' + [Convert]::ToBase64String($bytes)
  } catch { return $null }
}

function Save-ImageCache($path, $dataUri) {
  try {
    $comma = ([string]$dataUri).IndexOf(',')
    if ($comma -lt 0) { return }
    $dir = Split-Path $path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllBytes($path, [Convert]::FromBase64String($dataUri.Substring($comma + 1)))
  } catch {}
}

# Parse INI text → ordered { Section = { Key = Value } } for sending back to the kiosk.
function ConvertFrom-Ini($text) {
  $result  = [ordered]@{}
  $section = $null
  foreach ($rawLine in ($text -split "`n")) {
    $line = $rawLine -replace "`r$", ''
    $trim = $line.Trim()
    if ($trim -eq '' -or $trim[0] -eq '#' -or $trim[0] -eq ';') { continue }
    if ($trim[0] -eq '[' -and $trim[-1] -eq ']') {
      $section = $trim.Substring(1, $trim.Length - 2).Trim()
      if (-not $result.Contains($section)) { $result[$section] = [ordered]@{} }
      continue
    }
    if ($null -ne $section) {
      $eq = $line.IndexOf('=')
      if ($eq -gt 0) {
        $key = $line.Substring(0, $eq).Trim()
        $result[$section][$key] = $line.Substring($eq + 1)
      }
    }
  }
  return $result
}

# Normalize INI text for comparison (drop blank lines, trim each line).
function Normalize-Ini($text) {
  if ($null -eq $text) { return '' }
  return (($text -split "`n" | ForEach-Object { ($_ -replace "`r$",'').Trim() } | Where-Object { $_ -ne '' }) -join "`n")
}

# ── Start TCP listener on all interfaces ───────────────────────────────────────
$endpoint = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, $port)
$listener = [System.Net.Sockets.TcpListener]::new($endpoint)
try {
  $listener.Start()
} catch {
  Write-Host ""
  Write-Host "  ERROR: could not listen on port $port - $($_.Exception.Message)"
  Write-Host "  Is another EVO ASSIST window already running? Close it and try again."
  exit 1
}

# ── Ctrl+C handling ────────────────────────────────────────────────────────────
# AcceptTcpClient() blocks inside .NET, where PowerShell can't deliver Ctrl+C,
# so the window never closed. Now we only accept when a connection is pending
# and otherwise sleep briefly, and we read Ctrl+C as a key ourselves so the
# server stops cleanly (and cmd.exe never asks "Terminate batch job (Y/N)?").
$ctrlCAsInput = $false
try { [Console]::TreatControlCAsInput = $true; $ctrlCAsInput = $true } catch {}

function Test-StopRequested {
  if (-not $ctrlCAsInput) { return $false }
  try {
    while ([Console]::KeyAvailable) {
      $k = [Console]::ReadKey($true)
      if ($k.Key -eq 'C' -and ($k.Modifiers -band [ConsoleModifiers]::Control)) { return $true }
    }
  } catch {}
  return $false
}

Write-Host ""
Write-Host "  EVO ASSIST is running!"
Write-Host ""
Write-Host "  Local   : http://127.0.0.1:$port"
Write-Host "  Network : http://${lanIP}:$port"
if ($secureUrl) {
  Write-Host "  Secure  : $secureUrl   (use this one for Google sign-in)"
  Write-Host ""
  Write-Host "  Google Cloud > Clients > Authorized JavaScript origins must contain:"
  Write-Host "    $secureUrl"
  Write-Host "    http://localhost:$port"
  Write-Host "  Other PCs: open http://${lanIP}:$port/EVO-ASSIST-CA.cer once and install it"
  Write-Host "  (Current User > Trusted Root Certification Authorities)."
}
Write-Host ""
Write-Host "  Logs folder : $logsDir"
Write-Host ""
Write-Host "  Press Ctrl+C to stop the server."
Write-Host ""

# ── Request handler ────────────────────────────────────────────────────────────
try {
while ($true) {
  if (Test-StopRequested) { break }
  if (-not $listener.Pending()) { Start-Sleep -Milliseconds 50; continue }

  $client = $null
  try {
    $client = $listener.AcceptTcpClient()
    $stream = $client.GetStream()
    $stream.ReadTimeout  = 3000
    $stream.WriteTimeout = 5000

    # HTTPS or HTTP on the same port: peek at the first byte (0x16 = TLS handshake).
    $isTls = $false
    if ($serverCert) {
      $client.Client.ReceiveTimeout = 3000
      $peek = New-Object byte[] 1
      $pn = $client.Client.Receive($peek, 0, 1, [System.Net.Sockets.SocketFlags]::Peek)
      if ($pn -le 0) { continue }
      $isTls = ($peek[0] -eq 0x16)
    }
    if ($isTls) {
      $ssl = New-Object System.Net.Security.SslStream($stream, $false)
      $ssl.ReadTimeout  = 3000
      $ssl.WriteTimeout = 5000
      $ssl.AuthenticateAsServer($serverCert, $false, [System.Security.Authentication.SslProtocols]::Tls12, $false)
      $stream = $ssl
    }

    # Read the whole request: headers, then the body up to Content-Length.
    # (TLS often delivers headers and body in separate records, so a single
    # Read() is not enough there.)
    $ms    = New-Object System.IO.MemoryStream
    $chunk = New-Object byte[] 32768
    $hdrEnd = -1; $need = -1
    while ($true) {
      $n = $stream.Read($chunk, 0, $chunk.Length)
      if ($n -le 0) { break }
      $ms.Write($chunk, 0, $n)
      if ($hdrEnd -lt 0) {
        $sofar  = [System.Text.Encoding]::ASCII.GetString($ms.GetBuffer(), 0, [int]$ms.Length)
        $hdrEnd = $sofar.IndexOf("`r`n`r`n")
        if ($hdrEnd -ge 0) {
          $cl = 0
          if ($sofar.Substring(0, $hdrEnd) -match '(?im)^Content-Length:\s*(\d+)') { $cl = [int]$Matches[1] }
          $need = $hdrEnd + 4 + $cl
        }
      }
      if ($need -ge 0 -and $ms.Length -ge $need) { break }
      if ($ms.Length -gt 64MB) { break }
    }
    $buf  = $ms.ToArray()
    $read = $buf.Length
    if ($read -le 0) { $client.Close(); continue }
    $req  = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)

    # Parse request line
    $firstLine = $req.Split("`n")[0].Trim()
    $parts     = $firstLine.Split(' ')
    $method    = if ($parts.Length -ge 1) { $parts[0].ToUpper() } else { 'GET' }
    $urlPath   = if ($parts.Length -ge 2) { $parts[1] } else { '/' }
    $urlPath   = $urlPath.Split('?')[0]

    # ── Helper: extract a specific header value from the raw request ───────────
    function Get-Header($rawReq, $name) {
      foreach ($line in $rawReq.Split("`n")) {
        $trimmed = $line.Trim()
        if ($trimmed -match "^$name\s*:\s*(.+)$") { return $Matches[1].Trim() }
      }
      return $null
    }

    # ── CORS preflight ──────────────────────────────────────────────────────────
    if ($method -eq 'OPTIONS') {
      $h = [System.Text.Encoding]::UTF8.GetBytes(
        "HTTP/1.1 204 No Content`r`nAccess-Control-Allow-Origin: *`r`nAccess-Control-Allow-Methods: GET,POST,OPTIONS`r`nAccess-Control-Allow-Headers: Content-Type,X-Evo-Token`r`nConnection: close`r`n`r`n"
      )
      $stream.Write($h, 0, $h.Length)
    }

    # ── API: POST /api/log — append entry to user's .txt file ──────────────────
    elseif ($urlPath -eq '/api/log' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $sep     = $req.IndexOf("`r`n`r`n")
        $bodyStr = if ($sep -ge 0) { $req.Substring($sep + 4).Trim() } else { '' }
        $entry   = $bodyStr | ConvertFrom-Json

        # Require non-empty user field
        $userStr = ([string]$entry.user).Trim()
        if ($userStr -eq '') { Json-Response $stream '{"ok":false,"err":"missing user"}'; continue }

        # Sanitize username → safe filename (admin → admin, user@x.com → user_at_x.com)
        $safeUser = $userStr -replace '@', '_at_' -replace '[<>:"/\\|?*\x00-\x1f]', '_'
        $logFile  = Join-Path $logsDir "$safeUser.txt"

        # Format timestamp from Unix ms epoch
        $dt     = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$entry.ts).ToLocalTime()
        $tsStr  = $dt.ToString('yyyy-MM-dd HH:mm:ss')
        # Escape pipe in action/details so the log-line parser never splits wrong
        $action  = ([string]$entry.action)  -replace '\|', '&#124;'
        $details = ([string]$entry.details) -replace '\|', '&#124;'
        $line   = "[$tsStr] [$($entry.tool)] $action | $details"

        Add-Content -Path $logFile -Value $line -Encoding UTF8
        Json-Response $stream '{"ok":true}'
      } catch {
        Json-Response $stream '{"ok":false}'
      }
    }

    # ── API: GET /api/logs — return all users' log files as JSON ───────────────
    elseif ($urlPath -eq '/api/logs' -and $method -eq 'GET') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $files = Get-ChildItem -Path $logsDir -Filter '*.txt' -ErrorAction SilentlyContinue | Sort-Object Name
        # Build JSON manually — avoids PowerShell single-element array serialization bug
        $parts = [System.Collections.ArrayList]@()
        foreach ($f in $files) {
          $rawLines = @(Get-Content -Path $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)
          $display  = $f.BaseName -replace '_at_', '@'
          $escaped  = $display -replace '\\', '\\' -replace '"', '\"'
          $lineArr  = '[' + (($rawLines | ForEach-Object {
            '"' + ($_ -replace '\\', '\\' -replace '"', '\"') + '"'
          }) -join ',') + ']'
          [void]$parts.Add("{`"user`":`"$escaped`",`"lines`":$lineArr}")
        }
        $json = '[' + ($parts -join ',') + ']'
        Json-Response $stream $json
      } catch {
        Json-Response $stream '[]'
      }
    }

    # ── API: POST /api/logs/clear — delete all log files ───────────────────────
    elseif ($urlPath -eq '/api/logs/clear' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        Get-ChildItem -Path $logsDir -Filter '*.txt' | Remove-Item -Force
        Json-Response $stream '{"ok":true}'
      } catch {
        Json-Response $stream '{"ok":false}'
      }
    }

    # ── API: GET /api/users — return registry WITHOUT password hashes ──────────
    elseif ($urlPath -eq '/api/users' -and $method -eq 'GET') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $raw   = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        $uObj  = if ($raw -and $raw.Trim()) { $raw | ConvertFrom-Json } else { $null }
        $users = if ($null -eq $uObj) { @() } elseif ($uObj -is [array]) { $uObj } else { @($uObj) }
        # Strip passwordHash before sending to client
        $parts = [System.Collections.ArrayList]@()
        foreach ($u in $users) {
          $eEmail = ([string]$u.email)    -replace '\\', '\\' -replace '"', '\"'
          $eName  = ([string]$u.name)     -replace '\\', '\\' -replace '"', '\"'
          $eUsr   = ([string]$u.username) -replace '\\', '\\' -replace '"', '\"'
          $eRole  = ([string]$u.role)     -replace '\\', '\\' -replace '"', '\"'
          $ca = try { [long]$u.createdAt } catch { 0 }
          $ua = try { [long]$u.updatedAt } catch { 0 }
          [void]$parts.Add("{`"email`":`"$eEmail`",`"name`":`"$eName`",`"username`":`"$eUsr`",`"role`":`"$eRole`",`"createdAt`":$ca,`"updatedAt`":$ua}")
        }
        Json-Response $stream ('[' + ($parts -join ',') + ']')
      } catch {
        Json-Response $stream '[]'
      }
    }

    # ── API: POST /api/users/upsert — add or update user (stores hash) ─────────
    elseif ($urlPath -eq '/api/users/upsert' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $sep     = $req.IndexOf("`r`n`r`n")
        $bodyStr = if ($sep -ge 0) { $req.Substring($sep + 4).Trim() } else { '' }
        $newUser = $bodyStr | ConvertFrom-Json

        $email = ([string]$newUser.email).Trim().ToLower()
        if ($email -eq '') { Json-Response $stream '{"ok":false,"err":"missing email"}'; continue }

        $raw   = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        $uObj  = if ($raw -and $raw.Trim()) { $raw | ConvertFrom-Json } else { $null }
        if ($null -eq $uObj)       { $users = @() }
        elseif ($uObj -is [array]) { $users = $uObj }
        else                       { $users = @($uObj) }

        $now   = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $found = $false
        for ($i = 0; $i -lt $users.Count; $i++) {
          if (([string]$users[$i].email).ToLower() -eq $email) {
            if ($newUser.PSObject.Properties['name']         -and ([string]$newUser.name)         -ne '') { $users[$i].name         = $newUser.name }
            if ($newUser.PSObject.Properties['username']     -and ([string]$newUser.username)     -ne '') { $users[$i].username     = $newUser.username }
            if ($newUser.PSObject.Properties['role']         -and ([string]$newUser.role)         -ne '') { $users[$i].role         = $newUser.role }
            if ($newUser.PSObject.Properties['passwordHash'] -and ([string]$newUser.passwordHash) -ne '') {
              $users[$i] | Add-Member -NotePropertyName 'passwordHash' -NotePropertyValue ([string]$newUser.passwordHash) -Force
            }
            $users[$i] | Add-Member -NotePropertyName 'updatedAt' -NotePropertyValue $now -Force
            $found = $true
            break
          }
        }
        if (-not $found) {
          $entry = [PSCustomObject]@{
            email        = $email
            name         = if ($newUser.PSObject.Properties['name'])         { [string]$newUser.name }         else { '' }
            username     = if ($newUser.PSObject.Properties['username'])      { [string]$newUser.username }     else { '' }
            role         = if ($newUser.PSObject.Properties['role'])          { [string]$newUser.role }         else { 'user' }
            passwordHash = if ($newUser.PSObject.Properties['passwordHash'])  { [string]$newUser.passwordHash } else { '' }
            createdAt    = if ($newUser.PSObject.Properties['createdAt'] -and $newUser.createdAt) { [long]$newUser.createdAt } else { $now }
            updatedAt    = $now
          }
          $users = $users + @($entry)
        }

        $parts = [System.Collections.ArrayList]@()
        foreach ($u in $users) {
          $eEmail = ([string]$u.email)        -replace '\\', '\\' -replace '"', '\"'
          $eName  = ([string]$u.name)         -replace '\\', '\\' -replace '"', '\"'
          $eUsr   = ([string]$u.username)     -replace '\\', '\\' -replace '"', '\"'
          $eRole  = ([string]$u.role)         -replace '\\', '\\' -replace '"', '\"'
          $eHash  = ([string]$u.passwordHash) -replace '\\', '\\' -replace '"', '\"'
          $ca = try { [long]$u.createdAt } catch { 0 }
          $ua = try { [long]$u.updatedAt } catch { 0 }
          [void]$parts.Add("{`"email`":`"$eEmail`",`"name`":`"$eName`",`"username`":`"$eUsr`",`"role`":`"$eRole`",`"passwordHash`":`"$eHash`",`"createdAt`":$ca,`"updatedAt`":$ua}")
        }
        Set-Content -Path $usersFile -Value ('[' + ($parts -join ',') + ']') -Encoding UTF8
        Json-Response $stream '{"ok":true}'
      } catch {
        Json-Response $stream '{"ok":false}'
      }
    }

    # ── API: POST /api/auth/verify — cross-machine login via server hash ────────
    elseif ($urlPath -eq '/api/auth/verify' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false}'; continue }

        $sep     = $req.IndexOf("`r`n`r`n")
        $bodyStr = if ($sep -ge 0) { $req.Substring($sep + 4).Trim() } else { '' }
        $creds   = $bodyStr | ConvertFrom-Json
        $email   = ([string]$creds.email).Trim().ToLower()
        $hashIn  = ([string]$creds.passwordHash).Trim()

        if ($email -eq '' -or $hashIn -eq '') { Json-Response $stream '{"ok":false}'; continue }

        $raw   = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        $uObj  = if ($raw -and $raw.Trim()) { $raw | ConvertFrom-Json } else { $null }
        $users = if ($null -eq $uObj) { @() } elseif ($uObj -is [array]) { $uObj } else { @($uObj) }

        $found = $users | Where-Object { ([string]$_.email).ToLower() -eq $email -and ([string]$_.passwordHash) -ne '' } | Select-Object -First 1
        if ($null -eq $found -or ([string]$found.passwordHash) -ne $hashIn) {
          Json-Response $stream '{"ok":false}'
        } else {
          $eEmail = ([string]$found.email)    -replace '"', '\"'
          $eName  = ([string]$found.name)     -replace '"', '\"'
          $eUsr   = ([string]$found.username) -replace '"', '\"'
          $eRole  = ([string]$found.role)     -replace '"', '\"'
          Json-Response $stream "{`"ok`":true,`"user`":{`"email`":`"$eEmail`",`"name`":`"$eName`",`"username`":`"$eUsr`",`"role`":`"$eRole`"}}"
        }
      } catch {
        Json-Response $stream '{"ok":false}'
      }
    }

    # ── API: GET /api/auth/google/config — is Google sign-in available? ────────
    elseif ($urlPath -eq '/api/auth/google/config' -and $method -eq 'GET') {
      $en = if ($googleClientId) { 'true' } else { 'false' }
      Json-Response $stream "{`"enabled`":$en,`"clientId`":`"$(Esc-Json $googleClientId)`",`"domain`":`"$googleDomain`",`"secureUrl`":`"$(Esc-Json $secureUrl)`"}"
    }

    # ── API: POST /api/auth/google — verify a Google ID token (domain-locked) ──
    elseif ($urlPath -eq '/api/auth/google' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        if (-not $googleClientId) { Json-Response $stream '{"ok":false,"err":"disabled"}'; continue }

        $body = (Read-RequestBody $stream $req $buf $read) | ConvertFrom-Json
        $cred = ([string]$body.credential).Trim()
        if ($cred -eq '' -or $cred -notmatch '^[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+$') {
          Json-Response $stream '{"ok":false,"err":"invalid"}'; continue
        }

        # Google checks the signature and expiry; we check it was issued to us.
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        $info = $null
        try {
          $info = Invoke-RestMethod -Uri "https://oauth2.googleapis.com/tokeninfo?id_token=$cred" -Method GET -TimeoutSec 15
        } catch { Json-Response $stream '{"ok":false,"err":"invalid"}'; continue }

        $email    = ([string]$info.email).Trim().ToLower()
        $nowSec   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $validIss = @('accounts.google.com', 'https://accounts.google.com') -contains [string]$info.iss
        $validAud = ([string]$info.aud) -eq $googleClientId
        $verified = ([string]$info.email_verified).ToLower() -eq 'true'
        $notExp   = ([long]$info.exp) -gt $nowSec
        if (-not ($validIss -and $validAud -and $verified -and $notExp)) {
          Json-Response $stream '{"ok":false,"err":"invalid"}'; continue
        }

        # Domain lock: both the Workspace domain claim and the address itself.
        $domRx = '^[a-z0-9._%+\-]+@' + [regex]::Escape($googleDomain) + '$'
        if (([string]$info.hd).ToLower() -ne $googleDomain -or $email -notmatch $domRx) {
          Write-Host "Google sign-in rejected (domain): $email"
          Json-Response $stream "{`"ok`":false,`"err`":`"domain`",`"email`":`"$(Esc-Json $email)`"}"; continue
        }

        # Find or create the user in the registry (existing role/hash are kept).
        $raw   = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        $uObj  = if ($raw -and $raw.Trim()) { $raw | ConvertFrom-Json } else { $null }
        $users = if ($null -eq $uObj) { @() } elseif ($uObj -is [array]) { $uObj } else { @($uObj) }
        $now   = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

        $user = $users | Where-Object { ([string]$_.email).ToLower() -eq $email } | Select-Object -First 1
        if ($null -eq $user) {
          $user = [PSCustomObject]@{
            email        = $email
            name         = [string]$info.name
            username     = $email.Split('@')[0]
            role         = 'user'
            passwordHash = ''
            createdAt    = $now
            updatedAt    = $now
          }
          $users = $users + @($user)
        } else {
          if (-not ([string]$user.name) -and $info.name) { $user | Add-Member -NotePropertyName 'name' -NotePropertyValue ([string]$info.name) -Force }
          $user | Add-Member -NotePropertyName 'updatedAt' -NotePropertyValue $now -Force
        }

        $parts = [System.Collections.ArrayList]@()
        foreach ($u in $users) {
          $ca = try { [long]$u.createdAt } catch { 0 }
          $ua = try { [long]$u.updatedAt } catch { 0 }
          [void]$parts.Add("{`"email`":`"$(Esc-Json $u.email)`",`"name`":`"$(Esc-Json $u.name)`",`"username`":`"$(Esc-Json $u.username)`",`"role`":`"$(Esc-Json $u.role)`",`"passwordHash`":`"$(Esc-Json $u.passwordHash)`",`"createdAt`":$ca,`"updatedAt`":$ua}")
        }
        Set-Content -Path $usersFile -Value ('[' + ($parts -join ',') + ']') -Encoding UTF8

        $role = if ([string]$user.role) { [string]$user.role } else { 'user' }
        $ca   = try { [long]$user.createdAt } catch { $now }
        Json-Response $stream "{`"ok`":true,`"user`":{`"email`":`"$(Esc-Json $user.email)`",`"name`":`"$(Esc-Json $user.name)`",`"username`":`"$(Esc-Json $user.username)`",`"role`":`"$(Esc-Json $role)`",`"createdAt`":$ca}}"
      } catch {
        Json-Response $stream '{"ok":false,"err":"error"}'
      }
    }

    # ── API: POST /api/users/delete — remove a user from the registry ──────────
    elseif ($urlPath -eq '/api/users/delete' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $sep     = $req.IndexOf("`r`n`r`n")
        $bodyStr = if ($sep -ge 0) { $req.Substring($sep + 4).Trim() } else { '' }
        $body    = $bodyStr | ConvertFrom-Json
        $email   = ([string]$body.email).Trim().ToLower()

        if ($email -eq '' -or $email -eq 'admin') { Json-Response $stream '{"ok":false,"err":"protected"}'; continue }

        $raw      = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        $uObj     = if ($raw -and $raw.Trim()) { $raw | ConvertFrom-Json } else { $null }
        $users    = if ($null -eq $uObj) { @() } elseif ($uObj -is [array]) { $uObj } else { @($uObj) }
        $filtered = @($users | Where-Object { ([string]$_.email).ToLower() -ne $email })

        $parts = [System.Collections.ArrayList]@()
        foreach ($u in $filtered) {
          $eEmail = ([string]$u.email)        -replace '\\', '\\' -replace '"', '\"'
          $eName  = ([string]$u.name)         -replace '\\', '\\' -replace '"', '\"'
          $eUsr   = ([string]$u.username)     -replace '\\', '\\' -replace '"', '\"'
          $eRole  = ([string]$u.role)         -replace '\\', '\\' -replace '"', '\"'
          $eHash  = ([string]$u.passwordHash) -replace '\\', '\\' -replace '"', '\"'
          $ca = try { [long]$u.createdAt } catch { 0 }
          $ua = try { [long]$u.updatedAt } catch { 0 }
          [void]$parts.Add("{`"email`":`"$eEmail`",`"name`":`"$eName`",`"username`":`"$eUsr`",`"role`":`"$eRole`",`"passwordHash`":`"$eHash`",`"createdAt`":$ca,`"updatedAt`":$ua}")
        }
        Set-Content -Path $usersFile -Value ('[' + ($parts -join ',') + ']') -Encoding UTF8
        Json-Response $stream '{"ok":true}'
      } catch {
        Json-Response $stream '{"ok":false}'
      }
    }

    # ── API: GET /api/companies — return full companies array ──────────────────
    elseif ($urlPath -eq '/api/companies' -and $method -eq 'GET') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $content = if (Test-Path $companiesFile) {
          [System.IO.File]::ReadAllText($companiesFile, [System.Text.Encoding]::UTF8)
        } else { '[]' }
        if (-not $content -or $content.Trim() -eq '') { $content = '[]' }
        Json-Response $stream $content
      } catch {
        Json-Response $stream '[]'
      }
    }

    # ── API: POST /api/companies/sync — overwrite companies.json ───────────────
    # Body is a raw JSON array from JSON.stringify() — written verbatim, no server-side parsing.
    # Handles payloads larger than the 32 KB initial read buffer by reading until Content-Length.
    elseif ($urlPath -eq '/api/companies/sync' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '' -or $bodyStr -eq 'null') { $bodyStr = '[]' }
        [System.IO.File]::WriteAllText($companiesFile, $bodyStr, [System.Text.Encoding]::UTF8)
        Json-Response $stream '{"ok":true}'
      } catch {
        Json-Response $stream '{"ok":false}'
      }
    }

    # ── API: POST /api/tpi/ping — is each store's Config Engine reachable? ───────
    # Body: { "hosts": ["192.168.83.1:33000", ...] }
    # Opens a plain TCP connection to every host:port in parallel (no login, no
    # HTTP request, nothing sent to the store) and waits at most ~2.5 s overall.
    # Returns { ok:true, results:{ "<host>": { up:true|false, ms:<n> } } }.
    elseif ($urlPath -eq '/api/tpi/ping' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        $cfg = if ($bodyStr) { $bodyStr | ConvertFrom-Json } else { $null }
        $hosts = @($cfg.hosts) | Where-Object { $_ } | Select-Object -Unique -First 50

        $probes = @()
        foreach ($h in $hosts) {
          $raw = ([string]$h).Trim() -replace '^https?://', ''
          $raw = ($raw -split '/')[0]
          $port = if ($h -match '^https://') { 443 } else { 80 }
          $name = $raw
          if ($raw -match '^(.+):(\d+)$') { $name = $Matches[1]; $port = [int]$Matches[2] }
          $client = New-Object System.Net.Sockets.TcpClient
          $sw = [System.Diagnostics.Stopwatch]::StartNew()
          $task = $null
          try { $task = $client.ConnectAsync($name, $port) } catch {}
          $probes += [pscustomobject]@{ host = [string]$h; client = $client; task = $task; sw = $sw }
        }

        $deadline = [DateTime]::UtcNow.AddMilliseconds(2500)
        $parts = [System.Collections.ArrayList]@()
        foreach ($p in $probes) {
          $up = $false
          if ($p.task) {
            $left = [int][Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            try { $up = $p.task.Wait($left) -and -not $p.task.IsFaulted -and $p.client.Connected } catch { $up = $false }
          }
          $ms = [int]$p.sw.ElapsedMilliseconds
          try { $p.client.Close() } catch {}
          [void]$parts.Add('"' + (Esc-Json $p.host) + '":{"up":' + $(if ($up) { 'true' } else { 'false' }) + ',"ms":' + $ms + '}')
        }
        Json-Response $stream ('{"ok":true,"results":{' + ($parts -join ',') + '}}')
      } catch {
        Json-Response $stream '{"ok":false,"err":"ping failed"}'
      }
    }

    # ── API: POST /api/tpi/kiosks — READ-ONLY proxy to a store's Config Engine ──
    # Body: { "host":"192.168.83.1:33000", "user":"admin", "pass":"...", "computerId":1 }
    # Server logs in (login/dcsLogin) then fetches the kiosk list (kioskv15/getAll)
    # and returns [{ ID, ComputerName, Description }]. Credentials are only forwarded
    # to the store, never stored. ONLY read endpoints are called — nothing is modified
    # in the store environment.
    elseif ($urlPath -eq '/api/tpi/kiosks' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        # Body may arrive split across TCP segments — top up via Content-Length
        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2 = ([string]$cfg.host).Trim().TrimEnd('/')
        $user  = [string]$cfg.user
        $pass  = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $withConfig = [bool]($cfg.PSObject.Properties['withConfig'] -and $cfg.withConfig)
        if ($host2 -eq '') { Json-Response $stream '{"ok":false,"err":"missing host"}'; continue }
        # Default to http:// when no scheme supplied
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        # Accept self-signed certs for https stores; force modern TLS
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        # 1) Login (read-only auth) ------------------------------------------------
        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody `
                   -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) {
          $ec = if ($login.body) { $login.body.errorCode } else { -1 }
          $msg = if ($ec -eq 1) { 'invalid credentials' } else { "login failed (code $ec)" }
          Json-Response $stream ('{"ok":false,"err":"' + $msg + '"}'); continue
        }

        # 2) Kiosk list (read-only) ------------------------------------------------
        $authBody = @{ token = $login.body.token; empId = $login.body.empId; userName = $login.body.userName } | ConvertTo-Json -Compress
        $list = Invoke-RestMethod -Uri "$host2/kioskv15/getAll" -Method POST -Body $authBody `
                  -ContentType 'application/json' -TimeoutSec 15

        # Build a clean JSON array of kiosks (optionally with each one's backend INI)
        $parts = [System.Collections.ArrayList]@()
        foreach ($k in @($list.body)) {
          if ($null -eq $k) { continue }
          $id   = try { [int]$k.ID } catch { 0 }
          $cn   = Esc-Json ([string]$k.ComputerName)
          $desc = Esc-Json ([string]$k.Description)
          $iniField = 'null'
          if ($withConfig) {
            try {
              $ini = Get-KioskConfigIni $host2 $login.body.token $login.body.empId $login.body.userName $k
              if ($null -ne $ini) { $iniField = '"' + (Esc-Json $ini) + '"' }
            } catch { $iniField = 'null' }
          }
          [void]$parts.Add("{`"ID`":$id,`"ComputerName`":`"$cn`",`"Description`":`"$desc`",`"ini`":$iniField}")
        }
        Json-Response $stream ('{"ok":true,"kiosks":[' + ($parts -join ',') + ']}')
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── API: POST /api/tpi/kioskconfig — READ-ONLY: one kiosk's backend as INI ──
    # Body: { host, user, pass, computerId, computerName }
    # Logs in, finds the kiosk by ComputerName, fetches its backend config and
    # returns it as INI text: { ok:true, ini:"<text>" }. Read-only.
    elseif ($urlPath -eq '/api/tpi/kioskconfig' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2 = ([string]$cfg.host).Trim().TrimEnd('/')
        $user  = [string]$cfg.user
        $pass  = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $cn     = [string]$cfg.computerName
        if ($host2 -eq '')  { Json-Response $stream '{"ok":false,"err":"missing host"}'; continue }
        if ($cn -eq '')     { Json-Response $stream '{"ok":false,"err":"missing computerName"}'; continue }
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) {
          $ec = if ($login.body) { $login.body.errorCode } else { -1 }
          $msg = if ($ec -eq 1) { 'invalid credentials' } else { "login failed (code $ec)" }
          Json-Response $stream ('{"ok":false,"err":"' + $msg + '"}'); continue
        }

        $authBody = @{ token = $login.body.token; empId = $login.body.empId; userName = $login.body.userName } | ConvertTo-Json -Compress
        $list = Invoke-RestMethod -Uri "$host2/kioskv15/getAll" -Method POST -Body $authBody -ContentType 'application/json' -TimeoutSec 15
        $kioskObj = @($list.body) | Where-Object { [string]$_.ComputerName -eq $cn } | Select-Object -First 1
        if ($null -eq $kioskObj) { Json-Response $stream '{"ok":false,"err":"kiosk not found"}'; continue }

        $ini = Get-KioskConfigIni $host2 $login.body.token $login.body.empId $login.body.userName $kioskObj
        if ($null -eq $ini) { Json-Response $stream '{"ok":false,"err":"no backend config for this kiosk"}'; continue }
        Json-Response $stream ('{"ok":true,"ini":"' + (Esc-Json $ini) + '"}')
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── API: POST /api/tpi/setkiosk — WRITE one kiosk's backend config ──────────
    # Body: { host, user, pass, computerId, computerName, ini }
    # Fetches the kiosk's CURRENT full config, swaps ONLY the backEnd (parsed from
    # the submitted INI), and posts it back via kioskv15/setKiosk so frontEnd and
    # buttonsSet are preserved untouched. The Config Engine closes the socket
    # without a clean HTTP reply on setKiosk, so success is confirmed by re-reading
    # the config and comparing. This MUTATES the store — used only when the operator
    # explicitly sends an edit.
    elseif ($urlPath -eq '/api/tpi/setkiosk' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2  = ([string]$cfg.host).Trim().TrimEnd('/')
        $user   = [string]$cfg.user
        $pass   = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $cn     = [string]$cfg.computerName
        $newIni = [string]$cfg.ini
        if ($host2 -eq '')  { Json-Response $stream '{"ok":false,"err":"missing host"}'; continue }
        if ($cn -eq '')     { Json-Response $stream '{"ok":false,"err":"missing computerName"}'; continue }
        if ($newIni.Trim() -eq '') { Json-Response $stream '{"ok":false,"err":"empty config"}'; continue }
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) {
          $ec = if ($login.body) { $login.body.errorCode } else { -1 }
          $msg = if ($ec -eq 1) { 'invalid credentials' } else { "login failed (code $ec)" }
          Json-Response $stream ('{"ok":false,"err":"' + $msg + '"}'); continue
        }
        $t = $login.body.token; $e = $login.body.empId; $un = $login.body.userName

        $authBody = @{ token = $t; empId = $e; userName = $un } | ConvertTo-Json -Compress
        $list = Invoke-RestMethod -Uri "$host2/kioskv15/getAll" -Method POST -Body $authBody -ContentType 'application/json' -TimeoutSec 15
        $kioskObj = @($list.body) | Where-Object { [string]$_.ComputerName -eq $cn } | Select-Object -First 1
        if ($null -eq $kioskObj) { Json-Response $stream '{"ok":false,"err":"kiosk not found"}'; continue }

        # Fetch current full config (to preserve frontEnd / buttonsSet verbatim)
        $getBody = @{ token = $t; empId = $e; userName = $un; computer = $kioskObj } | ConvertTo-Json -Compress -Depth 6
        $curr = Invoke-RestMethod -Uri "$host2/kioskv15/getKioskConfig" -Method POST -Body $getBody -ContentType 'application/json' -TimeoutSec 20
        if (-not $curr.body -or -not $curr.body.backEnd) { Json-Response $stream '{"ok":false,"err":"kiosk has no backend config"}'; continue }

        # Swap only backEnd, keep everything else, add auth + computer
        $o = $curr.body
        $o.backEnd = (ConvertFrom-Ini $newIni)
        $o | Add-Member -NotePropertyName token    -NotePropertyValue $t  -Force
        $o | Add-Member -NotePropertyName empId    -NotePropertyValue $e  -Force
        $o | Add-Member -NotePropertyName userName -NotePropertyValue $un -Force
        $o | Add-Member -NotePropertyName computer -NotePropertyValue $kioskObj -Force
        $setPayload = $o | ConvertTo-Json -Depth 20 -Compress

        # setKiosk writes the config but tends to drop the socket without a clean
        # HTTP reply — swallow that; real errors (login/notfound) were caught above.
        try {
          Invoke-RestMethod -Uri "$host2/kioskv15/setKiosk" -Method POST -Body $setPayload -ContentType 'application/json' -TimeoutSec 30 | Out-Null
        } catch { }

        # Confirm by re-reading and comparing normalized INI
        $login2 = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        $t2 = $login2.body.token; $e2 = $login2.body.empId; $un2 = $login2.body.userName
        $verifyIni = Get-KioskConfigIni $host2 $t2 $e2 $un2 $kioskObj
        $verified  = ((Normalize-Ini $verifyIni) -eq (Normalize-Ini $newIni))
        Json-Response $stream ('{"ok":true,"verified":' + ($(if ($verified) {'true'} else {'false'})) + ',"ini":"' + (Esc-Json $verifyIni) + '"}')
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── API: POST /api/tpi/frontend — READ-ONLY: kiosk front-end (buttons+images) ─
    # Body: { host, user, pass, computerId, computerName, language? }
    # Returns languages, screen sets, and each button set (grid geometry + background
    # image + buttons resolved to product name and thumbnail), images inlined as
    # data: URIs for the chosen language. Read-only — nothing in the store changes.
    elseif ($urlPath -eq '/api/tpi/frontend' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2  = ([string]$cfg.host).Trim().TrimEnd('/')
        $user   = [string]$cfg.user
        $pass   = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $cn     = [string]$cfg.computerName
        $langIn = if ($cfg.PSObject.Properties['language']) { [string]$cfg.language } else { '' }
        if ($host2 -eq '') { Json-Response $stream '{"ok":false,"err":"missing host"}'; continue }
        if ($cn -eq '')    { Json-Response $stream '{"ok":false,"err":"missing computerName"}'; continue }
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) {
          $ec = if ($login.body) { $login.body.errorCode } else { -1 }
          $msg = if ($ec -eq 1) { 'invalid credentials' } else { "login failed (code $ec)" }
          Json-Response $stream ('{"ok":false,"err":"' + $msg + '"}'); continue
        }
        $t = $login.body.token; $e = $login.body.empId; $un = $login.body.userName
        $auth = @{ token = $t; empId = $e; userName = $un }
        function CallEp($ep, $extra) {
          $b = $auth.Clone(); if ($extra) { $extra.GetEnumerator() | ForEach-Object { $b[$_.Key] = $_.Value } }
          return Invoke-RestMethod -Uri "$host2/$ep" -Method POST -Body ($b | ConvertTo-Json -Compress -Depth 6) -ContentType 'application/json' -TimeoutSec 25
        }

        $kioskObj = @((CallEp 'kioskv15/getAll' $null).body) | Where-Object { [string]$_.ComputerName -eq $cn } | Select-Object -First 1
        if ($null -eq $kioskObj) { Json-Response $stream '{"ok":false,"err":"kiosk not found"}'; continue }

        $langs = @((CallEp 'kioskv15/getLanguages' @{ computer = $kioskObj }).body)
        $screenSets = @((CallEp 'kioskv15/getScreensSets' $null).body)
        $lang = if ($langIn -ne '') { $langIn } elseif ($langs.Count) { [string]$langs[0].Code } else { 'EN' }

        $sets = @((CallEp 'kioskv15/getAllButtonSets' @{ computer = $kioskObj }).body)

        # Screen layout from frontEnd. Every screen positions its elements with
        # "<Name> LocationX/LocationY/Width/Height" on a Screen Width x Height canvas
        # (1080x1920). Product buttons live in fixed "ProdN" slots — a button whose
        # ButtonIndex is N is drawn in the ProdN rectangle.
        $cfg = CallEp 'kioskv15/getKioskConfig' @{ computer = $kioskObj }
        $fe  = $cfg.body.frontEnd
        $scrW = 1080; $scrH = 1920
        try { if ($fe.General.'Screen Width')  { $scrW = [int]$fe.General.'Screen Width'  } } catch {}
        try { if ($fe.General.'Screen Height') { $scrH = [int]$fe.General.'Screen Height' } } catch {}

        # Map ButtonIndex -> product name (to label the Prod slots)
        $idxName = @{}
        foreach ($bs in $sets) {
          foreach ($b in @((CallEp 'kioskv15/getButtonsFromSet' @{ buttonSetId = $bs.ButtonsetId }).body)) {
            if (-not $idxName.ContainsKey([int]$b.ButtonIndex)) { $idxName[[int]$b.ButtonIndex] = [string]$b.ProductName }
          }
        }

        # Walk every screen and collect its positioned elements
        $screenParts = [System.Collections.ArrayList]@()
        foreach ($sp in $fe.PSObject.Properties) {
          $sName = $sp.Name
          if ($sName -eq 'General' -or $sName -like 'Dictionary*') { continue }
          $sObj = $sp.Value
          if ($null -eq $sObj -or -not $sObj.PSObject) { continue }

          $elParts = [System.Collections.ArrayList]@()
          foreach ($kp in $sObj.PSObject.Properties) {
            if ($kp.Name -notmatch '^(.+) LocationX$') { continue }
            $nm = $Matches[1]
            $ex = 0; $ey = 0; $ew = 0; $eh = 0
            try { $ex = [int]$sObj."$nm LocationX" } catch {}
            try { $ey = [int]$sObj."$nm LocationY" } catch {}
            try { $ew = [int]$sObj."$nm Width"     } catch {}
            try { $eh = [int]$sObj."$nm Height"    } catch {}
            if ($ew -le 0 -or $eh -le 0) { continue }   # hidden/disabled elements

            $kind = 'other'
            if     ($nm -match '^Prod\d+$') { $kind = 'prod' }
            elseif ($nm -match '^Nav\d*$')  { $kind = 'nav'  }
            elseif ($nm -match '^KPad\d+$') { $kind = 'kpad' }
            elseif ($nm -match '^Card\d+$') { $kind = 'card' }

            $backPic = ''
            try { $bp = $sObj."$nm Back Picture When Idle"; if ($bp) { $backPic = [string]$bp } } catch {}

            $label = ''
            if ($kind -eq 'prod' -and $nm -match '^Prod(\d+)$') {
              $pi = [int]$Matches[1]
              if ($idxName.ContainsKey($pi)) { $label = $idxName[$pi] }
            }

            $oob = if (($ex + $ew) -gt $scrW -or ($ey + $eh) -gt $scrH -or $ex -lt 0 -or $ey -lt 0) { 'true' } else { 'false' }
            [void]$elParts.Add('{"name":"' + (Esc-Json $nm) + '","kind":"' + $kind + '"' +
              ',"x":' + $ex + ',"y":' + $ey + ',"w":' + $ew + ',"h":' + $eh +
              ',"label":"' + (Esc-Json $label) + '","backPicture":"' + (Esc-Json $backPic) + '"' +
              ',"outOfBounds":' + $oob + '}')
          }
          if ($elParts.Count -gt 0) {
            $bgName = ''
            try { if ($sObj.Background) { $bgName = [string]$sObj.Background } } catch {}
            [void]$screenParts.Add('{"name":"' + (Esc-Json $sName) + '","background":"' + (Esc-Json $bgName) + '"' +
              ',"elements":[' + ($elParts -join ',') + ']}')
          }
        }

        $setParts = [System.Collections.ArrayList]@()
        foreach ($bs in $sets) {
          [void]$setParts.Add('{"ButtonsetId":' + ([int]$bs.ButtonsetId) +
            ',"Name":"' + (Esc-Json ([string]$bs.Name)) + '"' +
            ',"cols":' + ([int]$bs.NumberOfColumns) +
            ',"rows":' + ([int]$bs.NumberOfRows) +
            ',"margin":' + ([int]$bs.ButtonMargin) + '}')
        }

        $langParts = foreach ($l in $langs) { '{"Id":' + ([int]$l.Id) + ',"Code":"' + (Esc-Json ([string]$l.Code)) + '","Name":"' + (Esc-Json ([string]$l.Name)) + '"}' }
        $ssParts   = foreach ($s in $screenSets) { '"' + (Esc-Json ([string]$s)) + '"' }
        $out = '{"ok":true,"language":"' + (Esc-Json $lang) + '"' +
               ',"screen":{"w":' + $scrW + ',"h":' + $scrH + '}' +
               ',"languages":[' + ($langParts -join ',') + ']' +
               ',"screenSets":[' + ($ssParts -join ',') + ']' +
               ',"buttonSets":[' + ($setParts -join ',') + ']' +
               ',"screens":[' + ($screenParts -join ',') + ']}'
        Json-Response $stream $out
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── API: POST /api/tpi/setfrontend — WRITE one kiosk's front-end layout ─────
    # Body: { host, user, pass, computerId, computerName, ini }
    # Mirror of /api/tpi/setkiosk but swaps ONLY the frontEnd section: fetches the
    # kiosk's current full config, replaces frontEnd with the submitted INI, and
    # posts it back so backEnd and buttonsSet are preserved untouched. setKiosk
    # drops the socket without a clean reply, so success is confirmed by re-reading.
    # This MUTATES the store — only used when the operator explicitly sends edits.
    elseif ($urlPath -eq '/api/tpi/setfrontend' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2  = ([string]$cfg.host).Trim().TrimEnd('/')
        $user   = [string]$cfg.user
        $pass   = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $cn     = [string]$cfg.computerName
        $newIni = [string]$cfg.ini
        $sset   = if ($cfg.PSObject.Properties['screenSet']) { [string]$cfg.screenSet } else { '' }
        if ($host2 -eq '')  { Json-Response $stream '{"ok":false,"err":"missing host"}'; continue }
        if ($cn -eq '')     { Json-Response $stream '{"ok":false,"err":"missing computerName"}'; continue }
        if ($newIni.Trim() -eq '') { Json-Response $stream '{"ok":false,"err":"empty layout"}'; continue }
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) {
          $ec = if ($login.body) { $login.body.errorCode } else { -1 }
          $msg = if ($ec -eq 1) { 'invalid credentials' } else { "login failed (code $ec)" }
          Json-Response $stream ('{"ok":false,"err":"' + $msg + '"}'); continue
        }
        $t = $login.body.token; $e = $login.body.empId; $un = $login.body.userName

        $authBody = @{ token = $t; empId = $e; userName = $un } | ConvertTo-Json -Compress
        $list = Invoke-RestMethod -Uri "$host2/kioskv15/getAll" -Method POST -Body $authBody -ContentType 'application/json' -TimeoutSec 15
        $kioskObj = @($list.body) | Where-Object { [string]$_.ComputerName -eq $cn } | Select-Object -First 1
        if ($null -eq $kioskObj) { Json-Response $stream '{"ok":false,"err":"kiosk not found"}'; continue }

        $getBody = @{ token = $t; empId = $e; userName = $un; computer = $kioskObj } | ConvertTo-Json -Compress -Depth 6
        $curr = Invoke-RestMethod -Uri "$host2/kioskv15/getKioskConfig" -Method POST -Body $getBody -ContentType 'application/json' -TimeoutSec 20
        if (-not $curr.body -or -not $curr.body.frontEnd) { Json-Response $stream '{"ok":false,"err":"kiosk has no front-end config"}'; continue }

        # Rebuild frontEnd from the submitted INI, keeping backEnd/buttonsSet as-is.
        $newFe = ConvertFrom-Ini $newIni

        # INI can only express scalars, so values like General.openTime /
        # closeTime, CartProducts Screen.Pages and Languages.list are lost in the
        # round-trip. Carry them over from the live config — dropping them makes
        # setKiosk silently reject the whole frontEnd (verified against the lab).
        foreach ($sp in $curr.body.frontEnd.PSObject.Properties) {
          $liveSec = $sp.Value
          if ($null -eq $liveSec -or -not $liveSec.PSObject) { continue }
          foreach ($kp in $liveSec.PSObject.Properties) {
            $v = $kp.Value
            if (-not ($v -is [System.Array] -or $v -is [System.Management.Automation.PSCustomObject])) { continue }
            if (-not $newFe.Contains($sp.Name)) { $newFe[$sp.Name] = [ordered]@{} }
            $newFe[$sp.Name][$kp.Name] = $v
          }
        }

        # The admin UI adds General.ScreenSet on save and the server REQUIRES it —
        # without it setKiosk silently ignores the frontEnd (verified against the lab).
        if ($sset -ne '') {
          if (-not $newFe.Contains('General')) { $newFe['General'] = [ordered]@{} }
          $newFe['General']['ScreenSet'] = $sset
        }
        $o = $curr.body
        $o.frontEnd = $newFe
        $o | Add-Member -NotePropertyName token    -NotePropertyValue $t  -Force
        $o | Add-Member -NotePropertyName empId    -NotePropertyValue $e  -Force
        $o | Add-Member -NotePropertyName userName -NotePropertyValue $un -Force
        $o | Add-Member -NotePropertyName computer -NotePropertyValue $kioskObj -Force
        $setPayload = $o | ConvertTo-Json -Depth 25 -Compress

        try {
          Invoke-RestMethod -Uri "$host2/kioskv15/setKiosk" -Method POST -Body $setPayload -ContentType 'application/json' -TimeoutSec 60 | Out-Null
        } catch { }

        # Confirm by re-reading and comparing the geometry keys we just sent
        Start-Sleep -Milliseconds 800
        $login2 = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        $vBody = @{ token = $login2.body.token; empId = $login2.body.empId; userName = $login2.body.userName; computer = $kioskObj } | ConvertTo-Json -Compress -Depth 6
        $vCfg  = Invoke-RestMethod -Uri "$host2/kioskv15/getKioskConfig" -Method POST -Body $vBody -ContentType 'application/json' -TimeoutSec 20
        $mismatch = 0; $checked = 0
        if ($vCfg.body -and $vCfg.body.frontEnd) {
          $live = $vCfg.body.frontEnd
          foreach ($secName in $newFe.Keys) {
            if ($secName -eq 'General') { continue }
            $liveSec = $live.$secName
            if ($null -eq $liveSec) { continue }
            foreach ($k in $newFe[$secName].Keys) {
              if ($k -notmatch 'Location(X|Y)$|Width$|Height$') { continue }
              $checked++
              if ("$($liveSec.$k)".Trim() -ne "$($newFe[$secName][$k])".Trim()) { $mismatch++ }
            }
          }
        }
        $verified = ($checked -gt 0 -and $mismatch -eq 0)
        Json-Response $stream ('{"ok":true,"verified":' + ($(if ($verified) {'true'} else {'false'})) +
          ',"checked":' + $checked + ',"mismatched":' + $mismatch + '}')
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── API: POST /api/tpi/screens — READ-ONLY: front-end layout INI + image list ─
    # Body: { host, user, pass, computerId, computerName }
    # Returns the kiosk's frontEnd config as INI text (what the Kiosk UI Editor
    # loads), plus the available screen sets / languages and the list of background
    # image filenames it references. Images are fetched one by one via
    # /api/tpi/screenimage so no single response is huge.
    elseif ($urlPath -eq '/api/tpi/screens' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2  = ([string]$cfg.host).Trim().TrimEnd('/')
        $user   = [string]$cfg.user
        $pass   = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $cn     = [string]$cfg.computerName
        if ($host2 -eq '') { Json-Response $stream '{"ok":false,"err":"missing host"}'; continue }
        if ($cn -eq '')    { Json-Response $stream '{"ok":false,"err":"missing computerName"}'; continue }
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) {
          $ec = if ($login.body) { $login.body.errorCode } else { -1 }
          $msg = if ($ec -eq 1) { 'invalid credentials' } else { "login failed (code $ec)" }
          Json-Response $stream ('{"ok":false,"err":"' + $msg + '"}'); continue
        }
        $t = $login.body.token; $e = $login.body.empId; $un = $login.body.userName
        $ab = @{ token = $t; empId = $e; userName = $un }
        function Call2($ep, $extra) {
          $b = $ab.Clone(); if ($extra) { $extra.GetEnumerator() | ForEach-Object { $b[$_.Key] = $_.Value } }
          return Invoke-RestMethod -Uri "$host2/$ep" -Method POST -Body ($b | ConvertTo-Json -Compress -Depth 6) -ContentType 'application/json' -TimeoutSec 25
        }

        $kioskObj = @((Call2 'kioskv15/getAll' $null).body) | Where-Object { [string]$_.ComputerName -eq $cn } | Select-Object -First 1
        if ($null -eq $kioskObj) { Json-Response $stream '{"ok":false,"err":"kiosk not found"}'; continue }

        $fe = (Call2 'kioskv15/getKioskConfig' @{ computer = $kioskObj }).body.frontEnd
        if ($null -eq $fe) { Json-Response $stream '{"ok":false,"err":"kiosk has no front-end config"}'; continue }
        $iniText = ConvertTo-Ini $fe

        # Distinct image filenames referenced by Background* / Back Picture* keys
        $imgSet = New-Object System.Collections.Generic.HashSet[string]
        foreach ($sp in $fe.PSObject.Properties) {
          $o = $sp.Value; if ($null -eq $o -or -not $o.PSObject) { continue }
          foreach ($kp in $o.PSObject.Properties) {
            if ($kp.Name -match '^Background' -or $kp.Name -match 'Back Picture') {
              $v = [string]$kp.Value
              if ($v -match '\.(jpg|jpeg|png|bmp|gif)$') { [void]$imgSet.Add($v) }
            }
          }
        }
        $imgParts = foreach ($i in ($imgSet | Sort-Object)) { '"' + (Esc-Json $i) + '"' }

        $screenSets = @((Call2 'kioskv15/getScreensSets' $null).body)
        $ssParts    = foreach ($s in $screenSets) { '"' + (Esc-Json ([string]$s)) + '"' }
        $langs      = @((Call2 'kioskv15/getLanguages' @{ computer = $kioskObj }).body)
        $langParts  = foreach ($l in $langs) { '{"Code":"' + (Esc-Json ([string]$l.Code)) + '","Name":"' + (Esc-Json ([string]$l.Name)) + '"}' }

        Json-Response $stream ('{"ok":true,"ini":"' + (Esc-Json $iniText) + '"' +
          ',"screenSets":[' + ($ssParts -join ',') + ']' +
          ',"languages":[' + ($langParts -join ',') + ']' +
          ',"images":[' + ($imgParts -join ',') + ']}')
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── API: POST /api/tpi/screenimage — READ-ONLY: one screen background image ──
    # Body: { host, user, pass, computerId, screenSet, language, name }
    elseif ($urlPath -eq '/api/tpi/screenimage' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $bodyStr = (Read-RequestBody $stream $req $buf $read).Trim()
        if ($bodyStr -eq '') { Json-Response $stream '{"ok":false,"err":"empty body"}'; continue }
        $cfg = $bodyStr | ConvertFrom-Json

        $host2  = ([string]$cfg.host).Trim().TrimEnd('/')
        $user   = [string]$cfg.user
        $pass   = [string]$cfg.pass
        $compId = if ($cfg.PSObject.Properties['computerId'] -and "$($cfg.computerId)" -ne '') { $cfg.computerId } else { 1 }
        $sset   = [string]$cfg.screenSet
        $lng    = [string]$cfg.language
        $nm     = [string]$cfg.name
        # force:true skips the cache — used by "Re-download images" in the editor
        $force  = ($cfg.PSObject.Properties['force'] -and [bool]$cfg.force)
        if ($host2 -eq '' -or $nm -eq '') { Json-Response $stream '{"ok":false,"err":"missing host or name"}'; continue }
        if ($host2 -notmatch '^https?://') { $host2 = "http://$host2" }

        # Cache first. A hit also skips the login round-trip, which is most of
        # the wait when a kiosk pulls ~40 images one at a time.
        $cachePath = Get-ImageCachePath $host2 $sset $lng $nm
        if (-not $force) {
          $hit = Read-ImageCache $cachePath
          if ($null -ne $hit) {
            Json-Response $stream ('{"ok":true,"cached":true,"name":"' + (Esc-Json $nm) + '","dataUri":"' + $hit + '"}')
            continue
          }
        }

        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

        $loginBody = @{ credentials = @{ user = $user; pass = $pass; computerId = $compId } } | ConvertTo-Json -Compress
        $login = Invoke-RestMethod -Uri "$host2/login/dcsLogin" -Method POST -Body $loginBody -ContentType 'application/json' -TimeoutSec 15
        if (-not $login.body -or -not $login.body.authorized) { Json-Response $stream '{"ok":false,"err":"invalid credentials"}'; continue }

        $path = ($sset + '\' + $lng + '\' + $nm)
        $b64  = Get-KioskImageB64 $host2 $login.body.token $login.body.empId $login.body.userName 'kioskv15/getScreen' $path
        if ($null -eq $b64) { Json-Response $stream ('{"ok":false,"err":"image not found","name":"' + (Esc-Json $nm) + '"}'); continue }
        Save-ImageCache $cachePath $b64
        Json-Response $stream ('{"ok":true,"cached":false,"name":"' + (Esc-Json $nm) + '","dataUri":"' + $b64 + '"}')
      } catch {
        $emsg = ("$($_.Exception.Message)" -replace '\\', '\\' -replace '"', '\"' -replace '[\r\n]+', ' ')
        Json-Response $stream ('{"ok":false,"err":"' + $emsg + '"}')
      }
    }

    # ── Static file serving ────────────────────────────────────────────────────
    else {
      if ($urlPath -eq '/') { $urlPath = '/index.html' }

      $filePath = [System.IO.Path]::GetFullPath((Join-Path $root $urlPath.TrimStart('/')))
      $ext      = [System.IO.Path]::GetExtension($filePath).ToLower()

      # Block sensitive server-side files from being served
      $blockedExts = @('.ps1', '.cmd', '.bat', '.sh')
      $blockedDirs = @('.git', 'Logs')

      $relPath      = $filePath.Substring($root.Length).TrimStart('\/')
      $firstPart    = $relPath.Split([char]'\', [char]'/')[0]
      $filename     = [System.IO.Path]::GetFileName($filePath)
      $blockedFiles = @('users.json', 'companies.json')
      $isBlocked    = ($blockedExts -contains $ext) -or ($blockedDirs -contains $firstPart) -or ($blockedFiles -contains $filename)

      if (-not $filePath.StartsWith($root) -or $isBlocked) {
        Send-Response $stream '403 Forbidden' 'text/plain' ([System.Text.Encoding]::UTF8.GetBytes('403 Forbidden'))
      }
      elseif (Test-Path $filePath -PathType Leaf) {
        $mime = if ($mimeTypes.ContainsKey($ext)) { $mimeTypes[$ext] } else { 'application/octet-stream' }
        Send-Response $stream "200 OK" $mime ([System.IO.File]::ReadAllBytes($filePath))
      }
      else {
        Send-Response $stream '404 Not Found' 'text/plain' ([System.Text.Encoding]::UTF8.GetBytes('404 Not Found'))
      }
    }

    $stream.Flush()
  } catch {
    # Swallow per-connection errors so the server keeps running
  } finally {
    if ($client) { $client.Close() }
  }
}
} finally {
  # Runs on Ctrl+C and on any other exit: free the port right away.
  try { $listener.Stop() } catch {}
  if ($ctrlCAsInput) { try { [Console]::TreatControlCAsInput = $false } catch {} }
  Write-Host ""
  Write-Host "  EVO ASSIST stopped."
}
exit 0
