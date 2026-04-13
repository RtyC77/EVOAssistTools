$port = if ($env:PORT) { [int]$env:PORT } else { 8080 }
$root = $PSScriptRoot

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
                        -Direction Inbound `
                        -Protocol TCP `
                        -LocalPort $port `
                        -Action Allow `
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
Write-Host "  Other computers on the network can access:"
Write-Host "  http://${lanIP}:$port"
Write-Host ""
Write-Host "  Press Ctrl+C to stop the server."
Write-Host ""

# ── Request handler ────────────────────────────────────────────────────────────
while ($true) {
  $client = $null
  try {
    $client = $listener.AcceptTcpClient()
    $stream = $client.GetStream()
    $stream.ReadTimeout  = 2000
    $stream.WriteTimeout = 5000

    # Read request
    $buf  = New-Object byte[] 16384
    $read = $stream.Read($buf, 0, $buf.Length)
    if ($read -le 0) { $client.Close(); continue }
    $req  = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)

    # Parse URL
    $firstLine = $req.Split("`n")[0].Trim()
    $parts     = $firstLine.Split(' ')
    $urlPath   = if ($parts.Length -ge 2) { $parts[1] } else { '/' }
    $urlPath   = $urlPath.Split('?')[0]
    if ($urlPath -eq '/') { $urlPath = '/index.html' }

    # Prevent path traversal
    $filePath = [System.IO.Path]::GetFullPath((Join-Path $root $urlPath.TrimStart('/')))
    if (-not $filePath.StartsWith($root)) {
      $body = [System.Text.Encoding]::UTF8.GetBytes('403 Forbidden')
      $head = [System.Text.Encoding]::UTF8.GetBytes("HTTP/1.1 403 Forbidden`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
      $stream.Write($head, 0, $head.Length)
      $stream.Write($body, 0, $body.Length)
      $client.Close(); continue
    }

    # Serve file or 404
    if (Test-Path $filePath -PathType Leaf) {
      $ext  = [System.IO.Path]::GetExtension($filePath).ToLower()
      $mime = if ($mimeTypes.ContainsKey($ext)) { $mimeTypes[$ext] } else { 'application/octet-stream' }
      $body = [System.IO.File]::ReadAllBytes($filePath)
      $head = [System.Text.Encoding]::UTF8.GetBytes(
        "HTTP/1.1 200 OK`r`nContent-Type: $mime`r`nContent-Length: $($body.Length)`r`nCache-Control: no-cache`r`nConnection: close`r`n`r`n"
      )
      $stream.Write($head, 0, $head.Length)
      $stream.Write($body, 0, $body.Length)
    } else {
      $body = [System.Text.Encoding]::UTF8.GetBytes('404 Not Found')
      $head = [System.Text.Encoding]::UTF8.GetBytes("HTTP/1.1 404 Not Found`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
      $stream.Write($head, 0, $head.Length)
      $stream.Write($body, 0, $body.Length)
    }

    $stream.Flush()
  } catch {
    # Swallow per-connection errors so the server keeps running
  } finally {
    if ($client) { $client.Close() }
  }
}
