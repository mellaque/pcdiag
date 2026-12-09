BeforeDiscovery {
    $onWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
}

BeforeAll {
    $root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $root 'PcDiag/PcDiag.psd1') -Force

    # Адреса — из диапазонов для документации (RFC 5737): 192.0.2.0/24 и 198.51.100.0/24.
    function New-TestAdapter {
        param(
            [string]$Medium = 'Ethernet', [string]$Status = 'Up', [long]$Rx = 100000000, [long]$Tx = 100000000,
            $FullDuplex = $true, [string]$Address = '192.0.2.46', [string]$Origin = 'Dhcp',
            [string[]]$Gateways = @('192.0.2.1'), [string[]]$Dns = @('192.0.2.1'), [string]$Connectivity = 'Internet',
            [string]$Description = 'Test Ethernet Controller'
        )
        $ipv4 = @()
        if ($Address) { $ipv4 = @([ordered]@{ Address = $Address; Prefix = 24; Origin = $Origin }) }
        [ordered]@{
            Index = 1; Medium = $Medium; Description = $Description; Status = $Status; RxBps = $Rx; TxBps = $Tx
            FullDuplex = $FullDuplex; IPv4 = $ipv4; Gateways = @($Gateways); DnsServers = @($Dns); Connectivity = $Connectivity
        }
    }

    function New-TestPing {
        param([string]$Role = 'Gateway', [string]$Target = '192.0.2.1', [int]$Sent = 10, [int]$Received = 10, $AvgMs = 1, $MaxMs = 3)
        if ($Received -eq 0) { $AvgMs = $null; $MaxMs = $null }
        [ordered]@{ Role = $Role; Target = $Target; Sent = $Sent; Received = $Received; AvgMs = $AvgMs; MaxMs = $MaxMs }
    }

    function New-TestNetwork {
        param(
            [object[]]$Adapters = @(New-TestAdapter),
            [object[]]$Pings = @((New-TestPing), (New-TestPing -Role 'External' -Target '77.88.8.8' -AvgMs 30)),
            [object[]]$Dns = @([ordered]@{ Server = '192.0.2.1'; Ok = $true; Ms = 241; Error = '' }),
            $Wifi = [ordered]@{ Available = $true; Error = ''; Interfaces = @() },
            $Wlan = [ordered]@{ Connected = 0; Failed = 0; Disconnected = 0; LastFailure = $null },
            [object[]]$TcpEvents = @(),
            [object[]]$TcpOwners = @(),
            [int]$TcpTimeWait = 0
        )
        [ordered]@{
            Days = 7; Adapters = @($Adapters); Pings = @($Pings); Dns = @($Dns); Wifi = $Wifi; Wlan = $Wlan
            TcpEvents = @($TcpEvents); TcpConnections = 0; TcpTimeWait = $TcpTimeWait; TcpOwners = @($TcpOwners)
        }
    }

    function Invoke-TestNetwork {
        param($Data)
        InModuleScope PcDiag -Parameters @{ Data = $Data } { Test-Network -Data $Data }
    }

    $wifiAdapter = New-TestAdapter -Medium 'Wi-Fi' -Description 'Test Wi-Fi Adapter' -Rx 216000000 -Tx 44000000 -FullDuplex $false -Address '192.0.2.50'
}

