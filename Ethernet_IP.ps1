<#
.SYNOPSIS
    Enciende o apaga un tag BOOL en un PLC Allen-Bradley Micro820 via EtherNet/IP (CIP).

.DESCRIPTION
    Utiliza CIP Unconnected Messaging (Send RR Data) con el servicio Write Tag (0x4D).
    El path del Micro800 NO usa segmento de puerto, a diferencia de ControlLogix/CompactLogix.
    El tag debe ser una variable GLOBAL BOOL creada en Connected Components Workbench (CCW).

.PARAMETER plcIP
    Direccion IP del Micro820.

.PARAMETER tagName
    Nombre exacto del tag global BOOL en el PLC (ej: "FAN_CTRL").
    NOTA: No se puede escribir directamente a I/O fisico (O:0/0).
    Crea un tag global en CCW y asignalo a la salida en tu programa ladder.

.PARAMETER Action
    "On" para activar (TRUE), "Off" para desactivar (FALSE).

.EXAMPLE
    .\sc2_micro820_enip.ps1 -plcIP 192.168.1.6 -tagName "FAN_CTRL" -Action Off
    .\sc2_micro820_enip.ps1 -plcIP 192.168.1.6 -tagName "FAN_CTRL" -Action On
#>
param(
    [Parameter(Mandatory=$true)][string]$plcIP,
    [int]$port = 44818,                              # Puerto estandar EtherNet/IP
    [Parameter(Mandatory=$true)][string]$tagName,   # Variable GLOBAL BOOL en CCW
    [ValidateSet("On","Off")][string]$Action = "On"
)

# ═══════════════════════════════════════════════════════════════════
#  HELPERS
# ═══════════════════════════════════════════════════════════════════
function ToLE16([uint16]$v) { [BitConverter]::GetBytes($v) }
function ToLE32([uint32]$v) { [BitConverter]::GetBytes($v) }

# ═══════════════════════════════════════════════════════════════════
#  PASO 1 - Register Session (Comando 0x0065)
#  Obtiene un Session Handle del PLC para usarlo en los siguientes comandos.
# ═══════════════════════════════════════════════════════════════════
function Build-RegisterSession {
    $p = [System.Collections.Generic.List[byte]]::new()
    $p.AddRange([byte[]](ToLE16 0x0065))   # Command
    $p.AddRange([byte[]](ToLE16 0x0004))   # Length (4 bytes de datos)
    $p.AddRange([byte[]](ToLE32 0x0000))   # Session Handle = 0
    $p.AddRange([byte[]](ToLE32 0x0000))   # Status = 0
    $p.AddRange([byte[]](@(0)*8))          # Sender Context (8 bytes)
    $p.AddRange([byte[]](ToLE32 0x0000))   # Options
    # Datos del Register Session
    $p.AddRange([byte[]](ToLE16 0x0001))   # Protocol Version = 1
    $p.AddRange([byte[]](ToLE16 0x0000))   # Option Flags = 0
    return $p.ToArray()
}

