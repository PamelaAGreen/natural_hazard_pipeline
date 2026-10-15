#!/usr/bin/env python3
"""NOAA nClimGrid monthly NetCDF -> Zarr subset. Everything from config."""
import argparse
import os
import tempfile
import urllib.request

import numcodecs
import pandas as pd
import xarray as xr
import yaml


def load_yaml(path):
    with open(path) as f:
        return yaml.safe_load(f)


def resolve_bbox(cfg, aoi):
    key = cfg["filter"]["bbox"]
    box = aoi if key == "aoi" else aoi["padded"]
    return box["west"], box["south"], box["east"], box["north"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    args = parser.parse_args()

    cfg = load_yaml(args.config)
    aoi = load_yaml("configs/_aoi.yaml")
    west, south, east, north = resolve_bbox(cfg, aoi)
    years = cfg["filter"]["years"]

    with tempfile.TemporaryDirectory() as tmp:
        datasets = []
        for url in cfg["source"]["urls"]:
            local_path = os.path.join(tmp, os.path.basename(url))
            urllib.request.urlretrieve(url, local_path)
            datasets.append(xr.open_dataset(local_path).load())
        merged = xr.merge(datasets)

    merged = merged.sortby("lat").sortby("lon")
    merged = merged.sel(lat=slice(south, north), lon=slice(west, east))

    last_time = pd.Timestamp(merged["time"].max().values)
    start_time = last_time - pd.DateOffset(years=years)
    merged = merged.sel(time=slice(start_time, last_time))

    # notes: all of time, small spatial windows (week 9 zonal-stats access pattern)
    merged = merged.chunk({"time": -1, "lat": 10, "lon": 10})

    out_dir = cfg["output"]["dir"]
    out_path = os.path.join(out_dir, cfg["output"]["file"])
    os.makedirs(out_dir, exist_ok=True)

    compressor = numcodecs.Zstd(level=3)
    encoding = {v: {"compressor": compressor} for v in merged.data_vars}
    merged.to_zarr(out_path, mode="w", zarr_format=3, encoding=encoding, consolidated=True)

    dims = dict(merged.sizes)
    stats = " ".join(
        f"{v}_min={float(merged[v].min()):.2f} {v}_max={float(merged[v].max()):.2f}"
        for v in merged.data_vars
    )
    print(f"shape={dims} {stats}")


if __name__ == "__main__":
    main()
