# Use a dedicated prefix and system PATH configuration

Install into `/opt/bru` and expose executables through `/opt/bru/bin`, avoiding writes to `/usr/local/bin` during normal package operations. The privileged installer configures `/etc/paths.d/bru` rather than editing user shell configuration; `bru` does not become setuid root.

Coexist with Homebrew and preserve existing commands rather than automatically taking them over. PATH precedence and an explicit mechanism for choosing between conflicting commands remain to be resolved.
