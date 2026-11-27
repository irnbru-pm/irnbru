# Keep Isotope patches minimal

Isotopes should remain recognizably upstream tools, with small, maintainable
changes for protected credential custody, authorized Secret Use, and controlled
installation changes. General package execution control is outside this increment
under [ADR 0008](0008-focus-on-credential-use-and-installation-integrity.md). Deep forks increase review
cost, compatibility risk, and the work required to ship upstream security fixes.
Among designs that fully meet the requirements, choose the one with the smallest
clear patch and least ongoing divergence from upstream.

Prefer existing upstream hooks, configuration, and platform mechanisms before
adding code. Preserve upstream resolution, installation, and lifecycle behavior
where the security boundary permits it. Do not recreate upstream subsystems,
introduce speculative abstractions, or refactor unrelated code. Moving complexity
into a wrapper or helper does not count as simplification unless it reduces the
total implementation and maintenance burden.

Apply this constraint when choosing the design, not just when editing the code.
If a design requires invasive changes, revisit the design and compare smaller
complete alternatives before committing to a deep fork. Review changes for
upstream divergence as well as correctness. Minimality never excuses weaker
authorization, omitted trust-boundary validation, unsafe failure handling, or
missing focused security tests.
