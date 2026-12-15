# Windows x64 SDK and installer candidate

The candidate workflow consumes the runtime, ASP.NET Core and Windows SDK artifacts pinned in `windows-candidate.json`. It verifies their Actions run, archive ID and SHA-256 before building. The SDK receipt also identifies the NuGet source and package input. The original component package IDs are used only in the temporary local restore feed.

The stock installer project creates the SDK ZIP and WiX Burn EXE. The candidate substitutes source-built .NET and ASP.NET Core 8.0.116, the SDK 8.0.134-forever.116 toolset and the matching x64 host and packs into that project. Windows Desktop, .NET Standard, workload manifests and templates use the existing independent dependency pins. The candidate leaves the SDK tool assemblies in their original managed form for byte-for-byte NuGet provenance verification. The separate IIS hosting module belongs to the ASP.NET Core hosting distribution.

The job extracts the ZIP, deploys the EXE to the disposable Windows runner, checks the installed SDK, hostfxr, runtime, ASP.NET Core and NuGet assembly hashes, and restores a .NET 8 web project with external package sources disabled. It builds and serves an ordinary local Kestrel request from each layout. The job uploads the two artifacts and its results to Actions for seven days.

The servicing-branch `fork-build.yml` dispatch calls the same native build and product checks, then prepares a `release-input-<attempt>` artifact suitable for the existing preview workflow. The separate receipt artifact retains input digests and test results. An expired Actions input requires rebuilding and pinning its replacement before a new build.
