from sys import argv
from os.env import getenv
from python import Python

from emberjson import JSON, try_parse
from emberjson.object import Object as JSONObject

from utils import bool_from_string
from cinder_http_client import CinderHttpConfig, CinderHttpClient
from volumes import (
    Volume,
    list_volumes,
    get_volume,
    create_volume,
    delete_volume,
    extend_volume,
    set_volume_metadata,
    delete_volume_metadata_key,
    update_volume_readonly_flag,
    set_volume_bootable,
)
from snapshots import (
    Snapshot,
    list_snapshots,
    get_snapshot,
    create_snapshot,
    delete_snapshot,
    reset_snapshot_state,
    update_snapshot_status,
    set_snapshot_metadata,
    delete_snapshot_metadata_key,
    update_all_snapshot_metadata,
)
from backups import (
    Backup,
    BackupRestore,
    list_backups,
    get_backup,
    create_backup,
    delete_backup,
    reset_backup_state,
    restore_backup,
    export_backup_record,
    import_backup_record,
)


fn load_cloud_from_clouds_yaml(cloud_name: String) -> JSON?:
    """Load a single cloud definition from clouds.yaml as EmberJson JSON.

    Search order:
      1. ~/.config/openstack/clouds.yaml
      2. ./.clouds.yaml
      3. /etc/openstack/clouds.yaml

    Returns the JSON object for clouds[cloud_name] or None.
    """
    let py_yaml = Python.import_module("yaml")
    let py_builtins = Python.import_module("builtins")
    let py_os_path = Python.import_module("os.path")
    let py_json = Python.import_module("json")

    let expanduser = py_os_path.get_attribute("expanduser")
    let isfile = py_os_path.get_attribute("isfile")
    let open_fn = py_builtins.get_attribute("open")
    let safe_load = py_yaml.get_attribute("safe_load")
    let dumps = py_json.get_attribute("dumps")

    # Candidate paths
    let user_path_py = expanduser("~/.config/openstack/clouds.yaml")
    let user_path = String(user_path_py)
    let local_path = ".clouds.yaml"
    let etc_path = "/etc/openstack/clouds.yaml"

    var cloud: JSON? = None

    for path in [user_path, local_path, etc_path]:
        if !isfile(path):
            continue

        let f = open_fn(path, "r")
        let data = safe_load(f)
        f.get_attribute("close")()

        let json_py = dumps(data)
        let json_str = String(json_py)

        let parsed = try_parse(json_str)
        if !parsed:
            continue

        var root = parsed.value()
        if !root.is_object():
            continue

        var root_obj = root.object()
        if !("clouds" in root_obj):
            continue

        var clouds_json = root_obj["clouds"]
        if !clouds_json.is_object():
            continue

        var clouds_obj = clouds_json.object()
        if !(cloud_name in clouds_obj):
            continue

        let c = clouds_obj[cloud_name]
        if !c.is_object():
            continue

        cloud = c
        break

    return cloud


fn cloud_auth_field(cloud_json: JSON, key: String) -> String:
    """Helper to read cloud.auth[key] as String."""
    if !cloud_json.is_object():
        return ""
    var cobj = cloud_json.object()
    if !("auth" in cobj):
        return ""
    var auth_json = cobj["auth"]
    if !auth_json.is_object():
        return ""
    var auth_obj = auth_json.object()
    if key in auth_obj:
        return auth_obj[key].string()
    return ""


fn cloud_top_field(cloud_json: JSON, key: String) -> String:
    """Helper to read top-level cloud[key] as String."""
    if !cloud_json.is_object():
        return ""
    var cobj = cloud_json.object()
    if key in cobj:
        return cobj[key].string()
    return ""


