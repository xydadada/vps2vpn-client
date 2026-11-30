pub fn start_system_proxy(
    port: u32,
    bypass_domain: Vec<String>,
    pac_script: Option<String>,
) -> bool {
    crate::proxy::start(port, &bypass_domain, pac_script.as_deref())
}

pub fn stop_system_proxy() -> bool {
    crate::proxy::stop()
}

pub fn read_system_proxy_ownership() -> Option<crate::proxy::wininet_state::OwnershipSnapshot> {
    crate::proxy::ownership()
}

pub fn refresh_system_proxy(expected_generation: u64) -> bool {
    crate::proxy::refresh(expected_generation)
}
