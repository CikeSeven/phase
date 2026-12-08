pub mod doc_api;
pub mod net_api;
pub mod tools_api;

#[flutter_rust_bridge::frb(sync)]
pub fn core_version() -> String {
    format!(
        "phase-core/{}+{}+{}",
        phase_doc::version(),
        phase_net::version(),
        phase_tools::version()
    )
}
