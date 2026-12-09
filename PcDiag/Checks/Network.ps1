Register-PcDiagCheck -Id 'Network' -Title 'Сеть'

# Как собираем: сколько пингов, куда ходим наружу, за какой период смотрим журналы.
$script:NetworkProbe = @{
    PingCount         = 10
    PingIntervalMs    = 100
    PingTimeoutMs     = 1000
    EarlyStopTimeouts = 3
    ExternalTarget    = '77.88.8.8'
    DnsTestName       = 'ya.ru'
    LookbackDays      = 7
    TopTcpOwners      = 3
}

# Как оцениваем.
$script:NetworkRule = @{
    GatewayLossWarnPercent = 10
    GatewayLossFailPercent = 50
    DnsSlowMs              = 1000
    EthernetMinBps         = 100000000
    WifiRssiWarnDbm        = -76
    WlanFailWarnCount      = 3
}

# NdisPhysicalMedium: 14 — Ethernet (802.3), 9 — Wi-Fi (Native 802.11).
# Bluetooth, мобильные модемы, VPN и виртуальные адаптеры в проверку не попадают.
$script:NetworkMedium = @{ 14 = 'Ethernet'; 9 = 'Wi-Fi' }

# Native WiFi API: RSSI и канал числами, без локализованного вывода netsh.
# Сведения о самой сети (SSID, качество в %) Windows 11 закрывает настройкой местоположения — их не берём.
$script:NetworkWlanCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class PcDiagWlanInterface {
    public string Description;
    public int State;
    public int Channel;
    public int ChannelError;
    public int Rssi;
    public int RssiError;
}
public static class PcDiagWlan {
    [DllImport("wlanapi.dll")] private static extern uint WlanOpenHandle(uint clientVersion, IntPtr reserved, out uint negotiatedVersion, out IntPtr clientHandle);
    [DllImport("wlanapi.dll")] private static extern uint WlanCloseHandle(IntPtr clientHandle, IntPtr reserved);
    [DllImport("wlanapi.dll")] private static extern uint WlanEnumInterfaces(IntPtr clientHandle, IntPtr reserved, out IntPtr interfaceList);
    [DllImport("wlanapi.dll")] private static extern uint WlanQueryInterface(IntPtr clientHandle, ref Guid interfaceGuid, uint opCode, IntPtr reserved, out uint dataSize, out IntPtr data, IntPtr opcodeValueType);
    [DllImport("wlanapi.dll")] private static extern void WlanFreeMemory(IntPtr memory);

    private const uint ErrorServiceNotActive = 1062;

    private static int QueryInt(IntPtr handle, Guid guid, uint opCode, out int error) {
        uint size; IntPtr data;
        uint rc = WlanQueryInterface(handle, ref guid, opCode, IntPtr.Zero, out size, out data, IntPtr.Zero);
        error = (int)rc;
        if (rc != 0) { return 0; }
        try { return Marshal.ReadInt32(data, 0); } finally { WlanFreeMemory(data); }
    }

    public static PcDiagWlanInterface[] Query() {
        List<PcDiagWlanInterface> result = new List<PcDiagWlanInterface>();
        IntPtr handle; uint version;
        uint rc = WlanOpenHandle(2, IntPtr.Zero, out version, out handle);
        if (rc == ErrorServiceNotActive) { return result.ToArray(); }
        if (rc != 0) { throw new System.ComponentModel.Win32Exception((int)rc); }
        try {
            IntPtr list;
            rc = WlanEnumInterfaces(handle, IntPtr.Zero, out list);
            if (rc != 0) { throw new System.ComponentModel.Win32Exception((int)rc); }
            try {
                int count = Marshal.ReadInt32(list, 0);
                for (int i = 0; i < count; i++) {
                    // WLAN_INTERFACE_INFO: GUID (16) + WCHAR[256] (512) + state (4) = 532 байта; список начинается после двух DWORD.
                    IntPtr item = new IntPtr(list.ToInt64() + 8 + i * 532);
                    byte[] raw = new byte[16];
                    Marshal.Copy(item, raw, 0, 16);
                    Guid guid = new Guid(raw);
                    PcDiagWlanInterface info = new PcDiagWlanInterface();
                    info.Description = Marshal.PtrToStringUni(new IntPtr(item.ToInt64() + 16));
                    info.State = Marshal.ReadInt32(item, 16 + 512);
                    info.Channel = QueryInt(handle, guid, 8, out info.ChannelError);
                    info.Rssi = QueryInt(handle, guid, 0x10000102, out info.RssiError);
                    result.Add(info);
                }
            } finally { WlanFreeMemory(list); }
        } finally { WlanCloseHandle(handle, IntPtr.Zero); }
        return result.ToArray();
    }
}
'@

