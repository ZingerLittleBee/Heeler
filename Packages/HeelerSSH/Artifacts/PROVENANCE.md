# Native artifact provenance

- libssh2: e9289599844fac422b8bfa36634737019cf71741, tag master-e928959, commit e9289599844fac422b8bfa36634737019cf71741
- OpenSSL: 3.5.10, tag openssl-3.5.10, commit 938b2b47eb2a7c2d12fd0f23aa14b560249883ca
- Xcode: Xcode 27.2;Build version 27B52
- Compiler: Apple clang version 21.0.0 (clang-2100.4.1.1)
- iPhoneOS SDK: 27.2
- iPhone Simulator SDK: 27.2
- macOS SDK: 27.2
- Deployment target: iOS 18.0
- macOS deployment target: macOS 15.0
- Configuration: Release, static libraries, arm64 device, arm64 Simulator, and arm64 macOS
- OpenSSL features: no shared library, module, legacy provider, deprecated API, DSA, RC2, RC4, DES, CAST, Blowfish, IDEA, SEED, Camellia, ARIA, SM2, SM3, SM4, Whirlpool, or RIPEMD-160
- OpenSSL privacy manifest: upstream os-dep/Apple/PrivacyInfo.xcprivacy
- libssh2 crypto backend: OpenSSL; MD5, RIPEMD, RSA-SHA1, SHA-1 KEX/MACs,
  Blowfish, RC4, CAST, 3DES, and CBC are off (upstream defaults and
  LIBSSH2_NO_AES_CBC); ML-KEM hybrid key exchanges available; system libz
  linked for delayed post-auth zlib@openssh.com compression (Host-to-App only)
- Build command: make ssh-artifacts
