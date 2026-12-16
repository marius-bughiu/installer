# Forever CLR for Windows IIS

This x64 archive contains the native ASP.NET Core module for IIS. Use it with the matching Forever CLR Windows SDK or ASP.NET Core runtime on Windows Server x64. IIS and the ASP.NET Core IIS configuration schema must be installed. The Microsoft .NET 8 Hosting Bundle installs the schema and the default module.

1. Check the archive SHA-256 against the release checksums. Extract it into a directory writable only by administrators, such as a versioned directory under `%ProgramFiles%\Forever CLR\IIS`.
2. Leave `aspnetcorev2.dll` in that directory. Place `aspnetcorev2_outofprocess.dll` in an `8.0.1160` subdirectory next to it. Keep the included schema available alongside the shim. On a server already configured for ASP.NET Core, leave the existing IIS schema registered.
3. From an elevated shell, call `%SystemRoot%\System32\inetsrv\appcmd.exe install module /name:ForeverAspNetCoreModuleV2 /image:<full path to aspnetcorev2.dll> /add:false`. Quote the image argument if the path contains spaces. This registers the Forever shim independently of the Hosting Bundle.
4. In the web.config of the app you intend to run on Forever, set the ASP.NET Core handler's `modules` attribute to `ForeverAspNetCoreModuleV2`. Set `hostingModel="outofprocess"` and use the full path of the Forever installation's `dotnet.exe` as `processPath` for a framework-dependent app. Run the app in a dedicated x64 application pool.
5. Recycle that app pool and verify a local request. To roll back, restore the previous application web.config, recycle the pool, and unregister the Forever module when no sites reference it.