fn build_config(os_cloud_override: String? = None) -> CinderHttpConfig?:
    """Build CinderHttpConfig from OS_* env with optional clouds.yaml fallback.

    Precedence for each field: CLI/override > OS_* env > clouds.yaml.
    """
    # Optional cloud selection
    let cloud_env = getenv("OS_CLOUD")
    var cloud_name: String? = None
    if os_cloud_override != None and os_cloud_override! != "":
        cloud_name = os_cloud_override!
    elif cloud_env != None and cloud_env! != "":
        cloud_name = cloud_env!

    var cloud_json: JSON? = None
    if cloud_name != None:
        cloud_json = load_cloud_from_clouds_yaml(cloud_name!)
        if cloud_json == None:
            print("WARNING: OS_CLOUD is set to", cloud_name!, "but no matching cloud was found in clouds.yaml")

    # --- Auth URL ---
    var auth_url = ""
    let auth_url_env = getenv("OS_AUTH_URL")
    if auth_url_env != None and auth_url_env! != "":
        auth_url = auth_url_env!
    elif cloud_json != None:
        auth_url = cloud_auth_field(cloud_json!, "auth_url")

    if auth_url == "":
        print("ERROR: OS_AUTH_URL must be set or clouds.yaml must provide auth.auth_url")
        return None

    # --- Username ---
    var user = ""
    let user_env = getenv("OS_USERNAME")
    if user_env != None and user_env! != "":
        user = user_env!
    elif cloud_json != None:
        user = cloud_auth_field(cloud_json!, "username")

    if user == "":
        print("ERROR: OS_USERNAME must be set or clouds.yaml must provide auth.username")
        return None

    # --- Password ---
    var password = ""
    let password_env = getenv("OS_PASSWORD")
    if password_env != None and password_env! != "":
        password = password_env!
    elif cloud_json != None:
        password = cloud_auth_field(cloud_json!, "password")

    if password == "":
        print("ERROR: OS_PASSWORD must be set or clouds.yaml must provide auth.password")
        return None

    # --- Project / Tenant (maps to project_id string) ---
    var project_id = ""
    let project_name_env = getenv("OS_PROJECT_NAME")
    let tenant_name_env = getenv("OS_TENANT_NAME")
    if project_name_env != None and project_name_env! != "":
        project_id = project_name_env!
    elif tenant_name_env != None and tenant_name_env! != "":
        project_id = tenant_name_env!
    elif cloud_json != None:
        let proj_name = cloud_auth_field(cloud_json!, "project_name")
        if proj_name != "":
            project_id = proj_name
        else:
            let tenant_name = cloud_auth_field(cloud_json!, "tenant_name")
            if tenant_name != "":
                project_id = tenant_name

    if project_id == "":
        print("WARNING: OS_PROJECT_NAME/OS_TENANT_NAME not set and clouds.yaml has no auth.project_name/tenant_name; project_id will be empty")

    # --- tenant_id / project_id for auth ---
    var tenant_id: String? = None
    let tenant_id_env = getenv("OS_TENANT_ID")
    if tenant_id_env != None and tenant_id_env! != "":
        tenant_id = tenant_id_env!
    elif cloud_json != None:
        let proj_id = cloud_auth_field(cloud_json!, "project_id")
        if proj_id != "":
            tenant_id = proj_id

    # --- Region ---
    var region_name: String? = None
    let region_env = getenv("OS_REGION_NAME")
    if region_env != None and region_env! != "":
        region_name = region_env!
    elif cloud_json != None:
        let region = cloud_top_field(cloud_json!, "region_name")
        if region != "":
            region_name = region

    # --- Endpoint type / interface ---
    var endpoint_type = "publicURL"
    let endpoint_env = getenv("OS_ENDPOINT_TYPE")
    if endpoint_env != None and endpoint_env! != "":
        endpoint_type = endpoint_env!
    elif cloud_json != None:
        let iface = cloud_top_field(cloud_json!, "interface")
        if iface != "":
            endpoint_type = iface + "URL"

    # --- Service type (volume service) ---
    var service_type = "volumev2"
    let svc_env = getenv("OS_VOLUME_SERVICE_TYPE")
    if svc_env != None and svc_env! != "":
        service_type = svc_env!
    elif cloud_json != None:
        let vol_svc = cloud_top_field(cloud_json!, "volume_service_type")
        if vol_svc != "":
            service_type = vol_svc
        else:
            let api_ver = cloud_top_field(cloud_json!, "volume_api_version")
            if api_ver != "":
                if api_ver.startswith("3"):
                    service_type = "volumev3"
                elif api_ver.startswith("2"):
                    service_type = "volumev2"

    # --- Optional service_name and volume_service_name (env only for now) ---
    var service_name: String? = None
    let svc_name_env = getenv("OS_SERVICE_NAME")
    if svc_name_env != None and svc_name_env! != "":
        service_name = svc_name_env!

    var volume_service_name: String? = None
    let vol_svc_env = getenv("OS_VOLUME_SERVICE_NAME")
    if vol_svc_env != None and vol_svc_env! != "":
        volume_service_name = vol_svc_env!

    # --- Optional bypass_url ---
    var bypass_url: String? = None
    let bypass_env = getenv("OS_CINDER_ENDPOINT")
    if bypass_env != None and bypass_env! != "":
        bypass_url = bypass_env!

    # --- TLS / debugging flags ---
    var insecure = False
    let insecure_env = getenv("OS_INSECURE")
    if insecure_env != None and insecure_env! != "":
        insecure = bool_from_string(insecure_env!, default=False)
    elif cloud_json != None:
        let verify_str = cloud_top_field(cloud_json!, "verify").lower()
        if verify_str == "false":
            insecure = True

    var http_log_debug = False
    let debug_env = getenv("OS_DEBUG")
    if debug_env != None and debug_env! != "":
        http_log_debug = bool_from_string(debug_env!, default=False)

    var cacert_path: String? = None
    let cacert_env = getenv("OS_CACERT")
    if cacert_env != None and cacert_env! != "":
        cacert_path = cacert_env!
    elif cloud_json != None:
        let cacert = cloud_top_field(cloud_json!, "cacert")
        if cacert != "":
            cacert_path = cacert

    var auth_system = "keystone"
    let auth_sys_env = getenv("OS_AUTH_SYSTEM")
    if auth_sys_env != None and auth_sys_env! != "":
        auth_system = auth_sys_env!

    let cfg = CinderHttpConfig(
        user=user,
        password=password,
        project_id=project_id,
        auth_url=auth_url,
        insecure=insecure,
        timeout_seconds=None,
        tenant_id=tenant_id,
        proxy_tenant_id=None,
        proxy_token=None,
        region_name=region_name,
        endpoint_type=endpoint_type,
        service_type=service_type,
        service_name=service_name,
        volume_service_name=volume_service_name,
        bypass_url=bypass_url,
        retries=1,
        http_log_debug=http_log_debug,
        cacert_path=cacert_path,
        auth_system=auth_system,
    )

    var maybe: CinderHttpConfig? = cfg
    return maybe

    let user_opt = getenv("OS_USERNAME")
    if user_opt == None or user_opt! == "":
        print("ERROR: OS_USERNAME must be set (e.g. export OS_USERNAME=demo)")
        return None

    let password_opt = getenv("OS_PASSWORD")
    if password_opt == None or password_opt! == "":
        print("ERROR: OS_PASSWORD must be set (e.g. export OS_PASSWORD=secret)")
        return None

    # Map project_id from OS_PROJECT_NAME or OS_TENANT_NAME.
    var project_id = ""
    let project_name = getenv("OS_PROJECT_NAME")
    if project_name != None and project_name! != "":
        project_id = project_name!
    else:
        let tenant_name = getenv("OS_TENANT_NAME")
        if tenant_name != None and tenant_name! != "":
            project_id = tenant_name!

    if project_id == "":
        print("WARNING: OS_PROJECT_NAME/OS_TENANT_NAME not set; project_id will be empty")

    # Optional tenant_id.
    var tenant_id: String? = None
    let tenant_id_env = getenv("OS_TENANT_ID")
    if tenant_id_env != None and tenant_id_env! != "":
        tenant_id = tenant_id_env!

    # Optional region_name.
    var region_name: String? = None
    let region_env = getenv("OS_REGION_NAME")
    if region_env != None and region_env! != "":
        region_name = region_env!

    # Optional endpoint_type.
    var endpoint_type = "publicURL"
    let endpoint_env = getenv("OS_ENDPOINT_TYPE")
    if endpoint_env != None and endpoint_env! != "":
        endpoint_type = endpoint_env!

    # Service type defaults to volumev2.
    var service_type = "volumev2"
    let svc_env = getenv("OS_VOLUME_SERVICE_TYPE")
    if svc_env != None and svc_env! != "":
        service_type = svc_env!

    # Optional service_name and volume_service_name.
    var service_name: String? = None
    let svc_name_env = getenv("OS_SERVICE_NAME")
    if svc_name_env != None and svc_name_env! != "":
        service_name = svc_name_env!

    var volume_service_name: String? = None
    let vol_svc_env = getenv("OS_VOLUME_SERVICE_NAME")
    if vol_svc_env != None and vol_svc_env! != "":
        volume_service_name = vol_svc_env!

    # Optional bypass_url.
    var bypass_url: String? = None
    let bypass_env = getenv("OS_CINDER_ENDPOINT")
    if bypass_env != None and bypass_env! != "":
        bypass_url = bypass_env!

    # Optional TLS / debugging flags.
    var insecure = False
    let insecure_env = getenv("OS_INSECURE")
    if insecure_env != None and insecure_env! != "":
        insecure = bool_from_string(insecure_env!, default=False)

    var http_log_debug = False
    let debug_env = getenv("OS_DEBUG")
    if debug_env != None and debug_env! != "":
        http_log_debug = bool_from_string(debug_env!, default=False)

    var cacert_path: String? = None
    let cacert_env = getenv("OS_CACERT")
    if cacert_env != None and cacert_env! != "":
        cacert_path = cacert_env!

    var auth_system = "keystone"
    let auth_sys_env = getenv("OS_AUTH_SYSTEM")
    if auth_sys_env != None and auth_sys_env! != "":
        auth_system = auth_sys_env!

    # For now, keep retries small and omit per-request timeout override.
    let cfg = CinderHttpConfig(
        user=user_opt!,
        password=password_opt!,
        project_id=project_id,
        auth_url=auth_url_opt!,
        insecure=insecure,
        timeout_seconds=None,
        tenant_id=tenant_id,
        proxy_tenant_id=None,
        proxy_token=None,
        region_name=region_name,
        endpoint_type=endpoint_type,
        service_type=service_type,
        service_name=service_name,
        volume_service_name=volume_service_name,
        bypass_url=bypass_url,
        retries=1,
        http_log_debug=http_log_debug,
        cacert_path=cacert_path,
        auth_system=auth_system,
    )

    var maybe: CinderHttpConfig? = cfg
    return maybe


