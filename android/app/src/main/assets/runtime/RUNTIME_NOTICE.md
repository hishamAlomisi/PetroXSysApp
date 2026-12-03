# Native WhatsApp runtime

The phone embeds Node.js 24 LTS as an Android shared library, using the community
Node.js Mobile build **fogtape/nodejs-mobile v24.22.1-0**. The mobile release is
marked as a prerelease; upstream Node.js 24.22.1 is an LTS security release.
This is a community Android port, not an official Android binary from Node.js.

- Release: https://github.com/fogtape/nodejs-mobile/releases/tag/v24.22.1-0
- Source recipe: https://github.com/fogtape/nodejs-mobile/tree/recipe
- Upstream source: https://github.com/nodejs/node/tree/v24.22.1
- Android ZIP SHA-256: `d6fd9f610fe5d81fede8f0d400c5a62723247725a19831835f15abf4f0604250`
- ABIs: `arm64-v8a`, `armeabi-v7a`, `x86_64`; minimum Android API 24.
- Binaries support 16 KB page sizes; the JNI adapter also links with 16 KB alignment.

Node.js and mobile modifications are offered under MIT terms; Node.js bundles
additional third-party components whose notices are included in its LICENSE.
`bootstrap-runtime.ps1` packages that LICENSE from the exact upstream version as
`assets/runtime/NODE_LICENSE.txt`. The application bundles Baileys 6.7.24 and its
JavaScript dependencies; their generated notices are packaged separately as
`assets/runtime/THIRD_PARTY_LICENSES.txt`.

The library is initialized exactly once in Android's separate `:whatsapp`
process. The process is not an Android isolated UID: it needs access to the
application's private encrypted vault and Android Keystore. It listens only on
authenticated loopback. No external Node installation, PC or hosted backend is
required for the Android app.

Use `tooling/bootstrap-runtime.ps1` to reproduce the native libraries, headers
and asset copy from the fixed verified release. Native downloads and generated
bundle assets are excluded from Git; run bootstrap after generating the backend
Android bundle when building from a clean checkout.