# --- Обёртки над системными командами ---------------------------------------------------
# NetAdapter, NetTCPIP и DnsClient сгенерированы из CDXML: Pester не может замокать их напрямую.
# Тесты мокают эти обёртки.

function Invoke-NetworkHealthQuery {
    <# «Объект не найден» (нет маршрута, нет профиля сети) — это пустой ответ, а не ошибка. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [scriptblock]$Query)
    try { & $Query }
    catch {
        if ($_.CategoryInfo.Category -eq [System.Management.Automation.ErrorCategory]::ObjectNotFound) { return }
        throw
    }
}

function Get-NetworkHealthAdapter {
    [CmdletBinding()]
    param()
    Invoke-NetworkHealthQuery { Get-NetAdapter -ErrorAction Stop }
}

function Get-NetworkHealthIPAddress {
    [CmdletBinding()]
    param()
    Invoke-NetworkHealthQuery { Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop }
}

function Get-NetworkHealthRoute {
    [CmdletBinding()]
    param()
    Invoke-NetworkHealthQuery { Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop }
}

function Get-NetworkHealthDnsServer {
    [CmdletBinding()]
    param()
    Invoke-NetworkHealthQuery { Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop }
}

function Get-NetworkHealthProfile {
    [CmdletBinding()]
    param()
    Invoke-NetworkHealthQuery { Get-NetConnectionProfile -ErrorAction Stop }
}

function Get-NetworkHealthTcpConnection {
    [CmdletBinding()]
    param()
    Invoke-NetworkHealthQuery { Get-NetTCPConnection -ErrorAction Stop }
}

function Send-NetworkHealthPing {
    <# Один пинг через .NET: статус — значение перечисления, а не переведённый текст ping.exe. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Target,
        [Parameter(Mandatory)] [int]$TimeoutMs
    )
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        $reply = $ping.Send($Target, $TimeoutMs)
        [pscustomobject]@{ Status = [string]$reply.Status; RoundtripMs = [int]$reply.RoundtripTime }
    }
    catch {
        # Исключение (например, адрес недостижим на уровне стека) для пинга — то же, что потеря пакета.
        [pscustomobject]@{ Status = 'Exception: ' + $_.Exception.GetType().Name; RoundtripMs = 0 }
    }
    finally { $ping.Dispose() }
}

function Resolve-NetworkHealthName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Server,
        [Parameter(Mandatory)] [string]$Name
    )
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        $answer = @(Resolve-DnsName -Name $Name -Server $Server -Type A -DnsOnly -QuickTimeout -ErrorAction Stop | Where-Object { $_.Type -eq 'A' })
        $timer.Stop()
        [ordered]@{ Server = $Server; Ok = ($answer.Count -gt 0); Ms = [int]$timer.ElapsedMilliseconds; Error = '' }
    }
    catch {
        $timer.Stop()
        # Код ошибки (ERROR_TIMEOUT, DNS_ERROR_RCODE_...) — без переведённого текста.
        $code = ([string]$_.FullyQualifiedErrorId -split ',')[0]
        [ordered]@{ Server = $Server; Ok = $false; Ms = [int]$timer.ElapsedMilliseconds; Error = $code }
    }
}