fn print_usage():
    print("Usage:")
    print("  # Global options:")
    print("  mojo run cinder_cli.mojo [GLOBAL_OPTS] <command> ...")
    print("")
    print("  GLOBAL_OPTS (CLI > env > clouds.yaml):")
    print("    --os-cloud NAME              # select cloud from clouds.yaml (overrides OS_CLOUD)")
    print("    --os-auth-url URL           # overrides OS_AUTH_URL")
    print("    --os-username USER          # overrides OS_USERNAME")
    print("    --os-password PASS          # overrides OS_PASSWORD")
    print("    --os-project-name NAME      # overrides OS_PROJECT_NAME")
    print("    --os-region-name NAME       # overrides OS_REGION_NAME")
    print("    --os-endpoint-type TYPE     # overrides OS_ENDPOINT_TYPE")
    print("    --os-volume-service-type T  # overrides OS_VOLUME_SERVICE_TYPE")
    print("    --os-cacert PATH            # overrides OS_CACERT")
    print("    --os-insecure               # sets OS_INSECURE=true")
    print("    --os-debug                  # sets OS_DEBUG=true")
    print("")
    print("  # Utility commands:")
    print("  mojo run cinder_cli.mojo debug-config")
    print("")
    print("  # Volume commands:")
    print("  mojo run cinder_cli.mojo volume list [--limit N] [--status STATUS] [--name NAME]")
    print("  mojo run cinder_cli.mojo volume show <id>")
    print("  mojo run cinder_cli.mojo volume create <size_gb> [--name NAME] [--description DESC]")
    print("  mojo run cinder_cli.mojo volume delete <id> [<id> ...]")
    print("  mojo run cinder_cli.mojo volume extend <id> <new_size_gb>")
    print("  mojo run cinder_cli.mojo volume set-bootable <id> <true|false>")
    print("  mojo run cinder_cli.mojo volume set-readonly <id> <true|false>")
    print("  mojo run cinder_cli.mojo volume metadata set <id> key=value [key=value ...]")
    print("  mojo run cinder_cli.mojo volume metadata unset <id> key [key ...]")
    print("")
    print("  mojo run cinder_cli.mojo snapshot list [--limit N] [--marker ID] [--status STATUS] [--volume-id VOL_ID]")
    print("  mojo run cinder_cli.mojo snapshot show <id>")
    print("  mojo run cinder_cli.mojo snapshot create <volume_id> [--name NAME] [--description DESC] [--force] [--metadata k=v,k2=v2]")
    print("  mojo run cinder_cli.mojo snapshot delete <id> [<id> ...]")
    print("  mojo run cinder_cli.mojo snapshot reset-state <id> <state>")
    print("  mojo run cinder_cli.mojo snapshot update-status <id> <status> [--progress PCT]")
    print("  mojo run cinder_cli.mojo snapshot metadata set <id> key=value [key=value ...]")
    print("  mojo run cinder_cli.mojo snapshot metadata unset <id> key [key ...]")
    print("  mojo run cinder_cli.mojo snapshot metadata update-all <id> key=value [key=value ...]")
    print("")
    print("  mojo run cinder_cli.mojo backup list [--limit N] [--marker ID] [--status STATUS] [--volume-id VOL_ID]")
    print("  mojo run cinder_cli.mojo backup show <id>")
    print("  mojo run cinder_cli.mojo backup create <volume_id> [--name NAME] [--description DESC] [--container C] [--incremental] [--force]")
    print("  mojo run cinder_cli.mojo backup delete <id> [<id> ...]")
    print("  mojo run cinder_cli.mojo backup reset-state <id> <state>")
    print("  mojo run cinder_cli.mojo backup restore <backup_id> [<volume_id>]")
    print("  mojo run cinder_cli.mojo backup export <backup_id>")
    print("  mojo run cinder_cli.mojo backup import <backup_service> <backup_url>")


