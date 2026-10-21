# Authorization does not promise runtime containment

Status: the authorization and containment limits remain applicable. ADR 0009
defers npm installation protections to v6; references below to those protections
do not add them to the av5 launch.
See [the current launch scope](0009-av5-launch-scope.md).

av5 authorizes supported operations, including Secret Use and installation
changes. An Authorization Decision permits its complete requested operation; it
does not establish that the participating code is safe or provide a general
runtime sandbox. After Secret Application, the Target controls the Secret it
receives. Credential custody and authorization retain the boundaries defined by
the shared [domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md).

Protected installations and separate Authorization Gates retain their own
boundaries. Authority to use a credential does not grant installation write
authority, and installation permission does not grant credential authority.
Installation scripts have the narrower write-confinement boundary specified in
[ADR 0004](0004-sandbox-installation-scripts.md).

General npm/npx execution approval and machine-wide execution admission are
outside this increment under
[ADR 0008](0008-focus-on-credential-use-and-installation-integrity.md).
Running a cached package, a project-local package, or an ordinary project script
does not itself require execution Approval. A supported gated operation it
requests still requires its own Authorization Decision. This product does not
promise to prevent execution of unmanaged tools.
