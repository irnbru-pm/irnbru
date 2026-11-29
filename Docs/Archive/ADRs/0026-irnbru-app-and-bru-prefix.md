# IrnBru.app and /opt/bru

Supersedes the destination in ADR 0025. The user selected `IrnBru.app`, installed
in `/Applications`, and `/opt/bru` for managed packages. The menu-bar shield
remains the Automic Vault icon.

Keep existing bundle signing identifiers, Keychain groups, user service identity,
and policy storage. Rename the nested helper bundle and update every caller.
Use a distinct `com.automicvault.av5.bru-installer` Mach service so older signed
installers cannot satisfy requests using another prefix. Target validation accepts
only the new prefix; do not migrate receipts or trust old package files.

The build/install script stages and verifies a signed app, stops the old user
service, and installs into Applications. It stops the matching root service
before replacing its backing bundle. macOS installer registration remains an
explicit in-app action. It never deletes or migrates any package prefix.
