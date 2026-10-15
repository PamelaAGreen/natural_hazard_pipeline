import argparse
import os

import pystac_client
import planetary_computer
import rioxarray
import yaml
from rasterio.warp import transform_bounds


def load_bbox(aoi, bbox_key):
    if bbox_key == "aoi":
        b = aoi
    elif bbox_key == "aoi_padded":
        b = aoi["padded"]
    else:
        raise ValueError(f"Unsupported filter.bbox value: {bbox_key!r}")
    return [b["west"], b["south"], b["east"], b["north"]]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    args = parser.parse_args()

    with open(args.config) as f:
        config = yaml.safe_load(f)
    with open("configs/_aoi.yaml") as f:
        aoi = yaml.safe_load(f)

    source = config["source"]
    filt = config["filter"]
    out = config["output"]

    bbox = load_bbox(aoi, filt["bbox"])

    catalog = pystac_client.Client.open(
        source["stac_api"],
        modifier=planetary_computer.sign_inplace,
    )

    search = catalog.search(
        collections=[source["collection"]],
        bbox=bbox,
        datetime=filt["datetime"],
        query={"eo:cloud_cover": {"lt": filt["max_cloud"]}},
    )

    items = list(search.items())
    if not items:
        raise RuntimeError(
            "No STAC items matched. Check filter.datetime / filter.max_cloud "
            f"in {args.config} — this is a search-parameter problem, not a "
            "code problem."
        )

    item = min(items, key=lambda i: i.properties.get("eo:cloud_cover", 100))
    asset = item.assets[source["asset"]]

    da = rioxarray.open_rasterio(asset.href)
    clip_bounds = transform_bounds("EPSG:4326", da.rio.crs, *bbox)
    clipped = da.rio.clip_box(*clip_bounds)

    os.makedirs(out["dir"], exist_ok=True)
    out_path = os.path.join(out["dir"], out["file"])
    clipped.rio.to_raster(out_path, driver="COG")

    pixel_count = int(clipped.sizes["y"]) * int(clipped.sizes["x"])
    print(f"scene: {item.id}")
    print(f"cloud cover: {item.properties.get('eo:cloud_cover')}%")
    print(f"native CRS: {clipped.rio.crs}")
    print(f"rows: {pixel_count}")


if __name__ == "__main__":
    main()
