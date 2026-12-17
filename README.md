# Nubo

Natywny klient SFTP / FTP / FTPS dla macOS (Apple Silicon), napisany w SwiftUI.

## Funkcje

- SFTP (hasło i klucze, `~/.ssh/config`, `known_hosts`), FTP, FTPS (explicit / implicit)
- Dwa panele, lista kolumnowa, pasek ścieżki, Quick Look, filtr i ukryte pliki
- Przeciąganie plików, kolejka transferów z wznawianiem, pauzą i historią
- Edycja w zewnętrznym edytorze z automatycznym wysyłaniem zmian
- Ulubione serwery z hasłami w Pęku kluczy i opcjonalną synchronizacją przez iCloud Drive
- Wspólne pole szukania i szybkiego połączenia (`sftp://użytkownik@serwer`)
- Tryb ciemny, język polski i angielski, ikona w pasku menu

## Budowanie

Wymaga Xcode (Swift 5.10+) i macOS 14 lub nowszego.

```bash
./scripts/build.sh
open build/Nubo.app
```
