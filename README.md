# maintenance-wsus

Sada PowerShell skriptů pro samostatný provoz serveru WSUS (Windows Server Update Services): schvalování aktualizací, nastavení serveru a údržba. Každý skript je ve vlastní složce s CMD launcherem a dokumentací v `doc/`.

## Skripty

| Skript | Popis |
|---|---|
| [Approve-NeededWsusUpdate](Approve-NeededWsusUpdate/doc/README.md) | Schválí k instalaci jen neschválené aktualizace, které aspoň jeden počítač hlásí jako potřebné nebo neúspěšné. |
| [Export-WsusServerConfiguration](Export-WsusServerConfiguration/doc/README.md) | Vyexportuje ze stávajícího serveru produkty, klasifikace, skupiny a režim zařazování počítačů (vstup pro Install-WsusServer). |
| [Install-WsusServer](Install-WsusServer/doc/README.md) | Nainstaluje a nastaví nový server WSUS (Windows Server 2022, WID) podle exportované konfigurace; opakované spuštění nic nezmění. |

## Požadavky

- Server WSUS s modulem UpdateServices, Windows PowerShell 5.1
- Spouštění jako místní správce nebo SYSTEM (naplánovaná úloha)
- Výstup Ansible-ready: na stdout jen JSON `{changed, reboot_required, msg}`, logy do `logs\` vedle skriptu

## Stažení

```
git clone https://github.com/dnemecek/maintenance-wsus.git
```

Na server se kopíruje konkrétní verze (tag nebo commit), skripty se nespouštějí přímo z GitHubu.

## Licence

MIT, viz [LICENSE](LICENSE).

## Autor

David Němeček
