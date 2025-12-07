# exceptions.mojo
# ---------------------------------------------------------------------------
# Mojo skeleton corresponding to cinderclient.exceptions.
# ---------------------------------------------------------------------------

from utils import _  # for translated messages if/when you implement i18n
from cinder_http_client import HttpResponse  # adjust import path as needed
from emberjson import JSON, try_parse

# Simple alias for flexible JSON-like data. Refine later if needed.
alias JsonObject = Dictionary[String, Any]


# ----------------------
# High-level error types
# ----------------------

struct UnsupportedVersion:
    message: String

struct InvalidAPIVersion:
    message: String

struct CommandError:
    message: String

struct AuthorizationFailure:
    message: String

struct NoUniqueMatch:
    message: String

struct AuthSystemNotFound:
    auth_system: String

    fn message(self) -> String:
        return "AuthSystemNotFound: '" + self.auth_system + "'"

struct NoTokenLookupException:
    message: String

struct EndpointNotFound:
    message: String

struct ConnectionError:
    message: String

struct AmbiguousEndpoints:
    endpoints: JsonObject?

    fn message(self) -> String:
        return "AmbiguousEndpoints: " + String(self.endpoints)


# ------------------------------
# HTTP-oriented client exception
# ------------------------------

struct ClientException:
    """
    Base error for HTTP-related failures (4xx/5xx).
    Mirrors fields on Python ClientException.
    """
    http_status: Int
    code: Int
    message: String
    details: String?
    request_id: String?

    fn description(self) -> String:
        var s = self.message + " (HTTP " + String(self.code) + ")"
        if self.request_id != None:
            s += " (Request-ID: " + self.request_id! + ")"
        return s


# Specific subclasses (by convention)
struct BadRequest:
    base: ClientException

struct Unauthorized:
    base: ClientException

struct Forbidden:
    base: ClientException

struct NotFound:
    base: ClientException

struct OverLimit:
    base: ClientException

struct HTTPNotImplemented:
    base: ClientException


# ----------------------
# Mapping helpers / API
# ----------------------

fn make_client_exception(
    status_code: Int,
    message: String,
    details: String? = None,
    request_id: String? = None
) -> ClientException:
    """
    Build a ClientException with the given HTTP status + message.
    """
    return ClientException(
        http_status = status_code,
        code = status_code,
        message = message,
        details = details,
        request_id = request_id
    )


fn map_status_to_exception(base: ClientException) -> ClientException:
    """
    Rough equivalent of the Python _code_map lookup.

    At this skeleton stage we just return the base ClientException; later
    you can add logic to wrap it into one of the more specific structs
    (BadRequest, Unauthorized, etc.) if you want to pattern-match on type.
    """
    # Example of how you *could* specialize, if you want:
    #
    # if base.http_status == 400:
    #     return ClientException(http_status=base.http_status, ...)
    # elif base.http_status == 401:
    #     ...
    #
    return base


fn parse_error_body(body_text: String?) -> (String, String):
    """
    Parse a JSON error body into (message, details).

    Behavior is modeled after python-cinderclient::from_response:
      - If the body is a JSON object, take the *first* top-level value as
        the "error" object and read its "message" and "details" fields.
      - If parsing fails or the structure is unexpected, fall back to using
        the raw body as `details` and "n/a" as `message`.
    """
    var message = "n/a"
    var details = "n/a"

    if body_text == None or body_text! == "":
        return (message, details)

    # Use EmberJson's try_parse so malformed responses don't crash us.
    let parsed = try_parse(body_text!)
    if !parsed:
        details = body_text!
        return (message, details)

    var json = parsed.value()
    if !json.is_object():
        details = body_text!
        return (message, details)

    var obj = json.object()

    # Emulate python 'body[list(body)[0]]' by taking the first key.
    var first_key: String? = None
    for key in obj.keys():
        first_key = key
        break

    if first_key == None:
        details = body_text!
        return (message, details)

    var error_val = obj[first_key!]

    if error_val.is_object():
        var err_obj = error_val.object()

        if "message" in err_obj:
            message = err_obj["message"].string()

        if "details" in err_obj:
            details = err_obj["details"].string()
        else:
            # If no structured details, fall back to entire body.
            details = body_text!
    else:
        # If the top-level value isn't an object, at least capture it as text.
        message = String(error_val)
        details = body_text!

    return (message, details)


fn from_response(
    response: HttpResponse,
    body_text: String?
) -> ClientException:
    """
    Build a ClientException (or subclass) from an HTTP response and body.

    Mirrors cinderclient.exceptions.from_response(response, body).
    """
    # x-compute-request-id is used by the original cinderclient; keep same key.
    var request_id: String? = None
    if response.headers.contains("x-compute-request-id"):
        request_id = response.headers["x-compute-request-id"]

    var message: String
    var details: String

    if body_text != None and body_text! != "":
        let (msg, det) = parse_error_body(body_text)
        message = msg
        details = det
    else:
        # In Python they use response.reason here
        message = "HTTP " + String(response.status_code)
        details = "n/a"

    let base = make_client_exception(
        status_code = response.status_code,
        message = message,
        details = details,
        request_id = request_id
    )
    return map_status_to_exception(base)
