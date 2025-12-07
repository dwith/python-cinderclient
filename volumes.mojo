from emberjson import JSON, try_parse
from emberjson.object import Object as JSONObject
from cinder_http_client import CinderHttpClient, HttpResult, HttpRequestOptions


# Match python-cinderclient base.SORT_* constants.
let SORT_DIR_VALUES = ["asc", "desc"]
let SORT_KEY_VALUES = [
    "id",
    "status",
    "size",
    "availability_zone",
    "name",
    "bootable",
    "created_at",
]
let SORT_KEY_MAPPINGS = Dictionary[String, String]("name" => "display_name")


struct Volume:
    id: String
    name: String
    description: String
    status: String
    size_gb: Int
    availability_zone: String
    volume_type: String
    bootable: Bool
    created_at: String
    metadata: Dictionary[String, String]
    attachments: List[JSON]
    tenant_id: String  # os-vol-tenant-attr:tenant_id
    host: String       # os-vol-host-attr:host


fn format_sort_key(sort_key: String) -> String:
    """Map client-facing sort_key to API sort key where needed.

    Mirrors the behavior of _format_sort_key_param without raising; if the
    key is not recognized, it is returned unchanged.
    """
    for v in SORT_KEY_VALUES:
        if sort_key == v:
            if sort_key in SORT_KEY_MAPPINGS:
                return SORT_KEY_MAPPINGS[sort_key]
            return sort_key
    return sort_key


fn format_sort_dir(sort_dir: String) -> String:
    """Normalize sort_dir to a valid value; default to 'asc' if invalid."""
    for v in SORT_DIR_VALUES:
        if sort_dir == v:
            return sort_dir
    return "asc"


fn volume_to_json(vol: Volume) -> JSON:
    """Convert a Volume struct into an EmberJson JSON object."""
    var meta_obj = JSONObject()
    for (k, v) in vol.metadata.items():
        meta_obj[k] = v

    # Attachments are already List[JSON], so they can embed directly.
    var obj: JSON = {
        "id": vol.id,
        "name": vol.name,
        "description": vol.description,
        "status": vol.status,
        "size": vol.size_gb,
        "availability_zone": vol.availability_zone,
        "volume_type": vol.volume_type,
        "bootable": vol.bootable,
        "created_at": vol.created_at,
        "metadata": meta_obj,
        "attachments": vol.attachments,
        "os-vol-tenant-attr:tenant_id": vol.tenant_id,
        "os-vol-host-attr:host": vol.host,
    }
    return obj


fn volume_from_json(j: JSON) -> Volume:
    """Construct a Volume struct from a single Cinder volume JSON object."""
    if !j.is_object():
        # Return an empty/placeholder Volume if the shape is wrong.
        return Volume(
            id="",
            name="",
            description="",
            status="",
            size_gb=0,
            availability_zone="",
            volume_type="",
            bootable=False,
            created_at="",
            metadata=Dictionary[String, String](),
            attachments=List[JSON](),
            tenant_id="",
            host="",
        )

    var o = j.object()

    var id = ""
    if "id" in o:
        id = o["id"].string()

    var name = ""
    if "name" in o:
        name = o["name"].string()
    elif "display_name" in o:
        name = o["display_name"].string()

    var description = ""
    if "description" in o:
        description = o["description"].string()
    elif "display_description" in o:
        description = o["display_description"].string()

    var status = ""
    if "status" in o:
        status = o["status"].string()

    var size_gb: Int = 0
    if "size" in o:
        size_gb = o["size"].int()

    var az = ""
    if "availability_zone" in o:
        az = o["availability_zone"].string()

    var vtype = ""
    if "volume_type" in o:
        vtype = o["volume_type"].string()

    var bootable = False
    if "bootable" in o:
        bootable = (o["bootable"].string() == "true" or o["bootable"].string() == "True")

    var created_at = ""
    if "created_at" in o:
        created_at = o["created_at"].string()

    var meta = Dictionary[String, String]()
    if "metadata" in o and o["metadata"].is_object():
        var meta_obj = o["metadata"].object()
        for k in meta_obj.keys():
            meta[k] = meta_obj[k].string()

    var atts = List[JSON]()
    if "attachments" in o and o["attachments"].is_array():
        var arr = o["attachments"].array()
        for a in arr:
            atts.append(a)

    var tenant_id = ""
    if "os-vol-tenant-attr:tenant_id" in o:
        tenant_id = o["os-vol-tenant-attr:tenant_id"].string()

    var host = ""
    if "os-vol-host-attr:host" in o:
        host = o["os-vol-host-attr:host"].string()

    return Volume(
        id=id,
        name=name,
        description=description,
        status=status,
        size_gb=size_gb,
        availability_zone=az,
        volume_type=vtype,
        bootable=bootable,
        created_at=created_at,
        metadata=meta,
        attachments=atts,
        tenant_id=tenant_id,
        host=host,
    )


