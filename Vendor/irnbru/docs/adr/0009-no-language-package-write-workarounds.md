# Let language-package writes to the protected prefix fail

Initially, do not redirect language-package installation paths or manage those packages through `bru`. Tools attempting to write into the protected installation prefix fail under normal filesystem permissions; preserving immutable package contents takes precedence over making those workflows work automatically.
