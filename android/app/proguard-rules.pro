# Keep Android JNI bridge entrypoints and TLS certificate verifier invoked from `libphase_core.so`.
-keep, includedescriptorclasses class app.xiangyue.phase.nativecore.PhaseCoreNative { *; }
-keep, includedescriptorclasses class app.xiangyue.phase.nativecore.AndroidCertificateVerifier { *; }
-keep, includedescriptorclasses class app.xiangyue.phase.nativecore.AndroidCertVerificationResult { *; }