fn build_volume_list_query(
    search_opts: Dictionary[String, String]?,
    marker: String?,
    limit: Int?,
    sort_key: String?,
    sort_dir: String?,
    sort: String?,
) -> String:
    """
    Build a query string matching python-cinderclient Manager._build_list_url
    semantics for volumes.
    """
    var query_params = Dictionary[String, String]()

    if search_opts != None:
        for (k, v) in search_opts!.items():
            if v != "":
                query_params[k] = v

    if marker != None and marker! != "":
        query_params["marker"] = marker!

    if limit != None and limit! > 0:
        query_params["limit"] = String(limit!)

    if sort != None and sort! != "":
        # For now we trust caller has built a valid combined sort string.
        query_params["sort"] = sort!
    else:
        if sort_key != None and sort_key! != "":
            query_params["sort_key"] = format_sort_key(sort_key!)
        if sort_dir != None and sort_dir! != "":
            query_params["sort_dir"] = format_sort_dir(sort_dir!)

    if query_params.is_empty():
        return ""

    # Sort keys for stable output, similar to python's sorted(dict.items()).
    var keys = List[String]()
    for k in query_params.keys():
        keys.append(k)
    keys.sort()

    var parts = List[String]()
    for k in keys:
        let v = query_params[k]
        # Basic URL encoding for spaces; if you need full RFC3986 encoding,
        # extend this to percent-encode all reserved characters.
        var encoded = v.replace(" ", "%20")
        parts.append(k + "=" + encoded)

    return "?" + parts.join("&")


fn list_volumes(
    client: CinderHttpClient,
    detailed: Bool = True,
    search_opts: Dictionary[String, String]? = None,
    marker: String? = None,
    limit: Int? = None,
    sort_key: String? = None,
    sort_dir: String? = None,
    sort: String? = None,
) -> (List[Volume], HttpResult):
    """
    Mojo implementation of `VolumeManager.list` using CinderHttpClient.

    Parameters mirror python-cinderclient:
      - detailed
      - search_opts
      - marker
      - limit
      - sort_key
      - sort_dir
      - sort

    Returns (volumes, http_result). Callers should check http_result.error.
    """
    let base_path = detailed ? "/volumes/detail" : "/volumes"
    let query = build_volume_list_query(search_opts, marker, limit, sort_key, sort_dir, sort)
    let result = client.get(base_path + query)

    # If the HTTP layer reports an error or there is no body, return early.
    if result.error != None or result.body_text == None or result.body_text! == "":
        return (List[Volume](), result)

    let body = result.body_text!
    let parsed = try_parse(body)
    if !parsed:
        # Malformed JSON; return empty list but propagate HTTP result.
        return (List[Volume](), result)

    var root = parsed.value()
    if !root.is_object():
        return (List[Volume](), result)

    var root_obj = root.object()
    if !("volumes" in root_obj) or !root_obj["volumes"].is_array():
        return (List[Volume](), result)

    var vols_json = root_obj["volumes"].array()
    var vols = List[Volume]()

    for v in vols_json:
        if !v.is_object():
            continue
        vols.append(volume_from_json(v))

    return (vols, result)


fn get_volume(client: CinderHttpClient, volume_id: String) -> (Volume?, HttpResult):
    """Fetch a single volume by ID, similar to VolumeManager.get."""
    let path = "/volumes/" + volume_id
    let result = client.get(path)

    if result.error != None or result.body_text == None or result.body_text! == "":
        return (None, result)

    let body = result.body_text!
    let parsed = try_parse(body)
    if !parsed:
        return (None, result)

    var root = parsed.value()
    if !root.is_object():
        return (None, result)

    var root_obj = root.object()
    if !("volume" in root_obj):
        return (None, result)

    let vol_json = root_obj["volume"]
    let vol = volume_from_json(vol_json)

    var maybe: Volume? = vol
    return (maybe, result)


