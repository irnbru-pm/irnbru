# Stage service updates until explicitly applied

Ordinary `bru upgrade` stages updates affecting managed services and reports pending service updates; it does not activate those updates or restart the services. Applying a service update is an explicit operation that authorizes interruption, allowing preparation, stopping, switching versions, restarting, and checking health to be handled deliberately.

Retain the previous package version for recovery, but do not promise automatic rollback after a service has modified its data. For the first release, hold back updates that would change a managed service or its runtime dependencies, even when this delays updates to other tools. Private service generations are a future investigation, not an initial compatibility guarantee; migration and health-check policies remain open.