fn handle_volume_command(args: List[String], client: CinderHttpClient):
    let argc = args.size
    if argc < 3:
        print("ERROR: volume subcommand required (list/show/create/delete)")
        print_usage()
        return

    let action = args[2]

    if action == "list":
        # volume list [--limit N] [--status STATUS] [--name NAME] [--marker ID]
        var search_opts = Dictionary[String, String]()
        var marker: String? = None
        var limit: Int? = None
        var sort_key: String? = None
        var sort_dir: String? = None
        var sort: String? = None

        var i = 3
        while i < argc:
            let arg = args[i]
            if arg == "--limit" and i + 1 < argc:
                let v = args[i + 1]
                limit = int(v)
                i += 2
                continue
            elif arg == "--marker" and i + 1 < argc:
                marker = args[i + 1]
                i += 2
                continue
            elif arg == "--sort-key" and i + 1 < argc:
                sort_key = args[i + 1]
                i += 2
                continue
            elif arg == "--sort-dir" and i + 1 < argc:
                sort_dir = args[i + 1]
                i += 2
                continue
            elif arg == "--name" and i + 1 < argc:
                search_opts["name"] = args[i + 1]
                i += 2
                continue
            elif arg == "--status" and i + 1 < argc:
                search_opts["status"] = args[i + 1]
                i += 2
                continue
            else:
                print("Unknown option for 'volume list':", arg)
                return

        let (vols, result) = list_volumes(
            client,
            detailed=True,
            search_opts=search_opts,
            marker=marker,
            limit=limit,
            sort_key=sort_key,
            sort_dir=sort_dir,
            sort=sort,
        )

        if result.error != None:
            print("Error listing volumes:", result.error!.description())
            return

        for v in vols:
            print("%s\t%s\t%d\t%s" % (v.id, v.status, v.size_gb, v.name))

    elif action == "show":
        # volume show <id>
        if argc < 4:
            print("ERROR: volume show requires <id>")
            return
        let volume_id = args[3]

        let (maybe_vol, result) = get_volume(client, volume_id)
        if result.error != None:
            print("Error fetching volume:", result.error!.description())
            return
        if maybe_vol == None:
            print("No volume found with id:", volume_id)
            return

        let vol = maybe_vol!
        print("id:", vol.id)
        print("name:", vol.name)
        print("description:", vol.description)
        print("status:", vol.status)
        print("size_gb:", vol.size_gb)
        print("availability_zone:", vol.availability_zone)
        print("volume_type:", vol.volume_type)
        print("bootable:", vol.bootable)
        print("created_at:", vol.created_at)
        print("tenant_id:", vol.tenant_id)
        print("host:", vol.host)
        if !vol.metadata.is_empty():
            print("metadata:")
            for (k, v) in vol.metadata.items():
                print("  ", k, "=", v)

    elif action == "create":
        # volume create <size_gb> [--name NAME] [--description DESC]
        if argc < 4:
            print("ERROR: volume create requires <size_gb>")
            return

        let size_str = args[3]
        let size_gb = int(size_str)

        var name: String? = None
        var description: String? = None
        var volume_type: String? = None
        var az: String? = None
        var metadata = Dictionary[String, String]()

        var i = 4
        while i < argc:
            let arg = args[i]
            if arg == "--name" and i + 1 < argc:
                name = args[i + 1]
                i += 2
                continue
            elif arg == "--description" and i + 1 < argc:
                description = args[i + 1]
                i += 2
                continue
            elif arg == "--type" and i + 1 < argc:
                volume_type = args[i + 1]
                i += 2
                continue
            elif arg == "--az" and i + 1 < argc:
                az = args[i + 1]
                i += 2
                continue
            elif arg == "--metadata" and i + 1 < argc:
                let meta_str = args[i + 1]
                let pairs = meta_str.split(",")
                for p in pairs:
                    if p == "":
                        continue
                    let kv = p.split("=")
                    if kv.size == 2:
                        metadata[kv[0]] = kv[1]
                i += 2
                continue
            else:
                print("Unknown option for 'volume create':", arg)
                return

        let (maybe_vol, result) = create_volume(
            client,
            size_gb=size_gb,
            name=name,
            description=description,
            volume_type=volume_type,
            availability_zone=az,
            metadata=metadata,
        )

        if result.error != None:
            print("Error creating volume:", result.error!.description())
            return
        if maybe_vol == None:
            print("ERROR: no volume returned from create")
            return

        let vol = maybe_vol!
        print("Created volume", vol.id, "name=", vol.name, "size=", vol.size_gb)

    elif action == "delete":
        # volume delete <id> [<id> ...]
        if argc < 4:
            print("ERROR: volume delete requires at least one <id>")
            return

        var i = 3
        while i < argc:
            let volume_id = args[i]
            let result = delete_volume(client, volume_id)
            if result.error != None:
                print("Error deleting", volume_id, ":", result.error!.description())
            else:
                print("Deleted", volume_id)
            i += 1

    elif action == "extend":
        # volume extend <id> <new_size_gb>
        if argc < 5:
            print("ERROR: volume extend requires <id> <new_size_gb>")
            return
        let volume_id = args[3]
        let size_str = args[4]
        let new_size_gb = int(size_str)
        let result = extend_volume(client, volume_id, new_size_gb=new_size_gb)
        if result.error != None:
            print("Error extending", volume_id, ":", result.error!.description())
        else:
            print("Extended", volume_id, "to", new_size_gb, "GB")

    elif action == "set-bootable":
        # volume set-bootable <id> <true|false>
        if argc < 5:
            print("ERROR: volume set-bootable requires <id> <true|false>")
            return
        let volume_id = args[3]
        let flag = args[4]
        let v_false = bool_from_string(flag, default=False)
        let v_true = bool_from_string(flag, default=True)
        if v_false != v_true:
            print("ERROR: invalid boolean value for bootable; use true/false, yes/no, 1/0")
            return
        let bootable = v_false
        let result = set_volume_bootable(client, volume_id, bootable)
        if result.error != None:
            print("Error setting bootable on", volume_id, ":", result.error!.description())
        else:
            print("Set bootable=", bootable, "for", volume_id)

    elif action == "set-readonly":
        # volume set-readonly <id> <true|false>
        if argc < 5:
            print("ERROR: volume set-readonly requires <id> <true|false>")
            return
        let volume_id = args[3]
        let flag = args[4]
        let v_false = bool_from_string(flag, default=False)
        let v_true = bool_from_string(flag, default=True)
        if v_false != v_true:
            print("ERROR: invalid boolean value for readonly; use true/false, yes/no, 1/0")
            return
        let readonly = v_false
        let result = update_volume_readonly_flag(client, volume_id, readonly)
        if result.error != None:
            print("Error setting readonly on", volume_id, ":", result.error!.description())
        else:
            print("Set readonly=", readonly, "for", volume_id)

    elif action == "metadata":
        # volume metadata set/unset <id> ...
        if argc < 5:
            print("ERROR: volume metadata requires <id> and an action (set|unset)")
            return
        let volume_id = args[3]
        let meta_action = args[4]

        if meta_action == "set":
            if argc < 6:
                print("ERROR: volume metadata set requires at least one key=value")
                return
            var metadata = Dictionary[String, String]()
            var i = 5
            while i < argc:
                let pair = args[i]
                let kv = pair.split("=")
                if kv.size == 2:
                    metadata[kv[0]] = kv[1]
                else:
                    print("WARNING: ignoring malformed metadata pair:", pair)
                i += 1

            let result = set_volume_metadata(client, volume_id, metadata)
            if result.error != None:
                print("Error setting metadata on", volume_id, ":", result.error!.description())
            else:
                print("Updated metadata on", volume_id)

        elif meta_action == "unset":
            if argc < 6:
                print("ERROR: volume metadata unset requires at least one key")
                return
            var i = 5
            while i < argc:
                let key = args[i]
                let result = delete_volume_metadata_key(client, volume_id, key)
                if result.error != None:
                    print("Error unsetting metadata key", key, "on", volume_id, ":", result.error!.description())
                else:
                    print("Unset metadata key", key, "on", volume_id)
                i += 1
        else:
            print("ERROR: volume metadata action must be 'set' or 'unset'")

    else:
        print("Unknown volume subcommand:", action)
        print_usage()


