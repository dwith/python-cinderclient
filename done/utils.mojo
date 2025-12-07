let SANITIZE_KEYS = ["adminPass", "admin_pass", "password", "admin_password"]

fn mask_password(message: String, secret: String = "***") -> String:
    # 1. Fast path: if no key substring occurs, return early.
    var out = message
    var needs_mask = false
    for key in SANITIZE_KEYS:
        if out.contains(key):
            needs_mask = true
            break
    if !needs_mask:
        return out

    # AI please create these:
    2. Apply a small set of regexes to replace values with `secret`.
    (You can port the exact patterns from openstack/common/strutils.py.)
    out = regex_replace_all(PATTERN_1, out, r"\g<1>" + secret + r"\g<2>")
    out = regex_replace_all(PATTERN_2, out, r"\g<1>" + secret + r"\g<2>")


    return out
