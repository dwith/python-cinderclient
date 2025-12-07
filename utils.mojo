# utils.mojo
# ---------------------------------------------------------------------------
# Minimal replacements for bits of oslo_utils.strutils, encodeutils,
# and gettextutils used by the HTTP client and (later) CLI.
# ---------------------------------------------------------------------------

# TODO: Replace these with whatever map/list types you standardize on.
alias StringList = List[String]


# -------------------------
# gettextutils: translation
# -------------------------

# v1: no-op translation. For now this simply returns the English string.
# Later you can replace this with a TranslatorFactory-like implementation.
fn _(msg: String) -> String:
    return msg


# ----------------------------------------
# strutils: boolean parsing & password log
# ----------------------------------------

let TRUE_STRINGS: StringList = ["1", "t", "true", "on", "y", "yes"]
let FALSE_STRINGS: StringList = ["0", "f", "false", "off", "n", "no"]


fn bool_from_string(
    subject: String,
    strict: Bool = False,
    default: Bool = False
) -> Bool:
    """
    Interpret a string as a boolean, modeled after oslo_utils.strutils.bool_from_string.

    - True if lowered in TRUE_STRINGS
    - False if lowered in FALSE_STRINGS
    - If strict == False and unknown, return `default`
    - If strict == True and unknown, TODO: raise an error
    """
    let lowered = subject.strip().lower()

    # true cases
    for v in TRUE_STRINGS:
        if lowered == v:
            return True

    # false cases
    for v in FALSE_STRINGS:
        if lowered == v:
            return False

    if strict:
        # In Python this raises ValueError with a detailed message.
        # In Mojo you probably want to use your own error type.
        # TODO: replace with your error mechanism.
        # raise BoolParseError("Unrecognized value: " + subject)
        return default
    else:
        return default


# Keys we should sanitize in logs.
let SANITIZE_KEYS: StringList = [
    "adminPass",
    "admin_pass",
    "password",
    "admin_password",
]


fn mask_password(message: String, secret: String = "***") -> String:
    """
    Weak skeleton of oslo_utils.strutils.mask_password.

    For now:
      - quick check: if none of the known keys appear, return message
      - TODO: implement full regex-based masking like the Python version:
        - "key = 'value'"
        - "<key>value</key>"
        - JSON: "key": "value"
        - etc.
    """
    var out = message
    var needs_mask = False

    for key in SANITIZE_KEYS:
        if out.contains(key):
            needs_mask = True
            break

    if !needs_mask:
        return out

    # Very naive placeholder:
    # This merely replaces any occurrence of the literal substring "password"
    # followed by any non-whitespace token. You will want to port the full
    # regex set from cinderclient/openstack/common/strutils.py.
    # Example Python pattern to emulate:
    #   r'("password"\s*:\s*")[^"]*(")'
    #
    # TODO: integrate a real regex implementation and port patterns.
    # out = regex_sub(PASSWORD_PATTERN, r"\1" + secret + r"\2", out)

    return out


# ------------------------
# encodeutils: safe encode
# ------------------------

fn safe_decode(text: String) -> String:
    """
    Python's encodeutils.safe_decode handles bytes and different encodings.
    For Mojo, start with a no-op since you already have Unicode strings.

    TODO:
      - If you introduce explicit byte arrays from I/O, add overloads that
        take a byte buffer and decode as UTF-8 with "replace" behavior.
    """
    return text


fn safe_encode(text: String) -> String:
    """
    Python's encodeutils.safe_encode returns bytes; for now, return String.

    TODO:
      - Once you have a concrete "bytes" type, add real encoding support.
    """
    return text