Describe 'Test-Network' {
    It 'сценарий рабочего ПК: кабель в порядке, но были исчерпаны сетевые порты' {
        $data = New-TestNetwork -Pings @((New-TestPing -AvgMs 0), (New-TestPing -Role 'External' -Target '77.88.8.8' -AvgMs 30)) `
            -TcpEvents @(
                [ordered]@{ Id = 4266; Total = 2; Last = '2026-12-09T11:40:00' }
                [ordered]@{ Id = 4231; Total = 1; Last = '2026-12-09T12:10:00' }
            ) `
            -TcpOwners @([ordered]@{ Process = 'svchost'; Connections = 120 }, [ordered]@{ Process = 'chrome'; Connections = 80 })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Warn'
        $verdict.Summary | Should -Be 'Ethernet, 100 Мбит/с, DHCP; шлюз: потерь 0 %, 0 мс; DNS: 241 мс; интернет: 30 мс'
        $verdict.Details | Should -HaveCount 1
        $verdict.Details[0] | Should -Be 'исчерпание сетевых портов за 7 дн.: событий 3, последнее 09.12.2026 12:10; больше всего TCP-соединений сейчас у: svchost (120), chrome (80)'
    }

    It 'сценарий ноутбука: Wi-Fi работает, но были неудачные подключения' {
        $data = New-TestNetwork -Adapters @($wifiAdapter) `
            -Pings @((New-TestPing -AvgMs 3), (New-TestPing -Role 'External' -Target '77.88.8.8' -AvgMs 60)) `
            -Dns @([ordered]@{ Server = '192.0.2.1'; Ok = $true; Ms = 272; Error = '' }) `
            -Wifi ([ordered]@{ Available = $true; Error = ''; Interfaces = @([ordered]@{ Description = 'Test Wi-Fi Adapter'; Connected = $true; Channel = 36; Rssi = -75 }) }) `
            -Wlan ([ordered]@{ Connected = 10; Failed = 3; Disconnected = 8; LastFailure = [ordered]@{ Time = '2026-12-07T12:41:00'; ReasonCode = '0x48005'; Rssi = -72 } })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Warn'
        $verdict.Summary | Should -Be 'Wi-Fi, -75 дБм, канал 36, 216/44 Мбит/с, DHCP; шлюз: потерь 0 %, 3 мс; DNS: 272 мс; интернет: 60 мс; Wi-Fi за 7 дн.: разрывов 8, неудачных подключений 3'
        $verdict.Details[0] | Should -Be 'неудачных подключений к Wi-Fi за 7 дн.: 3; последний раз 07.12.2026 12:41, код причины 0x48005, сигнал -72 дБм'
    }

    It 'всё в порядке — OK без пояснений' {
        $verdict = Invoke-TestNetwork -Data (New-TestNetwork -Adapters @(New-TestAdapter -Rx 1000000000 -Tx 1000000000))
        $verdict.Status | Should -Be 'OK'
        $verdict.Summary | Should -Match '^Ethernet, 1 Гбит/с, DHCP;'
        $verdict.Details | Should -HaveCount 0
    }

    It 'ничего не подключено — проблема со списком состояний' {
        $adapters = @((New-TestAdapter -Status 'Disconnected'), (New-TestAdapter -Medium 'Wi-Fi' -Status 'Disconnected'))
        $verdict = Invoke-TestNetwork -Data (New-TestNetwork -Adapters $adapters)
        $verdict.Status | Should -Be 'Fail'
        $verdict.Summary | Should -Be 'нет подключения ни по кабелю, ни по Wi-Fi'
        $verdict.Details -join '; ' | Should -Be 'Ethernet — Disconnected; Wi-Fi — Disconnected'
    }

    It 'нет физических адаптеров — проблема' {
        $verdict = Invoke-TestNetwork -Data (New-TestNetwork -Adapters @())
        $verdict.Status | Should -Be 'Fail'
        $verdict.Summary | Should -Be 'физических сетевых адаптеров не найдено'
    }

    It 'адрес 169.254 — DHCP не выдал адрес' {
        $verdict = Invoke-TestNetwork -Data (New-TestNetwork -Adapters @(New-TestAdapter -Address '169.254.28.117' -Origin 'WellKnown' -Gateways @()) -Pings @() -Dns @())
        $verdict.Status | Should -Be 'Fail'
        $verdict.Summary | Should -Match 'адрес 169\.254'
        $verdict.Details[0] | Should -Match 'DHCP не выдал адрес'
    }

    It 'нет основного шлюза — проблема' {
        $verdict = Invoke-TestNetwork -Data (New-TestNetwork -Adapters @(New-TestAdapter -Gateways @()) -Pings @() -Dns @())
        $verdict.Status | Should -Be 'Fail'
        $verdict.Details | Should -Contain 'нет основного шлюза: в другие сети и в интернет ПК не выйдет'
    }

    It 'потери до шлюза: <Received> из 10 -> <Expected>' -ForEach @(
        @{ Received = 10; Expected = 'OK' }
        @{ Received = 8; Expected = 'Warn' }
        @{ Received = 4; Expected = 'Fail' }
    ) {
        $data = New-TestNetwork -Pings @((New-TestPing -Received $Received), (New-TestPing -Role 'External' -Target '77.88.8.8' -AvgMs 30))
        (Invoke-TestNetwork -Data $data).Status | Should -Be $Expected
    }

    It 'DNS: ни один сервер не ответил — проблема' {
        $data = New-TestNetwork -Dns @([ordered]@{ Server = '192.0.2.1'; Ok = $false; Ms = 7106; Error = 'ERROR_TIMEOUT' })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Fail'
        $verdict.Summary | Should -Match 'DNS: не отвечает'
        $verdict.Details[0] | Should -Match '192\.0\.2\.1: ERROR_TIMEOUT'
    }

    It 'DNS: медленный ответ — предупреждение' {
        (Invoke-TestNetwork -Data (New-TestNetwork -Dns @([ordered]@{ Server = '192.0.2.1'; Ok = $true; Ms = 1500; Error = '' }))).Status | Should -Be 'Warn'
    }

    It 'DNS: запасной сервер молчит — предупреждение, в сводке время рабочего' {
        $data = New-TestNetwork -Dns @(
            [ordered]@{ Server = '192.0.2.1'; Ok = $true; Ms = 50; Error = '' }
            [ordered]@{ Server = '198.51.100.1'; Ok = $false; Ms = 7000; Error = 'ERROR_TIMEOUT' }
        )
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Warn'
        $verdict.Summary | Should -Match 'DNS: 50 мс'
        $verdict.Details[0] | Should -Match '^DNS-сервер 198\.51\.100\.1 не отвечает'
    }

    It 'внешний адрес не отвечает — предупреждение' {
        $data = New-TestNetwork -Pings @((New-TestPing), (New-TestPing -Role 'External' -Target '77.88.8.8' -Sent 3 -Received 0))
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Warn'
        $verdict.Summary | Should -Match 'интернет: нет ответа$'
    }

    It 'Ethernet на 10 Мбит/с или в полудуплексе — предупреждение' {
        (Invoke-TestNetwork -Data (New-TestNetwork -Adapters @(New-TestAdapter -Rx 10000000 -Tx 10000000))).Status | Should -Be 'Warn'
        (Invoke-TestNetwork -Data (New-TestNetwork -Adapters @(New-TestAdapter -FullDuplex $false))).Status | Should -Be 'Warn'
    }

    It 'слабый сигнал Wi-Fi — предупреждение' {
        $data = New-TestNetwork -Adapters @($wifiAdapter) `
            -Wifi ([ordered]@{ Available = $true; Error = ''; Interfaces = @([ordered]@{ Description = 'Test Wi-Fi Adapter'; Connected = $true; Channel = 6; Rssi = -82 }) })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Warn'
        $verdict.Details[0] | Should -Match '^слабый сигнал Wi-Fi: -82 дБм'
    }

    It 'сигнал недоступен — так и пишет, но статус не портит' {
        $data = New-TestNetwork -Adapters @($wifiAdapter) -Wifi ([ordered]@{ Available = $false; Error = 'Add-Type blocked'; Interfaces = @() })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'OK'
        $verdict.Summary | Should -Match '^Wi-Fi, сигнал недоступен, 216/44 Мбит/с'
    }

    It 'Windows не видит интернет — предупреждение' {
        (Invoke-TestNetwork -Data (New-TestNetwork -Adapters @(New-TestAdapter -Connectivity 'LocalNetwork'))).Status | Should -Be 'Warn'
    }

    It 'при исчерпании портов показывает и число соединений в TIME_WAIT' {
        $data = New-TestNetwork -TcpEvents @([ordered]@{ Id = 4231; Total = 1; Last = '2026-12-09T12:10:00' }) `
            -TcpOwners @([ordered]@{ Process = 'svchost'; Connections = 8 }) -TcpTimeWait 234
        (Invoke-TestNetwork -Data $data).Details[0] | Should -Match 'у: svchost \(8\); закрытых соединений в TIME_WAIT: 234$'
    }

    It 'конфликт IP-адресов — предупреждение' {
        $data = New-TestNetwork -TcpEvents @([ordered]@{ Id = 4199; Total = 2; Last = '2026-12-08T09:00:00' })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'Warn'
        $verdict.Details[0] | Should -Match '^конфликт IP-адресов за 7 дн\.: событий 2'
    }

    It 'пара неудачных подключений Wi-Fi видна в сводке, но статус не портит' {
        $data = New-TestNetwork -Wlan ([ordered]@{ Connected = 5; Failed = 2; Disconnected = 4; LastFailure = $null })
        $verdict = Invoke-TestNetwork -Data $data
        $verdict.Status | Should -Be 'OK'
        $verdict.Summary | Should -Match 'Wi-Fi за 7 дн\.: разрывов 4, неудачных подключений 2$'
    }
}

