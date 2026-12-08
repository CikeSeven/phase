//! Android JNI bootstrap for `rustls-platform-verifier` + process-wide `ConnectivityManager`
//! hooks (`onNetworkChanged` & `setSystemProxy`) inside `libphase_core.so`.

#[cfg(target_os = "android")]
mod android {
    use jni::objects::{JClass, JObject, JObjectArray, JString};
    use jni::sys::jint;
    use jni::JNIEnv;

    /// `app.xiangyue.phase.nativecore.PhaseCoreNative.nativeInitAndroid(context: Context)`
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_app_xiangyue_phase_nativecore_PhaseCoreNative_nativeInitAndroid(
        mut env: JNIEnv,
        _class: JClass,
        context: JObject,
    ) {
        if let Err(err) = rustls_platform_verifier::android::init_hosted(&mut env, context) {
            let _ = err;
            return;
        }
        phase_net::refresh_platform_tls();
    }

    /// `app.xiangyue.phase.nativecore.PhaseCoreNative.nativeOnNetworkChanged()`
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_app_xiangyue_phase_nativecore_PhaseCoreNative_nativeOnNetworkChanged(
        _env: JNIEnv,
        _class: JClass,
    ) {
        phase_net::global_pool().on_network_changed();
    }

    /// `app.xiangyue.phase.nativecore.PhaseCoreNative.nativeSetSystemProxy(host, port, exclusions)`
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_app_xiangyue_phase_nativecore_PhaseCoreNative_nativeSetSystemProxy(
        mut env: JNIEnv,
        _class: JClass,
        host: JString,
        port: jint,
        exclusions: JObjectArray,
    ) {
        let host_opt = if host.is_null() {
            None
        } else {
            env.get_string(&host)
                .ok()
                .map(|s| s.to_string_lossy().into_owned())
                .filter(|s| !s.trim().is_empty())
        };
        let port_opt = if port > 0 && port <= 65535 {
            Some(port as u16)
        } else {
            None
        };
        let mut excl = Vec::new();
        if !exclusions.is_null() {
            if let Ok(len) = env.get_array_length(&exclusions) {
                for i in 0..len {
                    if let Ok(obj) = env.get_object_array_element(&exclusions, i) {
                        if !obj.is_null() {
                            let jstr = JString::from(obj);
                            if let Ok(s) = env.get_string(&jstr) {
                                excl.push(s.to_string_lossy().into_owned());
                            }
                        }
                    }
                }
            }
        }
        phase_net::set_system_proxy(host_opt, port_opt, excl);
    }
}
