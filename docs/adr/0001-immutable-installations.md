# Installations require explicit escalation to change

av5 installations must be immutable except for explicit escalation, so ordinary
execution cannot silently change the managed tools. This constrains installation
and update mechanisms: changes require explicit escalation rather than ordinary
write access.

The escalation's scope, duration, authorization, and availability to
package-provided code remain undecided. This invariant does not expand the
existing threat model to claim protection against root or kernel compromise.
