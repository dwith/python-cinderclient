struct TraceHeadersProvider:
    fn get_trace_id_headers() -> Dictionary[String, String]:
        return [:]  # default: no headers

struct HttpClientConfig:
    trace_provider: TraceHeadersProvider? = None
    # ... other fields ...
