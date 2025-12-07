from emberjson import JSON, try_parse
from emberjson.object import Object as JSONObject
from cinder_http_client import CinderHttpClient, HttpResult, HttpRequestOptions


struct Snapshot:
    id: String
    name: String
    description: String
    status: String
    size_gb: Int
    volume_id: String
    created_at: String
    metadata: Dictionary[String, String]
    progress: String
    project_id: String


fn snapshot_from_json(j: JSON) -> Snapshot:
    """Convert a single snapshot JSON object into a Snapshot struct."""
    if !j.is_object():
        return Snapshot(
            id="",
            name="",
            description="",
            status="",
            size_gb=0,
            volume_id="",
            created_at="",
            metadata=Dictionary[String, String](),
            progress="",
            project_id="",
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

    var volume_id = ""
    if "volume_id" in o:
        volume_id = o["volume_id"].string()

    var created_at = ""
    if "created_at" in o:
        created_at = o["created_at"].string()

    var metadata = Dictionary[String, String]()
    if "metadata" in o and o["metadata"].is_object():
        var meta_obj = o["metadata"].object()
        for k in meta_obj.keys():
            metadata[k] = meta_obj[k].string()

    var progress = ""
    if "os-extended-snapshot-attributes:progress" in o:
        progress = o["os-extended-snapshot-attributes:progress"].string()

    var project_id = ""
    if "os-extended-snapshot-attributes:project_id" in o:
        project_id = o["os-extended-snapshot-attributes:project_id"].string()

    return Snapshot(
        id=id,
        name=name,
        description=description,
        status=status,
        size_gb=size_gb,
        volume_id=volume_id,
        created_at=created_at,
        metadata=metadata,
        progress=progress,
        project_id=project_id,
    )


fn build_snapshot_list_query(
    search_opts: Dictionary[String, String]?,
    marker: String?,
    limit: Int?,
    sort: String?,
) -> String:
    """Build a query string for snapshot list, mirroring _build_list_url()."""
    var query = Dictionary[String, String]()

    if search_opts != None:
        for (k, v) in search_opts!.items():
            if v != "":
                query[k] = v

    if marker != None and marker! != "":
        query["marker"] = marker!

    if limit != None and limit! > 0:
        query["limit"] = String(limit!)

    if sort != None and sort! != "":
        query["sort"] = sort!

    if query.is_empty():
        return ""

    var keys = List[String]()
    for k in query.keys():
        keys.append(k)
    keys.sort()

    var parts = List[String]()
    for k in keys:
        let v = query[k]
        var encoded = v.replace(" ", "%20")
        parts.append(k + "=" + encoded)

    return "?" + parts.join("&")


fn list_snapshots(
    client: CinderHttpClient,
    detailed: Bool = True,
    search_opts: Dictionary[String, String]? = None,
    marker: String? = None,
    limit: Int? = None,
    sort: String? = None,
) -> (List[Snapshot], HttpResult):
    let base_path = detailed ? "/snapshots/detail" : "/snapshots"
    let query = build_snapshot_list_query(search_opts, marker, limit, sort)
    let result = client.get(base_path + query)

    if result.error != None or result.body_text == None or result.body_text! == "":
        return (List[Snapshot](), result)

    let body = result.body_text!
    let parsed = try_parse(body)
    if !parsed:
        return (List[Snapshot](), result)

    var root = parsed.value()
    if !root.is_object():
        return (List[Snapshot](), result)

    var root_obj = root.object()
    if !("snapshots" in root_obj) or !root_obj["snapshots"].is_array():
        return (List[Snapshot](), result)

    var arr = root_obj["snapshots"].array()
    var snaps = List[Snapshot]()

    for j in arr:
        if !j.is_object():
            continue
        snaps.append(snapshot_from_json(j))

    return (snaps, result)


fn get_snapshot(client: CinderHttpClient, snapshot_id: String) -> (Snapshot?, HttpResult):
    let path = "/snapshots/" + snapshot_id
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
    if !("snapshot" in root_obj):
        return (None, result)

    let snap_json = root_obj["snapshot"]
    let snap = snapshot_from_json(snap_json)
    var maybe: Snapshot? = snap
    return (maybe, result)


fn create_snapshot(
    client: CinderHttpClient,
    volume_id: String,
    force: Bool = False,
    name: String? = None,
    description: String? = None,
    metadata: Dictionary[String, String]? = None,
) -> (Snapshot?, HttpResult):
    var snap_obj = JSONObject()
    snap_obj["volume_id"] = volume_id
    snap_obj["force"] = force

    if name != None:
        snap_obj["name"] = name!
    if description != None:
        snap_obj["description"] = description!

    var meta_obj = JSONObject()
    if metadata != None:
        for (k, v) in metadata!.items():
            meta_obj[k] = v
    snap_obj["metadata"] = meta_obj

    var body_json: JSON = {"snapshot": snap_obj}
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let result = client.post("/snapshots", opts)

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
    if !("snapshot" in root_obj):
        return (None, result)

    let snap_json = root_obj["snapshot"]
    let snap = snapshot_from_json(snap_json)
    var maybe_snap: Snapshot? = snap
    return (maybe_snap, result)


fn delete_snapshot(client: CinderHttpClient, snapshot_id: String) -> HttpResult:
    let path = "/snapshots/" + snapshot_id
    return client.delete(path)


fn reset_snapshot_state(
    client: CinderHttpClient,
    snapshot_id: String,
    state: String,
) -> HttpResult:
    """Reset the state of a snapshot (os-reset_status action)."""
    var inner = JSONObject()
    inner["status"] = state

    var obj = JSONObject()
    obj["os-reset_status"] = inner

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/snapshots/" + snapshot_id + "/action"
    return client.post(path, opts)


fn update_snapshot_status(
    client: CinderHttpClient,
    snapshot_id: String,
    update: Dictionary[String, String],
) -> HttpResult:
    """Update snapshot status/progress (os-update_snapshot_status action)."""
    var info = JSONObject()
    for (k, v) in update.items():
        info[k] = v

    var obj = JSONObject()
    obj["os-update_snapshot_status"] = info

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/snapshots/" + snapshot_id + "/action"
    return client.post(path, opts)


fn set_snapshot_metadata(
    client: CinderHttpClient,
    snapshot_id: String,
    metadata: Dictionary[String, String],
) -> HttpResult:
    """Set or update snapshot metadata (POST /snapshots/{id}/metadata)."""
    var meta_obj = JSONObject()
    for (k, v) in metadata.items():
        meta_obj[k] = v

    var body_json: JSON = {"metadata": meta_obj}
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/snapshots/" + snapshot_id + "/metadata"
    return client.post(path, opts)


fn delete_snapshot_metadata_key(
    client: CinderHttpClient,
    snapshot_id: String,
    key: String,
) -> HttpResult:
    """Delete a single snapshot metadata key (DELETE /snapshots/{id}/metadata/{key})."""
    let path = "/snapshots/" + snapshot_id + "/metadata/" + key
    return client.delete(path)


fn update_all_snapshot_metadata(
    client: CinderHttpClient,
    snapshot_id: String,
    metadata: Dictionary[String, String],
) -> HttpResult:
    """Replace snapshot metadata entirely (PUT /snapshots/{id}/metadata)."""
    var meta_obj = JSONObject()
    for (k, v) in metadata.items():
        meta_obj[k] = v

    var body_json: JSON = {"metadata": meta_obj}
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/snapshots/" + snapshot_id + "/metadata"
    return client.put(path, opts)
