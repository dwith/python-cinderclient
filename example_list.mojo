fn main():
    let cfg = CinderHttpConfig(
        user="demo",
        password="secret",
        project_id="demo",
        auth_url="http://keystone.example:5000/v2.0",
        service_type="volumev2",
        endpoint_type="publicURL",
        region_name="RegionOne",
        http_log_debug=True,
    )
    var client = CinderHttpClient(config=cfg)

    let (vols, result) = list_volumes(client, detailed=True)

    if result.error != None:
        print("Error listing volumes:", result.error!.description())
        return

    for v in vols:
        print("Volume", v.id, "name=", v.name, "status=", v.status, "size=", v.size_gb)
