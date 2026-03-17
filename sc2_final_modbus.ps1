param(
    [Parameter(Mandatory=$true)][string]$plcIP,
    [int]$port = 502,
    [int]$unitID = 1,
    [Parameter(Mandatory=$true)][int]$coilAddress,
    [ValidateSet("On","Off")][string]$Action = "On"
)

# Validacion de rango de coilAddress (Modbus permite 0-65535)
if ($coilAddress -lt 0 -or $coilAddress -gt 65535) {
    throw "coilAddress debe estar entre 0 y 65535"
}

$coilValue     = if ($Action -eq "On") { [UInt16]0xFF00 } else { [UInt16]0x0000 }
$transactionID = [UInt16](Get-Random -Minimum 1 -Maximum 65535)
$protocolID    = [UInt16]0
$length        = [UInt16]6
$functionCode  = [byte]5

# Construccion del paquete Modbus TCP (ADU)
$bytes = New-Object System.Collections.Generic.List[byte]
$bytes.AddRange([byte[]]([BitConverter]::GetBytes($transactionID)[1..0]))   # Transaction ID (big-endian)
$bytes.AddRange([byte[]]([BitConverter]::GetBytes($protocolID)[1..0]))      # Protocol ID = 0
$bytes.AddRange([byte[]]([BitConverter]::GetBytes($length)[1..0]))          # Length field
$bytes.Add([byte]$unitID)                                                    # Unit ID
$bytes.Add($functionCode)                                                    # FC 05 - Write Single Coil
$bytes.AddRange([byte[]]([BitConverter]::GetBytes([UInt16]$coilAddress)[1..0])) # Coil address
$bytes.AddRange([byte[]]([BitConverter]::GetBytes($coilValue)[1..0]))       # Coil value (0xFF00 = On, 0x0000 = Off)
$packet = $bytes.ToArray()

# Conexion y envio
$client = New-Object System.Net.Sockets.TcpClient
$client.ReceiveTimeout = 3000
$client.SendTimeout    = 3000

try {
    $client.Connect($plcIP, $port)
    $stream = $client.GetStream()
    $stream.Write($packet, 0, $packet.Length)

    # Lectura de respuesta
    $buffer    = New-Object byte[] 12
    $bytesRead = $stream.Read($buffer, 0, $buffer.Length)

    Write-Host ("Bytes leidos  : {0}" -f $bytesRead)
    Write-Host ("FC respuesta  : {0}" -f $buffer[7])

    $respAddr = [System.BitConverter]::ToUInt16([byte[]]($buffer[8..9][1..0]), 0)
    $respVal  = [System.BitConverter]::ToUInt16([byte[]]($buffer[10..11][1..0]), 0)

    Write-Host ("Echo Addr     : {0}" -f $respAddr)
    Write-Host ("Echo Val      : 0x{0:X4}" -f $respVal)

    # Validaciones de la respuesta Modbus
    if ($buffer[7] -ge 0x80) { throw "Excepcion Modbus (codigo de error FC=0x$("{0:X2}" -f $buffer[7]))" }
    if ($buffer[7] -ne 5)    { throw "Function Code inesperado: $($buffer[7])" }
    if ($respAddr -ne $coilAddress) { throw "Direccion eco no coincide (esperado=$coilAddress, recibido=$respAddr)" }
    if ($respVal  -ne $coilValue)   { throw "Valor eco no coincide (esperado=0x$("{0:X4}" -f $coilValue), recibido=0x$("{0:X4}" -f $respVal))" }

    Write-Host "OK -> Coil $coilAddress $Action" -ForegroundColor Green
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($stream) { $stream.Close() }
    $client.Close()
}