fn create_volume(
    client: CinderHttpClient,
    size_gb: Int,
    name: String? = None,
    description: String? = None,
    volume_type: String? = None,
    availability_zone: String? = None,
    metadata: Dictionary[String, String]? = None,
    snapshot_id: String? = None,
    source_volid: String? = None,
    imageRef: String? = None,
) -> (Volume?, HttpResult):
    """Create a volume (subset of VolumeManager.create parameters)."""
    var vol_obj = JSONObject()
    vol_obj["size"] = size_gb

    if name != None:
        vol_obj["name"] = name!
    if description != None:
        vol_obj["description"] = description!
    if volume_type != None:
        vol_obj["volume_type"] = volume_type!
    if availability_zone != None:
        vol_obj["availability_zone"] = availability_zone!
    if snapshot_id != None:
        vol_obj["snapshot_id"] = snapshot_id!
    if source_volid != None:
        vol_obj["source_volid"] = source_volid!
    if imageRef != None:
        vol_obj["imageRef"] = imageRef!

    var meta_obj = JSONObject()
    if metadata != None:
        for (k, v) in metadata!.items():
            meta_obj[k] = v
    vol_obj["metadata"] = meta_obj

    var body_json: JSON = {"volume": vol_obj}
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let result = client.post("/volumes", opts)

    if result.error != None or result.body_text == None or result.body_text! == "":
        return (None, result)

    let resp_body = result.body_text!
    let parsed = try_parse(resp_body)
    if !parsed:
        return (None, result)

    var root = parsed.value()
    if !root.is_object():
        return (None, result)

    var root_obj = root.object()
    if !("volume" in root_obj):
        return (None, result)

    let vol_json = root_obj["volume"]
    let vol = volume_from_json(vol_json)
    var maybe: Volume? = vol
    return (maybe, result)


fn delete_volume(client: CinderHttpClient, volume_id: String) -> HttpResult:
    """Delete a volume by ID (HTTP DELETE /volumes/{id})."""
    let path = "/volumes/" + volume_id
    return client.delete(path)


fn extend_volume(
    client: CinderHttpClient,
    volume_id: String,
    new_size_gb: Int,
) -> HttpResult:
    """Extend a volume (POST /volumes/{id}/action with os-extend)."""
    var inner = JSONObject()
    inner["new_size"] = new_size_gb

    var action_obj = JSONObject()
    action_obj["os-extend"] = inner

    var body_json: JSON = action_obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/volumes/" + volume_id + "/action"
    return client.post(path, opts)


fn set_volume_metadata(
    client: CinderHttpClient,
    volume_id: String,
    metadata: Dictionary[String, String],
) -> HttpResult:
    """Set or update volume metadata (POST /volumes/{id}/metadata)."""
    var meta_obj = JSONObject()
    for (k, v) in metadata.items():
        meta_obj[k] = v

    var body_json: JSON = {"metadata": meta_obj}
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/volumes/" + volume_id + "/metadata"
    return client.post(path, opts)


fn delete_volume_metadata_key(
    client: CinderHttpClient,
    volume_id: String,
    key: String,
) -> HttpResult:
    """Delete a single metadata key (DELETE /volumes/{id}/metadata/{key})."""
    let path = "/volumes/" + volume_id + "/metadata/" + key
    return client.delete(path)


fn update_volume_readonly_flag(
    client: CinderHttpClient,
    volume_id: String,
    readonly: Bool,
) -> HttpResult:
    """Update readonly flag (POST /volumes/{id}/action os-update_readonly_flag)."""
    var inner = JSONObject()
    inner["readonly"] = readonly

    var obj = JSONObject()
    obj["os-update_readonly_flag"] = inner

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/volumes/" + volume_id + "/action"
    return client.post(path, opts)


fn set_volume_bootable(
    client: CinderHttpClient,
    volume_id: String,
    bootable: Bool,
) -> HttpResult:
    """Set the bootable flag (POST /volumes/{id}/action os-set_bootable)."""
    var inner = JSONObject()
    inner["bootable"] = bootable

    var obj = JSONObject()
    obj["os-set_bootable"] = inner

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/volumes/" + volume_id + "/action"
    return client.post(path, opts)
