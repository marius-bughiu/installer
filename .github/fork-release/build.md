# Windows x64 SDK installer

The servicing branch’s **Build fork artifacts** workflow assembles and tests the source-pinned Windows SDK ZIP and installer. Its [candidate build guide](windows-candidate.md) describes the component inputs, native version checks and installation tests.

## Upstream baseline build

Run `pwsh -File .github/fork-release/build.ps1` from a fresh Windows x64 checkout. Set `RELEASE_STAGE` to an existing, empty, absolute directory outside the checkout. Use a runner with PowerShell 7, Windows PowerShell, Git, Visual Studio 2022 C++ build tools, Windows SDK and CMake. The [upstream prerequisites](../../README.md#build-net-installer) specify the supported C++ toolset and CMake version. The build acquires the WiX tools and bootstrap SDK selected by the repository. Network access to the pinned feeds and component blobs is required.

The script runs the repository's `build.cmd -pack` flow and stages the shipping x64 SDK ZIP and its matching native installer EXE. It runs the extracted ZIP's host and checks the SDK and the .NET and ASP.NET Core shared frameworks. The EXE is an unsigned fork build unless signing is added separately. The repository's nonshipping MSIs, symbols and Visual Studio transport packages have separate purposes.

The baseline `eng/Versions.props` selects SDK 8.0.134 and runtime 8.0.34. This repository packages prebuilt components. Its [layout targets](../../src/redist/targets/GenerateLayout.targets) resolve the toolset, runtime and ASP.NET Core payloads and native installer inputs from the configured sources. The build log and Actions job summary record the SDK version and installed frameworks read from the finished ZIP, alongside component revisions declared in `eng/Version.Details.xml`. For a release that includes a fork's fixes, publish the reviewed component artifacts under distinct versions, update the exact package and blob pins and their source locations, and verify those resolved versions in the assembled SDK. A tag on this repository alone continues to package its existing dependency pins.
