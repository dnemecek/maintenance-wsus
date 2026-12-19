<!-- Verze: 1.0 | 2026-12-17 -->
# Approve-NeededWsusUpdate

Schvaluje na serveru WSUS k instalaci jen neschválené aktualizace, které aspoň jeden počítač hlásí jako potřebné nebo neúspěšné. Pravidlo automatického schvalování je vypnuté, katalog obsahuje metadata celých skupin produktů.

## Spuštění

- Náhled bez změn: `.\Approve-NeededWsusUpdate.cmd -ListOnly`
- Ostrý běh: `.\Approve-NeededWsusUpdate.cmd` (naplánovaná úloha každou hodinu, účet SYSTEM)
- Požadavky: server WSUS, modul UpdateServices, místní správce nebo SYSTEM. Na stdout jde jen JSON `{changed, reboot_required, msg}`.
- Nepodporované: zděděné `-WhatIf` (`$WhatIfPreference`) z volající relace. Náhled je jen `-ListOnly`, launcher běží v čisté relaci `-NoProfile`.

## Naplánovaná úloha

`Approve-NeededWsusUpdate.xml` je úloha Plánovače úloh: každou hodinu, účet SYSTEM, druhá instance úlohy se nespustí, dokud první běží (IgnoreNew), limit 4 hodiny. Cesta v `<Command>` a `<WorkingDirectory>` počítá s repem v `C:\Scripts\maintenance-wsus`; jinde ji upravte. Import (PowerShell jako správce, ve složce skriptu):

```powershell
Register-ScheduledTask -TaskName 'Approve-NeededWsusUpdate' -Xml (Get-Content -LiteralPath '.\Approve-NeededWsusUpdate.xml' -Raw)
```

Nebo Plánovač úloh → Importovat úlohu → vybrat soubor.

## Logy

- `logs\main.log`: souhrn každého běhu (anglicky, ASCII)
- `logs\detail_<čas>_<PID>.log`: každá aktualizace
- Zprávy jsou anglicky. Text výjimky z OS nebo WSUS se zapíše tak, jak ho systém vrátí, převedený na ASCII.

## Legenda

| Zkratka | Význam |
|---|---|
| WSUS | Windows Server Update Services |
| EULA | licenční ujednání aktualizace |
| PID | číslo procesu PowerShellu, který běh provádí |
| JSON | textový formát výsledku pro Ansible |
| ASCII | znaky bez diakritiky |
| OS | operační systém |

## Zdroje

- Approve-WsusUpdate, příklad 1: https://learn.microsoft.com/en-us/powershell/module/updateservices/approve-wsusupdate
- Get-WsusUpdate, parametr -Status: https://learn.microsoft.com/en-us/powershell/module/updateservices/get-wsusupdate
- ComputerTargetGroupId.AllComputers: https://learn.microsoft.com/en-us/previous-versions/windows/desktop/bb313273(v=vs.85)
- Přijetí EULA před schválením: https://learn.microsoft.com/en-us/previous-versions/windows/desktop/ms744635(v=vs.85)