function Get-NetworkHealthWifiSignal {
    <# Сигнал Wi-Fi через wlanapi.dll. Если компиляция или вызов не удались — Available = $false, а не ошибка проверки. #>
    [CmdletBinding()]
    param()
    try {
        if (-not ('PcDiagWlan' -as [type])) { Add-Type -TypeDefinition $script:NetworkWlanCode -ErrorAction Stop }
        $interfaces = @(foreach ($item in [PcDiagWlan]::Query()) {
                [ordered]@{
                    Description = [string]$item.Description
                    Connected   = ($item.State -eq 1)
                    Channel     = $(if ($item.ChannelError -eq 0) { [int]$item.Channel } else { $null })
                    Rssi        = $(if ($item.RssiError -eq 0) { [int]$item.Rssi } else { $null })
                }
            })
        [ordered]@{ Available = $true; Error = ''; Interfaces = $interfaces }
    }
    catch {
        [ordered]@{ Available = $false; Error = $_.Exception.Message; Interfaces = @() }
    }
}

# --- Сбор данных --------------------------------------------------------------------------

function Measure-NetworkHealthPing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Role,
        [Parameter(Mandatory)] [string]$Target
    )
    $probe = $script:NetworkProbe
    $sent = 0
    $times = [System.Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $probe.PingCount; $i++) {
        $sent++
        $reply = Send-NetworkHealthPing -Target $Target -TimeoutMs $probe.PingTimeoutMs
        if ($reply.Status -eq 'Success') { $times.Add([int]$reply.RoundtripMs) }
        # Цель молчит с самого начала: дальше ждать по секунде на пакет незачем.
        elseif ($times.Count -eq 0 -and $sent -ge $probe.EarlyStopTimeouts) { break }
        if ($i -lt $probe.PingCount - 1) { Start-Sleep -Milliseconds $probe.PingIntervalMs }
    }
    $avg = $null
    $max = $null
    if ($times.Count -gt 0) {
        $stat = $times | Measure-Object -Average -Maximum
        $avg = [int][math]::Round($stat.Average)
        $max = [int]$stat.Maximum
    }
    [ordered]@{ Role = $Role; Target = $Target; Sent = $sent; Received = $times.Count; AvgMs = $avg; MaxMs = $max }
}

