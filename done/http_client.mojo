import utils.mojo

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


struct CinderHttpClient:
    config: CinderHttpConfig
    state: CinderHttpState

    fn init(config: CinderHttpConfig):
        self.config = config
        self.state = CinderHttpState(
            management_url = config.bypass_url,
            auth_token = None,
            version = "v1",
            backoff_seconds = 1,
        )

   fn get(self, url: String, kwargs: HttpRequestOptions = .init()) -> (Response, Json?):
       return self._cs_request(url, "GET", kwargs)

   fn post(self, url: String, kwargs: HttpRequestOptions = .init()) -> (Response, Json?):
       return self._cs_request(url, "POST", kwargs)
   # put / delete similar

   # AI please create the follow functions per your instructions and add to
   # CinderHttpClient
   •  authenticate()
   ◦  Parses auth_url, determines whether you’re talking to v1 or v2 Keystone (/v2.0 vs /v1.* in path).
   ◦  For v2, uses _v2_auth(); for v1, uses _v1_auth() and falls back to v2 on AuthorizationFailure.
   ◦  Handles bypass_url semantics (state.management_url = bypass_url if set).
   •  _v1_auth(url)
   ◦  Classic legacy auth via X-Auth-User, X-Auth-Key headers.
   ◦  Reads x-server-management-url + x-auth-token from response headers.
   •  _v2_auth(url) / _authenticate(url, body) / _extract_service_catalog(...)
   ◦  POSTs to url + "/tokens" with username/password + project.
   ◦  Parses service catalog from body to find the Cinder endpoint (region_name, endpoint_type, service_type, service_name).
   ◦  On success, sets state.management_url and state.auth_token.


struct TraceHeadersProvider:
    fn get_trace_id_headers() -> Dictionary[String, String]:
        return [:]  # default: no headers

struct HttpClientConfig:
    trace_provider: TraceHeadersProvider? = None
    # ... other fields ...


# AI please create in the correct places
1. http_log_req(...)
◦  Build a curl-style string.
◦  Run mask_password(...) on body before logging.
◦  Only log if config.http_log_debug is true.
2. http_log_resp(resp)
◦  Log status, headers, text when debug is enabled.
3. request(url, method, **kwargs)
◦  Set User-Agent and Accept headers.
◦  add trace headers.
◦  Encode JSON body -> string.
◦  Call Mojo’s HTTP library (requests.request equivalent).
◦  Parse JSON response text if present; swallow parse errors to None.
◦  If status_code >= 400, raise cinderclient.exceptions.from_response (you’ll port exceptions as a separate step).
◦  Return (resp, body).
4. _cs_request(url, method, **kwargs)
◦  Implements retry + reauth loop:
▪  Ensure state.management_url and state.auth_token exist; if not, call authenticate().
▪  Add X-Auth-Token and optionally X-Auth-Project-Id.
▪  Call request(management_url + url, method, ...).
▪  On Unauthorized, clear token and reauth once.
▪  On 5xx or connection/timeouts, retry up to config.retries with exponential backoff (using sleep()).
◦  This is where you preserve the semantics of retries and error mapping.
