# EnableLoopback.exe

The Windows package ships `windows/EnableLoopback.exe` beside the app
(`windows/CMakeLists.txt`). The "UWP loopback" entry in the network settings
(`lib/views/config/network.dart`) starts it elevated, so the user can let
Store (UWP) apps reach the local proxy. The app does nothing else with it.

## What is known about the file

| | |
| --- | --- |
| SHA-256 | `0ccf6f4b2f6e89ddb50b3075fd6b604ef7c0d6b13ce377781d898dcd8f9c91d7` |
| Size | 97,536 bytes |
| Version resource | EnableLoopback 1.4.3.0, Progress Software Corporation |
| Origin | Carried over from upstream FlClash. The publisher and name match the EnableLoopback utility Progress ships with Telerik Fiddler; that match is inferred from the version resource, not confirmed with Progress. |
| Signature | A PE certificate directory is present. Authenticode trust and timestamp have not been checked on Windows. |

`test/tool/enable_loopback_test.dart` pins the hash, so the file cannot be
swapped without this page and the test changing in the same commit.

## Open points

- The redistribution terms of this utility have not been confirmed against
  Progress's current license. Until they are, it is listed in
  `windows/legal/NOTICE.txt` as third-party, not as part of vps2vpn.
- Windows has a built-in way to do the same thing
  (`CheckNetIsolation.exe LoopbackExempt -a -n=<package family name>`).
  Replacing the bundled utility with that would remove the third-party
  binary, at the cost of an app picker of our own. Not done yet.

Before changing the binary: verify its Authenticode signature on Windows
(`Get-AuthenticodeSignature`), record the result here, and update the hash in
the test.