function Get-NetworkData {
    [CmdletBinding()]
    param()

    $probe = $script:NetworkProbe
    $since = (Get-Date).AddDays(-$probe.LookbackDays)

    $addresses = @(Get-NetworkHealthIPAddress)
    $routes = @(Get-NetworkHealthRoute)
    $dnsServers = @(Get-NetworkHealthDnsServer)
    $profiles = @(Get-NetworkHealthProfile)

    # Только физические Ethernet и Wi-Fi: у остальных адаптеров «нет адреса» — норма, а не поломка.
    $adapters = @(foreach ($adapter in @(Get-NetworkHealthAdapter | Sort-Object -Property ifIndex)) {
            $medium = $script:NetworkMedium[[int]$adapter.NdisPhysicalMedium]
            if (-not $adapter.HardwareInterface -or $adapter.Virtual -or -not $medium) { continue }
            $index = [int]$adapter.ifIndex
            $duplex = $null
            if ($null -ne $adapter.FullDuplex -and [string]$adapter.FullDuplex -ne '') { $duplex = [bool]$adapter.FullDuplex }
            $connectivity = ''
            # Не $profile: это автоматическая переменная PowerShell.
            $netProfile = @($profiles | Where-Object { [int]$_.InterfaceIndex -eq $index }) | Select-Object -First 1
            if ($null -ne $netProfile) { $connectivity = [string]$netProfile.IPv4Connectivity }
            [ordered]@{
                Index        = $index
                Medium       = $medium
                Description  = [string]$adapter.InterfaceDescription
                Status       = [string]$adapter.Status
                RxBps        = [long]$adapter.ReceiveLinkSpeed
                TxBps        = [long]$adapter.TransmitLinkSpeed
                FullDuplex   = $duplex
                IPv4         = @($addresses | Where-Object { [int]$_.InterfaceIndex -eq $index } | ForEach-Object {
                        [ordered]@{ Address = [string]$_.IPAddress; Prefix = [int]$_.PrefixLength; Origin = [string]$_.PrefixOrigin }
                    })
                Gateways     = @($routes | Where-Object { [int]$_.InterfaceIndex -eq $index } | ForEach-Object { [string]$_.NextHop } | Select-Object -Unique)
                DnsServers   = @($dnsServers | Where-Object { [int]$_.InterfaceIndex -eq $index } | ForEach-Object { @($_.ServerAddresses) } | ForEach-Object { [string]$_ } | Select-Object -Unique)
                Connectivity = $connectivity
            }
        })

    # Проверяем связь только через адаптеры, по которым реально идёт трафик: подключён и есть шлюз.
    # Иначе DNS отключённого адаптера даёт ложную тревогу.
    $active = @($adapters | Where-Object { $_.Status -eq 'Up' -and @($_.Gateways).Count -gt 0 })
    $pings = [System.Collections.Generic.List[object]]::new()
    foreach ($gateway in @($active | ForEach-Object { @($_.Gateways) } | Select-Object -Unique)) {
        $pings.Add((Measure-NetworkHealthPing -Role 'Gateway' -Target $gateway))
    }
    $dns = [System.Collections.Generic.List[object]]::new()
    if ($active.Count -gt 0) {
        $pings.Add((Measure-NetworkHealthPing -Role 'External' -Target $probe.ExternalTarget))
        foreach ($server in @($active | ForEach-Object { @($_.DnsServers) } | Select-Object -Unique)) {
            $dns.Add((Resolve-NetworkHealthName -Server $server -Name $probe.DnsTestName))
        }
    }

    $wifi = [ordered]@{ Available = $false; Error = ''; Interfaces = @() }
    if (@($adapters | Where-Object { $_.Medium -eq 'Wi-Fi' }).Count -gt 0) { $wifi = Get-NetworkHealthWifiSignal }

    # Wi-Fi за период: 8001 — подключился, 8002 — не смог подключиться, 8003 — отключился.
    # SSID и имя профиля не берём: отчёту они не нужны.
    $wlanFilter = @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Id = 8001, 8002, 8003; StartTime = $since }
    $wlanEvents = @(Get-PcDiagWinEvent -Filter $wlanFilter)
    $lastFailure = $wlanEvents | Where-Object { $_.Id -eq 8002 } | Sort-Object -Property TimeCreated | Select-Object -Last 1
    $failure = $null
    if ($null -ne $lastFailure) {
        $fields = ConvertFrom-PcDiagEventData -Record $lastFailure
        $failure = [ordered]@{
            Time       = $lastFailure.TimeCreated.ToString('s')
            ReasonCode = '0x{0:X}' -f (ConvertTo-PcDiagInt64 -Value $fields['ReasonCode'])
            Rssi       = $(if ($fields['RSSI']) { [int](ConvertTo-PcDiagInt64 -Value $fields['RSSI']) } else { $null })
        }
    }
    $wlan = [ordered]@{
        Connected    = @($wlanEvents | Where-Object { $_.Id -eq 8001 }).Count
        Failed       = @($wlanEvents | Where-Object { $_.Id -eq 8002 }).Count
        Disconnected = @($wlanEvents | Where-Object { $_.Id -eq 8003 }).Count
        LastFailure  = $failure
    }

    # Tcpip: 4199 — конфликт IP-адресов, 4231 и 4266 — исчерпаны свободные сетевые порты.
    $tcpFilter = @{ LogName = 'System'; ProviderName = 'Tcpip'; Id = 4199, 4231, 4266; StartTime = $since }
    $tcpEvents = @(foreach ($group in @(Get-PcDiagWinEvent -Filter $tcpFilter | Group-Object -Property Id)) {
            $last = ($group.Group | Sort-Object -Property TimeCreated | Select-Object -Last 1).TimeCreated
            [ordered]@{ Id = [int]$group.Name; Total = $group.Count; Last = $last.ToString('s') }
        })

    # Кто держит больше всего TCP-соединений: при исчерпании портов виновник обычно один.
    # Берём только имя процесса: путь к файлу может содержать имя пользователя.
    # PID 0 (Idle) — закрытые соединения в TIME_WAIT: они уже ничьи, поэтому считаем их отдельно.
    $connections = @(Get-NetworkHealthTcpConnection)
    $timeWait = @($connections | Where-Object { [string]$_.State -eq 'TimeWait' }).Count
    $owners = @($connections | Where-Object { [int]$_.OwningProcess -ne 0 } | Group-Object -Property OwningProcess | Sort-Object -Property Count -Descending |
            Select-Object -First $probe.TopTcpOwners | ForEach-Object {
                # Процесс мог завершиться между двумя вызовами — тогда остаётся только PID.
                $process = Get-Process -Id ([int]$_.Name) -ErrorAction SilentlyContinue
                $processName = "PID $($_.Name)"
                if ($null -ne $process) { $processName = $process.ProcessName }
                [ordered]@{ Process = $processName; Connections = $_.Count }
            })

    [ordered]@{
        Days           = $probe.LookbackDays
        Adapters       = $adapters
        Pings          = $pings.ToArray()
        Dns            = $dns.ToArray()
        Wifi           = $wifi
        Wlan           = $wlan
        TcpEvents      = $tcpEvents
        TcpConnections = $connections.Count
        TcpTimeWait    = $timeWait
        TcpOwners      = $owners
    }
}

