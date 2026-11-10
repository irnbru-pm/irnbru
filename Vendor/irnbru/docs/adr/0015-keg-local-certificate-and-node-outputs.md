# Keep certificate bundles and Node's npm assets in their kegs

The first real Node installation failed when ca-certificates tried to create
`etc/ca-certificates` under the shared prefix. Its native bundle writer also
used chmod, which the strict sandbox denies.

Adapt ca-certificates and the reviewed OpenSSL 3 and 4 hooks to generate their
`cert.pem` inside their own inactive keg. The package manager publishes the
specific `etc/FORMULA/cert.pem` links only after hooks succeed. OpenSSL's link
continues to reference the active ca-certificates bundle. Create the public CA
bundle with mode 0644 instead of requiring a later mode change.

Node's npm installation and manual-page hooks target its keg rather than the
shared prefix. Use a keg-local symlink to the already extracted npm payload,
avoiding a recursive copy that would require permission changes. Normal package
activation publishes its command, library, and manual-page links.

These are formula-specific path adaptations. Hook write permissions, network
restrictions, and failure-before-activation behavior do not change. Unknown
formula layouts and unadapted hooks still fail closed.
