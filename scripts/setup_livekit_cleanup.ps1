# ElliMate: store the LiveKit credentials as Supabase Edge Function secrets.
#
# Run from the repository root, in Windows PowerShell:
#     powershell -ExecutionPolicy Bypass -File scripts\setup_livekit_cleanup.ps1
#
# It asks for the LiveKit URL, API key and API secret (key and secret are
# typed hidden), checks them against LiveKit with a read-only ListRooms call,
# and only if LiveKit accepts them stores them as the Supabase secrets
# LIVEKIT_URL, LIVEKIT_API_KEY and LIVEKIT_API_SECRET. The Supabase CLI asks
# you to confirm before it changes the production project.
#
# Nothing is printed, written to disk or committed. Deploying the functions,
# the cleanup secret, Vault and the cron job are done separately.

param([string]$ProjectRef = 'zkrhigrtyyxfqkpqblfh')

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function ConvertTo-Plain([Security.SecureString]$s) {
  $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) }
}

function ConvertTo-B64Url([byte[]]$b) {
  [Convert]::ToBase64String($b).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

# Accepts wss://x.livekit.cloud, https://..., a trailing slash, or the
# markdown-escaped form wss\://... and returns wss://host (or $null).
function Get-LiveKitUrl([string]$raw) {
  $u = ($raw -replace '\\', '').Trim().TrimEnd('/')
  $u = $u -replace '^https://', 'wss://'
  if ($u -match '^wss://[A-Za-z0-9.-]+$') { return $u.ToLower() }
  return $null
}

# Read-only check: returns the HTTP status of LiveKit's ListRooms call.
function Test-LiveKit([string]$url, [string]$key, [string]$secret) {
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $enc = [Text.Encoding]::UTF8
  $h = ConvertTo-B64Url $enc.GetBytes('{"alg":"HS256","typ":"JWT"}')
  $p = ConvertTo-B64Url $enc.GetBytes(('{"iss":"' + $key + '","sub":"ellimate-setup-check","nbf":' + ($now - 5) + ',"exp":' + ($now + 60) + ',"video":{"roomList":true}}'))
  $hmac = New-Object Security.Cryptography.HMACSHA256 (, $enc.GetBytes($secret))
  $sig = ConvertTo-B64Url $hmac.ComputeHash($enc.GetBytes("$h.$p"))
  $endpoint = ($url -replace '^wss://', 'https://') + '/twirp/livekit.RoomService/ListRooms'
  try {
    $r = Invoke-WebRequest -Uri $endpoint -Method Post -Body '{}' -ContentType 'application/json' -Headers @{ Authorization = "Bearer $h.$p.$sig" } -UseBasicParsing
    return [int]$r.StatusCode
  } catch {
    if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
    Write-Host "Could not reach LiveKit: $($_.Exception.Message)" -ForegroundColor Red
    return 0
  }
}

# Dot-sourcing (". .\setup_livekit_cleanup.ps1") loads the helpers only.
if ($MyInvocation.InvocationName -eq '.') { return }

$url = Get-LiveKitUrl (Read-Host 'LiveKit URL (wss://<project>.livekit.cloud)')
if (-not $url) { Write-Host 'That does not look like a LiveKit URL (expected wss://<project>.livekit.cloud).' -ForegroundColor Red; exit 1 }
$key = (ConvertTo-Plain (Read-Host 'LiveKit API key (hidden)' -AsSecureString)).Trim()
$secret = (ConvertTo-Plain (Read-Host 'LiveKit API secret (hidden)' -AsSecureString)).Trim()
if (-not $key -or -not $secret) { Write-Host 'Key and secret must not be empty.' -ForegroundColor Red; exit 1 }
if ($key -notmatch '^[A-Za-z0-9_-]+$' -or $secret -notmatch '^[A-Za-z0-9_-]+$') {
  Write-Host 'The key or secret contains unexpected characters (a space or quote copied by mistake?).' -ForegroundColor Red; exit 1
}

Write-Host "`nChecking the credentials with LiveKit (read-only)..."
$status = Test-LiveKit $url $key $secret
if ($status -ne 200) {
  Write-Host "LiveKit did not accept them (HTTP $status). Nothing was stored." -ForegroundColor Red; exit 1
}
Write-Host 'LiveKit accepted the credentials.' -ForegroundColor Green

Write-Host "`nStoring LIVEKIT_URL, LIVEKIT_API_KEY, LIVEKIT_API_SECRET in project $ProjectRef."
Write-Host 'The Supabase CLI will ask you to confirm. Values are not shown.'
# --agent no: a person is running this, so the CLI must ask you rather than
# refuse as if an automated agent were running it (VS Code terminals can be
# misdetected).
& npx -y supabase@latest secrets set "LIVEKIT_URL=$url" "LIVEKIT_API_KEY=$key" "LIVEKIT_API_SECRET=$secret" --project-ref $ProjectRef --agent no
$code = $LASTEXITCODE
$key = $null; $secret = $null
if ($code -ne 0) { Write-Host "supabase secrets set failed (exit $code). Copy the message above for Claude." -ForegroundColor Red; exit $code }
Write-Host "`nDone: the three LiveKit secrets are stored. Tell Claude to continue." -ForegroundColor Green