# --- Оценка ---------------------------------------------------------------------------------

function Format-NetworkSpeed {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [long]$Bps)
    if ($Bps -ge 1000000000) { return ('{0} Гбит/с' -f (Format-PcDiagNumber -Value ($Bps / 1e9))) }
    '{0} Мбит/с' -f (Format-PcDiagNumber -Value ($Bps / 1e6) -Decimals 0)
}

function Test-Network {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)] $Data)

    $rule = $script:NetworkRule
    $findings = [System.Collections.Generic.List[object]]::new()
    $parts = [System.Collections.Generic.List[string]]::new()
    function Add-Finding([string]$Level, [string]$Text) { $findings.Add([pscustomobject]@{ Level = $Level; Text = $Text }) }

    $adapters = @((Get-PcDiagField -Data $Data -Name 'Adapters') | Where-Object { $null -ne $_ })
    $connected = @($adapters | Where-Object { $_.Status -eq 'Up' })
    if ($connected.Count -eq 0) {
        $state = @($adapters | ForEach-Object { '{0} — {1}' -f $_.Medium, $_.Status })
        $summary = 'нет подключения ни по кабелю, ни по Wi-Fi'
        if ($state.Count -eq 0) { $summary = 'физических сетевых адаптеров не найдено' }
        return New-PcDiagVerdict -Status Fail -Summary $summary -Details $state
    }

    $wifi = Get-PcDiagField -Data $Data -Name 'Wifi'
    $wifiInterfaces = @((Get-PcDiagField -Data $wifi -Name 'Interfaces') | Where-Object { $null -ne $_ })

    # Каждое подключённое соединение: тип, скорость, адрес.
    foreach ($adapter in $connected) {
        $text = [System.Collections.Generic.List[string]]::new()
        $text.Add($adapter.Medium)
        if ($adapter.Medium -eq 'Wi-Fi') {
            $signal = $wifiInterfaces | Where-Object { $_.Description -eq $adapter.Description -and $_.Connected } | Select-Object -First 1
            if ($null -ne $signal -and $null -ne $signal.Rssi) {
                $text.Add(('{0} дБм' -f $signal.Rssi))
                if ($null -ne $signal.Channel) { $text.Add(('канал {0}' -f $signal.Channel)) }
                if ([int]$signal.Rssi -le $rule.WifiRssiWarnDbm) {
                    Add-Finding 'Warn' ('слабый сигнал Wi-Fi: {0} дБм (порог {1} дБм), возможны обрывы и низкая скорость' -f $signal.Rssi, $rule.WifiRssiWarnDbm)
                }
            }
            else { $text.Add('сигнал недоступен') }
            # Приём и передача у Wi-Fi разные; в мегабитах, чтобы строка была короткой.
            $text.Add(('{0}/{1} Мбит/с' -f (Format-PcDiagNumber -Value ($adapter.RxBps / 1e6) -Decimals 0), (Format-PcDiagNumber -Value ($adapter.TxBps / 1e6) -Decimals 0)))
        }
        else {
            $text.Add((Format-NetworkSpeed -Bps $adapter.RxBps))
            if ($adapter.RxBps -gt 0 -and $adapter.RxBps -lt $rule.EthernetMinBps) {
                Add-Finding 'Warn' ('кабель подключён на {0}: проверьте патч-корд, розетку и порт коммутатора' -f (Format-NetworkSpeed -Bps $adapter.RxBps))
            }
            if ($adapter.FullDuplex -eq $false) {
                Add-Finding 'Warn' 'полудуплекс на кабеле: обычно это несогласованные настройки сетевой карты и коммутатора'
            }
        }

        $ipv4 = @($adapter.IPv4 | Where-Object { $null -ne $_ })
        $apipa = @($ipv4 | Where-Object { $_.Address -like '169.254.*' })
        if ($apipa.Count -gt 0) {
            $text.Add('адрес 169.254')
            Add-Finding 'Fail' ('{0}: адрес {1} — DHCP не выдал адрес (сервер DHCP или роутер не отвечает)' -f $adapter.Medium, $apipa[0].Address)
        }
        elseif ($ipv4.Count -eq 0) {
            $text.Add('нет IPv4-адреса')
            Add-Finding 'Fail' ('{0}: нет IPv4-адреса' -f $adapter.Medium)
        }
        elseif (@($ipv4 | Where-Object { $_.Origin -eq 'Dhcp' }).Count -gt 0) { $text.Add('DHCP') }
        else { $text.Add('адрес вручную') }

        if ($adapter.Connectivity -and $adapter.Connectivity -ne 'Internet') {
            Add-Finding 'Warn' ('{0}: Windows не видит интернет (IPv4Connectivity = {1})' -f $adapter.Medium, $adapter.Connectivity)
        }
        $parts.Add(($text -join ', '))
    }

    if (@($connected | Where-Object { @($_.Gateways).Count -gt 0 }).Count -eq 0) {
        Add-Finding 'Fail' 'нет основного шлюза: в другие сети и в интернет ПК не выйдет'
    }

    # Пинги и DNS.
    $pings = @((Get-PcDiagField -Data $Data -Name 'Pings') | Where-Object { $null -ne $_ })
    foreach ($ping in @($pings | Where-Object { $_.Role -eq 'Gateway' })) {
        $loss = [int][math]::Round(100 * ($ping.Sent - $ping.Received) / [math]::Max(1, $ping.Sent))
        $latency = ''
        if ($null -ne $ping.AvgMs) { $latency = ', {0} мс' -f $ping.AvgMs }
        $parts.Add(('шлюз: потерь {0} %{1}' -f $loss, $latency))
        if ($loss -ge $rule.GatewayLossFailPercent) { Add-Finding 'Fail' ('шлюз {0}: потеряно {1} из {2} пакетов' -f $ping.Target, ($ping.Sent - $ping.Received), $ping.Sent) }
        elseif ($loss -ge $rule.GatewayLossWarnPercent) { Add-Finding 'Warn' ('шлюз {0}: потеряно {1} из {2} пакетов — нестабильная связь до роутера' -f $ping.Target, ($ping.Sent - $ping.Received), $ping.Sent) }
    }

    $dns = @((Get-PcDiagField -Data $Data -Name 'Dns') | Where-Object { $null -ne $_ })
    if ($dns.Count -gt 0) {
        $ok = @($dns | Where-Object { $_.Ok })
        if ($ok.Count -eq 0) {
            $parts.Add('DNS: не отвечает')
            Add-Finding 'Fail' ('ни один DNS-сервер не разрешил имя ({0})' -f (($dns | ForEach-Object { '{0}: {1}' -f $_.Server, $_.Error }) -join '; '))
        }
        else {
            $fastest = [int](@($ok | ForEach-Object { $_.Ms }) | Measure-Object -Minimum).Minimum
            $parts.Add(('DNS: {0} мс' -f $fastest))
            if ($fastest -gt $rule.DnsSlowMs) { Add-Finding 'Warn' ('DNS отвечает медленно: {0} мс — сайты будут долго открываться' -f $fastest) }
            foreach ($bad in @($dns | Where-Object { -not $_.Ok })) {
                Add-Finding 'Warn' ('DNS-сервер {0} не отвечает ({1}): при сбое основного имена не разрешатся' -f $bad.Server, $bad.Error)
            }
        }
    }

    foreach ($ping in @($pings | Where-Object { $_.Role -eq 'External' })) {
        if ($ping.Received -gt 0) { $parts.Add(('интернет: {0} мс' -f $ping.AvgMs)) }
        else {
            $parts.Add('интернет: нет ответа')
            Add-Finding 'Warn' ('внешний адрес {0} не ответил на пинг' -f $ping.Target)
        }
    }

    # Журналы за период.
    $days = Get-PcDiagField -Data $Data -Name 'Days'
    $wlan = Get-PcDiagField -Data $Data -Name 'Wlan'
    if ($null -ne $wlan -and ($wlan.Failed + $wlan.Disconnected) -gt 0) {
        $parts.Add(('Wi-Fi за {0} дн.: разрывов {1}, неудачных подключений {2}' -f $days, $wlan.Disconnected, $wlan.Failed))
        if ($wlan.Failed -ge $rule.WlanFailWarnCount) {
            $text = 'неудачных подключений к Wi-Fi за {0} дн.: {1}' -f $days, $wlan.Failed
            $last = $wlan.LastFailure
            if ($null -ne $last) {
                $text += '; последний раз {0}, код причины {1}' -f (ConvertFrom-PcDiagDate -Text $last.Time).ToString('dd.MM.yyyy HH:mm'), $last.ReasonCode
                if ($null -ne $last.Rssi) { $text += (', сигнал {0} дБм' -f $last.Rssi) }
            }
            Add-Finding 'Warn' $text
        }
    }

    $tcpEvents = @((Get-PcDiagField -Data $Data -Name 'TcpEvents') | Where-Object { $null -ne $_ })
    $conflicts = @($tcpEvents | Where-Object { $_.Id -eq 4199 })
    if ($conflicts.Count -gt 0) {
        # Measure-Object -Property не видит ключи словаря, поэтому суммируем значения сами.
        $total = (@($conflicts | ForEach-Object { [int]$_.Total }) | Measure-Object -Sum).Sum
        Add-Finding 'Warn' ('конфликт IP-адресов за {0} дн.: событий {1}, последнее {2} — в сети есть устройство с тем же адресом' -f $days, $total, (ConvertFrom-PcDiagDate -Text $conflicts[0].Last).ToString('dd.MM.yyyy HH:mm'))
    }
    $exhausted = @($tcpEvents | Where-Object { $_.Id -in 4231, 4266 })
    if ($exhausted.Count -gt 0) {
        $total = (@($exhausted | ForEach-Object { [int]$_.Total }) | Measure-Object -Sum).Sum
        $last = (@($exhausted | ForEach-Object { $_.Last }) | Sort-Object | Select-Object -Last 1)
        $text = 'исчерпание сетевых портов за {0} дн.: событий {1}, последнее {2}' -f $days, $total, (ConvertFrom-PcDiagDate -Text $last).ToString('dd.MM.yyyy HH:mm')
        $owners = @((Get-PcDiagField -Data $Data -Name 'TcpOwners') | Where-Object { $null -ne $_ })
        if ($owners.Count -gt 0) {
            $text += '; больше всего TCP-соединений сейчас у: ' + (($owners | ForEach-Object { '{0} ({1})' -f $_.Process, $_.Connections }) -join ', ')
        }
        $timeWait = Get-PcDiagField -Data $Data -Name 'TcpTimeWait'
        if ($timeWait -gt 0) { $text += ('; закрытых соединений в TIME_WAIT: {0}' -f $timeWait) }
        Add-Finding 'Warn' $text
    }

    $status = 'OK'
    foreach ($finding in $findings) { $status = Get-PcDiagWorstLevel -Current $status -Candidate $finding.Level }
    New-PcDiagVerdict -Status $status -Summary ($parts -join '; ') -Details @($findings | ForEach-Object { $_.Text })
}
