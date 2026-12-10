//! Android JNI bootstrap for `rustls-platform-verifier` + process-wide `ConnectivityManager`
//! hooks (`onNetworkChanged` & `setSystemProxy`) inside `libphase_core.so`.

#[cfg(target_os = "android")]
mod android {
    use jni::errors::ThrowRuntimeExAndDefault;
    use jni::objects::{JClass, JObject, JObjectArray, JString};
    use jni::sys::jint;
    use jni::EnvUnowned;

    /// `app.xiangyue.phase.nativecore.PhaseCoreNative.nativeInitAndroid(context: Context)`
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_app_xiangyue_phase_nativecore_PhaseCoreNative_nativeInitAndroid<
        'local,
    >(
        mut unowned_env: EnvUnowned<'local>,
        _class: JClass<'local>,
        context: JObject<'local>,
    ) {
        unowned_env
            .with_env(|env| -> jni::errors::Result<()> {
                rustls_platform_verifier::android::init_with_env(env, context)?;
                phase_net::refresh_platform_tls();
                Ok(())
            })
            .resolve::<ThrowRuntimeExAndDefault>();
    }

    /// `app.xiangyue.phase.nativecore.PhaseCoreNative.nativeOnNetworkChanged()`
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_app_xiangyue_phase_nativecore_PhaseCoreNative_nativeOnNetworkChanged<
        'local,
    >(
        _env: EnvUnowned<'local>,
        _class: JClass<'local>,
    ) {
        phase_net::global_pool().on_network_changed();
    }

    /// `app.xiangyue.phase.nativecore.PhaseCoreNative.nativeSetSystemProxy(host, port, exclusions)`
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_app_xiangyue_phase_nativecore_PhaseCoreNative_nativeSetSystemProxy<
        'local,
    >(
        mut unowned_env: EnvUnowned<'local>,
        _class: JClass<'local>,
        host: JString<'local>,
        port: jint,
        exclusions: JObjectArray<'local, JString<'local>>,
    ) {
        unowned_env
            .with_env(|env| -> jni::errors::Result<()> {
                let host_opt = if host.is_null() {
                    None
                } else {
                    host.try_to_string(env)
                        .ok()
                        .filter(|s| !s.trim().is_empty())
                };
                let port_opt = if port > 0 && port <= 65535 {
                    Some(port as u16)
                } else {
                    None
                };
                let mut excl = Vec::new();
                if !exclusions.is_null() {
                    if let Ok(len) = exclusions.len(env) {
                        for i in 0..len {
                            if let Ok(jstr) = exclusions.get_element(env, i) {
                                if !jstr.is_null() {
                                    if let Ok(s) = jstr.try_to_string(env) {
                                        excl.push(s);
                                    }
                                }
                            }
                        }
                    }
                }
                phase_net::set_system_proxy(host_opt, port_opt, excl);
                Ok(())
            })
            .resolve::<ThrowRuntimeExAndDefault>();
    }
}