Describe 'Get-NetworkData' -Skip:(-not $onWindows) {
    BeforeAll {
        function New-FakeNetEvent {
            param([string]$Provider, [int]$Id, [datetime]$Time, [hashtable]$Named = @{})
            $xml = '<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event"><EventData>'
            foreach ($name in $Named.Keys) { $xml += '<Data Name="{0}">{1}</Data>' -f $name, [Security.SecurityElement]::Escape([string]$Named[$name]) }
            $xml += '</EventData></Event>'
            $fake = [pscustomobject]@{ ProviderName = $Provider; Id = $Id; TimeCreated = $Time; Xml = $xml }
            $fake | Add-Member -MemberType ScriptMethod -Name ToXml -Value { $this.Xml }
            $fake
        }

        # Мокаем обёртки: сами командлеты NetAdapter и NetTCPIP сгенерированы из CDXML и не мокаются.
        Mock -ModuleName PcDiag Get-NetworkHealthAdapter {
            [pscustomobject]@{ ifIndex = 20; InterfaceDescription = 'Test Ethernet Controller'; Status = 'Up'; NdisPhysicalMedium = 14; HardwareInterface = $true; Virtual = $false; ReceiveLinkSpeed = 100000000; TransmitLinkSpeed = 100000000; FullDuplex = $true }
            [pscustomobject]@{ ifIndex = 45; InterfaceDescription = 'Test Wi-Fi Adapter'; Status = 'Disconnected'; NdisPhysicalMedium = 9; HardwareInterface = $true; Virtual = $false; ReceiveLinkSpeed = 0; TransmitLinkSpeed = 0; FullDuplex = $false }
            [pscustomobject]@{ ifIndex = 18; InterfaceDescription = 'Test Host-Only Adapter'; Status = 'Up'; NdisPhysicalMedium = 14; HardwareInterface = $false; Virtual = $true; ReceiveLinkSpeed = 1000000000; TransmitLinkSpeed = 1000000000; FullDuplex = $true }
            [pscustomobject]@{ ifIndex = 9; InterfaceDescription = 'Test Bluetooth PAN'; Status = 'Disconnected'; NdisPhysicalMedium = 10; HardwareInterface = $false; Virtual = $true; ReceiveLinkSpeed = 3000000; TransmitLinkSpeed = 3000000; FullDuplex = $true }
            [pscustomobject]@{ ifIndex = 32; InterfaceDescription = 'Test Mobile Broadband'; Status = 'Disconnected'; NdisPhysicalMedium = 8; HardwareInterface = $true; Virtual = $false; ReceiveLinkSpeed = 0; TransmitLinkSpeed = 0; FullDuplex = $null }
        }
        Mock -ModuleName PcDiag Get-NetworkHealthIPAddress {
            [pscustomobject]@{ InterfaceIndex = 20; IPAddress = '192.0.2.46'; PrefixLength = 24; PrefixOrigin = 'Dhcp' }
            [pscustomobject]@{ InterfaceIndex = 9; IPAddress = '169.254.28.117'; PrefixLength = 16; PrefixOrigin = 'WellKnown' }
        }
        Mock -ModuleName PcDiag Get-NetworkHealthRoute { [pscustomobject]@{ InterfaceIndex = 20; NextHop = '192.0.2.1' } }
        Mock -ModuleName PcDiag Get-NetworkHealthDnsServer {
            [pscustomobject]@{ InterfaceIndex = 20; ServerAddresses = @('192.0.2.1') }
            # DNS отключённого адаптера: если его проверять, будет ложная тревога.
            [pscustomobject]@{ InterfaceIndex = 45; ServerAddresses = @('198.51.100.1') }
        }
        Mock -ModuleName PcDiag Get-NetworkHealthProfile { [pscustomobject]@{ InterfaceIndex = 20; IPv4Connectivity = 'Internet' } }
        Mock -ModuleName PcDiag Get-NetworkHealthTcpConnection {
            1..3 | ForEach-Object { [pscustomobject]@{ OwningProcess = $PID; State = 'Established' } }
            [pscustomobject]@{ OwningProcess = 999999; State = 'Established' }
            # Закрытые соединения Windows приписывает процессу Idle (PID 0).
            1..5 | ForEach-Object { [pscustomobject]@{ OwningProcess = 0; State = 'TimeWait' } }
        }
        Mock -ModuleName PcDiag Send-NetworkHealthPing { [pscustomobject]@{ Status = 'Success'; RoundtripMs = 2 } }
        Mock -ModuleName PcDiag Send-NetworkHealthPing -ParameterFilter { $Target -eq '77.88.8.8' } { [pscustomobject]@{ Status = 'TimedOut'; RoundtripMs = 0 } }
        Mock -ModuleName PcDiag Start-Sleep { }
        Mock -ModuleName PcDiag Resolve-NetworkHealthName { [ordered]@{ Server = $Server; Ok = $true; Ms = 40; Error = '' } }
        Mock -ModuleName PcDiag Get-NetworkHealthWifiSignal {
            [ordered]@{ Available = $true; Error = ''; Interfaces = @([ordered]@{ Description = 'Test Wi-Fi Adapter'; Connected = $false; Channel = $null; Rssi = $null }) }
        }
        Mock -ModuleName PcDiag Get-WinEvent { }
        Mock -ModuleName PcDiag Get-WinEvent -ParameterFilter { $FilterHashtable[0].LogName -eq 'Microsoft-Windows-WLAN-AutoConfig/Operational' } {
            New-FakeNetEvent -Provider 'Microsoft-Windows-WLAN-AutoConfig' -Id 8001 -Time '2026-12-07T12:00:00' -Named @{ SSID = 'TestNet'; ProfileName = 'TestNet' }
            New-FakeNetEvent -Provider 'Microsoft-Windows-WLAN-AutoConfig' -Id 8003 -Time '2026-12-07T12:30:00' -Named @{ SSID = 'TestNet'; ReasonCode = '0' }
            New-FakeNetEvent -Provider 'Microsoft-Windows-WLAN-AutoConfig' -Id 8002 -Time '2026-12-07T12:41:00' -Named @{ SSID = 'TestNet'; ReasonCode = '294917'; RSSI = '-72' }
        }
        Mock -ModuleName PcDiag Get-WinEvent -ParameterFilter { $FilterHashtable[0].ProviderName -eq 'Tcpip' } {
            New-FakeNetEvent -Provider 'Tcpip' -Id 4231 -Time '2026-12-09T11:40:00'
            New-FakeNetEvent -Provider 'Tcpip' -Id 4231 -Time '2026-12-09T12:10:00'
        }

        $data = InModuleScope PcDiag { Get-NetworkData }
    }

    It 'в проверку попадают только физические Ethernet и Wi-Fi' {
        @($data.Adapters).Count | Should -Be 2
        ($data.Adapters | ForEach-Object { $_.Medium }) -join ',' | Should -Be 'Ethernet,Wi-Fi'
    }

    It 'адрес, шлюз и DNS привязаны к своему адаптеру' {
        $data.Adapters[0].IPv4[0].Origin | Should -Be 'Dhcp'
        $data.Adapters[0].Gateways -join ',' | Should -Be '192.0.2.1'
        $data.Adapters[0].Connectivity | Should -Be 'Internet'
    }

    It 'DNS отключённого адаптера не проверяется' {
        Should -Invoke -ModuleName PcDiag Resolve-NetworkHealthName -Times 1 -Exactly -Scope Describe
        Should -Invoke -ModuleName PcDiag Resolve-NetworkHealthName -Times 0 -Exactly -Scope Describe -ParameterFilter { $Server -eq '198.51.100.1' }
    }

    It 'до шлюза уходят все 10 пингов' {
        $gateway = @($data.Pings | Where-Object { $_.Role -eq 'Gateway' })[0]
        $gateway.Sent | Should -Be 10
        $gateway.Received | Should -Be 10
        $gateway.AvgMs | Should -Be 2
    }

    It 'если цель молчит с самого начала, пинги прекращаются после трёх' {
        $external = @($data.Pings | Where-Object { $_.Role -eq 'External' })[0]
        $external.Sent | Should -Be 3
        $external.Received | Should -Be 0
        $external.AvgMs | Should -BeNullOrEmpty
    }

    It 'из событий Wi-Fi берутся счётчики и код последней ошибки, а SSID — нет' {
        $data.Wlan.Connected | Should -Be 1
        $data.Wlan.Failed | Should -Be 1
        $data.Wlan.Disconnected | Should -Be 1
        $data.Wlan.LastFailure.ReasonCode | Should -Be '0x48005'
        $data.Wlan.LastFailure.Rssi | Should -Be -72
        ($data | ConvertTo-Json -Depth 8) | Should -Not -Match 'TestNet'
    }

    It 'события Tcpip сгруппированы по коду' {
        @($data.TcpEvents).Count | Should -Be 1
        $data.TcpEvents[0].Id | Should -Be 4231
        $data.TcpEvents[0].Total | Should -Be 2
        $data.TcpEvents[0].Last | Should -Be '2026-12-09T12:10:00'
    }

    It 'владельцы TCP-соединений — по имени процесса, для завершившихся — PID' {
        $data.TcpConnections | Should -Be 9
        $data.TcpOwners[0].Process | Should -Be (Get-Process -Id $PID).ProcessName
        $data.TcpOwners[0].Connections | Should -Be 3
        $data.TcpOwners[1].Process | Should -Be 'PID 999999'
    }

    It 'соединения в TIME_WAIT (PID 0) не попадают во владельцы, а считаются отдельно' {
        @($data.TcpOwners).Count | Should -Be 2
        $data.TcpTimeWait | Should -Be 5
    }
}
