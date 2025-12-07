# cinder_http_client.mojo
# ---------------------------------------------------------------------------
# Skeleton port of cinderclient.client.HTTPClient to Mojo-style structs.
# Focuses on:
#   - configuration & state structs
#   - http_log_req / http_log_resp
#   - request / _cs_request with retries
#   - minimal authentication helpers (_v1_auth / _v2_auth / _authenticate)
# ---------------------------------------------------------------------------

from utils import _, bool_from_string, mask_password  # adjust import syntax as needed
from exceptions import from_response, ClientException, ConnectionError
from emberjson import JSON, try_parse
from lightbug_http.client import Client as LBClient
from lightbug_http.http import HTTPRequest as LBHTTPRequest, HTTPResponse as LBHTTPResponse, URI
from lightbug_http.header import Headers as LBHeaders, HeaderKey, Header as LBHeader
from lightbug_http.io.bytes import Bytes as LBBytes, bytes as to_bytes
from lightbug_http.strings import to_string


# -----------------
# Support structures
# -----------------

# Header map used internally for logging; not tied to lightbug_http types.
alias HeaderMap = Dictionary[String, String]

struct HttpResponse:
    status_code: Int
    headers: HeaderMap
    text: String


struct HttpResult:
    """
    Result wrapper for HTTP calls.

    - response: present on any HTTP-level response (even 4xx/5xx)
    - body_text: raw response body text, if any
    - error: ClientException derived from status_code/body, if status >= 400
    """
    response: HttpResponse?
    body_text: String?
    error: ClientException?

    fn init():
        self.response = None
        self.body_text = None
        self.error = None


struct HttpRequestOptions:
    """
    Abstracts options passed to HTTP requests:
      - headers: extra headers beyond what CinderHttpClient sets
      - body_json: already-serialized JSON or some structured type you encode
      - timeout_seconds: overrides default client timeout if set
    """
    headers: HeaderMap
    body_json: String?  # raw JSON text or None
    timeout_seconds: Int?

    fn init():
        self.headers = HeaderMap()
        self.body_json = None
        self.timeout_seconds = None


struct CinderHttpConfig:
    """
    Static configuration derived from CLI/env. Mirrors HTTPClient.__init__ args.
    """
    user: String
    password: String
    project_id: String  # Python: projectid
    auth_url: String
    insecure: Bool
    timeout_seconds: Int?
    tenant_id: String?
    proxy_tenant_id: String?
    proxy_token: String?
    region_name: String?
    endpoint_type: String  # e.g. "publicURL"
    service_type: String   # e.g. "volume" / "volumev2"
    service_name: String?
    volume_service_name: String?
    bypass_url: String?
    retries: Int
    http_log_debug: Bool
    cacert_path: String?
    auth_system: String    # usually "keystone"

    fn init(
        user: String,
        password: String,
        project_id: String,
        auth_url: String,
        insecure: Bool = False,
        timeout_seconds: Int? = None,
        tenant_id: String? = None,
        proxy_tenant_id: String? = None,
        proxy_token: String? = None,
        region_name: String? = None,
        endpoint_type: String = "publicURL",
        service_type: String = "volume",
        service_name: String? = None,
        volume_service_name: String? = None,
        bypass_url: String? = None,
        retries: Int = 0,
        http_log_debug: Bool = False,
        cacert_path: String? = None,
        auth_system: String = "keystone",
    ):
        self.user = user
        self.password = password
        self.project_id = project_id
        self.auth_url = auth_url
        self.insecure = insecure
        self.timeout_seconds = timeout_seconds
        self.tenant_id = tenant_id
        self.proxy_tenant_id = proxy_tenant_id
        self.proxy_token = proxy_token
        self.region_name = region_name
        self.endpoint_type = endpoint_type
        self.service_type = service_type
        self.service_name = service_name
        self.volume_service_name = volume_service_name
        self.bypass_url = bypass_url
        self.retries = retries
        self.http_log_debug = http_log_debug
        self.cacert_path = cacert_path
        self.auth_system = auth_system


struct CinderHttpState:
    """
    Mutable state that changes over the life of the client.
    """
    management_url: String?   # base Cinder endpoint URL
    auth_token: String?       # current token
    version: String           # "v1" or "v2.0" as discovered from auth_url

    fn init(bypass_url: String?):
        self.management_url = bypass_url
        self.auth_token = None
        self.version = "v1"


# --------------------
# Main HTTP client API
# --------------------

