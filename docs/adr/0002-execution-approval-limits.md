# Execution approval does not promise runtime containment

Once an execution is approved, av5 does not promise to control everything that
code subsequently does. Approval permits the execution; it does not establish
that the code is safe or provide a general-purpose execution sandbox.

This limit does not relax the installation invariant: an approved execution
receives no general write authority over protected global tools. Separate
Authorization Gates retain their own authority boundaries. Machine-wide
execution admission is intended later work, deferred beyond the first Node/npm
increment. Its mechanism and admission criteria remain undecided; the first
increment does not prevent execution of unmanaged tools.