fn handle_snapshot_command(args: List[String], client: CinderHttpClient):
    let argc = args.size
    if argc < 3:
        print("ERROR: snapshot subcommand required (list/show/create/delete)")
        print_usage()
        return

    let action = args[2]

    if action == "list":
        # snapshot list [--limit N] [--marker ID] [--status STATUS] [--volume-id V]
        var search_opts = Dictionary[String, String]()
        var marker: String? = None
        var limit: Int? = None
        var sort: String? = None

        var i = 3
        while i < argc:
            let arg = args[i]
            if arg == "--limit" and i + 1 < argc:
                let v = args[i + 1]
                limit = int(v)
                i += 2
                continue
            elif arg == "--marker" and i + 1 < argc:
                marker = args[i + 1]
                i += 2
                continue
            elif arg == "--sort" and i + 1 < argc:
                sort = args[i + 1]
                i += 2
                continue
            elif arg == "--status" and i + 1 < argc:
                search_opts["status"] = args[i + 1]
                i += 2
                continue
            elif arg == "--volume-id" and i + 1 < argc:
                search_opts["volume_id"] = args[i + 1]
                i += 2
                continue
            else:
                print("Unknown option for 'snapshot list':", arg)
                return

        let (snaps, result) = list_snapshots(
            client,
            detailed=True,
            search_opts=search_opts,
            marker=marker,
            limit=limit,
            sort=sort,
        )

        if result.error != None:
            print("Error listing snapshots:", result.error!.description())
            return

        for s in snaps:
            print("%s\t%s\t%d\t%s\t%s" % (s.id, s.status, s.size_gb, s.volume_id, s.name))

    elif action == "show":
        # snapshot show <id>
        if argc < 4:
            print("ERROR: snapshot show requires <id>")
            return
        let snapshot_id = args[3]

        let (maybe_snap, result) = get_snapshot(client, snapshot_id)
        if result.error != None:
            print("Error fetching snapshot:", result.error!.description())
            return
        if maybe_snap == None:
            print("No snapshot found with id:", snapshot_id)
            return

        let s = maybe_snap!
        print("id:", s.id)
        print("name:", s.name)
        print("description:", s.description)
        print("status:", s.status)
        print("size_gb:", s.size_gb)
        print("volume_id:", s.volume_id)
        print("created_at:", s.created_at)
        print("progress:", s.progress)
        print("project_id:", s.project_id)
        if !s.metadata.is_empty():
            print("metadata:")
            for (k, v) in s.metadata.items():
                print("  ", k, "=", v)

    elif action == "create":
        # snapshot create <volume_id> [--name NAME] [--description DESC]
        #                        [--force] [--metadata k=v,k2=v2]
        if argc < 4:
            print("ERROR: snapshot create requires <volume_id>")
            return

        let volume_id = args[3]
        var name: String? = None
        var description: String? = None
        var force = False
        var metadata = Dictionary[String, String]()

        var i = 4
        while i < argc:
            let arg = args[i]
            if arg == "--name" and i + 1 < argc:
                name = args[i + 1]
                i += 2
                continue
            elif arg == "--description" and i + 1 < argc:
                description = args[i + 1]
                i += 2
                continue
            elif arg == "--force":
                force = True
                i += 1
                continue
            elif arg == "--metadata" and i + 1 < argc:
                let meta_str = args[i + 1]
                let pairs = meta_str.split(",")
                for p in pairs:
                    if p == "":
                        continue
                    let kv = p.split("=")
                    if kv.size == 2:
                        metadata[kv[0]] = kv[1]
                i += 2
                continue
            else:
                print("Unknown option for 'snapshot create':", arg)
                return

        let (maybe_snap, result) = create_snapshot(
            client,
            volume_id=volume_id,
            force=force,
            name=name,
            description=description,
            metadata=metadata,
        )

        if result.error != None:
            print("Error creating snapshot:", result.error!.description())
            return
        if maybe_snap == None:
            print("ERROR: no snapshot returned from create")
            return

        let s = maybe_snap!
        print("Created snapshot", s.id, "for volume", s.volume_id, "name=", s.name)

    elif action == "delete":
        # snapshot delete <id> [<id> ...]
        if argc < 4:
            print("ERROR: snapshot delete requires at least one <id>")
            return

        var i = 3
        while i < argc:
            let snapshot_id = args[i]
            let result = delete_snapshot(client, snapshot_id)
            if result.error != None:
                print("Error deleting snapshot", snapshot_id, ":", result.error!.description())
            else:
                print("Deleted snapshot", snapshot_id)
            i += 1

    elif action == "reset-state":
        # snapshot reset-state <id> <state>
        if argc < 5:
            print("ERROR: snapshot reset-state requires <id> <state>")
            return
        let snapshot_id = args[3]
        let state = args[4]
        let result = reset_snapshot_state(client, snapshot_id, state)
        if result.error != None:
            print("Error resetting state for snapshot", snapshot_id, ":", result.error!.description())
        else:
            print("Requested reset-state of snapshot", snapshot_id, "to", state)

    elif action == "update-status":
        # snapshot update-status <id> <status> [--progress PCT]
        if argc < 5:
            print("ERROR: snapshot update-status requires <id> <status> [--progress PCT]")
            return
        let snapshot_id = args[3]
        let status = args[4]
        var update = Dictionary[String, String]()
        update["status"] = status

        var i = 5
        while i < argc:
            let arg = args[i]
            if arg == "--progress" and i + 1 < argc:
                update["progress"] = args[i + 1]
                i += 2
                continue
            else:
                print("Unknown option for 'snapshot update-status':", arg)
                return

        let result = update_snapshot_status(client, snapshot_id, update)
        if result.error != None:
            print("Error updating status for snapshot", snapshot_id, ":", result.error!.description())
        else:
            print("Requested update-status of snapshot", snapshot_id, "to", status)

    elif action == "metadata":
        # snapshot metadata set/unset/update-all <id> ...
        if argc < 5:
            print("ERROR: snapshot metadata requires <id> and an action (set|unset|update-all)")
            return
        let snapshot_id = args[3]
        let meta_action = args[4]

        if meta_action == "set" or meta_action == "update-all":
            if argc < 6:
                print("ERROR: snapshot metadata", meta_action, "requires at least one key=value")
                return
            var metadata = Dictionary[String, String]()
            var i = 5
            while i < argc:
                let pair = args[i]
                let kv = pair.split("=")
                if kv.size == 2:
                    metadata[kv[0]] = kv[1]
                else:
                    print("WARNING: ignoring malformed metadata pair:", pair)
                i += 1

            let result =
                (meta_action == "set")
                ? set_snapshot_metadata(client, snapshot_id, metadata)
                : update_all_snapshot_metadata(client, snapshot_id, metadata)

            if result.error != None:
                print("Error updating metadata on snapshot", snapshot_id, ":", result.error!.description())
            else:
                print("Updated metadata on snapshot", snapshot_id)

        elif meta_action == "unset":
            if argc < 6:
                print("ERROR: snapshot metadata unset requires at least one key")
                return
            var i = 5
            while i < argc:
                let key = args[i]
                let result = delete_snapshot_metadata_key(client, snapshot_id, key)
                if result.error != None:
                    print("Error unsetting metadata key", key, "on snapshot", snapshot_id, ":", result.error!.description())
                else:
                    print("Unset metadata key", key, "on snapshot", snapshot_id)
                i += 1
        else:
            print("ERROR: snapshot metadata action must be 'set', 'unset', or 'update-all'")

    else:
        print("Unknown snapshot subcommand:", action)
        print_usage()


