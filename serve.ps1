$port     = if ($env:PORT) { [int]$env:PORT } else { 8080 }
$root     = $PSScriptRoot
$apiToken = 'EvoAssist2025InternalToken'   # shared secret for API endpoints

# ── Logs directory ─────────────────────────────────────────────────────────────
$logsDir = Join-Path $root 'Logs'
if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir | Out-Null }

# ── Users registry file ────────────────────────────────────────────────────────
$usersFile = Join-Path $root 'users.json'
if (-not (Test-Path $usersFile)) { Set-Content -Path $usersFile -Value '[]' -Encoding UTF8 }

# ── Detect LAN IP ──────────────────────────────────────────────────────────────
$lanIP = (Get-NetIPAddress -AddressFamily IPv4 |
          Where-Object { $_.InterfaceAlias -notmatch 'Loopback|Bluetooth|vEthernet' -and
                         $_.IPAddress      -notmatch '^169\.' } |
          Sort-Object PrefixLength -Descending |
          Select-Object -First 1).IPAddress
if (-not $lanIP) { $lanIP = '127.0.0.1' }

# ── Open firewall port (silently skips if already exists or no admin) ──────────
try {
  $ruleName = "EVO ASSIST Web Server (port $port)"
  $existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
  if (-not $existing) {
    New-NetFirewallRule -DisplayName $ruleName `
                        -Direction Inbound -Protocol TCP `
                        -LocalPort $port -Action Allow `
                        -ErrorAction Stop | Out-Null
    Write-Host "Firewall rule added for port $port."
  }
} catch {
  Write-Host "Note: Could not add firewall rule automatically. Run as Administrator or add it manually."
}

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

# ── Start TCP listener on all interfaces ───────────────────────────────────────
$endpoint = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, $port)
$listener = [System.Net.Sockets.TcpListener]::new($endpoint)
$listener.Start()

Write-Host ""
Write-Host "  EVO ASSIST is running!"
Write-Host ""
Write-Host "  Local   : http://127.0.0.1:$port"
Write-Host "  Network : http://${lanIP}:$port"
Write-Host ""
Write-Host "  Logs folder : $logsDir"
Write-Host ""
Write-Host "  Press Ctrl+C to stop the server."
Write-Host ""

# ── Request handler ────────────────────────────────────────────────────────────
while ($true) {
  $client = $null
  try {
    $client = $listener.AcceptTcpClient()
    $stream = $client.GetStream()
    $stream.ReadTimeout  = 3000
    $stream.WriteTimeout = 5000

    # Read request (up to 32KB — enough for any log POST body)
    $buf  = New-Object byte[] 32768
    $read = $stream.Read($buf, 0, $buf.Length)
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

    # ── API: GET /api/users — return server-side user registry ────────────────
    elseif ($urlPath -eq '/api/users' -and $method -eq 'GET') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }
        $json = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        if (-not $json -or $json.Trim() -eq '') { $json = '[]' }
        Json-Response $stream $json
      } catch {
        Json-Response $stream '[]'
      }
    }

    # ── API: POST /api/users/upsert — add or update a user (no password stored) ─
    elseif ($urlPath -eq '/api/users/upsert' -and $method -eq 'POST') {
      try {
        $tok = Get-Header $req 'X-Evo-Token'
        if ($tok -ne $apiToken) { Json-Response $stream '{"ok":false,"err":"unauthorized"}'; continue }

        $sep     = $req.IndexOf("`r`n`r`n")
        $bodyStr = if ($sep -ge 0) { $req.Substring($sep + 4).Trim() } else { '' }
        $newUser = $bodyStr | ConvertFrom-Json

        $email = ([string]$newUser.email).Trim().ToLower()
        if ($email -eq '') { Json-Response $stream '{"ok":false,"err":"missing email"}'; continue }

        # Load existing users — guard against single-element deserialization bug
        $raw   = if (Test-Path $usersFile) { Get-Content -Path $usersFile -Raw -Encoding UTF8 } else { '[]' }
        $uObj  = $raw | ConvertFrom-Json
        if ($null -eq $uObj)             { $users = @() }
        elseif ($uObj -is [array])       { $users = $uObj }
        else                             { $users = @($uObj) }

        $now   = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $found = $false
        for ($i = 0; $i -lt $users.Count; $i++) {
          if (([string]$users[$i].email).ToLower() -eq $email) {
            if ($newUser.PSObject.Properties['name']     -and ([string]$newUser.name)     -ne '') { $users[$i].name     = $newUser.name }
            if ($newUser.PSObject.Properties['username'] -and ([string]$newUser.username) -ne '') { $users[$i].username = $newUser.username }
            if ($newUser.PSObject.Properties['role']     -and ([string]$newUser.role)     -ne '') { $users[$i].role     = $newUser.role }
            $users[$i] | Add-Member -NotePropertyName 'updatedAt' -NotePropertyValue $now -Force
            $found = $true
            break
          }
        }
        if (-not $found) {
          $entry = [PSCustomObject]@{
            email     = $email
            name      = if ($newUser.PSObject.Properties['name'])      { [string]$newUser.name }      else { '' }
            username  = if ($newUser.PSObject.Properties['username'])   { [string]$newUser.username }  else { '' }
            role      = if ($newUser.PSObject.Properties['role'])       { [string]$newUser.role }      else { 'user' }
            createdAt = if ($newUser.PSObject.Properties['createdAt'] -and $newUser.createdAt) { [long]$newUser.createdAt } else { $now }
            updatedAt = $now
          }
          $users = $users + @($entry)
        }

        # Build JSON manually to avoid PowerShell array serialization bugs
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
        $outJson = '[' + ($parts -join ',') + ']'
        Set-Content -Path $usersFile -Value $outJson -Encoding UTF8
        Json-Response $stream '{"ok":true}'
      } catch {
        Json-Response $stream '{"ok":false}'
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
      $blockedFiles = @('users.json')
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
