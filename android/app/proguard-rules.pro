# Keep Android JNI helper classes invoked from Rust `rustls-platform-verifier`.
-keep, includedescriptorclasses class org.rustls.platformverifier.** { *; }

# Keep Android JNI bridge entrypoints called into/from `libphase_core.so`.
-keep, includedescriptorclasses class app.xiangyue.phase.nativecore.PhaseCoreNative { *; }