fn handle_backup_command(args: List[String], client: CinderHttpClient):
    let argc = args.size
    if argc < 3:
        print("ERROR: backup subcommand required (list/show/create/delete)")
        print_usage()
        return

    let action = args[2]

    if action == "list":
        # backup list [--limit N] [--marker ID] [--status STATUS] [--volume-id V]
        var search_opts = Dictionary[String, String]()
        var marker: String? = None
        var limit: Int? = None
        var sort: String? = None

        var i = 3
        while i < argc:
            let arg = args[i]
            if arg == "--limit" and i + 1 < argc:
                let v = args[i + 1]
                limit = int(v)
                i += 2
                continue
            elif arg == "--marker" and i + 1 < argc:
                marker = args[i + 1]
                i += 2
                continue
            elif arg == "--sort" and i + 1 < argc:
                sort = args[i + 1]
                i += 2
                continue
            elif arg == "--status" and i + 1 < argc:
                search_opts["status"] = args[i + 1]
                i += 2
                continue
            elif arg == "--volume-id" and i + 1 < argc:
                search_opts["volume_id"] = args[i + 1]
                i += 2
                continue
            else:
                print("Unknown option for 'backup list':", arg)
                return

        let (baks, result) = list_backups(
            client,
            detailed=True,
            search_opts=search_opts,
            marker=marker,
            limit=limit,
            sort=sort,
        )

        if result.error != None:
            print("Error listing backups:", result.error!.description())
            return

        for b in baks:
            print("%s\t%s\t%d\t%s\t%s" % (b.id, b.status, b.size_gb, b.volume_id, b.name))

    elif action == "show":
        # backup show <id>
        if argc < 4:
            print("ERROR: backup show requires <id>")
            return
        let backup_id = args[3]

        let (maybe_bak, result) = get_backup(client, backup_id)
        if result.error != None:
            print("Error fetching backup:", result.error!.description())
            return
        if maybe_bak == None:
            print("No backup found with id:", backup_id)
            return

        let b = maybe_bak!
        print("id:", b.id)
        print("name:", b.name)
        print("description:", b.description)
        print("status:", b.status)
        print("size_gb:", b.size_gb)
        print("volume_id:", b.volume_id)
        print("container:", b.container)
        print("availability_zone:", b.availability_zone)
        print("object_count:", b.object_count)
        print("fail_reason:", b.fail_reason)
        print("created_at:", b.created_at)

    elif action == "create":
        # backup create <volume_id> [--name NAME] [--description DESC]
        #                          [--container C] [--incremental] [--force]
        if argc < 4:
            print("ERROR: backup create requires <volume_id>")
            return

        let volume_id = args[3]
        var name: String? = None
        var description: String? = None
        var container: String? = None
        var incremental = False
        var force = False

        var i = 4
        while i < argc:
            let arg = args[i]
            if arg == "--name" and i + 1 < argc:
                name = args[i + 1]
                i += 2
                continue
            elif arg == "--description" and i + 1 < argc:
                description = args[i + 1]
                i += 2
                continue
            elif arg == "--container" and i + 1 < argc:
                container = args[i + 1]
                i += 2
                continue
            elif arg == "--incremental":
                incremental = True
                i += 1
                continue
            elif arg == "--force":
                force = True
                i += 1
                continue
            else:
                print("Unknown option for 'backup create':", arg)
                return

        let (maybe_bak, result) = create_backup(
            client,
            volume_id=volume_id,
            container=container,
            name=name,
            description=description,
            incremental=incremental,
            force=force,
        )

        if result.error != None:
            print("Error creating backup:", result.error!.description())
            return
        if maybe_bak == None:
            print("ERROR: no backup returned from create")
            return

        let b = maybe_bak!
        print("Created backup", b.id, "for volume", b.volume_id, "name=", b.name)

    elif action == "delete":
        # backup delete <id> [<id> ...]
        if argc < 4:
            print("ERROR: backup delete requires at least one <id>")
            return

        var i = 3
        while i < argc:
            let backup_id = args[i]
            let result = delete_backup(client, backup_id)
            if result.error != None:
                print("Error deleting backup", backup_id, ":", result.error!.description())
            else:
                print("Deleted backup", backup_id)
            i += 1

    elif action == "reset-state":
        # backup reset-state <id> <state>
        if argc < 5:
            print("ERROR: backup reset-state requires <id> <state>")
            return
        let backup_id = args[3]
        let state = args[4]
        let result = reset_backup_state(client, backup_id, state)
        if result.error != None:
            print("Error resetting state for backup", backup_id, ":", result.error!.description())
        else:
            print("Requested reset-state of backup", backup_id, "to", state)

    elif action == "restore":
        # backup restore <backup_id> [<volume_id>]
        if argc < 4:
            print("ERROR: backup restore requires <backup_id> [<volume_id>]")
            return
        let backup_id = args[3]
        var volume_id: String? = None
        if argc >= 5:
            volume_id = args[4]

        let (maybe_info, result) = restore_backup(client, backup_id, volume_id)
        if result.error != None:
            print("Error restoring backup", backup_id, ":", result.error!.description())
        elif maybe_info != None:
            let info = maybe_info!
            if info.volume_id != "":
                print("Restored backup", backup_id, "to volume", info.volume_id)
            else:
                print("Restore requested for backup", backup_id)
        else:
            print("Restore requested for backup", backup_id)

    elif action == "export":
        # backup export <backup_id>
        if argc < 4:
            print("ERROR: backup export requires <backup_id>")
            return
        let backup_id = args[3]
        let (record, result) = export_backup_record(client, backup_id)
        if result.error != None:
            print("Error exporting backup record for", backup_id, ":", result.error!.description())
        else:
            print("backup-record:")
            for (k, v) in record.items():
                print("  ", k, "=", v)

    elif action == "import":
        # backup import <backup_service> <backup_url>
        if argc < 5:
            print("ERROR: backup import requires <backup_service> <backup_url>")
            return
        let backup_service = args[3]
        let backup_url = args[4]

        let (maybe_bak, result) = import_backup_record(client, backup_service, backup_url)
        if result.error != None:
            print("Error importing backup record:", result.error!.description())
        elif maybe_bak == None:
            print("Import requested for backup record")
        else:
            let b = maybe_bak!
            print("Imported backup", b.id, "for volume", b.volume_id, "name=", b.name)

    else:
        print("Unknown backup subcommand:", action)
        print_usage()