struct CinderHttpClient:
    """
    Mojo-port of cinderclient.client.HTTPClient.

    Use:
        let cfg = CinderHttpConfig(...)
        var client = CinderHttpClient(config: cfg)
        let (resp, body) = client.get("/volumes")
    """
    config: CinderHttpConfig
    state: CinderHttpState

    fn init(config: CinderHttpConfig):
        self.config = config
        self.state = CinderHttpState(bypass_url=config.bypass_url)

    # -------------
    # Logging helpers
    # -------------

    fn http_log_req(
        self,
        url: String,
        method: String,
        headers: HeaderMap,
        data: String?
    ):
        """
        Log an HTTP request as a curl command, with passwords masked.
        """
        if !self.config.http_log_debug:
            return

        var parts = List[String]()
        parts.append("curl -i")

        if method == "GET" or method == "POST" or method == "PUT" or method == "DELETE":
            parts.append(" -X " + method)

        parts.append(" " + url)

        # Headers
        for (name, value) in headers.items():
            parts.append(" -H \"" + name + ": " + value + "\"")

        # Body
        if data != None:
            var safe_data = data!
            if safe_data.contains("password"):
                safe_data = mask_password(safe_data)
            parts.append(" -d '" + safe_data + "'")

        let msg = parts.join("")
        # TODO: integrate with your logging mechanism
        # log_debug("REQ: " + msg)

    fn http_log_resp(self, resp: HttpResponse):
        """
        Log an HTTP response.
        """
        if !self.config.http_log_debug:
            return

        # TODO: integrate with logger of your choice
        # log_debug("RESP: [\(resp.status_code)] \(resp.headers) BODY: \(resp.text)")

    # -----------------
    # Core HTTP plumbing
    # -----------------

    fn request(
        self,
        url: String,
        method: String,
        opts: HttpRequestOptions
    ) -> HttpResult:
        """
        Low-level HTTP request.

        - Adds User-Agent and Accept headers.
        - Serializes opts.body_json if needed.
        - Sends the request through your HTTP library.
        - Logs request/response via http_log_req/http_log_resp.
        - Returns HttpResult with response/body and optional error.
        """
        var result = HttpResult()

        var headers = opts.headers
        if headers == None:
            headers = HeaderMap()

        headers["User-Agent"] = "python-cinderclient"  # keep name for now
        headers["Accept"] = "application/json"

        var data: String? = None
        if opts.body_json != None:
            headers["Content-Type"] = "application/json"
            data = opts.body_json

        self.http_log_req(url, method, headers, data)

        # ---- Actual HTTP call via lightbug_http -----------------------------
        var lb_client = LBClient()

        # Build URI from full URL string.
        # Use the same URI.parse API shown in lightbug_http README examples.
        let uri = URI.parse(url)

        # Map our header dictionary into lightbug_http Headers.
        var lb_headers = LBHeaders()
        for (name, value) in headers.items():
            # For standard HTTP headers, string keys are fine.
            lb_headers[name] = value

        # Convert optional JSON body to Bytes for the request.
        var body_bytes = LBBytes()
        if data != None:
            body_bytes = to_bytes(data!)

        # Construct the lightbug HTTPRequest, letting it manage standard
        # headers (Host, Connection, etc.).
        var lb_request = LBHTTPRequest(
            uri,
            headers=lb_headers,
            body=body_bytes,
            method=method,
        )

        let lb_response = lb_client.do(lb_request^)

        var header_map = HeaderMap()
        # Copy response headers into our internal map. We assume LBHeaders
        # exposes .keys() and index access by String key, with values as Bytes.
        for key in lb_response.headers.keys():
            header_map[key] = to_string(lb_response.headers[key])

        var resp = HttpResponse(
            status_code = lb_response.status_code,
            headers = header_map,
            text = to_string(lb_response.body_raw)
        )
        # -----------------------------------------------------------------------

        self.http_log_resp(resp)

        var body_text: String? = None
        if resp.text != "":
            body_text = resp.text

        result.response = resp
        result.body_text = body_text

        if resp.status_code >= 400:
            result.error = from_response(resp, body_text)

        return result


    fn _cs_request(
        self,
        url: String,
        method: String,
        opts: HttpRequestOptions
    ) -> HttpResult:
        """
        High-level Cinder request with auth, retries and backoff.

        - Ensures we have auth_token + management_url.
        - Adds X-Auth-Token (+ X-Auth-Project-Id).
        - Retries on certain errors (5xx and connection-like).
        - Returns HttpResult; on fatal error, .error will be set.
        """
        var attempts = 0
        var auth_attempts = 0
        var backoff = 1

        while True:
            attempts += 1

            if self.state.management_url == None or self.state.auth_token == None:
                self.authenticate()

            # Merge headers
            var headers = opts.headers
            if headers == None:
                headers = HeaderMap()
            if self.state.auth_token != None:
                headers["X-Auth-Token"] = self.state.auth_token!
            if self.config.project_id != "":
                headers["X-Auth-Project-Id"] = self.config.project_id

            var loop_opts = opts
            loop_opts.headers = headers

            let base = self.state.management_url!
            let full_url = base + url

            let result = self.request(full_url, method, loop_opts)

            if result.error == None:
                # Success path (status < 400)
                return result

            let err = result.error!

            # Unauthorized: mimic Python reauth logic.
            if err.http_status == 401:
                if auth_attempts > 0:
                    return result  # give up, propagate error
                auth_attempts += 1
                attempts -= 1  # don't count this against retries
                self.state.management_url = None
                self.state.auth_token = None
                continue

            # Decide whether to retry or fail. We roughly follow the Python
            # behavior: retry on 5xx and connection-like errors, otherwise stop.
            if attempts > self.config.retries or err.http_status < 500:
                return result

            # In Python they also retry on requests.ConnectionError / Timeout.
            # You can surface those as a special http_status (e.g. 0) in
            # ClientException if your http_request implementation distinguishes
            # them. For now, treat anything >= 500 as retriable here.
            sleep(backoff)
            backoff *= 2

    # -------------
    # HTTP verb helpers
    # -------------

    fn get(self, url: String, opts: HttpRequestOptions = HttpRequestOptions()) -> HttpResult:
        return self._cs_request(url, "GET", opts)

    fn post(self, url: String, opts: HttpRequestOptions = HttpRequestOptions()) -> HttpResult:
        return self._cs_request(url, "POST", opts)

    fn put(self, url: String, opts: HttpRequestOptions = HttpRequestOptions()) -> HttpResult:
        return self._cs_request(url, "PUT", opts)

    fn delete(self, url: String, opts: HttpRequestOptions = HttpRequestOptions()) -> HttpResult:
        return self._cs_request(url, "DELETE", opts)

    # -------------
    # Auth helpers
    # -------------

    fn set_management_url(self, url: String):
        self.state.management_url = url

    fn authenticate(self):
        """
        High-level authenticate() method modeled after HTTPClient.authenticate().
        - Parses auth_url and detects version.
        - Calls _v1_auth or _v2_auth as appropriate.
        - Applies bypass_url if configured.
        """
        let auth_url = self.config.auth_url
        if auth_url == "":
            # TODO: raise error: no auth_url
            return

        # Very simple version detection: look at path part.
        # In Python, they parse urlsplit and walk path components.
        # Here we'll just check substrings; refine as needed.
        if auth_url.contains("/v2.0"):
            self.state.version = "v2.0"
        else:
            self.state.version = "v1.0"  # legacy path

        if self.state.version == "v2.0":
            self._v2_auth(auth_url)
        else:
            # Try v1 auth first, then fall back to v2 on AuthorizationFailure.
            self._v1_auth(auth_url)
            # TODO: mimic Python's exception-based fallback to v2.0

        if self.config.bypass_url != None:
            self.set_management_url(self.config.bypass_url!)
        elif self.state.management_url == None:
            # In Python this is Unauthorized('Cinder Client')
            # TODO: raise error: no management URL discovered
            return

    fn _v1_auth(self, url: String):
        """
        Legacy Keystone v1 style auth:

        - Send GET with X-Auth-User / X-Auth-Key headers.
        - Expect x-server-management-url + x-auth-token in headers.
        """
        var headers = HeaderMap()
        headers["X-Auth-User"] = self.config.user
        headers["X-Auth-Key"] = self.config.password
        if self.config.project_id != "":
            headers["X-Auth-Project-Id"] = self.config.project_id

        var opts = HttpRequestOptions()
        opts.headers = headers

        let result = self.request(url, "GET", opts)
        if result.response == None:
            # Network or other fatal error; bubble up via .error
            # TODO: surface/handle result.error if desired
            return

        let resp = result.response!

        if resp.status_code == 200 or resp.status_code == 204:
            # Extract headers
            # NOTE: header names are case-insensitive; normalize as needed.
            let mgmt_header = "x-server-management-url"
            if resp.headers.contains(mgmt_header) and resp.headers.contains("x-auth-token"):
                let raw = resp.headers[mgmt_header]
                self.state.management_url = raw.rstrip("/")  # TODO: implement rstrip
                self.state.auth_token = resp.headers["x-auth-token"]
                # save auth_url if needed
            else:
                # TODO: treat as AuthorizationFailure
                pass
        elif resp.status_code == 305:
            # Redirect – caller should repeat auth with Location header.
            # TODO: implement redirect behavior if you care about v1
            pass
        else:
            # TODO: inspect result.error for a richer error object
            pass

    fn _v2_auth(self, url: String):
        """
        Keystone v2.0 password auth:

        POST <auth_url>/tokens
        {
          "auth": {
            "passwordCredentials": {
              "username": user,
              "password": password
            },
            "tenantName" or "tenantId": ...
          }
        }
        """
        # Build minimal JSON body; you will want a real JSON encoder here.
        var json_body = "{ \"auth\": { \"passwordCredentials\": { " +
                        "\"username\": \"" + self.config.user + "\", " +
                        "\"password\": \"" + self.config.password + "\" }"

        if self.config.project_id != "":
            json_body += ", \"tenantName\": \"" + self.config.project_id + "\""
        elif self.config.tenant_id != None:
            json_body += ", \"tenantId\": \"" + self.config.tenant_id! + "\""
        json_body += " } }"

        var opts = HttpRequestOptions()
        opts.body_json = json_body

        self._authenticate(url, opts)

    fn _authenticate(self, url: String, opts: HttpRequestOptions):
        """
        Helper for v2 auth: POST to url + "/tokens", then extract catalog.
        """
        let token_url = url + "/tokens"
        let result = self.request(token_url, "POST", opts)
        if result.response == None:
            # Network or other fatal error; bubble up via .error
            # TODO: surface/handle result.error if desired
            return

        let resp = result.response!
        let body_text = result.body_text

        # TODO: parse body_text as JSON into a map/object and pass to _extract_service_catalog.
        self._extract_service_catalog(url, resp, body_text)

    fn _extract_service_catalog(
        self,
        url: String,
        resp: HttpResponse,
        body_text: String?
    ):
        """
        Parse Keystone v2 auth response and update:
          - self.state.auth_token
          - self.state.management_url

        This is a manual equivalent of keystoneclient.AccessInfo +
        service_catalog.url_for(...), implemented using EmberJson.
        """
        if resp.status_code != 200 or body_text == None or body_text! == "":
            # Nothing we can do; leave state unchanged.
            return

        let parsed = try_parse(body_text!)
        if !parsed:
            # Malformed JSON; leave state unchanged.
            return

        var root = parsed.value()
        if !root.is_object():
            return

        var root_obj = root.object()
        if !("access" in root_obj):
            return

        var access_json = root_obj["access"]
        if !access_json.is_object():
            return

        var access_obj = access_json.object()

        # Extract token id if present.
        if "token" in access_obj and access_obj["token"].is_object():
            var token_obj = access_obj["token"].object()
            if "id" in token_obj:
                self.state.auth_token = token_obj["id"].string()

        # Extract serviceCatalog and locate the Cinder endpoint.
        if !("serviceCatalog" in access_obj):
            return

        var catalog_json = access_obj["serviceCatalog"]
        if !catalog_json.is_array():
            return

        var services = catalog_json.array()

        var desired_type = self.config.service_type
        var desired_name: String? = self.config.service_name
        if desired_name == None and self.config.volume_service_name != None:
            desired_name = self.config.volume_service_name!

        var chosen_url: String? = None

        for svc in services:
            if !svc.is_object():
                continue
            var svc_obj = svc.object()
            if !("type" in svc_obj):
                continue
            let stype = svc_obj["type"].string()
            if stype != desired_type:
                continue

            if desired_name != None:
                if !("name" in svc_obj):
                    continue
                let sname = svc_obj["name"].string()
                if sname != desired_name!:
                    continue

            # Now pick an endpoint matching region_name and endpoint_type.
            if !("endpoints" in svc_obj) or !svc_obj["endpoints"].is_array():
                continue

            var endpoints = svc_obj["endpoints"].array()
            let endpoint_key = self.config.endpoint_type  # e.g. "publicURL"

            for ep in endpoints:
                if !ep.is_object():
                    continue
                var ep_obj = ep.object()

                # Region filtering, if requested.
                if self.config.region_name != None:
                    if !("region" in ep_obj):
                        continue
                    let region = ep_obj["region"].string()
                    if region != self.config.region_name!:
                        continue

                if !(endpoint_key in ep_obj):
                    continue

                chosen_url = ep_obj[endpoint_key].string()
                break

            if chosen_url != None:
                break

        if chosen_url != None:
            # In Python they rstrip('/'); here we keep the URL as-is.
            self.state.management_url = chosen_url!
        # If we didn't find a URL, leave management_url unchanged; callers
        # should treat that as an auth failure when they next try to use it.
