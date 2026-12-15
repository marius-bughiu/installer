# Forever CLR servicing instructions

These instructions cover Forever CLR work on the SDK installers and archives in this fork. Target `release/8.0.1xx` for .NET 8 servicing changes.

- Use the owning component issue to record applicability to .NET 8, the backport commit and test results. Document the reason when an advisory is inapplicable. Check the versions and provenance of the component packages and blobs used to produce the installer and ZIP.
- Map stable .NET `10.0.P` to Forever CLR `8.0.(1000 + 10 × P + R)`, with P from 1 to 99 and R from 0 to 9. R is 0 for an initial release, so `10.0.16` first maps to `8.0.1160`. Use higher revisions for reviewed corrections. The central version policy defines SDK feature-band and package identities. [Version policy](https://github.com/marius-bughiu/dotnet#release-versions)
- Keep `Forever CLR` in human-readable text and `Forever.` in nuget.org IDs. Preserve assembly names, versions and public-key identities when re-identifying packages. Preserve upstream copyright, license and credits.
- Run a build or preview while reviewing fixes. Use the central release procedure only after all applicable advisories are resolved, the assembled artifacts contain the fixes, and the maintainer authorizes publication. [Release procedure](https://github.com/marius-bughiu/dotnet/blob/release/8.0.1xx/.github/fork-release/README.md)