# ═══════════════════════════════════════════════════════════════════
#  PASO 2 - CIP Write Tag (Servicio 0x4D) encapsulado en Send RR Data
#
#  Path del Micro820 (DIFERENTE al Logix):
#    - Micro820/850:  Solo usa ANSI Extended Symbol Segment (sin segmento de puerto)
#    - ControlLogix:  Usa Port Segment + Backplane + Slot + Symbol Segment
#
#  Tipo de dato BOOL en CIP: 0x00C1
# ═══════════════════════════════════════════════════════════════════
function Build-WriteTagRequest([uint32]$sessionHandle, [string]$tag, [bool]$value) {

    # ── CIP Path: ANSI Extended Symbol Segment ──────────────────────
    $tagBytes = [System.Text.Encoding]::ASCII.GetBytes($tag)
    $tagLen   = $tagBytes.Length

    $pathSeg = [System.Collections.Generic.List[byte]]::new()
    $pathSeg.Add(0x91)                          # Segment type: ANSI Extended Symbol
    $pathSeg.Add([byte]$tagLen)                 # Longitud del nombre
    $pathSeg.AddRange($tagBytes)
    if ($tagLen % 2 -ne 0) { $pathSeg.Add(0x00) }  # Padding (el path debe estar alineado a word)

    $pathWords = [byte]($pathSeg.Count / 2)     # Tamano del path en palabras de 16 bits

    # ── CIP Request: Write Tag Service ─────────────────────────────
    $cip = [System.Collections.Generic.List[byte]]::new()
    $cip.Add(0x4D)                              # Service: Write Tag
    $cip.Add($pathWords)                        # Path Size (en words)
    $cip.AddRange($pathSeg.ToArray())           # Path
    $cip.AddRange([byte[]](ToLE16 0x00C1))      # CIP Data Type: BOOL
    $cip.AddRange([byte[]](ToLE16 0x0001))      # Numero de elementos: 1
    # Valor BOOL: Micro820 espera 1 byte de dato + 1 byte de padding = 2 bytes
    if ($value) { $cip.Add(0xFF); $cip.Add(0x00) }
    else        { $cip.Add(0x00); $cip.Add(0x00) }

    # ── Common Packet Format (CPF) ──────────────────────────────────
    $cipBytes = $cip.ToArray()
    $cpf = [System.Collections.Generic.List[byte]]::new()
    $cpf.AddRange([byte[]](ToLE16 0x0002))      # Item count = 2

    # Item 1: Null Address Item (para unconnected messaging)
    $cpf.AddRange([byte[]](ToLE16 0x0000))      # Type ID: Null Address
    $cpf.AddRange([byte[]](ToLE16 0x0000))      # Length: 0

    # Item 2: Unconnected Data Item
    $cpf.AddRange([byte[]](ToLE16 0x00B2))      # Type ID: Unconnected Data
    $cpf.AddRange([byte[]](ToLE16 ([uint16]$cipBytes.Length)))
    $cpf.AddRange($cipBytes)

    # ── Payload de Send RR Data ─────────────────────────────────────
    $payload = [System.Collections.Generic.List[byte]]::new()
    $payload.AddRange([byte[]](ToLE32 0x00000000))  # Interface Handle = 0
    $payload.AddRange([byte[]](ToLE16 0x0000))      # Timeout = 0
    $payload.AddRange($cpf.ToArray())

    # ── Encabezado EtherNet/IP ──────────────────────────────────────
    $payloadBytes = $payload.ToArray()
    $pkt = [System.Collections.Generic.List[byte]]::new()
    $pkt.AddRange([byte[]](ToLE16 0x006F))          # Command: Send RR Data (0x006F, NO confundir con Register Session 0x0065)
    $pkt.AddRange([byte[]](ToLE16 ([uint16]$payloadBytes.Length)))
    $pkt.AddRange([byte[]](ToLE32 $sessionHandle))
    $pkt.AddRange([byte[]](ToLE32 0x0000))          # Status
    $pkt.AddRange([byte[]](@(0)*8))                 # Sender Context
    $pkt.AddRange([byte[]](ToLE32 0x0000))          # Options
    $pkt.AddRange($payloadBytes)

    return $pkt.ToArray()
}

# ═══════════════════════════════════════════════════════════════════
#  Funcion auxiliar: leer todos los bytes disponibles del stream
# ═══════════════════════════════════════════════════════════════════
function Read-AllBytes([System.Net.Sockets.NetworkStream]$stream, [int]$maxBytes = 128) {
    $buf   = New-Object byte[] $maxBytes
    $total = 0
    $deadline = (Get-Date).AddMilliseconds(3000)
    do {
        if ($stream.DataAvailable) {
            $n = $stream.Read($buf, $total, $maxBytes - $total)
            $total += $n
        } else {
            Start-Sleep -Milliseconds 20
        }
    } while ($stream.DataAvailable -and $total -lt $maxBytes -and (Get-Date) -lt $deadline)
    return $buf[0..($total-1)]
}

# ═══════════════════════════════════════════════════════════════════
#  MAIN
# ═══════════════════════════════════════════════════════════════════
$client = New-Object System.Net.Sockets.TcpClient
$client.ReceiveTimeout = 3000
$client.SendTimeout    = 3000
$stream = $null

