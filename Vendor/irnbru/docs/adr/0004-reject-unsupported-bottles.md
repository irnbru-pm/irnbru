# Reject bottles that cannot be safely relocated

With source builds out of scope, reject bottles that cannot be safely relocated to our installation prefix before activation and preserve the existing installation. Report the incompatibility clearly rather than falling back to Homebrew or activating a partially working installation; this deliberately favors installation integrity over package coverage.
