# Package-supplied configuration and variable data

IrnBru publishes bottle configuration defaults under `/opt/bru/etc`. On upgrade,
it replaces untouched defaults and writes incoming defaults beside edited files
as `*.default`.

Variable-data examples stay inside the protected keg under `var.example`. Users
can inspect them through `/opt/bru/opt/<package>/var.example`. Runtime variable-data
paths point to `/var`. Installation does not create runtime directories there.

[Package configuration](../Packages/package-compatibility.md) · [Versioned keg publication](0055-versioned-homebrew-kegs.md)
