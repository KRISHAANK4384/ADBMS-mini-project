$ErrorActionPreference = 'Stop'

$script:root = $PSScriptRoot
$script:sqliteExe = Join-Path $script:root 'sqlite-tools\sqlite3.exe'
$script:databasePath = Join-Path $script:root 'railway_reservation.db'
$script:pagePath = Join-Path $script:root 'railway_web.html'
$script:port = 8765

function Invoke-Sqlite([string]$query) {
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $script:sqliteExe
    $startInfo.Arguments = '-batch -bail -json "' + $script:databasePath + '"'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $process.StandardInput.WriteLine($query)
    $process.StandardInput.Close()
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    return @{ ExitCode = $process.ExitCode; Output = $stdout.Trim(); Error = $stderr.Trim() }
}

function Read-HttpRequest([System.Net.Sockets.NetworkStream]$stream) {
    $memory = New-Object System.IO.MemoryStream
    $headerEnd = -1
    while ($headerEnd -lt 0) {
        $value = $stream.ReadByte()
        if ($value -lt 0) { return $null }
        $memory.WriteByte([byte]$value)
        if ($memory.Length -gt 32768) { throw 'Request headers are too large.' }
        if ($memory.Length -ge 4) {
            $bytes = $memory.ToArray()
            $offset = $bytes.Length - 4
            if ($bytes[$offset] -eq 13 -and $bytes[$offset + 1] -eq 10 -and $bytes[$offset + 2] -eq 13 -and $bytes[$offset + 3] -eq 10) {
                $headerEnd = $offset
            }
        }
    }

    $bytes = $memory.ToArray()
    $headerText = [System.Text.Encoding]::ASCII.GetString($bytes, 0, $headerEnd)
    $lines = $headerText -split "`r`n"
    $requestParts = $lines[0] -split ' ', 3
    $headers = @{}
    foreach ($line in $lines | Select-Object -Skip 1) {
        $separator = $line.IndexOf(':')
        if ($separator -gt 0) { $headers[$line.Substring(0, $separator).Trim().ToLowerInvariant()] = $line.Substring($separator + 1).Trim() }
    }

    $contentLength = 0
    if ($headers.ContainsKey('content-length')) { $contentLength = [int]$headers['content-length'] }
    if ($contentLength -gt 100000) { throw 'Request body is too large.' }
    $bodyOffset = $headerEnd + 4
    $bodyAlreadyRead = $memory.Length - $bodyOffset
    while ($bodyAlreadyRead -lt $contentLength) {
        $buffer = New-Object byte[] ([Math]::Min(8192, $contentLength - $bodyAlreadyRead))
        $read = $stream.Read($buffer, 0, $buffer.Length)
        if ($read -le 0) { throw 'Request body ended early.' }
        $memory.Write($buffer, 0, $read)
        $bodyAlreadyRead += $read
    }
    $bytes = $memory.ToArray()
    $body = if ($contentLength -gt 0) { [System.Text.Encoding]::UTF8.GetString($bytes, $bodyOffset, $contentLength) } else { '' }
    return @{ Method = $requestParts[0].ToUpperInvariant(); Path = $requestParts[1].Split('?')[0]; Body = $body }
}

function Write-HttpResponse([System.Net.Sockets.NetworkStream]$stream, [int]$status, [string]$contentType, [string]$body) {
    $reason = switch ($status) { 200 { 'OK' } 400 { 'Bad Request' } 404 { 'Not Found' } 405 { 'Method Not Allowed' } 500 { 'Internal Server Error' } default { 'OK' } }
    $payload = [System.Text.Encoding]::UTF8.GetBytes($body)
    $header = "HTTP/1.1 $status $reason`r`nContent-Type: $contentType`r`nContent-Length: $($payload.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($header)
    $stream.Write($headerBytes, 0, $headerBytes.Length)
    if ($payload.Length -gt 0) { $stream.Write($payload, 0, $payload.Length) }
    $stream.Flush()
}

function Get-JsonFromSqlite([string]$query) {
    $result = Invoke-Sqlite $query
    if ($result.ExitCode -ne 0) { throw $result.Error }
    if ([string]::IsNullOrWhiteSpace($result.Output)) { return '[]' }
    return $result.Output
}

if (-not (Test-Path -LiteralPath $script:sqliteExe) -or -not (Test-Path -LiteralPath $script:pagePath)) {
    throw 'The SQLite tool or webpage is missing from the project folder.'
}

