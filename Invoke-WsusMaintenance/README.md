# Invoke-WsusMaintenance

Pravidelná údržba serveru WSUS s databází WID. Pořadí podle [WSUS maintenance guide](https://learn.microsoft.com/troubleshoot/mem/configmgr/update-management/wsus-maintenance-guide):

1. Záloha SUSDB do `<BackupDir>\SUSDB.bak` (při každém běhu se přepíše). Bez úspěšné zálohy se nic dalšího nespustí.
2. Vlastní indexy z `sql\SUSDBIndexes.sql`, jen když zatím neexistují.
3. Reindex z `sql\SUSDBMaint.sql` ([Reindex the WSUS database](https://learn.microsoft.com/troubleshoot/mem/configmgr/update-management/reindex-the-wsus-database)).
4. Zamítnutí nahrazených aktualizací (poslední revize), které žádný počítač nemá ve stavu NotInstalled, Downloaded, Failed ani InstalledPendingReboot.
5. Server Cleanup Wizard (`Invoke-WsusServerCleanup` se všemi volbami).
6. Znovu reindex (guide ho doporučuje po zamítnutí a úklidu).

Když výběr nahrazených selže (např. vyprší čas API WSUS), krok 4 se přeskočí s varováním, kroky 5 a 6 proběhnou a běh skončí kódem 1.

Když běží synchronizace, skript nic nezmění a skončí chybou (maintenance guide: během údržby nesynchronizovat).

## Spuštění

```powershell
.\Invoke-WsusMaintenance.cmd -BackupDir D:\SUSDB-Backup
```

- `-BackupDir` (povinný): složka pro zálohu. Vytvoří se a účet služby WID dostane právo zápisu.
- Požadavky: server WSUS s WID, modul UpdateServices, místní správce nebo SYSTEM. Na stdout jde jen JSON `{changed, reboot_required, msg}`.

## Naplánovaná úloha

`Invoke-WsusMaintenance.xml`: jednou týdně v neděli 05:00, účet SYSTEM, druhá instance se nespustí, dokud první běží (IgnoreNew), limit 12 hodin. Cesta počítá s repem v `C:\Scripts\maintenance-wsus` a zálohou v `D:\SUSDB-Backup`; jinde je upravte. Import (PowerShell jako správce, ve složce skriptu):

```powershell
Register-ScheduledTask -TaskName 'Invoke-WsusMaintenance' -Xml (Get-Content -LiteralPath '.\Invoke-WsusMaintenance.xml' -Raw)
```

## Logy

- `logs\main.log`: souhrn běhu (anglicky, ASCII)
- `logs\detail_<čas>_<PID>.log`: hlášení SQL z reindexu a každá zamítnutá aktualizace

## Známá omezení

- Zamítnutý nástupce: když je nástupce nahrazené aktualizace už zamítnutý, nový počítač nedostane ani jednu z nich, dokud nevyjde další nenahrazená aktualizace.
- Stav Unknown (počítač se nehlásí) se za potřebu nepočítá; takový počítač po návratu dostane nástupce, pokud ho schválí Approve-NeededWsusUpdate.
- První běh na velkém katalogu může trvat hodiny (maintenance guide).
- Soubory v `sql\` jsou doslovné kopie skriptů ze stránek Microsoftu uvedených výše, licence MIT (Microsoft Corporation), viz `sql\LICENSE-MICROSOFT.txt`.
- Záloha se přepisuje (`WITH INIT`): když selže v půlce, předchozí `SUSDB.bak` může být poškozená.
- Když existuje jen jeden ze dvou vlastních indexů, běh skončí chybou; chybějící index je třeba vytvořit ručně.
- Když v čase úlohy ještě běží synchronizace, úloha skončí kódem 1 a další pokus je za týden.
- Limit úlohy je 12 hodin; při překročení ji plánovač ukončí a JSON nevznikne.
- `changed` je `true` při každém úspěšném běhu (záloha a úklid).
- Když vyprší Cleanup Wizard (u WSUS častý jev), běh skončí chybou bez druhého reindexu; počty zamítnutí zůstanou v `logs\main.log`.

## Legenda

| Zkratka | Význam |
|---|---|
| WID | Windows Internal Database |
| SUSDB | databáze WSUS |
| JSON | textový formát výsledku pro Ansible |

*Autor: David Němeček | Prosinec 2026*
