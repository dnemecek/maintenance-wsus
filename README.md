# maintenance-wsus

Sada PowerShell skriptů pro samostatný provoz serveru WSUS (Windows Server Update Services): schvalování aktualizací, nastavení serveru a údržba. Každý skript je ve vlastní složce s CMD launcherem a vlastním `README.md`.

## Skripty

| Skript | Popis |
|---|---|
| [Approve-NeededWsusUpdate](Approve-NeededWsusUpdate/README.md) | Schválí k instalaci jen neschválené aktualizace, které aspoň jeden počítač hlásí jako potřebné nebo neúspěšné. |
| [Install-WsusServer](Install-WsusServer/README.md) | Nainstaluje a nastaví nový server WSUS na zelené louce (Windows Server 2022, WID); opakované spuštění nic nezmění. |
| [Invoke-WsusMaintenance](Invoke-WsusMaintenance/README.md) | Týdenní údržba: záloha SUSDB, indexy, reindex, zamítnutí nahrazených, které nikdo nepotřebuje, Cleanup Wizard. |

## Požadavky

- Server WSUS s modulem UpdateServices, Windows PowerShell 5.1
- Spouštění jako místní správce nebo SYSTEM (naplánovaná úloha)
- Výstup Ansible-ready: na stdout jen JSON `{changed, reboot_required, msg}`, logy do `logs\` vedle skriptu

## Stažení

```
git clone --recurse-submodules https://github.com/dnemecek/maintenance-wsus.git
```

Bez `--recurse-submodules` zůstanou složky `common/` prázdné a skripty selžou na chybějících sdílených funkcích. Aktualizace:

```
git pull && git submodule update --init
```

Na server se kopíruje konkrétní verze (tag nebo commit), skripty se nespouštějí přímo z GitHubu.

## Závislosti

- `common/` v každé složce skriptu je submodul [dnemecek/ps-common](https://github.com/dnemecek/ps-common) (Add-Log, ConvertTo-Ascii, Format-ErrorRecord, Write-RunLog).

## Licence

MIT, viz [LICENSE](LICENSE).

## Autor

David Němeček