Push-Location $script:root
try {
    $initialize = Invoke-Sqlite '.read railway_reservation_sqlite.sql'
    if ($initialize.ExitCode -ne 0) { throw "Database setup failed: $($initialize.Error)" }
}
finally { Pop-Location }

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $script:port)
$listener.Start()
$running = $true

try {
    while ($running) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $request = Read-HttpRequest $stream
            if ($null -eq $request) { continue }
            $status = 200
            $type = 'application/json; charset=utf-8'
            $responseBody = '[]'
            $stopAfterResponse = $false

            try {
                if ($request.Method -eq 'GET' -and ($request.Path -eq '/' -or $request.Path -eq '/railway_web.html')) {
                    $type = 'text/html; charset=utf-8'
                    $responseBody = [System.IO.File]::ReadAllText($script:pagePath, [System.Text.Encoding]::UTF8)
                }
                elseif ($request.Method -eq 'GET' -and $request.Path -eq '/api/trains') {
                    $responseBody = Get-JsonFromSqlite 'SELECT t.train_id, t.train_name, t.source_station, t.destination_station, v.journey_date, v.total_seats, v.seats_available FROM trains t JOIN train_availability v USING (train_id) ORDER BY t.train_id;'
                }
                elseif ($request.Method -eq 'GET' -and $request.Path -eq '/api/bookings') {
                    $responseBody = Get-JsonFromSqlite 'SELECT reservation_id, full_name, age, phone, train_id, train_name, source_station, destination_station, journey_date, seat_number, booking_date, status FROM booking_details ORDER BY reservation_id DESC;'
                }
                elseif ($request.Method -eq 'POST' -and $request.Path -eq '/api/book') {
                    $data = $request.Body | ConvertFrom-Json
                    $trainId = 0
                    $age = 0
                    if (-not [int]::TryParse([string]$data.train_id, [ref]$trainId) -or $trainId -lt 1) { throw 'Choose a valid train.' }
                    if (-not [int]::TryParse([string]$data.age, [ref]$age) -or $age -lt 1 -or $age -gt 120) { throw 'Enter an age from 1 to 120.' }
                    $name = ([string]$data.full_name).Trim()
                    $phone = ([string]$data.phone).Trim()
                    if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 100) { throw 'Enter a passenger name (up to 100 characters).' }
                    if ([string]::IsNullOrWhiteSpace($phone) -or $phone.Length -gt 20) { throw 'Enter a phone number (up to 20 characters).' }
                    $sqlName = "'" + $name.Replace("'", "''") + "'"
                    $sqlPhone = "'" + $phone.Replace("'", "''") + "'"
                    $insert = Invoke-Sqlite "INSERT INTO booking_requests(train_id, full_name, age, phone) VALUES ($trainId, $sqlName, $age, $sqlPhone);"
                    if ($insert.ExitCode -ne 0) { throw $insert.Error }
                    $responseBody = Get-JsonFromSqlite 'SELECT bd.reservation_id, bd.full_name, bd.train_name, bd.source_station, bd.destination_station, bd.journey_date, bd.seat_number, bd.status FROM booking_requests br JOIN booking_details bd ON bd.reservation_id = br.reservation_id ORDER BY br.request_id DESC LIMIT 1;'
                    $status = 201
                }
                elseif ($request.Method -eq 'POST' -and $request.Path -eq '/api/cancel') {
                    $data = $request.Body | ConvertFrom-Json
                    $reservationId = 0
                    if (-not [int]::TryParse([string]$data.reservation_id, [ref]$reservationId) -or $reservationId -lt 1) { throw 'Choose a valid reservation.' }
                    $responseBody = Get-JsonFromSqlite "UPDATE reservations SET status = 'CANCELLED' WHERE reservation_id = $reservationId AND status = 'CONFIRMED' RETURNING reservation_id, status;"
                    if ($responseBody -eq '[]') { $status = 404; $responseBody = '{"error":"Active reservation was not found."}' }
                }
                elseif ($request.Method -eq 'POST' -and $request.Path -eq '/api/stop') {
                    $responseBody = '{"stopped":true}'
                    $stopAfterResponse = $true
                }
                else {
                    $status = 404
                    $responseBody = '{"error":"Page or action not found."}'
                }
            }
            catch {
                $status = 400
                $responseBody = @{ error = $_.Exception.Message } | ConvertTo-Json -Compress
            }

            Write-HttpResponse $stream $status $type $responseBody
            if ($stopAfterResponse) { $running = $false }
        }
        catch {
            try { Write-HttpResponse $client.GetStream() 500 'application/json; charset=utf-8' '{"error":"Local server error."}' } catch { }
        }
        finally { $client.Close() }
    }
}
finally { $listener.Stop() }
