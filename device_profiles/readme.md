# Device profiles

Exact machine/build records used while deriving Terminus target profiles.
They are evidence for bring-up, not runtime-loaded configuration; the active
table lives in [target_profile.m](../sources/krw/target_profile.m).

Kernel addresses, ANE geometry and build metadata are never transferred
between profile rows.


`iPhone18,1 / 24B156` was derived from its exact kernelcache (shared with
iPhone18,2) and tested on iPhone 17 Pro hardware for mapped kernel I/O,
acknowledged bulk I/O, and the SpringBoard RemoteCall demonstration. See
[`IPHONE18_1_24B156.md`](../docs/IPHONE18_1_24B156.md) for the offset evidence
and boot-scoped cleanup limit.
