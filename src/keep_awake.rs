pub(crate) fn should_hold(option: &str, stop_service: &str, outgoing_only: bool) -> bool {
    // Match option2bool's default-on option and default-off stop-service semantics.
    option != "N" && stop_service != "Y" && !outgoing_only
}

#[cfg(test)]
mod tests {
    use super::should_hold;

    #[test]
    fn default_protects_host_without_any_sessions() {
        assert!(should_hold("", "", false));
    }

    #[test]
    fn option_can_be_disabled_and_reenabled() {
        assert!(!should_hold("N", "", false));
        assert!(should_hold("Y", "", false));
    }

    #[test]
    fn receiving_must_be_enabled() {
        assert!(!should_hold("", "Y", false));
        assert!(!should_hold("", "", true));
        assert!(should_hold("", "N", false));
    }
}
