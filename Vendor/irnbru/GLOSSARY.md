# irnbru

irnbru manages installed packages through controlled operations, with optional approval controls.

## Language

**Invoking user**:
The macOS user requesting an operation, distinct from the identity used to modify installed packages. Package modifications require this user to be a macOS administrator.

**Immutable package contents**:
Installed package files that the invoking user cannot edit through ordinary filesystem access. They can change through controlled package operations; immutability does not imply protection against separately exercised root privileges.

**Controlled modification**:
A defined package-management operation, such as an install or update, rather than arbitrary write access to installed package contents.

**User service**:
A managed background program running as the invoking user.

**Machine service**:
A background program managed at system scope rather than user scope, potentially starting before login. Machine services are outside this tool's management scope and must be configured by the user.

**Service data**:
User-owned configuration, databases, and logs belonging to a service, outside the package installation prefix. Each user's state is independent and survives package uninstall.

**Staged service update**:
A prepared update awaiting explicit authorization to replace the version used by a managed service.
