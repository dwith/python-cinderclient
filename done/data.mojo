struct CinderHttpConfig:
    user: String
    password: String
    project_id: String
    auth_url: String
    insecure: Bool
    timeout_seconds: Int?
    tenant_id: String?
    proxy_tenant_id: String?
    proxy_token: String?
    region_name: String?
    endpoint_type: String
    service_type: String
    service_name: String?
    volume_service_name: String?
    bypass_url: String?
    retries: Int
    http_log_debug: Bool
    cacert_path: String?
    auth_system: String  # usually "keystone"
    # optional trace hook for future osprofiler-like support
    # trace_provider: TraceHeadersProvider?

struct CinderHttpState:
    management_url: String?
    auth_token: String?
    version: String  # "v1" or "v2.0"
    backoff_seconds: Int