fn main() raises:
    let args = argv()
    let argc = args.size

    if argc < 2:
        print_usage()
        return

    # Parse global options (OS_* overrides and --os-cloud)
    let py_os = Python.import_module("os")
    let env_dict = py_os.get_attribute("environ")

    var os_cloud_override: String? = None
    var idx = 1
    while idx < argc:
        let arg = args[idx]

        # Cloud selection
        if arg == "--os-cloud" and idx + 1 < argc:
            os_cloud_override = args[idx + 1]
            idx += 2
            continue
        elif arg == "--os-cloud":
            print("ERROR: --os-cloud requires a value")
            print_usage()
            return

        # Auth URL / Username / Password
        elif arg == "--os-auth-url" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_AUTH_URL", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-auth-url":
            print("ERROR: --os-auth-url requires a value")
            print_usage()
            return

        elif arg == "--os-username" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_USERNAME", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-username":
            print("ERROR: --os-username requires a value")
            print_usage()
            return

        elif arg == "--os-password" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_PASSWORD", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-password":
            print("ERROR: --os-password requires a value")
            print_usage()
            return

        # Project / tenant
        elif arg == "--os-project-name" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_PROJECT_NAME", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-project-name":
            print("ERROR: --os-project-name requires a value")
            print_usage()
            return

        elif arg == "--os-tenant-name" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_TENANT_NAME", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-tenant-name":
            print("ERROR: --os-tenant-name requires a value")
            print_usage()
            return

        elif arg == "--os-tenant-id" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_TENANT_ID", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-tenant-id":
            print("ERROR: --os-tenant-id requires a value")
            print_usage()
            return

        # Region / endpoint / service type
        elif arg == "--os-region-name" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_REGION_NAME", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-region-name":
            print("ERROR: --os-region-name requires a value")
            print_usage()
            return

        elif arg == "--os-endpoint-type" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_ENDPOINT_TYPE", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-endpoint-type":
            print("ERROR: --os-endpoint-type requires a value")
            print_usage()
            return

        elif arg == "--os-volume-service-type" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_VOLUME_SERVICE_TYPE", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-volume-service-type":
            print("ERROR: --os-volume-service-type requires a value")
            print_usage()
            return

        # Optional service names
        elif arg == "--os-service-name" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_SERVICE_NAME", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-service-name":
            print("ERROR: --os-service-name requires a value")
            print_usage()
            return

        elif arg == "--os-volume-service-name" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_VOLUME_SERVICE_NAME", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-volume-service-name":
            print("ERROR: --os-volume-service-name requires a value")
            print_usage()
            return

        # TLS / endpoint
        elif arg == "--os-cinder-endpoint" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_CINDER_ENDPOINT", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-cinder-endpoint":
            print("ERROR: --os-cinder-endpoint requires a value")
            print_usage()
            return

        elif arg == "--os-cacert" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_CACERT", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-cacert":
            print("ERROR: --os-cacert requires a value")
            print_usage()
            return

        elif arg == "--os-insecure":
            env_dict.get_attribute("__setitem__")("OS_INSECURE", "true")
            idx += 1
            continue

        # Auth system / debug
        elif arg == "--os-auth-system" and idx + 1 < argc:
            env_dict.get_attribute("__setitem__")("OS_AUTH_SYSTEM", args[idx + 1])
            idx += 2
            continue
        elif arg == "--os-auth-system":
            print("ERROR: --os-auth-system requires a value")
            print_usage()
            return

        elif arg == "--os-debug":
            env_dict.get_attribute("__setitem__")("OS_DEBUG", "true")
            idx += 1
            continue

        else:
            break

    if idx >= argc:
        print_usage()
        return

    let cfg_opt = build_config(os_cloud_override)
    if cfg_opt == None:
        return

    var client = CinderHttpClient(config=cfg_opt!)

    # Rebuild argument list so that subcommands see the same shape as before:
    # [prog, command, ...]
    var sub_args = List[String]()
    sub_args.append(args[0])
    var i = idx
    while i < argc:
        sub_args.append(args[i])
        i += 1

    let cmd = sub_args[1]

    if cmd == "debug-config":
        # Print resolved configuration values and exit.
        print("Resolved CinderHttpConfig:")
        print("  user=", cfg_opt!.user)
        print("  project_id=", cfg_opt!.project_id)
        print("  auth_url=", cfg_opt!.auth_url)
        print("  region_name=", cfg_opt!.region_name)
        print("  endpoint_type=", cfg_opt!.endpoint_type)
        print("  service_type=", cfg_opt!.service_type)
        print("  service_name=", cfg_opt!.service_name)
        print("  volume_service_name=", cfg_opt!.volume_service_name)
        print("  bypass_url=", cfg_opt!.bypass_url)
        print("  insecure=", cfg_opt!.insecure)
        print("  http_log_debug=", cfg_opt!.http_log_debug)
        print("  cacert_path=", cfg_opt!.cacert_path)
        print("  auth_system=", cfg_opt!.auth_system)
        return

    if cmd == "volume":
        handle_volume_command(sub_args, client)
    elif cmd == "snapshot":
        handle_snapshot_command(sub_args, client)
    elif cmd == "backup":
        handle_backup_command(sub_args, client)
    else:
        print("Unknown command:", cmd)
        print_usage()