try {
    Write-Host "Conectando a $plcIP`:$port ..." -ForegroundColor Cyan
    $client.Connect($plcIP, $port)
    $stream = $client.GetStream()

    # ────────────────────────────────────────────────────────────────
    # Paso 1: Register Session
    # ────────────────────────────────────────────────────────────────
    $regPkt = Build-RegisterSession
    $stream.Write($regPkt, 0, $regPkt.Length)

    $regResp = Read-AllBytes $stream
    if ($regResp.Count -lt 8) {
        throw "Respuesta Register Session invalida ($($regResp.Count) bytes)"
    }

    $respCmd    = [BitConverter]::ToUInt16($regResp, 0)
    $respStatus = [BitConverter]::ToUInt32($regResp, 8)

    if ($respCmd -ne 0x0065) {
        throw "Comando de respuesta inesperado: 0x$("{0:X4}" -f $respCmd) (esperado 0x0065)"
    }
    if ($respStatus -ne 0) {
        throw "Register Session fallo. Status: 0x$("{0:X8}" -f $respStatus)"
    }

    $sessionHandle = [BitConverter]::ToUInt32($regResp, 4)
    Write-Host ("Session Handle   : 0x{0:X8}" -f $sessionHandle) -ForegroundColor DarkGray

    # ────────────────────────────────────────────────────────────────
    # Paso 2: Write Tag
    # ────────────────────────────────────────────────────────────────
    $writeValue = ($Action -eq "On")
    $writePkt   = Build-WriteTagRequest -sessionHandle $sessionHandle -tag $tagName -value $writeValue

    Write-Host ("Enviando Write Tag: '{0}' = {1}" -f $tagName, $Action) -ForegroundColor DarkGray
    $stream.Write($writePkt, 0, $writePkt.Length)

    $writeResp = Read-AllBytes $stream
    if ($writeResp.Count -lt 8) {
        throw "Respuesta Write Tag invalida ($($writeResp.Count) bytes)"
    }

    # Dump de bytes para diagnostico
    $hexDump = ($writeResp | ForEach-Object { "{0:X2}" -f $_ }) -join " "
    Write-Host ("RAW response     : $hexDump") -ForegroundColor DarkGray
    Write-Host ("Total bytes      : $($writeResp.Count)") -ForegroundColor DarkGray

    # ── Encabezado EtherNet/IP (24 bytes) ──────────────────────────
    # [0-1]  Command
    # [2-3]  Length
    # [4-7]  Session Handle
    # [8-11] Status  ← aqui verificamos
    # [12-19] Sender Context
    # [20-23] Options
    $eipStatus = [BitConverter]::ToUInt32($writeResp, 8)
    if ($eipStatus -ne 0) {
        throw "EtherNet/IP Error. Status: 0x$("{0:X8}" -f $eipStatus)"
    }

    # ── CIP Reply dentro del CPF ────────────────────────────────────
    # Estructura desde byte 24:
    # [24-27] Interface Handle (4 bytes)
    # [28-29] Timeout (2 bytes)
    # [30-31] Item Count (2 bytes)
    # [32-33] Item 1 Type ID - Null Address (2 bytes)
    # [34-35] Item 1 Length = 0 (2 bytes)
    # [36-37] Item 2 Type ID - Unconnected Data 0x00B2 (2 bytes)
    # [38-39] Item 2 Length (2 bytes)
    # [40]    CIP Reply Service (debe ser 0xCD = 0x4D | 0x80)
    # [41]    Reserved (0x00)
    # [42]    CIP General Status (0x00 = OK)
    # [43]    Additional Status Size
    if ($writeResp.Count -ge 43) {
        $cipReplyService = $writeResp[40]
        $cipGenStatus    = $writeResp[42]

        Write-Host ("CIP Reply Svc    : 0x{0:X2} (esperado 0xCD)" -f $cipReplyService) -ForegroundColor DarkGray
        Write-Host ("CIP General Status: 0x{0:X2} (0x00 = OK)" -f $cipGenStatus) -ForegroundColor DarkGray

        if ($cipGenStatus -ne 0x00) {
            $errorMsg = switch ($cipGenStatus) {
                0x08 { "Servicio no soportado por el PLC" }
                0x14 { "Tag '$tagName' no encontrado. Verifica que sea una variable GLOBAL en CCW." }
                0x04 { "Fragmentacion: datos demasiado grandes" }
                0x0C { "Objeto no encontrado" }
                0x13 { "Datos insuficientes" }
                0x26 { "El path del tag es invalido o el tag no existe" }
                default { "Error CIP (ver codigo en manual CIP)" }
            }
            throw "CIP Write fallo (Status=0x$("{0:X2}" -f $cipGenStatus)): $errorMsg"
        }
    } else {
        Write-Host "ADVERTENCIA: Respuesta corta ($($writeResp.Count) bytes), no se pudo verificar CIP status." -ForegroundColor Yellow
    }

    Write-Host ("OK -> Tag '{0}' -> {1}" -f $tagName, $Action) -ForegroundColor Green
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "Sugerencias de diagnostico:" -ForegroundColor Yellow
    Write-Host "  1. Verifica que '$tagName' sea una variable GLOBAL BOOL en CCW (no local, no I/O directo)." -ForegroundColor Yellow
    Write-Host "  2. Asegurate de que el PLC este en modo RUN o REM RUN." -ForegroundColor Yellow
    Write-Host "  3. Confirma la IP: $plcIP puerto $port." -ForegroundColor Yellow
    Write-Host "  4. Si el tag es correcto pero falla, prueba con la coma de firmware: CCW > Controller Properties > EtherNet/IP." -ForegroundColor Yellow
    exit 1
}
finally {
    if ($stream) { $stream.Close() }
    $client.Close()
}
