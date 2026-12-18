<#
.SYNOPSIS
    Vyexportuje ze stavajiciho serveru WSUS produkty, klasifikace, skupiny a rezim zarazovani pocitacu.

.DESCRIPTION
    Cil: vstup pro Install-WsusServer, aby novy server mel stejny vyber jako stavajici.
    Zapise do slozky OutputPath:
    - products.txt, classifications.txt: ID (Guid) vybranych produktu a klasifikaci, jedno na radek;
    - groups.txt: nazvy skupin pocitacu bez vestavenych (Vsechny pocitace, Nezarazene pocitace podle ID), UTF-8;
    - targeting.txt: Client nebo Server.
    Na serveru nic nemeni. Vystup je Ansible-ready: logy jen do souboru (ASCII), na stdout jen jeden radek
    JSON {changed, reboot_required, msg}.

.PARAMETER OutputPath
    Cilova slozka. Vychozi: config vedle skriptu.

.EXAMPLE
    .\Export-WsusServerConfiguration.cmd

.NOTES
    Nazev: Export-WsusServerConfiguration.ps1
    Autor: David Nemecek
    Vytvoreno: 2026-12-18
    Verze: 1.0
    Mantinely: bezi lokalne na serveru WSUS jako spravce; jen cte; vnorene skupiny exportuje jako ploche (jen nazvy).
    Kontrola: logs\main.log; stdout = JSON s poctem polozek; navratovy kod 0 = bez chyby, 1 = chyba.
    Historie zmen:
      1.0  2026-12-18  Vytvoreni.
#>
[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path $PSScriptRoot 'config')
)

$ErrorActionPreference = 'Stop'
$script:LogFolder = Join-Path $PSScriptRoot 'logs'
$script:MainLog = Join-Path $script:LogFolder 'main.log'
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture

function ConvertTo-Ascii {
    <#
    .SYNOPSIS
        Prevede text na ASCII: odstrani diakritiku, ostatni ne-ASCII znaky nahradi otaznikem.
    .NOTES
        Kontrola: 'Vsechny pocitace' s diakritikou -> 'Vsechny pocitace'.
    #>
    param([string]$Text)
    return ($Text.Normalize([System.Text.NormalizationForm]::FormD) -replace '\p{Mn}', '' -replace '[^\x20-\x7E]', '?')
}

function Add-Log {
    <#
    .SYNOPSIS
        Zapise radek do hlavniho logu. Na stdout nepise nic.
    .NOTES
        Mantinely: format [YYYY-MM-DD HH:mm:ss] [LEVEL] Message; ASCII; stdout vyhrazen pro JSON.
    #>
    param([string]$Message, [string]$Level = 'INFO')
    $line = ConvertTo-Ascii ('[{0}] [{1}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', $script:Invariant), $Level, $Message)
    Add-Content -LiteralPath $script:MainLog -Value $line -Encoding ASCII
}

$ExitCode = 0
. {
    try {
        New-Item -ItemType Directory -Path $script:LogFolder, $OutputPath -Force | Out-Null
        Import-Module UpdateServices
        $Wsus = Get-WsusServer
        $Subscription = $Wsus.GetSubscription()
        $Products = @($Subscription.GetUpdateCategories() | ForEach-Object { $_.Id.ToString() })
        $Classifications = @($Subscription.GetUpdateClassifications() | ForEach-Object { $_.Id.ToString() })
        $BuiltIn = @([Microsoft.UpdateServices.Administration.ComputerTargetGroupId]::AllComputers,
            [Microsoft.UpdateServices.Administration.ComputerTargetGroupId]::UnassignedComputers)
        $Groups = @($Wsus.GetComputerTargetGroups() | Where-Object { $BuiltIn -notcontains $_.Id } | ForEach-Object { $_.Name })
        $Targeting = $Wsus.GetConfiguration().TargetingMode.ToString()
        Set-Content -LiteralPath (Join-Path $OutputPath 'products.txt') -Value $Products -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $OutputPath 'classifications.txt') -Value $Classifications -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $OutputPath 'groups.txt') -Value $Groups -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $OutputPath 'targeting.txt') -Value $Targeting -Encoding ASCII
        $Msg = 'Exported to {0}: products {1}, classifications {2}, groups {3}, targeting {4}' -f $OutputPath, $Products.Count, $Classifications.Count, $Groups.Count, $Targeting
        Add-Log $Msg
    }
    catch {
        $ExitCode = 1
        $Msg = 'Run failed: {0}: {1}' -f $_.Exception.GetType().FullName, $_.Exception.Message
        try { Add-Log $Msg 'FATAL' } catch { $Msg = '{0}; logging failed: {1}' -f $Msg, $_.Exception.Message }
    }
} *> $null
[ordered]@{ changed = $false; reboot_required = $false; msg = (ConvertTo-Ascii $Msg) } | ConvertTo-Json -Compress
exit $ExitCode
