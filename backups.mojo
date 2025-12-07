from emberjson import JSON, try_parse
from emberjson.object import Object as JSONObject
from cinder_http_client import CinderHttpClient, HttpResult, HttpRequestOptions


struct Backup:
    id: String
    name: String
    description: String
    status: String
    size_gb: Int
    volume_id: String
    container: String
    availability_zone: String
    object_count: Int
    fail_reason: String
    created_at: String


struct BackupRestore:
    backup_id: String
    volume_id: String


fn backup_from_json(j: JSON) -> Backup:
    """Convert a single backup JSON object into a Backup struct."""
    if !j.is_object():
        return Backup(
            id="",
            name="",
            description="",
            status="",
            size_gb=0,
            volume_id="",
            container="",
            availability_zone="",
            object_count=0,
            fail_reason="",
            created_at="",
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

    var container = ""
    if "container" in o:
        container = o["container"].string()

    var availability_zone = ""
    if "availability_zone" in o:
        availability_zone = o["availability_zone"].string()

    var object_count: Int = 0
    if "object_count" in o:
        object_count = o["object_count"].int()

    var fail_reason = ""
    if "fail_reason" in o:
        fail_reason = o["fail_reason"].string()

    var created_at = ""
    if "created_at" in o:
        created_at = o["created_at"].string()

    return Backup(
        id=id,
        name=name,
        description=description,
        status=status,
        size_gb=size_gb,
        volume_id=volume_id,
        container=container,
        availability_zone=availability_zone,
        object_count=object_count,
        fail_reason=fail_reason,
        created_at=created_at,
    )


fn build_backup_list_query(
    search_opts: Dictionary[String, String]?,
    marker: String?,
    limit: Int?,
    sort: String?,
) -> String:
    """Build a query string for backup list, mirroring _build_list_url()."""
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


fn list_backups(
    client: CinderHttpClient,
    detailed: Bool = True,
    search_opts: Dictionary[String, String]? = None,
    marker: String? = None,
    limit: Int? = None,
    sort: String? = None,
) -> (List[Backup], HttpResult):
    let base_path = detailed ? "/backups/detail" : "/backups"
    let query = build_backup_list_query(search_opts, marker, limit, sort)
    let result = client.get(base_path + query)

    if result.error != None or result.body_text == None or result.body_text! == "":
        return (List[Backup](), result)

    let body = result.body_text!
    let parsed = try_parse(body)
    if !parsed:
        return (List[Backup](), result)

    var root = parsed.value()
    if !root.is_object():
        return (List[Backup](), result)

    var root_obj = root.object()
    if !("backups" in root_obj) or !root_obj["backups"].is_array():
        return (List[Backup](), result)

    var arr = root_obj["backups"].array()
    var baks = List[Backup]()

    for j in arr:
        if !j.is_object():
            continue
        baks.append(backup_from_json(j))

    return (baks, result)


fn get_backup(client: CinderHttpClient, backup_id: String) -> (Backup?, HttpResult):
    let path = "/backups/" + backup_id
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
    if !("backup" in root_obj):
        return (None, result)

    let bak_json = root_obj["backup"]
    let bak = backup_from_json(bak_json)
    var maybe: Backup? = bak
    return (maybe, result)


fn create_backup(
    client: CinderHttpClient,
    volume_id: String,
    container: String? = None,
    name: String? = None,
    description: String? = None,
    incremental: Bool = False,
    force: Bool = False,
) -> (Backup?, HttpResult):
    var bak_obj = JSONObject()
    bak_obj["volume_id"] = volume_id
    bak_obj["incremental"] = incremental
    bak_obj["force"] = force

    if container != None:
        bak_obj["container"] = container!
    if name != None:
        bak_obj["name"] = name!
    if description != None:
        bak_obj["description"] = description!

    var body_json: JSON = {"backup": bak_obj}
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let result = client.post("/backups", opts)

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
    if !("backup" in root_obj):
        return (None, result)

    let bak_json = root_obj["backup"]
    let bak = backup_from_json(bak_json)
    var maybe_bak: Backup? = bak
    return (maybe_bak, result)


fn delete_backup(client: CinderHttpClient, backup_id: String) -> HttpResult:
    let path = "/backups/" + backup_id
    return client.delete(path)


fn reset_backup_state(
    client: CinderHttpClient,
    backup_id: String,
    state: String,
) -> HttpResult:
    """Reset the state of a backup (os-reset_status action)."""
    var inner = JSONObject()
    inner["status"] = state

    var obj = JSONObject()
    obj["os-reset_status"] = inner

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/backups/" + backup_id + "/action"
    return client.post(path, opts)


fn backup_restore_from_json(j: JSON) -> BackupRestore:
    """Convert a restore JSON object into a BackupRestore struct."""
    if !j.is_object():
        return BackupRestore(backup_id="", volume_id="")

    var o = j.object()

    var backup_id = ""
    if "backup_id" in o:
        backup_id = o["backup_id"].string()

    var volume_id = ""
    if "volume_id" in o:
        volume_id = o["volume_id"].string()

    return BackupRestore(backup_id=backup_id, volume_id=volume_id)


fn restore_backup(
    client: CinderHttpClient,
    backup_id: String,
    volume_id: String? = None,
) -> (BackupRestore?, HttpResult):
    """Restore a backup to a volume (POST /backups/{id}/restore)."""
    var inner = JSONObject()
    if volume_id != None:
        inner["volume_id"] = volume_id!

    var obj = JSONObject()
    obj["restore"] = inner

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let path = "/backups/" + backup_id + "/restore"
    let result = client.post(path, opts)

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
    if !("restore" in root_obj):
        return (None, result)

    let restore_json = root_obj["restore"]
    let info = backup_restore_from_json(restore_json)
    var maybe: BackupRestore? = info
    return (maybe, result)


fn export_backup_record(
    client: CinderHttpClient,
    backup_id: String,
) -> (Dictionary[String, String], HttpResult):
    """Export a backup record (GET /backups/{id}/export_record)."""
    let path = "/backups/" + backup_id + "/export_record"
    let result = client.get(path)

    var record = Dictionary[String, String]()

    if result.error != None or result.body_text == None or result.body_text! == "":
        return (record, result)

    let body = result.body_text!
    let parsed = try_parse(body)
    if !parsed:
        return (record, result)

    var root = parsed.value()
    if !root.is_object():
        return (record, result)

    var root_obj = root.object()
    if !("backup-record" in root_obj) or !root_obj["backup-record"].is_object():
        return (record, result)

    var rec_obj = root_obj["backup-record"].object()
    for k in rec_obj.keys():
        # Convert all values to String for CLI printing.
        record[k] = String(rec_obj[k])

    return (record, result)


fn import_backup_record(
    client: CinderHttpClient,
    backup_service: String,
    backup_url: String,
) -> (Backup?, HttpResult):
    """Import a backup record (POST /backups/import_record)."""
    var inner = JSONObject()
    inner["backup_service"] = backup_service
    inner["backup_url"] = backup_url

    var obj = JSONObject()
    obj["backup-record"] = inner

    var body_json: JSON = obj
    let body_str = String(body_json)

    var opts = HttpRequestOptions()
    opts.body_json = body_str

    let result = client.post("/backups/import_record", opts)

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
    if !("backup" in root_obj):
        return (None, result)

    let bak_json = root_obj["backup"]
    let bak = backup_from_json(bak_json)
    var maybe: Backup? = bak
    return (maybe, result)
